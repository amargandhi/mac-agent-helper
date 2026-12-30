import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// One line for each tool: ready, or one button that puts everything it lacks in place.
struct ToolLines: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let t = store.taught
        if let p = t.problem { ProblemNote(p).padding(.horizontal, SettingsLook.pad).padding(.vertical, 8) }
        else if let all = t.pieces {
            let tools = Provider.allCases.filter { p in all.contains { $0.tools.contains(p) } }
            if tools.isEmpty { SettingsLine(SettingsWords.noTools, icon: { LineSymbol(Part.agents.name) }) { EmptyView() } }
            ForEach(tools, id: \.self) { p in
                let mine = t.toAdd.filter { $0.tools.contains(p) }, old = mine.allSatisfy { $0.state == .old }, busy = !mine.isEmpty && mine.contains { t.busy.contains($0.id) }
                SettingsLine(p.title, mine.isEmpty ? AgentWords.ready : old ? SettingsWords.oldWording : AgentWords.parts(mine.count), icon: { ProviderIcon(provider: p, size: PanelLook.icon) }) {
                    if busy { ProgressView().controlSize(.mini) } else if mine.isEmpty { DoneMark(SettingsWords.installed) }
                    else { Button(old ? SettingsWords.update : AgentWords.setUp) { Task { await t.install(mine) } }.fixedSize().accessibilityLabel("\(old ? SettingsWords.update : AgentWords.setUp) \(p.title)") }
                }
                ForEach(mine) { x in if let f = t.problems[x.id] { ProblemNote(f).padding(.leading, SettingsLook.toText).padding(.trailing, SettingsLook.pad).padding(.bottom, 6) } }
            }
        } else { WaitLine(SettingsWords.checkingPieces) }
    }
}
enum AgentWords {
    static let ready = say("Connect.agents.ready"), setUp = say("Connect.agents.setUp"), custom = say("Agents.before")
    static func parts(_ n: Int) -> String { say("Connect.agents.parts", n) }
}
/// One line for each piece, with its exact text one click away. The set-up and the Agents page both show it.
struct TaughtLines: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let t = store.taught
        if let p = t.problem { ProblemNote(p).padding(.horizontal, SettingsLook.pad).padding(.vertical, 8) }
        else if let all = t.pieces {
            if all.isEmpty { SettingsLine(SettingsWords.noTools, icon: { LineSymbol(Part.agents.name) }) { EmptyView() } }
            ForEach(Array(all.enumerated()), id: \.element.id) { i, p in PieceLine(piece: p).arrives(i, id: "taught.\(p.id)") }
        } else { WaitLine(SettingsWords.checkingPieces) }
    }
}
private struct PieceLine: View {
    let piece: AgentPiece
    @Environment(SettingsStore.self) private var store
    @State private var showsText = false
    @State private var asksToRemove = false
    private var title: String { piece.kind == .skill && !piece.tools.isEmpty ? say("Settings.piece.skillOf", piece.tools.map(\.title).joined(separator: "/")) : SettingsWords.piece(piece.kind) }
    private var spoken: String { "\(title), \(SettingsWords.tools(piece.tools))" }
    private var detail: String {
        switch piece.state {
        case .old: piece.isAstray ? SettingsWords.astray : piece.kind == .startHook ? SettingsWords.hookOld : SettingsWords.oldWording
        case .shadowed: SettingsWords.overrideWins
        default: SettingsWords.pieceDetail(piece.kind)
        }
    }
    var body: some View {
        let t = store.taught
        VStack(alignment: .leading, spacing: 0) {
            SettingsLine(title, detail, level: piece.state == .old ? .fast : .calm, icon: { icons }) {
                HStack(spacing: 8) {
                    if t.busy.contains(piece.id) { ProgressView().controlSize(.mini) } else { state }
                    MoreMenu(spoken) {
                        Button(SettingsWords.exactText) { showsText = true }
                        if piece.state == .installed || piece.state == .old { Button(SettingsWords.removeMenu) { asksToRemove = true } }
                    }
                    .keyboardPopover(isPresented: $showsText, arrowEdge: .trailing) { ExactText(piece: piece) }
                }
            }
            if let p = t.problems[piece.id] { ProblemNote(p).padding(.leading, SettingsLook.toText).padding(.trailing, SettingsLook.pad).padding(.bottom, 6) }
            if piece.kind == .startHook, piece.tools == [.codex], piece.state == .installed { Text(SettingsWords.trustHook).font(PanelLook.note).foregroundStyle(PanelLook.quiet).padding(.leading, SettingsLook.toText).padding(.bottom, 6) }
        }
        .confirmationDialog(SettingsWords.undoTitle(piece.kind, piece.tools), isPresented: $asksToRemove) {
            Button(SettingsWords.undoButton) { Task { await t.remove(piece) } }
        } message: { Text(SettingsWords.undoBody) }
    }
    private var icons: some View {
        ZStack {
            if piece.tools.count == 1 { ProviderIcon(provider: piece.tools[0], size: PanelLook.icon) }
            else { ProviderIcon(provider: piece.tools[0], size: 15).offset(x: -4, y: -4); ProviderIcon(provider: piece.tools[1], size: 15).offset(x: 4, y: 4) }
        }
        .frame(width: PanelLook.icon, height: PanelLook.icon).accessibilityElement(children: .ignore).accessibilityLabel(SettingsWords.tools(piece.tools))
    }
    @ViewBuilder private var state: some View {
        switch piece.state {
        case .installed: DoneMark(SettingsWords.installed)
        case .own, .shadowed: Text(piece.state == .own ? SettingsWords.ownWords : SettingsWords.leftAlone).font(PanelLook.note).foregroundStyle(PanelLook.quiet)
        case .missing, .old: Button(piece.state == .old ? SettingsWords.update : SettingsWords.install) { Task { await store.taught.install([piece]) } }.fixedSize().accessibilityLabel("\(piece.state == .old ? SettingsWords.update : SettingsWords.install) \(spoken)")
        }
    }
}
/// A tick and a word, so neither colour nor shape says it alone.
struct DoneMark: View {
    let text: String, isNews: Bool
    /// `isNews`: something was just finished or proved. What simply works, day after day, has its tick in ink.
    init(_ t: String, isNews: Bool = true) { text = t; self.isNews = isNews }
    var body: some View { Label(text, systemImage: Symbols.chosen).labelStyle(.titleAndIcon).font(PanelLook.note).foregroundStyle(isNews ? AnyShapeStyle(Look.good) : AnyShapeStyle(PanelLook.quiet)).fixedSize().transition(.opacity) }
}
private struct ExactText: View {
    let piece: AgentPiece
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(SettingsWords.destination(ShortPath.of(piece.place.path(percentEncoded: false)))).font(PanelLook.note).foregroundStyle(PanelLook.quiet).textSelection(.enabled); Spacer(minLength: 8); CopyButton(text: piece.text) }
            ScrollView { Text(piece.text).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 260)
        }
        .padding(14).frame(width: 440)
    }
}
