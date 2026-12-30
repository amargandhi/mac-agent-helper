import Foundation
import SQLite3

/// How the words of a chat are cut for searching: one way for every language, by script and never by a list of words.
/// Letters between two gaps are one word, as in SQLite's own cutter. Scripts that are written without gaps (Chinese, Japanese, Thai, Khmer, Lao,
/// Burmese), Korean, whose endings are joined on, and emoji are kept as overlapping pairs of signs: ABC is AB, BC and C. So a word of any length
/// is found inside a sentence: two signs or more by the pairs in a row, and one sign by the start of a pair.
/// Forms that mean the same are one: capital and small, full and half width, with and without accents or vowel points, hiragana and katakana,
/// simplified and traditional signs, and digits of any script. Only what is looked up is changed. The text itself stays as it was written.
public final class SearchText {
    enum Kind: UInt32 { case gap = 1, letter, sign, mark, silent }          // mark: belongs to the sign or letter before. silent: as if it were not there
    /// What each sign becomes, worked out by macOS when it is first met. The memory is only taken for scripts that are used.
    private let near = UnsafeMutablePointer<UInt32>(OpaquePointer(calloc(0x10000, 4)!)); private var far: [UInt32: UInt32] = [:], several: [[UInt32]] = []
    private var buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 256), room = 256
    private static let isSeveral: UInt32 = 1 << 31
    public init() {}
    deinit { free(near); buffer.deallocate() }

    // MARK: - What one sign becomes

    private static func isSign(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1100...0x11FF, 0x1780...0x17FF, 0x3005...0x3007, 0x3041...0x3096, 0x309D...0x309F, 0x30A1...0x30FA, 0x30FC...0x30FF, 0x3105...0x312F, 0x31F0...0x31FF, 0xAC00...0xD7FB, 0x1F1E6...0x1F1FF: true
        case 0x1F3FB...0x1F3FF: false                  // the colour of a skin
        default: u.properties.isIdeographic || u.value > 0x2100 && u.properties.isEmoji
        }
    }
    private static func kind(_ u: Unicode.Scalar) -> Kind {
        if isSign(u) { switch u.properties.generalCategory { case .nonspacingMark, .spacingMark: return .mark; default: return .sign } }
        switch u.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber, .privateUse: return u.value == 0x0640 ? .silent : .letter      // 0640 only makes an Arabic word longer
        case .nonspacingMark, .spacingMark, .enclosingMark:
            // Accents and vowel points. In the scripts of India and South-East Asia, and in kana, a mark is a sound of its own.
            return (0x0900..<0x1AB0).contains(u.value) || u.value == 0x3099 || u.value == 0x309A || (0xA800..<0xAC00).contains(u.value) || (0x11000..<0x12000).contains(u.value) ? (u.properties.canonicalCombiningClass.rawValue == 7 ? .silent : .mark) : .silent
        case .format: return u.value == 0x200B ? .gap : .silent
        case .modifierSymbol: return (0x1F3FB...0x1F3FF).contains(u.value) ? .silent : .gap                                                                         // the colour of a skin
        default: return .gap
        }
    }
    private static func work(_ u: Unicode.Scalar) -> [UInt32] {
        var out: [UInt32] = []
        func add(_ v: UInt32, _ k: Kind) { out.append(k.rawValue << 24 | v) }
        for x in String(u).precomposedStringWithCompatibilityMapping.unicodeScalars {
            if isSign(x), kind(x) == .sign {
                if (0x30A1...0x30F6).contains(x.value) || x.value == 0x30FD || x.value == 0x30FE { add(x.value - 0x60, .sign) }
                else if x.properties.isIdeographic { for y in (String(x).applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? String(x)).unicodeScalars { add(y.value, .sign) } }
                else if let n = x.properties.numericType, n == .decimal, let d = x.properties.numericValue { add(48 + UInt32(d), .letter) }
                else { add(x.value, .sign) }
                continue
            }
            if x.properties.numericType == .decimal, let d = x.properties.numericValue { add(48 + UInt32(d), .letter); continue }
            guard kind(x) == .letter else { add(x.value, kind(x)); continue }
            var s = String(x).decomposedStringWithCanonicalMapping.lowercased()
            if x.properties.isAlphabetic, x.value < 0x250 || (0x1E00..<0x1F00).contains(x.value) { s = s.applyingTransform(StringTransform("Latin-ASCII"), reverse: false)?.lowercased() ?? s }     // ł, đ, ø, ı, ß, æ
            for y in s.decomposedStringWithCanonicalMapping.unicodeScalars { let k = kind(y); if k != .silent { add(y.value == 0x03C2 ? 0x03C3 : y.value, k) } }                                   // ς at the end of a Greek word is σ
        }
        return out.isEmpty ? [Kind.silent.rawValue << 24] : out
    }
    private func look(_ v: UInt32) -> UInt32 {
        if v < 0x10000 { let k = near[Int(v)]; if k != 0 { return k } } else if let k = far[v] { return k }
        var k = Kind.gap.rawValue << 24
        if let u = Unicode.Scalar(v) { let w = Self.work(u); if w.count == 1 { k = w[0] } else { k = Self.isSeveral | UInt32(several.count); several.append(w) } }
        if v < 0x10000 { near[Int(v)] = k } else { far[v] = k }
        return k
    }

    // MARK: - Cutting

    /// Each word or pair with its place in the text, in bytes. `isQuestion`: only what must be there, so without the last sign by itself.
    /// The answer is that of `out`: anything but 0 ends it.
    @discardableResult func cut(_ p: UnsafePointer<UInt8>, _ n: Int, isQuestion: Bool = false, _ out: (UnsafePointer<UInt8>, Int, Int, Int) -> Int32) -> Int32 {
        var i = 0, used = 0, start = 0, end = 0, inLetters = false      // the word so far, or the sign before and this one
        var first = 0, second = 0, signs = 0, last: UInt32 = 0, lastAt = 0       // first: bytes of the sign before. second: where this one starts in the text
        func put(_ v: UInt32) {
            if used + 4 > room { let more = UnsafeMutablePointer<UInt8>.allocate(capacity: room * 2); memcpy(more, buffer, used); buffer.deallocate(); buffer = more; room *= 2 }
            last = v; lastAt = used
            if v < 0x80 { buffer[used] = UInt8(v); used += 1 }
            else if v < 0x800 { buffer[used] = UInt8(0xC0 | v >> 6); buffer[used + 1] = UInt8(0x80 | v & 63); used += 2 }
            else if v < 0x10000 { buffer[used] = UInt8(0xE0 | v >> 12); buffer[used + 1] = UInt8(0x80 | v >> 6 & 63); buffer[used + 2] = UInt8(0x80 | v & 63); used += 3 }
            else { buffer[used] = UInt8(0xF0 | v >> 18); buffer[used + 1] = UInt8(0x80 | v >> 12 & 63); buffer[used + 2] = UInt8(0x80 | v >> 6 & 63); buffer[used + 3] = UInt8(0x80 | v & 63); used += 4 }
        }
        func pair() -> Int32 {                  // the sign before and this one, which then becomes the one before
            if signs > 1 { let rc = out(buffer, used, start, end); if rc != 0 { return rc }; memmove(buffer, buffer + first, used - first); used -= first }
            start = second; first = used; return 0
        }
        func finish() -> Int32 {
            defer { used = 0; signs = 0; inLetters = false; last = 0 }
            if inLetters { return used > 0 ? out(buffer, used, start, end) : 0 }
            guard signs > 0 else { return 0 }
            if isQuestion, signs > 2, last == 0x30FC { return 0 }                // サーバー is also written サーバ
            let rc = pair(); return rc != 0 || isQuestion && signs > 1 ? rc : out(buffer, used, start, end)
        }
        func take(_ k: UInt32, _ from: Int, _ to: Int) -> Int32 {
            let v = k & 0xFFFFFF
            switch Kind(rawValue: k >> 24 & 0x7F) ?? .gap {
            case .gap: return finish()
            case .silent: if used > 0 { end = to }
            case .letter:
                if !inLetters { let rc = finish(); if rc != 0 { return rc }; inLetters = true; start = from }
                put(v); end = to
            case .mark:
                guard used > 0 else { break }
                if v == 0x3099 || v == 0x309A, (0x3041...0x309D).contains(last) { let w = last == 0x3046 ? 0x3094 : last + v - 0x3098; used = lastAt; put(w) } else { put(v) }     // か and its two dots are が
                end = to
            case .sign:
                // A Korean sign can be written in its two or three parts, as macOS does in the names of files.
                if signs > 0, (0x1161...0x1175).contains(v), (0x1100...0x1112).contains(last) { let w = 0xAC00 + ((last - 0x1100) * 21 + v - 0x1161) * 28; used = lastAt; put(w); end = to; break }
                if signs > 0, (0x11A8...0x11C2).contains(v), (0xAC00...0xD7A3).contains(last), (last - 0xAC00) % 28 == 0 { let w = last + v - 0x11A7; used = lastAt; put(w); end = to; break }
                if inLetters { let rc = finish(); if rc != 0 { return rc } }
                if signs > 0 { let rc = pair(); if rc != 0 { return rc } } else { start = from }
                signs += 1; second = from; put(v); end = to
            }
            return 0
        }
        while i < n {
            let b = p[i]
            if b < 0x80 {
                let isWord = b >= 97 && b <= 122 || b >= 48 && b <= 57, isCapital = b >= 65 && b <= 90
                if isWord || isCapital {
                    if !inLetters { let rc = finish(); if rc != 0 { return rc }; inLetters = true; start = i }
                    if used + 4 > room { put(UInt32(isCapital ? b + 32 : b)) } else { buffer[used] = isCapital ? b + 32 : b; used += 1 }
                    i += 1; end = i
                } else { if used > 0 { let rc = finish(); if rc != 0 { return rc } }; i += 1 }
                continue
            }
            let from = i; var v: UInt32, more: Int
            if b >= 0xF0 { v = UInt32(b & 7); more = 3 } else if b >= 0xE0 { v = UInt32(b & 15); more = 2 } else { v = UInt32(b & 31); more = 1 }
            i += 1; while more > 0, i < n, p[i] & 0xC0 == 0x80 { v = v << 6 | UInt32(p[i] & 63); i += 1; more -= 1 }
            let k = look(more == 0 && b >= 0xC0 ? v : 0xFFFFFF)
            if k & Self.isSeveral == 0 { let rc = take(k, from, i); if rc != 0 { return rc } }
            else { for x in several[Int(k & ~Self.isSeveral)] { let rc = take(x, from, i); if rc != 0 { return rc } } }
        }
        return finish()
    }

    // MARK: - What was asked for

    /// One word of a question as it was typed, or a run of signs that are written without gaps.
    public struct Word: Sendable, Equatable { public let text: String, signs: Int; public init(text: String, signs: Int) { self.text = text; self.signs = signs }; public var isSigns: Bool { signs > 0 }; public var isASCII: Bool { text.precomposedStringWithCompatibilityMapping.utf8.allSatisfy { $0 < 0x80 } } }
    private static let shared = SearchText(), lock = NSLock()
    static func use<T>(_ f: (SearchText) -> T) -> T { lock.lock(); defer { lock.unlock() }; return f(shared) }

    public static func words(_ q: String) -> [Word] {
        let u = Array(String(String.UnicodeScalarView(q.unicodeScalars.prefix(1024))).utf8); var out: [Word] = [], from = 0, to = 0, n = 0
        func done() { if n > 0 { out.append(Word(text: String(decoding: u[from..<to], as: UTF8.self), signs: n)) }; n = 0 }
        use { c in _ = c.cut(u, u.count) { p, size, a, b in
            let isSign = Self.startsWithSign(UnsafeBufferPointer(start: p, count: size))
            if !isSign { done(); out.append(Word(text: String(decoding: u[a..<b], as: UTF8.self), signs: 0)); return 0 }
            // Pairs that go on from each other are one run. Each holds the sign after it, but for the last.
            if n > 0, a >= to { done() }; if n == 0 { from = a }; n += 1; to = max(to, b); return 0
        } }
        done(); return out
    }
    private static func startsWithSign(_ b: UnsafeBufferPointer<UInt8>) -> Bool { guard let u = String(decoding: b, as: UTF8.self).unicodeScalars.first, u.value >= 0x80 else { return false }; return isSign(u) }
    /// The form all its forms share, for lists that are not in an index.
    public static func folded(_ s: String) -> String {
        if s.utf8.allSatisfy({ $0 < 0x80 }) { return s.lowercased() }
        return use { c in var out = String.UnicodeScalarView()
            for u in s.precomposedStringWithCanonicalMapping.unicodeScalars { let k = c.look(u.value), all = k & isSeveral == 0 ? [k] : c.several[Int(k & ~isSeveral)]
                for x in all { switch Kind(rawValue: x >> 24 & 0x7F) ?? .gap { case .silent: break; case .gap: out.append(u); default: if let y = Unicode.Scalar(x & 0xFFFFFF) { out.append(y) } } } }
            return String(out).precomposedStringWithCanonicalMapping.lowercased() }
    }
    /// True when SQLite's own cutter cannot be relied on for this text: it holds a letter, a sign or a mark that is not plain English.
    public static func needsMore(_ s: String) -> Bool {
        var s = s; return s.withUTF8 { b in guard b.contains(where: { $0 >= 0x80 }) else { return false }
            return use { c in for u in Unicode.UTF8.Decoded(b) where u >= 0x80 { let k = c.look(u); if k & isSeveral != 0 || [Kind.letter, .sign, .mark].contains(Kind(rawValue: k >> 24)) { return true } }; return false } }
    }

    // MARK: - Where a text says it

    private struct Said { var places: [(from: Int, to: Int, isSign: Bool)] = [], hits: [(word: Int, first: Int, from: Int, to: Int)] = [] }
    /// `isLoose`: words that only have to begin like this.
    private static func said(_ words: [String], isLoose: Bool, isShort: Bool = false, _ u: [UInt8]) -> Said { use { c in
        var asked: [[[UInt8]]] = []; for w in words { let b = Array(w.utf8); var t: [[UInt8]] = []; c.cut(b, b.count, isQuestion: true) { p, n, _, _ in t.append(Array(UnsafeBufferPointer(start: p, count: n))); return 0 }; asked.append(t) }
        var out = Said(), going = [[Int]](repeating: [], count: asked.count)        // going: how far each word has got, for each place it may have begun
        var seen = [Int](repeating: -1_000_000, count: asked.count), stop = 4_000_000     // seen: where each word was last. Once all are near each other, the rest need not be read
        c.cut(u, u.count) { p, n, from, to in
            let i = out.places.count, sign = p[0] >= 0x80 && startsWithSign(UnsafeBufferPointer(start: p, count: n)); out.places.append((from, to, sign))
            for w in asked.indices { let t = asked[w]; if t.isEmpty || going[w].isEmpty && t[0][0] != p[0] { continue }; var next: [Int] = []
                for k in going[w] + [0] { let x = t[k], isLast = k == t.count - 1, starts = isLast && (isLoose || sign && t.count == 1)
                    guard starts ? n >= x.count : n == x.count, memcmp(p, x, x.count) == 0 else { continue }
                    if isLast { out.hits.append((w, i - k, out.places[i - k].from, starts && n > x.count && sign ? -1 : to)); seen[w] = i } else { next.append(k + 1) } }
                going[w] = next }
            if isShort, stop == 4_000_000, seen.allSatisfy({ i - $0 < 16 }) { stop = i + 100 }
            return i < stop ? 0 : 1
        }
        // One sign is found by the pair it begins, and only that sign is meant.
        for h in out.hits.indices where out.hits[h].to < 0 { let i = out.hits[h].first; let next = i + 1 < out.places.count ? out.places[i + 1].from : out.places[i].to; out.hits[h].to = min(out.places[i].to, max(next, out.places[i].from + 1)) }
        return out } }
    /// The places in a text that a question found, at whole signs, in the text as it was written.
    public static func marks(_ q: String, in text: String) -> [Range<String.Index>] {
        let u = Array(text.utf8), s = said(words(q).map(\.text), isLoose: false, u); var out: [Range<Int>] = []
        for h in s.hits.sorted(by: { ($0.from, $0.to) < ($1.from, $1.to) }) { if let l = out.last, h.from < l.upperBound { out[out.count - 1] = l.lowerBound..<max(l.upperBound, h.to) } else { out.append(h.from..<h.to) } }
        return out.map { text.utf8.index(text.startIndex, offsetBy: $0.lowerBound)..<text.utf8.index(text.startIndex, offsetBy: $0.upperBound) }
    }
    /// The part that says most of it: some 22 words, or twice as many signs.
    public static func excerpt(_ text: String, _ words: [String], isLoose: Bool = false) -> String {
        let u = Array(text.utf8), s = said(words, isLoose: isLoose, isShort: true, u); guard !s.places.isEmpty else { return text }
        func weight(_ i: Int) -> Int { s.places[i].isSign ? 5 : 11 }; let most = 22 * 11
        var best = 0, first = s.hits.first?.first ?? 0
        for (i, h) in s.hits.enumerated().prefix(2000) { var end = h.first, left = most * 3 / 4; while end < s.places.count, left > 0 { left -= weight(end); end += 1 }
            let n = Set(s.hits[i...].prefix(64).lazy.filter { $0.first < end }.map(\.word)).count; if n > best { best = n; first = h.first }; if n == words.count { break } }
        // A little of what comes before, from the start of the sentence when that is near.
        var from = first, left = most / 4
        while from > 0, left > 0 { let gap = u[s.places[from - 1].to..<max(s.places[from - 1].to, s.places[from].from)]; if gap.contains(10) || gap.starts(with: [46]) && gap.count > 1 || gap.starts(with: [0xE3, 0x80, 0x82]) { break }; left -= weight(from - 1); from -= 1 }
        var to = from; left = most; while to < s.places.count, left > 0 { left -= weight(to); to += 1 }
        let a = from == 0 ? 0 : s.places[from].from, b = to == s.places.count ? u.count : s.places[to - 1].to
        return (a > 0 ? " … " : "") + String(decoding: u[a..<b], as: UTF8.self) + (b < u.count ? " … " : "")
    }

    // MARK: - For SQLite

    public static let name = "helper_words"
    /// Makes the cutter known to a connection. An index that uses it can only be read by one that knows it.
    static func register(_ db: OpaquePointer?) -> Bool {
        var s: OpaquePointer?; guard sqlite3_prepare_v2(db, "SELECT fts5(?1)", -1, &s, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(s) }
        var api: UnsafeMutablePointer<fts5_api>?; let kind: StaticString = "fts5_api_ptr"        // SQLite keeps this name and not a copy of it
        let rc = withUnsafeMutablePointer(to: &api) { p in kind.withUTF8Buffer { sqlite3_bind_pointer(s, 1, p, UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: CChar.self), nil) } == SQLITE_OK ? sqlite3_step(s) : SQLITE_ERROR }
        guard rc == SQLITE_ROW, let api else { return false }
        var t = fts5_tokenizer(
            xCreate: { _, _, _, out in out?.pointee = OpaquePointer(Unmanaged.passRetained(SearchText()).toOpaque()); return SQLITE_OK },
            xDelete: { t in if let t { Unmanaged<SearchText>.fromOpaque(UnsafeRawPointer(t)).release() } },
            xTokenize: { t, context, flags, text, n, token in
                guard let t, let text, let token, n > 0 else { return SQLITE_OK }
                return Unmanaged<SearchText>.fromOpaque(UnsafeRawPointer(t)).takeUnretainedValue().cut(UnsafeRawPointer(text).assumingMemoryBound(to: UInt8.self), Int(n), isQuestion: flags & FTS5_TOKENIZE_QUERY != 0) { p, n, from, to in
                    token(context, 0, UnsafeRawPointer(p).assumingMemoryBound(to: CChar.self), Int32(n), Int32(from), Int32(to))
                }
            })
        guard api.pointee.xCreateTokenizer(api, name, nil, &t, nil) == SQLITE_OK else { return false }
        // Two bytes per phrase, in order. Any form of a word will do, but a stem needs every word.
        guard api.pointee.xCreateFunction(api, "helper_held", nil, { api, fts, c, n, a in
            guard let api, let fts, n == 1, let a, sqlite3_value_type(a[0]) == SQLITE_BLOB else { sqlite3_result_error_code(c, SQLITE_MISMATCH); return }
            let count = Int(api.pointee.xPhraseCount(fts))
            guard Int(sqlite3_value_bytes(a[0])) == 2 * count, let groups = sqlite3_value_blob(a[0])?.assumingMemoryBound(to: UInt8.self) else { sqlite3_result_error_code(c, SQLITE_MISMATCH); return }
            var i = 0, held: Int32 = 0, iter = Fts5PhraseIter()
            while i < count {
                let stem = groups[2 * i]; var complete = true
                repeat {
                    let word = groups[2 * i + 1]; var hit = false
                    repeat {
                        var column: Int32 = -1
                        let rc = api.pointee.xPhraseFirstColumn(fts, Int32(i), &iter, &column)
                        guard rc == SQLITE_OK else { sqlite3_result_error_code(c, rc); return }
                        if column >= 0 { hit = true }; i += 1
                    } while i < count && groups[2 * i] == stem && groups[2 * i + 1] == word
                    if !hit { complete = false }
                } while i < count && groups[2 * i] == stem
                if complete { held += 1 }
            }
            sqlite3_result_int(c, held)
        }, nil) == SQLITE_OK else { return false }
        return sqlite3_create_function_v2(db, "helper_fold", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { c, _, a in
            guard let a, let p = sqlite3_value_text(a[0]) else { sqlite3_result_null(c); return }; sqlite3_result_text(c, SearchText.folded(String(cString: p)), -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }, nil, nil, nil) == SQLITE_OK
    }
}
extension Unicode.UTF8 {
    /// Each sign of well-formed text as its number.
    struct Decoded: Sequence, IteratorProtocol { let b: UnsafeBufferPointer<UInt8>; var i = 0; init(_ b: UnsafeBufferPointer<UInt8>) { self.b = b }
        mutating func next() -> UInt32? { guard i < b.count else { return nil }; let x = b[i]; i += 1; if x < 0x80 { return UInt32(x) }
            let more = x >= 0xF0 ? 3 : x >= 0xE0 ? 2 : 1; var v = UInt32(x) & (x >= 0xF0 ? 7 : x >= 0xE0 ? 15 : 31); for _ in 0..<more where i < b.count { v = v << 6 | UInt32(b[i] & 63); i += 1 }; return v } }
}
