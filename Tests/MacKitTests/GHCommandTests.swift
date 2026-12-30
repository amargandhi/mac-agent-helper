import Foundation
import HelperCore
import Testing
@testable import MacKit

/// A stand-in `gh` that says what real ones say, and writes down how it was asked. No login is involved.
@Suite struct GHCommandTests {
    final class Stand: @unchecked Sendable {
        let folder = "/private/tmp/ahgh-" + UUID().uuidString.prefix(8)
        init(_ body: String) throws {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try "#!/bin/zsh -f\necho \"$*\" >> \(folder)/asked\nenv > \(folder)/env\n\(body)\n".write(toFile: folder + "/gh", atomically: true, encoding: .utf8); chmod(folder + "/gh", 0o755)
        }
        /// It stays until the last question is answered.
        var gh: GHCommand { let c = GHCommand(gh: folder + "/gh", home: folder); return GHCommand(gh: c.gh, home: c.home, launch: { p, a, l, e in withExtendedLifetime(self) { c.launch(p, a, l, e) } }, loud: { p, a, l, e in withExtendedLifetime(self) { c.loud(p, a, l, e) } }) }
        var asked: [String] { ((try? String(contentsOfFile: folder + "/asked", encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        func read(_ n: String) -> String { (try? String(contentsOfFile: folder + "/" + n, encoding: .utf8)) ?? "" }
        deinit { try? FileManager.default.removeItem(atPath: folder) }
    }
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static func hosts(_ s: String) -> String { "echo '{\"hosts\":{\(s)}}'" }

    @Test func signedInStoppedAndNot() throws {
        let s = try Stand(Self.hosts(#""github.com":[{"state":"success","active":true,"host":"github.com","login":"ann","scopes":"gist, read:org, repo"},{"state":"error","error":"HTTP 401: Bad credentials (https://api.github.com/)","active":false,"host":"github.com","login":"bob"}],"ghe.example.com":[{"state":"error","error":"proxyconnect tcp: dial tcp 127.0.0.1:9: connect: connection refused","active":true,"login":"ann"}]"#))
        let l = s.gh.logins(now: Self.now); #expect(l.reached && l.gh == .ready && l.logins.count == 3)
        let ann = try #require(l.logins.first { $0.name == "ann" && $0.host == "github.com" }), bob = try #require(l.logins.first { $0.name == "bob" }), far = try #require(l.logins.first { $0.host == "ghe.example.com" })
        #expect(ann.state == .works && ann.mayPush == true && ann.fix == nil); #expect(bob.state == .stopped && bob.fix == "gh auth login --hostname github.com" && !bob.active); #expect(far.state == .unknown && far.why == .offline && far.fix == nil)
        #expect(s.asked == ["auth status --json hosts --no-refresh"])
        let none = try Stand("echo 'You are not logged into any GitHub hosts.' >&2; echo '{\"hosts\":{}}'").gh.logins(); #expect(none.logins.isEmpty && none.why == .noLogin && none.gh == .ready)
        #expect(try Stand("echo rubbish").gh.logins().gh == .unknown)
        let expired = GHCommand.json(#"{"hosts":{"github.com":[{"state":"expired","error":"token expired, HTTP 401","active":true,"login":"ann"}]}}"#, Self.now)?.first; #expect(expired?.state == .expired && expired?.fix == "gh auth status --hostname github.com")
        let odd = GHCommand.json(#"{"hosts":{"-x;rm":[{"state":"error","error":"HTTP 401","login":"a"}],"github.com":[{"state":"error","error":"HTTP 401","login":"$(x)"}]}}"#, Self.now); #expect(odd?.count == 1 && odd?.first?.name == "")
    }
    @Test func olderOnes() throws {
        // Without --no-refresh, and before JSON.
        let mid = try Stand("case \"$*\" in *--no-refresh*) echo 'unknown flag: --no-refresh' >&2; exit 1;; esac\n" + Self.hosts(#""github.com":[{"state":"success","active":true,"login":"ann","scopes":""}]"#)); let m = mid.gh.logins(); #expect(m.logins.first?.state == .works && m.logins.first?.mayPush == nil && mid.asked.count == 2)
        let text = "github.com\n  ✓ Logged in to github.com account ann (keyring)\n  - Active account: true\n  - Git operations protocol: https\n  - Token: gho_************\n  - Token scopes: 'gist', 'read:org', 'repo'\n\n  X Failed to log in to github.com account bob (default)\n  - Active account: false\n  - The token in default is invalid.\n"
        let old = try Stand("case \"$*\" in *--no-refresh*) echo 'unknown flag: --no-refresh' >&2; exit 1;; *--json*) echo 'unknown flag: --json' >&2; exit 1;; esac\ncat <<'X' >&2\n\(text)X\nexit 1"), o = old.gh.logins()
        #expect(o.logins.count == 2 && o.logins[0].name == "ann" && o.logins[0].mayPush == true && o.logins[0].active && o.logins[1].state == .unknown && !o.logins[1].active, "an old one says the same of a lost network, so it is not called stopped")
        let odd = try Stand("case \"$*\" in *--no-refresh*) echo 'unknown flag: --no-refresh' >&2; exit 1;; *--json*) echo 'unknown flag: --json' >&2; exit 1;; esac\necho 'something else'").gh.logins(); #expect(odd.gh == .old && odd.why == .oldGH, "words it does not know are not called signed out")
        #expect(GHCommand.words("github.com\n  ✓ Logged in to github.com as ann (oauth_token)\n  ✓ Token: *******************\n", Self.now).first?.name == "ann")
        #expect(try Stand("printf 'HTTP/2.0 401 Unauthorized\\r\\n\\r\\n{}'; exit 1").gh.confirm("github.com") == .loginStopped); #expect(try Stand("exit 1").gh.confirm("github.com") == .offline)
    }
    @Test func whatTheAccountMayDo() throws {
        let body = #"{"data":{"r0":{"nameWithOwner":"a/moved","viewerPermission":"WRITE","isArchived":false},"r1":{"viewerPermission":"READ","isArchived":false},"r2":null,"r3":null,"r4":{"viewerPermission":"ADMIN","isArchived":true}},"errors":[{"type":"NOT_FOUND","path":["r2"],"message":"Could not resolve"},{"type":"FORBIDDEN","path":["r3"],"message":"Resource protected by organization SAML enforcement."}]}"#
        let s = try Stand("printf 'HTTP/2.0 200 OK\\r\\nX-Oauth-Scopes: repo\\r\\n\\r\\n'; echo '\(body)'; echo 'gh: Could not resolve' >&2; exit 1")
        let a = s.gh.access("github.com", ["a/w", "a/r", "a/none", "a/saml", "a/old", "bad\"){x}/y"]); let f = try #require(a.found)
        #expect(f["a/w"] == .init(.push, archived: false, name: "a/moved") && f["a/r"]?.access == .read && f["a/none"]?.access == GitHubRepo.Access.none && f["a/saml"] == .init(.unknown, why: .sso) && f["a/old"]?.archived == true && f.count == 5)
        #expect(s.asked.count == 1 && !s.asked[0].contains("bad") && s.asked[0].hasPrefix("api graphql -i --hostname github.com -f query=query{r0:repository(owner:\"a\",name:\"w\")") && !s.asked[0].contains("mutation"))
        func said(_ head: String, _ body: String = "{}") throws -> GitHubAnswers { try Stand("printf 'HTTP/2.0 \(head)\\r\\n\\r\\n'; echo '\(body)'; exit 1").gh.access("github.com", ["a/b"]) }
        let stopped = try said("401 Unauthorized"); #expect(stopped.stopped && stopped.found == nil); #expect(try said("403 Forbidden").why == .unknown); #expect(try said("403 Forbidden", #"{"message":"API rate limit exceeded"}"#).why == .rateLimited); #expect(try said("429 Too Many Requests").why == .rateLimited); #expect(try said("502 Bad Gateway").why == .unknown); #expect(try said("200 OK", #"{"errors":[{"type":"RATE_LIMITED"}]}"#).why == .rateLimited)
        #expect(try Stand("echo 'error connecting to api.github.com' >&2; exit 1").gh.access("github.com", ["a/b"]).why == .offline)
        let many = try Stand("echo"); _ = many.gh.access("github.com", (0..<150).map { "a/b\($0)" }); #expect(many.asked[0].contains("r99:") && !many.asked[0].contains("r100:"))
    }
    /// One that is stopped while it renews a login loses it.
    @Test func itIsNeverStopped() async throws {
        let s = try Stand("sleep 1.5; echo done > \(NSTemporaryDirectory())x-$$; mv \(NSTemporaryDirectory())x-$$ ${0:h}/finished; head -c 200000 /dev/zero; echo yes > ${0:h}/end"); var c = s.gh
        c.launch = { p, a, _, e in Abandon.run(p, a, limit: 0.3, env: e, errors: false, leave: true) }; let t = Date(); #expect(c.access("github.com", ["a/b"]).why == .offline && Date().timeIntervalSince(t) < 1.3)
        for _ in 0..<200 where s.read("end").isEmpty { try await Task.sleep(for: .milliseconds(50)) }; #expect(s.read("end") == "yes\n", "a full pipe did not hold it up")
        #expect(!s.read("env").contains("AGENTHELPER_CHILD"), "nor is it ended when the helper starts again"); #expect(s.read("env").contains("GH_PROMPT_DISABLED=1") && !s.read("env").contains("GH_TOKEN"))
    }
    /// Everything `gh` is ever told to do. None of it shows, renews or changes a login, and a question to GitHub never changes anything there.
    @Test func onlyLooks() throws {
        let s = try Stand("case \"$*\" in *auth*) echo 'unknown flag: --no-refresh';; esac"); _ = s.gh.logins(); _ = s.gh.confirm("github.com"); _ = s.gh.access("github.com", ["a/b"])
        #expect(s.asked.count == 4 && s.asked.allSatisfy { a in ["auth status", "auth status --json hosts", "auth status --json hosts --no-refresh", "api -i --hostname github.com rate_limit"].contains(a) || a.hasPrefix("api graphql -i --hostname github.com -f query=query{") }, "\(s.asked)")
    }
    @Test func aScriptIsNotStarted() throws {
        let s = try Stand("exit 0"); #expect(GHCommand.find([s.folder], home: s.folder).state == .script && GHCommand.find([s.folder + "/none"]).state == .absent && GHCommand.find([s.folder], home: s.folder, mayScript: true).state == .ready)
    }
}
