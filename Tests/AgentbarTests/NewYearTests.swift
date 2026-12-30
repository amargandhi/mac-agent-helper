import Foundation
import HelperCore
import Testing
@testable import agentbar

@Suite struct NewYearCommand {
    let midnight = Date(timeIntervalSince1970: 1_798_761_600)

    @Test(arguments: ["Europe/London", "America/Los_Angeles", "Asia/Kolkata", "Pacific/Auckland", "Pacific/Kiritimati"])
    func threeOClock(_ zone: String) throws {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = try #require(TimeZone(identifier: zone))
        let iso = ISO8601DateFormatter()
        for year in [2026, 2027] {
            let now = try #require(c.date(from: DateComponents(year: year, month: 12, day: 31, hour: 23, minute: 30)))
            for next in [false, true] {
                let text = try isoTime("03:00", now: now, calendar: c, next: next)
                let date = try #require(iso.date(from: text))
                #expect(date.timeIntervalSince(now) == (next ? 12_600 : -73_800))
                #expect(c.component(.year, from: date) == (next ? year + 1 : year))
            }
        }
    }

    @Test func explicitTime() throws {
        let now = midnight - 1800
        let time = try isoTime("2027-01-01T00:30:00+13:00", now: now)
        #expect(time == "2026-12-31T11:30:00Z")
        for text in ["01-01T03:00:00Z", "2027-01-01T03:00:00"] {
            #expect(throws: Failure.self) { try isoTime(text, now: now) }
        }
    }

    @Test(arguments: [(3, "EEE HH:mm"), (6, "d MMM HH:mm")])
    func recorded(_ days: Int, _ pattern: String) {
        let end = midnight + 2 * 86400, now = end - Double(days) * 86400
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = pattern
        let w = LimitWindow(id: "week", title: "Week", usedPercent: 96, resetsAt: end, durationSeconds: 604_800)
        let a = AccountUsage(id: "codex/a", provider: .codex, displayName: "Example",
                             limits: .init([w], state: .live, at: now, source: "test"))
        var rows = RecordedRows(now: now)
        #expect(rows.clock(end) == f.string(from: end))
        rows.usage(a, at: now)
        #expect(rows.lines.first?.contains("resets " + f.string(from: end)) == true)
        var passed = RecordedRows(now: end)
        passed.usage(a, at: now)
        #expect(passed.lines.first?.contains("unknown, reset since") == true)
        var mac = MacSnapshot(id: "m", title: "Example", takenAt: end - 1, state: .live, why: nil)
        mac.accounts = [a]
        #expect(StartupHook.line(mac, account: a.id, now: end - 1) != nil)
        #expect(StartupHook.line(mac, account: a.id, now: end) == nil)
    }
}
