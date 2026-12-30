import Foundation
import CryptoKit
import HelperCore

/// A chat file as it was listed. `stamp` is everything the system says that moves when a file does: size, both dates to the
/// nanosecond and the file's own number. `name` is its place in the library, which differs from `rel` only when names clash.
struct FileMeta: Sendable { var rel: String; var size: Int64; var mtime: Int64; var stamp: String; var name = "" }
/// The library copy as this Mac left it, what it held, and when that content arrived.
struct FileRecord: Sendable { var stamp: String; var sha: String; var at: Int64 }
struct SyncProblem: Error, CustomStringConvertible { var description: String; init(_ d: String) { description = d } }

/// Puts one file into the library. Two versions are never joined. The library's version makes way only for one that was read
/// back from the drive and begins with every byte of it. Anything else is kept beside it under a name of its own.
enum FileCopy {
    enum Result: Sendable { case same(FileRecord), copied(FileRecord, conflict: Bool), kept(FileRecord), waits, database, gone }
    enum Skip { case database, login, ours }

    /// Folders that hold logins. Nothing below one is listed, read or copied, however its name is written.
    /// The rules are PeerScripts', so the gate on another Mac keeps to the very same ones.
    static func isShut(_ folder: String) -> Bool { PeerScripts.isShut(folder) }
    /// Live databases and locks, names that may hold logins, and our own unfinished copies never leave the Mac.
    static func skip(_ rel: String) -> Skip? {
        switch PeerScripts.skip(rel) { case .database?: return .database; case .login?: return .login; case .ours?: return .ours; case .notChat?, .name?, nil: return nil }
    }

    struct Seen: Sendable {
        var size: Int64, mtime: Int64, ino: UInt64, dev: dev_t, regular: Bool, isFolder: Bool, stamp: String
        init(_ s: stat) {
            size = Int64(s.st_size); mtime = Int64(s.st_mtimespec.tv_sec); ino = s.st_ino; dev = s.st_dev; regular = s.st_mode & S_IFMT == S_IFREG; isFolder = s.st_mode & S_IFMT == S_IFDIR
            stamp = "\(size) \(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec) \(s.st_ctimespec.tv_sec).\(s.st_ctimespec.tv_nsec) \(ino)"
        }
    }
    /// Nil only when it is not there. Any other trouble is an error, never taken for absence.
    static func look(_ u: URL) throws -> Seen? {
        var s = stat(); if lstat(u.path, &s) == 0 { return .init(s) }
        if errno == ENOENT || errno == ENOTDIR { return nil }; throw problem("Could not look at", u)
    }

    /// The length is fixed before starting, because the owner's tool may still be writing: what the live file has now, not when it was
    /// listed, as it can have been written anew since. A staged file must have just the length that was checked.
    /// `staged`: the source is our own checked temp file on the library drive, so it can be moved into place.
    /// `exclusive` false stands for a drive, such as an SMB one, that cannot rename without a risk of replacing a file.
    /// `device`: the drive this must land on. One that has gone can leave an ordinary folder of the same name behind.
    /// `work`: a folder of our own on that drive for the unfinished copy.
    /// `leaving`: takes the copies that a longer one has replaced, to be cleared together.
    /// `expect`: what the other Mac says these bytes are. Nothing else is put in place. `force` trusts no note: both sides are read again.
    /// `halt`: ends it between two pieces, and before anything in the library is touched.
    static func put(_ source: URL, _ f: FileMeta, to dest: URL, record: FileRecord?, mac: String, device: dev_t? = nil, staged: Bool = false, force: Bool = false, exclusive: Bool = true, now: Date = Date(), expect: String? = nil, space: Space? = nil, work: URL? = nil, leaving: Leaving? = nil, halt: Halt? = nil) throws -> Result {
        guard let before = try look(source) else { return .gone }        // deleted since it was listed
        guard before.regular else { throw SyncProblem("\(source.lastPathComponent) is no longer a file. It was not copied.") }
        if try isDatabase(source) { return .database }
        guard !staged || before.size == f.size else { throw changed(dest) }
        let old = try look(dest), n = before.size, time = Int64(now.timeIntervalSince1970)
        func done(_ sha: String) throws -> FileRecord {
            guard let d = try look(dest), d.regular, d.size == n, device == nil || d.dev == device else { throw SyncProblem("\(dest.lastPathComponent) did not land in full.") }
            return .init(stamp: d.stamp, sha: sha, at: time)
        }
        func proved(_ sha: String) throws { if let expect, sha != expect { throw SyncProblem("\(dest.lastPathComponent) is not what \(mac) sent. It was not kept and will be tried again.") } }
        let need = staged ? 0 : n; defer { space?.release(need, for: dest.path) }
        guard let old else {
            try space?.reserve(need, for: dest.path)
            let made = try temp(source, n, before.mtime, dest, staged, device, work, halt: halt)
            do {
                try proved(made.sha)
                // Written to while it was read: only a second reading that agrees shows that it was not half of one version and half of another.
                if try look(source)?.stamp != before.stamp, try hash(source, n) != made.sha { throw changed(dest) }
                try halt?.check(); try move(made.url, toNew: dest, exclusive)
            } catch { discard(made.url, staged); throw error }
            return .copied(try done(made.sha), conflict: false)
        }
        guard old.regular else { throw SyncProblem("Something that is not a chat is in the place of \(dest.lastPathComponent). It was left alone.") }
        let lines = f.rel.hasSuffix(".jsonl"), noted = record.flatMap { $0.stamp == old.stamp && !$0.sha.isEmpty ? $0.sha : nil }
        let has = try (force ? nil : noted) ?? read(dest, old.size, fresh: force).sha, known = noted == has ? noted : nil, want = try read(source, n, mark: old.size)
        try proved(want.sha)
        if old.size == n, has == want.sha { return .same(.init(stamp: old.stamp, sha: has, at: record?.at ?? time)) }
        if n < old.size, lines, try hash(dest, n) == want.sha { return .kept(.init(stamp: old.stamp, sha: has, at: record?.at ?? time)) }    // the library already has all of it and more
        // Some tools write a whole chat again at every step. Each version is kept, so take at most one an hour.
        let ours = known != nil && !lines
        if ours, !force, want.mark != has, let r = record, (0..<3600).contains(time - r.at) { return .waits }

        try space?.reserve(need, for: dest.path)
        let made = try temp(source, n, before.mtime, dest, staged, device, work, mark: old.size, halt: halt)
        guard made.sha == want.sha else { discard(made.url, staged); throw changed(dest) }
        do { try halt?.check() } catch { discard(made.url, staged); throw error }
        let whole = n > old.size && made.mark == has            // judged on what the drive gave back, not on the live file
        let aside = beside(dest, whole || ours ? "previous" : "conflict-\(mac)", now)
        do { try move(dest, toNew: aside, exclusive) } catch { discard(made.url, staged); throw error }
        do { try move(made.url, toNew: dest, exclusive) } catch { try? move(aside, toNew: dest, exclusive); discard(made.url, staged); throw error }
        let r = try done(made.sha)
        guard whole else { return .copied(r, conflict: !ours) }
        // It goes only if its every byte is also in the new copy. It is read once more, as somebody may have changed it since.
        guard let a = try look(aside), a.regular, a.size == old.size, try read(aside, old.size, fresh: true).sha == has, try look(aside)?.stamp == a.stamp else { return .copied(r, conflict: true) }
        guard let leaving else { let l = Leaving(); l.add(aside, a); return .copied(r, conflict: l.clear() > 0) }
        leaving.add(aside, a); return .copied(r, conflict: false)
    }

    private static func problem(_ what: String, _ u: URL) -> SyncProblem { let e = errno; return SyncProblem("\(what) \(u.lastPathComponent): \(String(cString: strerror(e))).") }
    private static func changed(_ d: URL) -> SyncProblem { SyncProblem("\(d.lastPathComponent) changed during the copy. It will be tried again.") }
    private static func discard(_ u: URL, _ staged: Bool) { if !staged { unlink(u.path) } }       // our own temp copy

    /// Makes the folders that are missing, through an open folder that is known to be on the right drive. By path alone, one that has just gone
    /// would leave the rest of them on this Mac's own disk.
    static func makeFolder(_ u: URL, on device: dev_t) throws {
        var up = u.path, down: [String] = []; var s = stat()
        while lstat(up, &s) != 0 { guard errno == ENOENT, up != "/" else { throw problem("Could not open", u) }; down.append((up as NSString).lastPathComponent); up = (up as NSString).deletingLastPathComponent }
        var fd = open(up, O_RDONLY | O_DIRECTORY | O_CLOEXEC); guard fd >= 0 else { throw problem("Could not open", u) }; defer { close(fd) }
        guard fstat(fd, &s) == 0, s.st_dev == device else { throw Stopped("The drive was disconnected. The rest was not copied and will be tried again.") }
        for name in down.reversed() {
            guard mkdirat(fd, name, 0o700) == 0 || errno == EEXIST else { throw problem("Could not make a folder for", u) }
            let next = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC); guard next >= 0 else { throw problem("Could not open", u) }; close(fd); fd = next
        }
    }
    /// Moves a file to a name that must be free. Some drives cannot do that in one step, but every drive can refuse to create a file
    /// that exists. So there the name is taken with an empty file first, and only that empty file is replaced.
    static func move(_ a: URL, toNew b: URL, _ exclusive: Bool = true) throws {
        if exclusive {
            if renamex_np(a.path, b.path, UInt32(RENAME_EXCL)) == 0 { return }
            guard errno == ENOTSUP || errno == EINVAL else { throw problem("Could not put in place", b) }
        }
        let fd = open(b.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600); guard fd >= 0 else { throw problem("Could not put in place", b) }
        close(fd)
        guard try look(b)?.size == 0 else { throw changed(b) }
        if Darwin.rename(a.path, b.path) != 0 {
            let p = problem("Could not put in place", b)
            // A lost answer can mean that it did happen. Then `a` has gone and `b` is the chat.
            if let x = try look(a), let y = try look(b), y.size == 0, x.ino != y.ino { unlink(b.path) }
            throw p
        }
    }
    /// A free name next to `u` that says what the file is. Very long names are cut to fit, with a short code for the whole name.
    static func beside(_ u: URL, _ word: String, _ now: Date) -> URL {
        let c = Calendar(identifier: .gregorian).dateComponents(in: .gmt, from: now)
        let end = "." + word + String(format: "-%04d%02d%02d-%02d%02d%02d-", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!) + UUID().uuidString.prefix(6)
        var n = u.lastPathComponent
        if n.utf8.count + end.utf8.count > 250 { let code = "~" + short(n); while n.utf8.count + code.utf8.count + end.utf8.count > 250 { n.removeLast() }; n += code }
        return u.deletingLastPathComponent().appending(path: n + end)
    }

    /// Writes `n` bytes next to the target, saves them, and reads them back from the drive. `mark` is the hash of the first bytes of what came back.
    private static func temp(_ s: URL, _ n: Int64, _ m: Int64, _ dest: URL, _ staged: Bool, _ device: dev_t?, _ work: URL?, mark: Int64? = nil, halt: Halt? = nil) throws -> (url: URL, sha: String, mark: String?) {
        if staged { let r = try read(s, n, mark: mark, fresh: true); return (s, r.sha, r.mark) }
        let dir = dest.deletingLastPathComponent(); if let device { try makeFolder(dir, on: device) }
        // A name nobody has used, and nothing is cleared before it is made. Only what this call made is ever taken away again.
        let t = (work ?? dir).appending(path: ".sync-\(UUID().uuidString).part")
        let fd = open(t.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600); guard fd >= 0 else { throw problem("Could not write", dest) }
        do {
            var wrote: String
            do {
                defer { close(fd) }; _ = fcntl(fd, F_NOCACHE, 1); var on = stat()
                guard device == nil || fstat(fd, &on) == 0 && on.st_dev == device else { throw Stopped("The drive was disconnected. The rest was not copied and will be tried again.") }
                wrote = try read(s, n) { b in try halt?.check(); try put(b, fd, dest) }.sha
                var tv = [timeval(tv_sec: Int(m), tv_usec: 0), timeval(tv_sec: Int(m), tv_usec: 0)]; futimes(fd, &tv)
                guard fsync(fd) == 0 else { throw problem("The drive did not save", dest) }
                // Keeps the order inside the drive too: the chat before its new name, however suddenly the drive is pulled out.
                _ = fcntl(fd, F_BARRIERFSYNC)
            }
            let back = try read(t, n, mark: mark, fresh: true)
            guard back.sha == wrote, try look(t)?.size == n else { throw SyncProblem("\(dest.lastPathComponent) did not read back the same.") }
            return (t, wrote, back.mark)
        } catch { unlink(t.path); throw error }
    }

    static func put(_ b: UnsafeRawBufferPointer, _ fd: Int32, _ dest: URL) throws {
        var o = 0; while o < b.count { let w = write(fd, b.baseAddress! + o, b.count - o); if w < 0, errno == EINTR { continue }; guard w > 0 else { throw problem("Could not write", dest) }; o += w }
    }
    static func short(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined() }
    static func isDatabase(_ u: URL) throws -> Bool {
        let fd = open(u.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC); guard fd >= 0 else { throw problem("Could not read", u) }; defer { close(fd) }
        var b = [UInt8](repeating: 0, count: 16); return Darwin.read(fd, &b, 16) == 16 && b == Array("SQLite format 3\0".utf8)
    }
    static func hash(_ u: URL, _ bytes: Int64) throws -> String { try read(u, bytes).sha }
    /// Reads exactly `bytes`. A file that is shorter than expected is an error, not a shorter answer. `mark`: also the hash of that many first bytes.
    /// `fresh`: only for our own finished copies. What macOS still holds in memory from writing it is dropped first, so the bytes come from the drive.
    static func read(_ u: URL, _ bytes: Int64, mark: Int64? = nil, fresh: Bool = false, _ each: (UnsafeRawBufferPointer) throws -> Void = { _ in }) throws -> (sha: String, mark: String?) {
        let fd = open(u.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC); guard fd >= 0 else { throw problem("Could not read", u) }
        defer { close(fd) }; _ = fcntl(fd, F_NOCACHE, 1)
        if fresh, bytes > 0, let p = mmap(nil, Int(bytes), PROT_READ, MAP_SHARED, fd, 0), p != MAP_FAILED { msync(p, Int(bytes), MS_SYNC | MS_INVALIDATE); munmap(p, Int(bytes)) }
        var h = SHA256(), left = bytes, at: String?; let size = 1 << 20; let buf = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16384); defer { buf.deallocate() }
        while true {
            let gone = bytes - left; if let mark, mark == gone { at = h.finalize().map { String(format: "%02x", $0) }.joined() }
            guard left > 0 else { break }
            let most = mark.map { $0 > gone ? min(left, $0 - gone) : left } ?? left
            let n = Darwin.read(fd, buf, Int(min(Int64(size), most))); if n < 0 { if errno == EINTR { continue }; throw problem("Could not read", u) }
            guard n > 0 else { throw SyncProblem("\(u.lastPathComponent) got shorter while it was read.") }
            let b = UnsafeRawBufferPointer(start: buf, count: n); h.update(bufferPointer: b); try each(b); left -= Int64(n)
        }
        return (h.finalize().map { String(format: "%02x", $0) }.joined(), at)
    }
}

/// Copies whose every byte is also in the longer one that replaced them. One that a program still has open could be written to after
/// that, so it stays. Asking what is open is slow, so it is asked for many at once. A program of another user or Mac cannot be seen from here.
final class Leaving: Sendable {
    private let l = NSLock(); private nonisolated(unsafe) var all: [(url: URL, seen: FileCopy.Seen)] = []
    func add(_ u: URL, _ s: FileCopy.Seen) { l.withLock { all.append((u, s)) } }
    var isMany: Bool { l.withLock { all.count >= 200 || all.reduce(0) { $0 + $1.seen.size } > 1_000_000_000 } }
    /// Returns how many stay. Whatever is not surely as it was is kept.
    func clear() -> Int {
        var take = l.withLock { let a = all; all = []; return a }, stay = 0
        // A program that is just being started holds what this one had open for a moment, and Spotlight looks into new files. Such a copy would stay for good and count as a
        // second version, so what is open is looked at again. Each time all of it is checked anew.
        for wait in [0, 100_000, 400_000, 1_000_000] as [UInt32] {
            guard !take.isEmpty else { break }; if wait > 0 { usleep(wait) }
            guard let open = Self.open() else { continue }
            take = take.filter { f in
                if (try? FileCopy.look(f.url))??.stamp != f.seen.stamp { stay += 1; return false }
                if open.contains(.init(dev: f.seen.dev, ino: f.seen.ino)) { return true }
                if unlink(f.url.path) != 0 { stay += 1 }; return false
            }
        }
        return stay + take.count
    }
    private struct ID: Hashable { let dev: dev_t, ino: UInt64 }
    /// Every file that a program of this user has open now. Nil if the list of programs could not be had.
    private static func open() -> Set<ID>? {
        let need = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0); guard need > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(need) / 4 + 256); let got = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(pids.count * 4)); guard got > 0 else { return nil }
        var o = Set<ID>(); let one = MemoryLayout<proc_fdinfo>.stride
        for p in pids.prefix(Int(got) / 4) where p > 0 {
            let size = proc_pidinfo(p, PROC_PIDLISTFDS, 0, nil, 0); guard size > 0 else { continue }            // ended meanwhile
            var fds = [proc_fdinfo](repeating: .init(), count: Int(size) / one + 32); let n = proc_pidinfo(p, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * one)); guard n > 0 else { continue }
            for f in fds.prefix(Int(n) / one) where f.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                var v = vnode_fdinfo(); guard proc_pidfdinfo(p, f.proc_fd, PROC_PIDFDVNODEINFO, &v, Int32(MemoryLayout<vnode_fdinfo>.size)) > 0 else { continue }
                o.insert(.init(dev: dev_t(bitPattern: v.pvi.vi_stat.vst_dev), ino: v.pvi.vi_stat.vst_ino))
            }
        }
        return o
    }
}
