import Foundation
import Testing
@testable import HelperCore

struct LimitResetPlausibilityTests {
    private let account = "codex/synthetic"
    private func at(_ minutes: Double) -> Date { Date(timeIntervalSince1970: 1_790_000_000 + minutes * 60) }
    private func window(_ used: Double?, _ end: Double?, length: Double? = 18_000) -> LimitWindow {
        LimitWindow(id: "5h", title: "", usedPercent: used, resetsAt: end.map(at), durationSeconds: length)
    }

    @Test(arguments: [false, true])
    func futureStartLeavesTheLastReadingIntact(early: Bool) async throws {
        let db = try Database(path: ":memory:")
        let read = at(early ? 100 : 290), observed = at(early ? 110 : 302)
        let valid = window(1, early ? 405 : 601)
        try await db.transaction { d in
            try LimitLog.prepare(d)
            try LimitLog.note(account, [window(96, 300)], at: read, d)
            for bad in [window(1, 1_000), window(1, 300), window(1, 601, length: 604_800)] {
                let shown = try LimitReset.unwritten([account], bad, at: observed, known: [], d)
                #expect(shown == nil)
                try LimitLog.note(account, [bad], at: observed, d)
            }
            #expect(try LimitReset.latest([account], d).isEmpty)
            let periods = try LimitLog.periods(from: .distantPast, now: observed, d)
            #expect(periods.map(\.lastAt) == [read])
            #expect(periods.map(\.resetsAt) == [at(300)])
            #expect(try d.points("resets/\(account)/5h", from: .distantPast, to: observed).count == 1)

            let shown = try #require(try LimitReset.unwritten([account], valid, at: observed, known: [], d))
            #expect(shown.isEarly == early)
            #expect(shown.observedAt == observed)
            #expect(shown.usedBefore == 96)
            try LimitLog.note(account, [valid], at: observed, d)
            try LimitLog.note(account, [valid], at: observed, d)
            try LimitLog.note(account, [window(0, 1_000)], at: observed + 60, d)
            #expect(try LimitReset.latest([account], d) == [shown])
        }
    }

    @Test(arguments: [18_000.0, 604_800.0], [-120.0, 120.0, 121.0])
    func roundedDurationsUseTheOriginalClock(length: Double, skew: Double) {
        let end = at(300).timeIntervalSince1970, read = end + 180
        let old = LimitLog.Row(.init(at: end - 600, used: 95, resets: end, length: length), began: nil)
        let r = LimitLog.Reading(at: read, used: 1, resets: read + skew + length - 60, length: length - 60)
        #expect(LimitReset.isNew(r, after: old) == (skew <= 120))
    }

    @Test func invalidEvidenceCannotStartAPeriodOrReplaceAnIdleReset() async throws {
        let db = try Database(path: ":memory:")
        try await db.transaction { d in
            try LimitLog.prepare(d)
            try d.run("CREATE TABLE usage_signin(account TEXT, since REAL, until REAL)")
            try d.run("INSERT INTO usage_signin VALUES(?, 0, NULL)", [.text(account)])
            try LimitLog.note(account, [window(96, 1_000), window(96, 290)], at: at(290), d)
            #expect(try LimitLog.periods(from: .distantPast, d).isEmpty)
            try LimitLog.note(account, [window(96, 300)], at: at(290), d)
            for clock in [Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude] {
                try LimitLog.note(account, [window(0, nil)], at: Date(timeIntervalSince1970: clock), own: true, d)
                try LimitLog.note(account, [window(1, clock), window(1, 601, length: clock)], at: at(302), d)
            }
            var future = window(0, nil)
            future.readAt = at(303)
            let invalid = [future, window(nil, nil), window(-1, nil), window(101, 601), window(1, 601, length: 0)]
            try LimitLog.note(account, invalid, at: at(302), d)
            #expect(try d.run("SELECT 1 FROM limit_reset").isEmpty)
            try LimitLog.note(account, [window(0, nil)], at: at(302), own: true, d)
            let idle = try #require(try LimitReset.latest([account], d).first)
            #expect(idle.resetsAt == nil)
            try LimitLog.note(account, [window(1, 1_000)], at: at(303), d)
            #expect(try LimitReset.latest([account], d) == [idle])
            try LimitLog.note(account, [window(1, 604)], at: at(305), d)
            let active = try #require(try LimitReset.latest([account], d).first)
            #expect(active.id == idle.id)
            #expect(active.observedAt == at(302))
            #expect(active.resetsAt == at(604))
        }
    }

    @Test func impossibleBackfillAndCarriedReadingsKeepTheirOriginalTime() async throws {
        let db = try Database(path: ":memory:")
        try await db.transaction { d in
            try LimitLog.prepare(d)
            try LimitLog.note(account, [window(70, 300)], at: at(290), d)
            // Matches the end, but claims to have seen it five minutes before the period began.
            try LimitLog.fill(account, [window(100, 300)], at: at(-5), d)
            let periods = try LimitLog.periods(from: .distantPast, now: at(302), d)
            #expect(periods.map(\.most) == [70])
            var carried = window(1, 601, length: nil)
            carried.readAt = at(302)
            let shown = try #require(try LimitReset.unwritten([account], carried, at: at(320), known: [], d))
            try LimitLog.note(account, [carried], at: at(320), d)
            #expect(shown.observedAt == at(302))
            #expect(try LimitReset.latest([account], d) == [shown])
            let samples = try d.points("resets/\(account)/5h", from: .distantPast, to: at(320))
            #expect(samples.map(\.at) == [at(290), at(302)])
        }
    }

    @Test func invalidPriorClocksCannotProveAReset() {
        let read = at(290).timeIntervalSince1970
        let next = LimitLog.Reading(at: read + 720, used: 1, resets: read + 18_660, length: 18_000)
        for end in [read - 1, read, Double.nan, .infinity, -.infinity] {
            let old = LimitLog.Row(.init(at: read, used: 96, resets: end, length: 18_000), began: nil)
            #expect(LimitReset.isNew(next, after: old) == false)
        }
        let impossible = LimitLog.Row(.init(at: read, used: 96, resets: read + 18_121, length: 18_000), began: nil)
        let idle = LimitLog.Reading(at: read + 18_122, used: 0, resets: nil, length: 18_000)
        #expect(LimitReset.isNew(idle, after: impossible) == false)
    }
}
