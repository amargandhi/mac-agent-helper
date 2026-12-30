import Foundation
import HelperCore
@testable import BackupKit

// The filter as it was at ca612a4, before it was made faster. CopiesSpeedTests.swift compares the two, so it must not be changed.

/// Takes logins and keys that can be recognised out of text. It cannot promise to know every one.
enum OldRedact {
    static let mark = "[removed]"
    private static let name = #"pass(?:word|wd|phrase|code)|secret|credentials?|(?:api|private|access|secret|client|encryption|signing)[_ -]?key|(?:auth|access|refresh|session|id|bot|api)?[_-]?token|client[_ -]?secret|\bpwd|\bpsk"#
    // What comes before the value stays, so the sentence can still be read.
    private static let named = try! NSRegularExpression(pattern: #"(?i)((?:proxy-)?authorization["'\\]{0,4}\s{0,4}[:=]\s{0,4}["'\\]{0,4}(?:basic|bearer|token|digest)?\s{0,4}|(?:set-)?cookie["'\\]{0,4}\s{0,4}[:=]\s{0,4}["'\\]{0,4}|\b(?:bearer|basic)\s{1,4}(?=[^\s"'\\]{8})|(?:NAME)["'\\]{0,4}\s{0,4}(?:[:=]|=>)\s{0,4}["'`\\]{0,4}|(?:NAME)\s{1,4}(?:is|was)\s{1,4}["'`\\]{0,4}|--?(?:api-key|password|token|secret)[= ]["'\\]{0,2}|\b[a-z][a-z0-9+.-]{1,12}://[^\s/@:"']{0,256}:)(?!\[removed\])[^\s"'`\\,;}\])<>]{4,}"#.replacingOccurrences(of: "NAME", with: name))
    private static let shapes = try! NSRegularExpression(pattern: [
        #"-----BEGIN [A-Z ]{0,30}PRIVATE KEY(?: BLOCK)?-----[\s\S]{0,20000}?(?:-----END [A-Z ]{0,30}PRIVATE KEY(?: BLOCK)?-----|\z)"#,
        #"(?i:(?<![a-z0-9])(?:sk-|gh[pousr]_|github_pat_|xox[a-z]-|AIza|AKIA|ASIA|glpat-|ya29\.|[rsp]k_(?:live|test)_|whsec_|gsk_|xai-|pypi-|hf_|npm_|dop_v1_|shpat_|sbp_|lin_api_|SG\.|op_|AGE-SECRET-KEY-)[a-z0-9_.+=\-]{8,})"#,
        #"eyJ[A-Za-z0-9_-]{5,}(?:\.[A-Za-z0-9_-]+){0,2}"#,
        // Long, mixed and unbroken: made by a machine, and not a name.
        #"(?<![A-Za-z0-9+/_-])(?=[A-Za-z0-9]{0,200}[0-9])(?=[A-Za-z0-9]{0,200}[A-Z])(?=[A-Za-z0-9]{0,200}[a-z])[A-Za-z0-9]{32,}(?![A-Za-z0-9+/_-])"#
    ].joined(separator: "|"))

    /// Chats run to gigabytes, and most of it has nothing to find. A quick pass over the bytes finds the places worth a real look.
    static func text(_ s: String) -> String {
        guard s.utf8.count >= 8 else { return s }
        var s = s; let look = s.withUTF8 { places($0) }
        if look.hidden { s = String(String.UnicodeScalarView(s.unicodeScalars.filter { !hidden($0) })); return whole(s) }      // characters nobody sees could split a key in two
        if look.whole { return whole(s) }; guard !look.at.isEmpty else { return s }
        return s.withUTF8 { b in
            var out = "", end = 0
            for r in look.at { out += String(decoding: b[end..<r.lowerBound], as: UTF8.self) + whole(String(decoding: b[r], as: UTF8.self)); end = r.upperBound }
            return out + String(decoding: b[end...], as: UTF8.self)
        }
    }
    private static func whole(_ s: String) -> String {
        let t = named.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1" + NSRegularExpression.escapedTemplate(for: mark))
        return shapes.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: NSRegularExpression.escapedTemplate(for: mark))
    }
    /// Every word the two patterns need, in small letters, by its first one.
    private static let words: [[[UInt8]]] = {
        var t = [[[UInt8]]](repeating: [], count: 256)
        for w in ["pass", "pwd", "psk", "secret", "credential", "key", "token", "authorization", "cookie", "bearer", "basic", "://", "sk-", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat", "xox", "aiza", "akia", "asia", "glpat-", "ya29.", "k_live_", "k_test_", "whsec_", "gsk_", "xai-", "pypi-", "hf_", "npm_", "dop_v1_", "shpat_", "sbp_", "lin_api_", "sg.", "op_", "eyj"] { let b = Array(w.utf8); t[Int(b[0])].append(b) }
        return t
    }()
    private static let begin = Array("-----begin".utf8)
    private static func places(_ b: UnsafeBufferPointer<UInt8>) -> (at: [Range<Int>], hidden: Bool, whole: Bool) {
        var out: [Range<Int>] = [], run = 0, i = 0; let n = b.count
        func low(_ c: UInt8) -> UInt8 { c >= 65 && c <= 90 ? c | 32 : c }
        func starts(_ w: [UInt8], _ i: Int) -> Bool { guard i + w.count <= n else { return false }; for k in 0..<w.count where low(b[i + k]) != w[k] { return false }; return true }
        /// From the start of the word before it to the end of the line after it. In very long lines, enough on both sides, and never through the middle of a word.
        func around(_ i: Int) {
            var a = i; let first = max(0, i - 300); while a > first, b[a - 1] != 10 { a -= 1 }; while a > 0, a < i, b[a] & 0xC0 == 0x80 { a -= 1 }
            var e = i, lines = 0; while e < n, lines < 2 { if b[e] == 10 { lines += 1 }; if e - i > 600, b[e] <= 32 { break }; e += 1 }
            if let l = out.last, a <= l.upperBound { out[out.count - 1] = l.lowerBound..<max(l.upperBound, e) } else { out.append(a..<e) }
        }
        while i < n {
            let c = b[i]
            if c == 0 || c == 0xC2 && i + 1 < n && b[i + 1] == 0xAD || c == 0xE2 && i + 2 < n && (b[i + 1] == 0x80 && (0x8B...0x8F).contains(b[i + 2]) || b[i + 1] == 0x81 && (0xA0...0xA4).contains(b[i + 2])) || c == 0xEF && i + 2 < n && b[i + 1] == 0xBB && b[i + 2] == 0xBF { return ([], true, false) }
            let l = low(c), isWord = l >= 97 && l <= 122 || c >= 48 && c <= 57
            run = isWord ? run + 1 : 0; if run == 32 { around(i) }
            if !(out.last.map { i < $0.upperBound - 600 } ?? false) { for w in words[Int(l)] where starts(w, i) { around(i); break } }
            if c == 45, starts(begin, i) { return ([], false, true) }
            i += 1
        }
        return (out, false, false)
    }
    static func found(in s: String) -> Bool { text(s) != s }
    private static func hidden(_ c: Unicode.Scalar) -> Bool { let v = c.value; return v == 0xAD || (0x200B...0x200F).contains(v) || (0x2060...0x2064).contains(v) || v == 0xFEFF || v == 0 }

    /// A field whose name says what it holds. Counts such as "input_tokens" are numbers and stay.
    /// A file as it was before an edit has no name that says what it is, so its text has to. True: it is a settings file with values
    /// nobody may copy, or it looks like one and cannot be read as one.
    static func holdsSettings(_ s: String) -> Bool {
        if let c = s.first(where: { !$0.isWhitespace && $0 != "\u{FEFF}" }), c == "{" || c == "[" {
            if let v = try? JSONSerialization.jsonObject(with: Data(s.utf8)) { return forbidden(v) }; if c == "{" { return true }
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
struct OldChatFilter {
    static let rules = 2                    // raise when the result changes. Chats are then copied again, and earlier copies stay
    static let tool = "[tool output left out]", picture = "[picture left out]", opaque = "[left out]", longest = 64 * 1024 * 1024
    let provider: Provider
    var facts = ChatFacts()
    private(set) var left: [String: Int] = [:]
    private var changed = false

    init(_ p: Provider, facts: ChatFacts = ChatFacts()) { provider = p; self.facts = facts }

    mutating func line(_ data: Data) -> Data {
        if data.allSatisfy({ $0 == 32 || $0 == 13 || $0 == 9 }) { return Data() }
        return autoreleasepool {
            guard data.count <= Self.longest, let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return dropped() }
            changed = false; var out = object(row, inTool: false)
            if provider == .antigravity, let t = row["type"] as? String, !["USER_INPUT", "PLANNER_RESPONSE"].contains(t) {
                for k in ["content", "output", "result"] where out[k] != nil { out[k] = Self.tool; note("tools"); changed = true }
            }
            facts.read(out, provider)
            guard changed else { return data }
            return (try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .withoutEscapingSlashes])) ?? dropped()
        }
    }
    mutating func dropped() -> Data { note("lines"); return Data(#"{"left_out":"one line that could not be read"}"#.utf8) }
    private mutating func note(_ k: String) { left[k, default: 0] += 1 }

    private static let results: Set<String> = ["content", "output", "result", "results", "stdout", "stderr", "chunk", "data", "changes", "unified_diff", "tools", "error", "message", "snippet", "file", "filenames"]
    private static let ends: Set<String> = ["exec_command_end", "exec_command_output_delta", "mcp_tool_call_end", "patch_apply_end", "patch_apply_begin", "view_image_tool_call", "image_generation_end", "web_search_end", "dynamic_tool_call_response"]
    private static let always: Set<String> = ["toolUseResult", "tool_use_result", "stdout", "stderr", "aggregated_output", "formatted_output", "aggregatedOutput", "originalFile", "structuredPatch"]
    private static let sealed: Set<String> = ["encrypted_content", "signature", "thinkingSignature", "thought_signature"]

    private mutating func object(_ o: [String: Any], inTool: Bool) -> [String: Any] {
        let type = o["type"] as? String ?? ""
        let isResult = type.contains("tool_result") || type.hasSuffix("_output") || Self.ends.contains(type)
        let isPicture = ["image", "input_image", "image_url", "document", "input_file", "input_audio"].contains(type) || type == "base64"
        var out = o
        for (k, v) in o {
            if k == "type" || v is NSNull { continue }
            if Self.always.contains(k) || isResult && Self.results.contains(k) || k == "attachment" { out[k] = kept(v, as: Self.tool, "tools"); continue }
            if Self.sealed.contains(k) || type == "redacted_thinking" && k == "data" { out[k] = kept(v, as: Self.opaque, "opaque"); continue }
            if isPicture, let s = v as? String, ["data", "image_url", "url", "file_data", "text"].contains(k), s.count > 200 || s.hasPrefix("data:") { out[k] = kept(v, as: Self.picture, "pictures"); continue }
            if OldRedact.isSecret(k) { out[k] = hidden(v); continue }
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
        if let s = v as? String, s.isEmpty || s == OldRedact.mark { return s }; if let a = v as? [Any], a.isEmpty { return v }; if let o = v as? [String: Any], o.isEmpty { return v }
        note("private"); changed = true; return OldRedact.mark
    }
    private mutating func value(_ v: Any, key: String, inTool: Bool) -> Any {
        switch v {
        case let s as String:
            if s.hasPrefix("data:"), s.prefix(200).contains(";base64,") { return kept(s, as: Self.picture, "pictures") }
            // Codex writes what a tool was given as JSON inside a text.
            if key == "arguments", s.hasPrefix("{"), let o = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] {
                let was = changed; changed = false; let n = object(o, inTool: inTool); defer { changed = changed || was }
                if changed, let d = try? JSONSerialization.data(withJSONObject: n, options: [.sortedKeys, .withoutEscapingSlashes]) { return OldRedact.text(String(decoding: d, as: UTF8.self)) }
            }
            let k = key.lowercased(); if k == "id" || k == "uuid" || k.hasSuffix("id") && s.utf8.count <= 128 && !s.contains(" ") { let t = OldRedact.known(s); if t != s { changed = true; note("private") }; return t }
            let t = OldRedact.text(s); if t != s { changed = true; note("private") }; return t
        case let a as [Any]: return a.map { value($0, key: "", inTool: inTool) }
        case let o as [String: Any]:
            let n = object(o, inTool: inTool); guard n.keys.contains(where: { OldRedact.found(in: $0) }) else { return n }
            changed = true; return n.reduce(into: [String: Any]()) { $0[OldRedact.text($1.key)] = $1.value }
        default: return v
        }
    }
}
extension OldRedact {
    private static let starts = try! NSRegularExpression(pattern: #"(?i)^(?:sk-|gh[pousr]_|github_pat_|xox[a-z]-|AIza|AKIA|ASIA|glpat-|ya29\.|[rsp]k_(?:live|test)_|eyJ)\S{8,}"#)
    /// For an id: only what is certainly a key. An id made by a machine looks like one otherwise.
    static func known(_ s: String) -> String { starts.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) == nil ? s : mark }
}

