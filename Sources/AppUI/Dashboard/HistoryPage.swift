import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Is everything safe? The answer first, then where and how much. The rest when somebody asks.
/// It has the column, the head and the cards of History Settings, so going from one to the other moves nothing.
struct HistoryPage: View {
    let store: DashStore
    var body: some View {
        let p = store.history
        SettingsPage {
            if let o = p.own { OwnCopiesPart(store: store, own: o, line: store.reads.copies?.value, problem: p.ownProblem) }
            else if let e = p.ownProblem { SettingsCard(DashWords.agentHistory) { PanelNoteLine(text: PanelWords.join([DashWords.copiesFailed, e]), level: .fast).padding(.horizontal, SettingsLook.pad).padding(.vertical, 8) } }
            if !p.copies.isEmpty || p.silent != nil { OtherCopies(copies: p.copies, silent: p.silent) }
            if p.copies.isEmpty, p.own == nil, p.ownProblem == nil { InfoNote(DashWords.noCopies).padding(.horizontal, SettingsLook.pad) }
        }
        .environment(store.settings)      // the lines of the cards ask it for their own errors
    }
}
extension OwnCopies {
    /// What stands under the head: when the next save is while all is well, and otherwise what the helper says.
    func head(_ r: HistoryReport?, _ time: (Date) -> String) -> (title: String, detail: String) {
        guard r?.state == "checked", isOn, !isPaused else { return (state, message) }
        return (r?.lastChecked.map { ChatWords.saved(time($0)) } ?? state, r?.next.map { SettingsWords.nextCopy(time($0)) } ?? "")
    }
}
/// This Mac's copies of chats. Choosing what to keep, and where, stays in Settings.
private struct OwnCopiesPart: View {
    let store: DashStore, own: OwnCopies, line: HistoryReport?, problem: String?
    @AppStorage("history.saved.more") private var isMore = false
    var body: some View {
        let o = own, isBusy = store.actions.busy.contains("copies"), wrong = store.actions.problem["copies"] ?? problem, calm = o.notes.filter { $0.level <= .calm }
        let head = o.head(line) { PanelWords.when($0, now: store.clock()) }
        VStack(alignment: .leading, spacing: 6) {
            NowHeader(o.symbol ?? Part.backups.name, head.title, head.detail, level: o.level) { EmptyView() }
            if let v = o.progress { ProgressView(value: v).controlSize(.small).accessibilityLabel(o.state).underHeader() }
            if let e = wrong { PanelNoteLine(text: e, level: .fast).textSelection(.enabled).underHeader() }
            ForEach(o.notes.filter { $0.level > .calm }) { PanelNoteLine(text: $0.text, level: $0.level).textSelection(.enabled).underHeader() }
        }
        SettingsCard {
            SettingsLine(o.place ?? DashWords.noFolder, o.size, icon: { LineSymbol(line?.place?.kind == "network" ? Symbols.networkDrive : "folder") }) {
                Button(DashWords.openStorage) { store.openSettings("storage") }.buttonStyle(.link).fixedSize()
            }
            if !o.facts.isEmpty || !calm.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    FoldRow(title: ChatWords.more, detail: "", symbol: "list.bullet", isOpen: isMore) { isMore.toggle() }
                    if isMore {
                        VStack(alignment: .leading, spacing: 10) { FactGrid(facts: o.facts.map { .init(id: $0.id, value: $0.value) }); ForEach(calm) { InfoNote($0.text) } }
                            .textSelection(.enabled).padding(.leading, SettingsLook.toText).padding(.trailing, SettingsLook.pad).padding(.top, 2).padding(.bottom, 10).transition(.opacity)
                    }
                }
            }
            // The one used most stands last, where the button of History Settings stands.
            CardFoot {
                if !o.isOn { Button(DashWords.chooseCopies) { store.openSettings("storage") } }
                else {
                    Button(o.isPaused ? DashWords.resume : DashWords.pause) { store.copies(o.isPaused ? "resume" : "pause") }.help(DashWords.pauseHelp)
                    if o.canCopy { Button(DashWords.copyNow) { store.copies(nil) } }
                }
            }
            .disabled(isBusy)
        }
    }
}
/// A card for each Mac. A line has words under it only when there is more to say than its time.
private struct OtherCopies: View {
    let copies: [HistoryPicture.Copy], silent: String?
    var body: some View {
        let macs = copies.reduce(into: [String]()) { a, c in if !a.contains(c.mac) { a.append(c.mac) } }
        VStack(alignment: .leading, spacing: 14) {
            if !macs.isEmpty { Text(DashWords.otherCopies).font(.headline).padding(.horizontal, SettingsLook.pad).accessibilityAddTraits(.isHeader) }
            ForEach(macs, id: \.self) { m in SettingsCard(m) { ForEach(copies.filter { $0.mac == m }) { CopyLine(copy: $0) } } }
            if let silent { InfoNote(silent).padding(.horizontal, SettingsLook.pad) }
        }
    }
}
/// The time stays whole at the right edge, and a long message goes on under the name.
private struct CopyLine: View {
    let copy: HistoryPicture.Copy
    var body: some View {
        let c = copy
        HStack(spacing: 10) {
            LineSymbol(c.part.name).frame(width: PanelLook.icon)
            VStack(alignment: .leading, spacing: 1) {
                Text(c.title).font(PanelLook.name).lineLimit(2)
                ForEach(c.level > .old ? c.details : [], id: \.self) { t in
                    if c.level > .calm { PanelNoteLine(text: t, level: c.level) } else { Text(t).font(PanelLook.note).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
                }
            }
            Spacer(minLength: 12)
            Text(c.value).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize()
        }
        .frame(minHeight: 30).padding(.horizontal, SettingsLook.pad).padding(.vertical, 5)
        .help(c.details.joined(separator: "\n")).accessibilityElement(children: .combine)
    }
}
