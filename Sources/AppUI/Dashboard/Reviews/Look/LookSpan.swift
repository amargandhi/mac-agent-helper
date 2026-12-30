import SwiftUI
import HelperCore

/// Tokens by model over a long time: a column for each week, or for each day where there are few. The new model stands on the ground, the old one on it and all others above, so both can be read.
struct LookSpan: Equatable {
    /// Whose part of a column it is. The two that are compared have the colour, every other model stands back.
    enum Side: Equatable { case new, old, other(Int), rest }
    /// `values`: nil where not every chat has been read. That is not nought.
    struct Band: Equatable, Identifiable { var id: String, name: String, side: Side, provider: Provider?, values: [Double?]
        var total: Double { values.compactMap(\.self).reduce(0, +) } }
    struct Slot: Equatable { var from: Date, to: Date, total: Double? }

    var bands: [Band], slots: [Slot], top: Double, isWeekly: Bool, marks: [PlotMark]
    /// Where the new one was used first, as a share of the time shown. nil: before it, or not known.
    var first: Double?, firstAt: Date?
    var gaps: [UnitBox]
    static let days = 45, week = 7

    /// nil when there is nothing to draw: no report, no line for any model, or one single day.
    init?(_ u: UsageReport?, old: String?, new: String?, first at: Date? = nil) {
        guard let u, !u.hourly, u.bars.count > 1, let lines = u.lines, !lines.isEmpty, lines.contains(where: { zip($0.new, $0.cached).contains { $0 + $1 > 0 } }) else { return nil }
        let n = u.bars.count, weekly = n > Self.days, size = weekly ? Self.week : 1
        // Whole weeks only, counted back from the last day: a week of three days would look like a quiet one.
        let groups = stride(from: n % size, to: n, by: size).map { $0..<($0 + size) }
        let known = groups.map { g in g.allSatisfy { u.bars[$0].counted } }
        func sums(_ v: (Int) -> Int) -> [Double?] { groups.indices.map { k in known[k] ? Double(groups[k].reduce(0) { $0 + v($1) }) : nil } }
        let slots: [Slot] = groups.indices.map { k in .init(from: u.bars[groups[k].lowerBound].from, to: u.bars[groups[k].upperBound - 1].to, total: known[k] ? Double(groups[k].reduce(0) { $0 + u.bars[$1].figures.tokens.total }) : nil) }
        self.slots = slots; isWeekly = weekly
        let rows = Dictionary(u.rows.map { ($0.id, $0) }) { a, _ in a }; var others = 0
        var all: [Band] = lines.filter { !$0.id.isEmpty }.map { l in
            let side: Side = l.id == new ? .new : l.id == old ? .old : { others += 1; return .other(others - 1) }()
            return .init(id: l.id, name: LookModels.name(l.id), side: side, provider: rows[l.id]?.provider, values: sums { (l.new.indices.contains($0) ? l.new[$0] : 0) + (l.cached.indices.contains($0) ? l.cached[$0] : 0) })
        }
        all = all.filter { $0.side == .new } + all.filter { $0.side == .old } + all.filter { if case .other = $0.side { true } else { false } }
        // What no line stands for: the smaller models, and what no model is known for.
        let left = slots.indices.map { k in slots[k].total.map { t in max(0, t - all.reduce(0) { $0 + ($1.values[k] ?? 0) }) } }
        if left.contains(where: { ($0 ?? 0) > 0 }) { all.append(.init(id: "", name: say("Look.models.others"), side: .rest, provider: nil, values: left)) }
        self.bands = all.filter { $0.total > 0 }
        let peak = slots.compactMap(\.total).max() ?? 0; guard peak > 0, let a = slots.first?.from, let z = slots.last?.to, z > a else { return nil }
        let limit = RunningChart.scale(peak, height: 80, isCount: true).top; top = limit
        marks = [0.0, 0.5, 1.0].map { .init(y: $0, text: Figures.tokens(Int(($0 * limit).rounded()))) }
        firstAt = at.flatMap { $0 >= a && $0 < z ? $0 : nil }; first = firstAt.map { Self.place($0, slots) }
        let w = 1 / Double(slots.count); self.gaps = known.indices.filter { !known[$0] }.map { .init(x0: Double($0) * w, x1: Double($0 + 1) * w) }
    }
    /// By the columns and not by the hours, so that the mark stands in the column that holds the day.
    private static func place(_ d: Date, _ s: [Slot]) -> Double {
        guard let i = s.lastIndex(where: { $0.from <= d }) else { return 0 }; let length = s[i].to.timeIntervalSince(s[i].from)
        return (Double(i) + min(1, max(0, d.timeIntervalSince(s[i].from) / max(1, length)))) / Double(s.count)
    }
    var stops: [Double] { slots.indices.map { (Double($0) + 0.5) / Double(slots.count) } }
    func index(_ x: Double) -> Int { max(0, min(slots.count - 1, Int(x * Double(slots.count)))) }
    /// The boxes of one band, on top of those before it.
    func boxes(_ b: Band) -> [UnitBox] {
        guard let k = bands.firstIndex(where: { $0.id == b.id }) else { return [] }; let w = 1 / Double(slots.count), air = w * 0.09
        return slots.indices.compactMap { i in
            guard let v = b.values[i], v > 0 else { return nil }; let y = bands[..<k].reduce(0) { $0 + ($1.values[i] ?? 0) } / top
            return .init(x0: Double(i) * w + air, x1: Double(i + 1) * w - air, y0: y, y1: y + v / top)
        }
    }
    func days(_ i: Int) -> String { Self.days(slots[i].from, slots[i].to) }
    /// The end of a day is the first moment of the next one.
    static func days(_ a: Date, _ b: Date) -> String {
        let last = max(a, b.addingTimeInterval(-1)); return Calendar.current.isDate(a, inSameDayAs: last) ? Figures.day(a, now: b) : (a..<last).formatted(Date.IntervalFormatStyle(locale: Figures.locale).day().month(.abbreviated))
    }
    /// What a column holds, in words. What was not read is said and never called nothing.
    func reading(_ i: Int) -> String {
        guard let t = slots[i].total else { return PanelWords.join([days(i), DashWords.partCounted]) }
        return PanelWords.join([days(i), Figures.tokens(Int(t))] + bands.compactMap { b in b.values[i].flatMap { $0 > 0 ? "\(b.name) \(Figures.tokens(Int($0)))" : nil } })
    }
    /// Each by its first day, the last one too: a mix of first and last days would be read wrongly.
    @MainActor var ticks: [RunningChart.Tick] {
        let n = slots.count; return (n > 2 ? [0, n / 2, n - 1] : Array(slots.indices)).map { .init(x: stops[$0], text: Figures.day(slots[$0].from, now: slots[n - 1].to)) }
    }
}

/// The colour of each of the two. The new one has its maker's own, the old one a paler step of it, and where they have two makers each has its own. Never green for one and red for the other.
struct LookInks: Equatable {
    /// `oldMark` is the same colour a step stronger, for a thin ring, which would be lost at the strength of a column.
    var new: Color, old: Color, oldMark: Color, provider: Provider?
    init(old: Provider?, new: Provider?) {
        self.new = ProviderInk.color(new); provider = new
        self.old = old == new ? ProviderInk.color(new).opacity(0.42) : ProviderInk.color(old); oldMark = old == new ? ProviderInk.color(new).opacity(0.75) : ProviderInk.color(old)
    }
    func ink(_ b: LookSpan.Band) -> Color {
        switch b.side {
        case .new: new
        case .old: old
        case .other(let i): if let p = b.provider, p != provider { ProviderInk.color(p).opacity(0.3) } else { ChartInk.hatch.opacity([0.55, 0.38, 0.26][min(2, i)]) }
        case .rest: ChartInk.hatch.opacity(0.2)
        }
    }
}

struct LookSpanView: View {
    let span: LookSpan, inks: LookInks
    @State private var cursor = ChartCursor()
    @State private var under: String?
    private static let height: CGFloat = 196, flag: CGFloat = 22
    var body: some View {
        let s = span, gutter = PlotRules.gutter(s.marks), at = cursor.at.map(s.index)
        VStack(alignment: .leading, spacing: 10) {
            Text(say(s.isWeekly ? "Look.models.span.weeks" : "Look.models.span.days")).font(.headline).accessibilityAddTraits(.isHeader)
            VStack(spacing: 8) {
                ZStack {
                    PlotRules(marks: s.marks, gutter: gutter)
                    if !s.gaps.isEmpty { Stripes(boxes: s.gaps, step: 7).stroke(ChartInk.hatch.opacity(0.4), lineWidth: 1) }
                    ForEach(s.bands) { b in Boxes(boxes: s.boxes(b), corner: 2).fill(inks.ink(b)).opacity(under == nil || under == b.id ? 1 : 0.25) }
                    if let at { Boxes(boxes: [.init(x0: Double(at) / Double(s.slots.count), x1: Double(at + 1) / Double(s.slots.count))]).fill(.primary.opacity(0.06)) }
                    if let x = s.first, let d = s.firstAt { FirstUse(x: x, words: say("Look.models.firstUse", Figures.day(d, now: s.slots[s.slots.count - 1].to)), ink: inks.new) }
                }
                .frame(height: Self.height)
                .modifier(ChartInput(cursor: cursor, stops: s.stops, marks: [], question: say(s.isWeekly ? "Look.models.span.weeks" : "Look.models.span.days"), finding: s.bands.map { "\($0.name) \(Figures.tokens(Int($0.total)))" }.joined(separator: ", "), say: { s.reading(s.index($0)) }, sayRange: nil))
                .padding(.top, s.first == nil ? 0 : Self.flag)
                GeometryReader { g in
                    ForEach(ChartType.fitting(s.ticks, in: g.size.width)) { l in Text(l.text).font(ChartType.small).monospacedDigit().foregroundStyle(PanelLook.quiet).fixedSize().position(x: (l.left + l.right) / 2, y: 8) }
                }.frame(height: 17).accessibilityHidden(true)
            }
            .padding(.leading, gutter)
            // The same names all the time. Pointing at a column changes only their figures, so nothing jumps.
            ChartFlow(spacing: 16, line: 6) {
                Text(at.map(s.days) ?? LookSpan.days(s.slots[0].from, s.slots[s.slots.count - 1].to)).foregroundStyle(at == nil ? PanelLook.quiet : .primary)
                ForEach(s.bands) { b in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(inks.ink(b)).frame(width: 9, height: 9)
                        Text(b.name); Text(at.map { i in b.values[i].map { Figures.tokens(Int($0)) } ?? "–" } ?? Figures.tokens(Int(b.total))).foregroundStyle(PanelLook.quiet)
                    }.onHover { under = $0 ? b.id : under == b.id ? nil : under }
                }
                if !s.gaps.isEmpty { HStack(spacing: 5) { Stripes(boxes: [.init(x0: 0, x1: 1)]).stroke(ChartInk.hatch, lineWidth: 1).frame(width: 15, height: 10); Text(DashWords.partCounted).foregroundStyle(PanelLook.quiet) } }
            }
            .font(ChartType.small).monospacedDigit().accessibilityHidden(true)
        }
    }
}
/// A flag over the day on which the new one was used first here.
private struct FirstUse: View {
    let x: Double, words: String, ink: Color
    var body: some View {
        GeometryReader { g in
            let at = x * g.size.width, w = ChartType.width(words) + 8, isLeft = at + w + 6 > g.size.width
            Path { p in p.move(to: .init(x: at, y: -16)); p.addLine(to: .init(x: at, y: g.size.height)) }.stroke(ink, style: .init(lineWidth: 1.5, dash: [3, 3]))
            Circle().fill(ink).stroke(Look.ground, lineWidth: 1.5).frame(width: 9, height: 9).position(x: at, y: -16)
            Text(words).font(ChartType.small.weight(.medium)).monospacedDigit().fixedSize().frame(width: w, alignment: isLeft ? .trailing : .leading).position(x: isLeft ? at - 8 - w / 2 : at + 8 + w / 2, y: -16)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
extension LookModels {
    /// "Opus 5.5": the maker's name is in the icon beside it.
    static func name(_ id: String) -> String { ChatLine.short(HelperCore.Text.safe(id, max: 60)) }
}
