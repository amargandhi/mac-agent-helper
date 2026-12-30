import Foundation
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

@Suite(.serialized) @MainActor struct WeekPagesTests {
    private func bar(_ id: String, resets: Date?, share: Double = 0.2) -> PanelPicture.Graph.Bar {
        var b = PanelPicture.Graph.Bar(id: id, name: id, provider: .claude, hue: Hue.of(.claude))
        b.meter = "week"; b.share = share; b.resetsAt = resets
        return b
    }

    @Test func pagesStandInTheOrderTheirLimitsResetSoonestFirst() {
        let now = Date()
        let bars = [bar("late", resets: now.addingTimeInterval(5 * 86400)), bar("unknown", resets: nil),
                    bar("soon", resets: now.addingTimeInterval(3600)), bar("mid", resets: now.addingTimeInterval(86400))]
        #expect(WeekPages.byReset(bars).map(\.id) == ["soon", "mid", "late", "unknown"])
        // Two with the same reset keep the order of the list.
        let same = now.addingTimeInterval(7200)
        #expect(WeekPages.byReset([bar("b", resets: same), bar("a", resets: same)]).map(\.id) == ["b", "a"])
    }

    @Test func eachWeekIsLinedUpFromItsOwnResetToTheNext() {
        let now = Date(), end = now.addingTimeInterval(2 * 86400), start = end.addingTimeInterval(-WeekTrace.span)
        var b = bar("a", resets: end)
        b.periodStart = start; b.lastPoint = .init(at: now, value: 40)
        let series = Series(id: "s", title: "", unit: "%", points: [
            .init(at: start.addingTimeInterval(-3600), value: 90),          // the week before: not on this page
            .init(at: start.addingTimeInterval(86400), value: 10),
            .init(at: start.addingTimeInterval(2 * 86400), value: nil),     // unknown: the line breaks, it does not fall
            .init(at: start.addingTimeInterval(3 * 86400), value: 20),
        ])
        let week = OwnWeek(series: series, bar: b, now: now, left: false)
        #expect(week.start == start && week.end == end)
        #expect(abs((week.now ?? 0) - 5.0 / 7) < 1e-9)
        #expect(week.runs.count == 2)
        #expect(week.runs.flatMap { $0.map(\.y) } == [0.1, 0.2, 0.4])
        #expect(abs((week.runs.first?.first?.x ?? 0) - 1.0 / 7) < 1e-9)
        // Shown as what is left, the same readings stand the other way up.
        #expect(OwnWeek(series: series, bar: b, now: now, left: true).runs.last?.last?.y == 0.6)
        // With no reset known there is nothing to line up.
        #expect(OwnWeek(series: series, bar: bar("b", resets: nil), now: now, left: false).runs.isEmpty)
    }

    @Test func theWeekAsRingsOrLinesIsOneRowOfPagesAndSideBySideIsNot() {
        #expect(PanelGraph.pages(PanelChart(.week, style: .rings)))
        #expect(PanelGraph.pages(PanelChart(.week, style: .lines)))
        #expect(!PanelGraph.pages(PanelChart(.week, style: .bars)))
        #expect(!PanelGraph.pages(PanelChart(.hours, style: .rings)))
    }

    @Test func everyWeekGraphKnowsWhenEachLimitResets() throws {
        for example in [PanelPreview.graphRings, .graph] {
            let bars = try #require(example.store.picture.graph?.bars)
            #expect(bars.contains { $0.resetsAt != nil })
        }
    }
}
