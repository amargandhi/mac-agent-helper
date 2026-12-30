import Foundation

// Chats run to gigabytes, and nearly all of it is what tools returned. These two read bytes and decide only one thing: is there anything to do?
// Both may say yes for nothing. Neither may say no wrongly, so the rules themselves stay in one place, in CopiesFilter.swift.

/// Whether the two patterns in `Redact` could match at all. Every letter they need is looked for, and what must follow it.
enum RedactHint {
    static func isSpace(_ c: UInt8) -> Bool { c == 32 || c >= 9 && c <= 13 }
    static func isWord(_ c: UInt8) -> Bool { c >= 97 && c <= 122 || c >= 65 && c <= 90 || c >= 48 && c <= 57 }
    static func low(_ c: UInt8) -> UInt8 { c >= 65 && c <= 90 ? c | 32 : c }
    private static let end = Array("\"'`\\,;}])<>".utf8).reduce(into: [Bool](repeating: false, count: 256)) { $0[Int($1)] = true }
    private static let shape: [Bool] = (0...255).map { isWord($0) || Array("_.+=-".utf8).contains($0) }
    /// 1: a name or a shape may start here. 2: a letter or digit. 4: not plain English letters.
    private static let kinds: [UInt8] = (0...255).map { c in (Array("pscktabuegxywhndlo:-".utf8).contains(low(c)) ? 1 : 0) | (isWord(c) ? 2 : 0) | (c >= 128 ? 4 : 0) }

    /// A value of four letters or more, after spaces and quotes.
    private static func value(_ b: UnsafeBufferPointer<UInt8>, _ from: Int) -> Bool {
        var i = from; while i < b.count, isSpace(b[i]) || b[i] == 34 || b[i] == 39 || b[i] == 96 || b[i] == 92 { i += 1 }
        for k in 0..<4 { guard i + k < b.count else { return false }; let c = b[i + k]; if c >= 128 { return true }; if isSpace(c) || end[Int(c)] { return false } }
        return true
    }
    /// What follows a name such as "password": quotes, spaces, then ":", "=", "=>", "is" or "was", and then a value.
    private static func isGiven(_ b: UnsafeBufferPointer<UInt8>, _ from: Int, flag: Bool) -> Bool {
        var i = from; let n = b.count; guard i < n else { return false }
        if flag, b[i] == 32 || b[i] == 61, value(b, i + 1) { return true }
        while i < n, b[i] == 34 || b[i] == 39 || b[i] == 92 { i += 1 }
        let quoted = i > from; let gap = i; while i < n, isSpace(b[i]) { i += 1 }; guard i < n else { return false }
        if b[i] >= 128 { return true }
        if b[i] == 58 || b[i] == 61 { return value(b, i + 1) || i + 1 < n && b[i] == 61 && b[i + 1] == 62 && value(b, i + 2) }
        guard !quoted, i > gap else { return false }
        let w = low(b[i]) == 105 ? 2 : low(b[i]) == 119 ? 3 : 0; guard w > 0, i + w < n, low(b[i + w - 1]) == 115, w == 2 || low(b[i + 1]) == 97 else { return false }
        return b[i + w] >= 128 || isSpace(b[i + w]) && value(b, i + w)
    }
    /// "Bearer" or "basic" and a value after it.
    private static func isBearer(_ b: UnsafeBufferPointer<UInt8>, _ i: Int) -> Bool {
        let n = b.count; guard i == 0 || !isWord(b[i - 1]), let m = has(b, "bearer", i) ? 6 : has(b, "basic", i) ? 5 : nil, i + m < n else { return false }
        var j = i + m; if b[j] >= 128 { return true }; guard isSpace(b[j]) else { return false }
        while j < n, isSpace(b[j]) { j += 1 }
        for q in 0..<8 { guard j + q < n else { return false }; let v = b[j + q]; if v >= 128 { return true }; if isSpace(v) || v == 34 || v == 39 || v == 92 || q < 4 && end[Int(v)] { return false } }
        return true
    }
    /// scheme://name:value
    private static func isSignedLink(_ b: UnsafeBufferPointer<UInt8>, _ i: Int) -> Bool {
        let n = b.count; guard i > 1, has(b, "://", i), isWord(b[i - 1]) || b[i - 1] == 43 || b[i - 1] == 45 || b[i - 1] == 46 else { return false }
        var j = i + 3; while j < n, j - i < 1100, !isSpace(b[j]), b[j] != 47, b[j] != 64, b[j] != 58, b[j] != 34, b[j] != 39 { j += 1 }
        return j < n && (b[j] == 58 && value(b, j + 1) || j - i >= 1100)
    }
    /// Letters that count as "s", "k", "ss" or "st" when large and small are the same. Rare, so the patterns are asked.
    private static func isTwin(_ b: UnsafeBufferPointer<UInt8>, _ i: Int) -> Bool {
        let c = b[i], d = i + 1 < b.count ? b[i + 1] : 0; return c == 0xC5 && d == 0xBF || c == 0xC3 && d == 0x9F || c == 0xE1 && d == 0xBA || c == 0xE2 && d == 0x84 || c == 0xEF && d == 0xAC
    }
    private static func has(_ b: UnsafeBufferPointer<UInt8>, _ w: StaticString, _ i: Int) -> Bool { let m = w.utf8CodeUnitCount, p = w.utf8Start; guard i + m <= b.count else { return false }; for k in 0..<m where low(b[i + k]) != p[k] { return false }; return true }
    /// Where the name before "key" starts, such as in "api_key".
    private static func keyStart(_ b: UnsafeBufferPointer<UInt8>, _ i: Int) -> Int? {
        let e = i > 0 && (b[i - 1] == 95 || b[i - 1] == 45 || b[i - 1] == 32) ? i - 1 : i
        if ends(b, e, "api") { return e - 3 }; if ends(b, e, "private") { return e - 7 }; if ends(b, e, "access") || ends(b, e, "secret") || ends(b, e, "client") { return e - 6 }
        if ends(b, e, "encryption") { return e - 10 }; return ends(b, e, "signing") ? e - 7 : nil
    }

    /// The values after names, flags and links, such as in "password: abcd", just as the first pattern in `Redact` finds them. Nil: there is something else here, so the pattern is asked.
    static func values(_ b: UnsafeBufferPointer<UInt8>) -> [Range<Int>]? {
        enum Found { case none, odd, at(Range<Int>) }
        let n = b.count; var out: [Range<Int>] = [], i = 0, from = 0
        func isQuote(_ c: UInt8) -> Bool { c == 34 || c == 39 || c == 92 }
        func spaces(_ i: Int) -> Int { var j = i; while j < n, j - i < 4, isSpace(b[j]) { j += 1 }; return j }
        func isOdd(_ i: Int) -> Bool { i < n && (b[i] >= 128 || b[i] == 11) }
        func given(_ i: Int) -> Found { var j = spaces(i); if isOdd(j) { return .odd }; let q = j; while j < n, j - q < 4, isQuote(b[j]) || b[j] == 96 { j += 1 }; return run(j) }
        func run(_ j: Int) -> Found {
            if has(b, "[removed]", j) { return .none }; var e = j; while e < n, !isSpace(b[e]), !end[Int(b[e])] { if isOdd(e) { return .odd }; e += 1 }; if isOdd(e) { return .odd }
            // Both short names can also introduce a longer value.
            if e - j == 3, has(b, "psk", j) || has(b, "pwd", j) { return .odd }
            return e - j >= 4 ? .at(j..<e) : .none
        }
        func after(_ i: Int) -> Found {
            var j = i; while j < n, j - i < 4, isQuote(b[j]) { j += 1 }; let k = spaces(j); if isOdd(k) || isOdd(j) { return .odd }; guard k < n else { return .none }
            if b[k] == 58, k + 2 < n, b[k + 1] == 47, b[k + 2] == 47 { return .odd }                       // the start of a link as well
            if b[k] == 58 || b[k] == 61 { let f = given(k + 1); if case .none = f, b[k] == 61, k + 1 < n, b[k + 1] == 62 { return given(k + 2) }; return f }
            guard j == i, k > j else { return .none }; let w = has(b, "is", k) ? k + 2 : has(b, "was", k) ? k + 3 : -1; guard w > 0, w < n else { return .none }
            return isOdd(w) ? .odd : isSpace(b[w]) ? given(w) : .none
        }
        /// --token abcd
        func flagged(_ i: Int) -> Found { guard i < n, b[i] == 32 || b[i] == 61 else { return .none }; var j = i + 1; while j < n, j - i < 3, isQuote(b[j]) { j += 1 }; return run(j) }
        func bearer(_ i: Int, _ m: Int) -> Found {
            if i > 0, b[i - 1] == 95 || isWord(b[i - 1]) { return .none }; let j = spaces(i + m); if i > 0 && b[i - 1] >= 128 || isOdd(j) { return .odd }; guard j > i + m else { return .none }
            for q in j..<j + 8 { guard q < n else { return .none }; if isOdd(q) { return .odd }; if isSpace(b[q]) || isQuote(b[q]) { return .none } }; return run(j)
        }
        /// scheme://name:value. The scheme is a word of its own, of 2 to 13 letters.
        func link(_ i: Int) -> Found {
            var q = i; while q > from, i - q < 13, isWord(b[q - 1]) || b[q - 1] == 43 || b[q - 1] == 45 || b[q - 1] == 46 { q -= 1 }
            while q < i - 1 { let c = low(b[q]); if c >= 97, c <= 122, q == 0 || !isWord(b[q - 1]) && b[q - 1] != 95 { break }; q += 1 }; guard q < i - 1 else { return .none }
            if q > 0, b[q - 1] >= 128 { return .odd }
            var j = i + 3; while j < n, b[j] != 58 { if isOdd(j) || j - i > 200 { return .odd }; if isSpace(b[j]) || b[j] == 47 || b[j] == 64 || b[j] == 34 || b[j] == 39 { return .none }; j += 1 }
            return j < n ? run(j + 1) : .none
        }
        while i < n {
            var m = 0, start = i, canBeFlag = false, direct: Found?
            switch low(b[i]) {
            case 97: if has(b, "authorization", i), isGiven(b, i + 13, flag: false) { return nil }
            case 98: if has(b, "bearer", i) { direct = bearer(i, 6) } else if has(b, "basic", i) { direct = bearer(i, 5) }
            case 58: if has(b, "://", i) { direct = link(i) }
            case 99: if has(b, "credential", i) { m = i + 10 < n && low(b[i + 10]) == 115 ? 11 : 10 } else if has(b, "cookie", i), isGiven(b, i + 6, flag: false) { return nil }
            case 112:
                if has(b, "pass", i) { canBeFlag = has(b, "password", i); m = canBeFlag || has(b, "passcode", i) ? 8 : has(b, "passwd", i) ? 6 : has(b, "passphrase", i) ? 10 : 0 }
                else if has(b, "pwd", i) || has(b, "psk", i) { if i > 0, b[i - 1] >= 128 { return nil }; if i == 0 || !isWord(b[i - 1]) && b[i - 1] != 95 { m = 3 } }
            case 115: if has(b, "secret", i) { m = 6; canBeFlag = true }
            case 116: if has(b, "token", i) { m = 5; canBeFlag = true }
            case 107: if has(b, "key", i), let s = keyStart(b, i) { m = 3; start = s; canBeFlag = has(b, "api-key", s) }
            default: if b[i] >= 128, isTwin(b, i) { return nil }
            }
            if m > 0 {
                let named = start >= from ? after(i + m) : .none
                // As a flag it may match as well. The two agree, or the pattern is asked.
                if canBeFlag, start > from, b[start - 1] == 45 {
                    switch (named, flagged(i + m)) { case (_, .odd): return nil; case (.at(let x), .at(let y)): guard x == y else { return nil }; direct = named; case (.none, let f): direct = f; default: direct = named }
                } else { direct = named }
            }
            switch direct {
            case .odd: return nil
            case .at(let r):
                // A value that starts with another label needs the full pattern, including
                // any separator just beyond this word. Ordinary values keep the byte path.
                if r.upperBound < n {
                    let start = r.lowerBound
                    if has(b, "basic", start) || has(b, "bearer", start) ||
                        might(UnsafeBufferPointer(rebasing: b[start..<min(n, start + 64)])).name { return nil }
                }
                out.append(r); from = r.upperBound; i = r.upperBound; continue
            default: break
            }
            i += 1
        }
        return out
    }
    private static func ends(_ b: UnsafeBufferPointer<UInt8>, _ at: Int, _ w: StaticString) -> Bool {
        let n = w.utf8CodeUnitCount; guard at >= n else { return false }; let p = w.utf8Start; for k in 0..<n where low(b[at - n + k]) != p[k] { return false }; return true
    }

    static func might(_ b: UnsafeBufferPointer<UInt8>) -> (name: Bool, shape: Bool) {
        var name = false, form = false, i = 0, run = 0, runKinds: UInt8 = 0; let n = b.count
        return kinds.withUnsafeBufferPointer { kinds in
            func has(_ w: StaticString, _ i: Int) -> Bool { Self.has(b, w, i) }
            func isFree(_ i: Int) -> Bool { i == 0 || !isWord(b[i - 1]) }
            func long(_ i: Int) -> Bool { guard i + 8 <= n else { return false }; for k in 0..<8 where !shape[Int(b[i + k])] { return false }; return true }
            func given(_ w: StaticString) -> Bool { let m = w.utf8CodeUnitCount; return has(w, i) && isGiven(b, i + m, flag: i > 0 && b[i - 1] == 45) }
            while i < n {
                let c = b[i], k = kinds[Int(c)]
                // An unbroken word of 32 or more that mixes large, small and digits
                if k & 2 != 0 { run += 1; runKinds |= c >= 97 ? 1 : c >= 65 ? 2 : 4 } else {
                    if run >= 32, runKinds == 7, c != 43, c != 47, c != 95, c != 45, isEdge(b, i - run) { form = true }
                    run = 0; runKinds = 0
                }
                if k & 4 != 0 {
                    if isTwin(b, i) { return (true, true) }
                } else if k & 1 != 0 {
                    switch low(c) {
                    case 112: // p
                        if !name { name = has("pass", i) && (given("password") || given("passwd") || given("passphrase") || given("passcode")) || given("pwd") || given("psk") }
                        if !form { form = has("pypi-", i) && isFree(i) && long(i + 5) || has("pk_", i) && isFree(i) && isLive(i) }
                    case 115: // s
                        if !name { name = given("secret") }
                        if !form, isFree(i) { form = has("sk-", i) && long(i + 3) || has("sk_", i) && isLive(i) || has("shpat_", i) && long(i + 6) || has("sbp_", i) && long(i + 4) || has("sg.", i) && long(i + 3) }
                    case 99: // c
                        if !name { name = given("credential") || given("credentials") || given("cookie") }
                    case 107: // k
                        if !name, has("key", i), let k = keyStart(b, i) { name = isGiven(b, i + 3, flag: k > 0 && b[k - 1] == 45) }
                    case 116: // t
                        if !name { name = given("token") }
                    case 97: // a
                        if !name { name = given("authorization") }
                        if !form, isFree(i) { form = (has("aiza", i) || has("akia", i) || has("asia", i)) && long(i + 4) || has("age-secret-key-", i) && long(i + 15) }
                    case 98: // b
                        if !name { name = isBearer(b, i) }
                    case 58: // :
                        if !name { name = isSignedLink(b, i) }
                    case 45: if !form { form = has("-----begin", i) }
                    case 103: // g
                        if !form, isFree(i) { form = i + 4 <= n && low(b[i + 1]) == 104 && b[i + 3] == 95 && long(i + 4) || has("github_pat_", i) && long(i + 11) || has("glpat-", i) && long(i + 6) || has("gsk_", i) && long(i + 4) }
                    case 120: if !form, isFree(i) { form = has("xox", i) && i + 5 <= n && b[i + 4] == 45 && long(i + 5) || has("xai-", i) && long(i + 4) }
                    case 121: if !form, isFree(i) { form = has("ya29.", i) && long(i + 5) }
                    case 119: if !form, isFree(i) { form = has("whsec_", i) && long(i + 6) }
                    case 104: if !form, isFree(i) { form = has("hf_", i) && long(i + 3) }
                    case 110: if !form, isFree(i) { form = has("npm_", i) && long(i + 4) }
                    case 100: if !form, isFree(i) { form = has("dop_v1_", i) && long(i + 7) }
                    case 108: if !form, isFree(i) { form = has("lin_api_", i) && long(i + 8) }
                    case 111: if !form, isFree(i) { form = has("op_", i) && long(i + 3) }
                    case 101: if !form { form = i + 8 <= n && c == 101 && b[i + 1] == 121 && b[i + 2] == 74 && (3..<8).allSatisfy { isWord(b[i + $0]) || b[i + $0] == 95 || b[i + $0] == 45 } }
                    default: break
                    }
                    // r of rk_live_ is not in the table of first letters: it is seen from its k, below.
                }
                if !form, c | 32 == 114, i + 1 < n, low(b[i + 1]) == 107, has("rk_", i), isFree(i) { form = isLive(i) }
                if name, form { return (true, true) }
                i += 1
            }
            func isLive(_ i: Int) -> Bool { has("live_", i + 3) && long(i + 8) || has("test_", i + 3) && long(i + 8) }
            if run >= 32, runKinds == 7, isEdge(b, n - run) { form = true }
            return (name, form)
        }
    }
    private static func isEdge(_ b: UnsafeBufferPointer<UInt8>, _ i: Int) -> Bool { i == 0 || !(b[i - 1] == 43 || b[i - 1] == 47 || b[i - 1] == 95 || b[i - 1] == 45) }
}

/// One line of JSON, read as bytes. It finds the long values that `ChatFilter` leaves out in any case, so they need not be read twice, and says
/// whether anything else in the line could change. A line it does not fully understand is `odd`, and goes the long way round.
final class LineLook {
    struct Edit { var from: Int, to: Int, with: StaticString }
    private(set) var edits: [Edit] = [], needs = false, isOdd = false
    /// From the top of the line and from its payload: what `ChatFacts` may want to read.
    private(set) var time: Range<Int>?, type: Range<Int>?, hasPlace = false, isSide = false
    private var b = UnsafeBufferPointer<UInt8>(start: nil, count: 0), n = 0, text = [UInt8](), names = [Name?](repeating: nil, count: 512)
    private var inner: LineLook?
    // What the last value read was
    private var isEmpty = false, isPlain = true, isForeign = false      // isForeign: more than plain letters, anywhere in the line
    private struct Name { var word: [UInt8], kind: UInt16 }
    private static let always: UInt16 = 1, result: UInt16 = 2, sealed: UInt16 = 4, picture: UInt16 = 8, type: UInt16 = 16, secret: UInt16 = 32, id: UInt16 = 64, data: UInt16 = 128, odd: UInt16 = 256, given: UInt16 = 512
    private struct Wait { var kind: UInt16, from: Int, to: Int, first: UInt8, isEmpty: Bool, isPlain: Bool, edits: Int }
    static let short = 64                   // a value shorter than this is left where it is

    func read(_ line: UnsafeBufferPointer<UInt8>) {
        b = line; n = line.count; edits.removeAll(keepingCapacity: true); needs = false; isOdd = false; time = nil; type = nil; hasPlace = false; isSide = false
        isForeign = false; let i = space(0); guard i < n, b[i] == 123 else { isOdd = true; return }
        let e = object(i, depth: 0, isTop: true); if e < 0 || space(e) != n || isForeign && !Self.isText(line) { isOdd = true }
        b = UnsafeBufferPointer(start: nil, count: 0)
    }
    /// The line without what is left out in any case.
    func shorter(_ line: UnsafeBufferPointer<UInt8>) -> Data {
        var d = Data(capacity: 1024), at = 0
        for e in edits { d.append(UnsafeBufferPointer(rebasing: line[at..<e.from])); d.append(34); d.append(e.with.utf8Start, count: e.with.utf8CodeUnitCount); d.append(34); at = e.to }
        d.append(UnsafeBufferPointer(rebasing: line[at...])); return d
    }
    private static func isText(_ b: UnsafeBufferPointer<UInt8>) -> Bool { (try? UTF8Span(validating: Span(_unsafeElements: b))) != nil }

    // MARK: The parts of a line. Each gives where it ends, or -1 when the line is odd
    @inline(__always) private func space(_ i: Int) -> Int { var i = i; while i < n, b[i] == 32 || b[i] == 13 || b[i] == 9 { i += 1 }; return i }
    /// From the first quote. `isPlain`: only plain letters, and nothing was written with a backslash.
    private func string(_ start: Int) -> Int {
        var i = start + 1; isPlain = true; let r = UnsafeRawPointer(b.baseAddress!), ones: UInt64 = 0x0101010101010101, tops: UInt64 = 0x8080808080808080
        while true {
            // Eight letters at a time, up to a quote, a backslash or something that may not be there. The lowest bit found is exact.
            while i + 8 <= n {
                let x = UInt64(littleEndian: r.loadUnaligned(fromByteOffset: i, as: UInt64.self)), q = x ^ (ones &* 34), s = x ^ (ones &* 92)
                let stop = ((q &- ones) & ~q | (s &- ones) & ~s | (x &- ones &* 32) & ~x) & tops
                if stop == 0 { if x & tops != 0 { isPlain = false; isForeign = true }; i += 8; continue }
                let k = stop.trailingZeroBitCount; if x & tops & (1 << UInt64(k) &- 1) != 0 { isPlain = false; isForeign = true }; i += k >> 3; break
            }
            while i < n, b[i] != 34, b[i] != 92, b[i] >= 32 { if b[i] > 127 { isPlain = false; isForeign = true }; i += 1 }
            guard i < n, b[i] >= 32 else { return -1 }
            if b[i] == 34 { isEmpty = i == start + 1; return i + 1 }
            isPlain = false; guard i + 1 < n else { return -1 }
            switch b[i + 1] {
            case 34, 92, 47, 98, 102, 110, 114, 116: i += 2
            case 117:
                guard let u = hex(i + 2), u != 0 else { return -1 }; i += 6
                if u >= 0xD800, u < 0xE000 { guard u < 0xDC00, i + 1 < n, b[i] == 92, b[i + 1] == 117, let v = hex(i + 2), v >= 0xDC00, v < 0xE000 else { return -1 }; i += 6 }
            default: return -1
            }
        }
    }
    private func hex(_ i: Int) -> UInt32? {
        guard i + 4 <= n else { return nil }; var v: UInt32 = 0
        for k in i..<i + 4 { let c = b[k]; guard c < 128, let d = c >= 48 && c <= 57 ? c - 48 : (c | 32) >= 97 && (c | 32) <= 102 ? (c | 32) - 87 : nil else { return nil }; v = v << 4 | UInt32(d) }; return v
    }
    private func number(_ start: Int) -> Int {
        var i = start; if b[i] == 45 { i += 1 }; let d = i; while i < n, b[i] >= 48, b[i] <= 57 { i += 1 }
        guard i > d, i - d < 18, i - d == 1 || b[d] != 48 else { return -1 }
        if i < n, b[i] == 46 { let f = i + 1; i = f; while i < n, b[i] >= 48, b[i] <= 57 { i += 1 }; guard i > f, i - f < 30 else { return -1 } }
        return i < n && (b[i] | 32 == 101 || b[i] == 46) ? -1 : i
    }
    private func word(_ i: Int, _ w: StaticString) -> Int { let m = w.utf8CodeUnitCount; guard i + m <= n, memcmp(b.baseAddress! + i, w.utf8Start, m) == 0 else { return -1 }; return i + m }

    /// Any value, only to know where it ends and that it is sound.
    private func skip(_ i: Int, _ depth: Int) -> Int {
        guard i < n, depth < 64 else { return -1 }
        switch b[i] {
        case 34: return string(i)
        case 123, 91:
            let isObject = b[i] == 123, close: UInt8 = isObject ? 125 : 93; var j = space(i + 1); if j < n, b[j] == close { isEmpty = true; return j + 1 }
            while true {
                if isObject { guard j < n, b[j] == 34 else { return -1 }; j = string(j); guard j > 0 else { return -1 }; j = space(j); guard j < n, b[j] == 58 else { return -1 }; j = space(j + 1) }
                j = skip(j, depth + 1); guard j > 0 else { return -1 }; j = space(j); guard j < n else { return -1 }
                if b[j] == close { isEmpty = false; return j + 1 }; guard b[j] == 44 else { return -1 }; j = space(j + 1)
            }
        case 116: return word(i, "true")
        case 102: return word(i, "false")
        case 110: return word(i, "null")
        default: return number(i)
        }
    }
    private func has(_ from: Int, _ to: Int, _ w: StaticString) -> Bool { to - from >= w.utf8CodeUnitCount && memmem(b.baseAddress! + from, to - from, w.utf8Start, w.utf8CodeUnitCount) != nil }
    private func isWord(_ from: Int, _ to: Int, _ w: StaticString) -> Bool { to - from == w.utf8CodeUnitCount && memcmp(b.baseAddress! + from, w.utf8Start, to - from) == 0 }

    /// What the rules say of a name. The same few names come again and again.
    private func name(_ from: Int, _ to: Int) -> UInt16 {
        let m = to - from
        var h = UInt32(m) &* 31 &+ UInt32(b[from]); h = h &* 31 &+ UInt32(b[to - 1]); h = h &* 31 &+ UInt32(b[from + m / 2]); h = h &* 31 &+ UInt32(b[from + m / 3]); let slot = Int(h & 511)
        if let x = names[slot], x.word.count == m, x.word.withUnsafeBufferPointer({ memcmp($0.baseAddress!, b.baseAddress! + from, m) }) == 0 { return x.kind }
        let w = Array(b[from..<to]), s = String(decoding: w, as: UTF8.self); var k: UInt16 = 0
        if ChatFilter.always.contains(s) || s == "attachment" { k |= Self.always }; if ChatFilter.results.contains(s) { k |= Self.result }; if ChatFilter.sealed.contains(s) { k |= Self.sealed }
        if ChatFilter.pictureKeys.contains(s) { k |= Self.picture }; if s == "type" { k |= Self.type }; if s == "data" { k |= Self.data }; if Redact.isSecret(s) { k |= Self.secret }; if s == "arguments" { k |= Self.given }
        let l = s.lowercased(); if l.hasSuffix("id") { k |= Self.id }; if Redact.found(in: s) { k |= Self.odd }
        if m <= 64 { names[slot] = Name(word: w, kind: k) }; return k
    }

    private func object(_ start: Int, depth: Int, isTop: Bool = false, isPayload: Bool = false) -> Int {
        guard depth < 64 else { return -1 }
        var i = space(start + 1); if i < n, b[i] == 125 { isEmpty = true; return i + 1 }
        var typed = false, isResult = false, isPicture = false, isRedacted = false, waits: [Wait] = []
        while true {
            guard i < n, b[i] == 34 else { return -1 }; let from = i + 1; i = string(i); guard i > 0, isPlain, !isEmpty else { return -1 }
            let to = i - 1, k = name(from, to); if k & Self.odd != 0 { return -1 }
            i = space(i); guard i < n, b[i] == 58 else { return -1 }; i = space(i + 1); guard i < n else { return -1 }
            let v = i, c = b[i]
            if k & Self.type != 0 {
                guard !typed else { return -1 }; typed = true; i = skip(i, depth); guard i > 0 else { return -1 }
                if c == 34 {
                    guard isPlain else { return -1 }; let a = v + 1, e = i - 1; if isTop { type = a..<e }
                    isResult = has(a, e, "tool_result") || e - a >= 7 && isWord(e - 7, e, "_output") || ChatFilter.ends.contains { x in x.utf8.count == e - a && x.utf8.elementsEqual(b[a..<e]) }
                    isPicture = isWord(a, e, "image") || isWord(a, e, "input_image") || isWord(a, e, "image_url") || isWord(a, e, "document") || isWord(a, e, "input_file") || isWord(a, e, "input_audio") || isWord(a, e, "base64")
                    isRedacted = isWord(a, e, "redacted_thinking")
                }
            } else if c == 110 { i = word(i, "null"); guard i > 0 else { return -1 }; if isTop, isWord(from, to, "timestamp") { needs = true } }
            else if k & (Self.always | Self.sealed) != 0 { i = skip(i, depth); guard i > 0 else { return -1 }; leave(v, i, c) }
            else if k & Self.secret != 0 {
                i = skip(i, depth); guard i > 0 else { return -1 }; if c != 34 && c != 123 && c != 91 || !isEmpty { needs = true }
            } else if typed, isResult && k & Self.result != 0 || isRedacted && k & Self.data != 0 { i = skip(i, depth); guard i > 0 else { return -1 }; leave(v, i, c) }
            else if typed, isPicture, c == 34, k & Self.picture != 0 { i = string(i); guard i > 0 else { return -1 }; shot(v, i) }
            else {
                let had = edits.count, isBody = isTop && (isWord(from, to, "payload") || isWord(from, to, "message"))
                i = value(i, k, depth, isBody); guard i > 0 else { return -1 }
                if !typed, k & (Self.result | Self.picture | Self.data) != 0 { waits.append(Wait(kind: k, from: v, to: i, first: c, isEmpty: isEmpty, isPlain: isPlain, edits: had)) }
                if isTop || isPayload {
                    if isTop, isWord(from, to, "timestamp") { if c == 34, time == nil, isPlain { time = v + 1..<i - 1 } else { needs = true } }
                    if isWord(from, to, "cwd") || isTop && isWord(from, to, "project") { hasPlace = true }
                    if isTop, isWord(from, to, "isSidechain"), c == 116 { isSide = true }
                }
            }
            i = space(i); guard i < n else { return -1 }
            if b[i] == 125 { i += 1; break }; guard b[i] == 44 else { return -1 }; i = space(i + 1)
        }
        // The type came after some of what it decides about.
        if isResult || isPicture || isRedacted, !waits.isEmpty {
            for w in waits.reversed() where isResult && w.kind & Self.result != 0 || isRedacted && w.kind & Self.data != 0 || isPicture && w.first == 34 && w.kind & Self.picture != 0 {
                needs = true; edits.removeAll { $0.from >= w.from && $0.to <= w.to }
                if isResult && w.kind & Self.result != 0 || isRedacted && w.kind & Self.data != 0 { isEmpty = w.isEmpty; isPlain = w.isPlain; leave(w.from, w.to, w.first) }
            }
            edits.sort { $0.from < $1.from }
        }
        isEmpty = false; return i
    }
    /// Left out whole, whatever is in it. The short ones and the empty ones are for the rules to judge.
    private func leave(_ from: Int, _ to: Int, _ first: UInt8) {
        guard first == 34 || first == 123 || first == 91 else { needs = true; return }; if isEmpty { return }         // a number or a yes goes too
        needs = true; if first != 34 || to - from > (isPlain ? Self.short : 200) { edits.append(Edit(from: from, to: to, with: "-")) }
    }
    /// A picture, or a link to one.
    private func shot(_ from: Int, _ to: Int) { if isEmpty { return }; needs = true; if isPlain, to - from > 210 { edits.append(Edit(from: from, to: to, with: "data:")) } }

    private func value(_ i: Int, _ k: UInt16, _ depth: Int, _ isBody: Bool) -> Int {
        guard i < n, depth < 64 else { return -1 }
        switch b[i] {
        case 34:
            let e = string(i); guard e > 0 else { return -1 }; let a = i + 1, z = e - 1, empty = isEmpty, plain = isPlain
            if z - a >= 5, isWord(a, a + 5, "data:") {
                if plain, z - a > Self.short, has(a, min(z, a + 200), ";base64,") { needs = true; edits.append(Edit(from: i, to: e, with: "data:;base64,")); return e }
                needs = true
            }
            if !needs, z - a >= 8 {
                let whole = UnsafeBufferPointer(rebasing: b[a..<z])
                if k & Self.id != 0 { needs = !plain || z - a > 128 || Redact.couldBeKnown(whole) || has(a, z, " ") && Redact.couldChange(whole) }
                else if plain { needs = Redact.couldChange(whole) || k & Self.given != 0 && b[a] == 123 }
                else { unpack(a, z); needs = text.withUnsafeBufferPointer { Redact.couldChange($0) || k & Self.given != 0 && $0.first == 123 && couldChange($0) } }
            }
            isEmpty = empty; isPlain = plain; return e
        case 123: return object(i, depth: depth + 1, isPayload: isBody)
        case 91:
            var j = space(i + 1); if j < n, b[j] == 93 { isEmpty = true; return j + 1 }
            while true { j = value(j, 0, depth + 1, false); guard j > 0 else { return -1 }; j = space(j); guard j < n else { return -1 }; if b[j] == 93 { isEmpty = false; return j + 1 }; guard b[j] == 44 else { return -1 }; j = space(j + 1) }
        default: return skip(i, depth)
        }
    }
    /// What a tool was given is a line of JSON of its own, inside a text. The same questions are asked of it.
    private func couldChange(_ t: UnsafeBufferPointer<UInt8>) -> Bool { let l = inner ?? LineLook(); inner = l; l.read(t); return l.isOdd || l.needs || !l.edits.isEmpty }
    /// What the string says once its backslashes are read. `string` has checked them.
    private func unpack(_ from: Int, _ to: Int) {
        text.removeAll(keepingCapacity: true); var i = from
        while i < to {
            guard let p = memchr(b.baseAddress! + i, 92, to - i) else { text.append(contentsOf: b[i..<to]); return }
            let j = p.assumingMemoryBound(to: UInt8.self) - UnsafeMutablePointer(mutating: b.baseAddress!); if j > i { text.append(contentsOf: b[i..<j]) }
            i = j + 2
            switch b[j + 1] {
            case 110: text.append(10); case 116: text.append(9); case 114: text.append(13); case 98: text.append(8); case 102: text.append(12)
            case 117:
                var u = hex(j + 2) ?? 0xFFFD; i = j + 6; if u >= 0xD800, u < 0xDC00 { u = 0x10000 + (u - 0xD800) << 10 + ((hex(j + 8) ?? 0xDC00) - 0xDC00); i = j + 12 }
                text.append(contentsOf: UTF8.encode(Unicode.Scalar(u) ?? "\u{FFFD}")!)
            default: text.append(b[j + 1])
            }
        }
    }
}
