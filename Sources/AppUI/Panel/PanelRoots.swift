import SwiftUI
import HelperCore

/// The two windows and the test models, for the app target.
@MainActor public enum AppRoots {
    public static func dashboard(_ model: AppModel) -> some View { DashboardRoot(model: model) }
    /// Before a kept window is shown again: works the page out from the latest readings, so its first frame is not the last one it had.
    public static func dashboardOpens(_ model: AppModel) { DashStore.kept(for: model).seen(true) }
    public static func settings(_ model: AppModel) -> some View { SettingsRoot(model: model) }
    /// The main window in each state, from made-up data, and the pages of a live model.
    public static var windows: [(name: String, view: AnyView)] { WatchPreview.windows + DashPreview.allCases.map { ($0.rawValue, window($0)) } }
    /// Each with the page it is a state of, and one of them made anew, for the run that presses every control.
    public static var windowNames: [(name: String, page: String)] { DashPreview.allCases.map { ($0.rawValue, $0.part.rawValue) } }
    public static func window(_ name: String) -> AnyView? { DashPreview(rawValue: name).map(window) }
    public static var panelNames: [String] { PanelPreview.allCases.map(\.rawValue) }
    public static func ringed(_ s: PanelStore) -> String? { s.cursor.map { "\($0)" } }
    private static func window(_ p: DashPreview) -> AnyView {
        let s = p.store; if p == .allProjects { return AnyView(AllProjects(chats: s.chats, chosen: nil, showsNone: true).frame(maxWidth: .infinity, maxHeight: .infinity).onAppear { withExtendedLifetime(s) {} }) }
        return AnyView(DashboardRoot(store: s, hasSidebar: p != .closed).onAppear { Renaming.shared.open = p == .renamed ? s.chats.projects.first?.key : p == .newProject ? ChatStore.newKey : p == .chatRename ? s.chats.detail.map { "chats.detail." + $0.id } : nil })
    }
    /// History in the main window, and what is done in the film of a chat that opens.
    public static var openingFilm: (view: AnyView, steps: [(name: String, run: () -> Void)]) {
        let s = DashPreview.agents.store, ids = s.chats.rows.filter { !$0.isSub && $0.fold.isEmpty && $0.rest == 0 }.map(\.id)
        return (AnyView(DashboardRoot(store: s)), [("open", { s.choose(Set(ids.prefix(1))) }), ("next", { s.choose(Set(ids.dropFirst().prefix(1))) }), ("rename", { Renaming.shared.open = s.chats.detail.map { "chats.detail." + $0.id } }), ("close", { Renaming.shared.open = nil; s.closeChat() })])
    }
    /// The main window with made-up data, for timing it.
    public static var trial: (view: () -> AnyView, pages: [String], go: (Int) -> Void) { let s = DashPreview.overview.store; return ({ AnyView(DashboardRoot(store: s)) }, DashPage.allCases.map(\.rawValue), { s.go(DashPage.allCases[$0]) }) }
    public static func pages(_ model: AppModel) -> [(name: String, view: AnyView)] { DashPart.allCases.map { p in (p.rawValue, AnyView(DashboardRoot(store: DashStore(model: model, part: p)))) } }
    public static var storageSteps: [(name: String, view: AnyView)] {
        [("first", .firstRun), ("ready", .ready), ("moving", .moving), ("down", .down)].map { (n: String, s: AppModel.PreviewState) in (n, AnyView(DashboardRoot(store: DashStore(model: .preview(s), part: .historySettings)))) }
            + [("setup-first", AnyView(SettingsRoot(model: .preview(.firstRun), tab: .setup)))]
    }
    public static var moveSheet: some View {
        let s = PreviewData.storage(home: "/Users/me")
        return MoveSheet(request: MoveRequest(stores: PreviewData.firstStorage.stores, root: s.roots[0])).environment(SettingsStore(model: .preview(.ready)))
    }
    /// `tab` is a SettingsTab raw value. An empty or unknown one leaves the tab as it is.
    public static func showSettings(tab: String) { if let t = SettingsTab.named(tab), t.home == nil { SettingsNavigator.shared.tab = t } }
    /// true: the main window has what this link names, and stands at it now. The caller shows that window.
    public static func goes(to tab: String, _ model: AppModel) -> Bool { guard let p = SettingsTab.named(tab)?.home else { return false }; let s = DashStore.kept(for: model); s.go(p); s.extras.part = SettingsTab(rawValue: tab) == nil ? tab : nil; return true }
    public static var settingsTabs: [String] { SettingsTab.window.map(\.rawValue) }
    /// Every name a link may carry, for the run that follows them all.
    public static var links: [String] { SettingsTab.allCases.map(\.rawValue) + ["backups", AppFind.iCloud, AppFind.tailscale] }
    /// The panel in each state, from made-up data.
    public static var panels: [(name: String, store: PanelStore)] { PanelPreview.allCases.map { ($0.rawValue, $0.store) } }
    /// One of them has a name open for writing, which is the whole app's to know.
    public static func drawing(panel name: String) { Renaming.shared.open = name == PanelPreview.renaming.rawValue ? PanelStore.nameKey(.account("codex/a")) : nil }
    /// By account and by Mac, one after the other, to look at the movement between them.
    public static func turn(_ s: PanelStore) { s.settle(); s.arrangement = s.arrangement == .mac ? .account : .mac }
    /// As the pointer does when it rests on the row of `openFirst`.
    public static func rest(on s: PanelStore) { if let a = s.accounts.all.first(where: { $0.id == "claude/b" }) ?? s.accounts.all.first { s.rests(on: s.stop(of: a.id)) } }
    /// An account with a graph in its card opens, or closes again: the longest way.
    public static func openFirst(_ s: PanelStore) { s.settle(); if let a = s.accounts.all.first(where: { $0.id == "claude/b" }) ?? s.accounts.all.first { s.toggle(account: a.id) } }
}

/// The panel with these facts and this layout, for the page in Settings that shapes it. Accounts open and lists unfold; nothing in it
/// reads, changes or opens anything. It follows the model while it is on screen.
public struct PanelLayoutPreview: View {
    private let model: AppModel
    @State private var store: PanelStore
    public init(model: AppModel) { self.model = model; _store = State(initialValue: PanelStore(picture: model)) }
    public var body: some View {
        PanelRoot(store: store).frame(width: PanelStore.width).fixedSize(horizontal: false, vertical: true)
            .onAppear { store.willOpen() }.onDisappear { store.didClose() }
            .onChange(of: model.panel) { store.update(animated: false) }.onChange(of: model.readAt) { store.update(animated: false) }.onChange(of: model.connection) { store.update(animated: false) }
    }
}
extension AppModel {
    /// Requests open now on the Macs that answer, without their text. With the Mac each came from, because an id is only unique on its own Mac.
    public var openNeeds: Set<String> { fleet.map { let f = PanelFacts($0); return Set(f.needs.filter { $0.by != PanelFacts.helper }.map { "\($0.mac)/\($0.id)" } + (f.asked.map { ["setup/\($0.id)"] } ?? [])) } ?? [] }
    /// The same with those of a Mac that has gone quiet, so nothing is told twice when it comes back.
    public var knownNeeds: Set<String> { openNeeds.union((fleet?.needs ?? []).filter { $0.isDue() }.map { "\($0.mac)/\($0.id)" }) }
    public func whenRefreshed(_ f: @escaping () -> Void) { onRefresh = f }
}
extension AppRoots {
    /// Twelve accounts, each with a graph in its card: the long list, to measure a pointer that goes down it.
    public static var twelve: PanelStore {
        let s = PanelPreview.byAccount.store, m = s.model; guard var f = m.fleet, let one = f.accounts.first(where: { $0.id == "claude/b" }) else { return s }; let past = m.series["usage/claude/b/5h"]
        f.accounts = (0..<12).map { i in var a = one; a.id = "claude/t\(i)"; a.displayName = "Account \(i + 1)"; if var p = past { p.id = "usage/\(a.id)/5h"; m.series[p.id] = p }; return a }; m.fleet = f; s.settle(); return s
    }
}
extension AppRoots {
    /// Where the names are in the panel, and what is open in it, for the run that presses them.
    public static func names(_ s: PanelStore) -> [(id: String, at: CGRect)] { s.names.map { (PanelStore.nameKey($0.key), $0.value) }.sorted { $0.1.minY < $1.1.minY } }
    /// The buttons that open something, by a plain name.
    public static func buttons(_ s: PanelStore) -> [String: CGRect] {
        let all: [(String, PanelStop)] = [("gear", .settings), ("dots", .more), ("eye", .awake), ("shield", .vpn), ("graph", .graphMenu), ("used", .column)]
        return s.spots.merging(Dictionary(uniqueKeysWithValues: all.compactMap { n, p in s.places[p].map { (n, $0) } })) { a, _ in a }
    }
    /// A panel of made-up data whose ways out are real, so that the gear can be pressed and its window looked at.
    public static func panel(_ name: String, links: PanelLinks) -> PanelStore? { PanelPreview.links = links; defer { PanelPreview.links = .none }; return PanelPreview(rawValue: name)?.store }
    /// How wide each state of the panel would like to be, and how wide it is. One wider part pushes every row aside.
    public static var widths: [(name: String, wants: CGFloat, has: CGFloat)] {
        PanelPreview.allCases.map { p in
            let s = p.store, v = PanelMiddle(store: s).environment(\.panelSizes, .init(isCompact: s.framePart.layout.isCompact, isShort: s.isShort)).font(PanelLook.name)
            return (p.rawValue, NSHostingController(rootView: v).sizeThatFits(in: .init(width: s.width, height: 4000)).width, s.width)
        }
    }
    public static func opened(_ s: PanelStore) -> String { "\(s.openAccount ?? "-") \(s.openPlace ?? "-") \(s.openMac ?? "-")" }
    public static func settingsButton(_ s: PanelStore) -> CGRect? { s.places[.settings] }
    /// The last thing that was pressed in a panel of made-up data, by the name of its stop.
    public static func lastPress(_ s: PanelStore) -> String? { s.pressed.map { "\($0)" } }
    public static var renaming: String? { Renaming.shared.open }
    public static func stopRenaming() { Renaming.shared.open = nil }
}
