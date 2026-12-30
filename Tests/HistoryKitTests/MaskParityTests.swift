import Foundation
import Testing
@testable import HistoryKit

/// The fast masking against the frozen one of 30eda116. Every text here is made up.
/// The long comparison and the speed run only with AGENTHELPER_BENCH=1, in release.
@Suite(.serialized) struct MaskParityTests {
    static let bench = ProcessInfo.processInfo.environment["AGENTHELPER_BENCH"] == "1"

    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9e3779b97f4a7c15; var z = state
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9; z = (z ^ (z >> 27)) &* 0x94d049bb133111eb; return z ^ (z >> 31)
        }
    }

    enum Speed {
        static let words = "the orchard map shows where each bed was drawn, and the pond (north side) is next to `Sources/Park/Beds.swift`; run the check again. Then it said: \"all 12 beds pass\" - see step-by-step notes, or x_y = 3 in the list.\n"
        static func plain(_ n: Int) -> String { String(String(repeating: words, count: n / words.utf8.count + 1).prefix(n)) }
        static func hex(_ d: inout Dice) -> String { String((0..<40).map { _ in "0123456789abcdef".randomElement(using: &d)! }) }
        static func made(_ d: inout Dice) -> String { "Kq7" + String((0..<17).map { _ in "abcdefghkmnpqrstuvwxyzABCDEFGHKLMNPQRSTUVWXYZ23456789".randomElement(using: &d)! }) + "4z" }
        static func every(_ n: Int, _ total: Int, _ piece: (inout Dice) -> String) -> String {
            var d = Dice(state: 7), s = ""; while s.utf8.count < total { s += plain(n / 2) + piece(&d) + plain(n / 2) }; return s
        }
        static let texts: [(name: String, text: String)] = [
            ("one token = in 2 KB", every(2000, 2000) { " token = \(made(&$0)) " }), ("one token = in 8 KB", every(8000, 8000) { " token = \(made(&$0)) " }),
            ("one token = in 20 KB", every(20000, 20000) { " token = \(made(&$0)) " }), ("200 KB, token = every 2 KB", every(2000, 200_000) { " token = \(made(&$0)) " }),
            ("200 KB, commit hash every 2 KB", every(2000, 200_000) { " commit \(hex(&$0)) " }), ("400 KB, 800 keys", every(500, 400_000) { " token = \(made(&$0)) " }),
            ("one token = in 3.4 KB", every(3400, 3400) { " token = \(made(&$0)) " }), ("clean 2 KB", plain(2000)), ("clean 20 KB", plain(20000)), ("clean 200 KB", plain(200_000)),
        ]
        static let chinese = "早上我沿着河边的小路去买菜，桥下有几只鸭子在游泳。回家时，邻居问我：“明天还去吗？”"
        static let japanese = "朝の電車を降りると、駅前のパン屋からいい匂いがした。焼きたてのパンを二つ買って、公園のベンチで食べた。"
        static let languages: [(name: String, text: String)] = [
            ("Chinese", chinese), ("Japanese", japanese),
            ("German", "Auf der anderen Straßenseite steht ein großes weißes Haus. Im Sommer sitzen wir draußen und hören den Vögeln zu. "),
            ("Persian", "هر روز صبح از کوچه‌های قدیمی می‌گذرم و برای بچه‌ها نان تازه می‌خرم. گاهی هم کنار رودخانه کمی قدم می‌زنم. ")
        ].flatMap { name, sentence in
            let half = String(repeating: sentence, count: Int((10_000.0 / Double(sentence.utf8.count)).rounded()))
            var d = Dice(state: 7)
            return [("clean \(name) 20 KB", half + half), ("one token = in \(name) 20 KB", half + " token = \(made(&d)) " + half)]
        }
        static func time(_ body: () -> Void) -> Double {
            let a = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID); body(); return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - a) / 1e9
        }
    }

    /// New and frozen code in turns in one process, processor time of this thread, the best of five.
    @Test(.enabled(if: bench)) func speed() {
        for (name, text) in Speed.texts + Speed.languages {
            let n = text.utf8.count, turns = max(1, 40_000 / n), more = name.hasPrefix("clean") ? 20 : 1; var fast = Double.infinity, old = Double.infinity, kept = 0
            for _ in 0..<5 {
                old = min(old, Speed.time { for _ in 0..<(turns * more) { kept &+= FrozenClean.masked(text).utf8.count } } / Double(turns * more))
                fast = min(fast, Speed.time { for _ in 0..<(turns * 20) { kept &+= Clean.masked(text).utf8.count } } / Double(turns * 20))
            }
            #expect(kept != 0); #expect(Array(Clean.masked(text).utf8) == Array(FrozenClean.masked(text).utf8), "\(name)")
            print("MASK \(name): \(n) bytes, frozen \((Double(n) / old / 1e4).rounded() / 100) MB/s, new \((Double(n) / fast / 1e4).rounded() / 100) MB/s, ratio \((old / fast * 10).rounded() / 10), one text \((fast * 1e7).rounded() / 1e4) ms")
        }
    }
}

extension MaskParityTests {
    private static let keys = ["sk-", "sk-ant-", "sk-proj-", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_", "AIza", "AKIA", "ASIA", "glpat-", "ya29.", "rk_live_", "rk_test_", "sk_live_", "sk_test_", "pk_live_", "pk_test_", "whsec_", "gsk_", "xai-", "pypi-", "pat_v1_", "github_oauth_", "hf_", "npm_", "dop_v1_", "shpat_", "sbp_", "lin_api_", "SG.", "op_", "AGE-SECRET-KEY-"] + "abcdefghijklmnopqrstuvwxyz".map { "xox\($0)-" }
    private static let names = ["password", "passwd", "passphrase", "passcode", "pwd", "psk", "secret", "authorization", "credential", "credentials", "cookie", "token", "login", "client_secret", "aws_secret_access_key"] +
        ["api", "private", "public", "access", "secret", "client", "encryption", "signing"].flatMap { p in ["", "_", "-", " "].map { p + $0 + "key" } }
    private static let spoken = ["password", "passphrase", "passcode", "passwd", "api key", "api_key", "api-key", "access token", "secret", "token"]
    private static let options = ["api-key", "password", "passphrase", "token", "secret"].flatMap { ["-" + $0, "--" + $0] }
    private static let auth = ["bearer", "basic", "ssh-rsa", "ssh-ed25519"]
    private static let telling = ["commit", "sha", "shasum", "hash", "git", "rev", "revision", "merge", "head", "branch", "main", "tag", "rebase", "cherry", "digest", "checksum", "md5", "tree", "blob", "object", "parent", "push", "pushe", "compare", "checkout", "提交", "哈希", "コミット", "ハッシュ", "key", "token", "secret", "passw", "passphrase", "pwd", "psk", "credential", "auth", "bearer", "cookie", "login", "api", "session", "seed", "mnemonic", "private", "licence", "license", "webhook", "signature", "密", "令牌", "パスワード", "トークン", "鍵"]
    private static let hidden = ([0, 0xad, 0xfeff] + Array(0x200b...0x200f) + Array(0x2060...0x2064)).map { String(UnicodeScalar($0)!) }
    private static let spaces = ["\u{b}", "\u{c}", "\u{1c}", "\u{1d}", "\u{1f}", "\r", "\u{85}", "\u{a0}", "\u{1680}", "\u{2003}", "\u{2009}", "\u{2028}", "\u{202f}", "\u{205f}", "\u{3000}"]
    private static let folds = ["ſ", "K", "ß", "ẞ", "ﬅ", "ﬆ", "İ", "ı", "\u{37e}", "\u{1fef}", "ﬀ", "ﬁ", "ﬂ", "ﬃ", "ﬄ", "ŉ", "ǰ", "ẖ", "Å"]
    private static let v = "aXaX1aXa", hash = MaskTests.commit
    private static let literals = keys + names + spoken + options + auth + telling + ["eyJ", "-----BEGIN", "-----END", "https://", "a@b.cd", "is", "was", "pass", "word", "cred", "ential", "ssh-", "rsa"]
    private static let borders = ["", ".", "_", "9", "a", "é", "中", "\u{301}", "\u{10400}", "\u{1d11e}"]

    @discardableResult private static func same(_ s: String, seed: UInt64 = 0, index: Int = 0, counts: inout MaskCounts, report: () -> Bool = { true }) -> Bool {
        // The frozen rules do not know what comes after two login words or names. `aKeyAfterTwo…` in MaskTests looks at that, and `onlyTwoLoginWordsMakeADifference` at the rest.
        let new = Clean.masked(s, classes: [.all, .once], counts: &counts), old = FrozenClean.masked(s)
        guard Array(new.utf8) != Array(old.utf8) else { return true }
        guard report() else { return false }
        Issue.record("seed \(seed) index \(index) \(s.debugDescription) gave \(new.debugDescription), frozen \(old.debugDescription)")
        return false
    }
    private static func same(_ s: String) { var counts = MaskCounts(); same(s, counts: &counts) }

    @Test func fixed() {
        let v = Self.v, h = Self.hash, d = MaskTests.digest
        let kept = ["Commit \(h) is on the branch.", "Last commit: `\(h)`", "Committed as \(h) and pushed to main.", "Done. `\(h)` is the last commit.", "Commits:\n- \(h) Draw the beds\n- \(h) Add the pond", "| Branch | Commit |\n|---|---|\n| night | \(h) |", "https://github.com/me/park/commit/\(h)", "actions/checkout@\(h)", "HEAD is \(h)", "git show \(h)", "merged \(h) into main", "sha256 \(d)", "SHA-256: \(d)", "The checksum of the file is \(d).", "/blobs/\(d)/data", "提交 \(h) 已经完成", "コミット \(h)", "commit 3f2a9c1", "0199aaaa-0000-7000-0000-000000000001", "/Users/me/Developer/Park/Sources/HistoryKit/Clean.swift:12", "/Volumes/Work SSD/Builds/AgentHelper/night-search", "testThatTheWindowOpensOnlyOnceAfterTheUserClicks", "Use the token bucket algorithm", "token counting works in gpt-5.6", "input_tokens: 120", "The password field is too narrow", "basic settings", "https://example.com/a/b?c=d", "git@github.com:me/park.git", "logo@2x", "می‌خواهم", ""]
        for text in MaskTests.kept.map(\.0) + kept {
            for (a,b) in [("", ""), ("Orchard map. ", ""), ("é中\r\n", "\nThe harbour is ready."), ("\u{10400}", "\u{1d11e}"), ("x\u{200b}", "\u{301}")] { Self.same(a + text + b) }
        }
        for s in ["a\0b", "password: \(v)\n\(v)\u{301} / \(v) / \(v)1aXa", "password='aXaX'\npassword='\(v)'\n\(v) aXaX", "password='aaaa'\nxaaaaaaa aaaa", "password='a\r\nbc'\na\r\nbc", "password='abcdef\ng'\nabcdef\ng", "password='ab-ab'\nab-ab-ab ab-ab-ab-ab", "password='a;b`c'\na\u{37e}b\u{1fef}c", "password='abcdK'\nabcdK", "password=café\ncafe\u{301}", "password: \(v)\n\u{301}\(v)\u{301} \u{10400}\(v)\u{10400}",
                  "x_eyjabcde.eyJabcde..eyJabcdef", "xy\u{200c}eyJabcde.b.c", "ab+c-d.ef://x:y/a@z", "git@a.bc@b.de", "ab\u{ad}c@b.cd", "x\u{ad}\(h)", "credentialogin \(h)", "digestree \(h)", "\(h) credentialogin", "authorship \(h)", "commit \(h) \(MaskTests.long) token=word", "password: hello token=\(v)\n\(v)", "-----BEGIN\u{301} \(v) -----END-----", "-----BEGIN A\n-----BEGIN B\n-----END-----\n-----END-----", "paßword=x", "paẞphrase=x", "acceß key=x", "ßh-rsa \(v)", "seßion \(h)", "sk_teﬅ_\(v)", "digeﬆ \(h)"] { Self.same(s) }
        for n in 2...4 { Self.same("sk-" + Array(repeating: v + v, count: n).joined(separator: "\r\n        ") + "\r\nDone") }
        for n in [31, 32, 33, 63, 64, 65, 127, 128, 199, 200, 255, 256, 299, 300, 301, 399, 400, 401, 20001] {
            let fill = String(repeating: "a", count: n)
            for s in ["sk-\(fill)\n\(v)\(v)", "ab://\(fill)@z", "x@\(fill).cd", "eyJ\(fill).a.b", "-----BEGIN PRIVATE KEY-----\n\(fill)", "-----BEGIN X\n\(fill)\n-----END X-----\nmore", "commit " + String(repeating: " ", count: n) + h, "commit\n| \(fill) | \(h)", "token=\(v) " + Speed.plain(n) + v] { Self.same(s) }
        }
        for gap in Self.spaces {
            for n in [1, 16, 17, 70] {
                let g = String(repeating: gap, count: n)
                for s in ["token\(g)=\(g)\(v)", "token\(g)is\(g)\(v)", "bearer\(g)\(v)", "access token\(g)was\(g)\(v)"] { Self.same(s + "\0") }
            }
        }
        Self.same(String(repeating: "می‌خواهم ", count: 200))
        Self.same("password=abcd\nabcdK")
        Self.same("password='abcd;ef'\nabcd\u{37e}ef")
        Self.same("password='abcd`ef'\nabcd\u{1fef}ef")
        // Foundation's search takes these spaces for the same one, but only for some kinds of string.
        for (a, b) in [("\u{205f}", "\u{1680}"), ("\u{1680}", "\u{205f}"), ("\u{202f}", "\u{205f}")] { Self.same("xoxl-\(d)\(a)\"secret is \(d)\(b)   ") }
        // A stack error ends the frozen enumeration, including any later tickets.
        Self.same(String(repeating: "eyJaaaaaaa_", count: 60_000) + " eyJabcde a@b.cd")
        Self.same(String(repeating: "a7", count: 300_000) + " " + MaskTests.long)
        Self.same("bearer" + String(repeating: " ", count: 600_000) + " x bearer " + v)
        Self.same("token" + String(repeating: " ", count: 600_000) + " x password is " + v)
    }

    @Test(arguments: [Speed.chinese, Speed.japanese], [300, 3000, 30_000])
    func unbroken(_ sentence: String, _ n: Int) {
        let half = String(String(repeating: sentence, count: n / sentence.count + 1).prefix(n / 2))
        for key in [Self.v, "ab3Cd", "ab3Cd\u{308}", "\u{600}ab3Cd"] {
            Self.same("token = \(Self.v) " + half + key + half.dropFirst(key.count))
        }
    }

    @Test func spellings() {
        let v = Self.v
        for word in Self.literals {
            let mixed = word.enumerated().map { $0.offset.isMultiple(of: 2) ? $0.element.uppercased() : $0.element.lowercased() }.joined()
            let tail = Self.keys.contains(word) ? v : word == "eyJ" ? v + ".a.b" : word == "https://" ? "a:b@host" : " = " + v
            for name in [word.lowercased(), word.uppercased(), mixed] {
                var pieces = [name + tail]
                if Self.names.contains(word) {
                    pieces += [":", "=", "=>", "\" : ", "'=", "`=", "**: ", "_=", "\\=", ")=", "]= ", "****=", "*****="].map { name + $0 + v }
                }
                if Self.spoken.contains(word) || Self.auth.contains(word) || Self.options.contains(word) {
                    pieces += [" ", " is ", " was ", "\t", "\r\n"].map { name + $0 + v }
                }
                if Self.telling.contains(word) { pieces += [name + " " + Self.hash, Self.hash + " " + name] }
                for b in Self.borders { Self.same(b + pieces.joined(separator: b + "\n\n" + b) + b) }
            }
            for hidden in Self.hidden {
                let after = Self.telling.contains(word) ? " " + Self.hash : tail
                Self.same("x" + hidden + word + tail)
                for i in 0...word.count { Self.same(word.prefix(i) + hidden + word.dropFirst(i) + after) }
            }
            for fold in Self.folds {
                let m = word.count / 2
                Self.same(fold + word + tail + "\n" + word + fold + tail + "\n" + word.prefix(m) + fold + word.dropFirst(m) + tail + "\n" + Self.hash)
            }
        }
    }

    @Test func alignment() {
        let v = Self.v
        let samples = Self.keys.map { $0 + v } + Self.names.map { $0 + "=" + v } + (Self.auth + Self.options + Self.spoken).map { $0 + " " + v } +
            ["-----BEGIN X\n\(v)\n-----END-----", "x_eyj\(v).a.b", "eyJ\(v)", "ab://u:p@x", "a@b.cd", MaskTests.long, "commit " + Self.hash, "password=\(v)\n\(v)"]
        for start in ["", "é", "中"] {
            for n in 0...40 {
                let front = start + String(repeating: " ", count: n)
                for s in samples { Self.same(front + s + " .") }
            }
        }
    }

    @Test func eachClassMatters() {
        let v = Self.v
        let cases: [(MaskScan.Classes, String)] = [
            (.keys, "sk-" + v), (.blocks, "-----BEGIN X-----\n" + v), (.tickets, "eyJ" + v),
            (.auth, "Bearer " + v), (.urls, "ab://a:b@host"), (.mails, "a@b.cd"),
            (.given, "token=" + v), (.said, "password is " + v), (.runs, MaskTests.long),
            (.repeats, "password=abcd\nabcd"), (.telling, "commit " + Self.hash)
        ]
        for (rule, text) in cases {
            Self.same(text)
            let changed = Clean.masked(text, classes: .all.subtracting(rule))
            #expect(Array(changed.utf8) != Array(FrozenClean.masked(text).utf8), "\(rule) \(text)")
        }
        #expect(cases.reduce(MaskScan.Classes()) { $0.union($1.0) } == .all)
    }

    @Test func work() {
        for (name, text) in Speed.texts {
            var c = MaskCounts()
            _ = Clean.masked(text, counts: &c)
            #expect(c.bytes == text.utf8.count)
            #expect(c.fallbacks == 0 && c.repeatPasses <= 1, "\(name) \(c)")
            if name.hasPrefix("one "), c.bytes >= 8000 {
                #expect(c.calls > 0)
                for units in c.units.values { #expect(units * 10 <= c.bytes, "\(name) \(c)") }
            }
        }
        for piece in ["sk-" + Self.v, "Bearer " + Self.v, "a@b.cd", "ab://a:b@host", "eyJ" + Self.v, "password is " + Self.v, "commit " + Self.hash] {
            var c = MaskCounts()
            let text = Speed.plain(4096) + " " + piece + " " + Speed.plain(4096)
            Self.same(text, counts: &c)
            for units in c.units.values { #expect(units * 10 <= c.bytes) }
        }
        var counts = MaskCounts()
        Self.same("Auf der Straße steht ein großes weißes Haus. token = " + Self.v, counts: &counts)
        #expect(counts.fallbacks == 0)
        _ = Clean.masked(String(repeating: "می‌خواهم ", count: 4000) + "token=" + Self.v, counts: &counts)
        #expect(counts.calls <= 2)
    }

    private static let separators = ["\r\n", "\n", "\n\n", "\t", " ", " ", " is ", " was ", "=", " = ", "=>", ":", ": ", "*", "**", "`", "\\", "'", "\"", "\"]", "-", "--", "/", "_", "@", ".", "+", "://", ".a.b", "x:y@host", "a@b.cd", "(", "]", "|"]
    private static let scripts = ["é", "中", "\u{301}", "\u{10400}", "می‌خواهم", "Δ", "\u{1d11e}", "हिन्दी",
                                  "\u{180e}", "\u{308}", "\u{fe0f}", "👨‍👩‍👧‍👦", "ａ", "：", "＝", "\u{10ffff}", "\u{fffd}"]
    private static let values = [v, "W3Example5", "counting", "settings", "abcdef", "word", "123", "'a b c d'", "\"a\r\nbc\""] +
        [31, 32, 33, 40, 64].map { String(MaskTests.digest.prefix($0)) }
    private static func text(_ seed: UInt64, long: Bool) -> String {
        var d = Dice(state: seed)
        func n(_ size: Int) -> Int { Int(d.next() % UInt64(size)) }
        func pick(_ a: [String]) -> String { a[n(a.count)] }
        let limit = long ? 2048 + n(18433) : 1 + n(200)
        let rich = !long || n(10) == 0, dense = !long || n(5) == 0
        var s = "", used: [String] = []
        while s.utf8.count < limit {
            let value = used.isEmpty || n(3) != 0 ? pick(values) : pick(used)
            let piece: String
            switch n(24) {
            case 0...2: piece = pick(literals)
            case 3: let w = pick(literals); piece = String(w.dropLast()) + pick(separators)
            case 4...6: piece = pick(separators)
            case 7: piece = pick(hidden)
            case 8: piece = rich ? pick(folds) : pick(spaces)
            case 9: piece = pick(scripts)
            case 10: piece = pick(spaces)
            case 11: piece = pick(telling) + " " + pick([hash, value])
            case 12: piece = pick(keys) + value; used.append(value)
            case 13: piece = pick(auth + options) + " " + value; used.append(value)
            case 14: piece = pick(spoken) + pick([" is ", " was ", " "]) + value; used.append(value)
            case 15...17: piece = pick(names) + pick(["=", ":", " => ", "\" : ", pick(separators)]) + value; used.append(value)
            case 18: piece = pick(["eyJ", "X_eyj", "-----BEGIN ", "-----END ", "https://", "@b.cd"]) + value
            case 19: let w = pick(literals), j = n(w.count); piece = String(w.prefix(j)) + pick(hidden) + String(w.dropFirst(j))
            case 20: piece = "\n" + (used.isEmpty ? value : pick(used)) + " "
            case 21 where long: piece = Speed.plain(100 + n(400))
            default: piece = value; used.append(value)
            }
            let part = n(7) == 0 ? piece.uppercased() : piece
            if s.utf8.count + part.utf8.count > limit { s += String(repeating: " ", count: limit - s.utf8.count); break }
            s += part
            if !dense, n(4) == 0 { s += Speed.plain(min(limit - s.utf8.count, 100 + n(1500))) }
        }
        return s
    }

    /// The helper masks as the frozen rules do, and beyond them only where a login word or a name is the value of another one. The same texts at every run.
    @Test func onlyTwoLoginWordsMakeADifference() throws {
        let word = "(?:ssh-rsa|ssh-ed25519|bearer|basic)", two = try NSRegularExpression(pattern: "(?i)\(word)\\s+[a-z0-9.+/_=~-]*\(word)\\s+[a-z0-9.+/_=~-]{6}")
        let dash = try NSRegularExpression(pattern: "(?i)-(?:api-key|password|passphrase|token|secret)[= ]\\s{0,16}(?:is|was)\\s"); var changed = 0
        for i in 0..<12_000 {
            var s = Self.text(0x2912_2026_0000_0000 &+ UInt64(i), long: false); if i % 3 == 0 { s += " " + Self.auth[i / 3 % 4] + " " + Self.auth[i / 12 % 4] + " " + Self.v }
            let new = Clean.masked(s), old = Clean.masked(s, classes: [.all, .once]); guard new != old else { continue }
            changed += 1; let plain = String(String.UnicodeScalarView(s.unicodeScalars.filter { !FrozenMask.isHidden($0) }))
            #expect([s, plain].contains { t in let all = NSRange(t.startIndex..., in: t); return two.firstMatch(in: t, range: all) != nil || dash.firstMatch(in: t, range: all) != nil || FrozenMask.given.numberOfMatches(in: t, range: all) > 1 }, "\(i) \(s.debugDescription) gave \(new.debugDescription), before \(old.debugDescription)")
        }
        #expect(changed > 500)
    }

    private final class Results: @unchecked Sendable {
        let lock = NSLock()
        var texts = 0, bytes = 0, mismatches = 0, fallbacks = 0
        func report() -> Bool {
            lock.withLock {
                guard mismatches < 20 else { return false }
                mismatches += 1; return true
            }
        }
        func add(_ c: MaskCounts) -> Bool {
            lock.withLock {
                texts += 1; bytes += c.bytes; fallbacks += c.fallbacks
                return mismatches < 20
            }
        }
    }
    @Test func generated() throws {
        let env = ProcessInfo.processInfo.environment
        // Zero-based parts, with the seed tied to the global index, independent of scheduling.
        let part = Self.bench ? Int(env["MASK_PART"] ?? "0") ?? -1 : 0
        let parts = Self.bench ? Int(env["MASK_PARTS"] ?? "1") ?? 0 : 1
        try #require(parts > 0 && parts <= Int.max / 4 && part >= 0 && part < parts)
        let only = Self.bench ? env["MASK_KIND"] : nil
        try #require(only == nil || only == "short" || only == "long")
        for kind in ["short", "long"] where only == nil || only == kind {
            let long = kind == "long", totals = Results()
            let count = Self.bench ? (long ? 20_000 : 2_000_000) : (long ? 200 : 40_000)
            let base: UInt64 = long ? 0x31e5_987f_aa32_9321 : 0xdde3_9327_5815_d3b1
            DispatchQueue.concurrentPerform(iterations: 4) { worker in
                for i in stride(from: part + worker * parts, to: count, by: parts * 4) {
                    let seed = base &+ UInt64(i)
                    let keep = autoreleasepool {
                        var c = MaskCounts()
                        Self.same(Self.text(seed, long: long), seed: seed, index: i, counts: &c, report: totals.report)
                        return totals.add(c)
                    }
                    if !keep { break }
                }
            }
            if Self.bench { print("MASK PARITY \(kind) \(part)/\(parts) \(totals.texts) \(totals.bytes) \(totals.mismatches) \(totals.fallbacks)") }
            #expect(totals.mismatches == 0)
        }
    }
}
