import Foundation

enum MaskRepeat {
    private struct Word {
        let text: String, bytes: [UInt8], prefix: UInt32, next: Int
        var from = 0
    }

    static func find(_ again: Set<String>, _ s: String, _ t: NSString, _ u: [UInt16], _ scan: MaskScan, _ out: inout [NSRange]) {
        guard !again.isEmpty, scan.classes.contains(.repeats) else { return }
        // Every ASCII word has at least four bytes, including quoted values with line breaks.
        let size = 1 << min(16, Int.bitWidth - again.count.leadingZeroBitCount + 2)
        var first = [Bool](repeating: false, count: 128), heads = [Int](repeating: -1, count: size), words: [Word] = []
        func bucket(_ prefix: UInt32) -> Int { Int(((prefix ^ (prefix >> 16)) &* 0x9e3779b1) >> 16) & (size - 1) }
        for w in again {
            let bytes = Array(w.utf8)
            if !bytes.allSatisfy({ $0 < 128 }) {
                scan.counts?.pointee.fallbacks += 1
                var from = 0
                while from < u.count {
                    let r = t.range(of: w, range: NSRange(location: from, length: u.count - from))
                    if r.location == NSNotFound { break }; from = NSMaxRange(r)
                    if !letter(u, r.location - 1), !letter(u, from) { out.append(r) }
                }
                continue
            }
            let prefix = bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }, h = bucket(prefix)
            first[Int(bytes[0])] = true
            words.append(Word(text: w, bytes: bytes, prefix: prefix, next: heads[h])); heads[h] = words.count - 1
        }
        guard !words.isEmpty else { return }
        scan.counts?.pointee.repeatPasses = 1
        func check(_ prefix: UInt32, _ i: Int, _ bytes: UnsafeBufferPointer<UInt8>?, _ offset: Int) {
            var j = heads[bucket(prefix)]
            while j >= 0 {
                let k = j; j = words[k].next
                guard words[k].prefix == prefix, i >= words[k].from else { continue }
                scan.counts?.pointee.places[.repeats, default: 0] += 1
                let n = words[k].bytes.count
                var verify = true
                if let b = bytes {
                    guard offset + n <= b.count,
                          words[k].bytes.withUnsafeBytes({ memcmp(b.baseAddress! + offset, $0.baseAddress!, n) == 0 }) else { continue }
                    verify = offset > 0 && b[offset - 1] >= 128 || offset + n < b.count && b[offset + n] >= 128
                }
                var r = NSRange(location: i, length: n)
                if verify {
                    // NSString checks canonical equivalents and both edges of a composed character.
                    r = t.range(of: words[k].text, options: .anchored, range: NSRange(location: i, length: u.count - i))
                    if r.location == NSNotFound { continue }
                }
                // Even an occurrence inside a longer word consumes the match.
                words[k].from = NSMaxRange(r)
                if !letter(u, i - 1), !letter(u, NSMaxRange(r)) { out.append(r) }
            }
        }
        if !scan.canonical {
            var s = s
            s.withUTF8 { b in
                guard let p = b.baseAddress, b.count >= 4 else { return }
                let raw = UnsafeRawPointer(p)
                var extra = 0
                for i in 0...(b.count - 4) {
                    let c = p[i]
                    if c >= 128 { if c >= 192 { extra += c >= 224 ? 2 : 1 }; continue }
                    if first[Int(c)] { check(raw.loadUnaligned(fromByteOffset: i, as: UInt32.self), i - extra, b, i) }
                }
            }
        } else {
            // Slide the same four-byte prefix over UTF-16. Only these scalars decompose to ASCII.
            var prefix = UInt32.max
            for (i, c) in u.enumerated() {
                let byte: UInt32 = switch c {
                case 0...127: UInt32(c)
                case 0x37e: 59
                case 0x1fef: 96
                case 0x212a: 75
                default: 255
                }
                prefix = prefix >> 8 | byte << 24
                if prefix & 255 < 128, first[Int(prefix & 255)] { check(prefix, i - 3, nil, 0) }
            }
        }
    }

    private static func letter(_ u: [UInt16], _ i: Int) -> Bool {
        guard i >= 0, i < u.count else { return false }
        let c = u[i]; return c < 128 && MaskScan.word(UInt8(c))
    }
}
