import SwiftUI
import HelperCore

/// How many chats there were on each day, small, beside their number. A day can be picked to show only its chats.
struct ChatDays: Equatable {
    struct Bar: Equatable, Identifiable { var id: Int, from: Date, to: Date, title: String, chats: Int, tokens: Int?
        /// Everything up to the end of this day: tokens, or chats where no tokens are known.
        var sum = 0 }
    var bars: [Bar] = [], most = 1, marked: Int?
    var total = 0, tokens: Int?, estimate: String?, period = "", subagents = 0
    /// The same number of days before these, added up the same way. Empty when nothing is known of them.
    var before: [Int] = []
    private var firstCount: Int?
    var counts: Bool { firstCount != nil }      // counts: tokens. Otherwise the line is of chats
    var question: String { counts ? say("Chats.head.question") : say("Chats.head.chatsQuestion") }
    /// Two days of work are two figures and no course, and a handful of chats is seen at once in the list.
    var isEnough: Bool { total >= 5 && bars.count { ($0.tokens ?? 0) > 0 || $0.chats > 0 } >= 3 }
    var peak: Int { max(1, bars.last?.sum ?? 0, before.last ?? 0) }
    func points(_ v: [Int]) -> [UnitPoint2] { let n = max(1, v.count - 1); return v.enumerated().map { .init(x: Double($0) / Double(n), y: Double($1) / Double(peak)) } }

    static func day(_ id: String, _ c: Calendar) -> Date? {
        if let n = Double(id), n > 1e8 { return c.startOfDay(for: Date(timeIntervalSince1970: n)) }
        let p = id.prefix(10).split(separator: "-").compactMap { Int($0) }; guard p.count == 3 else { return nil }
        if id.count > 10, let d = try? Date(id, strategy: .iso8601) { return c.startOfDay(for: d) }
        return c.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }
    /// nil until the counts are here.
    @MainActor init?(_ q: ChatQuery, _ reads: ChatReads, now: Date, _ c: Calendar = .current) {
        guard let all = reads.sums[q.plot]?.value else { return nil }
        let range = q.plot.range(now, c); var days: [Date] = [], d = c.startOfDay(for: range.lowerBound)
        while d < range.upperBound, days.count < 400 { days.append(d); d = c.date(byAdding: .day, value: 1, to: d) ?? range.upperBound }
        let by = Dictionary(all.days.compactMap { r in Self.day(r.id, c).map { ($0, r) } }) { a, _ in a }, step = days.count > 120 ? 7 : 1      // a year is drawn by the week
        let name = { (d: Date) in d.formatted(Date.FormatStyle(locale: Figures.locale).weekday(.abbreviated).day().month(.abbreviated)) }
        bars = stride(from: 0, to: days.count, by: step).enumerated().map { i, at in
            let ds = days[at..<min(at + step, days.count)], rows = ds.compactMap { by[$0] }, t = rows.compactMap { $0.tokens?.total }, a = ds[ds.startIndex], z = ds[ds.endIndex - 1]
            return Bar(id: i, from: a, to: c.date(byAdding: .day, value: 1, to: z) ?? a, title: step == 1 ? name(a) : ChatWords.period(name(a), name(z)), chats: rows.reduce(0) { $0 + $1.chats }, tokens: t.isEmpty ? nil : t.reduce(0, +))
        }
        firstCount = bars.firstIndex { $0.tokens != nil }; var t = 0
        for i in bars.indices { t += counts ? bars[i].tokens ?? 0 : bars[i].chats; bars[i].sum = t }
        if let b = q.before(now, c), let s = reads.sums[b]?.value, s.total.chats > 0 {
            let start = c.startOfDay(for: b.range(now, c).lowerBound), n = bars.count; var each = [Int](repeating: 0, count: n)
            for r in s.days { if let d = Self.day(r.id, c), let i = c.dateComponents([.day], from: start, to: d).day, i >= 0 { each[min(n - 1, i / step)] += counts ? r.tokens?.total ?? 0 : r.chats } }
            var t = 0; before = each.map { t += $0; return t }
        }
        most = max(1, bars.map(\.chats).max() ?? 1)
        marked = q.day.flatMap { d in bars.firstIndex { $0.from <= d.lowerBound && d.lowerBound < $0.to } }
        let s = reads.sums[q]?.value.total ?? marked.map { RunFactSummary.Row(id: "", chats: bars[$0].chats) } ?? all.total
        total = s.chats; tokens = s.tokens?.total ?? marked.flatMap { bars[$0].tokens }; subagents = s.subagents
        let partial = s.usdPartial == true || (s.notCounted ?? 0) > 0 || (reads.sums[q]?.value ?? all).coverage.macs.contains { !$0.complete }
        estimate = s.usd.map { ChatWords.estimate($0, partial: partial) }
        period = q.picked != nil ? q.pickedTitle : marked.map { bars[$0].title } ?? ChatWords.span(q.span)
    }
    /// The day nearest to a place on the line, from 0 to 1.
    func place(_ x: Double?) -> Int? { bars.isEmpty ? nil : x.map(near) }
    @MainActor func input(_ cursor: ChartCursor, stops: [Double], pick: @escaping (Bar?) -> Void) -> ChartInput {
        let at = place(cursor.at)
        func action(_ i: Int) -> (title: String, day: Bar?)? {
            let b = bars[i]
            if i == marked { return (DashWords.remove(b.title), nil) }
            guard b.chats > 0 else { return nil }
            return (DashWords.showDay, b)
        }
        return ChartInput(cursor: cursor, stops: stops, marks: [], question: question, finding: spoken(at), say: { spoken(near($0)) }, sayRange: nil, track: .init(stops: stops),
                          clickTitle: at.flatMap { action($0)?.title }, click: { x in if let a = action(near(x)) { pick(a.day) } })
    }
    /// Before the first count, the baseline is not a reading.
    func cumulative(_ i: Int) -> Int? {
        if let firstCount, i < firstCount { return nil }
        return bars[i].sum
    }
    func figure(_ n: Int) -> String { counts ? Figures.tokens(n) : Figures.number(n) }
    func spoken(_ at: Int?) -> String {
        guard let i = at ?? marked else { return PanelWords.join([ChatWords.chats(total), bars.last.map { figure($0.sum) }]) }
        let b = bars[i]
        return PanelWords.join([b.title, ChatWords.chats(b.chats), cumulative(i).map(figure) ?? ChatWords.tokensNotKnown])
    }
    /// How much more or less than in the time before. nil: nothing to compare with, or the same as far as a figure shows.
    var change: String? {
        guard marked == nil, let now = bars.last?.sum, let was = before.last, was > 0, figure(now) != figure(was) else { return nil }
        return say(now > was ? "Chats.head.up" : "Chats.head.down", figure(abs(now - was)))
    }
    /// `hasLine`: the graph is beside it, with the sum at the end of its line. Then only what it does not say stands here.
    func under(_ at: Int?, hasLine: Bool = false) -> String {
        if let at, bars.indices.contains(at) { return PanelWords.join([bars[at].tokens.map(PanelWords.tokens), bars[at].title]) }
        let isSaid = hasLine && marked == nil && !before.isEmpty
        return PanelWords.join([isSaid ? change : tokens.map(PanelWords.tokens), estimate, isSaid ? nil : period])
    }
}
/// The answer of the page: how many chats, what they used, and when they were.
struct ChatHead: View {
    let chats: ChatStore, days: ChatDays, width: CGFloat
    private var cursor: ChartCursor { chats.dayCursor }
    var body: some View {
        Held(cursor: cursor, value: days) { head($0) }
            // Another question has other days, so a replay of the ones before ends.
            .onChange(of: chats.query) { cursor.replay.stop(); cursor.clear() }
    }
    private func head(_ d: ChatDays) -> some View {
        // Under the pointer it is that day. While the days run by again, it is everything so far.
        let at = d.place(cursor.at), isReplay = cursor.replay.isOn, n = at.map { i in isReplay ? d.bars[...i].reduce(0) { $0 + $1.chats } : d.bars[i].chats } ?? d.total
        // Of nothing there is no line.
        let words = max(ChartType.width(ChatWords.chats(d.total)) * 2.5, ChartType.width(d.under(nil, hasLine: true)), ChartType.width(d.under(nil, hasLine: false))) + 8
        // The words are never cut for the line: it takes what they leave, and goes when that is too little.
        let wide = width - 2 * DashLook.edge - 28 - words, hasLine = d.bars.count > 1 && width >= 560 && wide >= 240 && d.isEnough
        return HStack(alignment: .center, spacing: 28) {
            VStack(alignment: .leading, spacing: 2) {
                Group { if at == nil { CountingText(ChatWords.chats(n), value: Double(n)) } else { Text(ChatWords.chats(n)).monospacedDigit() } }.font(ChartType.figure).lineLimit(1)
                Text(isReplay && d.counts ? at.map { PanelWords.join([d.cumulative($0).map(PanelWords.tokens) ?? ChatWords.tokensNotKnown, d.bars[$0].title]) } ?? "" : d.under(at, hasLine: hasLine)).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().lineLimit(1)
            }
            .fixedSize().help(PanelWords.join([d.subagents > 0 ? ChatWords.subagents(d.subagents) : nil, d.estimate == nil ? nil : PanelWords.costNote])).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            // As wide as what is left, and never a fixed width: one point too many would push the window wider with every layout.
            if hasLine { HeadLine(days: d, hue: chats.query.only[.project].flatMap { $0 == ChatQuery.unknown ? nil : chats.colour(of: $0) } ?? .primary, namesBefore: width >= 640, cursor: cursor, pick: chats.day).frame(maxWidth: .infinity) } else { Spacer(minLength: 0) }
        }
        .frame(height: hasLine ? HeadLine.high + 18 : 52, alignment: hasLine ? .center : .bottomLeading).padding(.horizontal, DashLook.edge).padding(.top, 14).padding(.bottom, 10).contentShape(.rect)
    }
}
extension ChatDays {
    /// The day at a place of the line, as a share of it.
    func near(_ x: Double) -> Int { min(bars.count - 1, max(0, Int((x * Double(bars.count - 1)).rounded()))) }
    /// How high the two names stand beside the ends of their lines, in points from the top: each at its own end, and never one over the other.
    static func names(_ now: Double, _ before: Double?, in h: CGFloat, from top: CGFloat = 0) -> (now: CGFloat, before: CGFloat?) {
        guard let before else { return (max(top, (1 - now) * h), nil) }
        // At the same height this period stands above.
        let y = RunningChart.spread([max(top, (1 - now) * h) - (now >= before ? 0.01 : 0), max(top, (1 - before) * h)], gap: 16, in: h - 2); return (y[0], y[1])
    }
}
/// The tokens of the period adding up, and a thin line for the time before, each with its value at its end. The pointer reads a day, a click shows only its chats, and the clock runs it again.
private struct HeadLine: View {
    let days: ChatDays, hue: Color, namesBefore: Bool, cursor: ChartCursor, pick: (ChatDays.Bar?) -> Void
    static let high: CGFloat = 88
    private static let quiet = Font.system(size: 11)
    var body: some View {
        let d = days, n = d.bars.count, isReplay = cursor.replay.isOn, at = d.place(cursor.at), shown = at ?? d.marked, i = shown ?? n - 1, end = d.cumulative(i).map(d.figure) ?? ChatWords.dash
        let hasBefore = namesBefore && !d.before.isEmpty, was = hasBefore ? d.figure(d.before[i]) : "", name = say("Chats.head.before")
        // Both ends have their names. Without room for them the figure stands alone.
        let own = namesBefore && d.marked == nil ? d.period : "", wide = max(ChartType.width(d.figure(d.bars[n - 1].sum)) + (own.isEmpty ? 0 : ChartType.width(own) + 6), hasBefore ? ChartType.width(name) + ChartType.width(d.figure(d.before.last ?? 0)) + 2 : 0)
        let line = d.points(d.bars.map(\.sum)), before = d.points(d.before), heads = [ReplayHead(runs: [line], colour: hue)] + (before.isEmpty ? [] : [.init(runs: [before], colour: ProjectInk.others)]), y = ChatDays.names(line[i].y, hasBefore ? before[i].y : nil, in: Self.high, from: isReplay ? 26 : 0)
        // One clock for the lines, their ends and what the ends are called.
        return Opens(id: "days") { o in HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 4) {
                GeometryReader { g in
                    let z = g.size
                    ZStack {
                        Rectangle().fill(ChartInk.aim.opacity(0.4)).frame(height: 1).position(x: z.width / 2, y: z.height - 0.5)
                        ReplayPlot(cursor: cursor, heads: { heads }, label: { d.bars[d.near($0)].title }) {
                            // Both lines and the area come in under one edge.
                            ZStack {
                                if !before.isEmpty { SmoothLine(before).stroke(ProjectInk.others, style: .init(lineWidth: 1.5, lineCap: .round, lineJoin: .round)) }
                                SmoothLine(line, isArea: true).fill(LinearGradient(colors: [hue.opacity(0.14), hue.opacity(0.01)], startPoint: .top, endPoint: .bottom))
                                SmoothLine(line).stroke(hue, style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round))
                            }
                            .modifier(Uncovered(o: o))
                        }
                        if !isReplay {
                            if !o.isThere { Riding(o: o, heads: heads.reversed()).transition(.identity) }
                            if shown != nil { Rectangle().fill(ChartInk.aim.opacity(0.5)).frame(width: 1).position(x: line[i].x * z.width, y: z.height / 2) }
                            Group {
                                if hasBefore { Circle().fill(ProjectInk.others).stroke(Look.ground, lineWidth: 1.5).frame(width: 6, height: 6).position(x: before[i].x * z.width, y: (1 - before[i].y) * z.height) }
                                Circle().fill(hue).stroke(Look.ground, lineWidth: 2).frame(width: 9, height: 9).position(x: line[i].x * z.width, y: (1 - line[i].y) * z.height)
                            }
                            .takesOver(o)
                        }
                    }
                    .modifier(d.input(cursor, stops: line.map(\.x), pick: pick))
                }
                .frame(height: Self.high)
                HStack { Text(day(d.bars[0].from)).clearsHead(cursor); Spacer(minLength: 0); Text(day(d.bars[n - 1].to.addingTimeInterval(-1))).clearsHead(cursor) }.font(ChartType.axis).foregroundStyle(PanelLook.quiet).monospacedDigit().lineLimit(1).frame(height: 14).headRoom()
            }
            // Each value stands where its line ends, with the name of its line.
            ZStack(alignment: .topLeading) {
                HStack(spacing: 5) { if !own.isEmpty { Text(own) }; Text(end).fontWeight(.semibold) }.font(ChartType.small).foregroundStyle(.primary).fixedSize().frame(height: 16).offset(y: y.now - 8)
                if let b = y.before { HStack(spacing: 4) { Text(name); Text(was) }.font(Self.quiet).foregroundStyle(PanelLook.quiet).fixedSize().frame(height: 16).offset(y: b - 8) }
            }
            .monospacedDigit().frame(width: wide, height: Self.high, alignment: .topLeading).follows(o).accessibilityHidden(true)
            Color.clear.frame(width: 28, height: 28)
        } }
        // At the top right. While it plays its word stands over the values, which make room for it.
        .overlay(alignment: .topTrailing) { ReplayButton(cursor: cursor, of: days.question).offset(y: -6) }
        .moves(value: days.bars)
    }
    private func day(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: Figures.locale).day().month(.abbreviated)) }
}
