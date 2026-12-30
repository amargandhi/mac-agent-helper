import Foundation
import SwiftUI
import Testing
@testable import AppUI

@Suite @MainActor struct DashboardPlotAlignmentTests {
    @Test func statsLineFillAndEndUseTheSameBounds() {
        let box = CGRect(x: 13, y: 7, width: 272, height: 50)
        let readings = [UnitPoint2(x: 0, y: 0), UnitPoint2(x: 1, y: 100)]
        for part in [StatsTrace.Part.line, .area] {
            let path = StatsTrace(runs: [readings], top: 100, part: part).path(in: box)
            #expect(path.boundingRect == box)
        }
        #expect(StatsTrace.place(readings[1], in: box, top: 100) == CGPoint(x: box.maxX, y: box.minY))
        let late = StatsTrace.place(.init(x: 0.75, y: 50), in: box, top: 100)
        #expect(late == CGPoint(x: 217, y: box.midY))
        let end = CGPoint(x: box.maxX, y: box.midY)
        #expect(StatsGraph.rings([end, end]) == [1, 0])
        #expect(StatsGraph.rings([late, end]) == [0, 0])
    }

    @Test func pastWeekLabelsStayOnTheirOwnColumnsAndClearEachOther() {
        let dates = (0..<12).map { TimeGraph.Tick(id: (Double($0) + 0.5) / 12, label: "28 Dec") }
        let size = ChartType.small("28 Dec")
        #expect(AxisLabels.fitting(dates, in: (size + 10) * 12) == dates)
        let width = (size + 2) * 12
        let kept = AxisLabels.fitting(dates, in: width)
        #expect(kept == dates.enumerated().compactMap { $0.offset.isMultiple(of: 2) ? nil : $0.element })
        #expect(zip(kept, kept.dropFirst()).allSatisfy { ($1.id - $0.id) * width >= size + 8 })
        #expect(AxisLabels.fitting(dates, in: 0).isEmpty)
    }

    @Test func shortChartsUseRoundMinutesEvenWhenTheWindowStartsMidMinute() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let from = Date(timeIntervalSince1970: 31)
        let marks = TimeGraph.clockMarks(from, from.addingTimeInterval(300), calendar: calendar)
        #expect(marks.map(\.timeIntervalSince1970) == [60, 120, 180, 240, 300])
    }

    @Test func fourOClockKeepsItsPlaceOnTheClockChangeDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/London"))
        for (month, day, hours) in [(3, 29, 3), (10, 25, 5)] {
            let start = try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day)))
            let end = try #require(calendar.date(byAdding: .day, value: 1, to: start))
            let marks = TimeGraph.clockMarks(start, end, calendar: calendar)
            #expect(marks.map { calendar.component(.hour, from: $0) } == [0, 4, 8, 12, 16, 20, 0])
            #expect(marks.dropFirst().first?.timeIntervalSince(start) == Double(hours * 3600))
        }
    }
}
