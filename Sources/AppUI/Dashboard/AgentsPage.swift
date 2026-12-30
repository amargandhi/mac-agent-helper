import SwiftUI
import HelperCore

/// What stopped agents: how many chats an error or a limit stopped over the period, and under it every cause with the most common one first, beside the one that is chosen with its times, what was tried and its chats.
struct StoppedPage: View {
    let store: DashStore
    @State private var chosen: String?
    @State private var width: CGFloat = 900
    var body: some View {
        let p = store.agents
        Group {
            if p.isReading, p.why == nil, p.problem == nil { VStack(spacing: 0) { ForEach(0..<5, id: \.self) { _ in RowShape() } }.padding(DashLook.edge).frame(maxHeight: .infinity, alignment: .top) }
            else if p.stops.isEmpty, p.why == nil { if let e = p.problem { PageNote(title: DashWords.stopsFailed, detail: e, button: DashWords.retry) { store.retry() } } else { PageNote(title: DashWords.noStops) } }
            else {
                let one = p.stops.first { $0.id == chosen } ?? p.stops.first, isWide = width >= 900 && p.stops.count > 1
                DashScroll(widest: .infinity) {
                    if let e = p.problem { SideNote(PanelWords.join([DashWords.stopsFailed, e])) }
                    if let w = p.why { ReviewWhyCard(store: store, why: w) }
                    if one == nil, p.problem == nil { SideNote(DashWords.noStops) }
                    // One card: the errors, and beside them all that is known of the one that is chosen.
                    if let one { Card(say("Chats.stops.list")) {
                        if p.stops.count < 2 { detail(p, one) }
                        else if isWide {
                            HStack(alignment: .top, spacing: 16) { StopList(stops: p.stops, chosen: one.id) { chosen = $0 }.frame(width: min(400, (width - 2 * DashLook.edge) * 0.36)); Divider(); detail(p, one) }.fixedSize(horizontal: false, vertical: true)
                        } else { StopList(stops: p.stops, chosen: one.id, most: 4) { chosen = $0 }; Divider(); detail(p, one) }
                    } }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
    private func detail(_ p: AgentsPicture, _ one: AgentsPicture.Stop) -> some View { StopDetail(store: store, stop: one, days: p.days, now: store.clock()).id(one.id) }
}
/// The causes, each with how often it was reported and in how many chats.
private struct StopList: View {
    let stops: [AgentsPicture.Stop], chosen: String?; var most: Int?
    let pick: (String) -> Void
    var body: some View {
        let isLong = most.map { stops.count > $0 } ?? false
        if isLong { ScrollView { rows }.frame(height: CGFloat(most ?? 4) * 50 + 24).scrollBounceBehavior(.basedOnSize) } else { rows }
    }
    private var rows: some View {
        ChosenRows(chosen: chosen) {
            ForEach(stops) { s in
                ListRow(isChosen: s.id == chosen, isTop: true, spoken: PanelWords.join([s.title, DashWords.blockedTimes(s.count, s.runs)])) { pick(s.id) } icon: {
                    if let p = s.tools.first { ProviderIcon(provider: p, size: 20) } else { Image(systemName: "exclamationmark.bubble").foregroundStyle(PanelLook.quiet) }
                } name: { Text(s.title).lineLimit(most == nil ? 2 : 1).allowsHitTesting(false).help(s.text) } under: { Text(DashWords.blockedTimes(s.count, s.runs)).monospacedDigit() } end: { EmptyView() }
            }
        }
        .padding(.horizontal, -8)
    }
}
/// What is wrong, how often it was reported and in how many chats, what was tried, and those chats. What the agent wrote is one click further.
private struct StopDetail: View {
    let store: DashStore, stop: AgentsPicture.Stop, days: RunDays, now: Date
    @State private var showsText = false
    var body: some View {
        let s = stop
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                if let n = s.name { Text(n).font(ChartType.answer).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader) }
                else { Text(s.text).font(ChartType.quiet).lineLimit(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).accessibilityAddTraits(.isHeader) }
                Text(s.who).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true)
                if s.name != nil {
                    Button { Motion.run(Motion.move) { showsText.toggle() } } label: { HStack(spacing: 6) { Text(say("Chats.stops.original")); Image(systemName: Symbols.disclosure).font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(showsText ? 90 : 0)) }.font(ChartType.small).foregroundStyle(PanelLook.quiet).frame(height: 28).contentShape(.rect) }
                        .buttonStyle(.plain).accessibilityValue(showsText ? DashWords.shownNow : DashWords.hiddenNow)
                    if showsText { Text(s.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 640, alignment: .leading).transition(.opacity) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Timed { Counted(name: say("Chats.stops.times"), value: s.count); Counted(name: say("Chats.stops.met"), value: s.runs) } line: { StopTimes(id: s.id, at: s.at, days: days, now: now) }
            if let f = s.fix { Worked(fix: f, isAgain: s.after == .again) }
            if !s.chats.isEmpty { StopChats(store: store, stop: s) }
        }
        .padding(.top, 6).frame(maxWidth: .infinity, alignment: .leading)
    }
}
/// The chats it came up in, the newest first: three of them here, and all of them in History.
private struct StopChats: View {
    let store: DashStore, stop: AgentsPicture.Stop
    var body: some View {
        let lines = stop.chats.compactMap { store.chats.found[$0] }.sorted { $0.date > $1.date }.prefix(3), rest = stop.chats.count - lines.count
        VStack(alignment: .leading, spacing: 0) {
            Divider().padding(.bottom, 6)
            ForEach(Array(lines)) { l in EvidenceRow(line: l) { store.showChat(l.id) } }
            if rest > 0 { Button(lines.isEmpty ? ChatWords.showChats(rest) : say("Chats.more", rest)) { store.showChats(of: stop) }.buttonStyle(.link).frame(height: 28) }
        }
        .task(id: stop.chats) { await store.chats.look(for: stop.chats) }
    }
}
/// Figures at the left and their time line at the right. The time line begins at the same place in every card, so a day stands under itself.
struct Timed<Left: View, Line: View>: View {
    static var figures: CGFloat { 200 }
    static var gutter: CGFloat { 22 }
    @ViewBuilder let figures: Left
    @ViewBuilder let line: Line
    var body: some View {
        HStack(alignment: .top, spacing: 20) { HStack(alignment: .top, spacing: 12) { figures }.frame(width: Timed.figures, alignment: .leading); line.frame(maxWidth: .infinity, alignment: .leading) }
    }
}
/// Each report on its time, added up. Of fewer than five the count beside it says all there is to see.
private struct StopTimes: View {
    let id: String, at: [Date], days: RunDays, now: Date
    @State private var cursor = ChartCursor()
    var body: some View {
        let m = MarkedDays(days, now: now), x = at.compactMap(m.place)
        if x.count >= ReviewWhy.enough {
            RunningChart(id: "stop." + id, lines: [.init(id: "all", name: say("Chats.stops.times"), colour: ChartInk.aim, points: RunningLine.adding(x.map { ($0, 1) } + [(1, 0)]))], caption: "", ticks: m.ticks, question: say("Chats.stops.added"), finding: Figures.number(x.count), height: 64, showsFigure: false, showsReplay: false, isCount: true, gutter: Timed<EmptyView, EmptyView>.gutter, showsNames: false,
                         figure: { Figures.number(Int($0)) }, time: m.time, marks: x.map { x in .init(x: x, dot: AnyView(Circle().fill(ChartInk.aim).stroke(Look.ground, lineWidth: 1).frame(width: 7, height: 7))) }, cursor: cursor)
        }
    }
}
struct Counted: View {
    let name: String, value: Int
    /// Two of them side by side in the column of figures, and a long name on two lines.
    var body: some View { VStack(alignment: .leading, spacing: 2) { CountingText(Figures.number(value), value: Double(value)).font(ChartType.figure).fixedSize(); Text(name).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(2).fixedSize(horizontal: false, vertical: true) }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine) }
}
/// What an agent did about it. When the error came back after that, it does not say that it worked.
private struct Worked: View {
    let fix: String, isAgain: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(say(isAgain ? "Chats.stops.tried" : "Chats.stops.fixed")).font(ChartType.small).foregroundStyle(PanelLook.quiet)
            Text(fix).textSelection(.enabled)
        }
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 640, alignment: .leading).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.primary.opacity(0.045), in: .rect(cornerRadius: 8, style: .continuous)).accessibilityElement(children: .combine)
    }
}
/// The days of a period as a line: where a moment stands, and the name of each day in the middle of it.
struct MarkedDays {
    let count: Int, step: Int
    private let now: Date, days: [Date]      // days: when each begins, and the end of the last. A day is not always 24 hours long
    init(_ d: RunDays, now: Date, _ c: Calendar = .current) {
        let q = ReviewWhy.query(d, mac: nil), from = q.range(now, c).lowerBound, n = max(1, q.span.days); count = n; step = n <= 7 ? 1 : n <= 31 ? 7 : max(1, n / 4); self.now = now
        days = (0...n).map { c.date(byAdding: .day, value: $0, to: from) ?? from.addingTimeInterval(86400 * Double($0)) }
    }
    /// nil: outside the period.
    func place(_ d: Date) -> Double? {
        guard let i = days.lastIndex(where: { $0 <= d }), i < count else { return nil }
        return (Double(i) + d.timeIntervalSince(days[i]) / max(1, days[i + 1].timeIntervalSince(days[i]))) / Double(count)
    }
    func time(_ x: Double) -> String {
        let at = min(max(0, x), 1) * Double(count), i = min(count - 1, Int(at)); return PanelWords.when(min(now, days[i].addingTimeInterval((at - Double(i)) * days[i + 1].timeIntervalSince(days[i]))), now: now)
    }
    private func day(_ i: Int) -> Date { days[i] }
    var ticks: [RunningChart.Tick] {
        let style = Date.FormatStyle(locale: Figures.locale)
        return count < 2 ? [] : stride(from: 0, to: count, by: step).map { i in .init(x: (Double(i) + 0.5) / Double(count), text: day(i).formatted(step == 1 ? style.weekday(.abbreviated) : style.day().month(.abbreviated))) }
    }
}
struct Chip: View {
    let title: String; var count: Int?; let isOn: Bool, pick: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        Button(action: pick) {
            HStack(spacing: 5) { Text(title); if let count { Text(count.formatted()).foregroundStyle(isOn ? .primary : PanelLook.quiet) } }.font(PanelLook.note.weight(isOn ? .semibold : .regular)).lineLimit(1).fixedSize()
                .padding(.horizontal, 11).frame(height: 26).background(isOn ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.primary.opacity(0.06)), in: .capsule)
                .overlay { Capsule().strokeBorder(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(contrast == .increased ? 0.5 : 0)), lineWidth: 1) }.contentShape(.capsule)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
/// What else is known of the agent that is picked, right under its row. A second press on the row closes it.
struct RunMore: View {
    let store: DashStore, detail: RunDetail
    var body: some View {
        let d = detail
        VStack(alignment: .leading, spacing: 10) {
            if let a = Optional(PanelWords.join([d.agent?.route, d.about])), !a.isEmpty { Text(a).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
            // On Overview it stands in half the width of the page, so the figures may take a second line.
            ChartFlow(spacing: 20, line: 8) {
                ForEach(d.facts.filter { ![DashWords.processNumber, DashWords.processStarted].contains($0.id) && $0.value != DashWords.unknown }) { Fact(name: $0.id, value: $0.value) }
                if let a = d.agent { if a.pid != nil { Button(PanelWords.openApp(a.host)) { store.open(a) }.fixedSize() } else { Button(DashWords.showMac(a.mac)) { store.open(mac: a.macID) }.fixedSize() } }
            }
            .help(d.facts.map { "\($0.id): \($0.value)" }.joined(separator: "\n"))
            if d.agent?.pid != nil, let h = store.failedToOpen { PanelNoteLine(text: "\(PanelWords.appNotOpened(h)). \(DashWords.chooseChat)", level: .fast) }
        }
        .font(ChartType.small).padding(.leading, 42).padding(.trailing, 8).padding(.top, 4).padding(.bottom, 12).frame(maxWidth: .infinity, alignment: .leading)
    }
    private struct Fact: View {
        let name: String, value: String
        var body: some View { VStack(alignment: .leading, spacing: 2) { Text(name).foregroundStyle(PanelLook.quiet).lineLimit(1); Text(value).font(.system(size: 13)).monospacedDigit().lineLimit(1).truncationMode(.middle).textSelection(.enabled) }.accessibilityElement(children: .combine) }
    }
}
