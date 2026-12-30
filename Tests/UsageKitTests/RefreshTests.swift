import Foundation
import Testing
import HelperCore
@testable import UsageKit

/// Claude Code writes the file beside its settings each time it answers.
private struct WritesItself: UsageProbe {
    let probe: FakeProbe, provider = Provider.claude, slot = "claude:default"
    var mark: String? { probe.mark }
    func read(_ ask: Ask) async -> ProbeResult { let r = await probe.read(ask); probe.mark(UUID().uuidString); return r }
}

/// Nothing on the disk shows who is signed in, as with Antigravity.
private struct SaysNothing: UsageProbe {
    let probe: FakeProbe, provider = Provider.antigravity, slot = GoogleProbe.slot, holds = GoogleProbe(tool: nil, app: false, proxy: ProxyConfig()).holds
    func read(_ ask: Ask) async -> ProbeResult { await probe.read(ask) }
}

/// Which account is asked when, by which Mac, and which figures count. All figures are made up.
extension EngineTests {
    @discardableResult func round(_ e: UsageEngine, _ seconds: TimeInterval = 0) async -> [AccountUsage] {
        clock.pass(seconds); _ = await e.accounts(fresh: false); await settle(e); return await e.accounts(fresh: false)
    }
    private func snapshot(_ accounts: [AccountUsage], _ id: String) -> MacSnapshot {
        MacSnapshot(id: id, title: id, takenAt: clock.now, accounts: accounts.map { var a = $0; a.signedInOn = [id]; return a })
    }
    /// Makes the helper know that this account works now.
    private func works(_ c: HelperContext, _ account: String, _ provider: Provider = .claude) async throws {
        try await c.db.run("CREATE TABLE IF NOT EXISTS usage_name(id INTEGER PRIMARY KEY,text TEXT UNIQUE)")
        try await c.db.run("INSERT OR IGNORE INTO usage_name VALUES(0,''),(1,?),(2,?)", [.text(provider.rawValue), .text(account)])
        try await c.db.run("CREATE TABLE IF NOT EXISTS usage_request(at REAL,chat INTEGER,provider INTEGER,account INTEGER)")
        try await c.db.run("CREATE INDEX IF NOT EXISTS usage_request_at ON usage_request(at,chat)")
        try await c.db.set("usage_coverage", String(decoding: Wire.encoder().encode(UsageCoverage.Mac(id: "m", title: "m", complete: true, to: clock.now)), as: UTF8.self))
        try await c.db.run("INSERT INTO usage_request VALUES(?,1,1,2)", [.real(clock.now.timeIntervalSince1970 - 1)])
    }
    private var sue: Identity { Identity(provider: .claude, email: "sue@example.com", organisationID: "o9", organisation: "Shop", plan: "pro") }

    @Test func aResetAsksOnlyTheAccountItIsOf() async throws {
        let a = FakeProbe(who, read(100, resetIn: 60)), b = FakeProbe(sue, read(20), slot: "b"), (e, _) = try engine([a, b])
        a.mark("1"); b.mark("1"); await round(e); a.set(read(3, resetIn: 18_060))
        a.mark("2"); b.mark("2")          // Claude Code writes the file beside its settings all the time
        let all = await round(e, 120)
        #expect(a.asked == 2 && b.looked == 1, "\(a.asked) \(b.looked)"); #expect(all.first { $0.id == who.id }?.limits.value?.first?.usedPercent == 3)
    }
    @Test func itsOwnCheckIsNoNewSignIn() async throws {
        let (_, c) = try engine([]), clock = clock, p = FakeProbe(who, read(10, resetIn: 200_000)); p.mark("1")
        let e = UsageEngine(c, probes: { _ in [WritesItself(probe: p)] }, clock: { clock.now }); await round(e); for _ in 0..<12 { await round(e, 300) }
        #expect(p.asked == 5 && p.looked == 5, "an hour: \(p.looked) programs for \(p.asked) answers"); p.mark("another"); await round(e, 300); #expect(p.looked == 6 && p.asked == 5, "a change from outside is still seen")
    }
    @Test func whoIsSignedInIsAskedWithTheLimitsNotBetweenThem() async throws {
        let ana = Identity(provider: .antigravity, email: "ana@example.com"), (_, c) = try engine([]), clock = clock, p = FakeProbe(ana, read(10, resetIn: 200_000))
        let e = UsageEngine(c, probes: { _ in [SaysNothing(probe: p)] }, clock: { clock.now }); await round(e); for _ in 0..<288 { await round(e, 300) }
        #expect(p.asked == 97 && p.looked == 97, "a day: \(p.looked) programs for \(p.asked) answers")
        p.set(.account(Identity(provider: .antigravity, email: "bea@example.com"))); for _ in 0..<3 { await round(e, 300) }; #expect(await e.accounts(fresh: false).first { $0.email == "bea@example.com" }?.signedInOn.isEmpty == false)
        p.set(.signedOut(why: "Out.", worthShowing: false)); _ = await e.accounts(fresh: true); let out = p.looked; for _ in 0..<3 { await round(e, 300) }; #expect(p.looked == out + 3, "without an account it is looked at as before")
    }
    /// The Mac that read it last asks. The others hear its answer a moment later.
    @Test func threeMacsAskOnceAfterAReset() async throws {
        let probes = (0..<3).map { _ in FakeProbe(who, read(90, resetIn: 1000)) }, engines = try probes.map { try engine([$0]).0 }
        var lists: [[AccountUsage]] = [[], [], []]
        for i in 0..<3 { lists[i] = await round(engines[i], 5) }
        func minute() async { clock.pass(60); for i in 0..<3 { await engines[i].heard((0..<3).filter { $0 != i }.map { snapshot(lists[$0], "mac\($0)") }) }; for i in 0..<3 { lists[i] = await round(engines[i]) } }
        for _ in 0..<15 { await minute() }
        let before = probes.map(\.asked).reduce(0, +)
        for p in probes { p.set(read(1, resetIn: 18_000)) }
        for _ in 0..<7 { await minute() }
        #expect(probes.map(\.asked).reduce(0, +) - before == 1, "\(probes.map(\.asked)) \(before)")
        #expect(lists.allSatisfy { $0.first?.limits.value?.first?.usedPercent == 1 && $0.first?.limits.state == .live })
    }
    /// The one whose turn it is does not answer.
    @Test func anotherMacTakesOverWhenTheFirstSaysNothing() async throws {
        let p = FakeProbe(who, read(90, resetIn: 1000)), (e, _) = try engine([p]); var other = try #require(await round(e).first)
        clock.pass(700); other.limits.at = clock.now; await e.heard([snapshot([other], "mini")]); await round(e); let asked = p.asked
        for (seconds, want) in [(300.0, 0), (80.0, 0), (80.0, 0), (60.0, 1)] { clock.pass(seconds); await e.heard([snapshot([other], "mini")]); await round(e); #expect(p.asked - asked == want, "\(seconds)") }
    }
    @Test func threeMacsWorkingAllDayAskOneAtATime() async throws {
        let probes = (0..<3).map { _ in FakeProbe(who, read(10, resetIn: 200_000)) }, all = try probes.map { try engine([$0]) }
        var lists: [[AccountUsage]] = [[], [], []]
        for i in 0..<3 { try await works(all[i].1, who.id) }
        for n in 0..<1440 {
            for i in 0..<3 where n % 5 == i { try await works(all[i].1, who.id) }
            for i in 0..<3 { await all[i].0.heard((0..<3).filter { $0 != i && !lists[$0].isEmpty }.map { snapshot(lists[$0], "mac\($0)") }); lists[i] = await round(all[i].0) }
            #expect(lists.allSatisfy { $0.first?.limits.at.map { clock.now.timeIntervalSince($0) <= 1200 } == true }); clock.pass(60)
        }
        let asked = probes.map(\.asked); print("three Macs, one account, a day at work: \(asked)")
        #expect(asked.reduce(0, +) <= 150, "\(asked)")
    }
    /// Another Mac's answer left the week out and carries an older figure of it. Ours was read later.
    @Test func theNewerFigureOfEachWindowStays() async throws {
        func w(_ id: String, _ used: Double, _ reset: Double) -> LimitWindow { .init(id: id, title: id, usedPercent: used, resetsAt: clock.now.addingTimeInterval(reset), durationSeconds: id == "5h" ? 18_000 : 604_800) }
        let p = FakeProbe(who, .read([w("5h", 40, 9000), w("week", 50, 90_000)], source: "test")), (e, _) = try engine([p]); let old = clock.now; clock.pass(500)
        var other = try #require(await round(e).first); let mine = clock.now
        clock.pass(200); other.limits.at = clock.now; other.limits.value![0].usedPercent = 45; other.limits.value![1].usedPercent = 30; other.limits.value![1].readAt = old
        await e.heard([snapshot([other], "mini")]); let a = try #require(await round(e).first)
        #expect(a.limits.at == clock.now && a.limits.value?.map(\.usedPercent) == [45, 50], "\(a.limits)"); #expect(a.limits.value?[1].readAt == mine, "with its own age")
        // And a newer one of theirs counts.
        other.limits.value![1].readAt = clock.now - 10; other.limits.value![1].usedPercent = 51; clock.pass(1); other.limits.at = clock.now; await e.heard([snapshot([other], "mini")])
        #expect(await round(e).first?.limits.value?[1].usedPercent == 51)
    }
    /// Five hours turned over and the week was left out of the answer.
    @Test func eachWindowHasItsOwnAge() async throws {
        let week = LimitWindow(id: "week", title: "Week", usedPercent: 60, resetsAt: clock.now + 90_000, durationSeconds: 604_800), five = LimitWindow(id: "5h", title: "5 hours", usedPercent: 99, resetsAt: clock.now + 100, durationSeconds: 18_000)
        let p = FakeProbe(who, .read([five, week], source: "test")), (e, _) = try engine([p]); await round(e); let first = clock.now
        p.set(read(1, resetIn: 18_100)); let a = try #require(await round(e, 170).first)
        #expect(a.limits.state == .live && a.limits.at == clock.now && a.limits.value?.map(\.usedPercent) == [1, 60] && a.limits.value?.map(\.readAt) == [nil, first])
    }
    @Test func anotherMacsRefusalHoldsHere() async throws {
        let p = FakeProbe(who, read(10)), q = FakeProbe(sue, read(20), slot: "b"), (e, _) = try engine([p, q]); var other = try #require(await round(e).first { $0.id == who.id })
        clock.pass(600); other.limits.state = .lastKnown; other.limits.why = "Claude refused the check: asked too often. Next try in 28 min."; await e.heard([snapshot([other], "mini")])
        clock.pass(400); await round(e); _ = await e.accounts(fresh: true); #expect(p.asked == 1 && q.asked >= 2, "only the account it was about: \(p.asked) \(q.asked)")
        await e.heard([]); clock.pass(600); await round(e); #expect(p.asked == 1, "the Mac that was told may go away")
        clock.pass(700); await round(e); #expect(p.asked == 2)
        #expect(Refusal.wait("No answer. Next try in 28 min.") == nil && Refusal.wait("Claude refused the check: asked too often.") == nil && Refusal.wait(nil) == nil)
    }
    @Test func aFastBurnIsReadSooner() async throws {
        let p = FakeProbe(who, read(10, resetIn: 17_000)), (e, c) = try engine([p]); await round(e)
        func busy(_ seconds: TimeInterval) async throws { clock.pass(seconds); try await works(c, who.id); await round(e) }
        for _ in 0..<2 { try await busy(300) }; #expect(p.asked == 1, "one reading says nothing of the speed")
        p.set(read(28, resetIn: 16_400)); try await busy(300); #expect(p.asked == 2)
        try await busy(301); #expect(p.asked == 3, "18 points in 15 minutes")
        // Now it goes slowly. Half an hour later nothing of the fast part is left, and it is back to the usual interval.
        p.set(read(28.5, resetIn: 15_800)); for _ in 0..<8 { try await busy(301) }; let asked = p.asked
        for _ in 0..<6 { try await busy(301) }; #expect(p.asked == asked + 2, "\(p.asked) \(asked)")
    }
    @Test func aCheckThatFailedOnWakingIsTriedOnceMore() async throws {
        let p = FakeProbe(who, read(10)), (e, _) = try engine([p]); await round(e); p.set(.failed("No answer."))
        await round(e, 30_000); #expect(p.asked == 2); p.set(read(12))
        await round(e, 61); #expect(p.asked == 3, "the network came a moment late"); #expect(await e.accounts(fresh: false).first?.limits.state == .live)
        p.set(.failed("No answer.")); await round(e, 30_000); #expect(p.asked == 4); for _ in 0..<4 { await round(e, 61) }; #expect(p.asked == 5, "once, then the usual wait")
    }
    @Test func aChatThatShowsTheNewPeriodSparesTheProgram() async throws {
        let sam = Identity(provider: .codex, email: "sam@example.com", organisationID: "w1", organisation: "Studio", plan: "pro"), week = clock.now + 300_000, five = clock.now + 600
        func own(_ a: Double, _ reset: Date) -> LimitsResult { .read([.init(id: "5h", title: "5 hours", usedPercent: a, resetsAt: reset, durationSeconds: 18_000), .init(id: "week", title: "Week", usedPercent: 30, resetsAt: week, durationSeconds: 604_800)], source: "codex app-server") }
        let p = FakeProbe(sam, own(90, five), slot: "codex:default"); p.mark("a"); let (e, c) = try engine([p]); await round(e); await round(e, 500); #expect(p.asked == 1)
        try await c.db.run("CREATE TABLE usage_seen_limit(folder TEXT NOT NULL, name TEXT NOT NULL, resets INTEGER NOT NULL, at REAL NOT NULL, body TEXT NOT NULL, PRIMARY KEY(folder,name,resets)) WITHOUT ROWID")
        clock.pass(165); let body = #"{"primary":{"usedPercent":2,"windowDurationMins":300,"resetsAt":\#(Int(five.timeIntervalSince1970) + 18_000)},"secondary":{"usedPercent":31,"windowDurationMins":10080,"resetsAt":\#(Int(week.timeIntervalSince1970))}}"#
        try await c.db.run("INSERT INTO usage_seen_limit VALUES('codex:default','codex',1,?,?)", [.real(clock.now.timeIntervalSince1970 - 5), .text(body)])
        let a = try #require(await round(e).first); #expect(p.asked == 1 && a.limits.value?.map(\.usedPercent) == [2, 31] && a.limits.state == .live, "\(p.asked) \(a.limits)")
    }
    /// The reset itself goes into the fact that the panel shows, once, from this Mac's own check and across a restart.
    @Test func theNewPeriodIsWrittenDownOnce() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "usage-" + UUID().uuidString), p = FakeProbe(who, read(95, resetIn: 400)), id = who.id
        let (e, c) = try engine([p], dir); await round(e); #expect(try await c.db.atomically { try LimitReset.latest([id], $0) }.isEmpty)
        p.set(read(1, resetIn: 18_400)); await round(e, 470); let seen = clock.now
        let (f, d) = try engine([p], dir); _ = await f.accounts(fresh: true); clock.pass(1000); _ = await f.accounts(fresh: true)
        let all = try await d.db.atomically { try LimitReset.latest([id], $0) }; #expect(all.count == 1 && all[0].observedAt == seen && all[0].usedBefore == 95 && all[0].used == 1)
    }

    /// Three Macs, all watched, one account in heavy use: one of them asks every three minutes, and everything ends with the watcher.
    @Test func watchedMacsStillAskOneAtATime() async throws {
        let probes = (0..<3).map { _ in FakeProbe(who, read(5, resetIn: 17_000)) }, all = try probes.map { try engine([$0]) }, reset = clock.now + 17_000
        var lists: [[AccountUsage]] = [[], [], []], used = 5.0
        func minute(watched: Bool) async throws {
            clock.pass(60); used += 0.8
            for i in 0..<3 {
                probes[i].set(read(used, resetIn: reset.timeIntervalSince(clock.now))); try await works(all[i].1, who.id)
                if watched { await all[i].0.watch(until: clock.now + 90) } else { await all[i].0.watch(until: .distantPast) }
                await all[i].0.heard((0..<3).filter { $0 != i && !lists[$0].isEmpty }.map { snapshot(lists[$0], "mac\($0)") }); lists[i] = await round(all[i].0)
            }
        }
        for _ in 0..<31 { try await minute(watched: false) }
        var from = probes.map(\.asked).reduce(0, +); for _ in 0..<30 { try await minute(watched: true) }
        let asked = probes.map(\.asked).reduce(0, +) - from; #expect((8...12).contains(asked), "half an hour: \(asked) \(probes.map(\.asked))")
        #expect(lists.allSatisfy { $0.first?.limits.at.map { clock.now.timeIntervalSince($0) <= 300 } == true })
        from = probes.map(\.asked).reduce(0, +); for _ in 0..<30 { try await minute(watched: false) }
        let after = probes.map(\.asked).reduce(0, +) - from; #expect(after <= 7, "nobody watches: \(after)")
    }
}
