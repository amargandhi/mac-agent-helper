import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

@MainActor struct ChartZoomTests {
    @Test func pointerStaysOverTheSameTimeUntilAnEdgeStopsIt() {
        var view = TimeViewport()
        for x in [0.0, 0.21, 0.73, 1.0] {
            let time = view.time(x)
            view.zoom(by: 1.5, at: x, minimum: 1.0 / 30.0)
            #expect(abs(view.time(x) - time) < 1e-10)
            #expect(abs(view.position(time) - x) < 1e-10)
        }
        view.zoom(by: 500, at: 0.3, minimum: 1.0 / 30.0)
        #expect(abs(view.span * 30 - 1) < 1e-12, "span \(view.span)")
        view.move(by: -1000)
        #expect(view.start == 0)
        view.move(by: 1000)
        #expect(view.end == 1)
        #expect(view.position(1) == 1)
        view.zoom(by: 0.0001, at: 0.8, minimum: 1.0 / 30.0)
        #expect(view == TimeViewport())
    }

    @Test func zoomKeepsValuesGapsAndReleaseDatesInStep() throws {
        let now = Date(timeIntervalSince1970: 1_798_632_000)
        let report = DashPreview.report(UsageQuery(.days30), now)
        let p = UsagePicture(report, rows: report.rows, left: 0, group: .provider, isOld: false, problem: nil, isDown: false, me: nil, now: now)
        let release = try #require(p.releases.first)
        for way in [UsagePicture.Way.days, .area, .parts, .running] {
            let trend = UsageTrend(p, .cost, way)
            var view = TimeViewport()
            let time = trend.stops[release.index]
            view.zoom(by: 100, at: time, minimum: trend.minimumSpan)
            #expect(abs(view.span * Double(trend.columns ? 30 : 29) - 1) < 1e-9)
            #expect(trend.index(view.time(time)) == release.index)
            let ticks = trend.ticks(p, in: view)
            #expect(ticks.contains { abs($0.x - time) < 1e-9 && $0.text == p.bars[release.index].tick })
            let labels = ReleaseLabel.place(p.releases, stops: trend.stops.map(view.position), width: 500)
            #expect(labels.flatMap(\.items).allSatisfy { $0.index == release.index })
            #expect(try abs(#require(labels.first?.items.first?.x) - time * 500) < 1e-8)
            let boxes = view.visible([.init(x0: 0, x1: view.start), .init(x0: 0, x1: 1), .init(x0: view.end, x1: 1)])
            #expect(boxes.count == 1)
            #expect(try abs(#require(boxes.first?.x1) - 1) < 1e-8)
        }
    }

    @Test func oneDayDoesNotZoomAndAnHourlyViewStopsAt24Hours() {
        let now = Date(timeIntervalSince1970: 1_798_632_000)
        var report = DashPreview.report(UsageQuery(.days30), now)
        report.hourly = true
        for n in [24, 30] {
            var partial = report
            partial.bars = Array(report.bars.prefix(n))
            let p = UsagePicture(partial, rows: partial.rows, left: 0, group: .provider, isOld: false, problem: nil, isDown: false, me: nil, now: now)
            #expect(UsageTrend(p, .tokens, .days).minimumSpan == 24 / Double(n))
            #expect(UsageTrend(p, .tokens, .area).minimumSpan == min(1, 24 / Double(n - 1)))
        }
    }

    @Test func wheelAndPanRespectThePageAndMomentum() {
        func wheel(_ x: Double, _ y: Double, option: Bool = false, zoomed: Bool = true) -> ChartZoom.Action? {
            ChartZoom.Action.scroll(dx: x, dy: y, precise: !option, option: option, at: 0.71, width: 400, zoomed: zoomed)
        }
        #expect(wheel(0, 10) == nil)
        #expect(wheel(8, 10) == nil)
        #expect(wheel(10, 0, zoomed: false) == nil)
        #expect(wheel(0, 1, option: true, zoomed: false) == .zoom(exp(0.16), at: 0.71))
        #expect(wheel(10, 0) == .pan(-0.025))
        #expect(wheel(-0.1, 0) == .pan(0.00025))
    }

    @Test func doubleClickInsideThePlotResetsWithoutTakingOtherClicks() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 400, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var state = TimeViewport()
        let cursor = ChartCursor()
        let zoom = ChartZoom(viewport: Binding(get: { state }, set: { state = $0 }), minimum: 0.1, cursor: cursor)
        let surface = ChartGestures.Surface(frame: .init(x: 20, y: 20, width: 300, height: 180))
        surface.zoom = zoom
        window.contentView?.addSubview(surface)
        defer { surface.removeFromSuperview() }
        func click(_ x: CGFloat, _ count: Int) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .init(x: x, y: 80), modifierFlags: [], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count, pressure: 1))
        }
        zoom.apply(.zoom(2, at: 0.25))
        #expect(state.start == 0.125)
        #expect(zoom.entryStops([0, 0.2, 0.6, 0.8]) == [0.2, 0.6])
        cursor.pinned = 0.2
        zoom.apply(.pan(0.5))
        #expect(cursor.pinned == nil)
        #expect(zoom.entryStops([0, 0.2, 0.6, 0.8]) == [0.6, 0.8])
        #expect(try !surface.handle(click(50, 1)))
        #expect(try !surface.handle(click(380, 2)))
        #expect(state.isZoomed)
        #expect(try surface.handle(click(50, 2)))
        #expect(!state.isZoomed)
    }

    @Test func hostedChartReachesItsGestureSurfaceAndKeepsItDuringZoom() async throws {
        _ = NSApplication.shared
        let now = Date(timeIntervalSince1970: 1_798_632_000)
        let store = DashPreview.cost.store(at: now)
        let report = DashPreview.report(UsageQuery(.days30), now)
        let p = UsagePicture(report, rows: report.rows, left: 0, group: .provider, isOld: false, problem: nil, isDown: false, me: nil, now: now)
        let plot = UsageTrendView(store: store, picture: p, trend: UsageTrend(p, .cost, .area))
        let host = NSHostingView(rootView: plot.frame(width: 510).padding(18).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 546, height: 320),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.setFrameOrigin(.init(x: -20000, y: -20000))
        window.orderFrontRegardless()
        func surface(_ view: NSView) -> ChartGestures.Surface? {
            if let v = view as? ChartGestures.Surface { return v }
            return view.subviews.compactMap(surface).first
        }
        for stage in 0...1 {
            try await Task.sleep(for: .milliseconds(250))
            host.layoutSubtreeIfNeeded()
            let view = try #require(surface(host))
            let zoom = try #require(view.zoom)
            #expect(view.visibleRect.width > 400 && view.visibleRect.height > 100)
            #expect(zoom.viewport.isZoomed == (stage == 1))
            if let folder = ProcessInfo.processInfo.environment["CHART_PROOF"] {
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "chart-\(stage).png"))
            }
            zoom.apply(.zoom(4, at: 0.69))
        }
    }
}
