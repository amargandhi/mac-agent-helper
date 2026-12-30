import SwiftUI
import HelperCore

/// What stopped agents over a period: chats that an error ended and chats that reached a limit, each added up day by day. A limit is no fault, so its line has the colour of its account and never red.
struct ReviewWhy: Equatable {
    var count: Int, limits: Int, was: Int?, lines: [RunningLine], ticks: [RunningChart.Tick], span: ChatSpan, mac: String?, from: Date, days: Int      // was: errors and limits in the week before
    /// Too few for a line: how many, and a dot for each on its day where the days are known.
    struct Few: Equatable, Identifiable { var id: String, name: String, colour: Color, count: Int, at: [Double] }
    var few: [Few] = []
    /// Of fewer the figure alone says it: a line would show a trend that is not there.
    static let enough = 3
    /// Every chat that stopped, whatever stopped it.
    var stopped: Int { count + limits }
    /// What the number is made of, each with the id of its line. What is none is left out.
    var parts: [(id: String, words: String)] { [limits > 0 ? ("limits", say("Chats.stops.nLimits", limits)) : nil, count > 0 ? ("errors", say("Chats.stops.nErrors", count)) : nil].compactMap(\.self) }
    var finding: String { PanelWords.join(["\(say("Chats.stops.errors")) \(Figures.number(count))", "\(say("Chats.stops.limits")) \(Figures.number(limits))", ChatWords.span(span)]) }

    static func query(_ d: RunDays, mac: String?, _ stop: RunStop = .error) -> ChatQuery { var q = ChatQuery(); q.span = d == .day ? .day : d == .week ? .week : d == .month ? .month : .quarter; q.only = [.stop: stop.rawValue]; q.only[.mac] = mac; return q }
    /// The same number of days, just before these.
    static func previous(_ q: ChatQuery, _ now: Date, _ c: Calendar = .current) -> ChatQuery { var o = q; let a = q.range(now, c).lowerBound; o.day = (c.date(byAdding: .day, value: -q.span.days, to: a) ?? a)..<a; return o }

    /// `all`: the same period with every ending, for the number of limits. `before`: the same for the days before; where nothing at all was read of them there is nothing to compare with. `limited`: the chats a limit held. `ended`, `held`: when each was stopped. Without it the days are taken, but only where no chat worked on two of them. nil until the counts are read.
    init?(_ q: ChatQuery, errors: RunFactSummary?, limited: RunFactSummary? = nil, before: RunFactSummary?, all: RunFactSummary?, ended: [Date]? = nil, held: [Date]? = nil, ink: Color = ChartInk.aim, now: Date, _ c: Calendar = .current) {
        guard let errors, let all else { return nil }
        span = q.span; mac = q.only[.mac]; from = q.range(now, c).lowerBound; days = q.span.days; count = errors.total.chats; limits = all.stops.first { $0.id == RunStop.limit.rawValue }?.chats ?? 0; was = q.span == .week ? before.flatMap { b in b.total.chats > 0 ? b.stops.filter { [RunStop.limit.rawValue, RunStop.error.rawValue].contains($0.id) }.reduce(0) { $0 + $1.chats } : nil } : nil
        let n = q.span.days, a = from
        func line(_ s: RunFactSummary, id: String, name: String, _ colour: Color, at times: [Date]?) -> RunningLine? {
            // A line that ends below the count would be a wrong answer. Then the count stands alone.
            let end = c.date(byAdding: .day, value: n, to: a) ?? now, times = times?.filter { $0 >= a && $0 < end }; if let times, times.count != s.total.chats { return nil }
            // A chat of three days was stopped once. On which of them is not known, so there is no line to draw.
            if times == nil, s.days.reduce(0, { $0 + $1.chats }) > s.total.chats { return nil }
            var by = Dictionary((times?.map { (c.startOfDay(for: $0), 1) }) ?? s.days.compactMap { r in ChatDays.day(r.id, c).map { ($0, r.chats) } }) { $0 + $1 }, left = s.total.chats
            for d in by.keys.sorted() { by[d] = min(by[d]!, left); left -= by[d]! }
            let each = (0..<n).map { i in (x: Double(i + 1) / Double(n), used: Double(c.date(byAdding: .day, value: i, to: a).flatMap { by[$0] } ?? 0)) }
            let all = RunningLine.adding(each); return .init(id: id, name: name, colour: colour, points: all, few: n > 28 ? RunningLine.thin(all, most: 14) : nil)
        }
        lines = [count >= Self.enough ? line(errors, id: "errors", name: say("Chats.stops.errors"), ChartInk.fault, at: ended) : nil,
                 limits >= Self.enough ? limited.flatMap { line($0, id: "limits", name: say("Chats.stops.limits"), ink, at: held) } : nil].compactMap(\.self)
        let style = Date.FormatStyle(locale: Figures.locale), step = max(1, n / 6), start = from
        ticks = stride(from: 0, to: n, by: step).compactMap { i in c.date(byAdding: .day, value: i, to: start).map { .init(x: (Double(i) + 0.5) / Double(n), text: $0.formatted(n <= 7 ? style.weekday(.abbreviated) : style.day().month(.abbreviated))) } }
        let drawn = Set(lines.map(\.id))
        func places(_ times: [Date]?) -> [Double] { (times ?? []).compactMap { d in let i = c.dateComponents([.day], from: a, to: d).day ?? -1; return i >= 0 && i < n && d >= a ? (Double(i) + 0.5) / Double(n) : nil } }
        few = [("errors", say("Chats.stops.errors"), ChartInk.fault, count, ended), ("limits", say("Chats.stops.limits"), ink, limits, held)].filter { !drawn.contains($0.0) }.map { .init(id: $0.0, name: $0.1, colour: $0.2, count: $0.3, at: places($0.4)) }
    }
    func day(_ x: Double) -> String { (Calendar.current.date(byAdding: .day, value: max(0, Int((x * Double(days)).rounded(.up)) - 1), to: from) ?? from).formatted(Date.FormatStyle(locale: Figures.locale).weekday(.abbreviated).day().month(.abbreviated)) }
}
struct ReviewWhyCard: View {
    let store: DashStore, why: ReviewWhy
    @State private var cursor = ChartCursor()
    private func open(_ id: String) { store.showChats(.stop, (id == "limits" ? RunStop.limit : .error).rawValue, in: why.span, on: why.mac) }
    var body: some View {
        let w = why, hasLine = RunningChart.isEnough(w.lines), dots = w.few.first { !$0.at.isEmpty }
        Card {
            // The answer first, and what it is made of.
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    CountingText(say("Chats.stops.answer", w.stopped), value: Double(w.stopped)).font(ChartType.figure).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    if !w.parts.isEmpty { HStack(spacing: 14) { ForEach(w.parts, id: \.id) { p in PartLink(words: p.words) { open(p.id) } } } }
                }
                Spacer(minLength: 0)
                if let n = w.was { Text(say("Chats.stops.previous", w.days, n)).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize() }
            }
            // The name and the figure stand at the end of each line, and lead to its chats.
            if hasLine {
                RunningChart(id: "why", lines: w.lines, caption: "", ticks: w.ticks, question: say("Chats.stops.both"), finding: w.finding, height: 132, showsFigure: false, isCount: true, figure: { Figures.number(Int($0)) }, time: w.day, pick: open,
                             // Under the plot and as wide, so a dot stands under its day.
                             under: dots.map { f in .init(height: 18) { _, _ in AnyView(StopDots(few: f)) } }, cursor: cursor)
            }
            if !hasLine { ForEach(w.few.filter { !$0.at.isEmpty }) { f in FewRow(few: f) } }
        }
    }
}
/// A part of the answer, small under it, and the way to its chats.
private struct PartLink: View {
    let words: String, press: () -> Void
    @State private var isUnder = false
    var body: some View {
        Button(action: press) { HStack(spacing: 4) { Text(words).monospacedDigit(); Image(systemName: Symbols.disclosure).font(.system(size: 9, weight: .semibold)) }.font(ChartType.small).foregroundStyle(isUnder ? .primary : PanelLook.quiet).frame(height: 24).contentShape(.rect) }
            .buttonStyle(.plain).fixedSize().onHover { isUnder = $0 }
    }
}
/// One or two of a kind: a dot on the day of each.
private struct FewRow: View {
    let few: ReviewWhy.Few
    var body: some View { HStack(spacing: 20) { Text(few.name).font(ChartType.small).foregroundStyle(PanelLook.quiet).frame(width: 96, alignment: .leading); StopDots(few: few) } }
}
struct StopDots: View {
    let few: ReviewWhy.Few
    /// Those of one day stand side by side.
    static func beside(_ i: Int, _ at: [Double]) -> CGFloat { let same = at.indices.filter { at[$0] == at[i] }; return (CGFloat(same.firstIndex(of: i) ?? 0) - CGFloat(same.count - 1) / 2) * 13 }
    var body: some View {
        GeometryReader { g in
            Rectangle().fill(ChartInk.rest).frame(height: 1).position(x: g.size.width / 2, y: 9)
            ForEach(Array(few.at.enumerated()), id: \.offset) { i, x in Circle().fill(few.colour).stroke(Look.ground, lineWidth: 1.5).frame(width: 10, height: 10).position(x: x * g.size.width + Self.beside(i, few.at), y: 9) }
        }
        .frame(height: 18).accessibilityHidden(true)
    }
}
