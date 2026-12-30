import Foundation
import Testing
@testable import HistoryKit

@Suite struct CleanScanTests {
    private let prefixes = [
        "sk-", "sk-ant-", "sk-proj-", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_",
        "xoxb-", "xoxa-", "xoxp-", "xoxr-", "xoxs-", "AIza", "AKIA", "ASIA", "glpat-", "ya29.",
        "rk_live_", "sk_live_", "sk_test_", "pk_live_", "whsec_", "gsk_", "xai-", "pypi-",
        "pat_v1_", "github_oauth_", "hf_", "npm_"
    ]
    private let names = [
        "password", "passwd", "passphrase", "secret", "authorization", "credential", "credentials",
        "cookie", "apikey", "private_key", "public-key", "access key", "secretkey", "client-key",
        "token", "login", "client_secret", "aws_secret_access_key"
    ]
    private let commands = ["--api-key", "--password", "--token", "api key", "access token", "password", "passphrase", "secret", "token"]
    private let auth = ["ssh-rsa", "ssh-ed25519", "bearer", "basic"]
    private let spaces = [" ", "  ", "\t", "\r\n", "\n", "\u{a0}", "\u{2003}", "\u{b}", "\u{c}", "\u{1c}", "\u{85}"]

    @Test func alternatives() {
        func many(_ s: String, _ n: Int) -> String { String(repeating: s, count: n) }
        let wide = many("\u{3000}", 16), face = many("😀", 256)
        var rows = prefixes.map { $0 + "a_./+=-9" }
        rows += names.map { $0 + "\"\t=x" }
        rows += commands.map { $0 + " is 12345678" }
        rows += auth.map { $0 + " ./_=-+" }
        rows += [
            "", "\0", "x\0y", "ask-12345678", "0akia12345678", "_sk-12345678", "sk-1234567",
            "sk-ant-1234", "sk-proj-123", "sk-1234:5678", "ghx_12345678", "ya29x12345678",
            "ſK-12345678", "paßword:x", "paẞword:x", "ſecret=x", "apiKey=x",
            "-----BEGIN PRIVATE KEY-----", "----BEGIN PRIVATE KEY-----", "-----BEGIN\tPRIVATE KEY-----",
            "-----BEGIN " + many("!", 40) + "PRIVATE KEY-----", "-----BEGIN " + many("!", 41) + "PRIVATE KEY-----",
            "basic abcde", "ssh-rsa123456", "bearer abc:d9", "ssh-ed25519\n123456", "basic\u{a0}123456",
            "xxpassword'x", "token =", "login:= ", "cookie':中", "secret" + wide + ":" + wide + "!",
            "login" + many(" ", 16) + ":x", "passwd:" + many(" ", 16) + "x", "login" + wide + " :x",
            "login" + many(" ", 17) + ":x", "passwd:" + many(" ", 17) + "x", "passwd''=x", "api--key:x",
            "private key=x", "publickey=x", "access_key=x", "client key=x", "key=x", "password=\u{1c}",
            "secret 1234567", "secret is 1234567", "token is!!1234", "token is\u{1c}12345",
            "password\tis\n12345678", "--api-key\u{a0}is\u{a0}12345678", "token \u{1c}1234567",
            "ab://x:y@", "a://x:y@", "ab://:y@", "ab://x:/y@", "ab://" + face + ":" + face + "@",
            "eyJabc_-._.-", "eyJabcd.a.b", "eyJabcde.a", "eyJabcde..b", "eyJeyJabcde.a.b",
            "a@b.cd", "a._%+-@-.xy", "a@.aa", "a@..aa", "a@b.c", "@b.aa", "x@b.c.de", "a@b.ſK",
            many("g", 39), many("g", 40), many("a+", 20) + "z", many("f", 31), many("f", 32), many("f", 33)
        ]
        for row in rows {
            for s in [row, row.lowercased(), row.uppercased()] {
                for value in [s, s + "\n!", "!\t" + s + "\u{a0}!", "!\n" + s] {
                    #expect(Clean.allowed(value) == Clean.slow(value))
                }
            }
        }
    }

    private struct SplitMix64 {
        var state: UInt64 = 0xc10c_5368_7ce1_0123
        mutating func index(_ n: Int) -> Int {
            state &+= 0x9e3779b97f4a7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return Int((z ^ (z >> 31)) % UInt64(n))
        }
        mutating func pick<T>(_ a: [T]) -> T { a[index(a.count)] }
    }

    @Test func randomFields() {
        var r = SplitMix64()
        let symbols = ["'", "\"", ":", "=", "@", ".", "-", "+", "_", "/", "://", ".ab", "a:b@", "is", "\0"]
        let letters = ["0123456789abcdef", "ABCDEF01", "abcdefgh", "xYz", "g", "9", "12345", "123456", "1234567", "._+=/-", "a.b"]
        let other = ["ß", "ẞ", "ſ", "K", "😀", "中", "\u{301}"] + (0xfb00...0xfb06).map { String(UnicodeScalar($0)!) }
        let words = auth + ["pa", "word", "phrase", "acce", "h-rsa", "h-ed25519", "-----BEGIN ", "PRIVATE KEY-----", "eyJ", "ab://", "api", "key"]
        let groups = [prefixes, names, commands, words, spaces, symbols, symbols, letters, letters, other]
        for i in 0..<200_000 {
            var s = ""
            for _ in 0..<(1 + r.index(10)) {
                let pieces = r.pick(groups), piece = r.pick(pieces)
                s += r.index(4) == 0 ? piece.uppercased() : piece
            }
            let fast = Clean.allowed(s), slow = Clean.slow(s)
            if fast != slow { Issue.record("\(i) \(String(reflecting: s)) \(fast) != \(slow)"); return }
        }
    }

    private func oldPictures(_ bytes: [UInt8]) -> Data {
        var p = bytes, to = 0, run = 0
        for i in 0..<bytes.count {
            let c = p[i]; p[to] = c; to += 1
            switch c {
            case 48...57, 65...90, 97...122, 43, 47, 61, 45, 95: run += 1
            default: if run > 4096 { to -= run - 16 + 1; p[to] = c; to += 1 }; run = 0
            }
        }
        return Data(p.prefix(to))
    }

    @Test func pictures() {
        var r = SplitMix64()
        let alphabet = Array("Az09+/=-_".utf8), gaps: [UInt8] = [0, 32, 34, 46, 58, 128, 255]
        func check(_ bytes: [UInt8]) {
            let line = LineBuffer(max(1, bytes.count))
            if !bytes.isEmpty { line.add(bytes, bytes.count) }
            line.dropPictures()
            withExtendedLifetime(line) { #expect(line.data == oldPictures(bytes)) }
        }
        check([])
        for n in Array(4090...4100) + [8191, 8192, 8193, 16385] {
            let run = (0..<n).map { _ in r.pick(alphabet) }
            check(run); check(run + [34])
            for boundary in [4096, 8192, 12288, 16384] {
                for offset in -2...2 {
                    var bytes = (0..<(boundary + offset)).map { _ in UInt8(r.index(256)) }
                    bytes[bytes.count - 1] = r.pick(gaps)
                    bytes += run
                    check(bytes)
                    bytes.append(r.pick(gaps)); bytes += run; bytes.append(r.pick(gaps)); bytes += run
                    check(bytes)
                }
            }
        }
    }

    @Test func paths() {
        func old(_ url: URL) -> Bool {
            !url.pathComponents.contains { part in
                let name = part.lowercased()
                return name.contains("token") || name.hasPrefix(".credentials") || name == "secrets" || name == "auth.json"
            } && Clean.slow(url.path)
        }
        let parts = ["", ".", "..", "token", "AtoKenB", "tok", "en", ".credentials", ".credentials-x", "x.credentials",
                     "secrets", "secrets2", "auth.json", "auth.jsonx", "tokeń", "toKen", "token\u{301}", "中", "a@b.cd", "x y", "%2F"]
        for a in parts {
            for b in parts {
                let path = "/x/" + a + "//" + b
                for s in [path, path.uppercased() + "/z/"] {
                    let url = URL(fileURLWithPath: s, isDirectory: false)
                    #expect(Clean.canRead(url) == old(url))
                }
            }
        }
        for s in ["file:///x/%74oken", "file:///x%2Fsecrets/y", "file:///auth%2Ejson", "file:///x/%00"] {
            let url = URL(string: s)!
            #expect(Clean.canRead(url) == old(url))
        }
    }
}
