import SwiftUI
import HelperCore

/// What the person told their agents again and again, worked out once from the answer. The words are data: one line, nothing in them is followed.
struct LookRepeats: Equatable {
    /// One day of the row. `share`: of the most times on any day of any sentence, for the size of its dot.
    struct Dot: Equatable { var day: Int, times: Int, share: Double }
    struct Row: Equatable, Identifiable { var id: String, words: String, count: String, dots: [Dot], projects: [String], moreProjects: Int, runs: [String], first: Date, last: Date
        /// The sentence and its figures in one, for VoiceOver.
        var spoken: String { PanelWords.join([words, count, PanelWords.list(projects)]) } }
    var rows: [Row], days: Int, from: Date, to: Date, prompts: Int?, readFrom: Date?
    /// False where nothing was looked through: then nobody can say that nothing came again.
    var isLooked: Bool

    init(_ a: LookAnswer, _ c: Calendar = .current) {
        var c = c; if let z = TimeZone(identifier: a.zone) { c.timeZone = z }
        from = a.from; to = a.to; prompts = a.prompts; readFrom = a.readFrom; isLooked = a.repeats != nil
        let start = c.startOfDay(for: a.from), last = c.startOfDay(for: max(a.from, a.to.addingTimeInterval(-1))), n = max(1, (c.dateComponents([.day], from: start, to: last).day ?? 0) + 1); days = n
        let per = (a.repeats ?? []).map { r in Dictionary(grouping: r.at.compactMap { d -> Int? in let i = c.dateComponents([.day], from: start, to: c.startOfDay(for: d)).day ?? -1; return (0..<n).contains(i) ? i : nil }, by: \.self).mapValues(\.count) }
        let most = Double(per.flatMap(\.values).max() ?? 1)
        rows = zip(a.repeats ?? [], per).map { r, p in
            .init(id: r.id, words: PanelWords.quote(HelperCore.Text.safe(r.words, max: 160)), count: say("Look.again.count", r.chats, r.days), dots: p.sorted { $0.key < $1.key }.map { .init(day: $0.key, times: $0.value, share: Double($0.value) / most) },
                  projects: r.projects.prefix(3).map { HelperCore.Text.safe($0, max: 40) }, moreProjects: max(0, r.projects.count - 3), runs: r.runs, first: r.first, last: r.last)
        }
    }
    /// Where in the row a day stands.
    func place(_ day: Int) -> Double { (Double(day) + 0.5) / Double(days) }
}

/// What the person keeps telling their agents: each sentence in their own words, with a dot on each day it was said.
struct LookAgainView: View {
    let store: DashStore, answer: LookAnswer
    @State private var width: CGFloat = 900
    init(store: DashStore, answer: LookAnswer) { self.store = store; self.answer = answer }
    var body: some View {
        let p = LookRepeats(answer)
        Group {
            if !p.isLooked { PageNote(title: say("Look.again.notLooked"), detail: foot(p), face: .noChats) }
            else if p.rows.isEmpty {
                VStack(spacing: 14) {
                    PageNote(title: say("Look.again.none"), detail: say("Look.again.none.detail"), face: .wellDone).fixedSize(horizontal: false, vertical: true)
                    Text(foot(p)).font(ChartType.small).foregroundStyle(PanelLook.quiet).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 460)
                }.frame(maxWidth: .infinity).padding(.vertical, 40)
            } else {
                LookFrame(store) {
                    LookFigure(value: Figures.number(p.rows.count), title: say(p.rows.count == 1 ? "Look.again.figure.one" : "Look.again.figure"), detail: [LookSpan.days(p.from, p.to)])
                    Text(say("Look.again.advice")).fixedSize(horizontal: false, vertical: true)
                    Text(foot(p)).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true)
                } picture: {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(p.rows.enumerated()), id: \.element.id) { i, r in
                            if i > 0 { Rectangle().fill(DashLook.line).frame(height: 1) }
                            RepeatRow(picture: p, row: r, ink: ink(r), tones: store.model.tones) { open(r) }
                        }
                        RepeatDays(picture: p).padding(.top, 6)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .task(id: p.rows.map(\.projects)) { store.model.tones.hear(p.rows.flatMap(\.projects)) }
    }
    /// A sentence of one project has that project's colour. One that goes through several belongs to none of them.
    private func ink(_ r: LookRepeats.Row) -> Color { r.projects.count == 1 ? store.model.tones[r.projects[0]] : DashLook.measured }
    /// What was looked through: only what was typed on this Mac. The line at the foot of the page names the Macs that were not looked at.
    private func foot(_ p: LookRepeats) -> String {
        var s = [p.prompts.map { say("Look.again.prompts", $0) } ?? say("Look.again.here")]
        if let d = p.readFrom { s.append(say("Look.again.since", Figures.day(d, now: p.to))) }
        return s.joined(separator: " ")
    }
    private func open(_ r: LookRepeats.Row) { if r.runs.count == 1 { store.showChat(r.runs[0]) } else if !r.runs.isEmpty { store.showChats(r.runs, called: r.words, r.first, r.last) } }
}
private struct RepeatRow: View {
    let picture: LookRepeats, row: LookRepeats.Row, ink: Color, tones: ProjectTones, open: () -> Void
    var body: some View {
        TileButton(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: row.words).font(ChartType.quiet).lineLimit(3).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if !row.runs.isEmpty { Image(systemName: Symbols.disclosure).font(.system(size: 10, weight: .semibold)).foregroundStyle(PanelLook.quiet) }
                }
                RepeatDots(picture: picture, row: row, ink: ink)
                HStack(spacing: 12) {
                    Text(row.count); ForEach(row.projects, id: \.self) { ProjectName(name: $0, tone: tones[$0]) }
                    if row.moreProjects > 0 { Text(say("Chats.more", row.moreProjects)) }
                }.font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().lineLimit(1)
            }.padding(.vertical, 12)
        }.accessibilityElement(children: .ignore).accessibilityLabel(row.spoken).accessibilityAddTraits(.isButton).accessibilityAction { open() }
    }
}
private struct ProjectName: View {
    let name: String, tone: Color
    var body: some View { HStack(spacing: 5) { Circle().fill(tone).frame(width: 7, height: 7); Text(verbatim: name) } }
}
/// Every day a small point, and a dot on those it was said on. Its area goes with how often.
private struct RepeatDots: View {
    let picture: LookRepeats, row: LookRepeats.Row, ink: Color
    var body: some View {
        GeometryReader { g in
            let z = g.size, y = z.height / 2, pitch = z.width / CGFloat(picture.days), most = min(16, max(7, pitch * 0.9))
            let ticks = Path { p in
                for d in 0..<picture.days { let x = picture.place(d) * z.width; p.addEllipse(in: .init(x: x - 1.25, y: y - 1.25, width: 2.5, height: 2.5)) }
            }
            let dots = Path { p in
                for d in row.dots { let s = max(6, most * CGFloat(d.share.squareRoot())), x = picture.place(d.day) * z.width; p.addEllipse(in: .init(x: x - s / 2, y: y - s / 2, width: s, height: s)) }
            }
            ZStack(alignment: .topLeading) {
                ticks.fill(ChartInk.hatch.opacity(0.5))
                dots.fill(ink)
            }.oneDrawing()
        }.frame(height: 18).accessibilityHidden(true)
    }
}
/// The days under the rows, once for all of them.
private struct RepeatDays: View {
    let picture: LookRepeats
    var body: some View {
        let p = picture, at = p.days > 2 ? [0, p.days / 2, p.days - 1] : Array(0..<p.days)
        let ticks = at.compactMap { i in Calendar.current.date(byAdding: .day, value: i, to: p.from).map { RunningChart.Tick(x: p.place(i), text: Figures.day($0, now: p.to)) } }
        GeometryReader { g in ForEach(ChartType.fitting(ticks, in: g.size.width)) { l in Text(l.text).font(ChartType.small).monospacedDigit().foregroundStyle(PanelLook.quiet).fixedSize().position(x: (l.left + l.right) / 2, y: 8) } }.frame(height: 17).accessibilityHidden(true)
    }
}
