import HelperIntelligence
import Foundation
import Testing
import HelperCore
@testable import HelperServer

@Suite struct LimitPeriodTests {
    private func account(_ id: String, _ name: String, used: Double, resets: Date) -> AccountUsage {
        AccountUsage(id: id, provider: .claude, email: "sam@example.com", organisation: "Studio", displayName: name, limits: Reading([LimitWindow(id: "5h", title: "5 hours", usedPercent: used, resetsAt: resets, durationSeconds: 18_000)], state: .live, at: Date(), source: "x"))
    }
    /// 98 %, a reset in the same hour, and fifteen days later: the readings are thinned and the period still says 98.
    @Test func theHighestUseOutlivesThinning() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let end = Date(timeIntervalSince1970: ((Date().timeIntervalSince1970 - 15 * 86400) / 3600).rounded(.down) * 3600 + 1800)
        try await r.ctx.db.transaction { d in for (s, used) in [(-17_500.0, 10.0), (-900, 98), (300, 1)] { let at = end.addingTimeInterval(s); try d.record("usage/claude/a/5h", used, at: at, src: "x")
            try LimitLog.note("claude/a", [LimitWindow(id: "5h", title: "5 hours", usedPercent: used, resetsAt: end.addingTimeInterval(s < 0 ? 0 : 18_000), durationSeconds: 18_000)], at: at, d) } }
        try await r.hub.thin(); #expect(try await r.ctx.db.points("usage/claude/a/5h", from: .distantPast).map(\.value) == [10, 1], "the peak is gone from the readings")
        let a = await r.ask("limit-periods", [:]), page = try Wire.decode(LimitPeriodsPage.self, from: #require(a.data)); #expect(page.periods.map(\.most) == [1, 98] && page.periods[1].first95 == end.addingTimeInterval(-900), "\(a.text)")
    }
    /// Asked again a second later, a period that ended just when the time asked about began was in one answer and not in the next.
    @Test func aPeriodThatEndedWhenTheTimeBeginsIsNotInIt() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let from = Date(timeIntervalSince1970: ((Date().timeIntervalSince1970 - 3 * 86400) / 3600).rounded(.down) * 3600)
        try await r.ctx.db.transaction { d in for end in [from, from.addingTimeInterval(18_000)] { try LimitLog.note("claude/a", [LimitWindow(id: "5h", title: "5 hours", usedPercent: 40, resetsAt: end, durationSeconds: 18_000)], at: end.addingTimeInterval(-600), d) } }
        for early in [0.0, 3600] { let p = try #require(try await HelperFacts(router: r.server.router).periods(from: from.addingTimeInterval(-early), to: Date())); #expect(p.count == (early == 0 ? 1 : 2), "\(p)") }
        let short = try #require(try await HelperFacts(router: r.server.router).periods(from: Date().addingTimeInterval(-60), to: Date())); #expect(short.isEmpty)
    }
    @Test func allMacsTogetherAndEachPeriodOnce() async throws {
        let r = try await Rig(); defer { r.done() }; let end = Date().addingTimeInterval(-3600), start = end.addingTimeInterval(-18_000)
        r.w.accounts = [account("claude/here", "Work", used: 3, resets: Date().addingTimeInterval(9000))]
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini", accounts: [account("claude/there", "Work", used: 3, resets: Date().addingTimeInterval(9000))])]; await r.fill(); #expect(await r.hub.mergedAccounts().map(\.id) == ["claude/here"])
        try await r.ctx.db.transaction { d in for (m, used) in [(10.0, 5.0), (150, 60), (290, 70)] { try LimitLog.note("claude/here", [LimitWindow(id: "5h", title: "5 hours", usedPercent: used, resetsAt: end, durationSeconds: 18_000)], at: start.addingTimeInterval(m * 60), plan: "pro", d) } }
        var p = LimitPeriod(account: "claude/there", window: "5h", from: start, resetsAt: end.addingTimeInterval(20), complete: true); p.most = 83; p.last = 83; p.lastAt = end.addingTimeInterval(-60); p.first80 = end.addingTimeInterval(-600); p.hoursFull = 0
        var bad = p; bad.account = "sam@example.com"
        let far = LimitPeriodsPage(periods: [p, bad], plans: [PlanSpan(account: "claude/there", plan: "pro", from: start)], since: start); r.w.link = { Answer(req: $0.id, text: "", raw: $0.verb == "limit-periods" && $0.args["local"]?.bool == true ? Wire.bytes(far) : Data("null".utf8)) }
        let a = await r.ask("limit-periods", ["weeks": 1, "account": "Work"]), page = try Wire.decode(LimitPeriodsPage.self, from: #require(a.data))
        #expect(page.periods.count == 1 && page.periods[0].most == 83 && page.periods[0].account == "claude/here" && page.periods[0].complete, "\(page.periods)"); #expect(page.plans.count == 1 && page.names == ["claude/here": "Work"] && page.macs.map(\.complete) == [true, true])
        #expect(a.text.contains("83%") && !a.text.contains("@"))
        // It goes away. What it said is still there, with its date.
        r.w.link = { Answer(req: $0.id, error: Failure(.peerDown, "Off.")) }; let b = await r.ask("limit-periods", ["weeks": 1]); #expect(try Wire.decode(LimitPeriodsPage.self, from: #require(b.data)).periods.contains { $0.most == 83 })
        let wide = await r.ask("limit-periods", ["weeks": 9]); #expect(wide.outcome == .partial, "it never said that much")
    }
    @Test func anotherMacGetsNoNames() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let a = await r.ask("limit-periods", ["local": true]); #expect(a.error == nil); #expect(try Wire.decode(LimitPeriodsPage.self, from: #require(a.data)).names == nil)
    }
    @Test func limitsAroundSeesAResetBetweenTwoReadings() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let t = Date().addingTimeInterval(-9000)
        try await r.ctx.db.transaction { d in for (s, used, end) in [(0.0, 20.0, 600.0), (900, 24, 18_600)] { let at = t.addingTimeInterval(s); try d.record("usage/claude/a/5h", used, at: at, src: "x"); try LimitLog.note("claude/a", [LimitWindow(id: "5h", title: "", usedPercent: used, resetsAt: t.addingTimeInterval(end), durationSeconds: 18_000)], at: at, d) } }
        #expect(try await FactReadings(db: r.ctx.db).limitsAround(account: "claude/a", from: t.addingTimeInterval(10), to: t.addingTimeInterval(890)).first?.reset == true)
    }
    @Test func whatThisMacIsIsWrittenOnce() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); for _ in 0..<3 { await r.hub.record() }
        #expect(try await r.ctx.db.atomically { try LimitLog.specs("pro", $0) }.count <= 1)
    }
}

extension LimitPeriodTests {
    @Test func importedReadingsStayHere() async throws {
        let r = try await Rig()
        defer { r.done() }
        await r.fill()
        let now = Date().timeIntervalSince1970
        try await r.ctx.db.transaction { db in
            try db.run(LimitLog.oldSchema)
            for (t, used) in [(now - 900, 25.0), (now - 900_000, 50.0)] {
                try db.run("INSERT INTO limit_old VALUES('claude_app','claude','5h',?,?,NULL,18000)", [.real(t), .real(used)])
            }
        }
        let local = await r.ask("limit-periods", ["weeks": 1])
        let page = try Wire.decode(LimitPeriodsPage.self, from: #require(local.data))
        #expect(page.old?.map(\.source) == ["claude_app"])
        #expect(local.text.contains("Earlier periods from other programs (account not known)\nClaude ("))
        let wider = await r.ask("limit-periods", ["weeks": 2])
        let both = try Wire.decode(LimitPeriodsPage.self, from: #require(wider.data))
        #expect(both.old?.map(\.most) == [25, 50])
        #expect(page.periods.isEmpty && page.since == nil)
        for answer in [await r.ask("limit-periods", ["local": true]), await r.ask("limit-periods", as: Rig.far, via: "mini"),
                       await r.ask("limit-periods", as: Rig.far)] {
            #expect(answer.error == nil && answer.data?["old"] == nil && !answer.text.contains("Earlier periods"))
        }
    }

    /// Found in review: any file named by an agent could add millions of made-up readings. Reading a file named by hand is for a person; the known backups stay open to agents.
    @Test func aFileByNameIsForAPerson() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }
        #expect(await r.ask("limit-import-old", ["from": "/x/helper.sqlite"]).error?.code == .ownerOnly)
        #expect(AccessTable.need("limit-import-old") == .agent(.tasks))
    }
    @Test func importIsALocalLoggedAct() async throws {
        let r = try await Rig()
        defer { r.done() }
        await r.fill()
        let verb = "limit-import-old"
        let answer = await r.ask(verb, id: "r_import")
        #expect(answer.error == nil && answer.text == "CodexBar: nothing new; all readings are already here\nClaude: nothing new; all readings are already here")
        let counts = try Wire.decode([OldReadingCount].self, from: #require(answer.data))
        #expect(counts.map(\.source) == ["codexbar", "claude_app"])
        _ = await r.ask(verb, id: "r_import")
        #expect(await r.ask(verb, ["on": "mini"]).error != nil)
        #expect(await r.ask(verb, as: Rig.far, via: "mini").error != nil)
        #expect(r.w.acts.filter { $0 == verb }.count == 1)
    }
}
