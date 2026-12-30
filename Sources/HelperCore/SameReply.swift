import Foundation

/// The picture one Mac asks another for every minute. Usually only a few figures and moments move, so send just those, in the order of the last picture.
/// A moment that was not read anew does not move, so an old reading never looks fresh. The mark checks the whole picture, down to the last byte.
/// An older helper does not know `moved` and answers as before.
public enum SameReply {
    private static let most = 4096
    public static func pack(_ d: Data, before: (mark: String, data: Data)?) -> JSONValue? {
        guard d.count <= SmallReply.most else { return nil }
        guard let before, let text = moved(d, from: before.data) else { return SmallReply.pack(d, before: before) }
        if text.utf8.count > 300, let v = SmallReply.pack(d, before: before), let z = v["packed"]?.string, z.utf8.count < text.utf8.count { return v }
        return .object(["moved": .string(text), "mark": .string(SmallReply.mark(d))])
    }
    public static func isMoved(_ v: JSONValue) -> Bool { v["moved"]?.string != nil }
    public static func unpack(_ v: JSONValue, before: (mark: String, data: Data)?) -> (mark: String, data: Data, isCalm: Bool)? {
        if let text = v["moved"]?.string {
            guard let before, let mark = v["mark"]?.string, let r = apply(text, to: before.data), SmallReply.mark(r.data) == mark else { return nil }
            return (mark, r.data, r.isCalm)
        }
        guard let r = SmallReply.unpack(v, before: before) else { return nil }
        return (r.mark, r.data, false)
    }

    private typealias Bytes = UnsafeRawBufferPointer
    private struct Scan {
        let b: Bytes
        var i = 0
        var next: UInt8 { i < b.count ? b[i] : 0 }
        mutating func take(_ c: UInt8) -> Bool { guard next == c else { return false }; i += 1; return true }
        var digit: Bool { (48...57).contains(next) }
        var number: Bool { next == 45 || digit }
        mutating func digits() -> Bool { let start = i; while digit { i += 1 }; return i > start }
        mutating func literal(_ s: StaticString) -> Bool {
            let n = s.utf8CodeUnitCount
            guard n <= b.count - i, memcmp(b.baseAddress! + i, s.utf8Start, n) == 0 else { return false }; i += n; return true
        }
        mutating func hex() -> Int? {
            var n = 0
            for _ in 0..<4 {
                let c = next
                switch c { case 48...57: n = n * 16 + Int(c) - 48; case 65...70: n = n * 16 + Int(c) - 55; case 97...102: n = n * 16 + Int(c) - 87; default: return nil }
                i += 1
            }
            return n
        }
        mutating func string() -> Bool {
            i += 1
            while i < b.count {
                let c = b[i]; i += 1
                if c == 34 { return true }
                if c < 32 { return false }
                if c == 92 {
                    switch next {
                    case 34, 47, 92, 98, 102, 110, 114, 116: i += 1
                    case 117:
                        i += 1; guard let u = hex() else { return false }
                        if (0xd800...0xdbff).contains(u) { guard take(92), take(117), let v = hex(), (0xdc00...0xdfff).contains(v) else { return false } }
                        else if (0xdc00...0xdfff).contains(u) { return false }
                    default: return false
                    }
                }
            }
            return false
        }
        mutating func scalar(ordinary: Bool = false) -> Bool {
            switch next {
            case 34: return string()
            case 116: return literal("true")
            case 102: return literal("false")
            case 110: return literal("null")
            default:
                _ = take(45); let start = i
                guard take(48) || digits(), !digit, !ordinary || i - start <= 15 else { return false }
                if take(46), !digits() { return false }
                if take(69) || take(101) { if ordinary { return false }; _ = take(43) || take(45); return digits() }
                return true
            }
        }
        // An empty range is the end. Everything between two ranges, including the spelling of each key, must agree.
        mutating func slot(ordinary: Bool = false) -> Range<Int>? {
            while i < b.count {
                switch b[i] {
                case 123, 125, 91, 93, 44, 58, 32, 9, 10, 13: i += 1
                default:
                    let start = i; guard scalar(ordinary: ordinary) else { return nil }
                    if b[start] == 34, take(58) { continue }
                    return start..<i
                }
            }
            return i..<i
        }
        // Neither a gap nor the seconds between two four-digit years can reach this, so even the next multiply fits.
        mutating func count() -> Int? {
            guard digit else { return nil }
            if take(48) { return digit ? nil : 0 }
            var n = 0
            while digit { n = n * 10 + Int(next) - 48; guard n < 320_000_000_000 else { return nil }; i += 1 }
            return n
        }
    }
    /// Only these figures can go straight to the reader without first checking their magnitude.
    public static func isOrdinary(_ d: Data) -> Bool {
        d.withUnsafeBytes { b in
            var s = Scan(b: b)
            while let r = s.slot(ordinary: true) { if r.isEmpty { return true } }
            return false
        }
    }

    private static func write(_ n: Int, to out: inout [UInt8]) {
        if n >= 10 { write(n / 10, to: &out) }; out.append(UInt8(n % 10) + 48)
    }
    static func moved(_ new: Data, from old: Data) -> String? {
        if new == old { return "" }
        return new.withUnsafeBytes { (a: Bytes) in old.withUnsafeBytes { (b: Bytes) in
            var x = Scan(b: a), y = Scan(b: b), gap = 0, out: [UInt8] = []
            func same(_ p: Range<Int>, _ q: Range<Int>) -> Bool {
                p.count == q.count && (p.isEmpty || memcmp(a.baseAddress! + p.lowerBound, b.baseAddress! + q.lowerBound, p.count) == 0)
            }
            while true {
                let i = x.i, j = y.i
                guard let p = x.slot(), let q = y.slot(), same(i..<p.lowerBound, j..<q.lowerBound) else { return nil }
                if p.isEmpty || q.isEmpty { return p.isEmpty && q.isEmpty ? String(validating: out, as: UTF8.self) : nil }
                if same(p, q) { gap += 1; continue }
                if !out.isEmpty { out.append(32) }; write(gap, to: &out); gap = 0
                if let to = Moment(a, p), let from = Moment(b, q) {
                    let seconds = to.seconds - from.seconds; out.append(seconds < 0 ? 45 : 43); write(abs(seconds), to: &out)
                } else {
                    guard p.count < most - out.count else { return nil }
                    out.append(61); out.append(contentsOf: a[p])
                }
                guard out.count <= most else { return nil }
            }
        } }
    }

    static func apply(_ moved: String, to old: Data) -> (data: Data, isCalm: Bool)? {
        guard old.count <= SmallReply.most, moved.utf8.count <= most else { return nil }
        if moved.isEmpty { return (old, true) }
        var text = moved
        return text.withUTF8 { bytes in old.withUnsafeBytes { (b: Bytes) in
            let source = b.bindMemory(to: UInt8.self)
            var t = Scan(b: Bytes(bytes)), s = Scan(b: b), start = 0, calm = true, out = Data(capacity: old.count + bytes.count)
            while true {
                guard let gap = t.count(), gap < b.count - s.i else { return nil }
                for _ in 0..<gap { guard let r = s.slot(), !r.isEmpty else { return nil } }
                guard let r = s.slot(), !r.isEmpty else { return nil }
                out.append(UnsafeBufferPointer(rebasing: source[start..<r.lowerBound])); start = s.i
                if t.take(61) {
                    let i = t.i, number = t.number
                    guard t.scalar() else { return nil }
                    let c = b[r.lowerBound]; if !number || !(c == 45 || (48...57).contains(c)) { calm = false }
                    out.append(UnsafeBufferPointer(rebasing: bytes[i..<t.i]))
                } else {
                    let minus = t.take(45)
                    guard minus || t.take(43), let n = t.count(), let from = Moment(b, r) else { return nil }
                    let seconds = from.seconds + (minus ? -n : n)
                    guard seconds >= 0 else { return nil }
                    let to = Moment(seconds: seconds); guard (0...9999).contains(to.year) else { return nil }
                    to.write(to: &out)
                }
                if t.i == bytes.count { break }
                guard t.take(32) else { return nil }
            }
            guard b.count - start <= SmallReply.most - out.count else { return nil }
            out.append(UnsafeBufferPointer(rebasing: source[start...])); return (out, calm)
        } }
    }

    // Days from civil and its inverse. Start in March so leap day comes last. One extra 400-year era keeps even January of year zero positive.
    private struct Moment: Equatable {
        var year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int
        var seconds: Int {
            let y = year + 400 - (month <= 2 ? 1 : 0), m = month + (month <= 2 ? 9 : -3)
            let days = 365 * y + y / 4 - y / 100 + y / 400 + (153 * m + 2) / 5 + day - 1
            return days * 86400 + hour * 3600 + minute * 60 + second
        }
        init(seconds s: Int) {
            let days = s / 86400, d = days % 146097, y = (d - d / 1460 + d / 36524 - d / 146096) / 365
            let left = d - (365 * y + y / 4 - y / 100), m = (5 * left + 2) / 153
            day = left - (153 * m + 2) / 5 + 1; month = m < 10 ? m + 3 : m - 9
            year = (days / 146097 - 1) * 400 + y + (month <= 2 ? 1 : 0)
            hour = s / 3600 % 24; minute = s / 60 % 60; second = s % 60
        }
        init?(_ b: Bytes, _ r: Range<Int>) {
            let i = r.lowerBound
            guard r.count == 22, b[i] == 34, b[i+5] == 45, b[i+8] == 45, b[i+11] == 84, b[i+14] == 58, b[i+17] == 58, b[i+20] == 90, b[i+21] == 34 else { return nil }
            func pair(_ k: Int) -> Int? {
                let a = b[i+k], c = b[i+k+1]; guard (48...57).contains(a), (48...57).contains(c) else { return nil }
                return Int(a - 48) * 10 + Int(c - 48)
            }
            guard let a = pair(1), let y = pair(3), let m = pair(6), let d = pair(9), let h = pair(12), let min = pair(15), let s = pair(18) else { return nil }
            year = a * 100 + y; month = m; day = d; hour = h; minute = min; second = s
            guard Moment(seconds: seconds) == self else { return nil }       // a date that would come out differently is just text
        }
        func write(to out: inout Data) {
            func pair(_ n: Int) { out.append(UInt8(n / 10) + 48); out.append(UInt8(n % 10) + 48) }
            out.append(34); pair(year / 100); pair(year % 100); out.append(45); pair(month); out.append(45); pair(day)
            out.append(84); pair(hour); out.append(58); pair(minute); out.append(58); pair(second); out.append(90); out.append(34)
        }
    }
}
