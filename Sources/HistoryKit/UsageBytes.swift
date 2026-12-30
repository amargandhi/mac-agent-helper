import Foundation

/// Walks one line of JSON without building it. A chat line can be megabytes of text around a dozen numbers,
/// so values nobody asked for are stepped over by looking for their closing quote.
struct UsageBytes {
    let p: UnsafePointer<UInt8>, end: Int

    /// The name of a member, where it stands in the line. Most names are looked at once and passed over, so no text is made of them.
    struct Key: ExpressibleByStringLiteral, Equatable {
        let p: UnsafePointer<UInt8>, n: Int
        @inline(__always) init(_ p: UnsafePointer<UInt8>, _ n: Int) { self.p = p; self.n = n }
        @inline(__always) init(stringLiteral s: StaticString) { p = s.utf8Start; n = s.utf8CodeUnitCount }
        @inline(__always) static func == (a: Key, b: Key) -> Bool { a.n == b.n && memcmp(a.p, b.p, a.n) == 0 }
        @inline(__always) static func ~= (a: Key, b: Key) -> Bool { a == b }
        var text: String { String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self) }
    }

    @inline(__always) private func gap(_ i: Int) -> Int { var i = i; while i < end, p[i] == 32 || p[i] == 9 || p[i] == 10 || p[i] == 13 { i += 1 }; return i }

    /// `i` is the opening quote. Returns the place after the closing one, or -1.
    /// There is always a byte before a text: whatever it is in begins with one.
    private func pastString(_ i: Int) -> Int { LineSigns.quote(p, i + 1, end).map { $0 + 1 } ?? -1 }
    private func pastValue(_ i: Int) -> Int {
        guard i < end else { return -1 }
        if p[i] == 34 { return pastString(i) }
        var i = i, depth = 0
        while i < end {
            switch p[i] {
            case 34: i = pastString(i); if i < 0 { return -1 }; if depth == 0 { return i }; continue
            case 123, 91: depth += 1
            case 125, 93: if depth == 0 { return i }; depth -= 1; if depth == 0 { return i + 1 }
            case 44 where depth == 0, 32 where depth == 0, 10 where depth == 0, 13 where depth == 0, 9 where depth == 0: return i
            default: break
            }
            i += 1
        }
        return -1
    }
    /// Only on a reader's writable buffer. Keep every offset, including the end of an unfinished line.
    static func scrub(_ buffer: UnsafeMutablePointer<UInt8>, _ count: Int) -> UsageBytes? {
        let b = UsageBytes(p: buffer, end: count), key: StaticString = #""credential""#
        var from = 0
        while let hit = find(key, b.p + from, count - from) {
            let start = from + hit
            from = start + key.utf8CodeUnitCount
            if start > 0 && buffer[start - 1] == 92 { continue }
            let colon = b.gap(from)
            guard colon < count, buffer[colon] == 58 else { continue }
            let i = b.gap(colon + 1), end = b.pastValue(i)
            guard end > i else { return nil }
            let after = b.gap(end)
            guard after < count, buffer[after] == 44 || buffer[after] == 125 else { return nil }
            memset(buffer + i, 32, end - i)
            if end - i < 4 { buffer[i] = 48 }
            else { let null: StaticString = "null"; memcpy(buffer + i, null.utf8Start, 4) }
            from = end
        }
        return b
    }

    /// Calls `body` for each member of the object at `i`. False if it is not one whole object.
    @discardableResult func each(_ start: Int = 0, _ body: (_ key: Key, _ value: Int, _ end: Int) -> Void) -> Bool { members(start, body) >= 0 }
    /// True when the bytes are one finished object and nothing else, so a half-written last line is left for later.
    func isWhole(_ body: (_ key: Key, _ value: Int, _ end: Int) -> Void = { _, _, _ in }) -> Bool { let e = members(0, body); return e >= 0 && gap(e) == end }

    private func members(_ start: Int, _ body: (Key, Int, Int) -> Void) -> Int {
        guard start >= 0 else { return -1 }
        var i = gap(start); guard i < end, p[i] == 123 else { return -1 }
        i = gap(i + 1); if i < end, p[i] == 125 { return i + 1 }
        while i < end, p[i] == 34 {
            let e = pastString(i); guard e > 0 else { return -1 }
            let key = Key(p + i + 1, e - i - 2)
            i = gap(e); guard i < end, p[i] == 58 else { return -1 }
            i = gap(i + 1); let v = pastValue(i); guard v > i else { return -1 }
            body(key, i, v); i = gap(v); guard i < end else { return -1 }
            if p[i] == 125 { return i + 1 }
            guard p[i] == 44 else { return -1 }; i = gap(i + 1)
        }
        return -1
    }
    /// Calls `body` with the start of each item of the list at `i`.
    func items(_ start: Int, _ body: (Int) -> Void) {
        guard start >= 0, start < end, p[start] == 91 else { return }
        var i = gap(start + 1)
        while i < end, p[i] != 93 { let v = pastValue(i); guard v > i else { return }; body(i); i = gap(v); if i < end, p[i] == 44 { i = gap(i + 1) } }
    }

    func text(_ a: Int, _ b: Int) -> String? {
        guard b - a >= 2, p[a] == 34 else { return nil }
        let raw = UnsafeBufferPointer(start: p + a + 1, count: b - a - 2)
        guard memchr(p + a + 1, 92, raw.count) != nil else { return String(decoding: raw, as: UTF8.self) }
        return try? JSONSerialization.jsonObject(with: Data(bytes: p + a, count: b - a), options: .fragmentsAllowed) as? String
    }
    /// A count. Anything negative, fractional or absurd is not one.
    func count(_ a: Int, _ b: Int) -> Int? {
        guard b > a, b - a <= 12 else { return nil }
        var n = 0; for i in a..<b { guard p[i] >= 48, p[i] <= 57 else { return nil }; n = n * 10 + Int(p[i] - 48) }; return n
    }
    /// A figure that may have a decimal point. Anything negative or absurd is not one.
    func number(_ a: Int, _ b: Int) -> Double? {
        guard b > a, b - a <= 24, p[a] >= 48, p[a] <= 57, let d = Double(String(decoding: UnsafeBufferPointer(start: p + a, count: b - a), as: UTF8.self)), d.isFinite else { return nil }; return d
    }
    func isNull(_ a: Int, _ b: Int) -> Bool { b - a == 4 && p[a] == 110 }
    func has(_ t: StaticString) -> Bool { Self.find(t, p, end) != nil }
    func isFalse(_ a: Int, _ b: Int) -> Bool { b - a == 5 && p[a] == 102 }
    func isTrue(_ a: Int, _ b: Int) -> Bool { b - a == 4 && p[a] == 116 }
    func isObject(_ a: Int) -> Bool { a >= 0 && a < end && p[a] == 123 }          // -1 stands for a value that was not there

    /// 2026-12-26T03:00:00.123Z, or with +01:00 at the end. Whole milliseconds, cut and not rounded: a reply just before
    /// midnight must not move to the next day and its price.
    func time(_ a: Int, _ b: Int) -> Double? {
        guard b - a >= 22, p[a] == 34, p[a + 11] == 84 else { return nil }
        func two(_ i: Int) -> Int { Int(p[a + 1 + i]) * 10 + Int(p[a + 2 + i]) - 528 }
        func digits(_ at: [Int]) -> Bool { at.allSatisfy { p[a + 1 + $0] >= 48 && p[a + 1 + $0] <= 57 } }
        for i in [0, 1, 2, 3, 5, 6, 8, 9, 11, 12, 14, 15, 17, 18] where p[a + 1 + i] < 48 || p[a + 1 + i] > 57 { return nil }
        let y = two(0) * 100 + two(2), m = two(5), d = two(8); guard (1...12).contains(m), d >= 1, two(11) < 24, two(14) < 60, two(17) <= 60, p[a + 5] == 45, p[a + 8] == 45, p[a + 14] == 58, p[a + 17] == 58,
              d <= [31, y % 4 == 0 && (y % 100 != 0 || y % 400 == 0) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1] else { return nil }          // 31 February is no day
        var ms = 0, scale = 100, i = 19                       // places are counted from the first digit of the year
        if p[a + 1 + i] == 46 { i += 1; while a + 1 + i < b - 1, digits([i]) { ms += Int(p[a + 1 + i] - 48) * scale; scale /= 10; i += 1 } }
        var off = 0; let left = b - 2 - a - i
        switch p[a + 1 + i] {
        case 90 where left == 1: break
        case 43 where left == 6 && digits([i + 1, i + 2, i + 4, i + 5]), 45 where left == 6 && digits([i + 1, i + 2, i + 4, i + 5]): off = (two(i + 1) * 60 + two(i + 4)) * (p[a + 1 + i] == 43 ? 60 : -60)
        default: return nil
        }
        // Days since 1970 in the Gregorian calendar, counting years from March.
        let yy = m <= 2 ? y - 1 : y, era = yy / 400, yoe = yy - era * 400, doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let days = era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
        return Double(days * 86400 + two(11) * 3600 + two(14) * 60 + two(17) - off) + Double(ms) / 1000
    }

    static func time(_ s: String) -> Double? { var b = Array("\"\(s)\"".utf8); let n = b.count; return b.withUnsafeMutableBufferPointer { UsageBytes(p: UnsafePointer($0.baseAddress!), end: n).time(0, n) } }

    static func find(_ marker: StaticString, _ p: UnsafePointer<UInt8>, _ n: Int) -> Int? {
        LineSigns.find(marker.utf8Start, marker.utf8CodeUnitCount, p, n)
    }
}
