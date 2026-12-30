import SwiftUI
import HelperCore

/// The finished weeks of one account: how much of each allowance was used, and what was lost at its reset. What was lost is only said of a week read from its start to its end.
struct PastPeriods: Equatable {
    struct Bar: Equatable, Identifiable {
        var id: Int, title: String, label: String, used: Double?, isWhole: Bool, isReached: Bool, spoken: String
        /// The week and how full it got, for the pointer.
        var reading: String { PanelWords.join([AccountsWords.weekOf(title), used.map { PanelWords.used(lost == nil ? UsageText.least(PanelWords.percent($0)) : PanelWords.percent($0)) } ?? DashWords.notRead]) }
        var lost: Double? { isWhole && !isReached ? used.map { 100 - $0 } : isReached ? 0 : nil }
    }
    var bars: [Bar] = [], provider: Provider?, account = "", title = ""
    var isEmpty: Bool { bars.isEmpty }

    init() {}
    init(_ all: [LimitPeriod], account: String, name: String = "", provider: Provider? = nil, window: String, seconds: Double?, now: Date) {
        let past = all.filter { $0.account == account && $0.window == window && $0.resetsAt.map { $0 <= now } == true && $0.most != nil }.sorted { $0.resetsAt! < $1.resetsAt! }
        self.provider = provider; self.account = name
        guard let last = past.last else { return }
        let length = seconds ?? last.resetsAt!.timeIntervalSince(last.from), p = PanelWords.percent
        var out: [Bar] = [], end: Date?
        for q in past.suffix(12) {
            // A week nobody read keeps its place, so the weeks beside it are not taken for neighbours.
            if let e = end { for k in 0..<min(6, max(0, Int((q.resetsAt!.timeIntervalSince(e) / length).rounded()) - 1)) { let d = Self.day(e.addingTimeInterval(Double(k) * length)); out.append(.init(id: 0, title: d, label: d, used: nil, isWhole: false, isReached: false, spoken: say("Chart.past.speak.unread", d))) } }
            let start = min(q.from, q.resetsAt!.addingTimeInterval(-length)), most = min(100, max(0, q.most!)), full = most >= 100, d = Self.day(start)
            let words = full ? q.first100.map { say("Chart.past.speak.all", d, PanelWords.when($0, now: now)) } ?? say("Chart.past.speak.week", d, p(100), p(0)) : q.complete ? say("Chart.past.speak.week", d, p(most), p(100 - most)) : say("Chart.past.speak.unread", d)
            out.append(.init(id: 0, title: d, label: d, used: most, isWhole: q.complete, isReached: full, spoken: words)); end = q.resetsAt
        }
        bars = out.suffix(12).enumerated().map { i, b in var b = b; b.id = i; return b }
        let whole = bars.filter { $0.lost != nil }, n = whole.count, lost = n == 0 ? 0 : whole.reduce(0) { $0 + $1.lost! } / Double(n)
        title = n < 3 ? "" : lost < 1 ? AccountsWords.pastAll : AccountsWords.pastLost(p(lost))
    }
    private static func day(_ d: Date) -> String { d.formatted(.dateTime.day().month(.abbreviated).locale(Figures.locale)) }
}

/// The finished weeks as calm columns: how full each one got. A week that was not read to its end is open at the top, because it may have gone higher, and one nobody read has no column.
struct PastWeeks: View {
    let picture: PastPeriods, hue: Hue, cursor: ChartCursor, problem: String?, note: String?
    var hasSide = false
    private static let height: CGFloat = 84
    var body: some View {
        let p = picture, n = p.bars.count
        // Nothing finished yet, or nothing read: no card at all, unless something went wrong.
        if n == 0 { if let problem { PanelNoteLine(text: PanelWords.join([AccountsWords.failed, problem]), level: .fast) } }
        else {
            let week = { (x: Double) in p.bars[min(n - 1, max(0, Int(x * Double(n))))] }, at = cursor.at.map(week), pointed = cursor.pointed.map(week)
            Card(AccountsWords.pastWeeks) {
                VStack(alignment: .leading, spacing: 10) {
                    let line = at.map(\.reading) ?? p.title
                    // A first hover must not shift the columns down under the pointer.
                    Text(line.isEmpty ? " " : line).font(ChartType.small).foregroundStyle(at == nil ? PanelLook.quiet : .primary)
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85).accessibilityHidden(line.isEmpty)
                    let marks = [0.0, 0.5, 1].map { PlotMark(y: $0, text: PanelWords.percent(100 * $0)) }
                    let ticks = p.bars.map { TimeGraph.Tick(id: (Double($0.id) + 0.5) / Double(n), label: $0.label) }
                    GeometryReader { g in
                        let gutter = PlotRules.gutter(marks), room = LimitLine.room(g.size.width, hasSide: hasSide)
                        let width = max(0, min(g.size.width - gutter - room.side, CGFloat(max(n, 5)) * 72))
                        VStack(spacing: 8) {
                            ReplayPlot(cursor: cursor, way: .rise(n), label: { week($0).label }) {
                                HStack(alignment: .bottom, spacing: 0) {
                                    ForEach(p.bars) { b in
                                        // Replay resizes its host without rebuilding the columns.
                                        column(b).frame(minWidth: 0, maxWidth: .infinity)
                                            .opacity(pointed == nil || pointed?.id == b.id ? 1 : 0.45)
                                    }
                                }
                            }
                            .frame(height: Self.height)
                            .background { PlotRules(marks: marks, gutter: gutter) }
                            .modifier(ChartInput(cursor: cursor, stops: ticks.map(\.id), marks: [], question: say("Chart.past.question"), finding: p.title, say: { week($0).spoken }, sayRange: nil, track: .init(columns: n))).zIndex(1)
                            AxisLabels(ticks: ticks, cursor: cursor, margin: 12)
                        }
                        .frame(width: width).padding(.leading, gutter)
                    }
                    .frame(height: Self.height + 24)
                    if let note { Text(note).font(ChartType.small).foregroundStyle(PanelLook.quiet) }
                }
            } end: { ReplayButton(cursor: cursor, of: AccountsWords.pastWeeks).padding(.vertical, -6) }
        }
    }

    private func column(_ b: PastPeriods.Bar) -> some View {
        ZStack(alignment: .bottom) {
            if let u = b.used {
                let h = Self.height * u / 100
                // Grey is known unused allowance. An incomplete week has no lid.
                if b.lost != nil {
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.primary.opacity(0.08))
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hue.solid).frame(height: h)
                } else if h > 0 {
                    UnevenRoundedRectangle(bottomLeadingRadius: 5, bottomTrailingRadius: 5, style: .continuous)
                        .fill(LinearGradient(colors: [hue.solid.opacity(0.15), hue.solid], startPoint: .top, endPoint: .init(x: 0.5, y: min(1, 24 / h))))
                        .frame(height: h)
                }
            } else {
                Text(verbatim: "–").foregroundStyle(PanelLook.quiet).accessibilityHidden(true)
            }
        }
        .frame(maxWidth: 40).frame(height: Self.height, alignment: .bottom).padding(.horizontal, 4)
    }
}
