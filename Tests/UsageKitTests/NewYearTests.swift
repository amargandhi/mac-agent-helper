import Foundation
import HelperCore
import Testing
@testable import UsageKit

@Suite struct NewYearProviders {
    let midnight = Date(timeIntervalSince1970: 1_798_761_600) // 1 January 2027 UTC

    private func google(_ key: String, _ value: Any) throws -> LimitWindow {
        let data = try JSONSerialization.data(withJSONObject: ["remaining_fraction": 0.5, key: value])
        return try #require(GoogleLimits.windows(data).first)
    }

    @Test(arguments: [
        ("2026-12-31T23:59:59Z", -1.0), ("2027-01-01T00:00:01Z", 1.0),
        ("2027-01-01T00:00:01.500+13:00", -46_798.5), ("2026-12-31T23:59:59-08:00", 28_799.0),
        ("2027-01-01T00:00:01+05:30", -19_799.0), ("2027-01-01T00:00:01+14:00", -50_399.0),
        ("2028-01-01T00:00:01Z", 31_536_001.0)
    ])
    func providerDates(_ text: String, _ offset: Double) throws {
        let end = midnight + offset, now = end - 90
        let windows = ClaudeLimits.windows(["limits": [["kind": "weekly_all", "resets_at": text]],
                                           "five_hour": ["resets_at": text]])
        #expect(ClaudeLimits.date(text) == end)
        #expect(windows.map(\.resetsAt) == [end, end])
        for key in ["reset_time", "resets_at", "reset_at"] {
            let w = try google(key, text)
            #expect(w.resetsAt?.timeIntervalSince(now) == 90)
            #expect(w.isCurrent(at: now))
        }
    }

    private func codex(_ reset: Any) -> [String: Any] {
        ["secondary": ["usedPercent": 60, "windowDurationMins": 10_080, "resetsAt": reset]]
    }

    @Test(arguments: ["01-01T03:00:00Z", "Jan 1 03:00 UTC", "2027-01-01T03:00:00", "2027-01-01T03:00:00.123"])
    func incomplete(_ text: String) throws {
        #expect(ClaudeLimits.date(text) == nil)
        let claude = try #require(ClaudeLimits.windows(["seven_day": ["resets_at": text]]).first)
        let other = try #require(CodexProbe.windows(["codex": codex(text)]).first)
        let g = try google("reset_time", text)
        #expect(claude.resetsAt == nil && other.resetsAt == nil && g.resetsAt == nil)
    }

    @Test(arguments: [-1.0, 1, 10_800])
    func seconds(_ offset: Double) throws {
        let end = midnight + offset, seconds = end.timeIntervalSince1970
        #expect(ClaudeLimits.moment(seconds) == end)
        #expect(ClaudeLimits.moment(seconds * 1000) == nil)
        let g = try google("reset_time", seconds)
        #expect(g.resetsAt == end)
        let w = try #require(CodexProbe.windows(["codex": codex(seconds)]).first)
        #expect(w.resetsAt == end && w.durationSeconds == 604_800)
        let credits = CodexProbe.credits(["availableCount": 1, "credits": [["id": "example", "expiresAt": seconds]]])
        #expect(credits?.listed?.first?.expires == end)
    }

    @Test func savedAndSeen() async throws {
        let now = midnight - 1800, end = midnight + 3600
        let windows = CodexProbe.windows(["codex": codex(end.timeIntervalSince1970)])
        let row = Schedule.after(AccountRow(id: "codex/a", provider: .codex, firstSeen: now),
                                 .read(windows, source: "test", terms: Terms(allowed: true)), now: now)
        let store = UsageStore(db: try Database(path: ":memory:"))
        try await store.prepare()
        try await store.db.transaction { try UsageStore.save(row, $0) }
        let rows = try await store.all()
        let old = try #require(rows.first)
        #expect(old.resets["week"] == end)
        #expect(Schedule.merge(old.windows, from: now, [], now: end - 1).first?.resetsAt == end)
        #expect(Schedule.merge(old.windows, from: now, [], now: end).isEmpty)
        for delta in [0.0, 120, 121, 31_536_000] {
            let seen = SeenLimits.Seen(name: "codex", at: midnight, set: codex(end.timeIntervalSince1970 + delta))
            let added = SeenLimits.add([seen], to: old, now: midnight)
            #expect(added?.windows.first?.resetsAt == (delta <= 120 ? end + delta : nil))
        }
    }

    @Test func forecastStopsAtReset() throws {
        let now = midnight - 600, end = midnight + 3600
        var w = LimitWindow(id: "5h", title: "Session", usedPercent: 80, resetsAt: end, durationSeconds: 18_000)
        let points = [40.0, 60, 80].map { SeriesPoint(at: now + ($0 - 80) * 45, value: $0) }
        let f = try #require(Forecaster.forecast(w, points: points, readAt: now))
        let earliest = try #require(f.earliest), latest = try #require(f.latest)
        #expect(earliest > midnight && earliest <= latest && latest < end)
        #expect(Forecaster.forecast(w, points: points, readAt: end) == nil)
        w.resetsAt = now + 900
        #expect(Forecaster.range(w, used: 80, points: points, readAt: now) == nil)
    }
}
