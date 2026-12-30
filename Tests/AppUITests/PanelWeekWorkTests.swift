import Foundation
import Observation
import Synchronization
import Testing
import HelperCore
@testable import AppUI

@MainActor @Suite struct PanelWeekWorkTests {
    @Test func aRetainedPanelDoesNotObserveFleetLayoutOrFallbackHistoryWhileClosed() throws {
        let source = PanelPreview.graph.store
        let model = AppModel(socket: "/synthetic/not-connected")
        model.fleet = source.model.fleet
        model.panel = source.model.panel
        let store = PanelStore(model: model)
        store.settle()
        let name = try #require(store.limitList?.bars.first?.seriesName)
        store.didClose()

        let changed = Mutex(false)
        withObservationTracking {
            _ = store.graphsAbove
            _ = store.offersAnotherGraph
            _ = store.weekStyle
            _ = store.offersGraph
            _ = store.picture.layout.details
            _ = store.weeklySamples(name)
        } onChange: { changed.withLock { $0 = true } }

        model.fleet = source.model.fleet
        model.panel.charts = [.init(.week, style: .lines)]
        model.panel.details = [.reset]
        model.series[name] = Series(id: name, title: "", unit: "%", points: [.init(at: .now, value: 27)])
        let invalidated = changed.withLock { $0 }
        #expect(!invalidated)
        #expect(store.limitList != nil && store.weeklySamples(name) == nil)

        store.settle()
        #expect(store.limitList == nil && store.graph?.chart.weeklyLines == true)
        #expect(store.picture.layout.details == [.reset])
        #expect(store.weeklySamples(name)?.points.first?.value == 27)
        store.didClose()
    }

    @Test func onlyNewAccountsNeedHistoryUntilExpiryOrManualRefresh() {
        let now = Date(), names = Set((0..<121).map { "usage/claude/\($0)/week" })
        let added = "usage/claude/120/week"
        let existing = names.subtracting([added])
        let cached = Dictionary(uniqueKeysWithValues: existing.map { ($0, Series(id: $0, title: "", unit: "%", points: [])) })
        func needed(_ age: Double, forced: Bool = false) -> Set<String> {
            PanelStore.weeksNeeded(names, cached: cached, at: now.addingTimeInterval(-age), now: now, forced: forced)
        }
        #expect(needed(299) == [added])
        #expect(PanelStore.weekBatches(needed(299)).map(\.count) == [1])
        #expect(needed(300) == names && needed(-1) == names)
        #expect(needed(1, forced: true) == names)
        #expect(PanelStore.weeksNeeded(existing, cached: cached, at: now, now: now, forced: false).isEmpty)
    }

    @Test func pointingDoesNotInvalidateWeeklyLinesButChangedInputsDo() throws {
        let store = PanelPreview.graph.store
        var bars = try #require(store.picture.graph?.bars)
        try #require(!bars.isEmpty)
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        func stack(_ at: Date, _ slot: Int = 0) -> WeekStack { WeekStack(store: store, bars: bars, slot: slot, now: at) }
        let first = stack(time)
        for bar in bars {
            store.graphBar = bar.id
            #expect(stack(time.addingTimeInterval(1)) == first)
        }
        #expect(stack(time.addingTimeInterval(60)) != first)
        #expect(stack(time, 1) != first)
        let original = bars
        bars[0].lastPoint = .init(at: time, value: 37)
        #expect(stack(time) != first)
        bars = original
        store.model.panel.limits = .left
        store.update(animated: false)
        #expect(stack(time) != first)
    }

    @Test func denseGapsStayOpenEvenWhenUnsortedOrNested() throws {
        var bar = try #require(PanelPreview.graph.store.picture.graph?.bars.first)
        bar.lastPoint = nil; bar.weeklyReset = nil; bar.periodStart = nil
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ i: Int) -> Date { now.addingTimeInterval(Double(i - 600) * 1000) }
        let points = (0..<600).map { SeriesPoint(at: at($0), value: 42) }
        var series = Series(id: "week", title: "", unit: "%", points: points)
        let gaps = (0..<300).map {
            ReadingGap(from: at(2 * $0).addingTimeInterval(5), to: at(2 * $0 + 1).addingTimeInterval(-5), why: .sleep)
        }
        series.gaps = gaps
        let ordered = WeekTrace(series: series, bar: bar, now: now, left: false)
        #expect(ordered.runs.count == 301)
        #expect(ordered.runs.first?.points.count == 1 && ordered.runs.last?.points.count == 1)
        #expect(ordered.runs.dropFirst().dropLast().allSatisfy { $0.points.count == 2 })

        series.points.reverse()
        series.gaps = Array(gaps.reversed()) + [.init(from: at(0), to: at(4), why: .lost)]
        let nested = WeekTrace(series: series, bar: bar, now: now, left: false)
        #expect(nested.runs.count == 303)
        #expect(nested.runs.flatMap { $0.points.map(\.x) } == ordered.runs.flatMap { $0.points.map(\.x) })
    }

    @Test func latestReadingWinsAtResetAndBothWeekEdgesAreInclusive() throws {
        var bar = try #require(PanelPreview.graph.store.picture.graph?.bars.first)
        let now = Date(), start = now.addingTimeInterval(-WeekTrace.span)
        let reset = now.addingTimeInterval(-100)
        bar.weeklyReset = .init(account: bar.id, window: "week", observedAt: reset, expectedAt: reset,
                                resetsAt: nil, used: 1, usedBefore: 90, readBefore: reset.addingTimeInterval(-20))
        bar.lastPoint = .init(at: reset, value: 3)
        let series = Series(id: "week", title: "", unit: "%", points: [
            .init(at: now, value: 9), .init(at: start, value: 41), .init(at: reset, value: 95),
            .init(at: reset.addingTimeInterval(-10), value: 98), .init(at: reset, value: 96)
        ])
        let trace = WeekTrace(series: series, bar: bar, now: now, left: false)
        #expect(trace.runs.map(\.past) == [true, false])
        #expect(trace.runs.flatMap { $0.points.map(\.y) } == [0.41, 0.9, 0.03, 0.09])
        #expect(trace.runs.first?.points.first?.x == 0 && trace.runs.last?.points.last?.x == 1)
    }
}
