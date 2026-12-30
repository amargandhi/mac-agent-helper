import Foundation

/// Made-up text and lines that are awkward on purpose. The same seed gives the same ones.
struct Nasty: RandomNumberGenerator {
    var x: UInt64, isCalm = false           // calm: mostly nothing to remove, as in most real lines
    init(_ s: UInt64) { x = s &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> UInt64 { x ^= x << 13; x ^= x >> 7; x ^= x << 17; return x &* 0x2545F4914F6CDD1D }
    mutating func one<T>(_ a: [T]) -> T { a[Int(next() >> 33) % a.count] }
    mutating func chance(_ n: Int) -> Bool { Int(next() >> 33) % n == 0 }

    static let names = ["password", "Passwd", "passphrase", "PASSCODE", "pass", "secret", "client_secret", "client-secret", "credential", "credentials", "credentialss", "api_key", "api-key", "apikey", "API KEY", "private key", "access-key", "secret key", "secret_key", "encryption_key", "signing key", "monkey", "key", "token", "tokens", "access_token", "auth-token", "id token", "xtoken", "pwd", "_pwd", "cpwd", "psk", "authorization", "Proxy-Authorization", "cookie", "Set-Cookie", "bearer", "Bearer", "basic", "BASIC", "digest", "pa\u{DF}word", "to\u{212A}en", "\u{17F}ecret", "pa\u{17F}\u{17F}word", "\u{FB06}oken", "--token", "-token", "--password", "-secret", "--api-key", "x--token", "a-token", "is", "was"]
    static let joins = [":", "=", "=>", " : ", ": ", " = ", "==", "::", " is ", " was ", "  is  ", " is", "is ", "\": \"", "' => '", "\\\": \\\"", " ", "  ", "     ", "\n", ":\n", ":\n\n", ":\n\n\n\n", "\t", "\u{A0}", ":\u{A0}", "\u{2028}", "\u{0B}", "\u{85}", "", "-", "_", ":`", ":\"\"\"\"", ":\"\"\"\"\"", "\"\"\"\"\"=", ">", ",", ";", ")", "://", ":[", "=\"'", "!"]
    static let values = ["abcd", "abc", "a", "12345678", "[removed]", "[Removed]x", "[removed", "abcdefgh", "abc def", "caf\u{E9}", "\u{E9}\u{E9}\u{E9}\u{E9}", "x\u{2019}yz", "\u{1F600}\u{1F600}", "hunter2!", "ab,cd", "a>bcde", "0", "", "true", "$TOKEN", "{x}", "e\u{301}abc", "\u{200D}", "\r\n", "\r"]
    static let shapes = ["sk-dummydummy12", "sk-short", "task-management", "Xsk-dummydummy", "ghp_dummyDUMMY1234", "ghz_abcdefgh", "github_pat_abcdefgh", "xoxb-12345678", "xoxb12345678", "AIzaabcdefgh", "akiaABCDEFGH", "glpat-abcdefgh", "ya29.abcdefgh", "rk_live_abcdefgh", "sk_test_abcdefgh", "pk_live_abc", "whsec_abcdefgh", "gsk_abcdefgh", "xai-abcdefgh", "pypi-abcdefgh", "hf_abcdefgh", "npm_abcdefgh", "dop_v1_abcdefgh", "shpat_abcdefgh", "sbp_abcdefgh", "lin_api_abcdefgh", "SG.abcdefgh", "op_abcdefgh", "stop_abcdefgh", "AGE-SECRET-KEY-abcdefgh", "eyJabcde", "eyjabcde", "eyJabcde.fghij.klm", "HEYeyJab_-cd",
        "Aa1Aa1Aa1Aa1Aa1Aa1Aa1Aa1Aa1Aa1Aa1", "aa1aa1aa1aa1aa1aa1aa1aa1aa1aa1aa1a", "Aa1Aa1Aa1Aa1Aa1Aa1Aa1Aa1Aa1Aa1", "+Aa1Aa1Aa1Aa1Aa1Aa1Aa1Aa1Aa1Aa1Aa1", "Aa1Aa1Aa1Aa1Aa1Aa1Aa1Aa1Aa1Aa1Aa1/", "-----BEGIN PRIVATE KEY-----\nabc\n-----END PRIVATE KEY-----", "-----begin x", "----", "http://localhost:8080/x", "https://bob:hunter22@example.com", "ftp://a:b", "my-token://ab:cdefg", "x://a:bcdefg", "1a://b:cdefg", "http://a,b;c:defgh", "abcdefghijklmnopq://a:bcdefg", "_http://a:bcdefg", "http://[::1]:8080", "a+b-c.d://e:fghij"]
    static let plain = ["the", "a", "build", "then", "limit", "42", "3.14", "\u{2014}", "file.swift", "let x", "\n", "\n\n", "    ", ".", ",", "\"", "'", "\\", "/", "_", "-", "ordinary words that go on for a while", "\u{4F60}\u{597D}", "e", "s", "k", "t"]

    mutating func text() -> String {
        if isCalm, !chance(12) { return (0..<Int(next() >> 33) % 12).map { _ in one(["the token bucket", "a build", "caf\u{E9}", "keys", "line\nline", "\u{2014}", "https://example.com/a", "file.swift", "42", "secret garden", "\t"]) }.joined(separator: " ") }
        var s = ""; if chance(12) { s = String(repeating: one(["word ", "x", "aB3", "wo\u{308}rd ", "= ", "https "]), count: Int(next() >> 40) % 260) }
        for _ in 0..<(1 + Int(next() >> 33) % 9) {
            switch Int(next() >> 33) % 6 { case 0, 1: s += one(Self.names) + one(Self.joins) + one(Self.values); case 2: s += one(Self.shapes); case 3: s += one(Self.names) + one(Self.joins); case 4: s += one(Self.values); default: s += one(Self.plain) }
            if !chance(3) { s += one([" ", " ", "\n", ", ", ""]) }
        }
        if chance(15) { s.insert(contentsOf: one(["\u{200B}", "\u{FEFF}", "\u{AD}", "\u{2060}"]), at: s.index(s.startIndex, offsetBy: Int(next() >> 40) % (s.count + 1))) }
        if chance(25) { s += String(repeating: "filler text here ", count: 45) + one(Self.names) + ": abcdef" }
        return s
    }

    // MARK: Lines
    static let fields = ["content", "output", "result", "stdout", "stderr", "data", "tools", "error", "message", "file", "attachment", "toolUseResult", "aggregated_output", "signature", "encrypted_content", "image_url", "url", "text", "text", "text", "input", "name", "id", "uuid", "tool_use_id", "sessionId", "payload", "source", "env", "password", "accessToken", "input_tokens", "mcpServers", "command", "arguments", "cwd", "project", "timestamp", "created_at", "isSidechain", "role", "ghp_dummyDUMMY1234", "token: abcdefgh", "typ\u{E9}", "x", "rootConversationId", "parent_thread_id", "media_type"]
    static let types = ["user", "assistant", "tool_result", "web_search_tool_result", "function_call_output", "exec_command_end", "image", "input_image", "base64", "document", "text", "input_text", "output_text", "thinking", "redacted_thinking", "tool_use", "message", "session_meta", "response_item", "event_msg", "USER_INPUT", "PLANNER_RESPONSE", "RUN_COMMAND", ""]
    mutating func string(_ s: String) -> String {
        var o = "\""
        for u in s.unicodeScalars {
            switch u { case "\"": o += "\\\""; case "\\": o += "\\\\"; case "\n": o += "\\n"; case "\r": o += "\\r"; case "\t": o += chance(4) ? "\\u0009" : "\\t"
            case _ where u.value < 32 || chance(isCalm ? 4000 : 60) && u.value < 0xFFFF: o += "\\u" + String(format: chance(2) ? "%04x" : "%04X", u.value)
            case "/" where chance(3): o += "\\/"
            case _ where u.value > 0xFFFF && chance(3): for w in String(u).utf16 { o += "\\u" + String(format: "%04x", w) }
            default: o.unicodeScalars.append(u) }
        }
        return o + "\""
    }
    mutating func value(_ depth: Int, _ key: String = "") -> String {
        let r = Int(next() >> 33) % 20; if isCalm, depth < 3, r == 13 { return "7" }
        if key == "type" { return chance(20) ? value(1) : string(one(Self.types)) }
        if ["timestamp", "created_at"].contains(key), !chance(8) { if isCalm, !chance(5) { return string("2026-12-20T10:0\(next() % 10):0\(next() % 10).\(100 + next() % 900)Z") }; return string(one(["2026-12-20T10:00:0\(next() % 10).\(100 + next() % 900)Z", "2026-12-20T1\(next() % 10):00:00Z", "2026-02-30T10:00:00.000Z", "2026-12-21T10:00:00.000+01:00", "2026-13-01T10:00:00.000Z", "soon"])) }
        // What a tool was given is a line of JSON inside a text.
        if key == "arguments", chance(2) { return string(chance(8) ? String(object(1).dropLast()) : object(1)) }
        if key == "isSidechain" { return one(["true", "false", "false"]) }; if key == "role" { return one(["\"user\"", "\"assistant\"", "\"developer\""]) }
        if depth > 0, r < 6 { return object(depth - 1) }
        if depth > 0, r < 9 { return "[" + (0..<Int(next() >> 33) % 4).map { _ in value(depth - 1) }.joined(separator: one([",", ", "])) + "]" }
        switch r {
        case 9: return one(["0", "1", "-5", "120", "3.5", "0.10", "1e5", "-0", "1766700000", "99.12345678901234", "12345678901234567890", "1E400", "true", "false"])
        case 10: return "null"; case 11: return "\"\""
        case 12: return string(one(["[tool output left out]", "[picture left out]", "[left out]", "[removed]", "-"]))
        case 13: return string("data:image/png;base64," + String(repeating: "iVBORw0KGgo", count: Int(next() >> 40) % 40)); case 14: return string(String(repeating: one(["iVBORw0KGgo", "line of output\n", "na\u{EF}ve ", "data:"]), count: Int(next() >> 40) % 60))
        case 15: return string(one(["{}", "[]", "", "data:", "data:x", "sk-dummydummy", "eyJabcdefghijkl", "0199aaaa-0000-7000-8000-000000000001"])); default: return string(text())
        }
    }
    mutating func object(_ depth: Int) -> String {
        var keys = (0..<Int(next() >> 33) % 6).map { _ in one(Self.fields) }; if !chance(4) { keys.insert("type", at: Int(next() >> 33) % (keys.count + 1)) }; if chance(30), let k = keys.first { keys.append(k) }
        if isCalm { if depth == 4 { keys = keys.filter { $0 != "timestamp" && $0 != "type" } + ["type", "timestamp"]; keys.removeAll { ["typ\u{E9}", "created_at"].contains($0) && !chance(9) }; if chance(2) { keys.reverse() } } else { keys = keys.filter { !["typ\u{E9}", "env", "password", "accessToken", "mcpServers", "ghp_dummyDUMMY1234", "token: abcdefgh"].contains($0) } } }
        let gap = chance(5) ? " " : ""; return "{" + gap + keys.map { string($0) + gap + ":" + gap + value(depth, $0) }.joined(separator: "," + gap) + gap + "}"
    }
    mutating func line() -> Data {
        var d = Data(object(4).utf8)
        if chance(isCalm ? 40 : 12), !d.isEmpty { switch Int(next() >> 33) % 5 { case 0: d.remove(at: Int(next() >> 33) % d.count); case 1: d.insert(one([0, 1, 10, 34, 92, 44, 0xFF, 0xC3, 123, 125, 48]), at: Int(next() >> 33) % d.count); case 2: d.append(contentsOf: one(["x", " ", "\r", "}", "{}"]).utf8); case 3: d = Data(d.prefix(Int(next() >> 33) % d.count)); default: d.insert(contentsOf: one(["\u{FEFF}", " ", "\t", "[1]"]).utf8, at: 0) } }
        return d
    }
}
