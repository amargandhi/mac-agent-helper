import SwiftUI
import HelperCore

/// What got done: how many chats came to something, each project as one bar by how its chats ended, and the chats behind it.
struct LookDone: View {
    let store: DashStore, picture: LookPicture
    @State private var lit: LookOutcome?
    var body: some View {
        let p = picture
        LookFrame(store) {
            // Without a report nobody knows what was done. Then the chats and projects worked on lead, and those that ended stand below, where a press opens one to rate it.
            LookFigure(value: Figures.number(p.isUntold ? p.chats : p.done), title: p.isUntold ? say("Chat.chatsMeasure") : LookWords.chatsDone, detail: [p.isUntold ? nil : DashWords.chats(p.chats), p.projects > 1 ? LookWords.projects(p.projects) : nil, p.dates])
            LookEnds(picture: p, parts: p.parts.filter { $0.chats > 0 }, isCalm: true, lit: $lit) { Figures.number($0.chats) }
        } picture: {
            LookTitle(LookWords.byProject)
            LookProjects(store: store, picture: p, lit: lit, byTokens: false)
        }
        LookBehind(store: store, ids: p.chats(of: lit, byTokens: false), lit: lit, count: p.parts.first { $0.outcome == lit ?? (p.isUntold ? .ended : .done) }?.chats)
    }
}
/// How the chats ended, each with its figure. A press lights that part in every bar, and shows its chats below.
struct LookEnds: View {
    let picture: LookPicture, parts: [LookPicture.Part]
    /// The signs are those of the bars beside them: of What got done, or of Where tokens went.
    var isCalm = false
    @Binding var lit: LookOutcome?
    let figure: (LookPicture.Part) -> String
    static var columns: [GridItem] { [GridItem(.adaptive(minimum: 260), spacing: 32)] }
    var body: some View {
        // In a small window the figure has the whole width: then two stand side by side, and the bars are seen without scrolling.
        LazyVGrid(columns: Self.columns, spacing: 0) {
            ForEach(parts) { p in
                LookEndRow(name: LookWords.outcome(p.outcome), figure: figure(p), isOn: lit == p.outcome, isQuiet: lit != nil && lit != p.outcome) { lit = lit == p.outcome ? nil : p.outcome } mark: { LookMark(outcome: p.outcome, inks: isCalm ? nil : picture.rows.filter { $0.done > 0 }.prefix(3).map(\.ink)) }
            }
        }
    }
}
/// Where the bars show what was done in the colours of its projects, its sign has them too. nil: they do not, and it has the one ink of its end.
struct LookMark: View {
    let outcome: LookOutcome, inks: [Color]?
    var body: some View {
        Group { if let inks, outcome == .done, !inks.isEmpty { HStack(spacing: 0) { ForEach(inks.indices, id: \.self) { Rectangle().fill(inks[$0]) } } } else { LookFill(slice: inks == nil ? .calm(outcome) : .end(outcome), left: 3, right: 3) } }
            .frame(width: 12, height: 12).clipShape(.rect(cornerRadius: 3, style: .continuous)).accessibilityHidden(true)
    }
}
private struct LookEndRow<Mark: View>: View {
    let name: String, figure: String, isOn: Bool, isQuiet: Bool, press: () -> Void
    @ViewBuilder let mark: Mark
    var body: some View {
        TileButton(action: press) {
            HStack(spacing: 9) { mark; Text(name).fontWeight(isOn ? .semibold : .regular).lineLimit(1); Spacer(minLength: 8); Text(figure).fontWeight(.semibold).monospacedDigit() }.frame(height: 30).opacity(isQuiet ? 0.55 : 1)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(PanelWords.join([name, figure])).accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton).accessibilityAction { press() }
    }
}
/// A bar for each project, as long as its part of the largest one. A press leads to its chats in History.
struct LookProjects: View {
    let store: DashStore, picture: LookPicture, lit: LookOutcome?, byTokens: Bool
    static func spoken(_ r: LookPicture.Row, byTokens: Bool) -> String { PanelWords.join([byTokens ? r.tokens.map(PanelWords.tokens) : DashWords.chats(r.chats)] + r.parts.map { "\(LookWords.outcome($0.outcome)): \(byTokens ? $0.tokens.map(Figures.tokens) ?? ChatWords.notKnown : Figures.number($0.chats))" }) }
    var body: some View {
        let p = picture, top = p.rows.map { byTokens ? Double($0.tokens ?? 0) : Double($0.chats) }.max() ?? 1
        VStack(alignment: .leading, spacing: 4) {
            ForEach(p.rows) { r in
                TileButton { store.showChats(.project, r.id.isEmpty ? ChatQuery.unknown : r.id, in: store.place.look.span) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(r.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text(byTokens ? r.models : r.facts).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(byTokens ? r.tokens.map(Figures.tokens) ?? ChatWords.dash : LookWords.of(r.done, r.chats)).font(.system(size: 13, weight: .semibold)).monospacedDigit().fixedSize()
                        }
                        LookBar(slices: LookPicture.slices(r, tokens: byTokens), of: top, height: 12, lit: lit)
                    }
                    .padding(.vertical, 8)
                }
                .accessibilityElement(children: .ignore).accessibilityLabel(r.name).accessibilityValue(Self.spoken(r, byTokens: byTokens)).accessibilityHint(DashWords.history).accessibilityAddTraits(.isButton)
            }
            if p.left > 0 { Text(say("Chats.more", p.left)).font(ChartType.small).foregroundStyle(PanelLook.quiet).padding(.top, 4) }
        }
    }
}
/// The chats behind an answer, and those of one end when it is lit: eight, and the rest on a press. What History can filter by, it shows whole.
struct LookBehind: View {
    let store: DashStore, ids: [String], lit: LookOutcome?, count: Int?
    static let few = 8
    @State private var isWhole = false
    var body: some View {
        let all: (ChatField, String)? = lit == .limit ? (.stop, RunStop.limit.rawValue) : nil, total = count ?? ids.count, shown = isWhole ? ids : Array(ids.prefix(Self.few))
        if !ids.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    LookTitle(lit.map { PanelWords.join([LookWords.behind, LookWords.outcome($0)]) } ?? LookWords.behind)
                    if total > shown.count { Text(LookWords.of(shown.count, total)).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit() }
                    Spacer(minLength: 8)
                    if let all, total > ids.count { Button(ChatWords.showChats(total)) { store.showChats(all.0, all.1, in: store.place.look.span) }.buttonStyle(.link) }
                    else if ids.count > shown.count { Button(ChatWords.showChats(ids.count)) { isWhole = true }.buttonStyle(.link) }
                }
                LookChats(store: store, ids: shown)
            }
            .padding(.top, 8).onChange(of: lit) { isWhole = false }
        }
    }
}
