import Foundation
import Testing
@testable import HelperCore

@Suite struct NewYearLimits {
    let midnight = Date(timeIntervalSince1970: 1_798_761_600) // 1 January 2027 UTC
    let week = 604_800.0

    private func window(_ end: Date, _ used: Double) -> LimitWindow {
        LimitWindow(id: "week", title: "Week", usedPercent: used, resetsAt: end, durationSeconds: week)
    }

    @Test(arguments: ["Europe/London", "America/Los_Angeles", "Asia/Kolkata", "Pacific/Auckland", "Pacific/Kiritimati"])
    func localNewYear(_ zone: String) throws {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = try #require(TimeZone(identifier: zone))
        func date(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
            try #require(c.date(from: DateComponents(year: year, month: month, day: day)))
        }
        let jan = try date(2027, 1, 1), dec = try date(2026, 12, 31)
        for end in [jan - 1, jan + 1] {
            let w = window(end, 50)
            for seconds in [1801.0, 1, 0, -1] {
                let now = end - seconds
                #expect(w.resetPassed(at: now) == (seconds <= 0))
                #expect(w.isCurrent(at: now) == (seconds > 0))
                let elapsed = try #require(w.elapsedPercent(at: now))
                #expect(abs(elapsed - min(100, (week - seconds) * 100 / week)) < 1e-10)
            }
        }

        let start = try date(2026, 12, 28), end = try date(2027, 1, 4)
        let w = window(end, 50)
        for day in 0...7 {
            let time = try #require(c.date(byAdding: .day, value: day, to: start))
            #expect(w.resetsAt?.timeIntervalSince(time) == Double(7 - day) * 86400)
            #expect(w.isCurrent(at: time) == (day < 7))
        }
        let now = jan + 43_200
        let reset = try UsagePeriod(.init(.reset, from: start, to: end, by: .day, zone: zone), now: now)
        #expect(reset.from == start && reset.to == now)
        #expect(reset.before == DateInterval(start: start - week, end: now - week))
        #expect(reset.bars.map(\.start) == [start, start + 86400, start + 172800, dec, jan])
        #expect(reset.bars.last?.duration == 43_200)
        let daily = try UsagePeriod(.init(.today, zone: zone), now: now)
        #expect(daily.from == jan && daily.before?.start == dec && daily.bars.count == 12)
        let weekly = try UsagePeriod(.init(.days7, zone: zone), now: end + 3600)
        #expect(weekly.from == start + 86400 && weekly.bars.count == 7)
        #expect(weekly.bars.dropFirst(3).first?.start == jan)
        let month = try UsagePeriod(.init(.month, zone: zone), now: end + 3600)
        #expect(month.from == jan && month.bars.count == 4)
        let december = try date(2026, 12, 1)
        #expect(month.before == DateInterval(start: december, end: december + 262_800))
    }

    @Test func paceToJanuarySecond() {
        let now = midnight - 86_400, end = midnight + 86_400
        let facts = PaceFacts(windowID: "week", used: 40, readAt: now, resetsAt: end, length: week, usual: 1)
        let p = PaceMath.work(facts, now: now)
        #expect(p.resetsAt == end && end.timeIntervalSince(now) == 172_800)
        #expect(p.left == 60 && p.needed == 1.25)
        #expect(PaceMath.work(facts, now: end).why == .oldReading)
    }

    @Test(arguments: [false, true])
    func successiveWeeks(early: Bool) async throws {
        let db = try Database(path: ":memory:")
        let due = midnight + 86400, change = early ? midnight - 60 : due
        let next = change + week, now = midnight + 3 * 86400
        let rows = try await db.atomically { d in
            try LimitLog.prepare(d)
            try LimitLog.note("codex/a", [window(due, 90)], at: change - 600, d)
            try LimitLog.note("codex/a", [window(next, 2)], at: change + 30, d)
            try LimitLog.fill("codex/a", [window(change, 70)], at: change - 3600, d)
            return try LimitLog.periods(from: midnight - week, now: now, d)
        }
        #expect(rows.map(\.resetsAt) == [next, change])
        let merged = LimitLog.merged(rows + rows).sorted { $0.from < $1.from }
        #expect(merged.map(\.from) == [due - week, change])
        #expect(merged.map(\.resetsAt) == [change, next])
        #expect(merged.map(\.most) == [90, 2])
        #expect(merged.first?.first80 == change - 600)
        #expect(LimitFacts.ends(merged, now: change - 1).isEmpty)
        let ends = LimitFacts.ends(merged, now: change)
        #expect(ends.map(\.endedAt) == [change])
        #expect(ends.first?.unreadSeconds == 600)
    }

    @Test func stoppedBeforeMidnight() async throws {
        let db = try Database(path: ":memory:")
        let read = midnight - 60, end = midnight + 60
        let stops = try await db.atomically { d in
            try LimitLog.prepare(d)
            try LimitLog.note("codex/a", [window(end, 99)], at: read, d)
            try d.record("usage/codex/a/week", 99, at: read, src: "test")
            try LimitFacts.stop(run: "r", at: read.timeIntervalSince1970, wentOn: nil, account: "codex/a", now: midnight.timeIntervalSince1970, d)
            return try LimitFacts.stops(from: read - 1, mac: "m", d)
        }
        #expect(stops.first?.resetsAt == end)
        #expect(LimitFacts.pauses(stops).first?.resetsAt == end)
        let before = try await db.atomically { try LimitFacts.readings(at: end.timeIntervalSince1970 - 1, $0) }
        let after = try await db.atomically { try LimitFacts.readings(at: end.timeIntervalSince1970, $0) }
        #expect(before.first?.left == 1 && before.first?.ageSeconds == 119)
        #expect(after.first?.state == .resetSince && after.first?.left == nil)
    }

    @Test func oneOffResetExpires() async throws {
        let db = try Database(path: ":memory:")
        let read = midnight - 60, end = midnight + 1
        let credit = LimitCredit(id: "one", account: "codex/a", grantedAt: read, expiresAt: end,
                                 state: "available", firstSeenAt: read, lastSeenAt: read, source: "test")
        try await db.transaction { d in
            try LimitFacts.prepare(d)
            try LimitFacts.credits(credit.account, available: 1, listed: [credit], at: read, d)
        }
        for now in [read, end] {
            let result = try await db.atomically { try LimitFacts.credits(from: read, now: now, $0) }
            #expect(result.all.first?.expiresAt == end)
            #expect(result.all.first?.state == (now < end ? "available" : "expired"))
        }
    }

    @Test func sharedReset() throws {
        let g = Glance(limits: ["a": .init(fiveHour: 95, resets: midnight + 1)])
        let data = try GlanceLine(n: 1, at: midnight - 1, holds: 60, glance: g).data()
        let line = try #require(GlanceLine(data))
        #expect(line.glance.limits["a"]?.resets?.timeIntervalSince(line.at) == 2)
    }
}
