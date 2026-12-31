import SwiftUI
import HelperCore

/// Day and hour are slots, even on a clock change. The plot, keyboard, replay and pointer use the same centres.
struct UsageTrend {
    struct Series: Identifiable {
        let id: String, name: String, ink: Color
        var filter: UsageFilter? = nil, values: [Double?], runs: [[UnitPoint2]] = [], boxes: [UnitBox] = []
        // Keep values separate from plotted heights. An upper band's label only counts that series.
        var heights: [Double?] = []
        var floors: [[UnitPoint2]] = []
    }
    let area: Bool
    let columns: Bool, running: Bool, hourly: Bool, byRow: Bool
    let stops: [Double], labels: [Int], top: Double
    let marks: [PlotMark], missing: [UnitBox], series: [Series]
    let measure: UsagePicture.Measure
    let firstGap: Int?

    @MainActor init(_ p: UsagePicture, _ m: UsagePicture.Measure, _ way: UsagePicture.Way) {
        measure = m
        let n = p.bars.count, stacked = way == .days || way == .columns
        let adding = way == .running || way == .split || way == .total
        let calendar = p.onlyPeriods || p.group == .day && way.grouped
        columns = stacked; running = adding; hourly = p.isHourly; area = way.isArea
        byRow = way.grouped && !adding && !calendar
        let x = p.bars.indices.map { Self.position($0, n, stacked) }
        stops = x; labels = n > 2 ? [0, n / 2, n - 1] : Array(p.bars.indices)
        var gaps: [UnitBox] = []
        for b in p.bars where !b.isAhead && (b.tokens == nil || b.isPart || m == .cost && b.cost.isFloor) {
            let half = 0.5 / Double(max(1, stacked ? n : n - 1))
            gaps.append(.init(x0: max(0, x[b.id] - half), x1: min(1, x[b.id] + half)))
        }
        missing = gaps
        firstGap = gaps.first.flatMap { gap in x.firstIndex { $0 >= gap.x0 } }
        var lines: [Series]
        if calendar {
            var sum = 0.0
            let values = p.bars.map { b -> Double? in
                guard b.tokens != nil, m != .cost || b.usd != nil else { return nil }
                sum += b.value(m)
                return adding ? sum : b.value(m)
            }
            lines = [.init(id: "total", name: UsageText.total, ink: .primary, values: values)]
        } else if byRow {
            lines = p.breakdown(m).map { row in
                let filter = p.rows?.first { $0.id == row.id }.map { UsageFilter(group: p.group, id: $0.id, title: $0.title) }
                let used = row.used(m)
                let values = p.bars.map { b -> Double? in b.tokens != nil && (m != .cost || b.usd != nil) && used.indices.contains(b.id) ? used[b.id] : nil }
                return Series(id: row.id, name: row.title, ink: row.ink, filter: filter, values: values)
            }
            if lines.isEmpty {
                let values: [Double?] = p.bars.map { $0.tokens == nil ? nil : $0.value(m) }
                lines = [.init(id: "total", name: UsageText.total, ink: .primary, values: values)]
            }
        } else {
            lines = p.providers.map { source in
                var sum = 0.0
                let values = p.bars.map { b -> Double? in
                    guard b.tokens != nil, m != .cost || b.usd != nil else { return nil }
                    let part = b.parts.first { $0.provider == source.provider }
                    if part == nil && b.isPart || m == .cost && part?.unpriced == true { return nil }
                    let v = part?.value(m) ?? 0
                    sum += v
                    return adding ? sum : v
                }
                let filter = source.provider.map { UsageFilter(group: .provider, id: $0.rawValue, title: source.name) }
                return Series(id: source.id, name: source.name, ink: source.ink, filter: filter, values: values)
            }
        }
        let peak = stacked || way.isArea ? p.bars.map { $0.value(m) }.max() : lines.compactMap { $0.values.compactMap { $0 }.max() }.max()
        let unit = m == .cost ? 100.0 : 1.0
        let limit = RunningChart.scale(max(1, (peak ?? 0) * unit), height: 80, isCount: true).top / unit
        top = limit
        marks = [0.0, 0.5, 1.0].map { PlotMark(y: $0, text: m.text($0 * limit)) }
        var bases = Array(repeating: 0.0, count: n)
        for j in lines.indices {
            var runs: [[UnitPoint2]] = [], run: [UnitPoint2] = [], floor: [UnitPoint2] = []
            lines[j].heights = lines[j].values
            for i in p.bars.indices {
                guard lines[j].values.indices.contains(i), let v = lines[j].values[i] else {
                    if !run.isEmpty {
                        runs.append(run); run = []
                        if area { lines[j].floors.append(floor); floor = [] }
                    }
                    continue
                }
                if stacked {
                    guard v > 0 else { continue }
                    let half = 0.39 / Double(n), end = bases[i] + v / limit
                    lines[j].boxes.append(.init(x0: x[i] - half, x1: x[i] + half, y0: bases[i], y1: end))
                    bases[i] = end
                } else if area {
                    floor.append(.init(x: x[i], y: bases[i]))
                    bases[i] += v / limit
                    lines[j].heights[i] = bases[i] * limit
                    run.append(.init(x: x[i], y: bases[i]))
                } else { run.append(.init(x: x[i], y: v / limit)) }
            }
            if !run.isEmpty {
                runs.append(run)
                if area { lines[j].floors.append(floor) }
            }
            lines[j].runs = runs
        }
        series = lines
    }

    static func position(_ i: Int, _ n: Int, _ columns: Bool) -> Double {
        guard n > 1 else { return 0.5 }
        return columns ? (Double(i) + 0.5) / Double(n) : Double(i) / Double(n - 1)
    }
    static func index(_ x: Double, _ n: Int, _ columns: Bool) -> Int {
        let i = columns ? Int(x * Double(n)) : Int((x * Double(n - 1)).rounded())
        return max(0, min(n - 1, i))
    }
    func index(_ x: Double) -> Int { Self.index(x, stops.count, columns) }
    /// Line samples touch both ends. A column occupies a full slot, including the two edges.
    var minimumSpan: Double {
        TimeViewport.minimumSpan(count: stops.count, hourly: hourly, centred: columns)
    }

    func ticks(_ p: UsagePicture, in view: TimeViewport = .init()) -> [RunningChart.Tick] {
        var indices = labels
        if view.isZoomed {
            let visible = stops.indices.filter { stops[$0] >= view.start && stops[$0] <= view.end }
            indices = visible.count > 3 ? [visible[0], visible[visible.count / 2], visible[visible.count - 1]] : visible
        }
        return indices.map { i in
            let text = hourly && running ? PanelWords.clock(p.bars[i].to) : p.bars[i].tick
            return .init(x: view.position(stops[i]), text: text)
        }
    }
    func amount(_ line: Series, at bar: UsagePicture.Bar?) -> String? {
        guard let bar else {
            guard measure != .cost || firstGap == nil else { return nil }
            return measure.text(line.values.compactMap { $0 }.reduce(0, +))
        }
        // UsageLine cannot say which row had no price in this slot.
        guard bar.tokens != nil, measure != .cost || !byRow || !bar.cost.isFloor,
              line.values.indices.contains(bar.id), let value = line.values[bar.id] else { return nil }
        return measure.text(value)
    }
    func reading(_ b: UsagePicture.Bar, details: Bool = true) -> String {
        guard b.tokens != nil, measure != .cost || b.usd != nil else { return b.spoken }
        let names = series.compactMap { s -> String? in
            guard details, running || s.filter != nil || s.id != "total", let value = amount(s, at: b) else { return nil }
            return s.name + " " + value
        }
        let title = b.label(hourly: hourly, running: running)
        let total = running ? nil : measure == .cost ? PanelWords.costWords(b.cost) : measure.text(b.value(measure))
        let partial = b.isPart || measure == .cost && b.cost.isFloor || running && b.id >= (firstGap ?? Int.max)
        let price = !running && measure == .tokens && (b.tokens ?? 0) > 0 ? PanelWords.cost(b.cost) : nil
        let heading = PanelWords.join([title, measure.title, total, price, partial ? DashWords.partCounted : nil])
        return PanelWords.join([heading, names.joined(separator: " · ")])
    }
}

extension UsagePicture {
    /// A running line ends at a slot boundary. Keep dates in the middle of each slot.
    func zoomTicks(in view: TimeViewport) -> [RunningChart.Tick] {
        bars.compactMap { bar in
            let x = view.position(UsageTrend.position(bar.id, bars.count, true))
            return (0...1).contains(x) ? .init(x: x, text: bar.tick) : nil
        }
    }
}

struct UsageTrendView: View {
    let store: DashStore, picture: UsagePicture, trend: UsageTrend
    @State private var highlighted: String?
    @State private var viewport = TimeViewport()
    var body: some View {
        let t = trend, p = picture, c = store.usageCursor, gutter = PlotRules.gutter(t.marks)
        let legend = t.byRow && t.series.count > 1      // providers are named beside the graph already
        let legendHeight: CGFloat = t.series.count <= 3 ? 22 : 46
        let track = t.columns ? ReplayTrack(columns: p.bars.count, now: p.ends.count) : ReplayTrack(stops: Array(t.stops.prefix(p.ends.count)))
        let zoom = t.minimumSpan < 1 && !c.replay.isOn ? ChartZoom(viewport: $viewport, minimum: t.minimumSpan, cursor: c) : nil
        let view = zoom?.viewport ?? TimeViewport()
        let releases = store.showsReleases && !p.releases.isEmpty && !c.replay.isOn
        let plotHeight: CGFloat = 206 - (legend ? legendHeight + 8 : 0)
        VStack(spacing: 8) {
            GeometryReader { g in
                let marks = releases ? p.releases : []
                let labels = UsageReleaseLabels(labels: ReleaseLabel.place(marks, stops: t.stops.map(view.position), width: g.size.width)) { i in
                    c.clear()
                    c.pinned = t.stops[i]
                }
                // Keep the plot still as release dates move out of view during a swipe.
                let height = view.isZoomed ? UsageReleaseLabels.height(for: ReleaseLabel.place(marks, stops: t.stops, width: g.size.width)) : labels.height
                VStack(spacing: 0) {
                    labels.frame(height: max(labels.height, height), alignment: .bottom)
                    plot(legend: legend, releases: releases, track: track, gutter: gutter, zoom: zoom)
                }
            }.frame(height: plotHeight)
            GeometryReader { g in
                ForEach(ChartType.fitting(t.ticks(p, in: view), in: g.size.width)) { label in
                    Text(label.text).font(ChartType.small).monospacedDigit().foregroundStyle(PanelLook.quiet).fixedSize().clearsHead(c)
                        .position(x: (label.left + label.right) / 2, y: 8)
                }
            }.frame(height: 17).headRoom().accessibilityHidden(true)
            if legend {
                UsageLegend(store: store, picture: p, trend: t, highlighted: $highlighted)
                    .frame(height: legendHeight)
            }
            UsageFoot(store: store, picture: p, trend: t, details: !legend, zoom: zoom)
        }.padding(.leading, gutter).padding(.top, 6)
        .onChange(of: p.bars.first?.from) { viewport = TimeViewport() }
        .onChange(of: t.minimumSpan) { viewport = TimeViewport() }
        .onChange(of: c.pinned) { _, x in
            if let x { viewport.reveal(x) }
        }
    }

    private func plot(legend: Bool, releases: Bool, track: ReplayTrack?, gutter: CGFloat, zoom: ChartZoom?) -> some View {
        let view = zoom?.viewport ?? TimeViewport()
        let t = trend, p = picture, c = store.usageCursor
        return ZStack {
            PlotRules(marks: t.marks, gutter: gutter)
            Stripes(boxes: view.visible(t.missing), step: 7).stroke(ChartInk.hatch.opacity(0.4), lineWidth: 1)
            ReplayPlot(cursor: c, way: t.columns ? .rise(p.bars.count) : .sweep, heads: {
                t.columns ? [] : t.series.map { ReplayHead(runs: $0.runs, colour: $0.ink, stays: false) }
            }) {
                ZStack {
                    ForEach(t.series) { line in
                        if t.columns {
                            Boxes(boxes: view.visible(line.boxes)).fill(line.ink)
                                .opacity(!legend || highlighted == nil || highlighted == line.id ? 1 : 0.17)
                        } else {
                            ForEach(line.runs.indices, id: \.self) { i in
                                let run = line.runs[i]
                                if run.count == 1 { view.plot(Runs(runs: [run])).stroke(line.ink, lineWidth: 2.5) }
                                else if t.area {
                                    view.plot(UsageBand(upper: run, lower: line.floors[i])).fill(line.ink.opacity(0.54))
                                    view.plot(UsageBand(upper: run, lower: [])).stroke(line.ink, lineWidth: 1.8)
                                } else {
                                    view.plot(SmoothLine(run, isArea: true)).fill(line.ink.opacity(0.11))
                                    view.plot(SmoothLine(run)).stroke(line.ink, style: .init(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                                }
                            }
                            .opacity(!legend || highlighted == nil || highlighted == line.id ? 1 : 0.17)
                        }
                    }
                }.clipped().transaction { $0.animation = nil }
            }
            UsagePointer(cursor: c, picture: p, trend: t, details: !legend, showReleases: store.showsReleases, viewport: view)
        }
        .modifier(ChartInput(cursor: c, stops: t.stops, marks: [], question: p.isHourly ? DashWords.byHour : DashWords.byDay,
                             finding: PanelWords.join([t.measure.title, p.figures[t.measure], p.dates]),
                             say: { x in
                                 let i = t.index(x)
                                 let names = releases ? p.releases.first { $0.index == i }?.label : nil
                                 return PanelWords.join([t.reading(p.bars[i]), names])
                             }, sayRange: nil, track: track, zoom: zoom))
    }
}

/// Read the column from the top down. Keep the buttons in place as the pointer moves.
private struct UsageLegend: View {
    let store: DashStore, picture: UsagePicture, trend: UsageTrend
    @Binding var highlighted: String?
    var body: some View {
        let bar = store.usageCursor.at.map { picture.bars[trend.index($0)] }
        let n = trend.series.count
        let columns = n == 4 ? 2 : min(3, n)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .leading), count: columns), spacing: 3) {
            ForEach(trend.series.reversed()) { line in
                let value = trend.amount(line, at: bar) ?? "–"
                let label = HStack(spacing: 5) {
                    Circle().fill(line.ink).frame(width: 7, height: 7)
                    Text(line.name).lineLimit(1).help(line.name)
                    Spacer(minLength: 0)
                    Text(value).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize()
                }.font(ChartType.small).frame(maxWidth: .infinity, minHeight: 20).contentShape(.rect)
                Group {
                    if let filter = line.filter, !picture.isOld {
                        Button { store.only(filter) } label: { label }.buttonStyle(.plain).accessibilityHint(DashWords.filterHelp)
                    } else { label.accessibilityElement(children: .combine) }
                }
                .accessibilityLabel(PanelWords.join([bar?.title, line.name, value]))
                .opacity(highlighted == nil || highlighted == line.id ? 1 : 0.5)
                .onHover { over in
                    if over { highlighted = line.id } else if highlighted == line.id { highlighted = nil }
                }
            }
        }
        .onChange(of: trend.series.map(\.id)) { highlighted = nil }
        .onDisappear { highlighted = nil }
    }
}

private struct UsagePointer: View {
    let cursor: ChartCursor, picture: UsagePicture, trend: UsageTrend, details: Bool, showReleases: Bool, viewport: TimeViewport
    var body: some View {
        if let x = cursor.pointed {
            let i = trend.index(x), at = viewport.position(trend.stops[i])
            GeometryReader { g in
                if (0...1).contains(at) {
                    Rules(up: [at]).stroke(.secondary, lineWidth: 1)
                }
                if !trend.columns, (0...1).contains(at) {
                    let rings = EndDot.rings(trend.series.map { $0.heights[i].map { (1 - $0 / trend.top) * g.size.height } })
                    ForEach(EndDot.order(rings).map { (k: $0, line: trend.series[$0]) }, id: \.line.id) { k, line in
                        if let v = line.heights[i] {
                            EndDot(colour: line.ink, ring: rings[k])
                                .position(x: at * g.size.width, y: (1 - v / trend.top) * g.size.height)
                        }
                    }
                }
                let release = showReleases ? picture.releases.first { $0.index == i }?.label : nil
                Text(PanelWords.join([trend.reading(picture.bars[i], details: details), release])).font(ChartType.small).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true).padding(9).frame(width: min(210, g.size.width * 0.45), alignment: .leading)
                    .background(.regularMaterial, in: .rect(cornerRadius: 8))
                    .frame(maxWidth: .infinity, alignment: at < 0.5 ? .trailing : .leading)
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct UsageFoot: View {
    let store: DashStore, picture: UsagePicture, trend: UsageTrend, details: Bool, zoom: ChartZoom?
    var body: some View {
        let c = store.usageCursor
        HStack {
            if let x = c.replay.at { Text(trend.reading(picture.bars[trend.index(x)], details: details)).monospacedDigit() }
            else {
                UsageReleaseButton(store: store, marks: picture.releases, stops: trend.stops)
                if !trend.missing.isEmpty {
                    Stripes(boxes: [.init(x0: 0, x1: 1)]).stroke(ChartInk.hatch, lineWidth: 1).frame(width: 15, height: 12)
                    Text(DashWords.partCounted)
                }
                Spacer(minLength: 0)
                if let zoom { ChartZoomButtons(zoom: zoom) }
                if let x = c.pinned, !picture.isHourly {
                    let b = picture.bars[trend.index(x)]
                    if b.tokens != nil { Button(DashWords.showDay) { store.only(b) }.controlSize(.small) }
                }
            }
        }.font(ChartType.small).foregroundStyle(PanelLook.quiet).frame(minHeight: 20)
    }
}

/// For every interval the two edges use the same easing. A non-negative series
/// cannot cross the line below it, even when a tiny share falls to zero.
struct UsageBand: Shape {
    let upper: [UnitPoint2], lower: [UnitPoint2]
    func path(in rect: CGRect) -> Path {
        var path = Path()
        func point(_ p: UnitPoint2) -> CGPoint {
            CGPoint(x: rect.minX + p.x * rect.width, y: rect.maxY - p.y * rect.height)
        }
        func edge(_ a: UnitPoint2, _ b: UnitPoint2) {
            let start = point(a), end = point(b), dx = (end.x - start.x) / 3
            path.addCurve(to: end,
                          control1: CGPoint(x: start.x + dx, y: start.y),
                          control2: CGPoint(x: end.x - dx, y: end.y))
        }
        guard let first = upper.first else { return path }
        path.move(to: point(first))
        for (a, b) in zip(upper, upper.dropFirst()) { edge(a, b) }
        if let last = lower.last {
            path.addLine(to: point(last))
            for (a, b) in zip(lower.reversed(), lower.reversed().dropFirst()) { edge(a, b) }
            path.closeSubpath()
        }
        return path
    }
}
