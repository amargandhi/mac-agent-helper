import SwiftUI
import HelperCore

/// States along one time axis, one row for each thing.
struct LaneModel: Equatable {
    struct Span: Equatable { var from: Double, to: Double, mark: Mark }
    struct Row: Equatable, Identifiable { var id: String, name: String, hue = Hue.mac, provider: Provider? = nil, spans: [Span], losses: [Loss] = [], end: String, say: [Mark: String] = [:] }
    /// An empty outline at a reset: this much was lost then.
    struct Loss: Equatable { var at: Double, share: Double }
    struct Steps: Equatable { var name: String, runs: [[MacTrace.Spot]], gaps: [ClosedRange<Double>], top: Double, end: String }
    var from = Date.distantPast, to = Date.distantPast, steps: Steps?, rows: [Row] = [], ticks: [TimeGraph.Tick] = [], picked: String?, isCells = false, speak = "more.speak"      // cells: one block a day, so no lines are drawn through them
    var length: TimeInterval { to.timeIntervalSince(from) }
    static func spans(_ values: [(Double, Double?)], _ mark: (Double) -> Mark) -> [Span] {     // (share of the period, value) at even steps
        guard values.count > 1 else { return [] }; var out: [Span] = [], step = values[1].0 - values[0].0; step = max(step, 1e-9)
        for (x, v) in values { let s = v.map(mark) ?? .unknown; if let l = out.last, l.mark == s, abs(l.to - x) < step * 0.6 { out[out.count - 1].to = min(1, x + step) } else { out.append(.init(from: x, to: min(1, x + step), mark: s)) } }
        return out
    }
    static func time(_ s: [Span], _ mark: Mark, _ length: TimeInterval) -> TimeInterval { s.filter { $0.mark == mark }.reduce(0) { $0 + $1.to - $1.from } * length }
    func at(_ x: Double, _ s: [Span]) -> Mark? { s.first { $0.from <= x && x < $0.to + 1e-9 }?.mark }
    func say(_ x: Double) -> String {
        let n = steps.flatMap { s in MacTrace(runs: s.runs).value(at: x).map { W.n("pace.agents", Int($0)) } }
        let list = ([n] + rows.map { r in at(x, r.spans).flatMap { r.say[$0] }.map { "\(r.name): \($0)" } }).compactMap(\.self).formatted(.list(type: .and, width: .narrow).locale(F.locale))
        return W.t(speak, ["time": F.when(from.addingTimeInterval(x * length), to), "date": F.date(from.addingTimeInterval(x * length)), "list": list])
    }
    var stops: [Double] { Set(rows.flatMap { $0.spans.map(\.from) } + (steps?.runs.joined().map(\.x) ?? [])).sorted().map { min(1, $0 + 1e-9) } }
}
struct LaneChart: View {
    let model: LaneModel, cursor: ChartCursor, question: String, finding: String; var isNarrow = false
    var pick: ((String) -> Void)?
    static let lane: CGFloat = 16, gap: CGFloat = 12, high: CGFloat = 40
    static func row(at y: CGFloat, in model: LaneModel) -> String? {
        let offset = y - (model.steps == nil ? 0 : high + gap)
        guard offset >= 0 else { return nil }
        let index = Int(offset / (lane + gap))
        guard model.rows.indices.contains(index), offset - CGFloat(index) * (lane + gap) <= lane else { return nil }
        return model.rows[index].id
    }
    /// As wide as the longest words, in any language, up to a third of the chart.
    private func wide(_ t: [String], _ most: CGFloat) -> CGFloat { min(most, ChartGutter.width(t)) }
    var body: some View {
        let m = model, icon: CGFloat = m.rows.contains { $0.provider != nil } ? 22 : 0
        HStack(alignment: .top, spacing: 12) {
            column(.leading) { m.steps?.name } row: { r in HStack(spacing: 6) { if let p = r.provider { ProviderIcon(provider: p, size: 15) } else if icon > 0 { Color.clear.frame(width: 15, height: 1) }; Text(r.name) } }.frame(width: wide(m.rows.map(\.name) + [m.steps?.name ?? ""], isNarrow ? 120 : 170) + icon)
            VStack(spacing: 4) {
                ReplayPlot(cursor: cursor, label: { F.when(m.from.addingTimeInterval($0 * m.length), m.to) }) { LaneMarks(m: m).equatable() }.overlay { LaneCursor(cursor: cursor) }
                    .modifier(ChartInput(cursor: cursor, stops: m.stops, marks: m.ticks.map(\.id), question: question, finding: finding, say: m.say, sayRange: nil, track: .init(stops: m.stops + [1])))
                    .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                        if !cursor.replay.isOn, let id = Self.row(at: tap.location.y, in: m) { pick?(id) }
                    }, including: pick == nil ? .subviews : .all)
                    .zIndex(1)
                ChartTimes(ticks: m.ticks, cursor: cursor)
            }
            column(.trailing) { m.steps?.end } row: { r in Text(r.end).foregroundStyle(PanelLook.quiet) }.frame(width: wide(m.rows.map(\.end) + [m.steps?.end ?? ""], isNarrow ? 130 : 190))
        }.font(PanelLook.note).monospacedDigit().lineLimit(1)
    }
    private func column(_ a: HorizontalAlignment, _ top: () -> String?, @ViewBuilder row: @escaping (LaneModel.Row) -> some View) -> some View {
        VStack(alignment: a, spacing: Self.gap) {
            if let t = top() { Text(t).foregroundStyle(a == .leading ? AnyShapeStyle(.primary) : AnyShapeStyle(PanelLook.quiet)).frame(height: Self.high, alignment: .bottom) }
            ForEach(model.rows) { r in
                if let pick, r.id != "room" {
                    Button { pick(r.id) } label: {
                        row(r).frame(maxWidth: .infinity, alignment: a == .leading ? .leading : .trailing)
                            .frame(height: Self.lane).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityLabel(r.name).accessibilityValue(r.end)
                    .accessibilityAddTraits(model.picked == r.id ? .isSelected : [])
                } else { row(r).frame(height: Self.lane).accessibilityHidden(true) }
            }
        }.frame(maxWidth: .infinity, alignment: a == .leading ? .leading : .trailing).accessibilityHidden(pick == nil || a == .trailing)
    }
}
private struct LaneMarks: View, Equatable {
    let m: LaneModel
    var body: some View {
        VStack(spacing: LaneChart.gap) {
            if let s = m.steps {
                let runs = s.runs.map { $0.map { UnitPoint2(x: $0.x, y: $0.y / max(1, s.top)) } }, ink = Hue.mac.solid
                ZStack {
                    ChartInk.ground
                    Rules(up: m.ticks.map(\.id)).stroke(ChartInk.rest, lineWidth: 0.5)
                    Runs(runs: runs, floor: 0).fill(ink.opacity(0.24)); Runs(runs: runs).stroke(ink, lineWidth: 1.5)
                    Rules(across: [0]).stroke(ChartInk.aim.opacity(0.7), lineWidth: 1)
                }.frame(height: LaneChart.high).clipShape(.rect(cornerRadius: 3))
            }
            ForEach(m.rows) { r in LaneBar(spans: r.spans, hue: r.hue, losses: r.losses, ticks: m.isCells ? [] : m.ticks.map(\.id)).frame(height: LaneChart.lane) }
        }
    }
}
/// One lane. Little room is half as tall as none, and what was not read stays almost empty.
struct LaneBar: View {
    let spans: [LaneModel.Span], hue: Hue; var losses: [LaneModel.Loss] = [], ticks: [Double] = []
    var body: some View {
        func boxes(_ s: Mark, _ high: Double = 1) -> [UnitBox] { spans.filter { $0.mark == s }.map { .init(x0: $0.from, x1: $0.to, y1: high) } }
        return ZStack {
            Boxes(boxes: boxes(.room) + boxes(.tight)).fill(ChartInk.rest); Boxes(boxes: boxes(.pale)).fill(hue.pale)
            Boxes(boxes: boxes(.tight, 0.5), least: 1.5).fill(hue.solid)
            Boxes(boxes: boxes(.waits)).fill(ChartInk.rest); Middles(boxes: boxes(.waits)).fill(hue.solid); Dots(boxes: boxes(.again)).fill(hue.solid)
            Boxes(boxes: boxes(.used) + boxes(.full), least: 1.5).fill(hue.solid)
            Boxes(boxes: boxes(.unknown)).fill(ChartInk.rest.opacity(0.35))
            Boxes(boxes: boxes(.lost).map { $0.inset(0.0015, 0.06) }).stroke(hue.solid, lineWidth: 1.5)
            Rules(up: ticks).stroke(Look.ground, lineWidth: 1)
            GeometryReader { g in ForEach(losses.indices, id: \.self) { i in let l = losses[i], w: CGFloat = 8, h = max(4, g.size.height * l.share / 100); RoundedRectangle(cornerRadius: 1.5).fill(Look.ground).strokeBorder(hue.solid, lineWidth: 1.5).frame(width: w, height: h).position(x: min(g.size.width - w / 2, l.at * g.size.width), y: g.size.height - h / 2) } }
        }.clipShape(.rect(cornerRadius: 3)).accessibilityHidden(true)
    }
}
private struct LaneCursor: View {
    let cursor: ChartCursor
    var body: some View { GeometryReader { g in if let x = cursor.pointed { Rectangle().fill(Color.primary).frame(width: 1.5).padding(.vertical, -3).offset(x: x * g.size.width) } }.allowsHitTesting(false) }
}
