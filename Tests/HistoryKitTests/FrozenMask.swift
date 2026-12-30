import Foundation

/// The patterns and their handlers as they stood at 30eda116, over the whole text. The judge: never mend or speed up this file.
/// Finds what could be a login or a key, and how far it goes. Where that cannot be told, more goes and not less.
enum FrozenMask {
    typealias Match = NSTextCheckingResult
    static func rule(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    // Keys that say what they are. A terminal may have cut a long one in two lines.
    static let keys = rule(#"(?i)(?<![a-z0-9])(?:sk-|gh[pousr]_|github_pat_|xox[a-z]-|AIza|AKIA|ASIA|glpat-|ya29\.|[rsp]k_(?:live|test)_|whsec_|gsk_|xai-|pypi-|pat_v1_|github_oauth_|hf_|npm_|dop_v1_|shpat_|sbp_|lin_api_|SG\.|op_|AGE-SECRET-KEY-)[a-z0-9_./+=\-]{8,}+(?:\r?\n[ \t]{0,8}(?![./-])(?=[a-z0-9_./+=\-]{0,200}[0-9])[a-z0-9_./+=\-]{16,}+)*"#)
    static let tickets = rule(#"(?i)(?<![a-z0-9_-])(?>[a-z0-9_-]*?eyJ)[a-z0-9_-]{5,}+(?:\.[a-z0-9_-]*+){2,}|(?-i:eyJ)[a-z0-9_-]{5,}+(?:\.[a-z0-9_-]++)*"#)
    static let auth = rule(#"(?i)(?:ssh-rsa|ssh-ed25519|bearer|basic)\s+([a-z0-9.+/_=~-]{6,}+)"#)
    static let urls = rule(#"(?i)\b[a-z][a-z0-9+.-]{1,12}://([^\s/]{1,256}@|[^\s/:@]{1,64}:[^\s@]{1,256}@)"#)
    static let mails = rule(#"(?<![A-Za-z0-9._%+-])([A-Za-z0-9._%+-]++)@[A-Za-z0-9.-]+\.[a-zA-Z]{2,}"#)
    private static let names = #"password|passwd|passphrase|passcode|(?<![a-z])pwd|(?<![a-z])psk|secret|authorization|credentials?|cookie|(?:api|private|public|access|secret|client|encryption|signing)[_ -]?key|token|login"#
    static let given = rule(#"(?i)(NAMES)["'`*_\\)\]]{0,4}\s{0,16}(?:=>|[:=])\s{0,16}(?=\S)"#.replacingOccurrences(of: "NAMES", with: names))
    static let said = rule(#"(?i)(?:--?(api-key|password|passphrase|token|secret)[= ]\s{0,16}(?=\S)|(password|passphrase|passcode|passwd|api[ _-]key|access token|secret|token)\s+(?:(?:is|was)\s+(?=\S)|(?=\S{8})))"#)
    // The same rules without a look at what stands before: that look goes on past the place where a search begins.
    private static let openKeys = bare(keys), openGiven = bare(given)
    private static func bare(_ r: NSRegularExpression) -> NSRegularExpression { rule(r.pattern.replacingOccurrences(of: #"\(\?<!\[[^\]]*\]\)"#, with: "", options: .regularExpression)) }
    private static func open(_ r: NSRegularExpression) -> NSRegularExpression { r === keys ? openKeys : r === given ? openGiven : r }
    static let runs = rule(#"(?<![A-Za-z0-9+])[A-Za-z0-9+]{32,}+"#)
    // The last of these words before a run of hexadecimal digits says what it is.
    private static let telling = rule(#"(?i)(?<![a-z])(commit|sha(?:sum)?(?![a-z])|hash|git(?![a-z])|rev(?:ision)?(?![a-z])|merge|head(?![a-z])|branch|main(?![a-z])|tag(?![a-z])|rebase|cherry|digest|checksum|md5|tree|blob|object|parent|pushe?|compare|checkout|\u63D0\u4EA4|\u54C8\u5E0C|\u30B3\u30DF\u30C3\u30C8|\u30CF\u30C3\u30B7\u30E5)|(key|token|secret|passw|passphrase|(?<![a-z])pwd|psk|credential|auth(?!or)|bearer|cookie|login|(?<![a-z])api|session|seed|mnemonic|private|licen[cs]e|webhook|signature|\u5BC6|\u4EE4\u724C|\u30D1\u30B9\u30EF\u30FC\u30C9|\u30C8\u30FC\u30AF\u30F3|\u9375)"#)

    static func isHidden(_ c: Unicode.Scalar) -> Bool { let v = c.value; return v == 0xAD || (0x200B...0x200F).contains(v) || (0x2060...0x2064).contains(v) || v == 0xFEFF || v == 0 }

    /// `cuts`: where something that nobody sees was taken out. What stood before it does not belong to a key that begins there.
    static func hide(_ s: String, cuts: [Int] = []) -> String {
        let t = NSMutableString(string: s), all = NSRange(location: 0, length: t.length); var out: [NSRange] = [], again = Set<String>()
        func each(_ r: NSRegularExpression, _ f: (Match) -> Void) { r.enumerateMatches(in: s, range: all) { m, _, _ in if let m { f(m) } }; if !cuts.isEmpty { atCuts(open(r), f) } }
        func atCuts(_ r: NSRegularExpression, _ f: (Match) -> Void) {
            var till = 0; for c in cuts where c >= till && c < all.length { if let m = r.firstMatch(in: s, options: .anchored, range: NSRange(location: c, length: all.length - c)) { f(m); till = NSMaxRange(m.range) } }
        }
        blocks(t, &out)
        each(keys) { out.append($0.range) }; each(tickets) { out.append($0.range) }
        each(auth) { m in
            // "basic settings" are words. A login in this form is longer, and not all in small letters.
            let v = t.substring(with: m.range(at: 1)); if t.substring(with: m.range).lowercased().hasPrefix("basic"), isWord(v) { return }; out.append(m.range(at: 1))
        }
        each(urls) { m in var r = m.range(at: 1); r.length -= 1; if t.substring(with: r) != "git" { out.append(r) } }
        each(mails) { m in if t.substring(with: m.range(at: 1)) != "git" { out.append(m.range) } }
        var end = 0
        each(given) { m in guard m.range.location >= end || !cuts.isEmpty else { return }
            let name = t.substring(with: m.range(at: 1)).lowercased(), r = value(t, NSMaxRange(m.range), name, &out, &again); out.append(r); end = NSMaxRange(r)
        }
        each(said) { m in
            let isOption = m.range(at: 1).location != NSNotFound, name = t.substring(with: m.range(at: isOption ? 1 : 2)).lowercased(), from = NSMaxRange(m.range), r = token(t, from), v = trimmed(t.substring(with: r))
            // "token counting" is what many chats are about.
            if !isOption, name.hasSuffix("token") || name.hasPrefix("api"), isWord(v) { if from > NSMaxRange(m.range(at: 2)) + 2 { rest(t, NSMaxRange(r), &out, &again) }; return }
            out.append(r); rest(t, NSMaxRange(r), &out, &again); if isMade(v) { again.insert(v) }
        }
        end = 0; each(runs) { m in if m.range.location >= end { run(t, m.range, &out); end = max(end, out.last.map(NSMaxRange) ?? 0) } }
        guard !out.isEmpty else { return s }
        for w in again { var from = 0
            while from < t.length { let r = t.range(of: w, range: NSRange(location: from, length: t.length - from)); if r.location == NSNotFound { break }; from = NSMaxRange(r)
                if !isLetter(t, r.location - 1), !isLetter(t, from) { out.append(r) } }
        }
        out.sort { $0.location < $1.location }; var made = "", at = 0
        for r in out { if NSMaxRange(r) <= at { continue }; if r.location > at || at == 0 { made += t.substring(with: NSRange(location: at, length: r.location - at)) + mark }; at = NSMaxRange(r) }
        return made + t.substring(from: at)
    }
    private static let mark = FrozenClean.mark

    private static func isLetter(_ t: NSString, _ i: Int) -> Bool { guard i >= 0, i < t.length else { return false }; let c = t.character(at: i); return c < 128 && ((48...57).contains(c) || (97...122).contains(c | 32)) }
    private static func isSpace(_ c: unichar) -> Bool { c <= 32 || c == 0x85 || c == 0xA0 || (0x2000...0x200A).contains(c) || c == 0x2028 || c == 0x2029 || c == 0x3000 }
    /// Small letters only, and no longer than a word: "counting", "settings".
    private static func isWord(_ s: String) -> Bool { let w = trimmed(s); return w.utf8.count <= 14 && !w.isEmpty && w.utf8.allSatisfy { (97...122).contains($0) || $0 == 45 } }
    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`*_()[]{}<>,.;:!?")) }
    /// Letters and digits mixed as no name, version or path has them.
    private static func isMade(_ s: String) -> Bool {
        s.utf8.count >= 8 && s.split { !$0.isASCII || !$0.isLetter && !$0.isNumber }.contains { p in
            let letters = p.filter(\.isLetter).count, end = p.reversed().prefix(while: \.isNumber).count, large = p.filter(\.isUppercase).count
            return p.count > 4 && letters > 0 && letters < p.count && !(end <= 2 && letters + end == p.count && large * 3 <= letters)
        }
    }
    private static func line(_ t: NSString, _ from: Int) -> Int { let r = t.rangeOfCharacter(from: .newlines, range: NSRange(location: from, length: t.length - from)); return r.location == NSNotFound ? t.length : r.location }
    /// Up to the next space. What only decorates it, such as ** or a quote, is taken along.
    private static func token(_ t: NSString, _ from: Int) -> NSRange {
        var e = from, held = false
        while e < t.length { let c = t.character(at: e); if isSpace(c) { if held { break } } else if c >= 128 || isLetter(t, e) { held = true }; if c == 10 || c == 13 { break }; e += 1 }
        return NSRange(location: from, length: e - from)
    }
    /// Later in the same line: everything that looks made by a machine.
    private static func rest(_ t: NSString, _ from: Int, _ out: inout [NSRange], _ again: inout Set<String>) {
        let end = min(line(t, from), from + 200); var a = from
        while a < end { while a < end, isSpace(t.character(at: a)) { a += 1 }; var e = a; while e < t.length, !isSpace(t.character(at: e)) { e += 1 }
            if e > a { let w = trimmed(t.substring(with: NSRange(location: a, length: e - a))); if isMade(w) { out.append(NSRange(location: a, length: e - a)); again.insert(w) } }; a = e }
    }
    /// What is given to a name. A password can have spaces in it, a key has none.
    private static func value(_ t: NSString, _ from: Int, _ name: String, _ out: inout [NSRange], _ again: inout Set<String>) -> NSRange {
        var a = from; while a < t.length, a - from < 8, [42, 95, 40].contains(t.character(at: a)) || isSpace(t.character(at: a)) { a += 1 }
        guard a < t.length else { return NSRange(location: from, length: t.length - from) }
        let c = t.character(at: a), isPass = name.hasPrefix("pass") || name == "pwd" || name == "psk", hasSpaces = isPass || name.hasPrefix("secret") && !name.hasSuffix("key") || name.hasPrefix("cred") || name == "login" || name.hasPrefix("private")
        func upTo(_ e: Int) -> NSRange { NSRange(location: from, length: e - from) }
        func keep(_ s: String) { let w = trimmed(s); if w.utf16.count >= 4, isPass || isMade(w) { again.insert(w) } }
        if c == 34 || c == 39 || c == 96 {
            var e = a + 1; let most = min(t.length, a + 2000); while e < most, t.character(at: e) != c { e += t.character(at: e) == 92 ? 2 : 1 }
            if e < most { if e > a + 1 { keep(t.substring(with: NSRange(location: a + 1, length: e - a - 1))) }; if e > a + 1 { return upTo(e + 1) } }
        }
        // A block that begins after the name goes up to the next empty line.
        if [124, 62, 123, 91].contains(c) || c == 96 { let r = t.range(of: "\n\n", range: NSRange(location: a, length: t.length - a)); return upTo(r.location == NSNotFound ? t.length : r.location) }
        let first = token(t, a), whole = line(t, NSMaxRange(first)); keep(t.substring(with: first))
        if name == "cookie" || name == "authorization" { return upTo(whole) }
        // Where one with spaces ends cannot be told, not even at a full stop.
        if hasSpaces { return upTo(whole) }
        rest(t, NSMaxRange(first), &out, &again); return upTo(NSMaxRange(first))
    }
    /// From the head of a key file to its end. Where the end never comes, because only the first lines were shown, all goes that could still be the key.
    private static func blocks(_ t: NSString, _ out: inout [NSRange]) {
        var at = 0
        while at < t.length {
            let r = t.range(of: "-----BEGIN", options: .caseInsensitive, range: NSRange(location: at, length: t.length - at)); if r.location == NSNotFound { return }
            var e = NSMaxRange(r); let last = min(t.length, e + 20000)
            let next = t.range(of: "-----BEGIN", options: .caseInsensitive, range: NSRange(location: e, length: last - e)), most = next.location == NSNotFound ? last : next.location
            let stop = t.range(of: "-----END", options: .caseInsensitive, range: NSRange(location: e, length: most - e))
            if stop.location != NSNotFound {
                e = NSMaxRange(stop); let dashes = t.range(of: "-----", range: NSRange(location: e, length: min(t.length, e + 80) - e)); e = dashes.location == NSNotFound ? min(t.length, line(t, e)) : NSMaxRange(dashes)
            } else { while e < t.length { let c = t.character(at: e); if isSpace(c) || isLetter(t, e) || [43, 47, 61, 92, 58, 44, 45].contains(c) { e += 1 } else { break } } }
            out.append(NSRange(location: r.location, length: e - r.location)); at = max(e, NSMaxRange(r))
        }
    }

    private static func isCode(_ c: unichar) -> Bool { c < 128 && ((48...57).contains(c) || (97...122).contains(c | 32) || [43, 47, 95, 61, 45].contains(c)) }
    private static func run(_ t: NSString, _ r: NSRange, _ out: inout [NSRange]) {
        let s = Array(t.substring(with: r).utf8), digits = s.contains { (48...57).contains($0) }, large = s.contains { (65...90).contains($0) }
        if s.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) { if !isHash(t, r) { out.append(r) }; return }
        guard digits || s.count >= 40, !(large && !digits && isName(s)) else { return }
        // Letters and digits as in a file written as text: the slashes in it belong to it, and so do the lines above and below that hold nothing else.
        var a = r.location, e = NSMaxRange(r); while a > 0, isCode(t.character(at: a - 1)) { a -= 1 }; while e < t.length, isCode(t.character(at: e)) { e += 1 }
        while e < t.length, a == 0 || isSpace(t.character(at: a - 1)) { var n = e; while n < t.length, isSpace(t.character(at: n)), n - e < 12 { n += 1 }; var z = n; while z < t.length, isCode(t.character(at: z)) { z += 1 }
            guard n > e, z > n, z == t.length || [10, 13].contains(t.character(at: z)), t.substring(with: NSRange(location: e, length: n - e)).contains(where: \.isNewline) else { break }; e = z }
        while a > 0, isSpace(t.character(at: a - 1)) { var n = a; while n > 0, isSpace(t.character(at: n - 1)), a - n < 12 { n -= 1 }; var z = n; while z > 0, isCode(t.character(at: z - 1)) { z -= 1 }
            guard n - z >= 16, z == 0 || [10, 13].contains(t.character(at: z - 1)), t.substring(with: NSRange(location: n, length: a - n)).contains(where: \.isNewline) else { break }; a = z }
        out.append(NSRange(location: a, length: e - a))
    }
    /// A name written as OneLongWordLikeThis, such as that of a test. What a machine makes changes between large and small far more often.
    private static func isName(_ s: [UInt8]) -> Bool { let n = s.count { (65...90).contains($0) }; return s.allSatisfy { $0 != 43 } && n >= 2 && s.count >= n * 4 }
    /// A run of small hexadecimal digits is the name of a commit or a file when the words around it say so. Some services give out keys that look the same,
    /// so one with nothing beside it is not taken for a name.
    private static func isHash(_ t: NSString, _ r: NSRange) -> Bool {
        func last(_ a: Int, _ e: Int) -> Bool? { guard e > a else { return nil }; let s = t.substring(with: NSRange(location: a, length: e - a)); return telling.matches(in: s, range: NSRange(location: 0, length: e - a)).last.map { $0.range(at: 1).location != NSNotFound } }
        var a = r.location; while a > 0, r.location - a < 300, ![10, 13].contains(t.character(at: a - 1)) { a -= 1 }
        if let said = last(a, r.location) { return said }
        let before = t.substring(with: NSRange(location: a, length: r.location - a)), words = before.split { !$0.isLetter }.count
        let e = min(line(t, NSMaxRange(r)), NSMaxRange(r) + 120)
        if let m = telling.firstMatch(in: t.substring(with: NSRange(location: NSMaxRange(r), length: e - NSMaxRange(r))), range: NSRange(location: 0, length: e - NSMaxRange(r))) { return m.range(at: 1).location != NSNotFound }
        // A list under a heading or a table: "Commits:", then one on each line.
        return (words < 2 || before.hasPrefix("|")) && last(max(0, a - 400), a) == true
    }
}
