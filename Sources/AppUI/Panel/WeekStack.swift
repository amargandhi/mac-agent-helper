import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Seven elapsed days on the same axis for every account. Quotas have different
/// denominators. Plot percentages on one scale without adding them together.
struct WeekTrace {
    static let span: TimeInterval = 7 * 86400
    struct Run { let past: Bool; var points: [CGPoint] }
    var runs: [Run] = []
    let marker: Double?

    static func reset(for window: LimitWindow, account: AccountUsage, now: Date) -> LimitReset? {
        guard window.isWeek, let r = account.paces?.first(where: { $0.windowID == window.id })?.reset,
              r.window == window.id, r.account == account.id, r.readBefore < r.observedAt,
              (0...span).contains(now.timeIntervalSince(r.observedAt)) else { return nil }
        return r
    }

    /// The helper normally sends chronological data. Keep those arrays intact, but accept
    /// older replies and fixtures that are out of order, including overlapping gaps.
    private static func ordered<T>(_ values: [T], by date: (T) -> Date) -> [T] {
        for i in values.indices.dropFirst() where date(values[i]) < date(values[i - 1]) {
            return values.sorted { date($0) < date($1) }
        }
        return values
    }

    init(series: Series?, bar: PanelPicture.Graph.Bar, now: Date, left: Bool) {
        let start = now.addingTimeInterval(-Self.span)
        func x(_ date: Date) -> Double { date.timeIntervalSince(start) / Self.span }
        let reset = bar.weeklyReset.flatMap { (start...now).contains($0.observedAt) ? $0 : nil }
        marker = reset.map { x($0.observedAt) }
        let points = Self.ordered(series?.points ?? [], by: { $0.at })
        let gaps = Self.ordered(series?.gaps ?? [], by: { $0.from })
        // Merge at most three replacements without copying and sorting the full history.
        let latest = bar.lastPoint.flatMap { $0.at <= now ? $0 : nil }
        var extra: [SeriesPoint] = []
        if let r = reset {
            if latest?.at != r.readBefore { extra.append(.init(at: r.readBefore, value: r.usedBefore)) }
            if latest?.at != r.observedAt { extra.append(.init(at: r.observedAt, value: r.used)) }
        }
        if let latest { extra.append(latest) }
        extra.sort { $0.at < $1.at }

        let boundary = reset?.observedAt ?? bar.periodStart
        var previous: SeriesPoint?, gap = 0, next = 0
        func append(_ p: SeriesPoint) {
            guard (start...now).contains(p.at) else { return }
            guard let value = p.value, (0...100).contains(value) else { previous = nil; return }
            let past = boundary.map { p.at < $0 } ?? false
            var split = runs.last?.past != past
            if let last = previous {
                // Once a gap ends before this segment, it cannot break any later segment.
                while gap < gaps.count && gaps[gap].to <= last.at { gap += 1 }
                split = split || (gap < gaps.count && gaps[gap].from < p.at) || value < (last.value ?? 0)
            } else { split = true }
            if split { runs.append(Run(past: past, points: [])) }
            runs[runs.count - 1].points.append(CGPoint(x: x(p.at), y: left ? 1 - value / 100 : value / 100))
            previous = p
        }
        for p in points {
            while next < extra.count && extra[next].at <= p.at { append(extra[next]); next += 1 }
            if let r = reset, p.at >= r.readBefore, p.at <= r.observedAt { continue }
            if p.at != latest?.at { append(p) }
        }
        for p in extra.dropFirst(next) { append(p) }
    }
}

struct WeekResetLabel: View {
    let reset: LimitReset
    static func words(_ r: LimitReset) -> String {
        let label = r.isEarly ? say("Panel.graph.seenEarly") : say("Panel.graph.seenReset")
        return PanelWords.join([label, Figures.when(r.observedAt, now: .now)])
    }
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.counterclockwise").accessibilityHidden(true)
            Text(Self.words(reset)).monospacedDigit().fixedSize(horizontal: false, vertical: true)
        }.font(ChartType.axis).foregroundStyle(PanelLook.quiet)
    }
}

struct WeekStack: View, Equatable {
    let store: PanelStore, bars: [PanelPicture.Graph.Bar], slot: Int
    /// By Mac the days are named once, under the last of them.
    let hasAxis: Bool
    private let left: Bool, minute: Int

    init(store: PanelStore, bars: [PanelPicture.Graph.Bar], slot: Int, hasAxis: Bool = true, now: Date = .now) {
        self.store = store; self.bars = bars; self.slot = slot; self.hasAxis = hasAxis
        left = store.framePart.layout.left
        minute = Int(now.timeIntervalSince1970 / 60)
    }

    // The pointer changes the graph heading, not the lines. The panel's minute still
    // moves the axis, and changes to observed history invalidate the body directly.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.store === b.store && a.slot == b.slot && a.hasAxis == b.hasAxis && a.left == b.left && a.minute == b.minute && a.bars == b.bars
    }

    var body: some View {
        let now = Date()
        let lines = bars.map { bar in
            WeekLine(trace: WeekTrace(series: bar.seriesName.flatMap { store.weeklySamples($0) },
                                      bar: bar, now: now, left: left),
                     ink: bar.hue.solid.opacity(bar.isOld ? 0.55 : 1))
        }
        VStack(alignment: .leading, spacing: 5) {
            // The account list below owns the details. Keep one compact key and
            // one shared plot even when an account is signed in on several Macs.
            WeekLegendFlow(spacing: 10, line: 3) {
                ForEach(bars) { bar in
                    let reset = bar.weeklyReset.map(WeekResetLabel.words)
                    HStack(spacing: 4) {
                        Circle().fill(bar.hue.solid).frame(width: 7, height: 7)
                        Text(bar.name).truncationMode(.middle)
                        Text(bar.figure.isEmpty ? "–" : bar.figure).monospacedDigit().fixedSize()
                    }.lineLimit(1).font(ChartType.small)
                    .opacity(bar.isOld ? 0.6 : 1)
                    .modifier(GraphPoint(store: store, bar: bar, slot: slot))
                    .accessibilityValue(reset ?? "")
                    .help(PanelWords.join([bar.spoken, reset]))
                }
            }
            HStack(spacing: 6) {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(Figures.percent(1)); Spacer(); Text(Figures.percent(0.5)); Spacer(); Text(Figures.percent(0))
                }.monospacedDigit().fixedSize(horizontal: true, vertical: false)
                WeekPlot(lines: lines).padding(.vertical, 6)
            }
            .frame(height: 82).contentShape(.rect)
            .onTapGesture { store.activate(.plot(slot)) }
            .accessibilityHidden(true)
            if hasAxis {
                HStack(spacing: 4) {
                    Text(say("Panel.graph.sevenDays")).lineLimit(1).fixedSize()
                    Spacer(minLength: 4)
                    if lines.contains(where: { $0.trace.runs.contains(where: \.past) }) {
                        Text(say("Panel.graph.beforeReset")).lineLimit(1).minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 4)
                    Text(say("Panel.graph.now")).lineLimit(1).fixedSize()
                }
            }
            if let bar = bars.first(where: { $0.weeklyReset?.isEarly == true }), let reset = bar.weeklyReset {
                HStack(spacing: 4) {
                    Circle().fill(bar.hue.solid).frame(width: 7, height: 7)
                    Text(bar.name).lineLimit(1).truncationMode(.middle)
                    WeekResetLabel(reset: reset).layoutPriority(1)
                }
            }
        }.font(ChartType.axis).foregroundStyle(PanelLook.quiet).padding(.vertical, 4)
    }
}

/// Flows legend items naturally across rows while clamping any overlong name to the available width.
struct WeekLegendFlow: Layout {
    var spacing: CGFloat = 10, line: CGFloat = 3
    private func rows(_ w: CGFloat, _ s: Subviews) -> [[(Int, CGSize)]] {
        let cap = w.isFinite ? max(1, w) : .infinity
        var out: [[(Int, CGSize)]] = [[]], x: CGFloat = 0
        for i in s.indices {
            let measured = s[i].sizeThatFits(.init(width: cap.isFinite ? cap : nil, height: nil))
            let z = CGSize(width: min(cap, measured.width), height: measured.height)
            if x > 0, x + z.width > cap { out.append([]); x = 0 }
            out[out.count - 1].append((i, z))
            x += z.width + spacing
        }
        return out
    }
    func sizeThatFits(proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let finite = p.width.flatMap { $0.isFinite ? $0 : nil }
        let r = rows(finite ?? .infinity, subviews)
        let width = finite ?? r.map { $0.reduce(-spacing) { $0 + $1.1.width + spacing } }.max() ?? 0
        let height = r.reduce(-line) { $0 + ($1.map(\.1.height).max() ?? 0) + line }
        return .init(width: max(0, width), height: max(0, height))
    }
    func placeSubviews(in b: CGRect, proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = b.minY
        for r in rows(b.width, subviews) {
            var x = b.minX
            let h = r.map(\.1.height).max() ?? 0
            for (i, z) in r {
                subviews[i].place(at: .init(x: x, y: y + (h - z.height) / 2), proposal: .init(z))
                x += z.width + spacing
            }
            y += h + line
        }
    }
}

private struct WeekLine {
    let trace: WeekTrace, ink: Color
}

private struct WeekPlot: View {
    let lines: [WeekLine]
    var body: some View {
        Canvas { context, size in
            let w = max(0, size.width - 6), h = max(0, size.height - 2)
            func at(_ p: CGPoint) -> CGPoint { CGPoint(x: 3 + w * p.x, y: 1 + h * (1 - p.y)) }
            var grid = Path()
            for y in [0.0, 0.5, 1.0] {
                grid.move(to: at(CGPoint(x: 0, y: y))); grid.addLine(to: at(CGPoint(x: 1, y: y)))
            }
            context.stroke(grid, with: .color(.primary.opacity(0.14)), lineWidth: 0.7)
            for line in lines {
                if let mark = line.trace.marker {
                    var reset = Path()
                    reset.move(to: at(CGPoint(x: mark, y: 0))); reset.addLine(to: at(CGPoint(x: mark, y: 1)))
                    context.stroke(reset, with: .color(line.ink.opacity(0.35)), lineWidth: 1)
                }
                for run in line.trace.runs {
                    guard let last = run.points.last else { continue }
                    let colour = run.past ? line.ink.opacity(0.62) : line.ink
                    var path = Path()
                    path.addLines(run.points.map(at))
                    context.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round, dash: run.past ? [3, 3] : []))
                    let q = at(last), radius: CGFloat = run.past ? 1.5 : 2.5
                    context.fill(Path(ellipseIn: CGRect(x: q.x - radius, y: q.y - radius, width: radius * 2, height: radius * 2)), with: .color(colour))
                }
            }
        }
    }
}
