import Foundation
import Testing
import HelperCore
@testable import UsageKit

@Suite struct ForecastTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func window(_ used: Double?, resetIn: TimeInterval, length: Double = 18_000) -> LimitWindow { .init(id: "5h", title: "5 hours", usedPercent: used, resetsAt: now.addingTimeInterval(resetIn), durationSeconds: length) }
    func points(_ v: [Double?], every: TimeInterval = 900) -> [SeriesPoint] { v.enumerated().map { .init(at: now.addingTimeInterval(-Double(v.count - 1 - $0.offset) * every), value: $0.element) } }

    @Test func givesARange() throws {
        let r = try #require(Forecaster.range(window(80, resetIn: 9000), used: 80, points: points([50, 60, 70, 80]), readAt: now))
        #expect(r.earliest <= now.addingTimeInterval(1800))
        #expect(try #require(r.latest) >= now.addingTimeInterval(1800))
    }
    @Test func needsThreeRealReadings() {
        #expect(Forecaster.range(window(80, resetIn: 9000), used: 80, points: points([60, nil, nil, 80]), readAt: now) == nil)
        #expect(Forecaster.range(window(80, resetIn: 9000), used: 80, points: points([50, 60, nil, 70, 80]), readAt: now) == nil, "a failed reading is not bridged")
        var open = window(80, resetIn: 9000); open.resetsAt = nil; #expect(Forecaster.range(open, used: 80, points: points([50, 60, 70, 80]), readAt: now) == nil, "without a reset nobody knows what comes first")
    }
    @Test func noneWhenItLastsPastTheReset() {
        #expect(Forecaster.range(window(40, resetIn: 3600), used: 40, points: points([37, 38, 39, 40]), readAt: now) == nil)
    }
    @Test func readingsBeforeAResetDoNotCount() {
        #expect(Forecaster.range(window(20, resetIn: 17_000), used: 20, points: points([90, 95, 2, 20]), readAt: now) == nil)
    }
    @Test func paceIsPlain() {
        #expect(Forecaster.paceNote(window(80, resetIn: 9000), at: now) == "Faster than an even pace: 80% used with 50% of the time gone.")
        #expect(Forecaster.forecast(window(nil, resetIn: 9000), points: [], readAt: now) == nil)
    }
}
