import HelperIntelligence
import Foundation
import HelperCore
import Testing
@testable import HelperServer

@Suite struct NewYearReadings {
    let midnight = Date(timeIntervalSince1970: 1_798_761_600)

    private func account(_ end: Date?, at now: Date) -> AccountUsage {
        let w = LimitWindow(id: "week", title: "Week", usedPercent: 99, resetsAt: end, durationSeconds: 604_800)
        return AccountUsage(id: "codex/a", provider: .codex, displayName: "Example",
                            limits: .init([w], state: .live, at: now, source: "test"))
    }

    @Test func resetWindow() throws {
        let now = midnight - 1800, end = midnight + 10_800
        let a = account(end, at: now)
        let (from, to) = try Router.window(of: a, "week", now)
        #expect(from == end - 604_800 && to.timeIntervalSince(now) == 12_600)
        #expect(throws: Failure.self) { try Router.window(of: a, "week", end) }
        #expect(throws: Failure.self) { try Router.window(of: account(nil, at: now), "week", now) }
        let report = UsageReport(query: .init(.reset, from: from, to: to), from: from, to: now,
                                 zone: "Europe/London", hourly: false, total: .init(tokens: .init(output: 1)))
        #expect(Say.usage(report, me: "m", now: now).contains("Since reset, 25 Dec 03:00 to 23:30"))
    }

    @Test(arguments: [(3, "EEE HH:mm"), (6, "d MMM HH:mm")])
    func openAndClosed(_ days: Int, _ pattern: String) {
        let end = midnight + 2 * 86400, now = end - Double(days) * 86400
        let clock = Say.fmt(pattern).string(from: end)
        #expect(Say.clock(end, now: now) == clock)
        let a = account(end, at: now)
        #expect(Say.limits(a, now: now).contains("resets " + clock))
        #expect(Say.limits(a, now: end).contains("unknown since its reset"))
        let p = LimitPeriod(account: a.id, window: "week", from: end - 604_800, resetsAt: end)
        func periods(_ at: Date) -> String {
            Say.periods(.init(periods: [p]), weeks: 1, names: [:], titles: [:], now: at)
        }
        #expect(periods(now).contains("resets " + clock))
        #expect(periods(end).contains("to " + Say.fmt("HH:mm").string(from: end)))
    }

    @Test func stopIncludesFullISODate() {
        var stop = LimitStop(mac: "m", run: "r", at: midnight - 60, seenAt: midnight, account: "codex/a")
        stop.window = "week"
        stop.resetsAt = midnight + 1
        var page = LimitFactsPage()
        page.pauses = LimitFacts.pauses([stop])
        #expect(Say.limitFacts(page).contains("resets=2027-01-01T00:00:01Z"))
    }

    @Test func warningsUseTheRequestedTime() {
        let end = midnight + 2 * 86400
        // The same reset is six days away on 28 December and two days away on 1 January.
        for now in [midnight - 4 * 86400, midnight] {
            let mac = MacSnapshot(id: "m", title: "Example", takenAt: now, state: .live, why: nil)
            let fleet = FleetSnapshot(me: "m", macs: [mac], accounts: [account(end, at: now)], needs: [], events: [])
            let text = Router.today(fleet, note: nil, now: now).text
            #expect(text.contains("resets " + Say.clock(end, now: now)))
        }
    }

    @Test func readingsAroundRun() async throws {
        let db = try Database(path: ":memory:")
        let from = midnight - 60, to = midnight + 60, end = midnight + 1
        try await db.transaction { d in
            try LimitLog.prepare(d)
            try d.record("resets/codex/a/week", end.timeIntervalSince1970, at: from, src: "test")
            for at in [from, midnight, to] { try d.record("usage/codex/a/week", 80, at: at, src: "test") }
        }
        for at in [midnight, to] {
            let limits = try await FactReadings(db: db).limitsAround(account: "codex/a", from: from, to: at)
            #expect(limits.first?.resetsAt == end)
            #expect(limits.first?.reset == (at >= end))
        }
    }
}
