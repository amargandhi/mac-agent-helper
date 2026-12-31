import Foundation
import Testing
@testable import HelperCore
@testable import HelperServer
@testable import HistoryKit

/// The versions of AGENTS.md and CLAUDE.md, past incidents and resets, as they are asked for. All of it made up.
@Suite struct RulesCommandTests {
    private struct Pages: StatusFetching { let say: @Sendable (URL) throws -> Data; func get(_ u: URL) async throws -> Data { try say(u) } }
    private func router(_ r: Rig, _ web: StatusFetching = Pages { _ in throw CocoaError(.fileNoSuchFile) }) -> Router {
        let w = r.w; return Router(hub: r.hub, ctx: r.ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: HistoryEngine(r.ctx, roots: []), proxy: FakeProxy(w: w)), pastWeb: web)
    }
    private func ask(_ x: Router, _ verb: String, _ args: Args = [:], as peer: PeerInfo = Rig.agent) async -> Answer { await x.answer(Request(verb: verb, args: args, caller: Caller(agent: "codex", pid: 1)), peer: peer) }

    @Test func filesVersionsAndTheWordsOfOne() async throws {
        let r = try await Rig(); defer { r.done() }; let x = router(r), db = r.ctx.db; try await HistoryEngine(r.ctx, roots: []).prepare()
        #expect(await ask(x, "rules").text == "No files are recorded.")
        try await db.run("INSERT INTO job_rules VALUES(1,x'aaaaaaaa01',4,NULL,3),(2,x'aaaaaaaa02',4,NULL,9000),(3,x'bbbbbbbb03',5,'check',4)"); try await db.run("INSERT INTO rule_text VALUES(1,'Build\nwith make'),(3,'Look')")
        try await db.run("INSERT INTO rule_place VALUES(1,'~/Park/AGENTS.md',4,100,200),(2,'~/Park/AGENTS.md',4,300,400),(3,'~/.claude/skills/check/SKILL.md',5,50,60)"); try await db.run("INSERT INTO job_rule_use VALUES(1,1,0,1,100),(2,1,0,1,150),(2,1,0,2,300)")
        let a = await ask(x, "rules"), all = try Wire.decode(RuleFiles.self, from: #require(a.data)); #expect(all.total == 2 && all.files.map(\.place) == ["~/Park/AGENTS.md", "~/.claude/skills/check/SKILL.md"] && all.files[0].chats == 2)
        #expect(a.text.contains("2 versions") && a.text.contains("aaaaaaaa02") && !a.text.contains("aaaaaaaa01") && a.text.contains("words not saved") && !a.text.contains("make"), "\(a.text)")
        let one = await ask(x, "rules", ["file": "park"]); #expect(one.text.contains("aaaaaaaa01") && !one.text.contains("SKILL"))
        let w = await ask(x, "rules", ["mark": "aaaaaaaa01"]); #expect(w.text.contains("  | Build\n  | with make") && w.data?["text"] == "Build\nwith make", "\(w.text)")
        #expect(await ask(x, "rules", ["mark": "aaaaaaaa"]).error?.code == .notFound, "two begin like that"); #expect(await ask(x, "rules", ["limit": 0]).error?.code == .usage)
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["history.rules": false])], as: Rig.app).error == nil); #expect(await ask(x, "rules").text.contains("AGENTS.md and CLAUDE.md are not saved on this Mac."))
    }
    @Test func neverToAnotherMac() async throws {
        let r = try await Rig(); defer { r.done() }; for a in [await r.ask("rules", ["on": "mini"], as: Rig.app), await r.ask("rules", as: Rig.far), await r.ask("rules", as: Rig.far, via: "mini")] { #expect(a.error?.message == Who.noTitles && a.data == nil) }
    }
    @Test func incidentsAreReadOnceInAWhileAndToldInTheirOwnWords() async throws {
        let r = try await Rig(); defer { r.done() }; let seen = Counter(), from = Date().addingTimeInterval(-7200).ISO8601Format()
        let x = router(r, Pages { u in seen.add(); #expect(u.path == "/api/v2/incidents.json"); return Data(#"{"incidents":[{"id":"a1","name":"Slow \"answers\"","status":"monitoring","impact":"minor","started_at":"\#(from)"}]}"#.utf8) })
        #expect(await ask(x, "outages").text == "No status page was read yet.")
        // One for each provider whose page has a list of incidents: GitHub Copilot's has one too. Antigravity's, Gemini CLI's, Grok Build's and OpenCode's have none.
        let read = Outages.pages.map(\.id); #expect(read == ["claude", "codex", "copilot"])
        await x.checkOutagesIfDue(); await x.checkOutagesIfDue(); #expect(seen.count == read.count, "one for each provider")
        let a = await ask(x, "outages"), all = try Wire.decode([ProviderOutage].self, from: #require(a.data?["outages"])); #expect(all.map(\.id).sorted() == read.map { $0 + "/a1" } && a.text.contains("not over") && a.text.contains("minor"), "\(a.text)")
        let own = await ask(x, "outages", ["provider": "codex"]); #expect(try Wire.decode([ProviderOutage].self, from: #require(own.data?["outages"])).count == 1); #expect(await ask(x, "outages", ["provider": "antigravity"]).error?.code == .notFound); #expect(await ask(x, "outages", ["days": 0]).error?.code == .usage)
        // Off, by either of the two switches.
        for f in ["history.outages", "accounts.status"] {
            #expect(await r.ask("setup-set", ["action": "set", "values": .object([.init(f): false])], as: Rig.app).error == nil); await x.checkOutagesIfDue(now: Date().addingTimeInterval(9e4)); #expect(seen.count == read.count, "\(f)")
            #expect(await r.ask("setup-set", ["action": "set", "values": .object([.init(f): true])], as: Rig.app).error == nil)
        }
    }
    @Test func theExportHasResetsAndIncidents() async throws {
        let (r, _) = try await ExportTests.rig(2); defer { r.done() }; let db = r.ctx.db, t = Date().timeIntervalSince1970 - 86_400
        try await db.transaction { d in
            try LimitLog.prepare(d); try d.run("INSERT INTO limit_reset_log VALUES('claude/a','week',?,?,NULL,0,96,?),('codex/b','week',?,?,NULL,0,50,?)", [.real(t), .real(t + 60), .real(t - 60), .real(t), .real(t + 60), .real(t - 60)])
            try Outages.save([[ProviderOutage(provider: "claude", incident: "a1", title: "Errors", impact: "major", state: "resolved", parts: ["API"], from: Date(timeIntervalSince1970: t), until: nil)]], now: Date(), d)
        }
        let all = try await ExportTests.pages(r, ["what": "limits", "range": "30d"]); func of(_ n: String) -> [JSONValue] { all.filter { $0["record"]?.string == n } }
        #expect(of("limit_reset").count == 2 && of("outage").count == 1 && of("outage")[0]["parts"] == "API" && of("limit_reset").contains { $0["before_pct"] == 96 && $0["early"] == false })
        for n in ["limit_reset", "outage"] { guard case .object(let o) = of(n)[0] else { Issue.record("no row"); continue }; #expect(Set(o.keys) == Set(ExportSchema.fields(n).map(\.name) + ["record"]), "\(n)") }
        let codex = try await ExportTests.pages(r, ["what": "limits", "range": "30d", "account": "Work"]); #expect(codex.filter { $0["record"] == "limit_reset" }.allSatisfy { $0["account"] == "claude/a" })
    }
}
