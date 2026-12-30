import Foundation
import Testing
import HelperCore
@testable import UsageKit

/// Fewer child programs, and Codex's own figures from its chats. All figures are made up.
extension EngineTests {
    @Test func nothingIsStartedWhenNothingChanged() async throws {
        let p = FakeProbe(who, read(10)); p.mark("a"); let (e, _) = try engine([p])
        _ = await e.accounts(fresh: true); #expect(p.looked == 1)
        for _ in 0..<2 { clock.pass(310); _ = await e.accounts(fresh: false); await settle(e) }
        #expect(p.looked == 1, "10 minutes on, nothing is due")
        clock.pass(310); _ = await e.accounts(fresh: false); await settle(e); #expect(p.looked == 2 && p.asked == 2, "due after 15 minutes")
        p.mark("b"); clock.pass(310); _ = await e.accounts(fresh: false); await settle(e); #expect(p.looked == 3 && p.asked == 2, "a changed sign-in is looked at within 5 minutes, as before")
        clock.pass(1); _ = await e.accounts(fresh: true); #expect(p.looked == 4, "asking for it by hand always looks")
    }
    @Test func aPlaceThatCannotBeReadIsLeftAloneForLonger() async throws {
        let p = FakeProbe(who, read(10)); p.mark("a"); p.set(.couldNotCheck("No answer.")); let (e, _) = try engine([p])
        _ = await e.accounts(fresh: false); await settle(e)
        for _ in 0..<24 { clock.pass(300); _ = await e.accounts(fresh: false); await settle(e) }          // two hours
        #expect((3...6).contains(p.looked)); let was = p.looked
        p.mark("b"); p.set(.account(who)); clock.pass(300); _ = await e.accounts(fresh: false); await settle(e); #expect(p.looked == was + 1 && p.asked == 1)
    }
    @Test func failuresAreTriedLessOften() {
        var a = AccountRow(id: "claude/x", provider: .claude); let t = Date(timeIntervalSince1970: 1_800_000_000)
        func gap() -> Double { Schedule.gap(a, every: 15) / 60 }
        for want in [15.0, 30, 60, 60] { a = Schedule.after(a, .failed("No."), now: t); #expect(gap() == want) }
        #expect(Schedule.due(a, fresh: true, every: 15, now: t.addingTimeInterval(61)), "asking by hand still works")
        a = Schedule.after(a, .read([], source: "x"), now: t); #expect(gap() == 15)
        a = Schedule.after(a, .refused("Too often."), now: t); #expect(!Schedule.due(a, fresh: true, every: 15, now: t.addingTimeInterval(1700)))
        a = Schedule.after(a, .refused("Too often.", after: 20_000), now: t); #expect(a.notBefore == t.addingTimeInterval(20_000), "it said for how long")
    }
    @Test func aLimitLeftOutKeepsItsOwnTime() {
        let t = Date(timeIntervalSince1970: 1_800_000_000); func w(_ id: String, _ p: Double?, _ reset: Double = 90_000) -> LimitWindow { .init(id: id, title: id, usedPercent: p, resetsAt: t.addingTimeInterval(reset), durationSeconds: nil) }
        var a = Schedule.after(AccountRow(id: "x", provider: .codex), .read([w("5h", 12), w("week", 45)], source: "s", terms: Terms(allowed: true)), now: t); let five = t.addingTimeInterval(300)
        a = Schedule.after(a, .read([w("5h", 14)], source: "s"), now: five); #expect(a.windows.map(\.usedPercent) == [14, 45] && a.windows.map(\.readAt) == [nil, t] && a.allowed == nil && a.permissionAt == five)
        a = Schedule.after(a, .read([w("5h", 15), w("week", nil)], source: "s"), now: t.addingTimeInterval(600)); #expect(a.windows.map(\.usedPercent) == [15, 45] && a.windows[1].readAt == t, "an empty figure replaces nothing")
        #expect(Schedule.after(a, .read([w("5h", 1)], source: "s"), now: t.addingTimeInterval(86_500)).windows.count == 1); #expect(Schedule.merge([w("week", 9, 100)], from: t, [w("5h", 1)], now: t.addingTimeInterval(200)).count == 1, "it has been reset since")
        a = Schedule.after(a, .unavailable("None.", terms: Terms(allowed: false)), now: t.addingTimeInterval(700)); #expect(a.allowed == false && a.windows.count == 2 && a.readAt == t.addingTimeInterval(600))
    }
    @Test func oneAnswerSaysWhoAndIsTheSameAccount() {
        func start(_ provider: String, _ org: String) -> [String: Any] { ["response": ["response": ["account": ["email": "sam@example.com", "organization": "Studio", "subscriptionType": "Claude Team", "apiProvider": provider], "stored_login_organization_uuid": org]]] }
        let a = ClaudeProbe.identity(fromStart: start("firstParty", "o1"))
        #expect(a?.id == who.id && a?.plan == nil); #expect(ClaudeProbe.identity(fromStart: start("bedrock", "o1")) == nil && ClaudeProbe.identity(fromStart: start("firstParty", "")) == nil)
        #expect(ClaudeProbe.identity(fromStart: ["response": ["subtype": "error"]]) == nil)
    }

    // MARK: Codex's own figures
    private var sam: Identity { Identity(provider: .codex, email: "sam@example.com", organisationID: "w1", organisation: "Studio", plan: "pro") }
    private func own(_ week: Double, five: Double = 5, resets: Date) -> LimitsResult {
        .read([.init(id: "5h", title: "5 hours", usedPercent: five, resetsAt: clock.now.addingTimeInterval(9000), durationSeconds: 18_000), .init(id: "week", title: "Week", usedPercent: week, resetsAt: resets, durationSeconds: 604_800)], source: "codex app-server")
    }
    private func write(_ c: HelperContext, _ week: Double, resets: Date, folder: String = "codex:default", name: String = "codex", credits: String = #""spendControlReached":false,"credits":{"hasCredits":true,"unlimited":false}"#, shortEnd: Date? = nil) async throws {
        try await c.db.run("CREATE TABLE IF NOT EXISTS usage_seen_limit(folder TEXT NOT NULL, name TEXT NOT NULL, resets INTEGER NOT NULL, at REAL NOT NULL, body TEXT NOT NULL, PRIMARY KEY(folder,name,resets)) WITHOUT ROWID")
        let r = Int(resets.timeIntervalSince1970)
        let body = #"{"primary":{"usedPercent":7.5,"windowDurationMins":300,"resetsAt":\#(shortEnd.map { Int($0.timeIntervalSince1970) } ?? (r - 9000))},"secondary":{"usedPercent":\#(week),"windowDurationMins":10080,"resetsAt":\#(r)},\#(credits)}"#
        try await c.db.run("INSERT OR REPLACE INTO usage_seen_limit VALUES(?,?,?,?,?)", [.text(folder), .text(name), .int(Int64(r / 600)), .real(clock.now.timeIntervalSince1970), .text(body)])
    }
    /// Figures from old chats go to an account only when its own answer gave the same reset. The rest are nobody's, and never called complete.
    @Test func olderFiguresGoToWhomTheyAreProvedToBeOf() async throws {
        let week = clock.now.addingTimeInterval(300_000), p = FakeProbe(sam, own(60, resets: week), slot: "codex:default"); p.mark("a"); let (e, c) = try engine([p])
        _ = await e.accounts(fresh: true); let now = clock.now.timeIntervalSince1970, r = Int(week.timeIntervalSince1970)
        try await c.db.transaction { d in
            for (hours, used, resets) in [(-50.0, 81.0, r + 1), (-49, 20, r), (-200, 97, r - 604_800)] { try LimitLog.codex(folder: "codex:default", name: "codex", at: now + hours * 3600, title: nil, .init(used: 5, minutes: 300, resets: Int(now + hours * 3600) + 9000), .init(used: used, minutes: 10_080, resets: resets), d) }
            try LimitLog.codex(folder: "codex:default", name: "codex", at: now - 48 * 3600, title: nil, .init(used: 5, minutes: 300, resets: Int(now - 50 * 3600) + 9000), .init(used: 20, minutes: 10_080, resets: r + 2), d)
        }
        _ = await e.accounts(fresh: true); clock.pass(400); _ = await e.accounts(fresh: true); await settle(e)
        let all = try await c.db.atomically { try LimitLog.periods(from: .distantPast, $0) }.filter { $0.window == "week" }
        #expect(all.first { $0.account == sam.id }?.most == 81 && all.filter { $0.account == sam.id }.count == 1, "\(all)"); let old = try #require(all.first { $0.account == LimitLog.nobody }); #expect(old.most == 97 && !old.complete)
        #expect(try await c.db.run("SELECT 1 x FROM limit_codex WHERE done=0").isEmpty)
    }
    @Test func aNewerFigureFromAChatIsUsedAndSavesAsking() async throws {
        let week = clock.now.addingTimeInterval(300_000), p = FakeProbe(sam, own(32, resets: week), slot: "codex:default"); p.mark("a"); let (e, c) = try engine([p])
        _ = await e.accounts(fresh: true)
        clock.pass(200); try await write(c, 40, resets: week.addingTimeInterval(2))
        var a = try #require(await e.accounts(fresh: false).first)
        #expect(a.limits.value?.map(\.usedPercent) == [7.5, 40] && a.limits.at == clock.now && a.limits.state == .live && a.limits.source == SeenLimits.source)
        #expect(a.paidAfterLimit == true); #expect(try await c.db.points("usage/\(sam.id)/week", from: clock.now.addingTimeInterval(-900), to: clock.now).map(\.value) == [32, 40])
        // While the chats keep giving figures, the program is asked once an hour. When they stop, on the usual schedule.
        for i in 0..<10 { clock.pass(310); try await write(c, 41 + Double(i), resets: week); _ = await e.accounts(fresh: false); await settle(e) }
        #expect(p.asked == 1); clock.pass(310); try await write(c, 60, resets: week); _ = await e.accounts(fresh: false); await settle(e); #expect(p.asked == 2)
        clock.pass(100); try await write(c, 61, resets: week); _ = await e.accounts(fresh: false); clock.pass(910); _ = await e.accounts(fresh: false); await settle(e); #expect(p.asked == 3)
        p.set(own(50, resets: week)); clock.pass(1000); a = try #require(await e.accounts(fresh: true).first); #expect(a.limits.value?.last?.usedPercent == 50, "our own newer check wins")
    }
    @Test func figuresThatCouldBeSomebodyElsesAreLeftOut() async throws {
        let week = clock.now.addingTimeInterval(300_000), p = FakeProbe(sam, own(32, resets: week), slot: "codex:default"); p.mark("a"); let (e, c) = try engine([p])
        _ = await e.accounts(fresh: true); clock.pass(100)
        try await write(c, 90, resets: week.addingTimeInterval(7200))                     // another account's week
        try await write(c, 91, resets: week, folder: "codex:/other")                      // another folder
        try await write(c, 92, resets: week, name: "bonus")                               // another limit
        #expect(await e.accounts(fresh: false).first?.limits.value?.last?.usedPercent == 32)
        clock.pass(-200); try await write(c, 93, resets: week); clock.pass(200); #expect(await e.accounts(fresh: false).first?.limits.value?.last?.usedPercent == 32, "older than our own")
        p.set(.signedOut(why: "Signed out.", worthShowing: false)); clock.pass(100); _ = await e.accounts(fresh: true)
        try await write(c, 94, resets: week); #expect(await e.accounts(fresh: false).first?.limits.value?.last?.usedPercent == 32, "nobody is signed in there now")
    }
    @Test func paidCreditsAreSaidOnlyWhenKnown() {
        #expect(CodexProbe.paid(["credits": ["hasCredits": true, "unlimited": false], "spendControlReached": false]) == true); #expect(CodexProbe.paid(["credits": ["hasCredits": false, "unlimited": false]]) == false); #expect(CodexProbe.paid(["credits": ["hasCredits": true]]) == nil && CodexProbe.paid(["spendControlReached": true]) == false)
        #expect(CodexProbe.paid(["credits": ["hasCredits": true, "unlimited": false], "spendControlReached": true]) == false); #expect(CodexProbe.paid(["primary": ["usedPercent": 1]]) == nil && CodexProbe.paid(nil) == nil)
        #expect(ClaudeProbe.paid(["extra_usage": ["is_enabled": true, "user_disabled": false]]) == true); #expect(ClaudeProbe.paid(["extra_usage": ["is_enabled": true, "user_disabled": true]]) == false); #expect(ClaudeProbe.paid([:]) == nil)
    }
    // MARK: What the review found
    @Test func aChildThatKeepsTheOutputOpenHoldsNothingUp() throws {
        func run(_ script: String, _ limit: Double) throws -> String { String(decoding: try Capture.run("/bin/sh", ["-c", script], env: [:], cwd: "/", timeout: limit), as: UTF8.self) }
        let t = Date(); #expect(try run("sleep 3 & echo '{\"loggedIn\":false}'; exit 1", 10) == "{\"loggedIn\":false}\n", "the answer is used, whatever the exit code"); #expect(Date().timeIntervalSince(t) < 2)
        let u = Date(); #expect(throws: LineProcess.Problem.self) { try run("sleep 3", 0.1) }; #expect(Date().timeIntervalSince(u) < 2)
        #expect(try run("i=0; while [ $i -lt 3000 ]; do echo 0123456789012345678901234567890123456789; i=$((i+1)); done", 20).count == 123_000)
    }
    @Test func oneUnreadableAccountLeavesTheOthersAlone() async throws {
        let sue = Identity(provider: .claude, email: "sue@example.com", organisationID: "o9", organisation: "Shop", plan: "pro")
        let p = FakeProbe(who, read(65)), q = FakeProbe(sue, read(20), slot: "claude:b"); let (e, c) = try engine([p, q]); _ = await e.accounts(fresh: true)
        p.set(.refused("Too often.")); clock.pass(1000); _ = await e.accounts(fresh: true); let asked = p.asked
        try await c.db.run("UPDATE usage_account SET windows='{oops' WHERE id=?", [.text(sue.id)])
        q.set(.failed("No.")); clock.pass(1000); var all = await e.accounts(fresh: true)
        #expect(p.asked == asked, "its delay still holds"); #expect(all.first { $0.id == who.id }?.limits.value?.first?.usedPercent == 65)
        #expect(all.first { $0.id == sue.id }?.limits.why?.contains("Saved limits could not be read") == true)
        #expect(try await c.db.run("SELECT windows FROM usage_account WHERE id=?", [.text(sue.id)]).first?["windows"]?.string == "{oops", "kept until a good reading replaces it")
        q.set(read(21)); clock.pass(1000); all = await e.accounts(fresh: true); #expect(all.first { $0.id == sue.id }?.limits.value?.first?.usedPercent == 21)
    }
    @Test func whenNothingCanBeOpenedNothingIsAskedOrReplaced() async throws {
        let p = FakeProbe(who, read(65)); let (e, c) = try engine([p]); _ = await e.accounts(fresh: true)
        try await c.db.run("ALTER TABLE usage_account RENAME TO hidden"); clock.pass(1000)
        let a = await e.accounts(fresh: true); #expect(p.asked == 1 && a.first?.limits.value?.first?.usedPercent == 65 && a.first?.limits.state == .lastKnown && a.first?.limits.why?.contains("could not be opened") == true)
        try await c.db.run("ALTER TABLE hidden RENAME TO usage_account"); p.set(read(70)); clock.pass(1000); #expect(await e.accounts(fresh: true).first?.limits.value?.first?.usedPercent == 70)
        let (f, d) = try engine([p]); try await d.db.run("CREATE TABLE usage_account(id TEXT)"); let b = await f.accounts(fresh: true); #expect(!b.isEmpty && b.allSatisfy { $0.limits.why?.contains("could not be opened") == true })
    }
    @Test func shortLimitsKeepTheirOwnNames() {
        func set(_ a: Any, _ b: Any, _ x: Any = 25, _ y: Any = 98) -> [LimitWindow] { CodexProbe.windows(["codex": ["primary": ["usedPercent": x, "windowDurationMins": a, "resetsAt": 1_730_947_200], "secondary": ["usedPercent": y, "windowDurationMins": b, "resetsAt": 1_730_947_200]]]) }
        let w = set(15, 20); #expect(w.map(\.id) == ["15m", "20m"] && w.map(\.title) == ["15 min", "20 min"] && w.map(\.usedPercent) == [25, 98] && w[0].durationSeconds == 900 && w[0].resetsAt == Date(timeIntervalSince1970: 1_730_947_200))
        #expect(set(300, 10_080).map(\.id) == ["5h", "week"]); #expect(set(299, 10_079).map(\.id) == ["5h", "week"]); #expect(set(90, 2880).map(\.id) == ["90m", "2d"]); #expect(set(60, 1440).map(\.title) == ["1 hour", "1 day"])
        let same = set(300, 300); #expect(same.map(\.id) == ["5h", "5h-secondary"] && same.map(\.usedPercent) == [25, 98])
        let none = set(NSNull(), true); #expect(none.map(\.id) == ["primary", "secondary"] && none.allSatisfy { $0.durationSeconds == nil }); #expect(set(300, 10_080, false, true).allSatisfy { $0.usedPercent == nil }, "false is not 0 %")
    }
    @Test func permissionIsCarriedNextToTheFigures() async throws {
        func answer(_ v: Any?) -> Bool?? { var r: [String: Any] = ["rateLimits": ["primary": ["usedPercent": 25, "windowDurationMins": 300]]]; r["ordinaryUsageAllowed"] = v; if case .read(_, _, let t) = CodexProbe.limits(["result": r]) { return t.allowed }; return nil }
        #expect(answer(true) == .some(true)); #expect(answer(false) == .some(false)); #expect(answer(NSNull()) == .some(nil)); #expect(answer(nil) == .some(nil))
        let week = clock.now.addingTimeInterval(300_000), w = LimitWindow(id: "week", title: "Week", usedPercent: 25, resetsAt: week, durationSeconds: 604_800)
        let p = FakeProbe(sam, .read([w], source: "codex app-server", terms: Terms(allowed: false)), slot: "codex:default"); p.mark("a"); let (e, c) = try engine([p])
        #expect(await e.accounts(fresh: true).first?.ordinaryUsageAllowed == false)
        clock.pass(400); try await write(c, 26, resets: week); #expect(await e.accounts(fresh: false).first?.ordinaryUsageAllowed == false, "a figure from a chat gives no permission"); await settle(e)
        p.set(.read([w], source: "codex app-server", terms: Terms(allowed: true))); clock.pass(600); try await write(c, 26, resets: week); _ = await e.accounts(fresh: false); await settle(e)
        #expect(p.asked == 2, "after a refusal its own check keeps the usual pace"); #expect(await e.accounts(fresh: false).first?.ordinaryUsageAllowed == true)
        p.set(.read([w], source: "codex app-server")); clock.pass(1000); #expect(await e.accounts(fresh: true).first?.ordinaryUsageAllowed == .some(nil))
    }
    @Test func aChangedSignInStopsTheChatsAtOnce() async throws {
        let week = clock.now.addingTimeInterval(300_000), p = FakeProbe(sam, own(96, resets: week), slot: "codex:default"); p.mark("a"); let (e, c) = try engine([p]); _ = await e.accounts(fresh: true)
        let bea = Identity(provider: .codex, email: "bea@example.com", organisationID: "w2", plan: "pro")
        clock.pass(60); p.mark("b"); p.set(.account(bea)); p.set(own(3, resets: week)); clock.pass(60); try await write(c, 15, resets: week.addingTimeInterval(60)); clock.pass(60)
        var all = await e.accounts(fresh: false); #expect(all.first { $0.id == sam.id }?.limits.value?.last?.usedPercent == 96); await settle(e)
        all = await e.accounts(fresh: false); #expect(all.first { $0.id == sam.id }?.limits.value?.last?.usedPercent == 96 && all.first { $0.id == bea.id }?.limits.value?.last?.usedPercent == 3, "looked at again at once, and the figure in between is nobody's")
        #expect(try await c.db.points("usage/\(sam.id)/week", from: clock.now.addingTimeInterval(-900), to: clock.now).compactMap(\.value) == [96])
        // Without anything to show a change, the chats are not used at all.
        let q = FakeProbe(sam, own(32, resets: week), slot: "codex:default"); let (f, d) = try engine([q]); _ = await f.accounts(fresh: true); clock.pass(100); try await write(d, 40, resets: week); #expect(await f.accounts(fresh: false).first?.limits.value?.last?.usedPercent == 32)
    }
    @Test func aChatNeverMendsAFailedCheckNorHalfAReading() async throws {
        let week = clock.now.addingTimeInterval(300_000), p = FakeProbe(sam, own(25, resets: week), slot: "codex:default"); p.mark("a"); let (e, c) = try engine([p]); _ = await e.accounts(fresh: true)
        // Two small steps must not add up to another week.
        for (i, off) in [100.0, 200].enumerated() { clock.pass(20); try await write(c, 40 + Double(i), resets: week.addingTimeInterval(off)); _ = await e.accounts(fresh: false) }
        #expect(await e.accounts(fresh: false).first?.limits.value?.last?.usedPercent == 40)
        p.set(.unavailable("None.", terms: Terms(allowed: false))); clock.pass(1000); _ = await e.accounts(fresh: true); clock.pass(20); try await write(c, 41, resets: week)
        let a = try #require(await e.accounts(fresh: false).first); #expect(a.ordinaryUsageAllowed == false && a.limits.state == .lastKnown && a.limits.value?.last?.usedPercent == 40)
    }
    @Test func anAnswerIsSavedWholeOrNotAtAll() async throws {
        let week = clock.now.addingTimeInterval(300_000), p = FakeProbe(sam, .read([.init(id: "5h", title: "5 hours", usedPercent: 25, resetsAt: week, durationSeconds: nil), .init(id: "week", title: "Week", usedPercent: 25, resetsAt: week, durationSeconds: nil)], source: "s", terms: Terms(allowed: true)), slot: "codex:default"); let (e, c) = try engine([p])
        #expect(await e.accounts(fresh: true).first?.ordinaryUsageAllowed == true); let start = clock.now
        try await c.db.run("CREATE TRIGGER stop BEFORE INSERT ON sample WHEN NEW.series LIKE '%/week' BEGIN SELECT RAISE(ABORT,'no'); END")
        p.set(own(50, resets: week)); clock.pass(1000); let a = try #require(await e.accounts(fresh: true).first); #expect(a.limits.state == .lastKnown && a.limits.value?.first?.usedPercent == 25 && a.ordinaryUsageAllowed == nil && a.limits.at == start && a.limits.why?.contains("could not be saved") == true)
        #expect(try await c.db.points("usage/\(sam.id)/5h", from: start, to: clock.now).count == 1); try await c.db.run("DROP TRIGGER stop"); clock.pass(1000); #expect(await e.accounts(fresh: true).first?.limits.state == .live)
    }
    @Test func aYesThatCouldNotBeReplacedStaysBlockedUntilTheAnswerIsSaved() async throws {
        let week = clock.now.addingTimeInterval(300_000); func says(_ p: Double, _ ok: Bool) -> LimitsResult { .read([.init(id: "week", title: "Week", usedPercent: p, resetsAt: week, durationSeconds: nil)], source: "s", terms: Terms(allowed: ok)) }
        let p = FakeProbe(sam, says(25, true), slot: "codex:default"); let (e, c) = try engine([p]); _ = await e.accounts(fresh: true)
        try await c.db.run("CREATE TRIGGER stop BEFORE INSERT ON sample WHEN NEW.series LIKE '%/week' BEGIN SELECT RAISE(ABORT,'no'); END")
        p.set(says(98, false)); clock.pass(61); #expect(await e.accounts(fresh: true).first?.hasRoom(below: 90, at: clock.now) == false)
        try await c.db.run("DROP TRIGGER stop"); clock.pass(310); _ = await e.accounts(fresh: false); await settle(e); let a = try #require(await e.accounts(fresh: false).first)
        #expect(p.asked == 2 && !a.hasRoom(below: 90, at: clock.now) && a.limits.value?.first?.usedPercent == 98 && a.ordinaryUsageAllowed == false, "the same no, saved by now, and nobody was asked again: \(a)")
        p.set(says(20, true)); clock.pass(1000); #expect(await e.accounts(fresh: true).first?.hasRoom(below: 90, at: clock.now) == true)
    }
    @Test func aSignInThatChangedToAnotherWorkspaceOfTheSameNameIsProvedFirst() async throws {
        let week = clock.now.addingTimeInterval(300_000), one = Identity(provider: .codex, email: "sam@example.com", organisation: "Studio")
        func says(_ id: String) -> LimitsResult { .read([.init(id: "week", title: "Week", usedPercent: 25, resetsAt: week, durationSeconds: nil)], source: "s", terms: Terms(allowed: true, account: id)) }
        func times(_ c: HelperContext) async throws -> [[Double?]] { try await c.db.run("SELECT since,until FROM usage_signin WHERE folder='codex:default' ORDER BY since").map { [$0["since"]?.double, $0["until"]?.double] } }
        for refused in [false, true] {
            let p = FakeProbe(one, says("w1"), slot: "codex:default"); p.mark("a"); let (e, c) = try engine([p]); _ = await e.accounts(fresh: true)
            if refused { p.set(.refused("Too often.", after: 5000)); clock.pass(61); _ = await e.accounts(fresh: true) }
            let sure = clock.now; clock.pass(300); p.mark("b"); p.set(says("w2")); clock.pass(10); _ = await e.accounts(fresh: false); await settle(e)
            #expect(p.asked == 2, "\(refused)"); var rows = try await times(c); #expect(rows.count == (refused ? 1 : 2)); #expect(rows[0][1] == sure.timeIntervalSince1970, "the first ends where it was last certain")
            if refused {   // It may not be asked yet: the time in between is nobody's.
                #expect(await e.accounts(fresh: false).filter { $0.limits.state == .live }.isEmpty)
                clock.pass(6000); _ = await e.accounts(fresh: false); await settle(e); rows = try await times(c); #expect(p.asked == 3 && rows.count == 2 && rows.last?[0] == clock.now.timeIntervalSince1970)
            }
            #expect(await e.accounts(fresh: false).count == 2)
        }
    }
    @Test func theLimitsOfAnotherAccountAreNobodysWhateverTheyLack() {
        let me = Identity(provider: .codex, email: "sam@example.com", organisationID: "w1"), good = LimitWindow(id: "week", title: "Week", usedPercent: 20, resetsAt: nil, durationSeconds: nil)
        for r in [LimitsResult.read([good], source: "s", terms: Terms(allowed: true, account: "w2")), .unavailable("None.", terms: Terms(allowed: true, account: "w2"))] { if case .failed = CodexProbe.agreed(r, who: me) {} else { Issue.record("\(r)") } }
        if case .unavailable = CodexProbe.agreed(.unavailable("None.", terms: Terms(allowed: true, account: "w1")), who: me) {} else { Issue.record("its own") }
    }
    @Test func aChatThatDoesNotSayKeepsThePaidCreditsWarning() async throws {
        let week = clock.now.addingTimeInterval(18_000), w = LimitWindow(id: "week", title: "Week", usedPercent: 80, resetsAt: week, durationSeconds: 604_800), five = LimitWindow(id: "5h", title: "5 hours", usedPercent: 5, resetsAt: week.addingTimeInterval(-9000), durationSeconds: 18_000)
        for (credits, want) in [(#""credits":{"hasCredits":true,"unlimited":false}"#, true), (#""planType":"pro""#, true), (#""credits":{"hasCredits":false,"unlimited":false}"#, false), (#""spendControlReached":true,"credits":{"hasCredits":true,"unlimited":false}"#, false)] as [(String, Bool?)] {
            let p = FakeProbe(sam, .read([five, w], source: "s", terms: Terms(paid: true, allowed: true)), slot: "codex:default"); p.mark("a"); let (e, c) = try engine([p]); _ = await e.accounts(fresh: true)
            // A late chat from before a reset cannot cancel a paid-credit warning, even at higher usage.
            clock.pass(50)
            try await write(c, 99, resets: week, credits: #""credits":{"hasCredits":false,"unlimited":false}"#, shortEnd: week.addingTimeInterval(-9500))
            let stale = try #require(await e.accounts(fresh: false).first)
            #expect(stale.limits.value?.last?.usedPercent == 80)
            #expect(stale.paidAfterLimit == true)
            clock.pass(50)
            try await write(c, 98, resets: week, credits: credits)
            let a = try #require(await e.accounts(fresh: false).first)
            #expect(a.limits.value?.last?.usedPercent == 98, "\(credits)")
            #expect(a.paidAfterLimit == want, "\(credits)")
        }
    }
    @Test func anOlderHelperInBetweenLosesNothing() async throws {
        let week = clock.now.addingTimeInterval(300_000); func sql(_ d: Date?) -> Database.Value { d.map { .real($0.timeIntervalSince1970) } ?? .null }
        // Word for word what dffaa77 writes: every column it knows, and nothing else.
        func old(_ c: HelperContext, _ a: AccountRow) async throws {
            var w = a.windows; for i in w.indices { w[i].readAt = nil; w[i].extra = nil }
            try await c.db.run("INSERT OR REPLACE INTO usage_account(id,provider,email,organisation,plan,windows,source,read_at,asked_at,problem,refusals,not_before,first_seen) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)", [.text(a.id), .text(a.provider.rawValue), a.email.map { .text($0) } ?? .null, .null, .null, .text(String(decoding: try Wire.encoder().encode(w), as: UTF8.self)), .text(a.source), sql(a.readAt), sql(a.askedAt), a.problem.map { .text($0) } ?? .null, .int(Int64(a.refusals)), sql(a.notBefore), sql(a.firstSeen)])
        }
        let (_, c) = try engine([]), store = UsageStore(db: c.db); try await store.prepare(); let t = Date(timeIntervalSince1970: 1_800_000_000)
        var one = AccountRow(id: "codex/1", provider: .codex, firstSeen: t); one.native = "n"; one.said = "codex/1"
        one = Schedule.after(one, .read([.init(id: "5h", title: "5", usedPercent: 4, resetsAt: week, durationSeconds: nil), .init(id: "week", title: "W", usedPercent: 50, resetsAt: week, durationSeconds: nil)], source: "s", terms: Terms(paid: true, allowed: true)), now: t)
        one = Schedule.after(one, .read([.init(id: "5h", title: "5", usedPercent: 5, resetsAt: week, durationSeconds: nil)], source: "s", terms: Terms(paid: true, allowed: true)), now: t.addingTimeInterval(100)); for i in 1...3 { one = Schedule.after(one, .failed("No."), now: t.addingTimeInterval(200 * Double(i))) }
        let first = one; try await c.db.transaction { try UsageStore.save(first, $0) }; #expect(try await store.all() == [one])
        // It tried and failed: the reading is still the same, so what came with it still counts.
        var x = one; x.askedAt = t.addingTimeInterval(5000); x.problem = "Old words."; try await old(c, x); var back = try #require(try await store.all().first)
        #expect(back.allowed == true && back.paid == true && back.permissionAt == one.permissionAt && back.failures == 3 && back.native == "n" && back.resets == one.resets && back.windows[1].readAt == t)
        // It read new figures: nobody has said that work may go on past those.
        x.windows[0].usedPercent = 97; x.readAt = t.addingTimeInterval(6000); x.askedAt = x.readAt; x.problem = nil; try await old(c, x); back = try #require(try await store.all().first)
        #expect(back.allowed == nil && back.paid == nil && back.permissionAt == nil && back.failures == 0 && back.windows[0].usedPercent == 97 && back.native == "n" && back.resets["5h"] != nil)
        // It can still add to the list of who was signed in where.
        let p = FakeProbe(sam, own(5, resets: week)); let (e, d) = try engine([p]); _ = await e.accounts(fresh: true); try await d.db.run("INSERT INTO usage_signin VALUES('claude:b','claude/b',1,NULL)"); #expect(try await signInCount(d) == 2)
    }
    @Test func theProvidersOwnIDTellsAccountsApart() async throws {
        func said(_ name: String) -> Identity { Identity(provider: .codex, email: "sam@example.com", organisation: name) }
        func own(_ p: Double, _ id: String) -> LimitsResult { .read([.init(id: "week", title: "Week", usedPercent: p, resetsAt: nil, durationSeconds: nil)], source: "s", terms: Terms(account: id)) }
        let a = FakeProbe(said("Shop"), own(10, "w1"), slot: "codex:default"), b = FakeProbe(said("Shop"), own(70, "w2"), slot: "codex:/b"); let (e, c) = try engine([a, b])
        var all = await e.accounts(fresh: true); #expect(all.count == 2 && Set(all.map(\.id)).count == 2 && Set(all.compactMap { $0.limits.value?.first?.usedPercent }) == [10, 70], "one email, one workspace name, two workspaces"); let ids = Set(all.map(\.id))
        clock.pass(1000); b.set(.account(said("Studio"))); all = await e.accounts(fresh: true); #expect(Set(all.map(\.id)) == ids, "a new name keeps its history"); #expect(a.asked == 2 && b.asked == 2)
        #expect(try await signInCount(c) == 2)
    }
    private func signInCount(_ c: HelperContext) async throws -> Int { try await c.db.run("SELECT 1 x FROM usage_signin").count }
    /// Lets a check that runs in the background finish.
    func settle(_ e: UsageEngine) async { for _ in 0..<400 { if await !e.isChecking { return }; try? await Task.sleep(for: .milliseconds(2)) } }
    @Test func aCommandThatWillNotEndIsStoppedInThreeSteps() async throws {
        let p = try LineProcess("/bin/sh", ["-c", "trap '' TERM; echo '{}'; while :; do sleep 0.1; done"], env: [:], cwd: "/", timeout: 5); _ = try p.next()
        let t = Date(); p.close(); let took = Date().timeIntervalSince(t); #expect(took > 2.5 && took < 5)
        let q = try LineProcess("/bin/sh", ["-c", "read x"], env: [:], cwd: "/", timeout: 5); let u = Date(); q.close(); #expect(Date().timeIntervalSince(u) < 1)
    }
}
