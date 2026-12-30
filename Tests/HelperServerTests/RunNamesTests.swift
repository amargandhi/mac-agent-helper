import Foundation
import HelperCore
@testable import HelperServer
@testable import HistoryKit
import Testing

/// Where the names of accounts and Macs appear, and where an address or a path never does. docs/CONTRACT.md, "Where names appear".
@Suite struct RunNamesTests {
    private func set(_ macTitle: String = "Pro") async throws -> (Rig, Router, URL) {
        let r = try await Rig(), chats = r.folder.appending(path: "chats"); try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true); let now = Date(), home = "/Users/made-up-pro"
        try Data((#"{"cwd":"\#(home)/Park","sessionId":"s1","entrypoint":"cli","version":"2.0.1","message":{"model":"amber","id":"m1","type":"message","role":"assistant","content":[{"type":"text","text":"Done."}],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":5}},"requestId":"q1","type":"assistant","uuid":"u1","timestamp":"\#(now.addingTimeInterval(-3600).ISO8601Format())"}"# + "\n").utf8).write(to: chats.appending(path: "a.jsonl"))
        try await r.ctx.config.update { $0.macTitle = macTitle; $0.peers = [PeerSpec(id: "mini", title: "Mini\u{202e} /Users/sam/desk", hosts: ["mini"])] }
        r.w.accounts = [AccountUsage(id: "claude/a", provider: .claude, email: "sam@example.com", displayName: "sam@example.com\u{202e}\n", signedInOn: ["pro"], limits: .init([], state: .live, at: now, source: "test"))]; await r.fill()
        try await r.ctx.db.run("CREATE TABLE IF NOT EXISTS usage_signin(folder TEXT NOT NULL, account TEXT NOT NULL, since REAL NOT NULL, until REAL)"); try await r.ctx.db.run("INSERT INTO usage_signin VALUES('claude:default','claude/a',?,NULL)", [.real(now.timeIntervalSince1970 - 90_000)])
        let h = HistoryEngine(r.ctx, roots: [chats], usage: [UsageRoot(url: chats, folder: "claude:default")], home: home, rest: 0), w = r.w
        let x = Router(hub: r.hub, ctx: r.ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: h, proxy: FakeProxy(w: w))); await x.countUsage(); return (r, x, chats)
    }
    private func ask(_ x: Router, _ verb: String, _ a: Args = [:]) async throws -> String { let r = await x.answer(Request(verb: verb, args: a, caller: Caller(agent: "claude", pid: 1)), peer: Rig.agent); #expect(r.error == nil, "\(verb): \(r.error?.message ?? "")"); return String(decoding: try Wire.encoder().encode(r), as: UTF8.self) }

    @Test func aSummaryNamesTheAccountAsItsOwnerDoesAndCleansEveryName() async throws {
        let (r, x, _) = try await set("Pro /Users/sam/desk"); defer { r.done() }; let s = try await ask(x, "run-summary"), f = try await ask(x, "run-facts"), fleet = try await ask(x, "show", ["topic": "fleet"])
        #expect(s.contains("sam@example.com"), "the owner's own name for it, as in show usage"); #expect(!s.contains("\u{202e}") && !s.contains("example.com\\n"))
        for t in [s, f, fleet] { #expect(!t.contains("Users") && !t.contains("\u{202e}"), "a Mac's name is never a path: \(t.prefix(900))") }
        #expect(!f.contains("sam@") && !fleet.contains("sam@"), "run-facts has ids only")
    }
    @Test func theListOfRunsNamesAnAccountAsUsageDoesAndTakesEitherName() async throws {
        let (r, x, _) = try await set(); defer { r.done() }; let u = try await ask(x, "usage", ["by": "account"]), l = try await ask(x, "runs", ["all": true]); #expect(u.contains("sam@example.com") && l.contains("sam@example.com") && !l.contains("Claude a") && !l.contains("\u{202e}"), "\(l.prefix(900))")
        for n in ["sam@example.com", Plain.account(try #require(r.w.accounts.first)), "claude/a"] { #expect(try await ask(x, "runs", ["account": .string(n)]).contains("1 chat"), "\(n)") }
    }
    /// The whole branch of one chat comes with it when it is asked for. It holds ids and figures, and no name of anybody.
    @Test func aChatComesWithAllItStartedWhenThatIsAsked() async throws {
        let (r, x, chats) = try await set(); defer { r.done() }
        let line = String(decoding: try Data(contentsOf: chats.appending(path: "a.jsonl")), as: UTF8.self), folder = chats.appending(path: "s1/subagents"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(line.replacingOccurrences(of: "\"m1\"", with: "\"m2\"").replacingOccurrences(of: "\"q1\"", with: "\"q2\"").replacingOccurrences(of: "{\"cwd\"", with: "{\"isSidechain\":true,\"agentId\":\"dig\",\"cwd\"").utf8).write(to: folder.appending(path: "agent-dig.jsonl"))
        try Data(#"{"agentType":"general","description":"Dig"}"#.utf8).write(to: folder.appending(path: "agent-dig.meta.json"))      // Claude writes this beside every sub-agent. Without it nobody knows who started it.
        await x.countUsage()
        func page(_ a: Args) async throws -> (RunFactPage, String) { let t = await x.answer(Request(verb: "run-facts", args: a, caller: Caller(agent: "claude", pid: 1)), peer: Rig.agent); return (try Wire.decode(RunFactPage.self, from: try #require(t.data)), String(decoding: try Wire.encoder().encode(t), as: UTF8.self)) }
        let (p, text) = try await page(["runs": .array(["pro/s1"]), "branch": true, "limit": 1]), b = try #require(p.branch); #expect(b.nodes.map(\.id) == ["pro/s1", "pro/dig"] && b.nodes[1].parent == "pro/s1" && b.total.runs == 2 && b.total.tokens == 30 && b.nodes[0].own.tokens == 15)
        #expect(!text.contains("sam@") && !text.contains("Users") && p.titles == nil); let plain = try await page(["runs": .array(["pro/s1"])]).0; #expect(plain.branch == nil)
    }
    /// One account is only said of a chat when all of it used that one. The list, the review and the export then say the same as usage.
    @Test func aChatThatWentOnAfterItsAccountIsNotGivenToTheFirst() async throws {
        let (r, x, chats) = try await set(), now = Date(), file = chats.appending(path: "a.jsonl"); defer { r.done() }
        let line = String(decoding: try Data(contentsOf: file), as: UTF8.self), more = line.replacingOccurrences(of: "\"m1\"", with: "\"m2\"").replacingOccurrences(of: "\"q1\"", with: "\"q2\"").replacingOccurrences(of: "\"u1\"", with: "\"u2\"").replacing(#/"timestamp":"[^"]*"/#, with: "\"timestamp\":\"\(now.addingTimeInterval(-600).ISO8601Format())\"")
        try await r.ctx.db.run("UPDATE usage_signin SET until=?", [.real(now.timeIntervalSince1970 - 1800)]); try Data((line + more).utf8).write(to: file); await x.countUsage()
        let l = try await ask(x, "runs", ["all": true]); #expect(l.contains("account known for only a part") && !l.contains("sam@"), "\(l.prefix(900))")
        let v = try await ask(x, "review"); #expect(!v.contains("\"account\":") && v.contains("\"account_known\":0"), "\(v.prefix(1500))")
        let e = try await x.answer(Request(verb: "export", args: ["what": "runs", "after": "runs"], caller: Caller(agent: "claude", pid: 1)), peer: Rig.agent).data.map { String(decoding: try Wire.encoder().encode($0), as: UTF8.self) } ?? ""; #expect(e.contains("run_account") && e.contains("\"account_proof\":\"unknown\""), "\(e.prefix(1500))")
    }
    @Test func anExportAReviewAndASavedReviewHoldNoAddressAndNoPath() async throws {
        let (r, x, _) = try await set("Pro /Users/sam/desk"); defer { r.done() }
        func save(_ claim: String) async -> Answer { await x.answer(Request(verb: "review-save", args: ["title": "A week", "range": "30d", "review": .object(["summary": "Fine", "findings": .array([.object(["claim": .string(claim), "evidence": .array(["run:pro/s1"])])])])], caller: Caller(agent: "claude", pid: 1)), peer: Rig.agent) }
        let good = await save("Nothing to change"); #expect(good.error == nil, "\(good.error?.message ?? "")"); #expect(await save("sam@example.com used the most").error != nil); #expect(await save("Look in /Users/sam/desk").error != nil)
        for (verb, a) in [("export", ["what": "all"]), ("review", [:]), ("reviews", [:])] as [(String, Args)] { let t = String(decoding: try Wire.encoder().encode(await x.answer(Request(verb: verb, args: a, caller: Caller(agent: "claude", pid: 1)), peer: Rig.agent)), as: UTF8.self); #expect(!t.contains("sam@") && !t.contains("Users"), "\(verb): \(t.prefix(1200))") }
    }
}
