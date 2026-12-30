import AppKit
import SwiftUI
import HelperCore
import struct SwiftUI.Text

enum ActivityInk {
    static let base = (light: Lab(0x005FA8), dark: Lab(0x71BAFF))
    static let empty = (light: Lab(0xDFE4EB), dark: Lab(0x38404B))

    /// Equal steps in OKLab lightness. Leave room at both ends even for a picked white or black.
    static func steps(_ colour: Lab, dark: Bool) -> [Lab] {
        let first = dark ? 0.48 : 0.79
        let last = dark ? min(0.88, max(0.80, colour.l)) : min(0.49, max(0.40, colour.l))
        return (0..<4).map { i in colour.lighter(first + Double(i) * (last - first) / 3 - colour.l) }
    }

    @MainActor private static var made: [[Double]: [Color]] = [:]
    @MainActor static func colours(_ hue: Hue?) -> [Color] {
        let (light, dark) = hue.map(Colours.both) ?? base
        let key = [light.l, light.a, light.b, dark.l, dark.a, dark.b]
        if let kept = made[key] { return kept }
        let ramp = zip(steps(light, dark: false), steps(dark, dark: true)).map { pair in
            let l = pair.0.ns, d = pair.1.ns
            return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l })
        }
        if made.count >= 500 { made = [:] }
        made[key] = ramp; return ramp
    }
}

struct ActivityYearPicture: Equatable {
    let year: UsageYear, measure: UsageYear.Measure, grid: ActivityGrid, colours: [Color]
    let figure: String, facts: [String]
    let context: UsageYear?
    let selection: Range<Int>

    // An index on the grid may refer to a partial day in the report. Never replace
    // that day's reading or drill-down interval with the surrounding year's values.
    private func source(_ n: Int) -> (UsageYear, Int) {
        if let context, !selection.contains(n) { return (context, n) }
        return (year, n - selection.lowerBound)
    }
    func displayedDay(_ n: Int) -> Range<Date>? {
        let (source, index) = source(n)
        return source.displayedDay(index)
    }
    struct Month: Equatable, Identifiable { let id: Int, name: String, value: String }
    let months: [Month]

    @MainActor init(_ year: UsageYear, _ measure: UsageYear.Measure, hue: Hue? = nil, context: UsageYear? = nil) {
        self.year = year; self.measure = measure; colours = ActivityInk.colours(hue)
        let calendar = year.calendar
        if let context, context.zone == year.zone, context.from <= year.from,
           let start = calendar.dateComponents([.day], from: context.start(of: 0), to: year.start(of: 0)).day,
           start >= 0, start + year.length <= context.length, context.length > year.length {
            self.context = context
            selection = start..<(start + year.length)
            grid = ActivityGrid(context)
        } else {
            self.context = nil
            selection = 0..<year.length
            grid = ActivityGrid(year)
        }
        let f = year[measure], tokens = year.tokens.total.flatMap { Int(exactly: $0) }
        figure = Self.amount(measure, tokens: tokens, usd: year.cost.total, floor: year.cost.isFloor, chats: year.distinctChats, short: true)
        var words = [Self.amount(measure, tokens: tokens, usd: year.cost.total, floor: year.cost.isFloor, chats: year.distinctChats),
                     say("Activity.active", year.active)]
        if let run = year.current { words.append(say("Activity.current", run.days)) }
        if let run = year.longest { words.append(say("Activity.longest", run.days)) }
        if let n = f.busiest { words.append(say("Activity.busiest", Self.date(year, n, weekday: false))) }
        facts = words
        var style = Figures.date.month(.wide).year(); style.timeZone = year.calendar.timeZone
        months = year.months.map { m in
            if let why = m.why { return Month(id: m.from, name: m.start.formatted(style), value: Self.reason(why)) }
            let total = Self.amount(measure, tokens: m.tokens, usd: m.usd, floor: m.isFloor, chats: m.chats)
            return Month(id: m.from, name: m.start.formatted(style), value: PanelWords.join([total, say("Activity.active", m.active)]))
        }
    }

    @MainActor init(_ year: UsageYear, _ measure: UsageYear.Measure, ask: UsageYear.Ask, accounts: [AccountUsage], context: UsageYear? = nil) {
        let account = ask.account.flatMap { ChartColours.hues(accounts, own: Colours.accounts)[$0] }
        self.init(year, measure, hue: account ?? ask.provider.map { Hue.of($0) }, context: context)
    }

    private static func amount(_ measure: UsageYear.Measure, tokens: Int?, usd: Double?, floor: Bool?, chats: Int, short: Bool = false) -> String {
        switch measure {
        case .tokens:
            guard let tokens else { return PanelWords.usageUnknown }
            return short ? Figures.tokens(tokens) : PanelWords.tokens(tokens)
        case .chats: return DashWords.chats(chats)
        case .cost:
            guard let usd else { return say("Panel.cost.unknown") }
            return ChatWords.estimate(usd, partial: floor == true)
        }
    }
    private static func date(_ year: UsageYear, _ n: Int, weekday: Bool) -> String {
        var style = Figures.date.day().month(.abbreviated); style.timeZone = year.calendar.timeZone
        return year.start(of: n).formatted(weekday ? style.weekday(.abbreviated) : style)
    }
    func title(_ n: Int) -> String {
        let (year, index) = source(n)
        return Self.date(year, index, weekday: true)
    }
    func detail(_ index: Int) -> String {
        let (year, n) = source(index)
        let date = title(index)
        if let d = year.days.first(where: { $0.n == n }) {
            let value = Self.amount(measure, tokens: d.tokens, usd: d.usd, floor: d.isFloor, chats: d.chats)
            let model = d.model.flatMap { year.models.indices.contains($0) ? HelperCore.Text.safe(year.models[$0], max: 48) : nil }
            return PanelWords.join([date, value, measure == .chats ? nil : DashWords.chats(d.chats), model])
        }
        guard let gap = year.gaps.first(where: { $0.from <= n && n <= $0.to }) else { return date }
        return PanelWords.join([date, Self.reason(gap.why)])
    }
    private static func reason(_ why: UsageYear.Empty) -> String {
        switch why { case .before: DashWords.noRecord; case .unknown: say("Chart.more.key.unread"); case .none: say("Activity.none") }
    }
}

/// Only the plot sees the marks. Moving the ring never changes these inputs. Plain shapes and no `Canvas`, see ChartShapes.
struct ActivityPlot: View, Equatable {
    let picture: ActivityYearPicture?, fit: ActivityGrid.Fit
    private struct Marks {
        var levels = Array(repeating: Path(), count: 5), dots = Path(), hollow = Path()
    }
    private func paths(_ year: UsageYear?, offset: Int = 0, skipping: Range<Int> = 0..<0) -> Marks {
        var result = Marks()
        let grid = fit.grid
        func square(_ n: Int, in path: inout Path) {
            path.addRoundedRect(in: fit.rect(n), cornerSize: CGSize(width: 2, height: 2))
        }
        func outline(_ n: Int) {
            result.hollow.addRoundedRect(in: fit.rect(n).insetBy(dx: 0.5, dy: 0.5), cornerSize: CGSize(width: 2, height: 2))
        }
        if let picture, let year {
            for day in year.days {
                let n = offset + day.n
                guard n >= grid.first, !skipping.contains(n) else { continue }
                let level = day.level(picture.measure)
                if (1...4).contains(level) { square(n, in: &result.levels[level]) } else { outline(n) }
            }
            for gap in year.gaps where gap.to + offset >= grid.first {
                for n in max(gap.from + offset, grid.first)...(gap.to + offset) where !skipping.contains(n) {
                    switch gap.why {
                    case .none: square(n, in: &result.levels[0])
                    case .unknown: outline(n)
                    case .before:
                        let r = fit.rect(n)
                        result.dots.addEllipse(in: CGRect(x: r.midX - 1.5, y: r.midY - 1.5, width: 3, height: 3))
                    }
                }
            }
        } else {
            for n in grid.first..<grid.length { square(n, in: &result.levels[0]) }
        }
        return result
    }
    /// Trace only the outside edges, including a week split between two columns.
    /// A range with no use is still identifiable without relying on colour.
    private func boundary(_ days: Range<Int>) -> Path {
        var edge = Path()
        let gap = fit.gap / 2
        for n in days {
            let r = fit.rect(n).insetBy(dx: -gap, dy: -gap), row = fit.grid.row(n)
            let tl = r.origin, tr = CGPoint(x: r.maxX, y: r.minY)
            let bl = CGPoint(x: r.minX, y: r.maxY), br = CGPoint(x: r.maxX, y: r.maxY)
            if row == 0 || !days.contains(n - 1) { edge.move(to: tl); edge.addLine(to: tr) }
            if row == 6 || !days.contains(n + 1) { edge.move(to: bl); edge.addLine(to: br) }
            if !days.contains(n - 7) { edge.move(to: tl); edge.addLine(to: bl) }
            if !days.contains(n + 7) { edge.move(to: tr); edge.addLine(to: br) }
        }
        return edge
    }
    private func marks(_ built: Marks, _ picture: ActivityYearPicture) -> some View {
        ZStack(alignment: .topLeading) {
            built.levels[0].fill(ChartInk.rest)
            ForEach(1...4, id: \.self) { i in
                built.levels[i].fill(picture.colours[i - 1])
            }
            built.dots.fill(ChartInk.hatch.opacity(0.45))
            built.hollow.stroke(ChartInk.hatch.opacity(0.6), lineWidth: 1)
        }
    }
    var body: some View {
        let grid = fit.grid
        ZStack(alignment: .topLeading) {
            if let picture {
                if let context = picture.context {
                    marks(paths(context, skipping: picture.selection), picture).opacity(0.45)
                    boundary(picture.selection).stroke(.primary.opacity(0.7), style: .init(lineWidth: 1.2, lineCap: .round))
                }
                marks(paths(picture.year, offset: picture.selection.lowerBound), picture)
                ForEach(Array(fit.labels.enumerated()), id: \.offset) { _, m in
                    Text(verbatim: m.name).font(.system(size: 11).monospacedDigit()).foregroundStyle(PanelLook.quiet)
                        .fixedSize().frame(height: 14, alignment: .center).offset(x: m.x, y: 0)
                }
                if fit.left > 0 {
                    ForEach(Array(grid.weekdays.enumerated()), id: \.offset) { i, name in
                        Text(verbatim: name).font(.system(size: 11).monospacedDigit()).foregroundStyle(PanelLook.quiet)
                            .fixedSize().frame(width: max(0, fit.left - 7), height: fit.side, alignment: .trailing)
                            .offset(x: 0, y: fit.top + CGFloat(1 + 2 * i) * fit.pitch)
                    }
                }
            } else {
                paths(nil).levels[0].fill(ChartInk.rest)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .oneDrawing().accessibilityHidden(true)
    }
}

/// Give the canvas exactly seven rows on the first layout, including before the answer arrives.
private struct ActivitySpace: Layout {
    let grid: ActivityGrid, compact: Bool
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let offered = proposal.width ?? .infinity
        let width = offered.isFinite ? offered : (compact ? 310 : 880)
        let fit = ActivityGrid.Fit(grid, width: width, compact: compact)
        return CGSize(width: width, height: fit.height + 24)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

struct ActivityYear: View {
    let picture: ActivityYearPicture
    var title = DashWords.allActivity
    var compact = false, preview = false
    var open: (Int) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var shown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !compact {
                ChartFlow(spacing: 16) {
                    ForEach(picture.facts.indices, id: \.self) { i in
                        Text(picture.facts[i]).font(i == 0 ? PanelLook.strong : PanelLook.second)
                            .foregroundStyle(i == 0 ? Color.primary : PanelLook.quiet)
                    }
                }.monospacedDigit().accessibilityHidden(true)
            }
            ActivitySpace(grid: picture.grid, compact: compact) {
                GeometryReader { proxy in
                    ActivityDays(picture: picture, fit: .init(picture.grid, width: proxy.size.width, compact: compact),
                                 title: title, compact: compact, open: open)
                }
            }
        }
        .opacity(shown || still || preview ? 1 : 0)
        .onAppear {
            guard !shown, !preview else { return }
            withAnimation(still ? nil : Motion.fade) { shown = true }
        }
    }
}

private struct ActivityDays: View {
    let picture: ActivityYearPicture, fit: ActivityGrid.Fit, title: String, compact: Bool, open: (Int) -> Void
    @State private var pointed: Int?
    @State private var chosen: Int?
    @FocusState private var focused: Bool
    private var day: Int? {
        guard let n = pointed ?? chosen, (fit.grid.first..<fit.grid.length).contains(n) else { return nil }
        return n
    }
    var body: some View {
        let detail = day.map(picture.detail) ?? ""
        VStack(alignment: .leading, spacing: 4) {
            ActivityPlot(picture: picture, fit: fit).equatable()
                .frame(height: fit.height)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(title)
                .accessibilityValue(PanelWords.join(picture.facts))
                .accessibilityChildren {
                    ForEach(picture.months) { m in
                        Text(m.name).accessibilityValue(m.value)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let n = day {
                        let r = fit.rect(n)
                        RoundedRectangle(cornerRadius: 3).stroke(Color.primary, lineWidth: 1.5)
                            .frame(width: r.width + 2, height: r.height + 2)
                            .offset(x: r.minX - 1, y: r.minY - 1).allowsHitTesting(false)
                            .accessibilityElement().accessibilityLabel(DashWords.showDay).accessibilityValue(detail)
                            .accessibilityAction { open(n) }
                    }
                }
                .contentShape(.rect)
                .onContinuousHover { phase in
                    if case .active(let p) = phase { pointed = fit.day(at: p) }
                    else { pointed = nil }
                }
                .onTapGesture { point in
                    guard let n = fit.day(at: point) else { return }
                    focused = true; chosen = n; open(n)
                }
                // In the panel the arrow keys go from row to row, and Return on the graph opens it.
                .focusable(!compact).focused($focused).focusEffectDisabled()
                .onChange(of: focused) { _, yes in chosen = yes ? day ?? picture.selection.upperBound - 1 : nil }
                .onChange(of: picture.year.from) { pointed = nil; chosen = nil }
                .onChange(of: picture.selection) { pointed = nil; chosen = nil }
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return, .escape]) { press($0.key) }
            HStack(spacing: 8) {
                Text(detail).lineLimit(1).truncationMode(.tail).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading).help(detail)
                if !compact { key.fixedSize() }
            }
            .frame(height: 20).font(ChartType.axis).foregroundStyle(PanelLook.quiet).accessibilityHidden(true)
        }
        .transaction { $0.animation = nil }
    }

    private func press(_ key: KeyEquivalent) -> KeyPress.Result {
        let n = day ?? picture.selection.upperBound - 1
        switch key {
        case .leftArrow: chosen = fit.grid.move(n, .left)
        case .rightArrow: chosen = fit.grid.move(n, .right)
        case .upArrow: chosen = fit.grid.move(n, .up)
        case .downArrow: chosen = fit.grid.move(n, .down)
        case .return: guard let day else { return .ignored }; open(day)
        case .escape: chosen = nil
        default: return .ignored
        }
        pointed = nil; return .handled
    }

    private var key: some View {
        HStack(spacing: 4) {
            Text(say("Activity.less"))
            HStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 2).fill(ChartInk.rest).frame(width: 10, height: 10)
                ForEach(picture.colours.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2).fill(picture.colours[i]).frame(width: 10, height: 10)
                }
            }
            Text(say("Activity.more"))
            if picture.year.gaps.contains(where: { $0.why == .before }) {
                Circle().fill(ChartInk.hatch.opacity(0.45)).frame(width: 3, height: 3).padding(.leading, 7)
                Text(DashWords.noRecord)
            }
            if picture.year.gaps.contains(where: { $0.why == .unknown }) {
                RoundedRectangle(cornerRadius: 2).strokeBorder(ChartInk.hatch.opacity(0.6)).frame(width: 10, height: 10).padding(.leading, 6)
                Text(say("Chart.more.key.unread"))
            }
        }
    }
}

struct ActivityWaiting: View {
    var year: Int? = nil, compact = false
    var body: some View {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current; c.firstWeekday = Calendar.current.firstWeekday
        let now = Date(), span = try? UsageYear.dates(year: year, now: now, c)
        let from = span?.from ?? now
        let length = c.dateComponents([.day], from: from, to: c.startOfDay(for: (span?.to ?? now).addingTimeInterval(-0.001))).day ?? 0
        let grid = ActivityGrid(from: from, length: max(1, length + 1), calendar: c)
        return VStack(spacing: 8) {
            if !compact { Text(DashWords.readingGraph).font(PanelLook.strong).hidden() }
            ActivitySpace(grid: grid, compact: compact) {
                GeometryReader { proxy in
                    let fit = ActivityGrid.Fit(grid, width: proxy.size.width, compact: compact)
                    ActivityPlot(picture: nil, fit: fit).equatable().frame(height: fit.height).opacity(0.6)
                }
            }
        }
        .accessibilityElement().accessibilityLabel(DashWords.readingGraph)
    }
}
