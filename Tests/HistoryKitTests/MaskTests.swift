import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// What could be a key never gets into the index, and the message around it always does. Every key here is made up.
@Suite struct MaskTests {
    static let long = "Zq7Xw9Kd3Lm5Pv2Rt8Bn4Hs6Jf1GcYy0", commit = "3f2a9c1d7e5b4a6c8d0e1f2a3b4c5d6e7f8a9b0c"
    static let digest = "9b74c9897bac770ffc029102a200c5de3f2a9c1d7e5b4a6c8d0e1f2a3b4c5d6e"
    /// Text with a key in it, and the parts of it that must be gone.
    static let kept: [(String, [String])] = {
        let v = "dummy7Q" + "x9dummy4Z", starts = ["sk-", "sk-ant-", "sk-proj-", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_", "xoxb-", "xoxa-", "xoxp-", "xoxr-", "xoxs-", "xoxe-", "AIza", "AKIA", "ASIA", "glpat-", "ya29.", "rk_live_", "sk_live_", "sk_test_", "pk_live_", "pk_test_", "whsec_", "gsk_", "xai-", "pypi-", "pat_v1_", "github_oauth_", "hf_", "npm_", "dop_v1_", "shpat_", "sbp_", "lin_api_", "SG.", "op_", "AGE-SECRET-KEY-"]
        let names = ["password", "passwd", "passphrase", "passcode", "PASSWORD", "secret", "credential", "credentials", "api_key", "API key", "apikey", "private_key", "public-key", "access key", "secretkey", "client-key", "token", "login", "client_secret", "aws_secret_access_key", "encryption key", "signing_key", "DB_PWD", "auth_token"]
        var out = starts.map { ($0 + v, [v]) }
        for n in names { for s in [": ", "=", " = ", ":\n  ", "\": \"", " => "] { out.append((n + s + v, [v])) } }
        for n in ["password", "passphrase", "secret", "token", "api key", "access token"] { out += [("the \(n) is \(v)", [v]), ("the \(n) was \(v)", [v]), ("\(n) \(v)", [v])] }
        for n in ["api-key", "password", "token", "secret"] { out += [("run --\(n) \(v) now", [v]), ("run --\(n)=\(v)", [v]), ("run -\(n) hunter2", ["hunter2"])] }
        for n in ["bearer", "Bearer", "basic", "ssh-rsa", "ssh-ed25519"] { out.append(("\(n) \(v)", [v])) }
        out += [
            ("Authorization: Bearer \(v) and=\(v)2", [v]), ("Authorization: Basic \(v)", [v]), ("Cookie: a=\(v); b=\(v)2", [v]), ("Set-Cookie: \(v)", [v]),
            ("password: correct horse battery staple", ["correct", "horse", "battery", "staple"]), ("password: correct. Horse battery", ["correct", "Horse", "battery"]), ("**Password:** hunter2", ["hunter2"]), ("**Password**: hunter2", ["hunter2"]), ("`password`: `hunter2`", ["hunter2"]),
            ("password: \"two words\" and more", ["two words"]), ("credentials: admin hunter2", ["admin", "hunter2"]), ("password: hunter2\nIt worked. I signed in with hunter2 twice.", ["hunter2"]),
            ("{\"password\":\"hunter2\",\"n\":1}", ["hunter2"]), ("password: |\n  \(v)\n  second\n\nDone", [v, "second"]), ("the token: here it is \(v)", [v]),
            ("postgres://u:\(v)@host/db", [v]), ("https://\(v)@host/x", [v]), ("postgres://u:a/\(v)@host/db", [v]), ("write to someone@example.com", ["someone"]),
            ("eyJhbGciOi.eyJzdWIiOiJ4.\(v)", [v, "eyJzdWI"]), ("x_eyJhbGciOi.a.\(v)", [v]), ("eyJdummydummydummy", ["dummydummy"]),
            ("-----BEGIN RSA PRIVATE KEY-----\nAb/cd+ef\n\(v)/x\n-----END RSA PRIVATE KEY-----", [v, "Ab/cd"]), ("-----BEGIN OPENSSH PRIVATE KEY-----\nAb/cd+ef\n\(v)/x", [v, "Ab/cd"]), ("-----BEGIN PGP PRIVATE KEY BLOCK-----\\nAb/cd+ef\\n\(v)\"", [v, "Ab/cd"]),
            (long, [long]), ("it is \(long)", [long]), ("\(long)/ab12CD34/\(long)==", [long, "ab12CD34"]), ("\(long)\(long)\nshort+Tail9=", [long, "Tail9"]), ("Ab12/\(long)/x\nCd34/ef56/gh78/ij90/\(long)", [long, "Cd34", "ij90"]),
            (String(repeating: "g", count: 40), ["ggg"]), (commit, [commit]), ("here it is: \(commit)", [commit]), ("the Datadog key \(commit)", [commit]), ("commit your API key \(commit)", [commit]), ("DD_API_KEY=\(commit)", [commit]), ("https://x.example/hook?sig=\(commit)", [commit]), ("0x\(digest)", [digest]), ("private key \(digest)", [digest]), (commit.uppercased(), [commit.uppercased()]),
            ("s\u{200B}k-ant-\(v)", [v]), ("pass\u{AD}word: hunter2", ["hunter2"]), ("ghp_\(v)\0\(v)", [v]), ("pa\u{2060}ssword: hunter2", ["hunter2"]), ("the api key\u{200B}ghp_\(v)", [v]), ("word\u{200B}ghp_dumm\u{200B}\(v)", [v]), ("documentation\u{200B}https://\(v)@host/x", [v]), ("documentation\u{FEFF}postgres://u:\(v)@host/db", [v]), ("x\u{200B}pwd=\(v)", [v]), ("sk-ant-\(v)\n\(v)\(v)", [v])
        ]
        return out
    }()

    @Test func noKeyGetsThrough() {
        for (text, gone) in Self.kept { for (front, back) in [("", ""), ("Orchard map. ", ""), ("Orchard map.\n", "\nThe harbour is ready."), ("Der Schlüssel, 果园: ", "\n\nThe harbour is ready."), (String(repeating: "Some wörds about it, ", count: 300), "\n" + String(repeating: "harbour ", count: 300))] {
            let t = Clean.masked(front + text + back); for g in gone { #expect(!t.contains(g), "\(text.debugDescription) gave \(t.suffix(200).debugDescription)") }
            #expect(t.contains(Clean.mark)); if front.hasPrefix("Orchard") { #expect(t.hasPrefix("Orchard map."), "\(t.prefix(80))") }
            if back.contains("harbour"), !text.contains("-----BEGIN"), !text.hasSuffix("\"") { #expect(t.contains("harbour"), "\(text.debugDescription)") }
        } }
    }
    /// A login word can stand where the value of another one would. What comes after it is looked at all the same, in every order and over the end of a line.
    @Test func aKeyAfterTwoLoginWordsIsGone() {
        // As `whatWasRefusedIsNeverKeptAsItWas` found it by chance.
        #expect(Clean.masked("--basic\u{200B}\nbearer /passwordOther") == "--basic\nbearer [removed]")
        #expect(Clean.masked("Basic\nBearer Orchard/Lamp9") == "Basic\n[removed] [removed]"); #expect(Clean.masked("basic bearer Orchard/Lamp9, then the pond") == "basic bearer [removed], then the pond")
        for a in ["basic", "Basic", "BASIC", "--basic", "bearer", "Bearer", "ssh-rsa", "ssh-ed25519", "Authorization: Basic"] {
            for b in ["bearer", "Bearer", "BEARER", "ssh-rsa", "ssh-ed25519", "x-bearer", "auth/bearer", "basic bearer", "bearer Basic"] {
                for gap in [" ", "  ", "\t", "\n", "\r\n", "\u{200B}\n", "\u{A0}"] { for key in ["dummy7Q" + "x9dummy4Z", "Orchard/Lamp9", "/passwordOther", "Zq7Xw9Kd3f2a"] {
                    for (front, back) in [("", ""), ("Orchard map. ", "\nThe harbour is ready.")] {
                        let s = front + a + gap + b + gap + key + back, t = Clean.masked(s)
                        #expect(!t.contains(key), "\(s.debugDescription) gave \(t.debugDescription)"); #expect(t.hasPrefix(front) && t.hasSuffix(back), "\(t.debugDescription)")
                    }
                } }
            }
        }
        // Words stay words, and "bearer" takes what it took.
        for s in ["The basic settings of the harbour are drawn.", "basic bearer", "a basic, bearer of the lamp", "Basic\nThe bearer is late."] { #expect(Clean.masked(s) == s, "\(Clean.masked(s))") }
        #expect(Clean.masked("the bearer settings of the harbour") == "the bearer [removed] of the harbour"); #expect(Clean.masked("the basic bearer settings of the harbour") == "the basic bearer [removed] of the harbour")
    }
    /// The same with names: "is" after a dash is not the value, and a name can stand where the value of another one would.
    @Test func aKeyAfterTwoNamesIsGone() {
        for key in ["hunter2", "Orchard/Lamp9", "/passwordOther", "dummy7Q" + "x9dummy4Z"] {
            for n in ["password", "passphrase", "token", "secret", "Password", "api-key"] { for w in ["is", "was", "is  "] { for d in ["-", "--"] { for (front, back) in [("", ""), ("Orchard map.\n", "\nThe harbour is ready.")] {
                let t = Clean.masked(front + d + n + " " + w + " " + key + back); #expect(!t.contains(key), "\(t.debugDescription)"); #expect(t.hasPrefix(front + d + n) && t.hasSuffix(back), "\(t.debugDescription)")
            } } } }
            for a in ["token:", "token=", "api key: ", "access_key=", "token => "] { for b in ["password: ", "secret: ", "token = ", "api_key:\n", "\"password\" : ", "passwd=\t"] {
                let t = Clean.masked("Orchard map. " + a + b + key + "\nThe harbour is ready."); #expect(!t.contains(key), "\((a + b + key).debugDescription) gave \(t.debugDescription)"); #expect(t.hasPrefix("Orchard map. ") && t.hasSuffix("\nThe harbour is ready."), "\(t.debugDescription)")
            } }
        }
        #expect(Clean.masked("run --token is") == "run --token [removed]"); #expect(Clean.masked("run --password hunter2 now") == "run --password [removed] now")
    }
    /// What version 3 of the index saved, put right without the chat: nothing shows that a new message would hide, and the lines before and after stay.
    @Test func whatStandsBehindAnOldMarkIsGoneAndTheRestStays() {
        func parts(_ s: String) -> Set<String> { Set(s.unicodeScalars.split { !($0.properties.isAlphabetic || $0.properties.numericType != nil) }.map { String($0).lowercased() }) }
        func check(_ middle: String, _ key: String) {
            let raw = "Harbour first.\n" + middle + "\nnext\n\nLantern last.", saved = Clean.masked(raw, classes: [.all, .once]), new = Clean.masked(raw), now = Clean.maskedAfterMarks(saved)
            #expect(new.contains(key) || !now.contains(key), "\(raw.debugDescription) gives \(now.debugDescription)")
            #expect(parts(raw).subtracting(parts(new)).isDisjoint(with: parts(now)), "\(raw.debugDescription) gives \(now.debugDescription)")
            #expect(now.hasPrefix("Harbour first.\n") && now.hasSuffix("\n\nLantern last."), "\(raw.debugDescription) gives \(now.debugDescription)")
        }
        let first = ["", "Basic ", "bearer ", "ssh-rsa ", "token=", "api key: ", "--token ", "password: ", "say \"token\": \"", "sk-orchardlamp77", "日本 basic\n"]
        let second = ["bearer ", "Bearer ", "basic\n", "ssh-ed25519 ", "secret: ", "password=", "password is ", "api key:\n", "access key is\n", "is ", "-password was "]
        for a in first { for b in second { for key in ["Orchard/Lamp9", "orchardfox", "Zq7Xw9Kd3f2a9c1d"] { for end in ["", " and more", " Orchard/Lamp8 too", "\", \"b\": 1"] { check(a + b + key + end, key) } } } }
        #expect(Clean.maskedAfterMarks("The basic settings were removed.") == "The basic settings were removed.")
        #expect(Clean.maskedAfterMarks("Oak basic bearer CopperFox7") == "Oak basic bearer [removed]")
        // Each mark costs a line, not the time of the whole message.
        let long = String(repeating: "one [removed] two\nthree\n", count: 20_000), clock = ContinuousClock(), began = clock.now
        #expect(Clean.maskedAfterMarks(long).components(separatedBy: "three").count == 20_001)
        #expect(clock.now - began < .seconds(20))
    }
    @Test func longIdentifiersHaveDifferentRulesForTitlesAndSearchText() {
        for s in ["\nbearerbasicOtherpasswordpasswordOtherbasic", "testThatTheWindowOpensOnlyOnceAfterTheUserClicks"] {
            #expect(!Clean.allowed(s))
            #expect(FrozenClean.masked(s) == s)
            #expect(Clean.masked(s) == s)
            let value = s.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(!Clean.masked("password: " + value).contains(value))
            #expect(!Clean.masked(value + "123").contains(value))
        }
    }

    /// Whatever the old rule would have refused is changed, so nothing that was kept out before comes in as it was.
    @Test func whatWasRefusedIsNeverKeptAsItWas() {
        var r = SystemRandomNumberGenerator(); let bits = ["password", "token", "secret", "bearer", "basic", "api key", " ", " ", ":", "=", " is ", "\n", "\"", "'", "**", "-", "--", "_", "/", ".", "@", "a.bc", "://", "Zq7Xw9Kd", "3f2a9c1d", "hunter2", "word", "Other", "eyJ", "sk-", "ghp_", "ssh-rsa", "é", "\u{a0}", "\u{200B}"]
        for _ in 0..<60_000 { let s = (0..<Int.random(in: 1...9, using: &r)).map { _ in bits.randomElement(using: &r)! }.joined()
            // A name with nothing after it but what nobody sees holds no key.
            if !Clean.allowed(s), !Clean.allowed(s.replacingOccurrences(of: "\u{200B}", with: "")), Clean.masked(s) == s, s.range(of: #"(?:basic|token|api key)\s+(?:is\s+)?[^a-zA-Z0-9]*(?!is\s)[a-z-]+(?![A-Za-z0-9])"#, options: .regularExpression) == nil {
                // A whole CamelCase identifier can be searchable while disallowed
                // as a title. Require the original full-text reader to agree too.
                let w = s.trimmingCharacters(in: .whitespacesAndNewlines)
                let identifier = w.utf8.count >= 40 && w.utf8.allSatisfy { (97...122).contains($0 | 32) } && w.utf8.count { (65...90).contains($0) } >= 2
                if !identifier || FrozenClean.masked(s) != s { Issue.record("\(s.debugDescription)"); return }
            }
            if !s.contains("sk-"), !s.contains("ghp_") { continue }
            #expect(Clean.masked(s).range(of: #"(?i)(?<![a-z0-9])(?:sk-|ghp_)[a-z0-9_./+=\-]{8,}"#, options: .regularExpression) == nil, "\(s.debugDescription)")
        }
    }
    @Test func whatIsNoKeyStays() {
        let c = Self.commit, d = Self.digest
        for s in ["Commit \(c) is on the branch.", "Last commit: `\(c)`", "Committed as \(c) and pushed to main.", "Done. `\(c)` is the last commit.", "Commits:\n- \(c) Draw the beds\n- \(c) Add the pond", "| Branch | Commit |\n|---|---|\n| night | \(c) |", "https://github.com/me/park/commit/\(c)", "actions/checkout@\(c)", "HEAD is \(c)", "git show \(c)", "merged \(c) into main", "sha256 \(d)", "SHA-256: \(d)", "The checksum of the file is \(d).", "/blobs/\(d)/data", "提交 \(c) 已经完成", "コミット \(c)",
                  "commit 3f2a9c1", "0199aaaa-0000-7000-8000-000000000001", "/Users/me/Developer/Park/Sources/HistoryKit/Clean.swift:12", "/Volumes/Work SSD/Builds/AgentHelper/night-search", "testThatTheWindowOpensOnlyOnceAfterTheUserClicks", "Use the token bucket algorithm", "token counting works in gpt-5.6", "input_tokens: 120", "The password field is too narrow", "basic settings", "https://example.com/a/b?c=d", "git@github.com:me/park.git", "logo@2x.png".replacingOccurrences(of: ".png", with: ""), "👨‍👩‍👧 می‌خواهم", ""] {
            #expect(Clean.masked(s) == s, "\(Clean.masked(s))")
        }
        #expect(Clean.masked("The token is \(Self.long). The orchard is drawn, see /work/Park/map.md.") == "The token is [removed] The orchard is drawn, see /work/Park/map.md.")
        #expect(Clean.masked("Password: hunter2. Then the orchard was drawn.\nThe pond is next.") == "Password: [removed]\nThe pond is next.")
        #expect(Clean.masked("a\0b") == "a b")
    }
    @Test func longTextsTakeNoTime() {
        for s in [String(repeating: "eyJaaaaaaa_", count: 60_000) + " a@b.cd", String(repeating: "ab://a:", count: 20_000) + " a@b.cd", String(repeating: "-----BEGIN PRIVATE KEY-----", count: 20_000), String(repeating: Self.long + Self.long + "\n", count: 10_000), String(repeating: "commit \(Self.commit) ", count: 5_000), String(repeating: "password: a. B ", count: 10_000), String(repeating: "a b é ", count: 500_000) + "password: hunter2", String(repeating: "/" + Self.long, count: 10_000)] {
            var t = ""; let took = ContinuousClock().measure { t = Clean.masked(s) }; #expect(took < .seconds(6), "\(s.prefix(20)) \(took)"); #expect(!t.contains("hunter2"))
        }
    }
    /// Through the index: found by its other words, never by the key.
    @Test func aMessageWithAKeyIsFound() async throws {
        let f = try Fixture()
        func say(_ id: String, _ t: String) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: ["type": "assistant", "sessionId": "s", "timestamp": "2025-01-01T00:10:00Z", "message": ["id": id, "model": "amber", "stop_reason": "end_turn", "content": [["type": "text", "text": t]]]]), as: UTF8.self) + "\n" }
        try f.write(prompt + say("a", "The lighthouse is drawn. Commit \(Self.commit).") + say("b", "The windmill is signed with \(Self.long).") + say("c", "The jetty: password: hunter2"))
        #expect(await f.index() == 1); for w in ["lighthouse", "windmill", "jetty", Self.commit, String(Self.commit.prefix(8))] { #expect(try await f.find(w).count == 1, "\(w)") }
        for w in [Self.long, "hunter2"] { #expect(try await f.find(w).isEmpty) }
        let all = try await f.context.db.run("SELECT body FROM history_fts").compactMap { $0["body"]?.string }.joined(separator: "\n"); #expect(!all.contains(Self.long) && !all.contains("hunter2") && all.contains(Clean.mark))
        #expect(try await f.find("windmill").first?.snippet.contains("[removed]") == true)
    }
}
