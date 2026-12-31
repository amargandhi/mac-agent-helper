import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// The native scroll view, the dots, VoiceOver and the panel's own key handler all use the same position.
@MainActor @Observable final class WeekPager {
    var page: Int?
    var count = 0 {
        didSet { if let page, page >= count { self.page = max(0, count - 1) } }
    }
    func go(_ i: Int) {
        guard (0..<count).contains(i), i != page else { return }
        Motion.run(Motion.flip, still: nil) { page = i }
    }
    func step(_ delta: Int) { go((page ?? 0) + delta) }
}

/// Lock the direction at the start. A small wobble, a diagonal pull or a reversal
/// back to the starting point never turns a page, even at high speed.
struct WeekDrag {
    private let horizontal: Bool
    private(set) var offset: CGFloat = 0
    init(_ start: CGSize) { horizontal = abs(start.width) > 1.5 * abs(start.height) }

    func step(_ travel: CGSize, width: CGFloat) -> Int {
        guard horizontal, width > 0, abs(travel.width) > 1.5 * abs(travel.height),
              abs(travel.width) >= max(36, width * 0.18) else { return 0 }
        return travel.width < 0 ? 1 : -1
    }

    mutating func move(_ x: CGFloat, width: CGFloat, page: Int, count: Int) {
        guard horizontal else { return }
        let edge = x > 0 ? page == 0 : page == count - 1
        offset = edge ? x / (4 + abs(x) / 24) : min(width, max(-width, x))
    }
}

/// Move the row as a whole without laying out every account's plot on each mouse event.
/// GestureState returns it to rest even if macOS cancels the drag.
private struct GrabWeek: ViewModifier {
    let pager: WeekPager, width: CGFloat
    @GestureState private var active = false
    @State private var drag: WeekDrag?
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View {
        content
            .offset(x: active ? drag?.offset ?? 0 : 0)
            .animation(still || active ? nil : Motion.flip, value: active)
            .contentShape(.rect)
            .highPriorityGesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .updating($active) { _, active, _ in active = true }
                .onChanged { value in
                    if drag == nil { drag = WeekDrag(value.translation) }
                    drag?.move(value.translation.width, width: width, page: pager.page ?? 0, count: pager.count)
                }
                .onEnded { value in
                    if let drag { pager.step(drag.step(value.translation, width: width)) }
                    drag = nil
                }, isEnabled: pager.count > 1)
            .onChange(of: active) { if !active { drag = nil } }
    }
}

/// The week, a page at a time: every account as a ring, then every line lined up by its own reset, then each account alone, the soonest reset first.
/// One page is seen at once; the dots under it say how many there are. Each opening of the panel starts on the first page again.
struct WeekPages: View {
    let store: PanelStore, bars: [PanelPicture.Graph.Bar], slot: Int
    /// The lines first instead of the rings: what the switch of the week chose.
    var opensOnLines = false
    private var pager: WeekPager { store.weekPagers[slot] }
    /// As wide as the row of pages, so each page is the whole of it.
    @State private var wide: CGFloat = 0

    enum Page: Hashable { case rings(Int), together, one(String) }
    /// The soonest reset first; a limit with no reset known after them, as the list has them.
    static func byReset(_ bars: [PanelPicture.Graph.Bar]) -> [PanelPicture.Graph.Bar] {
        bars.enumerated().sorted { a, b in
            switch (a.element.resetsAt, b.element.resetsAt) {
            case let (x?, y?) where x != y: x < y
            case (_?, nil): true
            case (nil, _?): false
            default: a.offset < b.offset
            }
        }.map(\.element)
    }
    private var order: [PanelPicture.Graph.Bar] { Self.byReset(bars) }
    private var ringPages: Int { max(1, (order.count + 7) / 8) }
    private var pages: [Page] {
        let lined = order.filter { $0.resetsAt != nil }
        return (0..<ringPages).map(Page.rings) + (lined.isEmpty ? [] : [.together] + lined.map { .one($0.id) })
    }
    private var first: Int { opensOnLines ? min(ringPages, pages.count - 1) : 0 }

    var body: some View {
        @Bindable var position = pager
        let all = pages, now = Date(), left = store.framePart.layout.left
        VStack(spacing: 6) {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(all.indices, id: \.self) { i in
                        content(all[i], now: now, left: left)
                            .padding(.horizontal, PanelLook.pad)
                            .frame(width: max(0, wide), alignment: .topLeading)
                            .accessibilityHidden(i != (pager.page ?? first))
                            .id(i)
                    }
                }
                .scrollTargetLayout()
                .modifier(GrabWeek(pager: pager, width: wide))
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { wide = $0 }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $position.page, anchor: .center)
            .scrollIndicators(.never)
            if all.count > 1 { dots(all) }
        }
        .onAppear { pager.count = all.count; pager.page = first }
        .onChange(of: all.count) { pager.count = all.count }
        .onChange(of: store.openings) { var t = Transaction(); t.disablesAnimations = true; withTransaction(t) { pager.page = first } }
        .onChange(of: opensOnLines) { pager.go(first) }
    }

    @ViewBuilder private func content(_ p: Page, now: Date, left: Bool) -> some View {
        switch p {
        case .rings(let i):
            LimitRings(store: store, bars: Array(order.dropFirst(i * 8).prefix(8)), slot: slot).padding(.vertical, 3)
        case .together:
            WeekTogether(store: store, bars: order.filter { $0.resetsAt != nil }, slot: slot, now: now, left: left)
        case .one(let id):
            if let b = order.first(where: { $0.id == id }) { WeekOne(store: store, bar: b, slot: slot, now: now, left: left) }
        }
    }

    private func name(_ p: Page) -> String {
        switch p {
        case .rings: GraphWords.style(.rings)
        case .together: say("Panel.graph.weekLines")
        case .one(let id): order.first { $0.id == id }?.name ?? ""
        }
    }

    /// One for each page, the one in view full. A click goes to it, for a mouse with no way to swipe.
    private func dots(_ all: [Page]) -> some View {
        let at = min(pager.page ?? first, all.count - 1)
        return HStack(spacing: 7) {
            ForEach(all.indices, id: \.self) { i in
                Button { pager.go(i) } label: {
                    Circle().fill(.primary.opacity(i == at ? 0.8 : 0.3)).frame(width: 6, height: 6).padding(3).contentShape(.rect)
                }
                .buttonStyle(.plain).help(name(all[i])).accessibilityLabel(name(all[i])).accessibilityAddTraits(i == at ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity).help(say("Panel.graph.swipeHint"))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(GraphWords.kind(.week))
        .accessibilityValue(name(all[at]))
        .accessibilityHint(say("Panel.graph.swipeHint"))
        .accessibilityAdjustableAction { pager.step($0 == .increment ? 1 : -1) }
    }
}

/// One account's line over its own week, from its last reset to its next: 0 is where it began, 1 where it starts again.
struct OwnWeek: Equatable {
    var runs: [[CGPoint]] = []
    /// Where now is along the week. Nil when the reset is not known.
    var now: Double?
    var start: Date?, end: Date?

    init(series: Series?, bar: PanelPicture.Graph.Bar, now: Date, left: Bool) {
        guard let end = bar.resetsAt else { return }
        let start = bar.periodStart.flatMap { $0 < end ? $0 : nil } ?? end.addingTimeInterval(-WeekTrace.span)
        let span = end.timeIntervalSince(start)
        guard span > 0 else { return }
        self.start = start; self.end = end
        func x(_ d: Date) -> Double { min(1, max(0, d.timeIntervalSince(start) / span)) }
        self.now = x(now)
        var points = (series?.points ?? []).filter { $0.at >= start && $0.at <= now }
        if let l = bar.lastPoint, l.at >= start, l.at <= now, !points.contains(where: { $0.at == l.at }) { points.append(l) }
        points.sort { $0.at < $1.at }
        let gaps = series?.gaps ?? []
        var previous: SeriesPoint?
        for p in points {
            // Unknown is no line, never a fall to nothing.
            guard let v = p.value, (0...100).contains(v) else { previous = nil; continue }
            let broken = previous.map { last in gaps.contains { $0.from < p.at && $0.to > last.at } } ?? true
            if broken { runs.append([]) }
            runs[runs.count - 1].append(CGPoint(x: x(p.at), y: left ? 1 - v / 100 : v / 100))
            previous = p
        }
    }
}

/// The plot both kinds of line page share: the grid, the pace that would use it all, then the lines.
private struct OwnWeekPlot: View {
    struct Line { let week: OwnWeek, ink: Color, fills: Bool }
    let lines: [Line], left: Bool, showsNow: Bool
    var body: some View {
        Canvas { context, size in
            let w = max(0, size.width - 6), h = max(0, size.height - 2)
            func at(_ p: CGPoint) -> CGPoint { CGPoint(x: 3 + w * p.x, y: 1 + h * (1 - p.y)) }
            var grid = Path()
            for y in [0.0, 0.5, 1.0] { grid.move(to: at(.init(x: 0, y: y))); grid.addLine(to: at(.init(x: 1, y: y))) }
            context.stroke(grid, with: .color(.primary.opacity(0.12)), lineWidth: 0.7)
            var even = Path()
            even.move(to: at(.init(x: 0, y: left ? 1 : 0))); even.addLine(to: at(.init(x: 1, y: left ? 0 : 1)))
            context.stroke(even, with: .color(.primary.opacity(0.28)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            if showsNow, let n = lines.first?.week.now {
                var mark = Path(); mark.move(to: at(.init(x: n, y: 0))); mark.addLine(to: at(.init(x: n, y: 1)))
                context.stroke(mark, with: .color(.primary.opacity(0.22)), lineWidth: 1)
            }
            for line in lines {
                for run in line.week.runs {
                    guard let firstPoint = run.first, let last = run.last else { continue }
                    if line.fills {
                        var area = Path(); area.move(to: at(.init(x: firstPoint.x, y: left ? 1 : 0))); area.addLines(run.map(at)); area.addLine(to: at(.init(x: last.x, y: left ? 1 : 0))); area.closeSubpath()
                        context.fill(area, with: .color(line.ink.opacity(0.16)))
                    }
                    var path = Path(); path.addLines(run.map(at))
                    context.stroke(path, with: .color(line.ink), style: StrokeStyle(lineWidth: line.fills ? 2 : 1.65, lineCap: .round, lineJoin: .round))
                    let q = at(last), r: CGFloat = 2.5
                    context.fill(Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r, width: r * 2, height: r * 2)), with: .color(line.ink))
                }
            }
        }
    }
}

/// The figures up the side, the same on every page so the plots stand at one height.
private struct PercentSide: View {
    var body: some View {
        VStack(alignment: .trailing, spacing: 0) { Text(Figures.percent(1)); Spacer(); Text(Figures.percent(0.5)); Spacer(); Text(Figures.percent(0)) }
            .monospacedDigit().fixedSize(horizontal: true, vertical: false)
    }
}

/// Every account's line, each from its own reset, so weeks that began on different days compare.
private struct WeekTogether: View {
    let store: PanelStore, bars: [PanelPicture.Graph.Bar], slot: Int, now: Date, left: Bool
    var body: some View {
        let lines = bars.map { b in OwnWeekPlot.Line(week: OwnWeek(series: b.seriesName.flatMap { store.weeklySamples($0) }, bar: b, now: now, left: left), ink: b.hue.solid.opacity(b.isOld ? 0.55 : 1), fills: false) }
        VStack(alignment: .leading, spacing: 5) {
            Text(say("Panel.graph.byReset")).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1)
            WeekLegendFlow(spacing: 10, line: 3) {
                ForEach(bars) { bar in
                    HStack(spacing: 4) {
                        Circle().fill(bar.hue.solid).frame(width: 7, height: 7)
                        Text(bar.name).truncationMode(.middle)
                        Text(bar.figure.isEmpty ? "–" : bar.figure).monospacedDigit().fixedSize()
                    }
                    .lineLimit(1).font(ChartType.small).foregroundStyle(.primary).opacity(bar.isOld ? 0.6 : 1)
                    .modifier(GraphPoint(store: store, bar: bar, slot: slot)).help(bar.spoken)
                }
            }
            HStack(spacing: 6) { PercentSide(); OwnWeekPlot(lines: lines, left: left, showsNow: false).padding(.vertical, 6) }
                .frame(height: 82).contentShape(.rect).onTapGesture { store.activate(.plot(slot)) }.accessibilityHidden(true)
            HStack(spacing: 4) {
                Text(say("Panel.graph.weekStarts")).lineLimit(1).fixedSize()
                Spacer(minLength: 4)
                Text(say("Panel.graph.weekResets")).lineLimit(1).fixedSize()
            }
        }
        .font(ChartType.axis).foregroundStyle(PanelLook.quiet).padding(.vertical, 4)
    }
}

/// One account from its last reset to its next, shaded up to what it has used, with the pace that would use it all.
private struct WeekOne: View {
    let store: PanelStore, bar: PanelPicture.Graph.Bar, slot: Int, now: Date, left: Bool
    var body: some View {
        let week = OwnWeek(series: bar.seriesName.flatMap { store.weeklySamples($0) }, bar: bar, now: now, left: left)
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                ProviderIcon(provider: bar.provider, size: 12).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                Text(bar.name).font(ChartType.small.weight(.semibold)).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                if let p = bar.product { Text(p).font(ChartType.small).lineLimit(1) }
                Spacer(minLength: 4)
                Text(bar.figure.isEmpty ? "–" : bar.figure).font(ChartType.small.weight(.semibold)).foregroundStyle(.primary).monospacedDigit().fixedSize()
            }
            .opacity(bar.isOld ? 0.6 : 1)
            HStack(spacing: 6) { PercentSide(); OwnWeekPlot(lines: [.init(week: week, ink: bar.hue.solid.opacity(bar.isOld ? 0.55 : 1), fills: true)], left: left, showsNow: true).padding(.vertical, 6) }
                .frame(height: 82).contentShape(.rect).onTapGesture { store.showGraph(at: slot, account: bar) }
            HStack(spacing: 4) {
                if let s = week.start { Text(Figures.when(s, now: now)).lineLimit(1).fixedSize() }
                Spacer(minLength: 4)
                Text(say("Panel.evenPace")).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                if let e = week.end { Text(Figures.when(e, now: now)).lineLimit(1).fixedSize() }
            }
            .monospacedDigit()
        }
        .font(ChartType.axis).foregroundStyle(PanelLook.quiet).padding(.vertical, 4)
        .accessibilityElement(children: .ignore).accessibilityLabel(PanelWords.join([bar.spoken, say("Panel.evenPace")])).accessibilityAddTraits(.isButton)
        .accessibilityAction { store.showGraph(at: slot, account: bar) }
    }
}
