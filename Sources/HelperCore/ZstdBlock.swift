import Darwin

/// RFC 8878 sections 3.1.1.3 and 4. State belongs to one frame. No dictionary.
/// Everything is decoded in place: the text of a frame lies in one straight piece of memory, so a match is a plain copy.
/// The memory has room to spare on both sides, so copies and bit reads go in steps of 8 and 16 bytes past what is asked for. Every length is checked before.
private let damaged = ZstdReader.Fault.corrupt

/// The text of a frame: what a match can still reach, and the block that was made last. Kept from frame to frame.
final class ZstdText {
    static let slack = 64
    private(set) var p = UnsafeMutablePointer<UInt8>.allocate(capacity: 0)
    /// The literals of one block.
    let words = UnsafeMutablePointer<UInt8>.allocate(capacity: ZstdBlock.largest + slack)
    private var size = 0
    var filled = 0
    deinit { p.deallocate(); words.deallocate() }
    /// Room for one more block. All of it is asked for at once, a quarter more than the window, and macOS gives each page when something is written on it.
    /// When it is full the oldest text is dropped.
    func reserve(_ block: Int, window: Int) {
        if filled + block + Self.slack <= size { return }
        let most = window + max(window / 4, 512 << 10) + block + Self.slack
        if size >= most { memmove(p, p + filled - window, window); filled = window; return }
        let q = UnsafeMutablePointer<UInt8>.allocate(capacity: most)
        memcpy(q, p, filled); p.deallocate(); p = q; size = most
    }
}

final class ZstdBlock {
    static let largest = 128 << 10
    private let window: Int, text: ZstdText
    private(set) var total = 0                             // finished before the block that is being made
    private var o1 = 1, o2 = 4, o3 = 8
    private var literals = FSE(), matches = FSE(), distances = FSE(), tree = Huffman()
    var maximum: Int { min(window, Self.largest) }
    init(window: Int, text: ZstdText) { self.window = window; self.text = text; text.filled = 0 }

    /// Where the next block goes. `made` says how long it was.
    var next: UnsafeMutablePointer<UInt8> { text.reserve(maximum, window: window); return text.p + text.filled }
    func made(_ n: Int) { total += n; text.filled += n }

    /// `bytes`: one compressed block, with 8 readable bytes before it and 8 after it. `room` is `maximum` at most. Returns how long the text at `next` is.
    func expand(_ bytes: UnsafePointer<UInt8>, _ size: Int, room: Int) throws -> Int {
        let base = next, most = maximum
        var source = Source(bytes: bytes, end: size)
        let words = UnsafePointer(text.words), letters = try source.text(&tree, limit: most, into: text.words)
        guard letters <= room else { throw ZstdReader.Fault.limit }
        var count = try source.take(1)
        if count == 0 {
            guard source.left == 0 else { throw damaged }
            memcpy(base, words, letters); return letters
        }
        if count == 255 { count = try source.take(2) + 0x7F00 }
        else if count >= 128 { count = try ((count - 128) << 8) + source.take(1) }
        guard count > 0, count <= (most - letters) / 3 else { throw damaged }
        guard count <= (room - letters) / 3 else { throw ZstdReader.Fault.limit }
        let modes = try source.take(1)
        guard modes & 3 == 0 else { throw damaged }
        try source.table(&literals, mode: modes >> 6, maxSymbol: 35, log: 9, FSE.ll)
        try source.table(&distances, mode: (modes >> 4) & 3, maxSymbol: 31, log: 8, FSE.of)
        try source.table(&matches, mode: (modes >> 2) & 3, maxSymbol: 52, log: 9, FSE.ml)

        var stream = try ReverseBits(bytes, source.at, size)
        var l = try stream.read(literals.log), o = try stream.read(distances.log), m = try stream.read(matches.log)
        var out = 0, at = 0, o1 = o1, o2 = o2, o3 = o3
        let reach = total, window = window
        try literals.states.withUnsafeBufferPointer { ls in try distances.states.withUnsafeBufferPointer { os in try matches.states.withUnsafeBufferPointer { ms in
            var i = 0
            while i < count {
                i += 1
                // A state is never higher than its table is long: the tables are made that way.
                let ll = ls[l], of = os[o], ml = ms[m]
                stream.load(); let value = Int(of.base) + stream.part(Int(of.extra)), length = Int(ml.base) + stream.part(Int(ml.extra))
                stream.load(); let n = Int(ll.base) + stream.part(Int(ll.extra))
                guard stream.left >= 0, n <= letters - at, n + length <= most - out else { throw damaged }
                guard n + length <= room - out else { throw ZstdReader.Fault.limit }
                if i < count {
                    l = Int(ll.next) + stream.part(Int(ll.bits)); m = Int(ml.next) + stream.part(Int(ml.bits)); o = Int(of.next) + stream.part(Int(of.bits))
                    guard stream.left >= 0 else { throw damaged }
                }
                let distance: Int
                if value > 3 { distance = value - 3; o3 = o2; o2 = o1; o1 = distance }
                else {
                    let code = value + (n == 0 ? 1 : 0)
                    if code == 1 { distance = o1 }
                    else if code == 2 { distance = o2; o2 = o1; o1 = distance }
                    else { distance = code == 3 ? o3 : o1 - 1; o3 = o2; o2 = o1; o1 = distance }
                }
                var to = base + out
                Self.copy(to, words + at, n); at += n; to += n; out += n
                guard distance > 0, distance <= window, distance <= reach + out else { throw damaged }
                if distance >= 16 { Self.copy(to, UnsafePointer(to) - distance, length) } else { Self.near(to, distance, length) }
                out += length
            }
        } } }
        guard stream.left == 0, letters - at <= room - out else { throw damaged }
        self.o1 = o1; self.o2 = o2; self.o3 = o3
        memcpy(base + out, words + at, letters - at)
        return out + letters - at
    }

    /// 16 bytes at a time, up to 15 too many. The two places are at least 16 bytes apart, or the words of the block.
    @inline(__always) private static func copy(_ to: UnsafeMutablePointer<UInt8>, _ from: UnsafePointer<UInt8>, _ n: Int) {
        var i = 0
        repeat { UnsafeMutableRawPointer(to + i).storeBytes(of: UnsafeRawPointer(from + i).loadUnaligned(as: SIMD16<UInt8>.self), as: SIMD16<UInt8>.self); i += 16 } while i < n
    }
    /// A match may overlap itself, even at distance one. After 16 bytes the same signs also stand a multiple of the distance back.
    private static func near(_ to: UnsafeMutablePointer<UInt8>, _ distance: Int, _ n: Int) {
        let first = min(n, 16); for i in 0..<first { to[i] = to[i - distance] }
        guard n > 16 else { return }
        let far = distance * ((15 + distance) / distance)
        // The bytes before `to` that such a step needs may not be there, so it begins where they are.
        var i = 16; while i < min(n, far) { to[i] = to[i - distance]; i += 1 }
        if i < n { copy(to + i, UnsafePointer(to) + i - far, n - i) }
    }
}

/// Header fields advance from the front. Entropy streams run backwards from a one-bit marker.
private struct Source {
    let bytes: UnsafePointer<UInt8>, end: Int
    var at = 0
    var left: Int { end - at }
    init(bytes: UnsafePointer<UInt8>, end: Int) { self.bytes = bytes; self.end = end }
    mutating func take(_ n: Int) throws -> Int {
        guard n <= left else { throw damaged }
        var x = 0
        for i in 0..<n { x |= Int(bytes[at]) << (8 * i); at += 1 }
        return x
    }

    /// Returns how many there are.
    mutating func text(_ tree: inout Huffman, limit: Int, into result: UnsafeMutablePointer<UInt8>) throws -> Int {
        let first = try take(1), kind = first & 3, format = (first >> 2) & 3
        if kind < 2 {
            let n = format & 1 == 0 ? first >> 3 : (first >> 4) + ((try take(format == 1 ? 1 : 2)) << 4)
            guard n <= limit else { throw damaged }
            if kind == 1 { memset(result, Int32(try take(1)), n); return n }
            guard n <= left else { throw damaged }
            memcpy(result, bytes + at, n); at += n
            return n
        }
        let bits = format < 2 ? 10 : format == 2 ? 14 : 18
        let header = try (first >> 4) + (take(format < 2 ? 2 : format + 1) << 4)
        let n = header & ((1 << bits) - 1), size = header >> bits
        guard n <= limit, size <= left else { throw damaged }
        let end = at + size
        if kind == 2 { tree = try Huffman(&self, end) }
        guard at < end, tree.log > 0 else { throw damaged }
        if format == 0 { try tree.decode(bytes, at, end, n, result) }
        else {
            guard n >= 6, end - at >= 6 else { throw damaged }
            let a = try take(2), b = try take(2), c = try take(2), part = (n + 3) / 4, s = at
            guard a + b + c <= end - at else { throw damaged }
            try tree.decode(bytes, (s, s + a, s + a + b, s + a + b + c, end), part, n - part * 3, result)
        }
        at = end
        return n
    }

    mutating func table(_ table: inout FSE, mode: Int, maxSymbol: Int, log: Int, _ standard: FSE) throws {
        switch mode {
        case 0: table = standard
        case 1:
            let symbol = try take(1)
            guard symbol <= maxSymbol else { throw damaged }
            table = FSE(only: symbol, standard.kind)
        case 2: let (counts, log) = try distribution(maxSymbol, log, end); table = FSE(counts, log, standard.kind)
        default: guard !table.states.isEmpty else { throw damaged }
        }
    }

    /// Normalised frequencies. Each count uses one of two widths. A zero can start a run of absent symbols.
    mutating func distribution(_ maxSymbol: Int, _ maxLog: Int, _ end: Int) throws -> ([Int], Int) {
        var bit = at * 8
        let bytes = bytes
        func read(_ n: Int) throws -> Int {
            guard bit + n <= end * 8 else { throw damaged }
            let x = UnsafeRawPointer(bytes + bit >> 3).loadUnaligned(as: UInt32.self) >> UInt32(bit & 7)
            bit += n; return Int(x) & ((1 << n) - 1)
        }
        let log = try read(4) + 5
        guard log <= maxLog else { throw damaged }
        var remaining = 1 << log, counts = [Int](); counts.reserveCapacity(maxSymbol + 1)
        while remaining > 0 {
            guard counts.count <= maxSymbol else { throw damaged }
            let width = highBit(remaining + 1), cut = (2 << width) - 2 - remaining
            var v = try read(width)
            if v >= cut { v = try v + (read(1) << width); if v >= 1 << width { v -= cut } }
            let count = v - 1
            guard count <= remaining else { throw damaged }
            counts.append(count); remaining -= abs(count)
            if count == 0 {
                var skip: Int
                repeat {
                    skip = try read(2)
                    guard counts.count + skip <= maxSymbol else { throw damaged }
                    counts.append(contentsOf: repeatElement(0, count: skip))
                } while skip == 3
            }
        }
        at = (bit + 7) / 8
        return (counts, log)
    }
}

private func highBit(_ n: Int) -> Int { Int.bitWidth - 1 - n.leadingZeroBitCount }

/// The next bits are at the top of `word`. A load gives 57 of them at least. It may reach before the stream, where 8 bytes can always be read:
/// `left` then falls below zero, and whoever reads looks at that before the bits are used.
private struct ReverseBits {
    let start: UnsafePointer<UInt8>
    var left: Int, word: UInt64 = 0
    init(_ bytes: UnsafePointer<UInt8>, _ from: Int, _ end: Int) throws {
        guard from < end, bytes[end - 1] != 0 else { throw damaged }
        start = bytes + from
        left = (end - 1 - from) * 8 + highBit(Int(bytes[end - 1]))
    }
    @inline(__always) mutating func load() {
        // Below zero nothing more is read. Everything is over anyway.
        let e = (max(left, 0) + 7) >> 3
        word = UnsafeRawPointer(start + e - 8).loadUnaligned(as: UInt64.self) &<< UInt64(truncatingIfNeeded: e * 8 - max(left, 0))
    }
    /// Without a load.
    @inline(__always) mutating func part(_ n: Int) -> Int {
        let x = (word &>> 1) &>> UInt64(truncatingIfNeeded: 63 - n)
        word = word &<< UInt64(truncatingIfNeeded: n); left -= n; return Int(truncatingIfNeeded: x)
    }
    mutating func read(_ n: Int) throws -> Int {
        guard n <= left else { throw damaged }
        load(); return part(n)
    }
}

/// RFC 8878 predefined sequence distributions and the same spread for transmitted tables.
private struct FSE {
    enum Kind { case literals, matches, distances, plain }
    /// 8 bytes: what the symbol stands for, how many bits are added to it, and where to go next.
    struct State { var base: UInt32, extra: UInt8, bits: UInt8, next: UInt16 }
    static let ll = FSE([4,3,2,2,2,2,2,2,2,2,2,2,2,1,1,1,2,2,2,2,2,2,2,2,2,3,2,1,1,1,1,1,-1,-1,-1,-1], 6, .literals)
    static let of = FSE([1,1,1,1,1,1,2,2,2,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,-1,-1,-1,-1,-1], 5, .distances)
    static let ml = FSE([1,4,3,2,2,2,2,2,2] + Array(repeating: 1, count: 37) + Array(repeating: -1, count: 7), 6, .matches)
    private static func lengths(_ first: UInt32, _ fixed: Int, _ extra: [UInt8]) -> [(UInt32, UInt8)] {
        var n = first; return (Array(repeating: 0, count: fixed) + extra).map { b in defer { n += 1 << UInt32(b) }; return (n, b) }
    }
    private static let of0 = (0..<32).map { (UInt32(1) << UInt32($0), UInt8($0)) }
    private static let ll0 = lengths(0, 16, [1,1,1,1,2,2,3,3,4,6,7,8,9,10,11,12,13,14,15,16])
    private static let ml0 = lengths(3, 32, [1,1,1,1,2,2,3,3,4,4,5,7,8,9,10,11,12,13,14,15,16])
    private static let plain = (0..<256).map { (UInt32($0), UInt8(0)) }
    private static func meaning(_ k: Kind) -> [(UInt32, UInt8)] { switch k { case .literals: ll0; case .matches: ml0; case .distances: of0; case .plain: plain } }

    var log = 0, states = [State](), kind = Kind.plain
    init() {}
    init(only symbol: Int, _ kind: Kind) { self.kind = kind; let m = Self.meaning(kind)[symbol]; states = [State(base: m.0, extra: m.1, bits: 0, next: 0)] }
    init(_ counts: [Int], _ log: Int, _ kind: Kind) {
        self.log = log; self.kind = kind; let means = Self.meaning(kind)
        let size = 1 << log, step = (size >> 1) + (size >> 3) + 3
        var top = size, pos = 0, symbols = [UInt8](repeating: 0, count: size), next = counts
        for i in counts.indices where counts[i] == -1 { top -= 1; symbols[top] = UInt8(i); next[i] = 1 }
        for i in counts.indices where counts[i] > 0 {
            for _ in 0..<counts[i] {
                symbols[pos] = UInt8(i)
                repeat { pos = (pos + step) & (size - 1) } while pos >= top
            }
        }
        states.reserveCapacity(size)
        for s in symbols {
            let n = next[Int(s)], bits = log - highBit(n), m = means[Int(s)]
            states.append(State(base: m.0, extra: m.1, bits: UInt8(bits), next: UInt16((n << bits) - size)))
            next[Int(s)] += 1
        }
    }
}

private struct Huffman {
    /// The sign in the low byte, how many bits it takes in the high one.
    var log = 0, lookup = [UInt16]()
    init() {}
    init(_ source: inout Source, _ end: Int) throws {
        guard source.at < end else { throw damaged }
        let h = try source.take(1)
        var weights = [Int](); weights.reserveCapacity(256)
        if h >= 128 {
            let n = h - 127
            guard (n + 1) / 2 <= end - source.at else { throw damaged }
            while weights.count < n {
                let v = try source.take(1)
                weights.append(v >> 4)
                if weights.count < n { weights.append(v & 15) }
            }
        } else {
            let stop = source.at + h
            guard stop <= end else { throw damaged }
            let (counts, log) = try source.distribution(11, 6, stop), table = FSE(counts, log, .plain)
            var stream = try ReverseBits(source.bytes, source.at, stop)
            var first = try stream.read(table.log), second = try stream.read(table.log)
            // Two interleaved states. The first transition that would overrun the
            // stream terminates it, leaving one final symbol in the other state.
            while true {
                let state = table.states[first]
                weights.append(Int(state.base))
                guard weights.count < 255 else { throw damaged }
                if Int(state.bits) > stream.left { weights.append(Int(table.states[second].base)); break }
                first = try Int(state.next) + stream.read(Int(state.bits)); swap(&first, &second)
            }
            source.at = stop
        }
        var sum = 0
        for w in weights {
            guard w <= 11 else { throw damaged }
            if w > 0 { sum += 1 << (w - 1) }
        }
        guard (1..<2048).contains(sum) else { throw damaged }
        log = highBit(sum) + 1
        let last = (1 << log) - sum
        guard last.nonzeroBitCount == 1 else { throw damaged }
        weights.append(highBit(last) + 1)
        let ones = weights.reduce(0) { $0 + ($1 == 1 ? 1 : 0) }
        guard ones >= 2, ones.isMultiple(of: 2) else { throw damaged }
        lookup.reserveCapacity(1 << log)
        for weight in 1...log {
            for i in weights.indices where weights[i] == weight {
                lookup.append(contentsOf: repeatElement(UInt16(i) | UInt16(log + 1 - weight) << 8, count: 1 << (weight - 1)))
            }
        }
    }
    @inline(__always) private static func one(_ s: inout ReverseBits, _ table: UnsafePointer<UInt16>, _ shift: UInt64) -> UInt8 {
        let c = table[Int(truncatingIfNeeded: s.word &>> shift)], n = Int(c &>> 8)
        s.word = s.word &<< UInt64(truncatingIfNeeded: n); s.left -= n; return UInt8(truncatingIfNeeded: c)
    }
    func decode(_ bytes: UnsafePointer<UInt8>, _ start: Int, _ end: Int, _ n: Int, _ output: UnsafeMutablePointer<UInt8>) throws {
        var s = try ReverseBits(bytes, start, end); let shift = UInt64(64 - log)
        try lookup.withUnsafeBufferPointer { try Self.rest(&s, $0.baseAddress!, shift, output, 0, n) }
        guard s.left == 0 else { throw damaged }
    }
    /// Five signs of eleven bits at most in each load.
    private static func rest(_ s: inout ReverseBits, _ t: UnsafePointer<UInt16>, _ shift: UInt64, _ out: UnsafeMutablePointer<UInt8>, _ from: Int, _ n: Int) throws {
        var i = from
        while i + 5 <= n { s.load(); for k in 0..<5 { out[i + k] = one(&s, t, shift) }; i += 5; guard s.left >= 0 else { throw damaged } }
        if i < n { s.load(); while i < n { out[i] = one(&s, t, shift); i += 1 } }
        guard s.left >= 0 else { throw damaged }
    }
    /// Four streams side by side, which the processor works on at once.
    func decode(_ bytes: UnsafePointer<UInt8>, _ at: (Int, Int, Int, Int, Int), _ part: Int, _ last: Int, _ output: UnsafeMutablePointer<UInt8>) throws {
        guard last >= 0 else { throw damaged }
        var a = try ReverseBits(bytes, at.0, at.1), b = try ReverseBits(bytes, at.1, at.2), c = try ReverseBits(bytes, at.2, at.3), d = try ReverseBits(bytes, at.3, at.4)
        let shift = UInt64(64 - log), p = output, q = output + part, r = output + 2 * part, s = output + 3 * part
        try lookup.withUnsafeBufferPointer { table in
            let t = table.baseAddress!; var i = 0
            while i + 5 <= last {
                a.load(); b.load(); c.load(); d.load()
                p[i] = Self.one(&a, t, shift); q[i] = Self.one(&b, t, shift); r[i] = Self.one(&c, t, shift); s[i] = Self.one(&d, t, shift)
                p[i + 1] = Self.one(&a, t, shift); q[i + 1] = Self.one(&b, t, shift); r[i + 1] = Self.one(&c, t, shift); s[i + 1] = Self.one(&d, t, shift)
                p[i + 2] = Self.one(&a, t, shift); q[i + 2] = Self.one(&b, t, shift); r[i + 2] = Self.one(&c, t, shift); s[i + 2] = Self.one(&d, t, shift)
                p[i + 3] = Self.one(&a, t, shift); q[i + 3] = Self.one(&b, t, shift); r[i + 3] = Self.one(&c, t, shift); s[i + 3] = Self.one(&d, t, shift)
                p[i + 4] = Self.one(&a, t, shift); q[i + 4] = Self.one(&b, t, shift); r[i + 4] = Self.one(&c, t, shift); s[i + 4] = Self.one(&d, t, shift)
                i += 5
                guard a.left | b.left | c.left | d.left >= 0 else { throw damaged }
            }
            try Self.rest(&a, t, shift, p, i, part); try Self.rest(&b, t, shift, q, i, part); try Self.rest(&c, t, shift, r, i, part); try Self.rest(&d, t, shift, s, i, last)
        }
        guard a.left == 0, b.left == 0, c.left == 0, d.left == 0 else { throw damaged }
    }
}
