import Accessibility
import SwiftUI
import HelperCore

/// Where somebody is looking on a plot. Only the line and the words beside it read this, so moving it draws no graph again.
@MainActor @Observable final class GraphCursor {
    var preview: Double?
    var pinned: Double?
    var at: Double? { pinned ?? preview }
    func clear() { pinned = nil }
    func step(_ n: Int, _ stops: [Double]) {
        guard !stops.isEmpty else { return }
        guard let x = at else { pinned = stops[n < 0 ? stops.count - 1 : 0]; return }
        let here = max(0, (stops.lastIndex { $0 <= x + 1e-9 } ?? 0)); pinned = stops[min(stops.count - 1, max(0, here + n))]
    }
}
/// One way to inspect every plot. Hover previews. A click or Space keeps the place, the arrow keys step through real readings, and Escape lets go.
struct PlotInput: ViewModifier {
    let cursor: GraphCursor, stops: [Double], label: String, say: (Double) -> String, summary: String
    @FocusState private var isFocused: Bool
    @State private var byKey = false      // a ring only for somebody who came here with the keyboard
    func body(content: Content) -> some View {
        content
            .overlay { GeometryReader { g in
                Color.clear.contentShape(.rect)
                    .onContinuousHover { h in let x: Double? = if case .active(let p) = h { min(1, max(0, p.x / g.size.width)) } else { nil }; if cursor.preview != x { cursor.preview = x } }
                    .gesture(SpatialTapGesture().onEnded { t in let x = min(1, max(0, t.location.x / g.size.width)); cursor.pinned = cursor.pinned.map { abs($0 - x) < 0.01 } == true ? nil : x; isFocused = true })
            } }
            .focusable().focused($isFocused).focusEffectDisabled()
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 2).padding(-5).opacity(isFocused && byKey ? 1 : 0) }
            .onChange(of: isFocused) { byKey = isFocused && NSApp.currentEvent?.type == .keyDown }
            .onKeyPress(phases: [.down, .repeat]) { k in
                let n = k.modifiers.contains(.shift) ? 4 : 1
                switch k.key {
                case .leftArrow: cursor.step(-n, stops); case .rightArrow: cursor.step(n, stops)
                case .home: cursor.pinned = stops.first; case .end: cursor.pinned = stops.last
                case .space: cursor.pinned = cursor.pinned == nil ? cursor.preview ?? stops.last : nil
                case .escape: guard cursor.pinned != nil else { return .ignored }; cursor.clear()
                default: return .ignored
                }
                byKey = true; return .handled
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityValue(cursor.pinned.map(say) ?? summary)
            .accessibilityAdjustableAction { cursor.step($0 == .increment ? 1 : -1, stops) }
    }
}

struct ReadingTable: View {
    let rows: [TimeGraph.Row]
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { r in HStack { Text(r.time).foregroundStyle(PanelLook.quiet); Spacer(minLength: 12); Text(r.value).foregroundStyle(r.isGap ? PanelLook.quiet : .primary) }.frame(minHeight: 24).accessibilityElement(children: .combine); Divider() }
            }
            .padding(.trailing, 12)
        }
    }
}
/// Thin dates from the newest backwards. Keep every label centred on its own column.
struct AxisLabels: View {
    let ticks: [TimeGraph.Tick]
    var cursor: ChartCursor?
    var margin: CGFloat = 0

    static func fitting(_ ticks: [TimeGraph.Tick], in width: CGFloat, margin: CGFloat = 0) -> [TimeGraph.Tick] {
        guard width > 0 else { return [] }
        let widest = ticks.map { ChartType.small($0.label) }.max() ?? 0
        let spacing = zip(ticks, ticks.dropFirst()).map { ($1.id - $0.id) * width }.min() ?? width
        let stride = max(1, Int(((widest + 8) / max(1, spacing)).rounded(.up)))
        return ticks.enumerated().compactMap { index, tick in
            guard (ticks.count - 1 - index).isMultiple(of: stride) else { return nil }
            let x = tick.id * width, half = ChartType.small(tick.label) / 2
            return x - half >= -margin && x + half <= width + margin ? tick : nil
        }
    }

    var body: some View {
        GeometryReader { g in
            ForEach(Self.fitting(ticks, in: g.size.width, margin: margin)) { t in
                Text(t.label).font(ChartType.axis).foregroundStyle(PanelLook.quiet).fixedSize()
                    .clearsHead(cursor).position(x: t.id * g.size.width, y: 8)
            }
        }
        .frame(height: 16).headRoom().accessibilityHidden(true)
    }
}
