import Foundation
import HelperCore

/// Takes logins and keys that can be recognised out of text. It cannot promise to know every one.
enum Redact {
    static let mark = "[removed]"
    private static let name = #"pass(?:word|wd|phrase|code)|secret|credentials?|(?:api|private|access|secret|client|encryption|signing)[_ -]?key|(?:auth|access|refresh|session|id|bot|api)?[_-]?token|client[_ -]?secret|\bpwd|\bpsk"#
    // One name can introduce another. Consume the inner labels with the value so the first
    // replacement cannot hide a label and leave its value in the copy. Each step consumes a word.
    private static let inner = #"(?>(?:basic|bearer)\s{1,4}|(?:NAME)(?:["'\\]{0,4}\s{0,4}(?:=>|[:=])\s{0,4}|\s{1,4}(?:is|was)\s{1,4})["'`\\]{0,4})"#
    // What comes before the value stays, so the sentence can still be read.
    private static let prefix = #"(?i)((?:proxy-)?authorization["'\\]{0,4}\s{0,4}[:=]\s{0,4}["'\\]{0,4}(?:basic|bearer|token|digest)?\s{0,4}|(?:set-)?cookie["'\\]{0,4}\s{0,4}[:=]\s{0,4}["'\\]{0,4}|\b(?:bearer|basic)\s{1,4}(?=[^\s"'\\]{8})|(?:NAME)["'\\]{0,4}\s{0,4}(?:[:=]|=>)\s{0,4}["'`\\]{0,4}|(?:NAME)\s{1,4}(?:is|was)\s{1,4}["'`\\]{0,4}|--?(?:api-key|password|token|secret)[= ]["'\\]{0,2}|\b[a-z][a-z0-9+.-]{1,12}://[^\s/@:"']{0,256}:)"#
    private static let value = #"[^\s"'`\\,;}\])<>]{4,}"#
    /// Previous compares the byte reader with the frozen filter. Reference checks the
    /// current rules with both regular expressions at every candidate, skipping the byte shortcut.
    enum Rules {
        case current, previous, reference
    }
    private static let named = try! NSRegularExpression(pattern: (prefix + inner + #"*(?!(?:(?:basic|bearer|token|digest)\s{1,4})?\[removed\])"# + value).replacingOccurrences(of: "NAME", with: name))
    private static let previous = try! NSRegularExpression(pattern: (prefix + #"(?!\[removed\])"# + value).replacingOccurrences(of: "NAME", with: name))
    private static let shapes = try! NSRegularExpression(pattern: [
        // Where its end never comes, because only the first lines were shown, all goes that could still be the key.
        #"-----BEGIN [A-Z ]{0,30}PRIVATE KEY(?: BLOCK)?-----(?:[\s\S]{0,20000}?(?:-----END [A-Z ]{0,30}PRIVATE KEY(?: BLOCK)?-----|\z)|[\sA-Za-z0-9+/=\\:,-]{0,20000}+)"#,
        #"(?i:(?<![a-z0-9])(?:sk-|gh[pousr]_|github_pat_|xox[a-z]-|AIza|AKIA|ASIA|glpat-|ya29\.|[rsp]k_(?:live|test)_|whsec_|gsk_|xai-|pypi-|hf_|npm_|dop_v1_|shpat_|sbp_|lin_api_|SG\.|op_|AGE-SECRET-KEY-)[a-z0-9_.+=\-]{8,})"#,
        #"eyJ[A-Za-z0-9_-]{5,}(?:\.[A-Za-z0-9_-]+){0,2}"#,
        // Long, mixed and unbroken: made by a machine, and not a name.
        #"(?<![A-Za-z0-9+/_-])(?=[A-Za-z0-9]{0,200}[0-9])(?=[A-Za-z0-9]{0,200}[A-Z])(?=[A-Za-z0-9]{0,200}[a-z])[A-Za-z0-9]{32,}(?![A-Za-z0-9+/_-])"#
    ].joined(separator: "|"))

    /// Chats run to gigabytes, and most of it has nothing to find. A quick pass over the bytes finds the places worth a look, and
    /// `RedactHint` says which of them could hold anything. The patterns run on those alone.
    static func text(_ s: String, rules: Rules = .current) -> String {
        guard s.utf8.count >= 8 else { return s }
        var s = s; let look = s.withUTF8 { places($0) }
        if look.hidden { s = String(String.UnicodeScalarView(s.unicodeScalars.filter { !hidden($0) })); return whole(s, nil, rules) }      // characters nobody sees could split a key in two
        if look.whole { return whole(s, nil, rules) }; guard !look.at.isEmpty else { return s }
        return s.withUTF8 { b in
            var out = "", end = 0
            for r in look.at { let m = rules == .reference ? (name: true, shape: true) : RedactHint.might(UnsafeBufferPointer(rebasing: b[r])); guard m.name || m.shape else { continue }
                out += String(decoding: b[end..<r.lowerBound], as: UTF8.self) + whole(String(decoding: b[r], as: UTF8.self), m, rules); end = r.upperBound }
            return end == 0 ? String(decoding: b, as: UTF8.self) : out + String(decoding: b[end...], as: UTF8.self)
        }
    }
    /// False: `text` would give the same back. The bytes must be sound UTF-8.
    static func couldChange(_ b: UnsafeBufferPointer<UInt8>) -> Bool {
        guard b.count >= 8 else { return false }; let look = places(b); if look.hidden || look.whole { return true }
        return look.at.contains { let m = RedactHint.might(UnsafeBufferPointer(rebasing: b[$0])); return m.name || m.shape }
    }
    private static func whole(_ s: String, _ m: (name: Bool, shape: Bool)?, _ rules: Rules) -> String {
        var s = s, m = m ?? (rules == .reference ? (name: true, shape: true) : s.withUTF8 { RedactHint.might($0) })
        if m.name {
            let pattern = rules == .previous ? previous : named
            s = (rules == .reference ? nil : plain(s)) ?? pattern.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1" + NSRegularExpression.escapedTemplate(for: mark))
            m.shape = rules == .reference || s.withUTF8 { RedactHint.might($0) }.shape
        }
        return m.shape ? shapes.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: NSRegularExpression.escapedTemplate(for: mark)) : s
    }
    /// The first pattern, for the usual case.
    private static func plain(_ s: String) -> String? {
        var s = s; return s.withUTF8 { b in
            guard let at = RedactHint.values(b) else { return nil }; var out = "", end = 0
            for r in at { out += String(decoding: b[end..<r.lowerBound], as: UTF8.self) + mark; end = r.upperBound }; return out + String(decoding: b[end...], as: UTF8.self)
        }
    }
    /// Every word the two patterns need, in small letters, by its first one.
    private static let words: [[[UInt8]]] = {
        var t = [[[UInt8]]](repeating: [], count: 256)
        for w in ["pass", "pwd", "psk", "secret", "credential", "key", "token", "authorization", "cookie", "bearer", "basic", "://", "sk-", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat", "xox", "aiza", "akia", "asia", "glpat-", "ya29.", "k_live_", "k_test_", "whsec_", "gsk_", "xai-", "pypi-", "hf_", "npm_", "dop_v1_", "shpat_", "sbp_", "lin_api_", "sg.", "op_", "eyj"] { let b = Array(w.utf8); t[Int(b[0])].append(b) }
        return t
    }()
    /// By the first two letters: could one of the words start here? 2: a letter that nobody sees, or the start of a key block, could.
    private static let pairs: [UInt8] = {
        var t = [UInt8](repeating: 0, count: 65536)
        for a in 0..<256 { for b in 0..<256 { let x = RedactHint.low(UInt8(a)), y = RedactHint.low(UInt8(b))
            if words[Int(x)].contains(where: { $0[1] == y }) { t[a << 8 | b] = 1 }
            if a == 0 || a == 0xC2 && b == 0xAD || a == 0xE2 && (b == 0x80 || b == 0x81) || a == 0xEF && b == 0xBB || a == 45 && b == 45 { t[a << 8 | b] = 2 } } }
        return t
    }()
    private static let begin = Array("-----begin".utf8)
    private static func places(_ b: UnsafeBufferPointer<UInt8>) -> (at: [Range<Int>], hidden: Bool, whole: Bool) {
        var out: [Range<Int>] = [], run = 0, i = 0, asked = 0, bare = 0..<0; let n = b.count          // asked: words before this are inside the last place, with room to spare
        func starts(_ w: [UInt8], _ i: Int) -> Bool { guard i + w.count <= n else { return false }; for k in 0..<w.count where RedactHint.low(b[i + k]) != w[k] { return false }; return true }
        /// From the start of the word before it to the end of the line after it. In very long lines, enough on both sides, and never through the middle of a word.
        func around(_ i: Int) {
            var a = i; let first = max(0, i - 300); while a > first, b[a - 1] != 10 { a -= 1 }; while a > 0, a < i, b[a] & 0xC0 == 0x80 { a -= 1 }
            var e = i, lines = 0
            while e < n, lines < 2 {
                if b[e] == 10 { lines += 1 }; guard e - i > 600 else { e += 1; continue }; if b[e] <= 32 { break }
                // A picture as text has no end for millions of letters, and asks here again and again. Its end is looked for once.
                if !bare.contains(e) { let from = e; while e < n, b[e] > 32 { e += 1 }; bare = from..<e }; e = bare.upperBound
            }
            if let l = out.last, a <= l.upperBound { out[out.count - 1] = l.lowerBound..<max(l.upperBound, e) } else { out.append(a..<e) }
            asked = out[out.count - 1].upperBound - 600
        }
        return pairs.withUnsafeBufferPointer { pairs in
            while i < n {
                let c = b[i], d: UInt8 = i + 1 < n ? b[i + 1] : 32
                if RedactHint.isWord(c) { run += 1; if run == 32 { around(i) } } else { run = 0 }
                let p = pairs[Int(c) << 8 | Int(d)]
                if p == 1, i >= asked { for w in words[Int(RedactHint.low(c))] where starts(w, i) { around(i); break } }
                else if p == 2 {
                    if c == 0 || c == 0xC2 || i + 2 < n && (c == 0xE2 && (d == 0x80 && (0x8B...0x8F).contains(b[i + 2]) || d == 0x81 && (0xA0...0xA4).contains(b[i + 2])) || c == 0xEF && b[i + 2] == 0xBF) { return ([], true, false) }
                    if c == 45, starts(begin, i) { return ([], false, true) }
                }
                i += 1
            }
            return (out, false, false)
        }
    }
    static func found(in s: String) -> Bool { text(s) != s }
    private static func hidden(_ c: Unicode.Scalar) -> Bool { let v = c.value; return v == 0xAD || (0x200B...0x200F).contains(v) || (0x2060...0x2064).contains(v) || v == 0xFEFF || v == 0 }

    /// A field whose name says what it holds. Counts such as "input_tokens" are numbers and stay.
    /// A file as it was before an edit has no name that says what it is, so its text has to. True: it is a settings file with values
    /// nobody may copy, or it looks like one and cannot be read as one.
    static func holdsSettings(_ s: String) -> Bool {
        if let c = s.first(where: { !$0.isWhitespace && $0 != "\u{FEFF}" }), c == "{" || c == "[" {
            do { return forbidden(try JSONDepth.safeObject(with: Data(s.utf8))) } catch { if c == "{" || error is JSONDepth.TooDeep { return true } }
        }
        let lines = s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix(";") }
        return !lines.isEmpty && lines.allSatisfy { dotenv.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil } || branch.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
    private static func forbidden(_ v: Any) -> Bool {
        if let a = v as? [Any] { return a.contains(where: forbidden) }; guard let o = v as? [String: Any] else { return false }
        return o.contains { k, v in isSecret(k) && !(v is NSNull) && (v as? String)?.isEmpty != true && (v as? [Any])?.isEmpty != true && (v as? [String: Any])?.isEmpty != true || forbidden(v) }
    }
    private static let dotenv = try! NSRegularExpression(pattern: #"^(?:export\s+)?[A-Za-z_][A-Za-z0-9_.]*=\S.*$|^(?:export\s+)?[A-Z_][A-Z0-9_]*=$"#)
    private static let branch = try! NSRegularExpression(pattern: #"(?im)["'](?:env|environment|mcp_?servers)["']\s*:|^[ \t]*\[[^\]\n]*\b(?:env|environment|mcp_?servers)\b[^\]\n]*\]|^[ \t]*(?:-[ \t]+)?(?:env|environment|mcp_?servers)[ \t]*(?::[ \t]*(?:[{|>].*|#.*)?$|=[ \t]*\{)"#)

    static func isSecret(_ key: String) -> Bool {
        let k = key.lowercased().filter { $0.isLetter || $0.isNumber }
        return ["password", "passwd", "passphrase", "secret", "apikey", "accesskey", "privatekey", "credential", "authorization", "cookie", "bearer"].contains(where: k.contains) || k.hasSuffix("token") || k == "env" || k == "mcpservers" || k == "environment"
    }
}

/// One line of a chat in, one line out. What tools returned, pictures and anything that cannot be read are left out and marked;
/// the rest is what was said and done. The same line always gives the same result, so a chat that grew only needs its new lines.
struct ChatFilter {
    static let rules = 3                    // raise when the result changes. Chats are then copied again, and earlier copies stay
    static let tool = "[tool output left out]", picture = "[picture left out]", opaque = "[left out]", longest = 64 * 1024 * 1024
    let provider: Provider
    var masking = Redact.Rules.current
    private var known: ChatFacts
    /// With the times of the lines that had nothing else to say.
    var facts: ChatFacts {
        var f = known; for t in [first, last] { if let t, let d = ChatFacts.date(String(decoding: t, as: UTF8.self)) { f.started = min(f.started ?? d, d); f.last = max(f.last ?? d, d) } }; return f
    }
    private(set) var left: [String: Int] = [:]
    private var changed = false, first: [UInt8]?, last: [UInt8]?
    private let look = LineLook()

    init(_ p: Provider, facts: ChatFacts = ChatFacts()) { provider = p; known = facts }

    mutating func line(_ data: Data) -> Data {
        if data.allSatisfy({ $0 == 32 || $0 == 13 || $0 == 9 }) { return Data() }
        guard data.count <= Self.longest else { return dropped() }
        if masking == .reference { return slowly(data, for: data) }
        var short = data, isDone = false
        data.withUnsafeBytes { let b = $0.bindMemory(to: UInt8.self); look.read(b); guard !look.isOdd else { return }; isDone = !look.needs && said(b); if !isDone, !look.edits.isEmpty { short = look.shorter(b) } }
        return isDone ? data : slowly(short, for: data)
    }
    /// A line with nothing to remove, and nothing new about the chat but its time. True when that is all there is to it.
    private mutating func said(_ b: UnsafeBufferPointer<UInt8>) -> Bool {
        guard provider != .antigravity, known.title != nil, known.project != nil || !look.hasPlace, let t = look.time, Self.isTime(b, t) else { return false }
        if provider == .claude { guard known.chat != nil, !look.isSide || known.isChild && known.parent != nil else { return false } }
        else { guard known.chat != nil || look.type.map({ !b[$0].elementsEqual("session_meta".utf8) }) ?? true else { return false } }
        // They are all written alike, so the earliest is also the first by its letters. It is worked out once, at the end.
        func isBefore(_ x: [UInt8]) -> Bool { b[t].lexicographicallyPrecedes(x) }
        if first == nil || isBefore(first!) { first = Array(b[t]) }; if last == nil || last!.lexicographicallyPrecedes(b[t]) { last = Array(b[t]) }
        return true
    }
    /// 2026-12-20T10:00:00.000Z and a day every month has.
    private static func isTime(_ b: UnsafeBufferPointer<UInt8>, _ r: Range<Int>) -> Bool {
        guard r.count == 24 else { return false }; let p = b.baseAddress! + r.lowerBound
        for (i, c) in "0000-00-00T00:00:00.000Z".utf8.enumerated() where c == 48 ? p[i] < 48 || p[i] > 57 : p[i] != c { return false }
        func two(_ i: Int) -> Int { Int(p[i] - 48) * 10 + Int(p[i + 1] - 48) }
        return p[0] == 50 && (1...12).contains(two(5)) && (1...28).contains(two(8)) && two(11) < 24 && two(14) < 60 && two(17) < 60
    }
    /// `data`: the line, without the long values that go in any case. `whole`: as it was, for when nothing changes.
    private mutating func slowly(_ data: Data, for whole: Data) -> Data {
        autoreleasepool {
            guard let row = try? JSONDepth.safeObject(with: data) as? [String: Any] else { return dropped() }
            changed = false; var out = object(row, inTool: false)
            if provider == .antigravity, let t = row["type"] as? String, !["USER_INPUT", "PLANNER_RESPONSE"].contains(t) {
                for k in ["content", "output", "result"] where out[k] != nil { out[k] = Self.tool; note("tools"); changed = true }
            }
            known.read(out, provider)
            guard changed else { return whole }
            return (try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .withoutEscapingSlashes])) ?? dropped()
        }
    }
    mutating func dropped() -> Data { note("lines"); return Data(#"{"left_out":"one line that could not be read"}"#.utf8) }
    private mutating func note(_ k: String) { left[k, default: 0] += 1 }

    static let results: Set<String> = ["content", "output", "result", "results", "stdout", "stderr", "chunk", "data", "changes", "unified_diff", "tools", "error", "message", "snippet", "file", "filenames"]
    static let ends: Set<String> = ["exec_command_end", "exec_command_output_delta", "mcp_tool_call_end", "patch_apply_end", "patch_apply_begin", "view_image_tool_call", "image_generation_end", "web_search_end", "dynamic_tool_call_response"]
    static let always: Set<String> = ["toolUseResult", "tool_use_result", "stdout", "stderr", "aggregated_output", "formatted_output", "aggregatedOutput", "originalFile", "structuredPatch"]
    static let sealed: Set<String> = ["encrypted_content", "signature", "thinkingSignature", "thought_signature"]

    static let pictureKeys: Set<String> = ["data", "image_url", "url", "file_data", "text"]

    /// What the rules say of a field's name. The same few come again and again.
    private struct Name { var isAlways, isResult, isSealed, isPicture, isSecret, isID, endsInID, isPrivate: Bool }
    private var names: [String: Name] = [:]
    private mutating func name(_ k: String) -> Name {
        if let n = names[k] { return n }; let l = k.lowercased()
        let n = Name(isAlways: Self.always.contains(k) || k == "attachment", isResult: Self.results.contains(k), isSealed: Self.sealed.contains(k), isPicture: Self.pictureKeys.contains(k), isSecret: Redact.isSecret(k), isID: l == "id" || l == "uuid", endsInID: l.hasSuffix("id"), isPrivate: Redact.text(k, rules: masking) != k)
        if names.count < 4096 { names[k] = n }; return n
    }

    private mutating func object(_ o: [String: Any], inTool: Bool) -> [String: Any] {
        let type = o["type"] as? String ?? ""
        let isResult = type.contains("tool_result") || type.hasSuffix("_output") || Self.ends.contains(type)
        let isPicture = ["image", "input_image", "image_url", "document", "input_file", "input_audio"].contains(type) || type == "base64"
        var out = o
        for (k, v) in o {
            if k == "type" || v is NSNull { continue }
            let n = name(k)
            if n.isAlways || isResult && n.isResult { out[k] = kept(v, as: Self.tool, "tools"); continue }
            if n.isSealed || type == "redacted_thinking" && k == "data" { out[k] = kept(v, as: Self.opaque, "opaque"); continue }
            if isPicture, let s = v as? String, n.isPicture, s.count > 200 || s.hasPrefix("data:") { out[k] = kept(v, as: Self.picture, "pictures"); continue }
            if n.isSecret { out[k] = hidden(v); continue }
            out[k] = value(v, key: k, inTool: inTool || isResult)
        }
        return out
    }
    private mutating func kept(_ v: Any, as mark: String, _ what: String) -> Any {
        if let s = v as? String, s.isEmpty || s == mark { return v }; if let a = v as? [Any], a.isEmpty { return v }; if let o = v as? [String: Any], o.isEmpty { return v }
        note(what); changed = true                                                 // a number or a yes is a result like any other
        // The ids that join a result to its question are worth keeping, but not at the cost of reading further into it.
        return mark
    }
    /// Everything under a name such as "password" or "env" goes at once, whatever it is made of. A PIN is a number.
    private mutating func hidden(_ v: Any) -> Any {
        if let s = v as? String, s.isEmpty || s == Redact.mark { return s }; if let a = v as? [Any], a.isEmpty { return v }; if let o = v as? [String: Any], o.isEmpty { return v }
        note("private"); changed = true; return Redact.mark
    }
    private mutating func value(_ v: Any, key: String, inTool: Bool) -> Any {
        switch v {
        case let s as String:
            if s.hasPrefix("data:"), s.prefix(200).contains(";base64,") { return kept(s, as: Self.picture, "pictures") }
            // Codex writes what a tool was given as JSON inside a text.
            if key == "arguments", s.hasPrefix("{"), JSONDepth.isTooDeep(Data(s.utf8), limit: JSONDepth.object) { return kept(s, as: Self.opaque, "opaque") }
            if key == "arguments", s.hasPrefix("{"), let o = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] {
                let was = changed; changed = false; let n = object(o, inTool: inTool); defer { changed = changed || was }
                if changed, let d = try? JSONSerialization.data(withJSONObject: n, options: [.sortedKeys, .withoutEscapingSlashes]) { return Redact.text(String(decoding: d, as: UTF8.self), rules: masking) }
            }
            let n = name(key); if n.isID || n.endsInID && s.utf8.count <= 128 && !s.contains(" ") { let t = Redact.known(s); if t != s { changed = true; note("private") }; return t }
            let t = Redact.text(s, rules: masking); if t != s { changed = true; note("private") }; return t
        case let a as [Any]: return a.map { value($0, key: "", inTool: inTool) }
        case let o as [String: Any]:
            let n = object(o, inTool: inTool); guard n.keys.contains(where: { name($0).isPrivate }) else { return n }
            changed = true; return n.reduce(into: [String: Any]()) { $0[Redact.text($1.key, rules: masking)] = $1.value }
        default: return v
        }
    }
}
extension Redact {
    private static let starts = try! NSRegularExpression(pattern: #"(?i)^(?:sk-|gh[pousr]_|github_pat_|xox[a-z]-|AIza|AKIA|ASIA|glpat-|ya29\.|[rsp]k_(?:live|test)_|eyJ)\S{8,}"#)
    /// For an id: only what is certainly a key. An id made by a machine looks like one otherwise.
    private static let first = ["sk-", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_", "xox", "aiza", "akia", "asia", "glpat-", "ya29.", "rk_", "sk_", "pk_", "eyj"].map { Array($0.utf8) }
    static func couldBeKnown(_ b: UnsafeBufferPointer<UInt8>) -> Bool { first.contains { w in b.count > w.count && w.indices.allSatisfy { RedactHint.low(b[$0]) == w[$0] } } }
    static func known(_ s: String) -> String { starts.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) == nil ? s : mark }
}

/// What a chat is, read from its lines after they were cleaned.
struct ChatFacts: Codable, Sendable, Equatable {
    var title: String?, project: String?, started: Date?, last: Date?, chat: String?, parent: String?, isChild = false
    private static let notWords = ["# AGENTS.md instructions", "<environment_context>", "<INSTRUCTIONS>", "<user_instructions>", "<system-reminder>", "<local-command-", "<command-", "<task-notification>", "<turn_aborted>", "<subagent_notification>", "Caveat:"]

    mutating func read(_ row: [String: Any], _ p: Provider) {
        let body = row["payload"] as? [String: Any], type = row["type"] as? String ?? ""
        if let t = (row["timestamp"] ?? row["created_at"] ?? body?["timestamp"]) as? String, let d = Self.date(t) { started = min(started ?? d, d); last = max(last ?? d, d) }
        if project == nil, let c = (row["cwd"] ?? body?["cwd"] ?? row["project"]) as? String { let n = Text.safe((c as NSString).lastPathComponent, max: 60); if !n.isEmpty, n != "/" { project = n } }
        switch p {
        case .codex:
            if type == "session_meta", let b = body, chat == nil {
                chat = (b["id"] ?? b["session_id"]) as? String; let s = b["source"]
                isChild = (s as? [String: Any])?["subagent"] != nil || ["subagent", "agent"].contains(s as? String) || b["thread_source"] as? String == "subagent" || b["parent_thread_id"] is String || b["agent_role"] is String
                parent = b["parent_thread_id"] as? String ?? Self.deep(s, "parent_thread_id")
            }
        case .claude:
            if chat == nil { chat = row["sessionId"] as? String }
            if row["isSidechain"] as? Bool == true { isChild = true; parent = parent ?? row["sessionId"] as? String }
        case .antigravity: if let r = (row["rootConversationId"] ?? body?["rootConversationId"]) as? String, !r.isEmpty { parent = parent ?? r }
        case .grok, .gemini, .opencode, .copilot, .muse: if chat == nil { chat = (row["sessionId"] ?? row["session_id"] ?? row["sessionID"]) as? String }
        }
        if title == nil, let w = Self.words(row, p), w.fromPerson { let t = w.text.trimmingCharacters(in: .whitespacesAndNewlines); if !t.isEmpty { title = Text.safe(t, max: 80) } }
    }
    private static func deep(_ v: Any?, _ key: String) -> String? {
        guard let o = v as? [String: Any] else { return nil }; if let s = o[key] as? String { return s }
        for x in o.values { if let s = deep(x, key) { return s } }; return nil
    }
    static func date(_ s: String) -> Date? { (try? Date(s, strategy: .iso8601)) ?? (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) }

    /// The kind of line a copy of a T3 Code chat is made of. See CopiesT3.swift.
    static let t3 = "t3_message"
    /// What was said in this line, if anything was.
    static func words(_ row: [String: Any], _ p: Provider) -> (text: String, fromPerson: Bool)? {
        func join(_ c: Any?) -> String { if let s = c as? String { return s }
            return (c as? [[String: Any]] ?? []).filter { ["text", "input_text", "output_text"].contains($0["type"] as? String) }.compactMap { $0["text"] as? String }.filter { t in !notWords.contains(where: t.hasPrefix) }.joined(separator: "\n") }
        var text = "", person = false
        if row["type"] as? String == t3 { guard let r = row["role"] as? String, r == "user" || r == "assistant", let t = row["text"] as? String, !t.isEmpty, !notWords.contains(where: t.hasPrefix) else { return nil }; return (t, r == "user") }
        switch p {
        case .claude:
            guard let t = row["type"] as? String, t == "user" || t == "assistant", row["isMeta"] as? Bool != true, row["isCompactSummary"] as? Bool != true, row["toolUseResult"] == nil, let m = row["message"] as? [String: Any] else { return nil }
            person = t == "user"; text = join(m["content"])
        case .codex:
            guard let b = row["payload"] as? [String: Any] else { return nil }
            if row["type"] as? String == "response_item", b["type"] as? String == "message", let r = b["role"] as? String, r == "user" || r == "assistant" { person = r == "user"; text = join(b["content"]) } else { return nil }
        case .antigravity:
            guard let t = row["type"] as? String, t == "USER_INPUT" || t == "PLANNER_RESPONSE" else { return nil }; person = t == "USER_INPUT"; text = row["content"] as? String ?? ""
        // Newer providers: a person's or the model's turn by its role or type, as most chat files name them. Their own readers can say more.
        case .grok, .gemini, .opencode, .copilot, .muse:
            guard let r = (row["role"] ?? row["type"]) as? String, ["user", "assistant", "model", "gemini"].contains(r) else { return nil }
            person = r == "user"; text = join(row["content"] ?? row["text"] ?? (row["message"] as? [String: Any])?["content"])
        }
        guard !text.isEmpty, !notWords.contains(where: text.hasPrefix) else { return nil }; return (text, person)
    }
}
