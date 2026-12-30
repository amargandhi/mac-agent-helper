import CryptoKit
import Foundation
import HelperCore

/// A short mark for a picture's content. The same mark means nothing worth drawing again has changed, so the app can be told
/// "unchanged" instead of being sent everything. Reading times count to the minute, because ages on screen are in minutes, and their fractions of a second (`atSeconds`) not at all.
enum Revision {
    /// `d` comes from `Wire.encoder()`. Inside a string every quote has a backslash, so `"at":"` can only be a real field.
    static func of(_ d: Data) -> String {
        var h = SHA256(); let field = Array("t\":\"".utf8)
        d.withUnsafeBytes { b in
            guard let p = b.baseAddress else { return }; var from = 0, i = 0
            while let hit = memmem(p + i, b.count - i, field, field.count) {
                i = p.distance(to: UnsafeRawPointer(hit)) + field.count
                guard ends(b, i - 4, "\"a") || ends(b, i - 4, "\"takenA"), let q = memchr(p + i, 34, b.count - i) else { continue }
                let close = p.distance(to: UnsafeRawPointer(q)); if close - i > 16 { h.update(bufferPointer: .init(rebasing: b[from..<(i + 16)])); from = close }; i = close
                let rest = close + 1 + fraction.utf8CodeUnitCount; guard rest < b.count, ends(b, rest, fraction) else { continue }
                h.update(bufferPointer: .init(rebasing: b[from...close])); from = rest; while from < b.count, b[from] != 44, b[from] != 125 { from += 1 }; i = from
            }
            h.update(bufferPointer: .init(rebasing: b[from...]))
        }
        return h.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }
    private static let fraction: StaticString = ",\"atSeconds\":"
    private static func ends(_ b: UnsafeRawBufferPointer, _ at: Int, _ w: StaticString) -> Bool { at >= w.utf8CodeUnitCount && memcmp(b.baseAddress! + at - w.utf8CodeUnitCount, w.utf8Start, w.utf8CodeUnitCount) == 0 }
    /// The same object with its mark in it.
    static func marked(_ d: Data, _ rev: String) -> Data { d.last == 125 ? d.dropLast() + Data(",\"revision\":\"\(rev)\"}".utf8) : d }
}
