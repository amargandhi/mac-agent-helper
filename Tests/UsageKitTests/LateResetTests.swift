import Foundation
import Testing
import HelperCore
@testable import UsageKit

/// A provider that is late with a reset goes on giving the old period. How soon the new one is seen then, and what that costs. Every clock and figure is made up.
extension EngineTests {
    private func late(_ used: Double = 100, extra: Bool = false) -> AccountRow {
        let t = clock.now; var w = LimitWindow(id: "5h", title: "5 hours", usedPercent: used, resetsAt: t, durationSeconds: 18_000); if extra { w.id = "5h-claude"; w.extra = true }
        return AccountRow(id: who.id, provider: .claude, windows: [w], source: "s", readAt: t + 60, askedAt: t + 60)
    }
    @Test func aLateResetIsAskedForSoonerOnlyWhileSomebodyWorksOrLooks() {
        let t = clock.now, rest = Schedule.Work(lastAt: t - 4000, isWorking: false), work = Schedule.Work(lastAt: t + 200, isWorking: true)
        func due(_ a: AccountRow, _ after: TimeInterval, _ w: Schedule.Work?, every: Int = 15, watched: Bool = false) -> Bool { Schedule.due(a, fresh: false, every: every, now: t + 60 + after, work: w, watched: watched) }
        for a in [late(), late(40), late(extra: true)] {
            #expect(!due(a, 890, rest) && due(a, 900, rest), "at rest it stays the usual interval")
            #expect(!due(a, 299, work) && due(a, 300, work)); #expect(!due(a, 179, work, watched: true) && due(a, 180, work, watched: true)); #expect(!due(a, 179, nil, watched: true) && due(a, 180, nil, watched: true))
            #expect(!due(a, 600, work, every: 30, watched: true), "a person's slower setting")
            var b = a; b.notBefore = t + 4000; #expect(!due(b, 900, work, watched: true), "a refusal keeps its wait"); b = a; b.failures = 1; #expect(!due(b, 300, work, watched: true), "and a failure too")
        }
        #expect(Schedule.isLate(late(), now: t + 3599) && !Schedule.isLate(late(), now: t + 3600), "for an hour"); var before = late(); before.readAt = t - 1; #expect(!Schedule.isLate(before, now: t + 60), "not asked since the reset")
    }
    /// The provider gives the new period seven minutes after the reset.
    @Test(arguments: [("rest", 8...15, 4), ("work", 0...5, 6), ("looks", 0...3, 6)]) func theNewPeriodIsSeenSoon(_ how: String, late: ClosedRange<Int>, most: Int) async throws {
        let reset = clock.now + 600, p = FakeProbe(who, .read([.init(id: "5h", title: "5 hours", usedPercent: 100, resetsAt: reset, durationSeconds: 18_000)], source: "test")), (e, c) = try engine([p])
        try await c.db.run("CREATE TABLE usage_name(id INTEGER PRIMARY KEY,text TEXT NOT NULL UNIQUE)"); try await c.db.run("INSERT INTO usage_name VALUES(0,''),(1,'claude'),(2,?)", [.text(who.id)])
        try await c.db.run("CREATE TABLE usage_request(key INTEGER PRIMARY KEY,at REAL NOT NULL,provider INTEGER NOT NULL,chat INTEGER NOT NULL,account INTEGER NOT NULL,new_input INTEGER NOT NULL,cache_read INTEGER NOT NULL,write_5m INTEGER NOT NULL,write_1h INTEGER NOT NULL,output INTEGER NOT NULL)"); try await c.db.run("CREATE INDEX usage_request_at ON usage_request(at,chat)")
        await round(e); var seen: Int?
        for m in 1...40 {
            clock.pass(60); if how == "work" { try await c.db.run("INSERT INTO usage_request(at,provider,chat,account,new_input,cache_read,write_5m,write_1h,output) VALUES(?,1,1,2,500,0,0,0,0)", [.real(clock.now.timeIntervalSince1970 - 1)]) }
            try await c.db.set("usage_coverage", String(decoding: Wire.encoder().encode(UsageCoverage.Mac(id: "m", title: "m", complete: true, to: clock.now, filesLeft: 0)), as: UTF8.self))
            if m == 17 { p.set(read(0, resetIn: 18_000)) }; if how == "looks" { await e.looked() }
            await round(e, 0); let l = await e.accounts(fresh: false).first?.limits; if seen == nil, l?.state == .live, l?.value?.first?.usedPercent == 0 { seen = m; break }
        }
        let lag = (seen ?? 999) - 17; #expect(late.contains(lag), "\(how): \(lag) minutes"); #expect(p.asked <= most, "\(how): \(p.asked) questions")
    }
    /// Somebody who wants figures of now gets them a minute after the late answer, and not a quarter of an hour later.
    @Test func whoAsksForNowGetsTheNewPeriod() async throws {
        let p = FakeProbe(who, read(100, resetIn: 60)), (e, c) = try engine([p]), reset = clock.now + 60
        try await c.db.run("CREATE TABLE usage_name(id INTEGER PRIMARY KEY,text TEXT NOT NULL UNIQUE)"); try await c.db.run("INSERT INTO usage_name VALUES(0,''),(1,'claude'),(2,?)", [.text(who.id)])
        try await c.db.run("CREATE TABLE usage_request(key INTEGER PRIMARY KEY,at REAL NOT NULL,provider INTEGER NOT NULL,chat INTEGER NOT NULL,account INTEGER NOT NULL,new_input INTEGER NOT NULL,cache_read INTEGER NOT NULL,write_5m INTEGER NOT NULL,write_1h INTEGER NOT NULL,output INTEGER NOT NULL)"); try await c.db.run("CREATE INDEX usage_request_at ON usage_request(at,chat)")
        try await c.db.run("INSERT INTO usage_request(at,provider,chat,account,new_input,cache_read,write_5m,write_1h,output) VALUES(?,1,1,2,500,0,0,0,0)", [.real(clock.now.timeIntervalSince1970 - 1)])
        await round(e); #expect(p.asked == 1); p.set(.read([.init(id: "5h", title: "5 hours", usedPercent: 100, resetsAt: reset, durationSeconds: 18_000)], source: "test")); await round(e, 121); #expect(p.asked == 2)
        p.set(read(0, resetIn: 18_000)); clock.pass(30); #expect(await !e.askUsed() && p.asked == 2, "a minute lies between two questions"); clock.pass(31); #expect(await e.askUsed() && p.asked == 3); #expect(await e.accounts(fresh: false).first?.limits.value?.first?.usedPercent == 0)
        clock.pass(61); #expect(await !e.askUsed() && p.asked == 3, "nothing was used since, and nothing was reset")
    }
    @Test func anEndedPeriodIsNoNewerFigure() {
        let now = clock.now, mine = [LimitWindow(id: "5h", title: "", usedPercent: 4, resetsAt: now + 17_000, durationSeconds: 18_000)], ended = LimitWindow(id: "5h", title: "", usedPercent: 97, resetsAt: now - 900, durationSeconds: 18_000)
        #expect(Schedule.merge(mine, from: now - 400, [ended], now: now).first?.usedPercent == 4); var next = mine[0]; next.usedPercent = 9; #expect(Schedule.merge(mine, from: now - 400, [next], now: now).first?.usedPercent == 9)
        // Without a current one there is nothing to protect, and the new answer is shown with its own passed reset.
        #expect(Schedule.merge([ended], from: now - 400, [ended], now: now).first?.usedPercent == 97)
    }
    /// With the panel or the window open, the figures Codex wrote itself come within ten seconds.
    @Test func anOpenScreenTakesWhatCodexWrote() async throws {
        let sam = Identity(provider: .codex, email: "sam@example.com", organisationID: "w1", organisation: "Studio", plan: "pro"), week = clock.now + 300_000, five = clock.now + 9000, told = Heard()
        let p = FakeProbe(sam, .read([.init(id: "5h", title: "5 hours", usedPercent: 10, resetsAt: five, durationSeconds: 18_000), .init(id: "week", title: "Week", usedPercent: 30, resetsAt: week, durationSeconds: 604_800)], source: "codex app-server"), slot: "codex:default"); p.mark("a")
        let (e, c) = try engine([p]); await round(e); await e.whenChecked { told.add(await e.accounts(fresh: false).first?.limits.value?.first?.usedPercent ?? -1) }
        try await c.db.run("CREATE TABLE usage_seen_limit(folder TEXT NOT NULL, name TEXT NOT NULL, resets INTEGER NOT NULL, at REAL NOT NULL, body TEXT NOT NULL, PRIMARY KEY(folder,name,resets)) WITHOUT ROWID")
        func says(_ used: Double) async throws { try await c.db.run("INSERT OR REPLACE INTO usage_seen_limit VALUES('codex:default','codex',1,?,?)", [.real(clock.now.timeIntervalSince1970), .text(#"{"primary":{"usedPercent":\#(used),"windowDurationMins":300,"resetsAt":\#(Int(five.timeIntervalSince1970))},"secondary":{"usedPercent":31,"windowDurationMins":10080,"resetsAt":\#(Int(week.timeIntervalSince1970))}}"#)]) }
        clock.pass(15); try await says(14); await e.looked(); for _ in 0..<200 where told.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }; #expect(told.all == [14], "\(told.all)")
        clock.pass(5); try await says(18); await e.looked(); try await Task.sleep(for: .milliseconds(30)); #expect(told.all == [14], "not twice within ten seconds"); #expect(p.asked == 1, "no program for it")
    }
}
