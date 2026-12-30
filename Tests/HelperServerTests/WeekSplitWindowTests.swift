import Foundation
import Testing
import HelperCore
@testable import HelperServer

/// `week` calls every split it lists weekly, so only a weekly limit all work counts in may be split there.
struct WeekSplitWindowTests {
    private func w(_ id: String, days: Double) -> LimitWindow { LimitWindow(id: id, title: id, usedPercent: 10, resetsAt: nil, durationSeconds: days * 86400) }

    @Test func onlyASharedWeekIsWeekly() {
        #expect(Router.weekWindow([w("5h", days: 5.0 / 24), w("week-opus", days: 7), w("week", days: 7)])?.id == "week")
        #expect(Router.weekWindow([w("5h", days: 5.0 / 24)]) == nil)
        #expect(Router.weekWindow([w("week-opus", days: 7)]) == nil)
        var extra = w("week", days: 7); extra.extra = true
        #expect(Router.weekWindow([extra]) == nil)
    }

    @Test func aNamedSplitStillFallsBack() {
        #expect(Router.splitWindow([w("5h", days: 5.0 / 24), w("week", days: 7)]).id == "week")
        #expect(Router.splitWindow([w("week-opus", days: 7), w("5h", days: 5.0 / 24)]).id == "5h")
        #expect(Router.splitWindow([w("week-opus", days: 7)]).id == "week-opus")
    }
}
