import AppKit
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

    @Test func deliberateHorizontalDragsTurnOnePageAndResistTheEnds() {
        var drag = WeekDrag(.init(width: -10, height: 2))
        drag.move(-52, width: 320, page: 1, count: 3)
        #expect(drag.offset == -52)
        #expect(drag.step(.init(width: -52, height: 1), width: 320) == 0)
        #expect(drag.step(.init(width: -75, height: 5), width: 320) == 1)
        #expect(drag.step(.init(width: 700, height: 5), width: 320) == -1)
        #expect(drag.step(.init(width: 95, height: 90), width: 320) == 0)
        #expect(drag.step(.init(width: 3, height: 1), width: 320) == 0)
        drag.move(-200, width: 320, page: 2, count: 3)
        #expect((-24..<0).contains(drag.offset))
        drag.move(200, width: 320, page: 0, count: 3)
        #expect((0..<24).contains(drag.offset))
        let vertical = WeekDrag(.init(width: 2, height: 10))
        #expect(vertical.step(.init(width: -150, height: 10), width: 320) == 0)
    }

    @Test func draggingThePlotPagesWithoutOpeningItAndClickingStillOpensIt() async throws {
        // AppKit's enhanced accessibility tree belongs to this test process alone.
        await #expect(processExitsWith: .success) { try await WeekPagesTests.checkInput() }
    }

    private static func checkInput() async throws {
        NSApplication.shared.finishLaunching()
        _ = AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        let store = PanelPreview.graphWeekly.store, pager = store.weekPagers[0]
        let bars = try #require(store.graph?.bars)
        let graph = WeekPages(store: store, bars: bars, slot: 0, opensOnLines: true)
        let window = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 340, height: 220),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: graph.frame(width: 340, height: 220))
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let start = try #require(pager.page)
        try #require(start > 0 && start + 1 < pager.count)
        func elements(_ root: AnyObject) -> [AnyObject] {
            (root.accessibilityChildren?() ?? []).flatMap { [$0 as AnyObject] + elements($0 as AnyObject) }
        }
        var number = 0
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat) async throws {
            number += 1
            let event = try #require(NSEvent.mouseEvent(with: type, location: .init(x: x, y: 105), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: number, clickCount: 1, pressure: 1))
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(25))
        }
        func drag(_ from: CGFloat, to: CGFloat) async throws {
            try await mouse(.leftMouseDown, from)
            for i in 1...5 { try await mouse(.leftMouseDragged, from + (to - from) * CGFloat(i) / 5) }
            try await mouse(.leftMouseUp, to)
            try await Task.sleep(for: .milliseconds(450))
        }
        try await drag(240, to: 90)
        try #require(pager.page == start + 1 && store.pressed == nil)
        try await drag(40, to: 300)
        try #require(pager.page == start && store.pressed == nil)
        try await drag(180, to: 155)
        try #require(pager.page == start && store.pressed == nil)
        let control = try #require(elements(window).first { [$0.accessibilityTitle?(), $0.accessibilityLabel?()].contains(GraphWords.kind(.week)) })
        try #require(control.accessibilityPerformIncrement?() == true)
        try await Task.sleep(for: .milliseconds(450))
        try #require(pager.page == start + 1)
        let dot = try #require(elements(window).first { $0.accessibilityRole?() == .button && [$0.accessibilityTitle?(), $0.accessibilityLabel?()].contains(say("Panel.graph.weekLines")) })
        try #require(dot.accessibilityPerformPress?() == true)
        try await Task.sleep(for: .milliseconds(450))
        try #require(pager.page == start)
        try await mouse(.leftMouseDown, 180)
        try await mouse(.leftMouseUp, 180)
        try #require(store.pressed == .graph)
    }

    @Test func arrowsMoveOnlyTheSelectedPlotAndNeverWrap() throws {
        let store = PanelPreview.graphSet.store, pager = store.weekPagers[1]
        pager.count = 3
        pager.page = 0
        for _ in store.stops where store.cursor != .otherGraph(1) { store.press(.next) }
        try #require(store.cursor == .otherGraph(1))
        store.press(.left)
        #expect(pager.page == 0)
        store.press(.right)
        #expect(pager.page == 1)
        pager.step(1)
        store.press(.right)
        #expect(pager.page == 2 && store.weekPagers[0].page == nil)
        store.press(.left)
        #expect(pager.page == 1 && store.cursor == .otherGraph(1))
        pager.count = 1
        #expect(pager.page == 0)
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
