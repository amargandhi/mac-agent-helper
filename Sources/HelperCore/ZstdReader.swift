import Darwin
import Foundation

/// Pull reader for regular files (RFC 8878). One owner, on the caller's thread.
/// Read to EOF to check every frame. Only a caller deadline may be resumed. Discard the reader after other errors.
public final class ZstdReader {
    public enum Fault: Error, Equatable, LocalizedError {
        case corrupt, dictionary, limit, checksum, timeout
        // The helper has no AppUI catalogue. Keep an English fallback for command-line readers.
        public var errorDescription: String? { message { _ in nil } }
        public func message(_ say: (String) -> String?) -> String {
            switch self {
            case .corrupt, .checksum: say("Helper.zstd.damaged") ?? "The compressed chat is damaged or incomplete."
            case .dictionary: say("Helper.zstd.dictionary") ?? "This chat needs a Zstandard dictionary. Dictionaries are unsupported."
            case .limit: say("Helper.zstd.limit") ?? "The compressed chat exceeds the reading limit."
            case .timeout: say("Helper.zstd.timeout") ?? "Reading the compressed chat took too long."
            }
        }
    }

    private let file: FileHandle, uptime: () -> Double
    private var allowance = 120.0, deadline = 0.0
    private var skip = 0
    public private(set) var skipped = false
    private let limit: Int
    private var remaining: Int
    package var decoded: Int { limit - remaining }
    // What was read and not used yet lies in one piece, with room for a block that goes on in the next read. Bits are read in steps of 8 bytes, so there are some to spare on both sides.
    private static let chunk = 128 << 10, before = 16
    private let input = UnsafeMutablePointer<UInt8>.allocate(capacity: before + 2 * chunk + 64)
    private var cursor = before, stop = before, seen = false
    private let text = ZstdText()
    private var frame: ZstdBlock?, expected: Int?, hash: XXHash64?
    /// The block that was made last, in the memory of `text`, and how much of it was given out.
    private var block = UnsafePointer<UInt8>(bitPattern: 1)!, count = 0, offset = 0

    public convenience init(_ file: FileHandle, limit: Int = 1 << 30) {
        self.init(file, limit: limit) { ProcessInfo.processInfo.systemUptime }
    }

    init(_ file: FileHandle, limit: Int, uptime: @escaping () -> Double) {
        self.file = file; self.uptime = uptime
        self.limit = max(0, min(limit, 1 << 30))
        remaining = self.limit
        memset(input, 0, Self.before)
    }
    deinit { input.deallocate() }

    /// A size hint for the first frame only. Leave the offset and all checks to the reader.
    public static func declared(_ fd: Int32) -> Int? {
        var bytes = [UInt8](repeating: 0, count: 18)
        let got = pread(fd, &bytes, 18, 0)
        guard got >= 5, bytes.starts(with: [0x28,0xb5,0x2f,0xfd]) else { return nil }
        let flags = Int(bytes[4]), single = flags & 32 != 0
        let start = single ? 5 : 6, at = start + [0, 1, 2, 4][flags & 3]
        let n = [single ? 1 : 0, 2, 4, 8][flags >> 6]
        guard flags & 0x18 == 0, n > 0, got >= at + n, bytes[start..<at].allSatisfy({ $0 == 0 }) else { return nil }
        var size: UInt64 = 0
        for i in 0..<n { size |= UInt64(bytes[at + i]) << (8 * i) }
        return Int(exactly: size + (n == 2 ? 256 : 0))
    }

    private func check(_ end: Double) throws {
        let now = uptime()
        if Task.isCancelled || now >= end { throw CancellationError() }
        if now >= deadline { throw Fault.timeout }
    }

    /// Returns up to one block, or nil only at the end of a complete file.
    public func read(upToCount most: Int, end: Double = .infinity) throws -> Data? {
        guard most > 0 else { return Data() }
        guard try ready(end) else { return nil }
        let n = min(most, count - offset)
        defer { offset += n }
        return Data(bytes: block + offset, count: n)
    }

    /// For scanners that already own a buffer. Never retain the caller's memory.
    public func read(into buffer: UnsafeMutableRawBufferPointer, end: Double = .infinity) throws -> Int {
        guard !buffer.isEmpty, try ready(end) else { return 0 }
        let n = min(buffer.count, count - offset)
        memcpy(buffer.baseAddress!, block + offset, n)
        offset += n
        return n
    }

    /// Run all checks without copying the output. A caller deadline can interrupt and resume this pass.
    public func verify(end: Double) throws {
        while try ready(end) { offset = count }
    }

    private func ready(_ end: Double) throws -> Bool {
        // The caller can sleep, write a batch or parse for minutes between reads.
        deadline = uptime() + allowance
        defer { allowance = deadline - uptime() }
        try check(end)
        while offset == count {
            if skip > 0 {
                guard try have(1) else { throw Fault.corrupt }
                let n = min(skip, stop - cursor)
                cursor += n; skip -= n
                try check(end)
                continue
            }
            if frame == nil {
                guard try have(1) else {
                    guard seen else { throw Fault.corrupt }
                    return false
                }
                let magic = try number(4)
                if (0x184D2A50...0x184D2A5F).contains(magic) {
                    skip = try number(4); skipped = true
                    seen = true
                    try check(end)
                    continue
                }
                guard magic == 0xFD2FB528 else { throw Fault.corrupt }
                try header()
            }
            guard let frame else { throw Fault.corrupt }
            let h = try number(3), size = h >> 3
            guard size <= frame.maximum else { throw Fault.corrupt }
            let room = min(remaining, frame.maximum)
            let next = frame.next, made: Int
            switch (h >> 1) & 3 {
            case 0:
                guard size <= room else { throw Fault.limit }
                memcpy(next, try bytes(size), size); made = size
            case 1:
                guard size <= room else { throw Fault.limit }
                memset(next, Int32(try number(1)), size); made = size
            case 2: made = try frame.expand(bytes(size), size, room: room)
            default: throw Fault.corrupt
            }
            block = UnsafePointer(next); count = made; offset = 0
            remaining -= made
            frame.made(made)
            if let expected, frame.total > expected { throw Fault.corrupt }
            hash?.add(UnsafeRawBufferPointer(start: next, count: made))
            if h & 1 == 1 {
                if let expected, expected != frame.total { throw Fault.corrupt }
                if let hash, try number(4) != hash.finish() { throw Fault.checksum }
                self.frame = nil; seen = true
            }
            try check(end)
        }
        return true
    }

    private func header() throws {
        let flags = try number(1), single = flags & 32 != 0
        guard flags & 8 == 0 else { throw Fault.corrupt }
        var window = 0
        if !single {
            let w = try number(1), base = 1024 << (w >> 3)
            window = base + (base >> 3) * (w & 7)
        }
        guard try number([0, 1, 2, 4][flags & 3]) == 0 else { throw Fault.dictionary }
        let n = [single ? 1 : 0, 2, 4, 8][flags >> 6]
        expected = nil
        if n > 0 {
            let size = try number(n) + (n == 2 ? 256 : 0)
            guard size <= remaining else { throw Fault.limit }
            expected = size
            if single { window = size }
        }
        guard window <= 64 << 20 else { throw Fault.limit }
        frame = ZstdBlock(window: window, text: text)
        hash = flags & 4 == 0 ? nil : XXHash64()
    }

    /// True when `n` more bytes are there, all in one piece. 128 KB at most.
    private func have(_ n: Int) throws -> Bool {
        while stop - cursor < n {
            if cursor > Self.before { memmove(input + Self.before, input + cursor, stop - cursor); stop -= cursor - Self.before; cursor = Self.before }
            let more = try autoreleasepool { () -> Int in
                guard let d = try file.read(upToCount: Self.chunk), !d.isEmpty else { return 0 }
                d.copyBytes(to: input + stop, count: d.count); return d.count
            }
            guard more > 0 else { return false }
            stop += more
        }
        return true
    }
    private func number(_ n: Int) throws -> Int {
        guard try have(n) else { throw Fault.corrupt }
        var x: UInt64 = 0
        for i in 0..<n { x |= UInt64(input[cursor]) << (8 * i); cursor += 1 }
        guard let result = Int(exactly: x) else { throw Fault.limit }
        return result
    }
    /// Good until something is read again.
    private func bytes(_ n: Int) throws -> UnsafePointer<UInt8> {
        guard try have(n) else { throw Fault.corrupt }
        defer { cursor += n }
        return UnsafePointer(input + cursor)
    }
}

/// The low 32 bits of XXH64, seed zero. A stripe may straddle two blocks.
private struct XXHash64 {
    private static let p1: UInt64 = 11400714785074694791, p2: UInt64 = 14029467366897019727
    private static let p3: UInt64 = 1609587929392839161, p4: UInt64 = 9650029242287828579, p5: UInt64 = 2870177450012600261
    private var a = XXHash64.p1 &+ XXHash64.p2, b = XXHash64.p2, c: UInt64 = 0, d = 0 &- XXHash64.p1
    private var tail = [UInt8](), size: UInt64 = 0
    private static func rotate(_ x: UInt64, _ n: Int) -> UInt64 { (x << n) | (x >> (64 - n)) }
    private static func mix(_ acc: UInt64, _ word: UInt64) -> UInt64 { rotate(acc &+ (word &* p2), 31) &* p1 }
    private mutating func stripe(_ bytes: UnsafeRawBufferPointer, _ i: Int) {
        func word(_ at: Int) -> UInt64 { UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt64.self)) }
        a = Self.mix(a, word(i)); b = Self.mix(b, word(i + 8))
        c = Self.mix(c, word(i + 16)); d = Self.mix(d, word(i + 24))
    }
    mutating func add(_ bytes: UnsafeRawBufferPointer) {
        size += UInt64(bytes.count)
        var i = 0
        if !tail.isEmpty {
            i = min(32 - tail.count, bytes.count); tail.append(contentsOf: bytes.prefix(i))
            guard tail.count == 32 else { return }
            let full = tail; tail = []
            full.withUnsafeBytes { stripe($0, 0) }
        }
        while i + 32 <= bytes.count { stripe(bytes, i); i += 32 }
        tail.append(contentsOf: bytes[i...])
    }
    func finish() -> Int {
        var h = Self.p5
        if size >= 32 {
            h = Self.rotate(a, 1) &+ Self.rotate(b, 7) &+ Self.rotate(c, 12) &+ Self.rotate(d, 18)
            for x in [a, b, c, d] { h = ((h ^ Self.mix(0, x)) &* Self.p1) &+ Self.p4 }
        }
        h &+= size
        tail.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var i = 0
            while i + 8 <= raw.count {
                h ^= Self.mix(0, UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)))
                h = (Self.rotate(h, 27) &* Self.p1) &+ Self.p4; i += 8
            }
            if i + 4 <= raw.count {
                h ^= UInt64(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt32.self))) &* Self.p1
                h = (Self.rotate(h, 23) &* Self.p2) &+ Self.p3; i += 4
            }
            while i < raw.count { h ^= UInt64(raw[i]) &* Self.p5; h = Self.rotate(h, 11) &* Self.p1; i += 1 }
        }
        h = (h ^ (h >> 33)) &* Self.p2; h = (h ^ (h >> 29)) &* Self.p3
        return Int(UInt32(truncatingIfNeeded: h ^ (h >> 32)))
    }
}
