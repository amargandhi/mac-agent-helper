import Foundation
import Testing
@testable import HelperCore

/// When a limit really began a new period, and what two readings say was used. All figures are made up.
@Suite struct LimitResetTests {
    let t = Date(timeIntervalSince1970: 1_790_000_000), id = "claude/abc"
    private func at(_ minutes: Double) -> Date { t.addingTimeInterval(minutes * 60) }
    private func db(signedInAt since: Double? = -10_000, until: Double? = nil) async throws -> Database {
        let d = try Database(path: ":memory:"), id = id, start = since.map { at($0).timeIntervalSince1970 }, end = until.map { at($0).timeIntervalSince1970 }
        try await d.transaction { d in
            try LimitLog.prepare(d); try d.run("CREATE TABLE usage_signin(folder TEXT NOT NULL, account TEXT NOT NULL, since REAL NOT NULL, until REAL)")
            if let start { try d.run("INSERT INTO usage_signin VALUES('claude:default',?,?,?)", [.text(id), .real(start), end.map { .real($0) } ?? .null]) }
        }
        return d
    }
    /// Minutes, percent, and the reset in minutes.
    private func say(_ d: Database, _ list: [(Double, Double, Double?)], _ window: String = "5h", own: Bool = true, account: String? = nil) async throws {
        for (m, used, resets) in list {
            let w = LimitWindow(id: window, title: "", usedPercent: used, resetsAt: resets.map(at), durationSeconds: window.hasPrefix("5h") ? 18_000 : window.hasPrefix("week") ? 604_800 : nil), who = account ?? id, time = at(m)
            try await d.transaction { try LimitLog.note(who, [w], at: time, own: own, $0) }
        }
    }
    private func found(_ d: Database, _ account: String? = nil) async throws -> [LimitReset] { let who = account ?? id; return try await d.atomically { try LimitReset.latest([who], $0) } }

    @Test func fiveHoursTurnOver() async throws {
        let d = try await db(); try await say(d, [(10, 20, 300), (290, 96, 300)]); #expect(try await found(d).isEmpty, "the time of the reset alone is no proof")
        try await say(d, [(302, 1, 601)]); let r = try #require(try await found(d).first)
        #expect(r.observedAt == at(302) && r.expectedAt == at(300) && r.resetsAt == at(601) && r.used == 1 && r.usedBefore == 96 && r.readBefore == at(290) && !r.isEarly)
        // The same period again, from here, from another Mac, later and earlier.
        try await say(d, [(310, 4, 601), (320, 9, 602)]); try await say(d, [(303, 2, 601), (330, 12, 600)], own: false); #expect(try await found(d) == [r])
        try await say(d, [(603, 2, 902)]); let next = try await found(d); #expect(next.map(\.observedAt) == [at(603)] && next[0].id != r.id)
    }
    /// What is told is the newest of each limit. The record has every one, and only while it is wanted.
    @Test func everyResetIsWrittenDown() async throws {
        func all(_ d: Database) async throws -> [Date] { let a = at(-9999), b = at(99_999); return try await d.reading { try LimitReset.all(from: a, to: b, $0) }.map(\.observedAt) }
        let d = try await db(); try await say(d, [(10, 20, 300), (290, 96, 300), (302, 1, 601), (598, 50, 601), (603, 0, nil), (610, 1, 905)]); #expect(try await all(d) == [at(603), at(302)]); #expect(try await found(d).count == 1)
        try await d.run("CREATE TABLE setup_choice(field TEXT PRIMARY KEY, value TEXT)"); try await d.run("INSERT INTO setup_choice VALUES('history.resets','false')")
        try await say(d, [(900, 50, 905), (907, 1, 1205)]); #expect(try await all(d) == [at(603), at(302)]); #expect(try await found(d).first?.observedAt == at(907), "it is still told")
        // A Mac that had this before there was a record begins with the newest of each.
        try await d.run("DELETE FROM setup_choice"); try await d.run("DROP TABLE limit_reset_log"); try await d.transaction { try LimitLog.prepare($0) }; #expect(try await all(d) == [at(907)])
    }
    @Test func aWeekTurnsOver() async throws {
        let d = try await db(); try await say(d, [(10, 20, 10_080), (10_070, 96, 10_080), (10_082, 0, 20_161)], "week")
        #expect(try await found(d).map(\.window) == ["week"])
    }
    /// Claude gives no reset until the first use, Antigravity one that moves with the clock.
    @Test(arguments: [true, false]) func anUnusedNewPeriodCountsOnce(_ moves: Bool) async throws {
        let d = try await db(); try await say(d, [(10, 20, 300), (290, 96, 300), (301, 0, moves ? 601 : nil)])
        let r = try #require(try await found(d).first); #expect(r.used == 0 && r.observedAt == at(301))
        try await say(d, [(330, 0, moves ? 630 : nil), (400, 0, moves ? 700 : nil), (420, 3, 715)]); let after = try await found(d)
        #expect(after.count == 1 && after[0].id == r.id && after[0].observedAt == at(301)); if !moves { #expect(after[0].resetsAt == at(715), "now it has begun") }
    }
    @Test func whatIsNoReset() async throws {
        for (name, list) in [
            ("first sign-in", [(302, 1, 601)]), ("one odd figure", [(10, 60, 300), (20, 5, 300)]), ("a correction that stays", [(10, 60, 300), (20, 5, 300), (30, 5, 300), (40, 6, 300)]),
            ("the end moves", [(10, 60, 300), (20, 62, 330), (40, 70, 345)]), ("put off after its time", [(10, 60, 300), (301, 61, 345)]), ("still the old one", [(10, 60, 300), (301, 60, 300)]),
            ("nothing was used", [(10, 0, 310), (290, 0, 590), (320, 0, 620), (330, 2, 625)]), ("a replay of an old answer", [(10, 60, 300), (290, 80, 300), (100, 1, 600)]),
            ("no figure for the end", [(10, 60, nil), (301, 1, 601)]), ("empty before its time", [(10, 60, 300), (100, 0, nil)]), ("an answer that is over itself", [(10, 60, 300), (700, 1, 601)]),
        ] as [(String, [(Double, Double, Double?)])] { let d = try await db(); try await say(d, list); #expect(try await found(d).isEmpty, "\(name)") }
        let d = try await db(); try await say(d, [(10, 60, 90), (95, 1, 185)], "90m"); #expect(try await found(d).isEmpty, "only five hours and a week")
    }
    @Test func aResetGivenEarly() async throws {
        let d = try await db(); try await say(d, [(10, 50, 300), (100, 90, 300), (110, 1, 405)]); let r = try #require(try await found(d).first)
        #expect(r.isEarly && r.expectedAt == at(300) && r.observedAt == at(110)); try await say(d, [(300, 20, 405), (301, 21, 405)]); #expect(try await found(d) == [r], "the old time passes and says nothing")
    }
    @Test func aSwitchOfTheSignInIsNoReset() async throws {
        // Signed in to another account in between, and to nothing at all.
        for d in [try await db(signedInAt: -500, until: 50), try await db(signedInAt: 301), try await db(signedInAt: nil)] { try await say(d, [(10, 60, 300), (302, 1, 601)]); #expect(try await found(d).isEmpty) }
        // Another account with its own period.
        let d = try await db(); try await say(d, [(10, 60, 300)]); try await say(d, [(302, 1, 601)], account: "claude/other"); #expect(try await found(d).isEmpty); #expect(try await found(d, "claude/other").isEmpty)
        // This Mac slept over it, signed in all the time.
        let e = try await db(); try await say(e, [(10, 60, 300), (900, 1, 1190)]); #expect(try await found(e).count == 1)
    }
    @Test func anotherMacsReadingsCountWhileTheyAreFollowed() async throws {
        let d = try await db(signedInAt: nil); try await say(d, [(200, 60, 300), (290, 80, 300), (302, 1, 601)], own: false); #expect(try await found(d).count == 1)
        let e = try await db(signedInAt: nil); try await say(e, [(10, 60, 300), (302, 1, 601)], own: false); #expect(try await found(e).isEmpty, "nobody read it for five hours: who was signed in is not known")
    }
    @Test func aRestartKeepsItAndClearingEndsIt() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "reset-\(UUID().uuidString).sqlite"); defer { try? FileManager.default.removeItem(at: file) }
        let id = id, start = at(-10).timeIntervalSince1970
        do { let d = try Database(path: file.path); try await d.transaction { d in try LimitLog.prepare(d); try d.run("CREATE TABLE usage_signin(folder TEXT NOT NULL, account TEXT NOT NULL, since REAL NOT NULL, until REAL)"); try d.run("INSERT INTO usage_signin VALUES('a',?,?,NULL)", [.text(id), .real(start)]) }; try await say(d, [(10, 60, 300), (302, 1, 601)]) }
        let d = try Database(path: file.path); try await d.transaction { try LimitLog.prepare($0) }; let r = try await found(d); #expect(r.count == 1)
        try await say(d, [(303, 1, 601), (310, 2, 601.5)]); #expect(try await found(d) == r)
        try await d.run("DELETE FROM limit_period"); #expect(try await found(d).isEmpty)
    }
    @Test func itGoesOverTheWire() throws {
        let r = LimitReset(account: id, window: "5h", observedAt: at(302), expectedAt: at(300), resetsAt: nil, used: 0, usedBefore: 96, readBefore: at(290))
        var p = LimitPace(windowID: "5h", code: .idle, at: at(303)); p.reset = r; p.burn = LimitBurn.work(window(20), readAt: at(303), points: [.init(at: at(300), value: 10)], now: at(303))
        #expect(p.burn != nil); #expect(try Wire.decoder().decode(LimitPace.self, from: Wire.encoder().encode(p)) == p)
        let old = try Wire.decoder().decode(LimitPace.self, from: Data(#"{"windowID":"5h","code":"idle","at":"2026-12-29T01:00:00Z"}"#.utf8)); #expect(old.reset == nil && old.burn == nil)
    }

    // MARK: What two readings say
    private func window(_ used: Double?, resets: Double? = 500) -> LimitWindow { LimitWindow(id: "5h", title: "", usedPercent: used, resetsAt: resets.map(at), durationSeconds: 18_000) }
    private func burn(_ list: [(Double, Double?)], resets: Double? = 500, now: Double? = nil) -> LimitBurn? {
        let last = list.last!; return LimitBurn.work(window(last.1, resets: resets), readAt: at(last.0), points: list.map { SeriesPoint(at: at($0), value: $1) }, now: at(now ?? last.0 + 1))
    }
    @Test func usedBetweenTwoReadings() throws {
        let b = try #require(burn([(300, 40), (315, 52)])); #expect(b.points == 12 && b.minutes == 15 && b.from == at(300) && b.to == at(315) && b.perHour == 48 && b.why == .few && b.fullEarliest == nil)
        #expect(burn([(315, 52)]) == nil && burn([(240, 40), (315, 52)]) == nil, "one reading, and one too far back")
        #expect(burn([(199, 90), (210, 2)]) == nil, "the first is of the period before")
        #expect(burn([(300, 40), (315, nil)]) == nil)
    }
    @Test func theEstimateStandsOnThreeReadings() throws {
        var b = try #require(burn([(300, 40), (305, 50), (310, 60)])); #expect(b.why == nil); let early = try #require(b.fullEarliest), late = try #require(b.fullLatest)
        #expect(early < at(330) && at(330) < late && late < at(335), "20 points in ten minutes leave 20 minutes, a little more or less")
        b = try #require(burn([(290, 30), (300, nil), (305, 50), (310, 60)])); #expect(b.points == 30 && b.why == .few, "a check that failed: what happened then is not known")
        b = try #require(burn([(300, 40), (305, 40), (310, 41)])); #expect(b.why == .flat && b.points == 1)
        b = try #require(burn([(300, 40), (305, 42), (310, 44)], resets: 320)); #expect(b.why == .lasts)
        b = try #require(burn([(300, 40), (305, 50), (310, 60)], resets: nil)); #expect(b.why == .noReset)
        b = try #require(burn([(300, 40), (305, 50), (310, 60)], now: 331)); #expect(b.why == .old && b.points == 20, "the readings still say what was used")
        b = try #require(burn([(300, 80), (305, 90), (310, 100)])); #expect(b.why == .full && b.fullEarliest == nil)
        b = try #require(burn([(300, 70), (302, 90), (304, 40), (310, 60)])); #expect(b.readings.map(\.used) == [40, 60], "a fall ends it")
        #expect(burn([(300, 40), (310, 60)], resets: 309) == nil, "its reset has passed")
    }
    @Test func manyReadingsStayShort() throws {
        let b = try #require(burn((0...60).map { (300 + Double($0) / 2, 20 + Double($0) / 2) })); #expect(b.readings.count == 12 && b.from == at(300) && b.to == at(330) && b.points == 30 && b.fullLatest != nil)
    }
}
