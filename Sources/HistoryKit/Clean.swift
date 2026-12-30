import Foundation
import HelperCore

enum Clean {
    // Reject the complete field before truncation or FTS tokenisation.
    // The eyJ part begins where its run of letters does and never goes back, or a text full of them takes hours.
    // After a change raise the rule `mask`: messages and saved copies (masked) are read again, and with `labels` the models, folders, tools and notes
    // kept beside the counts (allowed, label). A project or title that was saved already, and a chat whose file is gone, no rule reaches.
    private static let secret = try! NSRegularExpression(pattern: [
        #"(?i)(?<![a-z0-9])(?:sk-(?:ant-|proj-)?|gh[pousr]_|github_pat_|xox[baprs]-|AIza|AKIA|ASIA|glpat-|ya29\.|rk_live_|sk_live_|sk_test_|pk_live_|whsec_|gsk_|xai-|pypi-|pat_v1_|github_oauth_|hf_|npm_)[a-z0-9_./+=\-]{8,}"#,
        #"(?i)-----BEGIN [^\r\n]{0,40}PRIVATE KEY-----|(?:ssh-rsa|ssh-ed25519|bearer|basic)\s+[a-z0-9.+/_=-]{6,}"#,
        #"(?i)(?:password|passwd|passphrase|secret|authorization|credentials?|cookie|(?:api|private|public|access|secret|client)[_ -]?key|token|login|client_secret|aws_secret_access_key)["']?\s{0,16}[:=]\s{0,16}\S"#,
        #"(?i)(?:--(?:api-key|password|token)|api key|access token|password|passphrase|secret|token)\s+(?:is\s+)?\S{8,}"#,
        #"(?i)\b[a-z]{2,12}://[^\s/]{1,256}:[^\s/]{1,256}@|(?<![a-z0-9_-])(?>[a-z0-9_-]*?eyJ)[a-z0-9_-]{5,}+\.[a-z0-9_-]++\.[a-z0-9_-]"#,
        #"\b[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]+\.[a-zA-Z]{2,}|\b[a-zA-Z0-9+]{40,}\b|\b[0-9a-f]{32}\b"#
    ].joined(separator: "|"))

    static func allowed(_ s: String) -> Bool {
        var s = s
        return !s.withUTF8 { Scan($0).mayHold() } || slow(s)
    }

    static func slow(_ s: String) -> Bool {
        !s.utf8.contains(0) && secret.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) == nil
    }

    /// What stands where something was left out, as in the saved copies.
    static let mark = "[removed]"
    /// The text without anything that could be a login or a key, for the index. Everything else stays, so a message is found by its other words.
    /// `allowed` says no to a whole text, for names and paths. Both know every form that the other does.
    static func masked(_ s: String, classes: MaskScan.Classes = .all, counts: MaskScan.Counts = nil) -> String {
        var s = s
        counts?.pointee = MaskCounts(bytes: s.utf8.count)
        let scan = s.withUTF8 { MaskScan($0, classes: classes, counts: counts) }
        guard !scan.hidden.isEmpty else {
            guard scan.possible, holds(&s, scan) else { return s }
            return Mask.hide(s, scan)
        }
        // Characters that nobody sees could split a key in two. Where there is none, they stay: some languages need them.
        // A key may begin right after one, against a word, so it is also looked for from there.
        var plain = s.withUTF8 { bytes in
            String(unsafeUninitializedCapacity: bytes.count) { dst in
                var from = 0, used = 0
                for r in scan.hidden {
                    let n = r.lowerBound - from
                    (dst.baseAddress! + used).initialize(from: bytes.baseAddress! + from, count: n)
                    used += n; from = r.upperBound
                }
                (dst.baseAddress! + used).initialize(from: bytes.baseAddress! + from, count: bytes.count - from)
                return used + bytes.count - from
            }
        }
        let marked = plain.withUTF8 { MaskScan($0, classes: classes, counts: counts, cuts: scan.cuts) }
        if marked.possible {
            let out = Mask.hide(plain, marked, cuts: scan.cuts)
            if out != plain { return out }
        }
        return scan.nul ? s.replacingOccurrences(of: "\0", with: " ") : s
    }

    /// MaskScan has already found candidate locations in UTF-16. A run of 32
    /// letters, digits or plus signs always passes holds. Otherwise try the first
    /// candidate before walking a long message again. Keep the whole buffer for
    /// boundaries and lookarounds. A miss is inconclusive and always falls
    /// back to the original full check.
    private static func holds(_ s: inout String, _ scan: MaskScan) -> Bool {
        if scan.starts[.runs] != nil { return true }
        if s.utf8.count > 512, let first = scan.starts.values.lazy.compactMap({ $0.first?.location }).min() {
            let index = String.Index(utf16Offset: first, in: s)
            let start = s.utf8.distance(from: s.startIndex, to: index)
            if s.withUTF8({ Scan($0).confirms(start) }) { return true }
        }
        return s.withUTF8 { Scan($0).holds() }
    }

    /// For a text that version 3 of the index saved. It could take a name before the key for the key itself: then the key stands behind the mark, and nothing
    /// says any more what it is. So a name is put behind every mark while the text is masked, the one whose value reaches furthest. At least what a new
    /// message would hide goes, mostly the rest of that line, or the next one. All else stays: where the chat's file is gone, it is nowhere else.
    static func maskedAfterMarks(_ s: String) -> String {
        guard s.contains(mark) else { return masked(s) }
        let name = "\u{E000}password:", t = Mask.half.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$0" + name)
        return masked(t.replacingOccurrences(of: mark, with: mark + name)).replacingOccurrences(of: name, with: "")
    }

    static func label(_ s: String?, limit: Int = 80) -> String? {
        guard let s, allowed(s) else { return nil }
        let text = Text.safe(s.utf8.count <= limit ? s : String(s.prefix(limit * 4)), max: limit)
        return text.isEmpty ? nil : text
    }

    /// T3 Code names the folder of each Antigravity account by a sum of 64 digits, which looks like a key and is none. The path without it, or nil when there is no such folder in it.
    private static func account(_ path: String) -> String? {
        guard let place = path.range(of: "/.t3/userdata/providers/antigravity/") else { return nil }; let rest = path[place.upperBound...], name = rest.prefix { $0 != "/" }
        guard name.utf8.count == 64, name.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }; return path[..<place.upperBound] + "account" + rest.dropFirst(64)
    }
    static func canRead(_ url: URL) -> Bool {
        var path = url.path
        let safe = path.withUTF8 { Scan($0).readable() }
        if let safe { return safe && (allowed(path) || account(path).map(allowed) == true) }
        return !url.pathComponents.contains { part in
            let name = part.lowercased()
            return name.contains("token") || name.hasPrefix(".credentials") || name == "secrets" || name == "auth.json"
        } && allowed(path)
    }
}

private struct Scan {
    let b: UnsafeBufferPointer<UInt8>
    init(_ bytes: UnsafeBufferPointer<UInt8>) { b = bytes }
    @inline(__always) func lower(_ c: UInt8) -> UInt8 { (65...90).contains(c) ? c + 32 : c }
    @inline(__always) func letter(_ c: UInt8) -> Bool { (97...122).contains(c | 32) }
    @inline(__always) func word(_ c: UInt8) -> Bool { letter(c) || (48...57).contains(c) }
    func space(_ c: UInt8) -> Bool { c >= 128 || (9...13).contains(c) || (28...32).contains(c) }
    func gap(_ c: UInt8) -> Bool { c == 32 || c == 9 || c == 10 || c == 12 || c == 13 }
    @inline(__always) func ends(_ i: Int, _ s: StaticString, boundary: Bool = false) -> Bool {
        let start = i - s.utf8CodeUnitCount
        guard start >= 0, !boundary || start == 0 || !word(b[start - 1]) else { return false }
        var j = s.utf8CodeUnitCount
        while j > 0 { j -= 1; if lower(b[start + j]) != s.utf8Start[j] { return false } }
        return true
    }

    func readable() -> Bool? {
        var start = 0, safe = true
        for i in 0...b.count {
            if i < b.count {
                let c = b[i]
                if c >= 128 || c == 37 { return nil }     // leave escapes and Unicode to URL
                if !safe { continue }
                if c != 47 {
                    if i - start >= 4 && lower(c) == 110 && ends(i + 1, "token") { safe = false }
                    if i - start == 11 && ends(i + 1, ".credentials") { safe = false }
                    continue
                }
            }
            if i - start == 7 && ends(i, "secrets") || i - start == 9 && ends(i, "auth.json") { safe = false }
            start = i + 1
        }
        return safe
    }

    // Bits 0 and 1 extend the two runs. Bit 2 marks a possible literal, separator or fold.
    static let table: [UInt8] = (0...255).map { n in
        let c = UInt8(n), l = c | 32
        var flags: UInt8 = 0
        if (48...57).contains(c) || (97...102).contains(l) { flags = 3 }
        else if (103...122).contains(l) || c == 43 { flags = 1 }
        switch c {
        case 0, 9...13, 28...32, 45, 46, 58, 61, 64, 65, 95, 97, 192...255: flags |= 4
        default: break
        }
        return flags
    }

    func mayHold() -> Bool {
        Self.table.withUnsafeBufferPointer { t in
            var run = 0, hex = 0, scheme = -2201
            for i in b.indices {
                let c = b[i], flags = t[Int(c)]
                run = flags & 1 == 0 ? 0 : run + 1
                hex = flags & 2 == 0 ? 0 : hex + 1
                if run >= 40 || hex >= 32 { return true }
                if flags & 4 == 0 { continue }
                switch c {
                case 0: return true
                case 45, 46, 65, 95, 97:
                    if key(i, lower(c)) || c == 46 && jwt(i) { return true }
                case 58, 61:
                    if c == 58 && i + 2 < b.count && b[i + 1] == 47 && b[i + 2] == 47 { scheme = i }
                    if assignment(i) { return true }
                case 64:
                    if i - scheme <= 2200 || email(i) { return true }
                default:
                    if c >= 128 {
                        switch c {
                        case 0xc5: if b[i + 1] == 0xbf { return true }
                        case 0xc3: if b[i + 1] == 0x9f && double(i, 2) { return true }
                        case 0xe2: if b[i + 1] == 0x84 && b[i + 2] == 0xaa { return true }
                        case 0xe1: if b[i + 1] == 0xba && b[i + 2] == 0x9e && double(i, 3) { return true }
                        case 0xef: if b[i + 1] == 0xac && (0x80...0x86).contains(b[i + 2]) { return true }
                        default: break
                        }
                    }
                    if separated(i) { return true }
                }
            }
            return false
        }
    }

    /// A German ß stands for two s. They are only in "password" and its like, in "access" and in front of "ssh-": in any other word it hides nothing.
    func double(_ i: Int, _ n: Int) -> Bool {
        ends(i, "pa") || ends(i, "acce") || i + n + 1 < b.count && lower(b[i + n]) == 104 && b[i + n + 1] == 45
    }

    func payload(_ start: Int, _ n: Int) -> Bool {
        for j in start..<(start + n) {
            if j >= b.count { return false }
            let c = b[j]
            if c >= 128 { return true }
            if !word(c) && c != 95 && c != 46 && c != 47 && c != 43 && c != 61 && c != 45 { return false }
        }
        return true
    }

    func key(_ i: Int, _ c: UInt8) -> Bool {
        func prefix(_ s: StaticString) -> Bool { ends(i + 1, s, boundary: true) }
        guard i + 1 < b.count else { return false }
        switch c {
        case 45:
            guard prefix("sk-") || prefix("xoxb-") || prefix("xoxa-") || prefix("xoxp-") || prefix("xoxr-") ||
                prefix("xoxs-") || prefix("glpat-") || prefix("xai-") || prefix("pypi-") else { return false }
        case 95:
            guard prefix("ghp_") || prefix("gho_") || prefix("ghu_") || prefix("ghs_") || prefix("ghr_") ||
                prefix("github_pat_") || prefix("rk_live_") || prefix("sk_live_") || prefix("sk_test_") ||
                prefix("pk_live_") || prefix("whsec_") || prefix("gsk_") || prefix("pat_v1_") ||
                prefix("github_oauth_") || prefix("hf_") || prefix("npm_") else { return false }
        case 46: guard prefix("ya29.") else { return false }
        default: guard prefix("aiza") || prefix("akia") || prefix("asia") else { return false }
        }
        return payload(i + 1, 8)
    }

    func assignment(_ i: Int) -> Bool {
        var j = i + 1
        while j < b.count && gap(b[j]) { j += 1; if j > i + 17 { return false } }
        guard j < b.count else { return false }
        j = i
        var spaces = 0
        while j > 0 && space(b[j - 1]) {
            j -= 1
            if b[j] & 0xc0 != 0x80 { spaces += 1; if spaces > 16 { return false } }
        }
        if j > 0 && (b[j - 1] == 34 || b[j - 1] == 39) { j -= 1 }
        if ends(j, "key") {
            j -= 3
            if j > 0 && (b[j - 1] == 95 || b[j - 1] == 32 || b[j - 1] == 45) { j -= 1 }
            return ends(j, "api") || ends(j, "private") || ends(j, "public") || ends(j, "access") ||
                ends(j, "secret") || ends(j, "client")
        }
        return ends(j, "password") || ends(j, "passwd") || ends(j, "passphrase") || ends(j, "secret") ||
            ends(j, "authorization") || ends(j, "credential") || ends(j, "credentials") ||
            ends(j, "cookie") || ends(j, "token") || ends(j, "login")
    }

    func separated(_ i: Int) -> Bool {
        guard i > 0 else { return false }
        let last = lower(b[i - 1])
        if last == 110 && b[i] == 32 && ends(i, "-----begin") { return true }
        let auth: Bool
        switch last {
        case 97: auth = ends(i, "ssh-rsa")
        case 57: auth = ends(i, "ssh-ed25519")
        case 114: auth = ends(i, "bearer")
        case 99: auth = ends(i, "basic")
        default: auth = false
        }
        if !auth {
            switch last {
            case 100: guard ends(i, "password") else { return false }
            case 101: guard ends(i, "passphrase") else { return false }
            case 116: guard ends(i, "secret") else { return false }
            case 110: guard ends(i, "token") else { return false }
            case 121: guard ends(i, "api key") || ends(i, "--api-key") else { return false }
            default: return false
            }
        }
        var j = i + 1
        while j < b.count && gap(b[j]) { j += 1 }
        if j < b.count && space(b[j]) { return true }  // could be separator or payload
        if auth { return payload(j, 6) }
        if j + 2 < b.count && ends(j + 2, "is") && space(b[j + 2]) {
            if !gap(b[j + 2]) { return true }
            j += 3
            while j < b.count && gap(b[j]) { j += 1 }
            if j < b.count && space(b[j]) { return true }
        }
        guard j + 8 <= b.count else { return false }
        for k in j..<(j + 8) where gap(b[k]) { return false }
        return true
    }

    func jwt(_ i: Int) -> Bool {
        var j = i
        while j > 0 {
            let c = b[j - 1]
            if !word(c) && c != 95 && c != 45 { break }
            j -= 1
            if i - j >= 8 && lower(c) == 101 && ends(j + 3, "eyj") { return true }
        }
        return false
    }

    func email(_ i: Int) -> Bool {
        guard i > 0, i + 1 < b.count else { return false }
        let c = b[i - 1]
        guard word(c) || c >= 128 || c == 46 || c == 95 || c == 37 || c == 43 || c == 45 else { return false }
        for j in (i + 1)..<b.count {
            let d = b[j]
            if d >= 128 { return true }
            if d == 46 && j > i + 1 && j + 2 < b.count && letter(b[j + 1]) && letter(b[j + 2]) { return true }
            if !word(d) && d != 46 && d != 45 { break }
        }
        return false
    }

    // MARK: Masking

    func confirms(_ start: Int) -> Bool {
        let positions = start..<min(start + 64, b.count)
        // Only positive evidence from mayHold matters here. Leave uncommon
        // cases (Unicode folds, scheme tracking) to the complete scan.
        for i in positions {
            switch b[i] {
            case 45, 46, 65, 95, 97: if key(i, lower(b[i])) { return true }
            case 58, 61: if assignment(i) { return true }
            case 64: if email(i) { return true }
            case 9...13, 28...32: if separated(i) { return true }
            default: break
            }
        }
        return extra(in: positions)
    }

    func holds() -> Bool {
        mayHold() || extra(in: b.indices)
    }

    private func extra(in positions: Range<Int>) -> Bool {
        var run = 0, holds = false
        for i in positions {
            let c = b[i]
            if word(c) || c == 43 { run += 1; if run >= 32 || lower(c) == 106 && ends(i + 1, "eyj") { return true }; continue }
            run = 0
            switch c {
            case 95: holds = ends(i + 1, "dop_v1_") || ends(i + 1, "shpat_") || ends(i + 1, "sbp_") || ends(i + 1, "lin_api_") || ends(i + 1, "op_") || ends(i + 1, "_live_") || ends(i + 1, "_test_")
            case 46: holds = ends(i + 1, "sg.")
            case 45: holds = i >= 4 && ends(i - 1, "xox") || ends(i + 1, "age-secret-key-")
            case 58, 61: holds = named(i, wide: true)
            case 9, 10, 13, 32: holds = named(i, wide: false)
            default: break
            }
            if holds { return true }
        }
        return false
    }
    /// One of the names that a value follows ends here. `wide`: marks and spaces may stand between.
    private func named(_ i: Int, wide: Bool) -> Bool {
        var j = i
        if wide { while j > 0, i - j < 24, !word(b[j - 1]), b[j - 1] < 128 { j -= 1 } }
        guard j > 2, letter(b[j - 1]) else { return false }
        let isName: Bool
        switch lower(b[j - 1]) {
        case 100: isName = ends(j, "password") || ends(j, "passwd") || ends(j, "pwd")
        case 101: isName = ends(j, "passphrase") || ends(j, "passcode") || ends(j, "cookie")
        case 107: isName = ends(j, "psk")
        case 108, 115: isName = ends(j, "credential") || ends(j, "credentials")
        case 110: isName = ends(j, "token") || ends(j, "authorization") || ends(j, "login")
        case 116: isName = ends(j, "secret")
        case 121: isName = ends(j, "key")
        default: isName = false
        }
        guard isName, !wide else { return isName }
        // "the password is x", "--token x"
        if ends(j, "passcode") || ends(j, "passwd") { return true }
        var a = i + 1; while a < b.count, gap(b[a]) { a += 1 }
        if a + 2 < b.count, ends(a + 2, "is") || a + 3 < b.count && ends(a + 3, "was") { return true }
        var s = j; while s > 0, letter(b[s - 1]) || b[s - 1] == 45 || b[s - 1] == 95 { s -= 1; if b[s] == 45 { return true } }
        return false
    }
}

/// Finds what could be a login or a key, and how far it goes. Where that cannot be told, more goes and not less.
private enum Mask {
    typealias Match = NSTextCheckingResult
    static func rule(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    // Keys that say what they are. A terminal may have cut a long one in two lines.
    static let keys = rule(#"(?i)(?<![a-z0-9])(?:sk-|gh[pousr]_|github_pat_|xox[a-z]-|AIza|AKIA|ASIA|glpat-|ya29\.|[rsp]k_(?:live|test)_|whsec_|gsk_|xai-|pypi-|pat_v1_|github_oauth_|hf_|npm_|dop_v1_|shpat_|sbp_|lin_api_|SG\.|op_|AGE-SECRET-KEY-)[a-z0-9_./+=\-]{8,}+(?:\r?\n[ \t]{0,8}(?![./-])(?=[a-z0-9_./+=\-]{0,200}[0-9])[a-z0-9_./+=\-]{16,}+)*"#)
    static let tickets = rule(#"(?i)(?<![a-z0-9_-])(?>[a-z0-9_-]*?eyJ)[a-z0-9_-]{5,}+(?:\.[a-z0-9_-]*+){2,}|(?-i:eyJ)[a-z0-9_-]{5,}+(?:\.[a-z0-9_-]++)*"#)
    // The value is only looked at, and not passed over: it can be such a word itself, or end in one, and then the key comes after it ("basic bearer KEY").
    static let auth = rule(#"(?i)(?:ssh-rsa|ssh-ed25519|bearer|basic)(?=\s+([a-z0-9.+/_=~-]{6,}+))"#)
    /// As it was before, for the comparison with the frozen rules in the tests: it passed over the value.
    static let authOnce = rule(#"(?i)(?:ssh-rsa|ssh-ed25519|bearer|basic)\s+([a-z0-9.+/_=~-]{6,}+)"#)
    static let urls = rule(#"(?i)\b[a-z][a-z0-9+.-]{1,12}://([^\s/]{1,256}@|[^\s/:@]{1,64}:[^\s@]{1,256}@)"#)
    static let mails = rule(#"(?<![A-Za-z0-9._%+-])([A-Za-z0-9._%+-]++)@[A-Za-z0-9.-]+\.[a-zA-Z]{2,}"#)
    private static let names = #"password|passwd|passphrase|passcode|(?<![a-z])pwd|(?<![a-z])psk|secret|authorization|credentials?|cookie|(?:api|private|public|access|secret|client|encryption|signing)[_ -]?key|token|login"#
    static let given = rule(#"(?i)(NAMES)["'`*_\\)\]]{0,4}\s{0,16}(?:=>|[:=])\s{0,16}(?=\S)"#.replacingOccurrences(of: "NAMES", with: names))
    static let said = rule(#"(?i)(?:--?(api-key|password|passphrase|token|secret)[= ]\s{0,16}(?:(?:is|was)\s+)?(?=\S)|(password|passphrase|passcode|passwd|api[ _-]key|access token|secret|token)\s+(?:(?:is|was)\s+(?=\S)|(?=\S{8})))"#)
    /// As it was before, like `authOnce`: after a dash "is" itself was taken for the value ("-password is KEY").
    static let saidOnce = rule(said.pattern.replacingOccurrences(of: #"(?:(?:is|was)\s+)?(?=\S)|"#, with: #"(?=\S)|"#))
    /// Of "api key:" the first half can have gone with the value before it. Then its own value begins in the next line.
    static let half = rule(#"\[removed\][ _-]key["'`*_\\)\]]{0,4}(?:\s{0,16}(?:=>|[:=])|\s{1,16}(?:is|was)(?!\S))?[ \t]{0,16}(?=[\n-\r\u0085\u2028\u2029])"#)
    // The same rules without a look at what stands before: that look goes on past the place where a search begins.
    private static let openKeys = bare(keys), openGiven = bare(given)
    private static func bare(_ r: NSRegularExpression) -> NSRegularExpression { rule(r.pattern.replacingOccurrences(of: #"\(\?<!\[[^\]]*\]\)"#, with: "", options: .regularExpression)) }
    private static func open(_ r: NSRegularExpression) -> NSRegularExpression { r === keys ? openKeys : r === given ? openGiven : r }
    static let runs = rule(#"(?<![A-Za-z0-9+])[A-Za-z0-9+]{32,}+"#)
    // The last of these words before a run of hexadecimal digits says what it is.
    private static let telling = rule(#"(?i)(?<![a-z])(commit|sha(?:sum)?(?![a-z])|hash|git(?![a-z])|rev(?:ision)?(?![a-z])|merge|head(?![a-z])|branch|main(?![a-z])|tag(?![a-z])|rebase|cherry|digest|checksum|md5|tree|blob|object|parent|pushe?|compare|checkout|\u63D0\u4EA4|\u54C8\u5E0C|\u30B3\u30DF\u30C3\u30C8|\u30CF\u30C3\u30B7\u30E5)|(key|token|secret|passw|passphrase|(?<![a-z])pwd|psk|credential|auth(?!or)|bearer|cookie|login|(?<![a-z])api|session|seed|mnemonic|private|licen[cs]e|webhook|signature|\u5BC6|\u4EE4\u724C|\u30D1\u30B9\u30EF\u30FC\u30C9|\u30C8\u30FC\u30AF\u30F3|\u9375)"#)

    /// `cuts`: where something that nobody sees was taken out. What stood before it does not belong to a key that begins there.
    static func hide(_ s: String, _ scan: MaskScan, cuts: [Int] = []) -> String {
        let t = NSMutableString(string: s), subject = t.copy() as! String
        let u = [UInt16](unsafeUninitializedCapacity: t.length) { buffer, n in
            n = t.length
            if n > 0 { t.getCharacters(buffer.baseAddress!, range: NSRange(location: 0, length: n)) }
        }
        var out: [NSRange] = [], again = Set<String>()
        if scan.fallback { scan.counts?.pointee.fallbacks += 1 }
        func each(_ rule: MaskScan.Classes, _ r: NSRegularExpression, _ f: (Match) -> Void) {
            scan.each(rule, r, cuts.isEmpty ? r : open(r), subject, t.length, cuts, f)
        }
        blocks(t, u, scan, &out)
        each(.keys, keys) { out.append($0.range) }; each(.tickets, tickets) { out.append($0.range) }
        let once = scan.classes.contains(.once)
        each(.auth, once ? authOnce : auth) { m in
            // "basic settings" are words. A login in this form is longer, and not all in small letters.
            let v = t.substring(with: m.range(at: 1)); if t.substring(with: m.range).lowercased().hasPrefix("basic"), isWord(v) { return }; out.append(m.range(at: 1))
        }
        each(.urls, urls) { m in var r = m.range(at: 1); r.length -= 1; if t.substring(with: r) != "git" { out.append(r) } }
        each(.mails, mails) { m in if t.substring(with: m.range(at: 1)) != "git" { out.append(m.range) } }
        var end = 0
        // A name inside a value is passed over, unless its own value begins behind that one: "token=secret: KEY".
        each(.given, given) { m in guard (once ? m.range.location : NSMaxRange(m.range)) >= end || !cuts.isEmpty else { return }
            let name = t.substring(with: m.range(at: 1)).lowercased(), r = value(t, u, NSMaxRange(m.range), name, &out, &again); out.append(r); end = NSMaxRange(r)
        }
        each(.said, once ? saidOnce : said) { m in
            let isOption = m.range(at: 1).location != NSNotFound, name = t.substring(with: m.range(at: isOption ? 1 : 2)).lowercased(), from = NSMaxRange(m.range), r = token(u, from)
            // "token counting" is what many chats are about.
            if !isOption, name.hasSuffix("token") || name.hasPrefix("api"), isWord(t.substring(with: r)) { if from > NSMaxRange(m.range(at: 2)) + 2 { rest(t, u, NSMaxRange(r), &out, &again) }; return }
            out.append(r); rest(t, u, NSMaxRange(r), &out, &again); if let w = made(t, u, r) { again.insert(w) }
        }
        end = 0
        scan.eachRun(runs, subject, t.length, cuts) { r in
            if r.location >= end { run(t, u, r, scan, &out); end = max(end, out.last.map(NSMaxRange) ?? 0) }
        }
        guard !out.isEmpty else { return s }
        MaskRepeat.find(again, s, t, u, scan, &out)
        out.sort { $0.location < $1.location }
        var made = "", at = 0
        made.reserveCapacity(s.utf8.count)
        func copy(_ end: Int) {
            guard end > at else { return }
            let a = String.Index(utf16Offset: at, in: s), e = String.Index(utf16Offset: end, in: s)
            if a.samePosition(in: s.utf8) != nil, e.samePosition(in: s.utf8) != nil { made += s[a..<e] }
            else { made += t.substring(with: NSRange(location: at, length: end - at)) }
        }
        for r in out where NSMaxRange(r) > at {
            if r.location > at || at == 0 { copy(r.location); made += Clean.mark }
            at = NSMaxRange(r)
        }
        copy(u.count); return made
    }

    private static func isLetter(_ c: UInt16) -> Bool { c < 128 && MaskScan.word(UInt8(c)) }
    private static func isSpace(_ c: unichar) -> Bool { c <= 32 || c == 0x85 || c == 0xA0 || (0x2000...0x200A).contains(c) || c == 0x2028 || c == 0x2029 || c == 0x3000 }
    /// Small letters only, and no longer than a word: "counting", "settings".
    private static func isWord(_ s: String) -> Bool { let w = trimmed(s); return w.utf8.count <= 14 && !w.isEmpty && w.utf8.allSatisfy { (97...122).contains($0) || $0 == 45 } }
    private static let trim = CharacterSet(charactersIn: "\"'`*_()[]{}<>,.;:!?")
    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: trim) }
    /// Letters and digits mixed as no name, version or path has them.
    private static func made(_ t: NSString, _ u: [UInt16], _ r: NSRange, password: Bool = false) -> String? {
        guard r.length >= 4 else { return nil }
        let e = NSMaxRange(r)
        // From the NSString: Foundation finds some equal characters (U+1680 and U+205F) only for a word that it holds itself.
        func text() -> String { trimmed(t.substring(with: r)) }
        if password { let w = text(); return w.utf16.count >= 4 ? w : nil }
        var i = r.location, uncertain = false
        while i < e {
            let a = i
            var letters = 0, large = 0, end = 0
            while i < e {
                let c = u[i]
                if (c | 32) &- 97 < 26 { letters += 1; end = 0; if c < 97 { large += 1 } }
                else if c &- 48 < 10 { end += 1 }
                else { break }
                i += 1
            }
            let n = i - a
            if n > 4, letters > 0, letters < n {
                // A combining mark can take a letter out of the run.
                if a > r.location && u[a - 1] >= 128 || i < e && u[i] >= 128 { uncertain = true }
                else if !(end <= 2 && letters + end == n && large * 3 <= letters) {
                    let w = text(); return w.utf8.count >= 8 ? w : nil
                }
            }
            i += 1
        }
        guard uncertain else { return nil }
        let w = text()
        guard w.utf8.count >= 8 else { return nil }
        let found = w.split { !$0.isASCII || !$0.isLetter && !$0.isNumber }.contains { p in
            let letters = p.filter(\.isLetter).count, end = p.reversed().prefix(while: \.isNumber).count, large = p.filter(\.isUppercase).count
            return p.count > 4 && letters > 0 && letters < p.count && !(end <= 2 && letters + end == p.count && large * 3 <= letters)
        }
        return found ? w : nil
    }
    private static func newline(_ c: UInt16) -> Bool { (10...13).contains(c) || c == 0x85 || c == 0x2028 || c == 0x2029 }
    private static func line(_ u: [UInt16], _ from: Int, limit: Int = .max) -> Int {
        let end = from + min(limit, u.count - from)
        var i = from; while i < end, !newline(u[i]) { i += 1 }; return i
    }
    /// Up to the next space. What only decorates it, such as ** or a quote, is taken along.
    private static func token(_ u: [UInt16], _ from: Int) -> NSRange {
        var e = from, held = false
        while e < u.count {
            let c = u[e]
            if isSpace(c) { if held || c == 10 || c == 13 { break } }
            else if c >= 128 || isLetter(c) { held = true }
            e += 1
        }
        return NSRange(location: from, length: e - from)
    }
    /// Later in the same line: everything that looks made by a machine.
    private static func rest(_ t: NSString, _ u: [UInt16], _ from: Int, _ out: inout [NSRange], _ again: inout Set<String>) {
        let end = line(u, from, limit: 200); var a = from
        while a < end {
            while a < end, isSpace(u[a]) { a += 1 }
            var e = a; while e < u.count, !isSpace(u[e]) { e += 1 }
            let r = NSRange(location: a, length: e - a)
            if let w = made(t, u, r) { out.append(r); again.insert(w) }
            a = e
        }
    }
    /// What is given to a name. A password can have spaces in it, a key has none.
    private static func value(_ t: NSString, _ u: [UInt16], _ from: Int, _ name: String, _ out: inout [NSRange], _ again: inout Set<String>) -> NSRange {
        var a = from; while a < u.count, a - from < 8, [42, 95, 40].contains(u[a]) || isSpace(u[a]) { a += 1 }
        guard a < u.count else { return NSRange(location: from, length: u.count - from) }
        let c = u[a], isPass = name.hasPrefix("pass") || name == "pwd" || name == "psk", hasSpaces = isPass || name.hasPrefix("secret") && !name.hasSuffix("key") || name.hasPrefix("cred") || name == "login" || name.hasPrefix("private")
        func upTo(_ e: Int) -> NSRange { NSRange(location: from, length: e - from) }
        func keep(_ r: NSRange) { if let w = made(t, u, r, password: isPass) { again.insert(w) } }
        if c == 34 || c == 39 || c == 96 {
            var e = a + 1; let most = min(u.count, a + 2000); while e < most, u[e] != c { e += u[e] == 92 ? 2 : 1 }
            if e < most, e > a + 1 { keep(NSRange(location: a + 1, length: e - a - 1)); return upTo(e + 1) }
        }
        // A block that begins after the name goes up to the next empty line.
        if [124, 62, 123, 91].contains(c) || c == 96 { let r = t.range(of: "\n\n", range: NSRange(location: a, length: u.count - a)); return upTo(r.location == NSNotFound ? u.count : r.location) }
        let first = token(u, a); keep(first)
        // Where one with spaces ends cannot be told, not even at a full stop.
        if hasSpaces || name == "cookie" || name == "authorization" { return upTo(line(u, NSMaxRange(first))) }
        rest(t, u, NSMaxRange(first), &out, &again); return upTo(NSMaxRange(first))
    }
    /// From the head of a key file to its end. Where the end never comes, because only the first lines were shown, all goes that could still be the key.
    private static func blocks(_ t: NSString, _ u: [UInt16], _ scan: MaskScan, _ out: inout [NSRange]) {
        guard scan.classes.contains(.blocks) else { return }
        let places = scan.starts[.blocks] ?? []
        var at = 0, j = 0
        while at < u.count {
            let r: NSRange
            if scan.fallback {
                r = t.range(of: "-----BEGIN", options: .caseInsensitive, range: NSRange(location: at, length: u.count - at))
                if r.location == NSNotFound { return }
            } else {
                while j < places.count, places[j].location < at { j += 1 }
                guard j < places.count else { return }
                let start = places[j].location; j += 1
                r = t.range(of: "-----BEGIN", options: [.anchored, .caseInsensitive], range: NSRange(location: start, length: u.count - start))
                if r.location == NSNotFound { continue }
            }
            var e = NSMaxRange(r); let last = min(u.count, e + 20000)
            let next = t.range(of: "-----BEGIN", options: .caseInsensitive, range: NSRange(location: e, length: last - e)), most = next.location == NSNotFound ? last : next.location
            let stop = t.range(of: "-----END", options: .caseInsensitive, range: NSRange(location: e, length: most - e))
            if stop.location != NSNotFound {
                e = NSMaxRange(stop); let dashes = t.range(of: "-----", range: NSRange(location: e, length: min(u.count, e + 80) - e)); e = dashes.location == NSNotFound ? min(u.count, line(u, e)) : NSMaxRange(dashes)
            } else { while e < u.count { let c = u[e]; if isSpace(c) || isLetter(c) || [43, 47, 61, 92, 58, 44, 45].contains(c) { e += 1 } else { break } } }
            out.append(NSRange(location: r.location, length: e - r.location)); at = max(e, NSMaxRange(r))
        }
    }

    private static func isCode(_ c: unichar) -> Bool { c < 128 && ((48...57).contains(c) || (97...122).contains(c | 32) || [43, 47, 95, 61, 45].contains(c)) }
    private static func run(_ t: NSString, _ u: [UInt16], _ r: NSRange, _ scan: MaskScan, _ out: inout [NSRange]) {
        let s = u[r.location..<NSMaxRange(r)], digits = s.contains { (48...57).contains($0) }, large = s.contains { (65...90).contains($0) }
        if s.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) { if !isHash(t, u, r, scan) { out.append(r) }; return }
        guard digits || s.count >= 40, !(large && !digits && isName(s)) else { return }
        // Letters and digits as in a file written as text: the slashes in it belong to it, and so do the lines above and below that hold nothing else.
        var a = r.location, e = NSMaxRange(r); while a > 0, isCode(u[a - 1]) { a -= 1 }; while e < u.count, isCode(u[e]) { e += 1 }
        while e < u.count, a == 0 || isSpace(u[a - 1]) { var n = e; while n < u.count, isSpace(u[n]), n - e < 12 { n += 1 }; var z = n; while z < u.count, isCode(u[z]) { z += 1 }
            guard n > e, z > n, z == u.count || [10, 13].contains(u[z]), u[e..<n].contains(where: newline) else { break }; e = z }
        while a > 0, isSpace(u[a - 1]) { var n = a; while n > 0, isSpace(u[n - 1]), a - n < 12 { n -= 1 }; var z = n; while z > 0, isCode(u[z - 1]) { z -= 1 }
            guard n - z >= 16, z == 0 || [10, 13].contains(u[z - 1]), u[n..<a].contains(where: newline) else { break }; a = z }
        out.append(NSRange(location: a, length: e - a))
    }
    /// A name written as OneLongWordLikeThis, such as that of a test. What a machine makes changes between large and small far more often.
    private static func isName(_ s: ArraySlice<UInt16>) -> Bool { let n = s.count { (65...90).contains($0) }; return s.allSatisfy { $0 != 43 } && n >= 2 && s.count >= n * 4 }
    /// A run of small hexadecimal digits is the name of a commit or a file when the words around it say so. Some services give out keys that look the same,
    /// so one with nothing beside it is not taken for a name.
    private static func isHash(_ t: NSString, _ u: [UInt16], _ r: NSRange, _ scan: MaskScan) -> Bool {
        if !scan.fallback && scan.words.isEmpty { return false }
        var a = r.location
        while a > 0, r.location - a < 300, ![10, 13].contains(u[a - 1]) { a -= 1 }
        if let said = scan.tell(telling, t, a, r.location) { return said }
        let from = NSMaxRange(r)
        if let said = scan.tell(telling, t, from, line(u, from, limit: 120), first: true) { return said }
        // A list under a heading or a table: "Commits:", then one on each line.
        guard scan.tell(telling, t, max(0, a - 400), a) == true else { return false }
        let before = t.substring(with: NSRange(location: a, length: r.location - a))
        return before.hasPrefix("|") || before.split { !$0.isLetter }.count < 2
    }
}
