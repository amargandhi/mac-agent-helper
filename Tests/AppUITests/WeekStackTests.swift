import AppKit
import Foundation
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

@Suite(.serialized) @MainActor struct WeekStackTests {
    @Test func weeklyLinesStandAboveTheAccountListAndSurviveSaving() throws {
        let store = PanelPreview.graph.store
        let item = try #require(PanelMenus.column(store).items.first { $0.title == say("Panel.graph.weekStack") })
        _ = (item.target as? NSObject)?.perform(try #require(item.action))
        let chart = try #require(store.graph?.chart)
        #expect(chart.weeklyLines && store.limitList == nil)
        #expect(store.graph?.bars.count == 5)
        let saved = try CataloguePanel().changed(by: store.model.panel.edit)
        #expect(saved.chart?.weeklyLines == true)
        #expect(!PanelChart(.hours).styles.contains(.lines))
        #expect(PanelMenus.graph(store).items.contains { item in
            item.submenu?.items.contains { $0.title == say("Panel.graph.weekLines") && $0.state == .on } == true
        })
    }

    @Test func anEarlyResetKeepsBothReadingsWithoutConnectingThem() throws {
        var bar = try #require(PanelPreview.graph.store.picture.graph?.bars.first)
        let now = Date(), seen = now.addingTimeInterval(-1000), old = seen.addingTimeInterval(-60)
        let reset = LimitReset(account: bar.id, window: "week", observedAt: seen, expectedAt: now.addingTimeInterval(3600),
                               resetsAt: seen.addingTimeInterval(WeekTrace.span), used: 2, usedBefore: 98, readBefore: old)
        bar.weeklyReset = reset; bar.lastPoint = .init(at: now, value: 10)
        let series = Series(id: "demo", title: "", unit: "%", points: [
            .init(at: now.addingTimeInterval(-WeekTrace.span - 1), value: 70),
            .init(at: old.addingTimeInterval(-1800), value: 80), .init(at: seen, value: 99)
        ])
        let trace = WeekTrace(series: series, bar: bar, now: now, left: false)
        #expect(trace.marker != nil && trace.runs.map(\.past) == [true, false])
        #expect(trace.runs.flatMap { $0.points.map(\.y) } == [0.8, 0.98, 0.02, 0.1])
        let left = WeekTrace(series: series, bar: bar, now: now, left: true)
        #expect(left.runs.last?.points.last?.y == 0.9)
        #expect(WeekResetLabel.words(reset).contains(say("Panel.graph.seenEarly")))
        var ordinary = reset; ordinary.expectedAt = seen
        #expect(WeekResetLabel.words(ordinary).contains(say("Panel.graph.seenReset")))
    }

    @Test func missingSamplesAndCorrectionsNeverAnnounceAReset() throws {
        let now = Date()
        var bar = try #require(PanelPreview.graph.store.picture.graph?.bars.first)
        bar.weeklyReset = nil; bar.periodStart = nil; bar.lastPoint = nil
        var series = Series(id: "demo", title: "", unit: "%", points: [80.0, 2, nil, 20, 22].enumerated().map {
            SeriesPoint(at: now.addingTimeInterval(Double($0.offset - 5) * 60), value: $0.element)
        })
        series.gaps = [.init(from: now.addingTimeInterval(-100), to: now.addingTimeInterval(-90), why: .sleep)]
        let trace = WeekTrace(series: series, bar: bar, now: now, left: false)
        #expect(trace.marker == nil && trace.runs.count == 4)
        #expect(trace.runs.allSatisfy { !$0.past })
    }

    @Test func shortClaudeHistoryCanReplayWithoutForecasting() throws {
        let start = Date()
        var a = Allowance(provider: .claude, kind: .week, from: start, resets: start.addingTimeInterval(WeekTrace.span), now: start.addingTimeInterval(600))
        a.points = [.init(at: start, value: 1), .init(at: a.now, value: 2)]
        let line = try #require(AllowanceLine(a))
        #expect(!line.isEnough && line.forecast == nil && AllowanceLine.canReplay(line.points))
        let enlarged = line.menuHistory(a)
        #expect(enlarged.points.map(\.x) == [0, 1] && enlarged.date(1) == a.now)
        #expect(!enlarged.isEnough && enlarged.forecast == nil)
        #expect(ReplayTrack(stops: line.points.map(\.x), fills: true, shortHistory: true) != nil)
        #expect(ReplayTrack(stops: [0,0], fills: true, shortHistory: true) == nil)
        #expect(!AllowanceLine.canReplay(Array(line.points.prefix(1))))
    }

    @Test func allVisibleAccountsWithinTheHelpersBatchLimit() {
        let names = Set((0..<121).map { "usage/claude/\($0)/week" })
        let chunks = PanelStore.weekBatches(names)
        #expect(chunks.map(\.count) == [60, 60, 1])
        #expect(Set(chunks.joined()) == names && PanelStore.weekBatches([]).isEmpty)
    }
    @Test func weeklyRowsFitANarrowPanelWithAReset() throws {
        let store = PanelPreview.graph.store
        store.choose(chart: PanelChart(.week, style: .lines))
        var bars = try #require(store.graph?.bars)
        let now = Date(), seen = now.addingTimeInterval(-2 * 86400)
        for i in bars.indices {
            let name = try #require(bars[i].seriesName)
            let end = (bars[i].share ?? 0) * 100
            let samples = (0...42).map { n -> SeriesPoint in
                let part = Double(n) / 42
                let at = now.addingTimeInterval((part - 1) * WeekTrace.span)
                let amount = i == 0 ? (n < 30 ? 90 * Double(n) / 30 : end * Double(n - 30) / 12) : end * part
                return SeriesPoint(at: at, value: amount)
            }
            bars[i].lastPoint = samples.last
            bars[i].periodStart = nil
            store.model.series[name] = Series(id: name, title: "", unit: "%", points: samples)
        }
        bars[0].weeklyReset = LimitReset(account: bars[0].id, window: "week", observedAt: seen,
            expectedAt: now.addingTimeInterval(3600), resetsAt: seen.addingTimeInterval(WeekTrace.span),
            used: 0, usedBefore: 90, readBefore: seen.addingTimeInterval(-1800))
        let view = WeekStack(store: store, bars: bars, slot: 0).padding(12).frame(width: 300).background(.background)
        for dark in [false, true] {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, dark ? .dark : .light))
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            #expect(image.width == 600 && image.height > 260 && image.height < 1100)
            if let folder = ProcessInfo.processInfo.environment["MAH_WEEK_RENDER"] {
                let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(dark ? "week-dark.png" : "week-light.png"))
            }
        }
    }
}
