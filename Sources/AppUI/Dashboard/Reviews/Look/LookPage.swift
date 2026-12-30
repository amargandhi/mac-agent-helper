import SwiftUI
import HelperCore

/// Look back: a question, one press, and an answer from the counted chats with one picture and the chats behind it. It works with saving off and nothing set up.
struct LookPage: View {
    let store: DashStore
    var body: some View {
        let l = store.look, topic = store.place.look.topic
        if topic == .before { DashScroll { LookQuestions(store: store); LookBeforeView(store: store) } }
        else if let a = l.answer {
            // Nothing in the period: say so, and offer a longer one.
            if a.chats == 0, a.models == nil, a.repeats == nil, !l.isReading, topic.question == .done { note(LookNothing(store: store, answer: a)) }
            else {
                DashScroll {
                    LookQuestions(store: store)
                    if let e = l.problem { PanelNoteLine(text: PanelWords.join([ChatWords.failed, l.isOlder ? LookWords.older : e]), level: .fast) }
                    Group {
                        switch topic {
                        case .done: LookDone(store: store, picture: picture(a))
                        case .tokens: LookTokens(store: store, picture: picture(a, byTokens: true))
                        case .circles: LookCircles(store: store, picture: picture(a))
                        case .model: LookModelsView(store: store, answer: a, usage: l.usage)
                        case .again: LookAgainView(store: store, answer: a)
                        case .before: EmptyView()
                        }
                        LookCover(store: store, answer: a)
                    }
                    // The last answer stays while the next one is read, and is quieter for so long.
                    .opacity(l.isOld ? 0.5 : 1).allowsHitTesting(!l.isOld).moves(Motion.fade, value: l.isOld)
                }
            }
        }
        else if l.problem != nil { note(LookProblem(store: store)) }
        else { DashScroll { LookQuestions(store: store); LookWaiting() } }
    }
    private func picture(_ a: LookAnswer, byTokens: Bool = false) -> LookPicture { LookPicture(a, ink: { store.model.tones[$0] }, byTokens: byTokens) }
    private func note(_ n: some View) -> some View { VStack(spacing: 0) { LookQuestions(store: store).padding(.top, DashLook.edge).modifier(PageWidth()); n.frame(maxWidth: .infinity, maxHeight: .infinity) } }
}

/// The questions side by side, as the projects are in History. The one that is asked has the accent.
struct LookQuestions: View {
    let store: DashStore
    var body: some View {
        // The questions are one row at every size, so none of them jumps. Where the menus do not fit beside it they stand under it, and a row that is still too long can be moved.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { chips; Spacer(minLength: 0); menus }
            VStack(alignment: .leading, spacing: 8) { ViewThatFits(in: .horizontal) { chips; ScrollView(.horizontal) { chips }.scrollIndicators(.never) }; menus }
        }
    }
    private var chips: some View {
        HStack(spacing: 8) { ForEach(LookTopic.allCases) { t in LookChip(title: LookWords.question(t), isOn: store.place.look.topic == t) { store.look.pick(t) } } }
            .accessibilityElement(children: .contain).accessibilityLabel(LookWords.questions)
    }
    /// What the answer is about stands with it. In the toolbar the period had no room in a language with long names.
    private var menus: some View {
        HStack(spacing: 12) { LookProjectMenu(store: store); LookPeriod(store: store) }.frame(height: 30)
    }
}
private struct LookChip: View {
    let title: String, isOn: Bool, press: () -> Void
    @State private var isUnder = false
    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        Button(action: press) {
            // The room is that of the heavier letters, so no question moves when another is asked.
            Text(title).fontWeight(.semibold).hidden().overlay { Text(title).fontWeight(isOn ? .semibold : .medium) }.font(.system(size: 13)).lineLimit(1).padding(.horizontal, 13).frame(height: 30)
                .background(isOn ? AnyShapeStyle(.tint.opacity(scheme == .dark ? 0.26 : 0.14)) : AnyShapeStyle(.primary.opacity(isUnder ? 0.09 : 0.045)), in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(.plain).onHover { isUnder = $0 }.focused($isFocused).focusEffectDisabled()
        .overlay { Capsule().strokeBorder(.tint, lineWidth: 2).opacity(isFocused ? 1 : 0) }.overlay { Capsule().strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0)) }
        .moves(Motion.quick, value: isOn).accessibilityLabel(title).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The figure at the left and the picture at the right. Where the page is under 860 the picture stands below.
struct LookFrame<Figure: View, Picture: View>: View {
    let store: DashStore?, figure: Figure, picture: Picture
    /// `store`: with it the button that hands the facts to an agent stands under the figure, with its words. In the toolbar it had no room beside the four parts.
    init(_ store: DashStore? = nil, @ViewBuilder figure: () -> Figure, @ViewBuilder picture: () -> Picture) { self.store = store; self.figure = figure(); self.picture = picture() }
    var body: some View {
        TwoParts(least: 860 - 2 * DashLook.edge, share: 0.33, gap: 32, isEven: false) {
            VStack(alignment: .leading, spacing: 18) { figure; if let store { LookCopy(store: store) } }.frame(maxWidth: .infinity, alignment: .topLeading)
            VStack(alignment: .leading, spacing: 14) { picture }.frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .padding(.top, 14).padding(.bottom, 12).monospacedDigit()
    }
}
/// The very large figure, what it counts and over which time, with MAH beside it. He looks at the chats once after the window opened, and is glad where there is something to be glad about.
struct LookFigure: View {
    let value: String, title: String; var detail: [String?] = [], line: String?, note: String?, isGlad = false
    /// `detail`: short facts, none of them broken in itself. `line`: a sentence.
    /// A date stays whole: where words have no gaps the line would end anywhere.
    static func whole(_ s: String) -> String { s.unicodeScalars.contains { $0.value > 0x2E7F } ? s.map(String.init).joined(separator: "\u{2060}") : s.replacing(" ", with: "\u{a0}") }
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(value).font(.system(size: 42, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.5)
                Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                let all = PanelWords.join(detail.map { $0.map(Self.whole) }); if !all.isEmpty { Text(all).accessibilityLabel(PanelWords.join(detail)).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
                if let line { Text(line).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
                if let note { Text(note).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
            }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            // He reads once, the first time an answer stands here, and is glad where nothing went round in circles.
            LiveFace(isGlad ? .wellDone : .reads(3), side: 52, toward: .init(dx: 1, dy: 0), once: isGlad ? "look.glad" : "look").padding(.top, 8)
        }
    }
}
/// A heading inside an answer, as on the usage page.
struct LookTitle: View { let s: String; init(_ s: String) { self.s = s }
    var body: some View { Text(s).font(.headline).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader) } }

/// What the answer rests on, in one quiet line: how far each Mac was read, that chats count whole, and what is not known.
struct LookCover: View {
    let store: DashStore, answer: LookAnswer
    static func words(_ a: LookAnswer, fleet: FleetSnapshot?, now: Date) -> String {
        func name(_ m: FactCoverage.MacPart) -> String { HelperCore.Text.safe(fleet?.macs.first { $0.id == m.mac }?.title ?? m.title, max: 24) }
        var here: [FactCoverage.MacPart] = [], out: [String] = []
        for m in a.coverage.macs { if let f = fleet?.macs.first(where: { $0.id == m.mac }), f.state == .live || f.id == fleet?.me { here.append(m) } else { out.append(m.to.map { say("Chats.foot.last", name(m), PanelWords.when($0, now: now)) } ?? ChatWords.macBehind(name(m), nil)) } }
        if let to = here.compactMap(\.to).min(), !here.isEmpty { out.insert(say("Chats.foot.last", Figures.list(here.map(name)), PanelWords.when(to, now: now)), at: 0) }
        for m in here where !m.complete { out.append(say("Chats.foot.partly", name(m))) }
        for m in a.notLooked ?? [] { out.append(say("Look.notLooked", HelperCore.Text.safe(m.title, max: 24))) }
        if a.question != .again, a.question != .tokens { out.append(LookWords.whole) }
        if a.notCounted > 0 { out.append(ChatWords.notCounted(a.notCounted)) }
        return PanelWords.join(out)
    }
    var body: some View { Text(Self.words(answer, fleet: store.model.fleet, now: store.clock())).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.top, 10) }
}
private struct LookNothing: View {
    let store: DashStore, answer: LookAnswer
    var body: some View {
        // In the first minutes the chats are still being read: then nobody knows that there are none, and he is reading.
        if let m = answer.coverage.macs.first(where: { !$0.complete && ($0.mac == store.model.fleet?.me || $0.to != nil) }) { PageNote(title: PanelWords.reading, detail: ChatWords.macPartly(HelperCore.Text.safe(m.title, max: 24)), face: .reads(3)) }
        else { nothing }
    }
    @ViewBuilder private var nothing: some View {
        let next = LookPlace.periods.first { $0 > store.place.look.days }
        PageNote(title: ChatWords.none, button: next.map(LookWords.longer), face: .noChats) { if let next { store.look.pick(days: next) } }
    }
}
private struct LookProblem: View {
    let store: DashStore
    var body: some View { let l = store.look; PageNote(title: l.isOlder ? LookWords.older : ChatWords.failed, detail: l.isOlder ? nil : l.problem, button: l.isOlder ? nil : DashWords.retry, face: l.isOlder ? .noChats : nil) { store.retry() } }
}
/// The shape of an answer while the first one is on its way.
private struct LookWaiting: View {
    @State private var isShown = false
    var body: some View {
        LookFrame { VStack(alignment: .leading, spacing: 14) { bar(120, 34); bar(170, 10); bar(130, 10) }.opacity(isShown ? 1 : 0) } picture: { ForEach(0..<5, id: \.self) { _ in RowShape() } }
            .task { try? await Task.sleep(for: .milliseconds(150)); isShown = true }.accessibilityElement(children: .ignore).accessibilityLabel(PanelWords.reading)
    }
    private func bar(_ w: CGFloat, _ h: CGFloat) -> some View { RoundedRectangle(cornerRadius: min(8, h / 2)).fill(.primary.opacity(0.1)).frame(width: w, height: h) }
}

// MARK: What it is about, and handing it on

struct LookPeriod: View {
    let store: DashStore
    var body: some View {
        // Two models have times of their own, and an old job is looked for in all of them.
        if ![.model, .before].contains(store.place.look.topic) { Picker(DashWords.period, selection: Binding(get: { store.place.look.days }, set: { store.look.pick(days: $0) })) { ForEach(LookPlace.periods, id: \.self) { Text(LookWords.days($0)).tag($0) } }.pickerStyle(.menu).buttonStyle(.borderless).labelsHidden().fixedSize().help(DashWords.period) }
    }
}
struct LookProjectMenu: View {
    let store: DashStore
    var body: some View {
        let chosen = store.place.look.project, all = store.look.projectNames(with: chosen)
        if !all.isEmpty, store.place.look.topic != .before {
            Picker(ChatWords.field(.project), selection: Binding(get: { chosen }, set: { store.look.pick(project: $0) })) { Text(LookWords.allProjects).tag(String?.none); Divider(); ForEach(all, id: \.self) { Text(ChatClean.project($0)).tag(String?.some($0)) } }.pickerStyle(.menu).buttonStyle(.borderless).labelsHidden().fixedSize().help(ChatWords.field(.project))
        }
    }
}
/// Copies the request for an agent. It holds the question, the commands and IDs, and no word of a chat.
struct LookCopy: View {
    let store: DashStore
    @State private var copied: Task<Void, Never>?
    @State private var isCopied = false
    var body: some View {
        // An old job is looked for by the person, so there is no request to give away.
        if store.place.look.topic != .before {
            Button(isCopied ? DashWords.copied : LookWords.copy, systemImage: isCopied ? Symbols.chosen : "sparkles") {
                store.look.copyRequest(); copied?.cancel(); isCopied = true; AccessibilityNotification.Announcement(ChatWords.requestCopied).post()
                copied = Task { try? await Task.sleep(for: .seconds(3)); if !Task.isCancelled { isCopied = false } }
            }
            .labelStyle(.titleAndIcon).fixedSize().help(isCopied ? ChatWords.requestCopied : LookWords.copyHelp).disabled(store.look.request == nil)
        }
    }
}
extension LookStore {
    /// What can be chosen: the projects of the last answer to all of them, and what History knows of the week.
    func projectNames(with chosen: String?) -> [String] {
        var out = (answer?.project == nil ? answer?.projects ?? [] : []).map(\.id).filter { !$0.isEmpty }
        for n in dash.chats.projectNames + dash.chats.reads.folderNamesOfWeek + [chosen].compactMap(\.self) where !out.contains(n) { out.append(n) }
        return Array(out.prefix(30))
    }
}
extension ChatReads { var folderNamesOfWeek: [String] { (projects[ChatStore.week]?.value).map { $0.projects.filter { !$0.archived }.map(\.name) + $0.folders.map(\.name) } ?? [] } }
