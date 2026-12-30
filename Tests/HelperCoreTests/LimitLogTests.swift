import Foundation
import Testing
@testable import HelperCore

/// One row for each period of a limit, from readings as they arrive. All figures are made up.
@Suite struct LimitLogTests {
    let t = Date(timeIntervalSince1970: 1_790_000_000), id = "claude/abc", hour = 3600.0, week = 604_800.0
    private func db() async throws -> Database { let d = try Database(path: ":memory:"); try await d.transaction { try LimitLog.prepare($0) }; return d }
    private func w(_ used: Double?, _ resets: Date?, _ window: String = "week") -> LimitWindow { LimitWindow(id: window, title: "Week", usedPercent: used, resetsAt: resets, durationSeconds: window == "week" ? 604_800 : 18_000) }
    /// Hours after `t`, percent, and the reset in hours after `t`.
    private func say(_ d: Database, _ list: [(Double, Double, Double?)], _ window: String = "week", plan: String? = nil, account: String? = nil) async throws {
        for (at, used, resets) in list { let one = w(used, resets.map { t.addingTimeInterval($0 * hour) }, window), who = account ?? id, time = t.addingTimeInterval(at * hour); try await d.transaction { try LimitLog.note(who, [one], at: time, plan: plan, $0) } }
    }
    private func all(_ d: Database, now: Double = 10_000) async throws -> [LimitPeriod] { let n = t.addingTimeInterval(now * hour); return try await d.atomically { try LimitLog.periods(from: .distantPast, now: n, $0) }.reversed() }
    private func at(_ h: Double) -> Date { t.addingTimeInterval(h * hour) }

    @Test func aWholeWeek() async throws {
        let d = try await db(); try await say(d, stride(from: 1.0, through: 167, by: 2).map { ($0, min(100, $0), 168) } + [(169, 0, nil), (170, 3, 338)])
        let p = try await all(d); #expect(p.count == 2)
        #expect(p[0].from == at(0) && p[0].resetsAt == at(168) && p[0].most == 100 && p[0].last == 100 && p[0].complete); #expect(p[0].first80 == at(81) && p[0].first95 == at(95) && p[0].first100 == at(101)); #expect(p[0].hoursFull == 67)
        #expect(p[1].from == at(170) && p[1].most == 3 && !p[1].complete && p[1].first80 == nil && p[1].hoursFull == nil)
    }
    @Test func highJustBeforeAResetStaysAfterThinning() async throws {
        let d = try await db(); try await say(d, [(1, 40, 5), (4.6, 98, 5), (4.9, 98, 5), (5.1, 1, 10)], "5h")
        let p = try await all(d); #expect(p.count == 2 && p[0].most == 98 && p[0].first95 == at(4.6) && p[1].most == 1)
    }
    @Test func aResetThatMovesIsTheSamePeriod() async throws {
        let d = try await db(); try await say(d, [(1, 5, 168), (20, 12, 168.05), (40, 30, 170), (60, 40, 170)]); let p = try await all(d, now: 100)
        #expect(p.count == 1 && p[0].resetsAt == at(170) && p[0].most == 40)
    }
    @Test func anUnusedLimitMovesWithTheClock() async throws {
        let d = try await db(); try await say(d, (0..<10).map { (Double($0), 0, Double($0) + 168) } + [(10, 2, 177.5)]); let p = try await all(d, now: 20)
        #expect(p.count == 1 && p[0].most == 2 && p[0].resetsAt == at(177.5)); #expect(try await d.points("resets/\(id)/week", from: .distantPast, to: .distantFuture).count == 1, "unused says no reset")
    }
    @Test func aResetBeforeItsTime() async throws {
        let d = try await db(); try await say(d, [(1, 50, 168), (50, 90, 168), (51, 0.5, 219), (60, 4, 219)]); var p = try await all(d, now: 100)
        #expect(p.count == 2 && p[0].most == 90 && p[0].resetsAt == at(51) && p[1].from == at(51) && p[1].most == 4)
        // The same end, and less used: twice is a reset, once is not.
        let e = try await db(); try await say(e, [(1, 50, 168), (10, 60, 168), (11, 5, 168), (12, 61, 168)]); p = try await all(e, now: 100); #expect(p.count == 1 && p[0].most == 61, "one odd reading changes nothing")
        try await say(e, [(13, 5, 168), (14, 6, 168)]); p = try await all(e, now: 100); #expect(p.count == 2 && p[0].most == 61 && p[0].resetsAt == at(13) && p[1].from == at(13) && p[1].last == 6)
    }
    @Test func aGapIsNotComplete() async throws {
        let d = try await db(); try await say(d, [(1, 5, 168), (20, 12, 168), (100, 30, 168), (167, 40, 168)]); var p = try await all(d); #expect(p.count == 1 && !p[0].complete && p[0].hoursFull == nil)
        // Found already high: when it got there is not known.
        let e = try await db(); try await say(e, [(100, 97, 168), (120, 100, 168)]); p = try await all(e); #expect(p[0].most == 100 && p[0].first80 == nil && p[0].first95 == nil && p[0].first100 == at(120) && !p[0].complete)
        // Asleep for weeks: the next reading is another period.
        try await say(e, [(500, 10, 600)]); p = try await all(e); #expect(p.count == 2 && p[1].from == at(432))
    }
    @Test func twoMacsReadingOneAccountCountOnce() async throws {
        let d = try await db(); try await say(d, [(1, 5, 168), (30, 50, 168), (30, 50, 168), (20, 45, 168), (40, 82, 168), (35, 81, 168)]); let p = try await all(d, now: 100)
        #expect(p.count == 1 && p[0].most == 82 && p[0].last == 82 && p[0].first80 == at(35))
        var other = p[0]; other.most = 90; other.lastAt = at(60); other.last = 90; other.first80 = at(34); other.resetsAt = at(168.02)
        var later = p[0]; later.from = at(168); later.resetsAt = at(336); later.most = 1; later.lastAt = at(170); let m = LimitLog.merged([p[0], other, later])
        #expect(m.count == 2 && m[1].most == 90 && m[1].last == 90 && m[1].first80 == at(34) && m[0].most == 1)
        #expect(LimitLog.merged([p[0], p[0], p[0]]).count == 1)
    }
    /// Cases a second reader found. Each is hours, percent and reset.
    @Test func readingsThatComeOutOfOrder() async throws {
        func five(_ l: [(Double, Double, Double?)]) async throws -> [LimitPeriod] { let d = try await db(); try await say(d, l, "5h"); return try await all(d) }
        var p = try await five([(0, 10, 5), (4, 70, 5), (5.02, 2, 10), (4.95, 100, 5)]); #expect(p.count == 2 && p[0].most == 100 && p[0].first100 == at(4.95) && p[1].most == 2, "the other Mac's last word came after the reset")
        p = try await five([(0, 10, 5), (2, 90, 5), (2.1, 5, 5), (2.1, 5, 5), (2.2, 92, 5)]); #expect(p.count == 1 && p[0].most == 92, "one odd reading told twice")
        p = try await five([(0, 10, 5), (4.9, 75, 5), (5.02, 100, 5.1)]); #expect(p.count == 1 && p[0].most == 100 && p[0].resetsAt == at(5.1))
        p = try await five([(4.8, 85, nil), (5.1, 90, 10), (5.2, 95, 10)]); #expect(p.count == 2 && p[0].most == 85 && p[1].from == at(5))
        p = try await five([(0, 10, 5), (1, 20, 5), (2, 30, 5), (3, 40, 5), (4.5, 100, 5), (3.5, 100, 5)]); #expect(p[0].first100 == at(3.5) && abs((p[0].hoursFull ?? 0) - 1.5) < 0.001)
        p = try await five([(2, 100, 5), (1.95, 70, 5)]); #expect(p[0].first80 == at(2) && p[0].first100 == at(2))
        p = try await five([(0, 0, 5), (0.1, 0, 5.1), (0.2, 0, 5.2), (0.3, 0, 5.3), (0.4, 2, 5.4)]); #expect(p.count == 1 && abs(p[0].from.timeIntervalSince(at(0.4))) < 1 && abs(p[0].resetsAt!.timeIntervalSince(at(5.4))) < 1)
        // One Mac went away before an early reset that another saw.
        var a = LimitPeriod(account: id, window: "5h", from: at(0), resetsAt: at(5)), b = LimitPeriod(account: id, window: "5h", from: at(2), resetsAt: at(7)); a.most = 100; a.first100 = at(1); a.lastAt = at(1); b.most = 15; b.lastAt = at(3)
        p = LimitLog.merged([a, b]); #expect(p.count == 2 && p[0].most == 15 && p[0].first100 == nil && p[1].most == 100 && p[1].resetsAt == at(2) && !p[1].complete)
    }
    @Test func anEarlierReadingFilledInLaterLeavesItsGap() async throws {
        func weekOf(_ hours: [Double]) async throws -> LimitPeriod { let d = try await db(); try await say(d, hours.map { ($0, $0 / 2, 168) }); let p = try await all(d); #expect(p.count == 1); return p[0] }
        var p = try await weekOf([167, 1]); #expect(!p.complete && p.hoursFull == nil && p.from == at(0) && p.lastAt == at(167), "one reading at each end")
        // One Mac's readings come first, then those of another from before them.
        p = try await weekOf([100, 120, 140, 167, 1, 10, 20]); #expect(!p.complete, "nobody read it from 20 to 100 hours")
        p = try await weekOf([100, 120, 140, 167, 20, 10, 1]); #expect(!p.complete, "nor when they come backwards")
        p = try await weekOf([100, 120, 140, 167, 80, 60, 40, 20, 1]); #expect(p.complete && p.hoursFull == 0, "together they read all of it")
    }
    /// Periods saved before the gap was counted. The samples say when an account was read.
    @Test func savedPeriodsAreCheckedOnce() async throws {
        let d = try await db(), t = t, hour = hour, accounts = ["claude/read", "claude/ends", "claude/none"]
        for a in accounts { try await say(d, [(1, 5, 168), (30, 20, 168), (60, 30, 168), (90, 40, 168), (120, 50, 168), (167, 60, 168)], account: a) }
        try await d.transaction { d in
            for h in stride(from: 1.0, through: 167, by: 2) { try d.record("usage/claude/read/week", h / 3, at: t.addingTimeInterval(h * hour), src: "x") }
            for (h, v) in [(1.0, 5.0), (60, nil), (100, nil), (167, 60)] as [(Double, Double?)] { try d.record("usage/claude/ends/week", v, at: t.addingTimeInterval(h * hour), src: "x") }      // empty ones are no readings
            var far = LimitPeriod(account: "claude/far", window: "week", from: t, resetsAt: t.addingTimeInterval(168 * hour), complete: true); far.most = 60; far.hoursFull = 0
            try LimitLog.keep(far: "air", LimitPeriodsPage(periods: [far]), weeks: 8, at: t, d)
            try d.run("UPDATE limit_period SET gap=0"); try d.run("DELETE FROM kv WHERE k='limits.gaps'"); try LimitLog.prepare(d)
        }
        func whole() async throws -> [String: Bool] { Dictionary(uniqueKeysWithValues: try await all(d).map { ($0.account, $0.complete) }) }
        #expect(try await whole() == ["claude/read": true, "claude/ends": false, "claude/none": false])
        let far = try await d.atomically { try LimitLog.far($0) }["air"]?.page.periods.first; #expect(far?.complete == false && far?.hoursFull == nil && far?.most == 60, "until that Mac says it again")
        try await d.transaction { try $0.run("UPDATE limit_period SET gap=0"); try LimitLog.prepare($0) }; #expect(try await whole().values.allSatisfy { $0 }, "only once")
    }
    @Test func plansAreKeptWithDates() async throws {
        let d = try await db(); try await say(d, [(1, 40, 168), (2, 41, 168)], plan: "pro"); try await say(d, [(3, 4, 168), (4, 5, 168)], plan: "max"); try await say(d, [(5, 6, 168)], plan: "sam@example.com")
        let plans = try await d.atomically { try LimitLog.plans($0) }; #expect(plans == [PlanSpan(account: id, plan: "pro", from: at(1), until: at(3)), PlanSpan(account: id, plan: "max", from: at(3))])
        let p = try await all(d, now: 100); #expect(p.count == 2 && p[0].most == 41 && p[0].resetsAt == at(3) && p[1].most == 6, "another plan is another allowance, at once")
    }
    @Test func earlierReadingsAreFilledIn() async throws {
        let d = try Database(path: ":memory:"), s = "usage/\(id)/week", t = t, hour = hour
        try await d.transaction { d in for (h, v) in [(1.0, 10.0), (50, 96), (100, 99), (170, 2), (180, 30)] { try d.record(s, v, at: t.addingTimeInterval(h * hour), src: "x") }; try LimitLog.prepare(d); try LimitLog.prepare(d) }
        let p = try await all(d); #expect(p.count == 2 && p[0].most == 99 && p[0].first95 == at(50) && p[1].most == 30); #expect(p.allSatisfy { !$0.complete }, "with no reset times, nobody can say it was all read")
        // The next answer brings the reset, and goes on with the same row.
        try await say(d, [(181, 31, 338)]); let n = try await all(d, now: 190); #expect(n.count == 2 && n[1].resetsAt == at(338) && n[1].from == at(170))
    }
    @Test func aMacIsWrittenDownOnlyWhenItChanges() async throws {
        let d = try await db(); var s = MacSpec(mac: "pro", from: t); s.modelCode = "Mac16,10"; s.os = "macOS 27.1"
        for h in 0..<3 { let s = s; try await d.transaction { [t] in try LimitLog.note(s, at: t.addingTimeInterval(Double(h)), $0) } }
        s.chip = "Apple M4"; s.memoryBytes = 16 << 30; let more = s; try await d.transaction { [t] in try LimitLog.note(more, at: t.addingTimeInterval(9), $0) }        // it only became known
        s.os = "macOS 27.2"; let new = s; try await d.transaction { [t] in try LimitLog.note(new, at: t.addingTimeInterval(100), $0) }
        let all = try await d.atomically { try LimitLog.specs("pro", $0) }; #expect(all.count == 2 && all[0].from == t && all[0].until == t.addingTimeInterval(100) && all[0].chip == "Apple M4" && all[0].os == "macOS 27.1" && all[1].until == nil && all[1].os == "macOS 27.2")
    }
    /// Three accounts with two limits each, read every five minutes for thirty days.
    @Test func whatAMonthTakes() async throws {
        let f = FileManager.default.temporaryDirectory.appending(path: "limits-\(UUID().uuidString).sqlite"); defer { for x in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: f.path + x) } }
        let d = try Database(path: f.path); try await d.transaction { try LimitLog.prepare($0) }
        func pages() async throws -> Int64 { try await d.run("SELECT sum(pgsize) n FROM dbstat WHERE name LIKE 'limit_%'").first?["n"]?.int ?? 0 }
        let clock = ContinuousClock(), n = 30 * 288, t = t; let took = try await clock.measure { try await d.transaction { d in for i in 0..<n { let s = Double(i) * 300, five = s.truncatingRemainder(dividingBy: 18_000), long = s.truncatingRemainder(dividingBy: 604_800)
            for a in 0..<3 { try LimitLog.note("claude/\(a)", [LimitWindow(id: "5h", title: "", usedPercent: five / 180, resetsAt: t.addingTimeInterval(s - five + 18_000), durationSeconds: 18_000), LimitWindow(id: "week", title: "", usedPercent: long / 6048, resetsAt: t.addingTimeInterval(s - long + 604_800), durationSeconds: 604_800)], at: t.addingTimeInterval(s), plan: "pro", d) } } } }
        // Codex's own figures: a busy day changes them 300 times.
        let before = try await pages(); try await d.transaction { d in for i in 0..<9000 { let at = t.timeIntervalSince1970 + Double(i) * 288; try LimitLog.codex(folder: "codex:default", name: "codex", at: at, title: nil, .init(used: Double(i % 100), minutes: 300, resets: Int(at) + 9000), .init(used: Double(i / 90), minutes: 10_080, resets: 1_800_000_000), d) } }
        print("SIZE a month of Codex figures: \((try await pages()) - before) bytes for 9,000 changes")
        let rows = try await d.run("SELECT count(*) n FROM limit_period").first?["n"]?.int ?? 0, bytes = before
        print("SIZE a month of limits: \(rows) periods, \(bytes) bytes, \(took / (n * 3)) for each answer"); #expect(rows == 3 * (144 + 5)); #expect(bytes < 200_000)
    }
}
