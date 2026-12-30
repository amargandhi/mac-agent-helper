import Foundation

/// JSON from outside, before it is read. Every reader uses stack for each value inside a value, and a shared thread has half a megabyte of it.
/// A few hundred brackets in a row ended the whole helper: about 480 for JSONSerialization, about 160 for `JSONValue`. So they are counted first, without reading anything.
public enum JSONDepth {
    /// For `JSONValue`, whose reading and writing take the most stack. Nothing a helper says goes half as deep.
    public static let value = 64
    /// For JSONSerialization, with room left for code that walks through what it read.
    public static let object = 128

    public struct TooDeep: Error { public init() {} }

    /// Whether more than `limit` values stand inside each other. Brackets in a text do not count.
    /// JSON is also read as UTF-16 and UTF-32, where the bytes of a letter can look like a quotation mark. Those always have a zero in them and UTF-8 never has, so a zero is refused too.
    public static func isTooDeep(_ bytes: Data, limit: Int) -> Bool {
        bytes.withUnsafeBytes { b in
            guard let p = b.baseAddress else { return false }; let n = b.count
            func next(_ c: Int32, _ i: Int) -> Int? { i < n ? memchr(p + i, c, n - i).map { p.distance(to: UnsafeRawPointer($0)) } : nil }
            if next(0, 0) != nil { return true }
            // Hardly any line has so many brackets in all, and looking for them is much quicker than following every text.
            var all = 0; for c: Int32 in [91, 123] { var i = 0; while all <= limit, let at = next(c, i) { all += 1; i = at + 1 } }
            guard all > limit else { return false }
            var depth = 0, i = 0
            while i < n {
                let c = b[i]; i += 1
                if c == 34 {          // to the end of this text: a quotation mark that no odd number of backslashes stands before
                    let start = i
                    while true { guard let q = next(34, i) else { return false }; i = q + 1; var k = q; while k > start, b[k - 1] == 92 { k -= 1 }; if (q - k) % 2 == 0 { break } }
                } else if c == 91 || c == 123 { depth += 1; if depth > limit { return true } } else if c == 93 || c == 125 { depth -= 1 }
            }
            return false
        }
    }
    /// `JSONSerialization.jsonObject`, which refuses what is too deep in place of ending the program.
    public static func safeObject(with bytes: Data, options: JSONSerialization.ReadingOptions = []) throws -> Any {
        guard !isTooDeep(bytes, limit: object) else { throw TooDeep() }
        return try JSONSerialization.jsonObject(with: bytes, options: options)
    }
}
