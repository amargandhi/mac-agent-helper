import Darwin
import Foundation
import Synchronization

public final class StartLog: @unchecked Sendable {
    // The positions are kept across updates.
    public enum Part: Int, CaseIterable, Sendable, Codable {
        case readings, agents, chats, accounts, macs, storage, copies, vpn, awake, extras
        public var id: String { String(describing: self) }
        fileprivate var bit: UInt16 { 1 << rawValue }
    }
    public enum End: UInt8 { case well = 1, failed = 2, neverStarted = 3 }      // the last: it gave up before it could answer anybody

    private static let live = Mutex<StartLog?>(nil)
    public static var current: StartLog? { live.withLock { $0 } }
    public func makeCurrent() { Self.live.withLock { $0 = self } }

    // 64-byte header (magic, version, next slot, optional restart UUID at byte 8), then eight 56-byte slots in ring order.
    // Each has start time, elapsed seconds, end byte, off bits and 16 UInt16 counts.
    private static let size = 512, magic: UInt32 = 0x53545254
    private let bytes: UnsafeMutableRawPointer, slot: UnsafeMutableRawPointer, mapped: Bool
    private let lock: Mutex<Set<Part>>
    private let began = ContinuousClock.now
    // A request in the database protects against loops even if the process dies.
    // Only an orderly exit for that request leaves a receipt for the next helper.
    private var requested: UUID?
    package let previousRestart: UUID?
    /// The one before did not say goodbye: it crashed, was killed, or the Mac lost power.
    public let unclean: Bool
    /// How many starts in a row gave up before this one.
    public let givenUp: Int

    private static func map(_ url: URL) -> UnsafeMutableRawPointer? {
        let fd = Darwin.open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1, fchmod(fd, 0o600) == 0 else { return nil }
        if st.st_size != size {
            guard ftruncate(fd, 0) == 0, ftruncate(fd, off_t(size)) == 0 else { return nil }
        }
        let p = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)
        return p == MAP_FAILED ? nil : p
    }

    public static func open(_ url: URL, now: Date = Date()) -> StartLog {
        let file = map(url)
        let p = file ?? .allocate(byteCount: size, alignment: 8)
        if file == nil || p.load(as: UInt32.self) != magic || p.load(fromByteOffset: 4, as: UInt16.self) != 1 ||
            p.load(fromByteOffset: 6, as: UInt8.self) >= 8 {
            memset(p, 0, size)
            p.storeBytes(of: magic, as: UInt32.self)
            p.storeBytes(of: 1, toByteOffset: 4, as: UInt16.self)
        }
        return StartLog(p, mapped: file != nil, now: now.timeIntervalSince1970)
    }

    private init(_ p: UnsafeMutableRawPointer, mapped: Bool, now: Double) {
        bytes = p; self.mapped = mapped
        let next = Int(p.load(fromByteOffset: 6, as: UInt8.self))
        func row(_ back: Int) -> UnsafeMutableRawPointer { p + 64 + ((next + 8 - back) % 8) * 56 }
        slot = row(0)
        let disabled = Self.choose(now, row), last = row(1)
        let receipt = p.advanced(by: 8)
        let hasReceipt = receipt.load(as: UInt64.self) != 0 || receipt.load(fromByteOffset: 8, as: UInt64.self) != 0
        previousRestart = hasReceipt && last.load(fromByteOffset: 16, as: UInt8.self) == End.failed.rawValue
            ? UUID(uuid: receipt.load(as: uuid_t.self)) : nil
        if hasReceipt { memset(receipt, 0, 16) }
        unclean = last.load(fromByteOffset: 17, as: UInt8.self) == 1 && last.load(fromByteOffset: 16, as: UInt8.self) == 0
        givenUp = (1...7).prefix { row($0).load(fromByteOffset: 17, as: UInt8.self) == 1 && row($0).load(fromByteOffset: 16, as: UInt8.self) == End.neverStarted.rawValue }.count
        lock = Mutex(disabled)
        memset(slot, 0, 56)
        slot.storeBytes(of: now, as: Double.self)
        slot.storeBytes(of: disabled.reduce(UInt16(0)) { $0 | $1.bit }, toByteOffset: 18, as: UInt16.self)
        slot.storeBytes(of: 1, toByteOffset: 17, as: UInt8.self) // An empty slot must not count as a crash at the epoch.
        p.storeBytes(of: UInt8((next + 1) % 8), toByteOffset: 6, as: UInt8.self)
    }

    deinit { if mapped { munmap(bytes, Self.size) } else { bytes.deallocate() } }

    private static func choose(_ now: Double, _ row: (Int) -> UnsafeMutableRawPointer) -> Set<Part> {
        var crashes = 0, next = now
        for i in 1...6 {
            let r = row(i), began = r.load(as: Double.self), lived = r.load(fromByteOffset: 8, as: Double.self)
            // The life is counted for two minutes only. After that the next start says how long it was at most: old chats are read slowly,
            // so one that cannot be read ends the helper after minutes, again and again. A part that is tried again after 15 minutes may end it too.
            guard r.load(fromByteOffset: 17, as: UInt8.self) == 1, r.load(fromByteOffset: 16, as: UInt8.self) == 0, lived >= 0,
                  lived < 120 || lived <= next - began && next - began < 1200,
                  (0..<3600).contains(now - began) else { break }
            crashes += 1; next = began
        }
        guard crashes >= 3 else { return [] }
        func off(_ i: Int, _ part: Part) -> Bool { row(i).load(fromByteOffset: 18, as: UInt16.self) & part.bit != 0 }
        var result = Set(Part.allCases.filter { off(1, $0) }), best = 2, winner: Part?
        for part in Part.allCases where !result.contains(part) {
            var hits = 0
            for i in 1...3 where !off(i, part) && row(i).load(fromByteOffset: 20 + 2 * part.rawValue, as: UInt16.self) > 0 { hits += 1 }
            if hits >= best { best = hits; winner = part }
        }
        if let winner { result.insert(winner) } else if crashes == 6 { return Set(Part.allCases) }
        return result
    }

    public var off: Set<Part> { lock.withLock { $0 } }
    @discardableResult public func turnOn() -> Set<Part> {
        lock.withLock { disabled in
            let previous = disabled
            disabled = []
            slot.storeBytes(of: 0, toByteOffset: 18, as: UInt16.self)
            return previous
        }
    }

    public func beat() {
        let d = began.duration(to: .now).components
        recordLife(Double(d.seconds) + Double(d.attoseconds) / 1e18)
    }
    func recordLife(_ seconds: Double) { lock.withLock { _ in slot.storeBytes(of: seconds, toByteOffset: 8, as: Double.self) } }
    package func requestedRestart(_ id: UUID) { lock.withLock { _ in requested = id } }
    public func ended(_ how: End) { ended(how, restarted: false) }
    package func ended(_ how: End, restarted: Bool) {
        lock.withLock { _ in
            if restarted, how == .failed, let requested {
                bytes.storeBytes(of: requested.uuid, toByteOffset: 8, as: uuid_t.self)
            }
            slot.storeBytes(of: how.rawValue, toByteOffset: 16, as: UInt8.self)
        }
    }

    private func count(_ part: Part, _ up: Bool) {
        lock.withLock { _ in
            let offset = 20 + 2 * part.rawValue, n = slot.load(fromByteOffset: offset, as: UInt16.self)
            guard up ? n < UInt16.max : n > 0 else { return }
            slot.storeBytes(of: up ? n + 1 : n - 1, toByteOffset: offset, as: UInt16.self)
        }
    }
    public func begin(_ p: Part) { count(p, true) }
    public func end(_ p: Part) { count(p, false) }
    public func during<T>(_ p: Part, _ f: () async throws -> T) async rethrows -> T {
        begin(p); defer { end(p) }
        return try await f()
    }
}
