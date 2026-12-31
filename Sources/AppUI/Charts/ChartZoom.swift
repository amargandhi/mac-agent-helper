import AppKit
import SwiftUI

/// Both axes use fractions. A cursor is always in the full period, even as the
/// visible part moves. The chart supplies the smallest sensible span.
struct TimeViewport: Equatable {
    private(set) var start = 0.0, span = 1.0
    var end: Double { start + span }
    var isZoomed: Bool { span < 1 }

    static func minimumSpan(count: Int, hourly: Bool, centred: Bool) -> Double {
        let slots = max(1, count - (centred ? 0 : 1))
        return min(1, (hourly ? 24.0 : 1.0) / Double(slots))
    }

    func time(_ position: Double) -> Double { start + span * min(1, max(0, position)) }
    func position(_ time: Double) -> Double {
        // Avoid losing a release on the last day to floating-point round-off.
        if time == end { return 1 }
        return (time - start) / span
    }

    mutating func zoom(by factor: Double, at position: Double, minimum: Double) {
        guard factor.isFinite, factor > 0, position.isFinite, minimum > 0 else { return }
        let anchor = time(position)
        span = min(1, max(minimum, span / factor))
        start = min(1 - span, max(0, anchor - min(1, max(0, position)) * span))
    }

    mutating func move(by pages: Double) {
        guard pages.isFinite else { return }
        start = min(1 - span, max(0, start + span * pages))
    }

    mutating func reveal(_ time: Double) {
        if time < start || time > end {
            start = min(1 - span, max(0, time - span / 2))
        }
    }

    /// Reuse the original curves and stroke widths without allocating a view as
    /// wide as the magnified chart. Clip the marks, never the axes or tooltip.
    func plot<S: Shape>(_ shape: S) -> PathShape<S> { PathShape(viewport: self, shape: shape) }

    struct PathShape<S: Shape>: Shape {
        let viewport: TimeViewport, shape: S
        func path(in rect: CGRect) -> Path {
            let width = rect.width / viewport.span
            return shape.path(in: CGRect(x: rect.minX - width * viewport.start, y: rect.minY, width: width, height: rect.height))
        }
    }

    /// Hatching is generated in points. Only generate stripes inside the plot.
    func visible(_ boxes: [UnitBox]) -> [UnitBox] {
        guard isZoomed else { return boxes }
        return boxes.compactMap { box in
            guard box.x1 > start, box.x0 < end else { return nil }
            var part = box
            part.x0 = max(0, position(box.x0))
            part.x1 = min(1, position(box.x1))
            return part
        }
    }
}

@MainActor struct ChartZoom {
    @Binding var viewport: TimeViewport
    let minimum: Double, cursor: ChartCursor

    var hint: String { say("Chart.zoomHelp") }

    enum Action: Equatable {
        case zoom(Double, at: Double), pan(Double), reset

        static func scroll(dx: Double, dy: Double, precise: Bool, option: Bool, at x: Double,
                           width: Double, zoomed: Bool) -> Self? {
            if option, dy != 0 {
                return .zoom(exp(dy * (precise ? 0.01 : 0.16)), at: x)
            }
            guard zoomed, width > 0, abs(dx) > abs(dy) else { return nil }
            return .pan(-dx / width)
        }
    }

    func apply(_ action: Action) {
        var next = viewport
        switch action {
        case let .zoom(factor, anchor): next.zoom(by: factor, at: anchor, minimum: minimum)
        case let .pan(pages): next.move(by: pages)
        case .reset: next = TimeViewport()
        }
        if action == .reset { cursor.clear() }
        guard next != viewport else { return }
        if let pinned = cursor.pinned, pinned < next.start || pinned > next.end { cursor.clear() }
        cursor.preview = nil
        viewport = next
    }

    /// On entering a zoomed plot, arrows and VoiceOver start in the visible
    /// interval. Subsequent steps can cross its edge and reveal the next date.
    func entryStops(_ stops: [Double]) -> [Double] {
        guard viewport.isZoomed, cursor.at == nil else { return stops }
        let visible = stops.filter { $0 >= viewport.start && $0 <= viewport.end }
        return visible.isEmpty ? stops : visible
    }

    func key(_ press: KeyPress, direction: Int) -> Bool {
        if press.modifiers == .option {
            guard viewport.isZoomed else { return false }
            switch press.key {
            case .leftArrow: apply(.pan(-0.5 * Double(direction)))
            case .rightArrow: apply(.pan(0.5 * Double(direction)))
            default: return false
            }
        } else {
            guard press.modifiers.subtracting(.shift).isEmpty else { return false }
            switch press.characters {
            case "=", "+": apply(.zoom(2, at: 0.5))
            case "-", "−": apply(.zoom(0.5, at: 0.5))
            case "0": apply(.reset)
            default: return false
            }
        }
        return true
    }
}

struct ChartZoomButtons: View {
    let zoom: ChartZoom
    var body: some View {
        let v = zoom.viewport
        HStack(spacing: 3) {
            control("chevron.left", say("Chart.earlier"), .pan(-0.5), v.start <= 0)
            control("minus.magnifyingglass", say("Chart.zoomOut"), .zoom(0.5, at: 0.5), !v.isZoomed)
            control("plus.magnifyingglass", say("Chart.zoomIn"), .zoom(2, at: 0.5), v.span <= zoom.minimum,
                    help: zoom.hint)
            control("arrow.counterclockwise", say("Chart.resetZoom"), .reset, !v.isZoomed)
            control("chevron.right", say("Chart.later"), .pan(0.5), v.end >= 1)
        }.buttonStyle(.borderless)
    }

    private func control(_ symbol: String, _ name: String, _ action: ChartZoom.Action, _ disabled: Bool, help: String? = nil) -> some View {
        Button { zoom.apply(action) } label: {
            Image(systemName: symbol).frame(width: 23, height: 20).contentShape(.rect)
        }.disabled(disabled).accessibilityLabel(name).help([name, help].compactMap { $0 }.joined(separator: "\n"))
    }
}

/// Observe the events for just this plot. The original SwiftUI layer still
/// handles hover, click, drag, focus and replay. Vertical scroll stays with
/// the enclosing page. AppKit supplies the momentum deltas after a swipe.
struct ChartGestures: NSViewRepresentable {
    let zoom: ChartZoom
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.zoom = zoom }
    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.stop() }

    final class Surface: NSView {
        var zoom: ChartZoom?
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .scrollWheel, .leftMouseDown]) { [weak self] event in
                let handled = MainActor.assumeIsolated { self?.handle(event) == true }
                return handled ? nil : event
            }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        func handle(_ event: NSEvent) -> Bool {
            guard let zoom, !zoom.cursor.replay.isOn, let window, event.window === window,
                  window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor, bounds.width > 0 else { return false }
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point), visibleRect.contains(point) else { return false }
            let x = (point.x - bounds.minX) / bounds.width
            switch event.type {
            case .magnify:
                zoom.apply(.zoom(exp(event.magnification), at: x))
            case .scrollWheel:
                guard let action = ChartZoom.Action.scroll(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
                                                          precise: event.hasPreciseScrollingDeltas, option: event.modifierFlags.contains(.option),
                                                          at: x, width: bounds.width, zoomed: zoom.viewport.isZoomed) else { return false }
                zoom.apply(action)
            case .leftMouseDown where event.clickCount == 2:
                zoom.apply(.reset)
            default: return false
            }
            return true
        }
    }
}
