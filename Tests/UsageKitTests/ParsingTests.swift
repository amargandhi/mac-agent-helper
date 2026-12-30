import Foundation
import Testing
import HelperCore
@testable import UsageKit

private func json(_ s: String) -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(s.utf8)) as! [String: Any] }

@Suite struct ParsingTests {
    @Test func claudePlanNamesRespectExplicitTiers() {
        let generic = ["subscription_type": "max"]
        #expect(ClaudeProbe.plan(generic) == "max")
        #expect(ClaudeProbe.plan(generic, fallback: "ultra") == "ultra")
        #expect(ClaudeProbe.plan(["subscription_type": "max", "plan_tier": "max_5x"], fallback: "ultra") == "max_5x")
        #expect(ClaudeProbe.plan(["subscriptionType": "team", "planTier": "ultra"]) == "team")
        #expect(ClaudeProbe.plan(["subscription_type": "max", "rate_limit_tier": "default_claude_max_20x"]) == "ultra")
        #expect(ClaudeProbe.plan(["subscriptionType": "Claude Max 20×"]) == "ultra")
        #expect(ClaudeProbe.plan(["subscription_type": "pro"], fallback: "ultra") == "pro")
        #expect(ClaudeProbe.plan(["planTier": "other"]) == nil)
        for type in ["claude_max_20x_subscription", "max20"] {
            #expect(ClaudeProbe.plan(["subscriptionType": type]) == "ultra")
        }
        #expect(ClaudeProbe.plan(["subscriptionType": "claude_max_5x_subscription"]) == "max_5x")
        #expect(ClaudeProbe.plan(["subscriptionType": "max", "planTier": "max5"]) == "max_5x")
        #expect(ClaudeProbe.plan(["subscriptionType": "claude_max_subscription"]) == "max")
        let status: [String: Any] = ["loggedIn": true, "email": "sam@example.com", "subscriptionType": "max", "planTier": "ultra"]
        guard case .account(let a) = ClaudeProbe.signIn(status) else { Issue.record("Missing account"); return }
        #expect(a.plan == "ultra")
        let start: [String: Any] = ["response": ["response": ["account": ["email": "sam@example.com", "subscriptionType": "Claude Ultra", "apiProvider": "firstParty"], "stored_login_organization_uuid": "org"]]]
        #expect(ClaudeProbe.identity(fromStart: start)?.plan == "ultra")
    }

    // Trimmed from a real reply, Claude Code 2.1.358.
    static let claude = #"{"type":"control_response","response":{"subtype":"success","request_id":"usage","response":{"rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":9},"limits":[{"kind":"session","group":"session","percent":9,"percent_precise":8.8,"resets_at":"2026-12-26T21:30:00+00:00","scope":null},{"kind":"weekly_all","group":"weekly","percent":11,"resets_at":"2027-01-02T07:00:00.123+00:00","scope":null},{"kind":"weekly_scoped","group":"weekly","percent":null,"resets_at":null,"scope":{"model":{"display_name":"Fable"}}}]}}}}"#

    @Test func claudeWindows() throws {
        guard case .read(let w, _, _) = ClaudeProbe.limits(fromControl: json(Self.claude)) else { Issue.record("not read"); return }
        #expect(w.map(\.id) == ["5h", "week", "week-fable"])
        #expect(w[0].usedPercent == 8.8 && w[1].usedPercent == 11)
        #expect(w[2].usedPercent == nil, "a missing figure stays unknown, never 0")
        #expect(w[0].resetsAt == Date(timeIntervalSince1970: 1_798_320_600) && w[1].resetsAt != nil)
    }
    @Test func claudeRefusalsAreNotFailures() {
        func kind(_ s: String) -> String { switch ClaudeProbe.limits(fromControl: json(s)) { case .refused: "refused"; case .failed: "failed"; case .unavailable: "unavailable"; default: "other" } }
        #expect(kind(#"{"response":{"subtype":"error","error":"HTTP 429 Too Many Requests"}}"#) == "refused")
        #expect(kind(#"{"response":{"subtype":"error","error":"Unsupported control request"}}"#) == "failed")
        #expect(kind(#"{"response":{"response":{"rate_limits_available":false,"rate_limits":null}}}"#) == "unavailable")
        #expect(kind(#"{"response":{"response":{"rate_limits_available":true,"rate_limits":null}}}"#) == "refused")
        #expect(kind(#"{"response":{"response":{"rate_limits_available":true,"windows":[]}}}"#) == "failed", "a changed answer is not a refusal"); #expect(kind(#"{"response":{"response":{"windows":[]}}}"#) == "failed"); #expect(kind(#"{"response":{"subtype":"error","error":"Record 4290 missing"}}"#) == "failed")
        #expect(kind(#"{"response":{"response":{"rate_limits_available":true,"rate_limits":{"limits":[{"kind":"session","percent":"12"}]}}}}"#) == "failed", "text is not a figure")
        guard case .refused(_, 7200) = ClaudeProbe.limits(fromControl: json(#"{"response":{"subtype":"error","error":"HTTP 429","retry_after":7200}}"#)) else { Issue.record("its own delay"); return }
    }
    @Test func claudeLimitsOfEveryScopeAndShape() {
        let w = ClaudeLimits.windows(json(#"{"limits":[{"kind":"session","percent":12},{"kind":"weekly_model","scope_key":"a","scope":{"model":{"display_name":"M"},"surface":"CLI"},"percent":20},{"kind":"weekly_model","scope_key":"b","scope":{"model":{"display_name":"M"},"surface":"Web"},"percent":60}],"seven_day":{"utilization":45},"seven_day_opus":null,"extra_usage":{"utilization":5}}"#))
        #expect(w.map(\.usedPercent) == [12, 20, 60, 45] && w.map(\.id) == ["5h", "week-m-on-cli", "week-m-on-web", "week"], "\(w.map(\.id))")
        #expect(ClaudeLimits.windows(json(#"{"limits":[{"kind":"weekly_all","percent":3}],"seven_day":{"utilization":45}}"#)).map(\.usedPercent) == [3]); #expect(ClaudeLimits.percent(110) == 100 && ClaudeLimits.percent(5000) == nil && ClaudeLimits.percent(true) == nil && ClaudeLimits.percent(0) == 0)
    }
    @Test func aStartThatFailsAsksNothingMore() {
        #expect(!ClaudeProbe.accepted(json(#"{"response":{"subtype":"error","request_id":"start"}}"#)) && ClaudeProbe.accepted(json(#"{"response":{"subtype":"success"}}"#)))
        guard case .unnamed = ClaudeProbe.signIn(json(#"{"loggedIn":true,"authMethod":"api_key","configDirectory":"/demo/red"}"#)) else { Issue.record("no account to name"); return }
    }
    @Test func oneLineWithoutAnEndIsReadAndHalfOfOneIsNot() throws {
        func ask(_ script: String) throws -> [String: Any] { let p = try LineProcess("/bin/sh", ["-c", script], env: [:], cwd: "/", timeout: 5); defer { p.close() }; return try p.next() }
        #expect(try ask("printf 'noise\\n{\"id\":1}'")["id"] as? Int == 1); #expect(throws: LineProcess.Problem.self) { try ask("printf '{\"id\":'") }
        #expect(throws: LineProcess.Problem.self) { try ask("head -c 3000000 /dev/zero | tr '\\0' x") }
    }
    @Test func codexAccountAndLimits() {
        let account = json(#"{"id":2,"result":{"account":{"type":"chatgpt","email":"a@example.com","planType":"pro","workspaceName":null},"workspaceRouting":{"chatgptAccountId":"w1"}}}"#)
        guard case .account(let who) = CodexProbe.signIn(account, loginSaved: true) else { Issue.record("no account"); return }
        #expect(who.id.hasPrefix("codex/") && who.organisationID == "w1" && who.plan == "pro")
        let limits = json(#"{"id":3,"result":{"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":27,"windowDurationMins":10080,"resetsAt":1798843740},"secondary":null},"bonus":{"limitName":"Bonus","primary":{"usedPercent":1,"windowDurationMins":300}}}}}"#)
        guard case .read(let w, _, _) = CodexProbe.limits(limits) else { Issue.record("not read"); return }
        #expect(w.map(\.id) == ["week", "5h-bonus"])
        #expect(w[0].durationSeconds == 604_800 && w[0].usedPercent == 27 && w[0].extra == nil && w[1].extra == true)
    }
    @Test func codexIsReadLimitByLimit() {
        func read(_ s: String) -> ([LimitWindow], Terms)? { switch CodexProbe.limits(json(s)) { case .read(let w, _, let t): (w, t); case .unavailable(_, let t): ([], t ?? Terms()); default: nil } }
        let r = read(#"{"result":{"accountId":"w1","ordinaryUsageAllowed":false,"rateLimits":{"limitId":"codex","primary":{"usedPercent":20,"windowDurationMins":300,"resetsAt":1797768000}},"rateLimitsByLimitId":{"bad":7,"extra":{"limitName":"Extra","primary":{"usedPercent":20,"windowDurationMins":300},"secondary":{"usedPercent":90,"windowDurationMins":301}}}}}"#)
        #expect(r?.0.map(\.usedPercent) == [20, 20, 90] && r?.0.map { $0.extra == true } == [false, true, true] && r?.1 == Terms(allowed: false, account: "w1"), "\(String(describing: r))")
        let none = read(#"{"result":{"ordinaryUsageAllowed":false,"rateLimits":{"primary":null,"secondary":null}}}"#); #expect(none?.0.isEmpty == true && none?.1.allowed == false, "a no counts without any figures")
        #expect(read(#"{"result":{"rateLimits":{"primary":{"usedPercent":5,"windowDurationMins":300,"resetsAt":1797768000000}}}}"#)?.0.first?.resetsAt == nil, "thousandths are not seconds")
        guard case .failed = CodexProbe.limits(json(#"{"id":3,"error":{"message":"Record 4290 unavailable"}}"#)) else { Issue.record("not a refusal"); return }
        #expect(!Refusal.signInExpired("Record 4017 unavailable")); guard case .refused(_, 9000) = CodexProbe.limits(json(#"{"error":{"code":429,"message":"x","data":{"retryAfter":9000}}}"#)) else { Issue.record("its own delay"); return }
    }
    @Test func codexSignsInInDifferentWays() {
        func kind(_ s: String, saved: Bool = false) -> String { switch CodexProbe.signIn(json(s), loginSaved: saved) { case .account(let w): w.id; case .signedOut(_, let show): "out \(show)"; case .unnamed: "unnamed"; case .couldNotCheck: "unknown" } }
        #expect(kind(#"{"result":{"userId":"u1"}}"#) == "unknown"); #expect(kind(#"{"result":{"account":null,"requiresOpenaiAuth":false}}"#, saved: true) == "out false"); #expect(["apiKey", "amazonBedrock", "gcp", "new"].allSatisfy { kind(#"{"result":{"account":{"type":"\#($0)"}}}"#) == "unnamed" })
        let a = kind(#"{"result":{"account":{"type":"chatgpt","email":null,"workspaceName":null},"userId":"u1"}}"#), b = kind(#"{"result":{"account":{"type":"chatgpt","email":null,"workspaceName":null},"userId":"u2"}}"#); #expect(a != b && a.hasPrefix("codex/") && b.hasPrefix("codex/")); #expect(kind(#"{"result":{"account":{"type":"chatgpt","email":null}}}"#) == "unnamed")
    }
    @Test func codexExpiredLoginIsShown() {
        guard case .signedOut(_, let show) = CodexProbe.signIn(json(#"{"result":{"account":null}}"#), loginSaved: true) else { Issue.record("wrong"); return }
        #expect(show)
        #expect(Refusal.signInExpired("GET … failed: 401 Unauthorized"))
    }
    @Test func t3FoldersTakeOnlyPaths() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "usage-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        for d in [".t3/userdata", ".claude", ".claude-work", ".claude-science", "second", "third"] { try FileManager.default.createDirectory(at: home.appending(path: d), withIntermediateDirectories: true) }
        for f in [".claude-work/.claude.json", "second/.claude.json", "third/.claude.json", "third/auth.json"] { try Data("{}".utf8).write(to: home.appending(path: f)) }
        let second = home.appending(path: "second").path, third = home.appending(path: "third").path
        try Data(#"{"providerInstances":{"a":{"driver":7},"b":{"driver":"claudeAgent","enabled":true,"usageAccess":"allowed","config":{"homePath":"\#(second)"},"environment":[{"name":"SECRET","value":"no"},{"name":"CODEX_HOME","value":"\#(third)"}]},"c":{"driver":"codex","enabled":true,"usageAccess":"allowed","environment":[{"name":"CODEX_HOME","value":"\#(third)"}]},"d":{"driver":"codex","enabled":false,"usageAccess":"allowed","config":{"homePath":"\#(third)"}},"e":{"driver":"codex","enabled":true,"usageAccess":"denied","homePath":"\#(third)"},"f":{"driver":"codex","homePath":"\#(third)"},"g":{"driver":"notclaude","usageAccess":"allowed","homePath":"\#(third)"}}}"#.utf8).write(to: home.appending(path: ".t3/userdata/settings.json"))
        let found = SignInFolders(home: home.path, extraClaude: ["~/.claude", "~/missing"])
        #expect(found.claude == [nil, home.path + "/.claude-work", second])
        #expect(found.samples == Text.shortHash("63"))
        #expect(found.codex == [nil], "off, refused, not asked yet, or only named in its private settings")
        try Data(#"{"providerInstances":{"c":{"driver":"codex","usageAccess":"allowed","config":{"homePath":"\#(third)"}}}}"#.utf8).write(to: home.appending(path: ".t3/userdata/settings.json")); #expect(SignInFolders(home: home.path, extraClaude: []).codex == [nil, third])
    }
    @Test func codexSaysWhichResetsExpire() {
        func read(_ part: String) -> Terms.Credits? { let j = try! JSONSerialization.jsonObject(with: Data(#"{"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":5}}\#(part)}}"#.utf8)) as! [String: Any]; if case .read(_, _, let t) = CodexProbe.limits(j) { return t.credits }; return nil }
        let c = read(#","rateLimitResetCredits":{"availableCount":2,"credits":[{"id":"secret-id","resetType":"codexRateLimits","status":"available","grantedAt":1790000000,"expiresAt":1790600000,"title":"A gift","description":"x"},{"id":"b","status":"new","grantedAt":1790000000,"expiresAt":null}]}"#)
        #expect(c?.available == 2 && c?.listed?.map(\.state) == ["available", "unknown"] && c?.listed?[0].expires == Date(timeIntervalSince1970: 1_790_600_000) && c?.listed?[1].expires == nil && c?.listed?[0].id != "secret-id")
        #expect(read(#","rateLimitResetCredits":{"availableCount":1,"credits":null}"#) == .init(available: 1, listed: nil)); #expect(read(#","rateLimitResetCredits":null"#) == nil && read("") == nil, "not said is not none")
    }
}
