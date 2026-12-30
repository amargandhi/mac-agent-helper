import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// What agents may do here, what they have been told, and what they changed.
struct AgentsTab: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        SettingsPage {
            AskedCard()
            AccessCard()
            SettingsCard(SettingsWords.teach, note: SettingsWords.openSessions) { ToolLines() }
            ChangesCard()
            Deeper { SettingsCard(SettingsWords.tryIt) { SettingsLine(SettingsWords.tryItQuestion, icon: { LineSymbol("text.bubble") }) { CopyButton(text: SettingsWords.tryItQuestion) } }
                SettingsCard {
                TaughtLines()
                if store.taught.hasCopies { SettingsLine(SettingsWords.keptCopies, SettingsWords.teachNote, icon: { LineSymbol("folder") }) { Button(SettingsWords.showInFinder) { NSWorkspace.shared.activateFileViewerSelecting([AgentSetup.keptCopies]) } } }
            } }
        }
        .task(id: store.isWatched) { if store.isWatched { await store.taught.load() } }
    }
}
extension SetupReport.Access {
    /// Three levels. What older versions gave is no level to pick: it only holds until one is picked.
    var offered: [Level] { levels.filter { $0.id != AgentAccess.today.rawValue } }
}
/// On a Mac that had the app before there were levels: what holds now, said quietly over the three. None of them is chosen, so one can be. Gone once it is.
struct AccessCustom: View { var body: some View { InfoNote(AgentWords.custom).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).padding(.horizontal, SettingsLook.pad).padding(.vertical, 2) } }
/// One choice for every agent on this Mac.
struct AccessCard: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        if let a = store.report?.access {
            let key = SettingsStore.key("access.level")
            SettingsCard(store.field("access.level")?.title) {
                // What an earlier version gave is what holds, so it is the chosen line. It is gone once another is picked.
                if let old = a.levels.first(where: { $0.id == AgentAccess.today.rawValue && $0.id == a.level }) { ChoiceLine(old.title, old.what, isOn: true) {} }
                ForEach(a.offered) { l in ChoiceLine(l.title, l.what, isOn: a.level == l.id, isBusy: store.running.contains(key) && a.level != l.id && store.wanted == l.id) { store.wanted = l.id; Task { await store.choose(["access.level": .string(l.id)]) } } }
                if let p = store.problems[key] { ProblemNote(p).padding(.horizontal, SettingsLook.pad).padding(.bottom, 6) }
            }
        }
    }
}
/// What an agent changed in these settings last, with its own Undo, and all of them one step in.
struct ChangesCard: View {
    @Environment(SettingsStore.self) private var store
    @State private var isWhole = false
    @Environment(\.showsDeeper) private var shows
    private var list: [SetupChange] { (store.report?.changes ?? []).filter { !$0.person && $0.undoes == nil } }
    var body: some View {
        SettingsCard(SettingsWords.agentChanges) {
            if list.isEmpty { SettingsLine(SettingsWords.noChanges, icon: { LineSymbol(Part.agents.name) }) { EmptyView() } }
            ForEach(list.prefix(isWhole || shows ? 10 : 1)) { c in
                let key = "undo/" + c.id
                SettingsLine(c.fields.isEmpty ? SettingsWords.act(c.what) : c.fields.map(words).joined(separator: ", "), SettingsWords.join(Provider(rawValue: c.by)?.title ?? HelperCore.Text.safe(c.by, max: 30), When.at(c.at)), keys: [key], icon: { if let p = Provider(rawValue: c.by) { ProviderIcon(provider: p, size: PanelLook.icon) } else { LineSymbol(Part.agents.name) } }) {
                    if c.undone { Text(SettingsWords.undone).font(PanelLook.note).foregroundStyle(PanelLook.quiet) }
                    // A change without its fields can be undone only when the helper names the part that keeps its own way back.
                    else if c.undo != nil, !c.fields.isEmpty || c.service != nil && c.serviceID != nil { ActButton(SettingsWords.undo, key: key) { await store.run(key, "setup-set", ["action": "undo", "id": .string(c.id)]) } }
                }
            }
            if list.count > 1 { MoreLine(isOpen: isWhole || shows, isWhole ? SettingsWords.latestChange : SettingsWords.allChanges(min(10, list.count))) { isWhole.toggle() } }
        }
    }
    private func words(_ p: SetupChange.Part) -> String {
        let f = store.field(p.field), title = f?.title ?? HelperCore.Text.safe(p.field, max: 40)
        guard let after = p.after, let now = FieldWords.value(after, f) else { return title }
        return Beside.label(title, now)
    }
}
extension SettingsWords {
    static let latestChange = say("Settings.changes.latest")
    static func allChanges(_ n: Int) -> String { say("Settings.changes.all", n) }
}
enum FieldWords {
    /// A value as a person reads it. nil for one too long to say in a line.
    static func value(_ v: JSONValue, _ f: SetupField?) -> String? {
        func one(_ v: JSONValue) -> String? { f?.choices?.first { $0.value == v }?.title ?? v.string.map { HelperCore.Text.safe($0, max: 30) } }
        return switch v {
        case .bool(let b): b ? SettingsWords.on : SettingsWords.off
        case .number(let n): [n.formatted(), f?.unit].compactMap(\.self).joined(separator: " ")
        case .string: one(v)
        case .array(let a): a.isEmpty ? SettingsWords.none : a.count > 3 ? say("Settings.choices", a.count) : SettingsWords.list(a.compactMap(one))
        case .null: SettingsWords.none
        case .object: nil
        }
    }
}
