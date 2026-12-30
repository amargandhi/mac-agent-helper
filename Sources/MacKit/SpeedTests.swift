import Darwin
import Foundation
import HelperCore
import Synchronization

extension MacEngine: SpeedTesting {
    /// Apple's own tool, which ends by itself. One way after the other: with both at once the download leaves the upload as little as an eighth of what the line can do.
    public func internetSpeed() async throws -> LinkResult {
        let seconds = Double(SpeedCaps.internetSeconds) + 10
        let r = await Shell.$deadline.withValue(.now + .seconds(seconds)) { await Shell.run("/usr/bin/networkQuality", InternetTest.words, timeout: seconds) }        // with a deadline it can be stopped
        try Task.checkCancellation()
        guard !r.timedOut else { throw Failure(.failed, "The internet test did not finish in time.", fix: "Check the internet connection, then try again.", retry: "safe") }
        return try InternetTest.read(r.out)
    }
    public func driveSpeed(folder: URL, bytes: Int64, seconds: Double) async throws -> SpeedFigures { try await Self.driveTest(folder: folder, bytes: bytes, seconds: seconds) }
    static func driveTest(folder: URL, bytes: Int64, seconds: Double) async throws -> SpeedFigures {
        // A drive can hang for ever inside one call, so nobody waits longer than this, and the file is removed when the call comes back.
        // Until then its place is taken, so that no second one piles up behind it, and it does no more than it was in the middle of. Whoever calls the test off ends it at once.
        guard let turn = DriveTurn() else { throw Failure(.notMet, "A speed test is already running. Nothing was started.", fix: "Check the drive, then try again.", retry: "safe") }
        let stop = SpeedStop()
        let r = await withTaskCancellationHandler { await withDeadline(seconds * 2 + 12) { defer { turn.end() }; return Result { try DriveTest.run(folder: folder, bytes: bytes, seconds: seconds, stop: stop, now: turn.now) } } } onCancel: { stop.stop() }
        guard let r else { turn.isLate = true; throw Failure(.failed, "The drive did not answer in time. The test file is removed once it does.", fix: "Check the drive, then try again.") }
        return try r.get()
    }
}

enum InternetTest {
    static let words = ["-c", "-s", "-M", "\(SpeedCaps.internetSeconds)"]
    static func read(_ out: String) throws -> LinkResult {
        guard let s = out.firstIndex(of: "{"), let j = try? JSONDecoder().decode(JSONValue.self, from: Data(out[s...].utf8)) else { throw Failure(.failed, "macOS gave no result for the internet test.", fix: "Check the internet connection, then try again.", retry: "safe") }
        func positive(_ k: String) -> Double? { j[k]?.double.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
        // Its speeds are in bits a second.
        let f = SpeedFigures(down: positive("dl_throughput").map { $0 / 8 }, up: positive("ul_throughput").map { $0 / 8 }, roundTripMs: positive("base_rtt"), usedBytes: Int64((positive("dl_bytes_transferred") ?? 0) + (positive("ul_bytes_transferred") ?? 0)))
        guard f.down != nil || f.up != nil else { throw Failure(.failed, "The internet test got no answer.", fix: "Check the internet connection, then try again.", retry: "safe") }
        return LinkResult(figures: f, port: j["interface_name"]?.string)
    }
}

/// One new file with a name nobody else uses, written, read back and removed. Nothing that was there is opened.
enum DriveTest {
    static let prefix = "agent-helper-speed-", chunk = 4 << 20
    static func run(folder: URL, bytes: Int64, seconds: Double, stop: SpeedStop = SpeedStop(), now: @escaping @Sendable () -> Double = { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }) throws -> SpeedFigures {
        // Our own folder, one level below something that is there. If it was not there before, it goes again.
        let made = mkdir(folder.path, 0o700) == 0; if !made, errno != EEXIST { throw refused(errno) }
        defer { if made { rmdir(folder.path) } }
        var s = stat(); guard lstat(folder.path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR else { throw Failure(.failed, "\(Text.safe(folder.lastPathComponent, max: 40)) on that drive is not a folder. Nothing was written.") }
        clear(folder)
        let path = folder.appending(path: prefix + UUID().uuidString.lowercased() + ".tmp").path
        let fd = open(path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600); guard fd >= 0 else { throw refused(errno) }
        defer { close(fd); unlink(path) }
        // On Apple's own kinds of drive a file can lose its name and still be used. So if the helper ends in the middle, macOS takes the space back at once.
        var kind = statfs(); if fstatfs(fd, &kind) == 0, kind.f_flags & UInt32(MNT_LOCAL) != 0, ["apfs", "hfs"].contains(withUnsafeBytes(of: kind.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }) { unlink(path); if made { rmdir(folder.path) } }
        // A drive that was taken out gives a plain read or write error. Then the open file is gone as well.
        func bad(_ e: Int32) -> Failure { var s = stat(); return refused(fstat(fd, &s) == 0 ? e : ENXIO) }
        // Past macOS's own memory both ways, or the read would only show how fast this Mac's memory is.
        guard fcntl(fd, F_NOCACHE, 1) == 0 else { throw bad(errno) }
        var p: UnsafeMutableRawPointer?; guard posix_memalign(&p, 16384, chunk) == 0, let b = p else { throw Failure(.failed, "No memory for the test. Nothing was written.") }
        defer { free(b) }; arc4random_buf(b, chunk)          // cannot be made smaller by a drive that compresses
        var wrote: Int64 = 0; let a = now()
        while wrote + Int64(chunk) <= bytes, now() - a < seconds {
            if stop.isOn { throw CancellationError() }
            b.storeBytes(of: UInt64(wrote), as: UInt64.self)       // no two pieces are the same
            let n = write(fd, b, chunk); guard n == chunk else { throw bad(n < 0 ? errno : ENOSPC) }; wrote += Int64(n)
        }
        // Only what has reached the drive counts. A server does not always offer the stronger of the two.
        guard wrote > 0, now() < .infinity else { throw Failure(.failed, "The drive was too slow to measure.") }      // no time is left once nobody waits any more
        if fcntl(fd, F_FULLFSYNC) != 0, fsync(fd) != 0 { throw bad(errno) }
        let up = Double(wrote) / max(1e-6, now() - a)
        let c = now(), got = try readBack(fd, wrote, seconds, stop, bad, now)
        return SpeedFigures(down: got > 0 ? Double(got) / max(1e-6, now() - c) : nil, up: up, usedBytes: wrote + got)
    }
    /// Two pieces are on their way at any time. With one, a drive on the network waits for each question to get there, and shows little more than half of what it can do.
    private static func readBack(_ fd: Int32, _ all: Int64, _ seconds: Double, _ stop: SpeedStop, _ bad: (Int32) -> Failure, _ now: @escaping @Sendable () -> Double) throws -> Int64 {
        final class Shared: Sendable { let next = Atomic<Int64>(0), got = Atomic<Int64>(0), fault = Atomic<Int32>(0) }
        let s = Shared(), a = now(), done = DispatchSemaphore(value: 0)
        let work: @Sendable () -> Void = {
            var p: UnsafeMutableRawPointer?; guard posix_memalign(&p, 16384, chunk) == 0, let b = p else { return s.fault.store(ENOMEM, ordering: .relaxed) }; defer { free(b) }
            while !stop.isOn, s.fault.load(ordering: .relaxed) == 0, now() - a < seconds {
                let at = s.next.add(Int64(chunk), ordering: .relaxed).oldValue; guard at < all else { return }
                let n = pread(fd, b, chunk, at); guard n >= 0 else { return s.fault.store(errno, ordering: .relaxed) }; if n == 0 { return }
                s.got.add(Int64(n), ordering: .relaxed)
            }
        }
        Thread.detachNewThread { work(); done.signal() }; work(); done.wait()
        if stop.isOn { throw CancellationError() }
        let e = s.fault.load(ordering: .relaxed); guard e == 0 else { throw bad(e) }; return s.got.load(ordering: .relaxed)
    }
    /// A test that was cut off, by a crash or a drive taken out, can leave its file. Only a plain file with our own full name, and not one still in use.
    static func clear(_ folder: URL) {
        guard let d = opendir(folder.path) else { return }; defer { closedir(d) }
        while let e = readdir(d) {
            let n = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) } }
            guard n.hasPrefix(prefix), n.hasSuffix(".tmp"), UUID(uuidString: String(n.dropFirst(prefix.count).dropLast(4))) != nil else { continue }
            var s = stat(); let f = folder.path + "/" + n; guard lstat(f, &s) == 0, s.st_mode & S_IFMT == S_IFREG, time(nil) - s.st_mtimespec.tv_sec > 600 else { continue }; unlink(f)
        }
    }
    static func refused(_ e: Int32) -> Failure {
        switch e {
        case EPERM, EACCES: Failure(.failed, "macOS does not let the helper use that drive. The test file was not kept.", fix: "Allow it in System Settings, Privacy & Security, Files & Folders.")
        case EROFS: Failure(.notMet, "That drive can only be read. Nothing was written.")
        case ENOSPC, EDQUOT: Failure(.limit, "That drive is full. The test file was not kept.")
        case ENOENT, ENXIO, ENODEV, ENOTCONN: Failure(.notFound, "That drive went away. No result was saved.")
        default: Failure(.failed, "The drive gave an error: \(String(cString: strerror(e))). The test file was not kept.")
        }
    }
}
