import SwiftUI
import HelperCore
import struct SwiftUI.Text

struct SettingsRoot: View {
    let model: AppModel
    @State private var navigator: SettingsNavigator
    @State private var store: SettingsStore

    /// Follows `SettingsNavigator.shared`, so the panel can switch the tab of a window that is already open.
    init(model: AppModel) {
        let s = SettingsStore(model: model); s.isWindowSeen = { [weak model] in model?.isSettingsHidden != true }
        self.init(store: s, navigator: .shared)
    }
    /// Opens at one tab with its own navigation, for pictures.
    init(model: AppModel, tab: SettingsTab) { self.init(store: SettingsStore(model: model), navigator: SettingsNavigator(tab: tab)) }
    init(store: SettingsStore, navigator: SettingsNavigator) { model = store.model; _navigator = State(initialValue: navigator); _store = State(initialValue: store) }

    /// The least window is 640 by 460 with the tabs in it, which leaves 372 for the page. Asking for more centres the page, and the window cuts its top and end.
    static let least = CGSize(width: 640, height: 340)
    /// The tabs stand in the window's toolbar: `SettingsTabs`.
    var body: some View { SettingsDetail(store: store, navigator: navigator, tab: navigator.tab).frame(minWidth: Self.least.width, minHeight: Self.least.height) }
}
/// One page of the settings with everything it needs to work. The Settings window shows it under its tabs, and the main window on the page it is about.
struct SettingsDetail: View {
    let store: SettingsStore, navigator: SettingsNavigator, tab: SettingsTab
    /// The main window says by itself that the helper does not answer.
    var saysDown = true
    private var model: AppModel { store.model }

    var body: some View {
        let isOld = store.isDown && !tab.worksAlone
        // Nothing has been read yet: the way back stands alone, not over a page of empty lines.
        let isBare = saysDown && isOld && store.report == nil && !store.system.helperBlocked
        Group { if isBare { HelperDownCard(isAlone: true) } else { page.disabled(isOld).opacity(isOld ? 0.55 : 1).moves(Motion.fade, value: isOld) } }.safeAreaInset(edge: .top, spacing: 0) {
            if isBare { EmptyView() } else if store.isDown { if saysDown { HelperDownCard().frame(maxWidth: 600).padding(.horizontal, 24).padding(.vertical, 8) } }
            else if let p = store.configProblem ?? store.reportProblem { HStack { ProblemNote(p); Spacer(); Button(SettingsWords.tryAgain) { Task { await store.reload() } } }.frame(maxWidth: 600).padding(.horizontal, 24).padding(.vertical, 8) }
        }
        // Give a new page a neutral starting point. Never end an edit in the toolbar or another window.
        .background(alignment: .topLeading) { PageKeyboardStart() }
        .id(tab)
        .environment(store).environment(navigator)
        .task(id: Reading(isLive: model.connection == .live, isWatched: store.isWatched)) {
            guard store.isWatched || model.isPreview else { return }
            await store.reload(); await store.system.load()
        }
        .onChange(of: store.me?.setup) { if store.isWatched { Task { await store.catchUp() } } }      // an agent or the other window changed something
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in if store.isWatched { Task { await store.system.load() } } }      // back from System Settings
    }
    /// Read again when the helper comes back and when a hidden window is shown.
    private struct Reading: Equatable { var isLive: Bool, isWatched: Bool }
    @ViewBuilder private var page: some View {
        switch tab {
        case .general: GeneralTab()
        case .accounts: AccountsTab()
        case .agents: AgentsTab()
        case .macs: MacsTab()
        case .connections: ConnectionsTab()
        case .history: HistoryTab()
        case .awake: AwakeTab()
        case .vpn: VPNTab()
        case .speed: SpeedTab()
        case .stats: EmptyView()          // not a page of choices: the main window draws StatsPage
        case .menubar: MenuBarTab()
        case .colours: ColoursTab()
        case .permissions: PermissionsTab()
        case .notifications: NotificationsTab()
        case .about: AboutTab()
        }
    }
}
