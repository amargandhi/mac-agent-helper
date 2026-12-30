import Foundation

extension JSONValue {
    /// Reads JSON straight from its bytes. nil for anything it is not sure about, and then the caller uses JSONDecoder, which also finds the words for the error.
    package init?(json d: Data) {
        let v: JSONValue? = (d + [0]).withUnsafeBytes { b in   // the zero ends the last number
            var r = JSONReader(p: b.bindMemory(to: UInt8.self).baseAddress!, end: d.count); guard let v = r.value(0) else { return nil }
            r.space(); return r.i == r.end ? v : nil
        }
        guard let v else { return nil }; self = v
    }
}
private struct JSONReader {
    let p: UnsafePointer<UInt8>, end: Int; var i = 0
    init(p: UnsafePointer<UInt8>, end: Int) { self.p = p; self.end = end }

    mutating func space() { while i < end, p[i] == 32 || p[i] == 10 || p[i] == 13 || p[i] == 9 { i += 1 } }
    private mutating func take(_ c: UInt8) -> Bool { space(); guard i < end, p[i] == c else { return false }; i += 1; return true }
    private mutating func word(_ w: StaticString) -> Bool { guard end - i >= w.utf8CodeUnitCount, memcmp(p + i, w.utf8Start, w.utf8CodeUnitCount) == 0 else { return false }; i += w.utf8CodeUnitCount; return true }

    mutating func value(_ depth: Int) -> JSONValue? {
        space(); guard i < end, depth < 200 else { return nil }
        switch p[i] {
        case UInt8(ascii: "{"):
            i += 1; var o: [String: JSONValue] = [:]; if take(125) { return .object(o) }
            while true {
                space(); guard let k = string(), o[k] == nil, take(58), let v = value(depth + 1) else { return nil }
                o[k] = v; if take(44) { continue }; return take(125) ? .object(o) : nil
            }
        case UInt8(ascii: "["):
            i += 1; var a: [JSONValue] = []; if take(93) { return .array(a) }
            while true { guard let v = value(depth + 1) else { return nil }; a.append(v); if take(44) { continue }; return take(93) ? .array(a) : nil }
        case UInt8(ascii: "\""): return string().map { .string($0) }
        case UInt8(ascii: "t"): return word("true") ? .bool(true) : nil
        case UInt8(ascii: "f"): return word("false") ? .bool(false) : nil
        case UInt8(ascii: "n"): return word("null") ? .null : nil
        default: return number()
        }
    }
    private mutating func number() -> JSONValue? {
        let from = i; if p[i] == 45 { i += 1 }
        let first = i; var whole: Int64 = 0
        while digit(i) { if i - first < 16 { whole = whole * 10 + Int64(p[i] - 48) }; i += 1 }
        guard i > first, i - first == 1 || p[first] != 48 else { return nil }
        let more = i < end && (p[i] == 46 || p[i] == 69 || p[i] == 101), minus = first > from
        if !more, i - first < 16, whole > 0 || !minus { return .number(Double(minus ? -whole : whole)) }
        if more, p[i] == 46 { i += 1; guard digit(i) else { return nil } }
        while digit(i) || p[i] == 69 || p[i] == 101 || p[i] == 43 || p[i] == 45 { i += 1 }     // the zero at the end stops it
        guard digit(i - 1), let d = Double(String(decoding: UnsafeBufferPointer(start: p + from, count: i - from), as: UTF8.self)), d.isFinite else { return nil }
        return .number(d)
    }
    private func digit(_ k: Int) -> Bool { k < end && p[k] >= 48 && p[k] <= 57 }
    private mutating func string() -> String? {
        guard i < end, p[i] == 34 else { return nil }; i += 1; let from = i
        while i < end, p[i] != 34, p[i] != 92, p[i] >= 32 { i += 1 }
        guard i < end, p[i] >= 32 else { return nil }
        if p[i] == 34 { defer { i += 1 }; return String(validating: UnsafeBufferPointer(start: p + from, count: i - from), as: UTF8.self) }
        var out = [UInt8](UnsafeBufferPointer(start: p + from, count: i - from))
        while i < end, p[i] != 34 {
            guard p[i] >= 32 else { return nil }
            if p[i] != 92 { out.append(p[i]); i += 1; continue }
            guard i + 1 < end else { return nil }
            switch p[i + 1] { case 34: out.append(34); case 92: out.append(92); case 47: out.append(47); case 110: out.append(10); case 116: out.append(9); case 114: out.append(13); case 98: out.append(8); case 102: out.append(12); default: return nil }
            i += 2
        }
        guard i < end else { return nil }; i += 1; return String(validating: out, as: UTF8.self)
    }
}
