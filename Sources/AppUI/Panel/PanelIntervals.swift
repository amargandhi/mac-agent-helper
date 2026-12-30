import SwiftUI
import HelperCore
import struct SwiftUI.Text

extension RunningLine {
    var intervals: [Double] { zip(points, points.dropFirst()).map { max(0, $1.y - $0.y) } }
}

extension PanelPicture.Graph.Total {
    var intervalCount: Int { max(0, whole.points.count - 1) }
    func index(_ x: Double) -> Int { min(max(0, intervalCount - 1), max(0, Int(x * Double(intervalCount)))) }
    func label(_ i: Int) -> String {
        let d = starts.indices.contains(i) ? starts[i] : from
        return isHourly ? PanelWords.clock(d) : Figures.day(d, now: to)
    }
    func intervalValue(_ line: RunningLine, at i: Int?, kind: PanelChart.Kind) -> String {
        if let i, gaps.contains(i) { return PanelWords.unknown }
        if let costs = prices[line.id] {
            if let i, costs.indices.contains(i) { return PanelWords.costWords(costs[i]) }
            if i == nil { return PanelWords.costWords(costs.reduce(into: UsageCost()) { $0 += $1 }) }
        }
        let v = i.map { line.points[$0 + 1].y - line.points[$0].y } ?? line.total
        return GraphWords.value(v, kind)
    }
    static let plotHeight: CGFloat = 54
    @MainActor func legendRows(_ chart: PanelChart, width: CGFloat) -> Int {
        max(nameLines, RunningChart.nameRows(lines, { GraphWords.value($0, chart.kind) }, in: width))
    }
}

/// The same scale, key, replay and keyboard input as the running total, with one slot per day or hour.
struct PanelIntervals: View {
    let total: PanelPicture.Graph.Total, chart: PanelChart, cursor: ChartCursor, legendRows: Int
    private var count: Int { total.intervalCount }
    private var linePlot: Bool { chart.drawing == .lines }
    private var stacked: Bool { chart.drawing == .stacked }
    private var height: CGFloat { PanelPicture.Graph.Total.plotHeight }
    private func value(_ line: RunningLine, _ i: Int?) -> String { total.intervalValue(line, at: i, kind: chart.kind) }

    var body: some View {
        let rows = total.lines.filter { $0.points.count == count + 1 }
        if count > 0, !rows.isEmpty { frame(rows) }
    }

    private func frame(_ rows: [RunningLine]) -> some View {
        let values = rows.map(\.intervals)
        let peaks = stacked ? total.whole.intervals : values.compactMap { $0.max() }
        let scale = RunningChart.scale(peaks.max() ?? 0, height: height)
        let marks = (0...scale.steps).map { k -> PlotMark in
            let y = Double(k) / Double(scale.steps)
            return PlotMark(y: y, text: GraphWords.value(scale.top * y, chart.kind))
        }
        let gutter = PlotRules.gutter(marks), at = cursor.at.map(total.index)
        let stops = (0..<count).map { (Double($0) + 0.5) / Double(count) }
        let track = linePlot ? ReplayTrack(stops: stops) : ReplayTrack(columns: count)
        let selected = cursor.pointed.map(total.index)
        let heads = linePlot ? rows.indices.map { trace(rows[$0], values[$0], stops, scale.top) } : []
        return VStack(alignment: .leading, spacing: 0) {
            ChartFlow(spacing: 12, line: 4) {
                ForEach(rows) { line in
                    HStack(spacing: 5) {
                        Circle().fill(line.colour).frame(width: 8, height: 8)
                        Text(line.name).lineLimit(1)
                        Text(value(line, at)).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize()
                    }.font(ChartType.small).help(line.name)
                }
            }.frame(height: 22 * CGFloat(legendRows), alignment: .top).padding(.bottom, RunningChart.air)
            VStack(spacing: 6) {
                ZStack {
                    PlotRules(marks: marks, gutter: gutter)
                    ReplayPlot(cursor: cursor, way: linePlot ? .sweep : .rise(count), heads: { heads }, label: { total.label(total.index($0)) }) {
                        GeometryReader { proxy in
                            ZStack {
                                if linePlot { curves(proxy.size, heads, selected) }
                                else { columns(proxy.size, rows, values, scale.top, selected) }
                            }.oneDrawing()
                        }
                    }
                }
                .frame(height: height)
                .modifier(ChartInput(cursor: cursor, stops: stops, marks: stops, question: total.isHourly ? DashWords.byHour : DashWords.byDay,
                                     finding: total.figure, say: { spoken(rows, total.index($0)) }, sayRange: nil, track: track)).zIndex(1)
                axis
            }.padding(.leading, gutter)
        }
    }

    private func spoken(_ rows: [RunningLine], _ i: Int) -> String {
        let note = i == count - 1 && !total.isHourly ? DashWords.dayNotOver : nil
        let names: [String?] = rows.map { PanelWords.join([$0.name, value($0, i)]) }
        return PanelWords.join([total.label(i), note] + names)
    }

    private var axis: some View {
        GeometryReader { g in
            ForEach(ChartType.fitting(total.ticks, in: g.size.width)) { t in
                Text(t.text).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize().clearsHead(cursor).offset(x: t.left)
            }
        }.frame(height: 16).headRoom().accessibilityHidden(true)
    }

    private func gap(_ id: String, _ i: Int) -> Bool {
        if total.gaps.contains(i) { return true }
        guard let prices = total.prices[id], prices.indices.contains(i) else { return false }
        return prices[i].usd == nil
    }

    private func trace(_ row: RunningLine, _ values: [Double], _ stops: [Double], _ top: Double) -> ReplayHead {
        var runs: [[UnitPoint2]] = [], points: [UnitPoint2] = []
        for i in values.indices {
            if gap(row.id, i) {
                if !points.isEmpty { runs.append(points); points = [] }
            } else { points.append(.init(x: stops[i], y: values[i] / top)) }
        }
        if !points.isEmpty { runs.append(points) }
        return ReplayHead(runs: runs, colour: row.colour, stays: false)
    }

    private struct ClipRect: Shape {
        let rect: CGRect
        func path(in _: CGRect) -> Path { Path(rect) }
    }
    private struct CurveRun {
        let stroke: Path, area: Path, colour: Color, split: CGFloat, dotsFill: Path, dotsStroke: Path
    }
    private struct ColumnSeries {
        let colour: Color, full: Path, dim: Path, openFull: Path, openDim: Path
    }

    /// The moving dot and the stroke use the same monotone interpolation. Only the unfinished tip is dashed.
    private func curves(_ size: CGSize, _ heads: [ReplayHead], _ selected: Int?) -> some View {
        let rect = CGRect(origin: .zero, size: size)
        var built: [CurveRun] = []
        for head in heads {
            for points in head.runs {
                guard let first = points.first, let last = points.last else { continue }
                let stroke = SmoothLine(points).path(in: rect)
                let open = !total.isHourly && total.index(last.x) == count - 1
                let split = open && points.count > 1 ? points[points.count - 2].x * size.width : size.width
                var area = stroke
                area.addLine(to: .init(x: last.x * size.width, y: size.height))
                area.addLine(to: .init(x: first.x * size.width, y: size.height))
                area.closeSubpath()
                var dotsFill = Path(), dotsStroke = Path()
                for p in points where points.count == 1 || total.index(p.x) == selected || selected == nil && p == last {
                    let dot = CGRect(x: p.x * size.width - 3, y: (1 - p.y) * size.height - 3, width: 6, height: 6)
                    if open && p == last { dotsStroke.addEllipse(in: dot) } else { dotsFill.addEllipse(in: dot) }
                }
                built.append(CurveRun(stroke: stroke, area: area, colour: head.colour, split: split, dotsFill: dotsFill, dotsStroke: dotsStroke))
            }
        }
        return ZStack(alignment: .topLeading) {
            ForEach(Array(built.enumerated()), id: \.offset) { _, r in
                ZStack(alignment: .topLeading) {
                    r.area.fill(r.colour.opacity(0.10))
                    r.stroke.stroke(r.colour, lineWidth: 2)
                }
                .clipShape(ClipRect(rect: CGRect(x: 0, y: 0, width: r.split, height: size.height)))
                if r.split < size.width {
                    r.stroke.stroke(r.colour, style: .init(lineWidth: 2, dash: [3, 3]))
                        .clipShape(ClipRect(rect: CGRect(x: r.split, y: 0, width: size.width - r.split, height: size.height)))
                }
                if !r.dotsFill.isEmpty { r.dotsFill.fill(r.colour) }
                if !r.dotsStroke.isEmpty { r.dotsStroke.stroke(r.colour, lineWidth: 1.5) }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading).clipped()     // a line on the floor of the plot is as thin as it always was
    }

    private func columns(_ size: CGSize, _ rows: [RunningLine], _ values: [[Double]], _ top: Double, _ selected: Int?) -> some View {
        let w = size.width / CGFloat(count), space = min(5, w * 0.18)
        let width = (w - space) / CGFloat(stacked ? 1 : rows.count)
        var base = Array(repeating: size.height, count: count)
        var built: [ColumnSeries] = []
        for (j, row) in rows.enumerated() {
            var full = Path(), dim = Path(), openFull = Path(), openDim = Path()
            for (i, v) in values[j].enumerated() where v > 0 && !gap(row.id, i) {
                let h = size.height * CGFloat(v / top), x = CGFloat(i) * w + space / 2 + (stacked ? 0 : CGFloat(j) * width)
                let rect = CGRect(x: x, y: base[i] - h, width: width - min(1, width * 0.12), height: h)
                let bar = Path(roundedRect: rect, cornerRadius: min(2, min(h / 3, width / 4))), isFull = selected == nil || selected == i
                if i == count - 1 && !total.isHourly {
                    if isFull { openFull.addPath(bar) } else { openDim.addPath(bar) }
                } else {
                    if isFull { full.addPath(bar) } else { dim.addPath(bar) }
                }
                if stacked { base[i] -= h }
            }
            built.append(ColumnSeries(colour: row.colour, full: full, dim: dim, openFull: openFull, openDim: openDim))
        }
        return ZStack(alignment: .topLeading) {
            ForEach(Array(built.enumerated()), id: \.offset) { _, s in
                if !s.full.isEmpty { s.full.fill(s.colour) }
                if !s.dim.isEmpty { s.dim.fill(s.colour.opacity(0.4)) }
                if !s.openFull.isEmpty {
                    s.openFull.fill(s.colour.opacity(0.45))
                    s.openFull.stroke(s.colour, style: .init(lineWidth: 1, dash: [2, 2]))
                }
                if !s.openDim.isEmpty {
                    let ink = s.colour.opacity(0.4)
                    s.openDim.fill(ink.opacity(0.45))
                    s.openDim.stroke(ink, style: .init(lineWidth: 1, dash: [2, 2]))
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading).clipped()     // a line on the floor of the plot is as thin as it always was
    }
}
