import Foundation
import _Builtin_intrinsics.arm.neon

struct MaskCounts {
    var bytes = 0, calls = 0, repeatPasses = 0, fallbacks = 0
    var places: [MaskScan.Classes: Int] = [:], units: [MaskScan.Classes: Int] = [:]
    mutating func visit(_ rule: MaskScan.Classes, _ length: Int) {
        calls += 1; units[rule, default: 0] += length
    }
}

struct MaskScan {
    struct Classes: OptionSet, Hashable {
        let rawValue: Int
        static let keys = Self(rawValue: 1), blocks = Self(rawValue: 2), tickets = Self(rawValue: 4)
        static let auth = Self(rawValue: 8), urls = Self(rawValue: 16), mails = Self(rawValue: 32)
        static let given = Self(rawValue: 64), said = Self(rawValue: 128), runs = Self(rawValue: 256)
        static let repeats = Self(rawValue: 512), telling = Self(rawValue: 1024)
        static let all: Self = [.keys, .blocks, .tickets, .auth, .urls, .mails, .given, .said, .runs, .repeats, .telling]
        /// Not a class, and never on in the helper: `auth`, `said` and `given` then search as the frozen rules do. See `Mask.authOnce`.
        static let once = Self(rawValue: 2048)
    }
    typealias Counts = UnsafeMutablePointer<MaskCounts>?
    let classes: Classes, counts: Counts
    var hidden: [Range<Int>] = [], cuts: [Int] = []
    var nul = false, fallback = false, canonical = false
    private var removed = 0
    private mutating func skip(_ i: Int, _ at: Int, _ size: Int) {
        if let last = hidden.last, last.upperBound == i { hidden[hidden.count - 1] = last.lowerBound..<(i + size) }
        else { hidden.append(i..<(i + size)); cuts.append(at - removed) }
        removed += 1
    }
    var starts: [Classes: [NSRange]] = [:], words: [NSRange] = []
    private var runEnd = 0, ticketEnd = 0
    // Even an unsuccessful possessive match can exhaust ICU's stack and stop that rule.
    // Probe well before that point. The actual limit belongs to the installed ICU.
    private static let probe = 1 << 16
    var possible: Bool { fallback || !starts.isEmpty }

    private typealias V = SIMD16<UInt8>
    // Two small membership tables. A bit must survive both lookups before we check the spelling.
    private struct Table {
        var x, y: uint8x16x4_t
        struct Entry { let text: [UInt8], rule: Classes }
        var entries: [Int: [Entry]] = [:]
        // Common beginnings such as "pas" and "che" rarely spell the whole name.
        var following = [UInt32](repeating: 0, count: 1 << 15)
        static func index(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> Int {
            Int(a & 31) << 10 | Int(b & 31) << 5 | Int(c & 31)
        }
        init() {
            var first = [UInt8](repeating: 0, count: 64), second = first
            let groups: [(Classes, [String])] = [
                (.keys, ["sk-", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_", "xox", "aiza", "akia", "asia", "glpat-", "ya29.", "rk_live_", "rk_test_", "sk_live_", "sk_test_", "pk_live_", "pk_test_", "whsec_", "gsk_", "xai-", "pypi-", "pat_v1_", "github_oauth_", "hf_", "npm_", "dop_v1_", "shpat_", "sbp_", "lin_api_", "sg.", "op_", "age-secret-key-"]),
                (.blocks, ["-----begin"]), (.tickets, ["eyj"]), (.urls, ["://"]),
                (.auth, ["ssh-rsa", "ssh-ed25519", "bearer", "basic"]),
                (.given, ["password", "passwd", "passphrase", "passcode", "pwd", "psk", "secret", "authorization", "credential", "credentials", "cookie", "token", "login"]),
                (.given, ["api", "private", "public", "access", "secret", "client", "encryption", "signing"].flatMap { p in ["", "_", "-", " "].map { p + $0 + "key" } }),
                (.said, ["password", "passphrase", "passcode", "passwd", "api key", "api_key", "api-key", "access token", "secret", "token"]),
                (.telling, ["commit", "sha", "shasum", "hash", "git", "rev", "revision", "merge", "head", "branch", "main", "tag", "rebase", "cherry", "digest", "checksum", "md5", "tree", "blob", "object", "parent", "push", "pushe", "compare", "checkout", "提交", "哈希", "コミット", "ハッシュ",
                            "key", "token", "secret", "passw", "passphrase", "pwd", "psk", "credential", "auth", "bearer", "cookie", "login", "api", "session", "seed", "mnemonic", "private", "licence", "license", "webhook", "signature", "密", "令牌", "パスワード", "トークン", "鍵"])
            ]
            for (rule, names) in groups { for name in names {
                let bytes = Array(name.utf8), a = bytes[0] | 32, b = bytes[1] | 32, c = bytes[2] | 32
                let bit: UInt8 = 1 << (((a >> 3) ^ b ^ c) & 7)
                first[Int(((a &+ b) ^ c) & 63)] |= bit
                second[Int(((b &* 16 &+ c) ^ a) & 63)] |= bit
                let key = Self.index(a, b, c)
                following[key] |= bytes.count > 3 ? 1 << (bytes[3] & 15) : 0xffff
                following[key] |= bytes.count > 4 ? 65536 << (bytes[4] & 15) : 0xffff0000
                entries[key, default: []].append(Entry(text: bytes, rule: rule))
            } }
            func pack(_ b: [UInt8]) -> uint8x16x4_t { b.withUnsafeBytes { $0.loadUnaligned(as: uint8x16x4_t.self) } }
            x = pack(first); y = pack(second)
        }
    }
    private static let table = Table()

    init(_ b: UnsafeBufferPointer<UInt8>, classes: Classes, counts: Counts, cuts: [Int] = []) {
        self.classes = classes; self.counts = counts
        guard let p = b.baseAddress else { return }
        let raw = UnsafeRawPointer(p), table = Self.table
        let bits = V(1,2,4,8,16,32,64,128,1,2,4,8,16,32,64,128)
        var i = 0, extra = 0, sampled = 0
        while i + 18 <= b.count {
            if i & (Self.probe - 1) == 0, i > sampled, local(p[i]) {
                var a = i; sampled = i
                while a > 0, local(p[a - 1]) { a -= 1 }
                while sampled < b.count, local(p[sampled]) { sampled += 1 }
                if sampled - a > Self.probe { add(.mails, a - extra, sampled - a + 1) }
            }
            let v = raw.loadUnaligned(fromByteOffset: i, as: V.self)
            let next = raw.loadUnaligned(fromByteOffset: i + 1, as: V.self)
            let last = raw.loadUnaligned(fromByteOffset: i + 2, as: V.self)
            let a = v | 32, d = next | 32, e = last | 32
            let x = vqtbl4q_u8(table.x, ((a &+ d) ^ e) & 63)
            let y = vqtbl4q_u8(table.y, ((d &* 16 &+ e) ^ a) & 63)
            let hit = x & y & vqtbl1q_u8(bits, ((a &>> 3) ^ d ^ e) & 7)
            let lead = vcgeq_u8(v, V(repeating: 192))
            var flags = vceqq_u8(v & 191, .zero) | vcgtq_u8(hit, .zero)
            if vmaxvq_u8(flags | lead) != 0 {
                var delta = V.zero
                if vmaxvq_u8(lead) != 0 {
                    // Bytes in excess of the UTF-16 count, charged to the first byte.
                    delta = vqsubq_u8(v &>> 5, V(repeating: 5))
                    let second = V(0,0,0xad,0x9f,0,0xbf,0,0,0,0,0,0,0,0xbe,0,0)
                    let pair = vceqq_u8(vqtbl1q_u8(second, v &- 192), next)
                    let triple = vceqq_u8(v, V(repeating: 0xe1)) |
                        (vceqq_u8(v, V(repeating: 0xe2)) & (vcgeq_u8(next, V(repeating: 0x81)) | vcltq_u8(last &- 0x8b, V(repeating: 5)))) |
                        (vceqq_u8(v, V(repeating: 0xef)) & ~vceqq_u8(next, V(repeating: 0xbc)))
                    let names = vcltq_u8(v, V(repeating: 128)) | vcltq_u8(v &- 0xe3, V(repeating: 7))
                    flags = (flags & names) | pair | triple
                }
                // Four bits per lane, in byte order.
                var mask = unsafeBitCast(SIMD8<UInt8>(truncatingIfNeeded: unsafeBitCast(flags, to: SIMD8<UInt16>.self) &>> 4), to: UInt64.self)
                while mask != 0 {
                    let shift = mask.trailingZeroBitCount
                    let j = i + (shift >> 2)
                    mask &= ~(15 << shift)
                    if p[j] < 128 || (0xe3...0xe9).contains(p[j]), p[j] != 0, p[j] != 64, j + 4 < b.count {
                        let allowed = table.following[Table.index(p[j], p[j + 1], p[j + 2])]
                        if allowed & (1 << (p[j + 3] & 15)) == 0 || allowed & (65536 << (p[j + 4] & 15)) == 0 { continue }
                    }
                    let lanes = V(0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15)
                    let before = vaddvq_u8(delta & vcltq_u8(lanes, V(repeating: UInt8(j - i))))
                    check(b, j, extra + Int(before), cuts, table)
                }
                extra += Int(vaddvq_u8(delta))
            }
            // Every run of 32 covers a whole block. Check the spelling in run.
            if i >= runEnd, vmaxvq_u8(v &- 43) <= 122 - 43, Self.word(p[i]) || p[i] == 43 { run(b, i, extra) }
            i += 16
        }
        if i + 16 <= b.count, i >= runEnd, Self.word(b[i]) || b[i] == 43 { run(b, i, extra) }
        while i < b.count {
            check(b, i, extra, cuts, table)
            if b[i] >= 192 { extra += b[i] >= 224 ? 2 : 1 }; i += 1
        }
        if let counts {
            for (rule, places) in starts { counts.pointee.places[rule, default: 0] += places.count }
            counts.pointee.places[.telling, default: 0] += words.count
        }
    }

    static func letter(_ c: UInt8) -> Bool { (c | 32) &- 97 < 26 }
    static func word(_ c: UInt8) -> Bool { letter(c) || c &- 48 < 10 }
    private func ticket(_ c: UInt8) -> Bool { Self.word(c) || c == 95 || c == 45 }
    private func local(_ c: UInt8) -> Bool { ticket(c) || c == 46 || c == 37 || c == 43 }
    private func space(_ c: UInt8) -> Bool { c == 32 || (9...13).contains(c) }
    private mutating func add(_ rule: Classes, _ at: Int, _ length: Int = 64) {
        if classes.contains(rule) { starts[rule, default: []].append(NSRange(location: at, length: length)) }
    }
    private mutating func run(_ b: UnsafeBufferPointer<UInt8>, _ i: Int, _ extra: Int) {
        var a = i, e = i
        while a > 0, Self.word(b[a - 1]) || b[a - 1] == 43 { a -= 1 }
        while e < b.count, Self.word(b[e]) || b[e] == 43 { e += 1 }
        runEnd = e
        if e - a >= 32 { add(.runs, a - extra, e - a) }
    }

    private mutating func check(_ b: UnsafeBufferPointer<UInt8>, _ i: Int, _ extra: Int, _ cuts: [Int], _ table: Table) {
        let c = b[i], at = i - extra, n = b.count
        if c == 0 { nul = true; skip(i, at, 1); return }
        if c == 64 { mail(b, i, extra, cuts); return }
        if c >= 128 {
            guard c >= 192 else { return }
            let d = b[i + 1], e = c >= 224 ? b[i + 2] : 0
            func after(_ s: StaticString) -> Bool {
                let a = i - s.utf8CodeUnitCount
                return a >= 0 && (0..<s.utf8CodeUnitCount).allSatisfy { b[a + $0] | 32 == s.utf8Start[$0] }
            }
            switch (c, d, e) {
            case (0xc2,0xad,_), (0xe2,0x80,0x8b...0x8f), (0xe2,0x81,0xa0...0xa4), (0xef,0xbb,0xbf): skip(i, at, c == 0xc2 ? 2 : 3)
            case (0xc5,0xbf,_): fallback = true
            case (0xe2,0x84,0xaa): fallback = true; canonical = true
            case (0xcd,0xbe,_), (0xe1,0xbf,0xaf): canonical = true
            case (0xc3,0x9f,_), (0xe1,0xba,0x9e):
                let j = i + (c == 0xc3 ? 2 : 3)
                if after("pa") || after("acce") || after("se") || j + 1 < n && b[j] | 32 == 104 && b[j + 1] == 45 { fallback = true }
            case (0xef,0xac,0x85...0x86): if after("te") || after("dige") { fallback = true }
            default: break
            }
            if c < 0xe3 || c > 0xe9 { return }
        }
        guard i + 3 <= n, let entries = table.entries[Table.index(c, b[i + 1], b[i + 2])] else { return }
        for entry in entries {
            let name = entry.text, end = i + name.count
            guard end <= n, name.indices.allSatisfy({ j in
                let v = b[i + j]; return (Self.letter(v) ? v | 32 : v) == name[j]
            }) else { continue }
            switch entry.rule {
            case .telling:
                if classes.contains(.telling) { words.append(NSRange(location: at, length: c < 128 ? name.count : name.count / 3)) }
            case .blocks: add(.blocks, at, 10)
            case .keys:
                var j = end
                if name[0] == 120 && name[1] == 111 {
                    guard j + 2 <= n, Self.letter(b[j]), b[j + 1] == 45 else { continue }; j += 2
                }
                if payload(b, j, 8) { add(.keys, at) }
            case .auth:
                guard end < n, space(b[end]) || b[end] >= 128 else { continue }
                var j = end; while j < n, space(b[j]) { j += 1 }
                if j - end > Self.probe || j < n && (b[j] >= 128 || payload(b, j, 6, auth: true)) { add(.auth, at) }
            case .given:
                var j = end
                while j < n, j - end < 4, [34,39,96,42,95,92,41,93].contains(b[j]) { j += 1 }
                while j < n, space(b[j]) { j += 1 }
                guard j < n else { continue }
                if b[j] >= 128 { add(.given, at) }
                else if b[j] == 58 || b[j] == 61 {
                    if j + 1 < n, b[j + 1] == 62 { j += 1 }
                    while j + 1 < n, space(b[j + 1]) { j += 1 }
                    add(.given, at, min(64, j - i + 4))
                }
            case .said:
                guard end < n else { continue }
                if i > 0, b[i - 1] == 45, b[end] == 32 || b[end] == 61 {
                    if i > 1, b[i - 2] == 45 { add(.said, at - 2) }
                    add(.said, at - 1)
                }
                if space(b[end]) || b[end] >= 128 {
                    var j = end; while j < n, space(b[j]) { j += 1 }
                    if j - end > Self.probe { add(.said, at); continue }
                    if j < n, b[j] >= 128 || b[j] | 32 == 105 || b[j] | 32 == 119 ||
                        j + 8 <= n && (j..<(j + 8)).allSatisfy({ !space(b[$0]) }) { add(.said, at) }
                }
            case .tickets: tickets(b, i, extra, cuts)
            case .urls: urls(b, i, extra, cuts)
            default: break
            }
        }
    }

    private func payload(_ b: UnsafeBufferPointer<UInt8>, _ i: Int, _ size: Int, auth: Bool = false) -> Bool {
        guard i + size <= b.count else { return false }
        for j in i..<(i + size) {
            let c = b[j]
            if !ticket(c), c != 46, c != 47, c != 43, c != 61, !(auth && c == 126) { return false }
        }
        return true
    }

    private mutating func inside(_ rule: Classes, _ cuts: [Int], _ a: Int, _ e: Int) {
        guard !cuts.isEmpty else { return }
        var j = lower(cuts, a + 1)
        while j < cuts.count, cuts[j] <= e { add(rule, cuts[j]); j += 1 }
    }
    private mutating func tickets(_ b: UnsafeBufferPointer<UInt8>, _ i: Int, _ extra: Int, _ cuts: [Int]) {
        guard i + 8 <= b.count, (i + 3..<i + 8).allSatisfy({ ticket(b[$0]) }) else { return }
        // Only the first eyJ can win the atomic alternative. The case-sensitive one can start anywhere.
        if i >= ticketEnd {
            var a = i; while a > 0, ticket(b[a - 1]) { a -= 1 }
            ticketEnd = i + 8; while ticketEnd < b.count, ticket(b[ticketEnd]) { ticketEnd += 1 }
            add(.tickets, a - extra)
            inside(.tickets, cuts, a - extra, ticketEnd - extra - 8)
        }
        if b[i] == 101, b[i + 1] == 121, b[i + 2] == 74 { add(.tickets, i - extra) }
    }
    private mutating func urls(_ b: UnsafeBufferPointer<UInt8>, _ i: Int, _ extra: Int, _ cuts: [Int]) {
        var j = i + 3
        while j < b.count, j - i <= 3 + 321 * 4, !space(b[j]), b[j] != 64 { j += 1 }
        guard j < b.count, b[j] == 64 else { return }
        var a = i
        while a > 0, i - a < 13 {
            let c = b[a - 1]; guard Self.word(c) || c == 43 || c == 46 || c == 45 else { break }; a -= 1
        }
        guard a + 2 <= i else { return }
        for k in a..<(i - 1) where Self.letter(b[k]) {
            if k == 0 || !Self.word(b[k - 1]) || !cuts.isEmpty && cuts.has(k - extra) { add(.urls, k - extra) }
        }
    }
    private mutating func mail(_ b: UnsafeBufferPointer<UInt8>, _ i: Int, _ extra: Int, _ cuts: [Int]) {
        var j = i + 1
        while j + 2 < b.count {
            let c = b[j]
            if c == 46, j > i + 1, Self.letter(b[j + 1]), Self.letter(b[j + 2]) {
                var a = i
                while a > 0, local(b[a - 1]) { a -= 1 }
                if a < i { add(.mails, a - extra); inside(.mails, cuts, a - extra, i - extra - 1) }
                return
            }
            if !Self.word(c), c != 45, c != 46 { break }; j += 1
        }
    }

    func each(_ rule: Classes, _ pattern: NSRegularExpression, _ open: NSRegularExpression, _ t: String,
              _ length: Int, _ cuts: [Int], _ f: (NSTextCheckingResult) -> Void) {
        guard classes.contains(rule) else { return }
        if fallback {
            counts?.pointee.visit(rule, length)
            pattern.enumerateMatches(in: t, range: NSRange(location: 0, length: length)) { m, _, _ in if let m { f(m) } }
            var till = 0
            for c in cuts where c >= till && c < length {
                counts?.pointee.visit(rule, length - c)
                if let m = open.firstMatch(in: t, options: .anchored, range: NSRange(location: c, length: length - c)) {
                    f(m); till = NSMaxRange(m.range)
                }
            }
            return
        }
        guard var places = starts[rule] else { return }
        // Dashes can move a start back, and ticket cuts can precede later exact eyJs.
        if rule == .said || rule == .tickets { places.sort { $0.location < $1.location } }
        for cut in 0...(cuts.isEmpty ? 0 : 1) {
            var till = 0
            for place in places where place.location >= till {
                if cut == 1 && !cuts.has(place.location) { continue }
                till = place.location + 1
                let (result, failed) = match(rule, cut == 0 ? pattern : open, t, length, place, cut == 1)
                if let m = result { f(m); till = NSMaxRange(m.range) }
                // ICU stops enumeration on stack exhaustion. Each cut is a separate search.
                if failed && cut == 0 { break }
            }
        }
    }

    func eachRun(_ pattern: NSRegularExpression, _ t: String, _ length: Int, _ cuts: [Int], _ f: (NSRange) -> Void) {
        if fallback { each(.runs, pattern, pattern, t, length, cuts) { f($0.range) }; return }
        guard let ranges = starts[.runs] else { return }
        for r in ranges {
            if r.length > Self.probe {
                if match(.runs, pattern, t, length, r, false).failed { break }
            }
            f(r)
        }
        guard !cuts.isEmpty else { return }
        var till = 0
        for r in ranges {
            var j = lower(cuts, max(till, r.location))
            while j < cuts.count, cuts[j] <= NSMaxRange(r) - 32 {
                let place = NSRange(location: cuts[j], length: NSMaxRange(r) - cuts[j] + 1)
                if let m = match(.runs, pattern, t, length, place, true).result { f(m.range); till = NSMaxRange(m.range); break }
                j += 1
            }
        }
    }

    // The piece has real edges. Keep two units of context for the look-arounds, and all
    // touching words together: enumeration may consume a start inside an earlier match.
    func tell(_ pattern: NSRegularExpression, _ t: NSString, _ a: Int, _ e: Int, first: Bool = false) -> Bool? {
        guard e > a, classes.contains(.telling) else { return nil }
        func test(_ start: Int, _ end: Int) -> Bool? {
            let left = max(a, start - 2), right = min(e, end + 2)
            let piece = t.substring(with: NSRange(location: left, length: right - left))
            let r = NSRange(location: start - left, length: end - start)
            counts?.pointee.visit(.telling, right - left)
            let m = first ? pattern.firstMatch(in: piece, options: .withTransparentBounds, range: r) :
                pattern.matches(in: piece, options: .withTransparentBounds, range: r).last
            return m.map { $0.range(at: 1).location != NSNotFound }
        }
        if fallback { return test(a, e) }
        var l = 0, h = words.count
        while l < h { let m = (l + h) / 2; if words[m].location < a { l = m + 1 } else { h = m } }
        var groups: [NSRange] = []
        while l < words.count, words[l].location < e {
            let word = words[l]; l += 1
            if NSMaxRange(word) > e { continue }
            if let last = groups.last, NSMaxRange(last) >= word.location {
                groups[groups.count - 1] = NSUnionRange(last, word)
            } else { groups.append(word) }
        }
        for j in groups.indices {
            let group = groups[first ? j : groups.count - 1 - j]
            if let result = test(group.location, NSMaxRange(group)) { return result }
        }
        return nil
    }

    private func match(_ rule: Classes, _ pattern: NSRegularExpression, _ t: String, _ length: Int,
                       _ place: NSRange, _ cut: Bool) -> (result: NSTextCheckingResult?, failed: Bool) {
        let options: NSRegularExpression.MatchingOptions = cut ? [.anchored, .reportCompletion] :
            [.anchored, .reportCompletion, .withTransparentBounds, .withoutAnchoringBounds]
        let room = length - place.location
        var size = min(room, place.length)
        while true {
            var result: NSTextCheckingResult?, hit = false, failed = false
            counts?.pointee.visit(rule, size)
            pattern.enumerateMatches(in: t, options: options, range: NSRange(location: place.location, length: size)) { m, flags, _ in
                if result == nil { hit = flags.contains(.hitEnd); failed = flags.contains(.internalError); result = m }
            }
            if size == room || failed || !hit { return (result, failed) }
            size = min(room, size * 2)
        }
    }
}

private func lower(_ a: [Int], _ value: Int) -> Int {
    var l = 0, h = a.count
    while l < h { let m = (l + h) / 2; if a[m] < value { l = m + 1 } else { h = m } }
    return l
}
private extension Array where Element == Int {
    func has(_ v: Int) -> Bool { let i = lower(self, v); return i < count && self[i] == v }
}
