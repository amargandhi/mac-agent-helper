import SwiftUI
import HelperCore

extension AppRoots {
    /// The first set-up, in its own window.
    /// `close`: true when the last film has already taken him to the menu bar.
    public static func setup(_ model: AppModel, door: SetupDoor? = nil, close: @escaping (SetupExit) -> Void) -> some View { SetupRoot(model: model, door: door, close: close) }

    /// The Settings window. General is whole in it, and so is most of what is short.
    public static let settingsSize = CGSize(width: 760, height: 680)
    public static var firstSetupPicture: some View { setup(.preview(.firstRun)) { _ in } }

    /// Every page and every step, from made-up data.
    public static var settingsPictures: [(name: String, size: CGSize, view: AnyView)] {
        let page = CGSize(width: 960, height: 680), small = CGSize(width: 720, height: 480), tall = CGSize(width: 960, height: 1500)
        func settings(_ t: SettingsTab, _ p: SettingsPreview? = nil, _ m: AppModel? = nil, aim: SettingsAim = .here, result: Bool = false) -> AnyView {
            let s = SettingsStore(model: m ?? model(.calm), preview: p ?? .ready)
            s.aim = aim
            if result {
                let about: FleetSettings.About = t == .awake ? .awake : .vpn
                if let o = FleetOutcome(SettingsPreview.combined(about)), let v = o.settings?[about == .awake ? "awake.display" : "vpn.block_if_down"] {
                    s.fleetSaid[about] = FleetSaid(outcome: o, verb: v.act.verb, args: v.act.args(true, on: .all))
                }
            }
            guard let at = t.home else { return AnyView(SettingsRoot(store: s, navigator: SettingsNavigator(tab: t))) }
            let d = DashStore(model: s.model, part: at); d.settings = s; return AnyView(DashboardRoot(store: d))      // in the main window, where it is
        }
        var bare = SettingsPreview(); bare.config = Config(macID: "pro", macTitle: "Pro")
        var paused = SettingsPreview.ready; if case .object(var h)? = paused.live["history"] { h["paused"] = true; h["state"] = "paused"; h["gap"] = ["from": Wire.value(Date().addingTimeInterval(-7200)), "to": .null, "why": "Paused."]; paused.live["history"] = .object(h) }
        // A Mac that saved chats with the shorter list is asked once about the longer one.
        var asks = SettingsPreview.ready; if case .object(var h)? = asks.live["history"], let o = HistoryOffer(["history.on": true, "history.place": "unas", "history.data": ["chats", "subagents"]], chosen: false) { h["offer"] = Wire.value(o); asks.live["history"] = .object(h) }
        var held = SettingsPreview.ready; held.helperBlocked = true
        var alone = SettingsPreview.first; alone.found = nil
        // The ways between the Macs, in the states a person can meet.
        var plain = SettingsPreview.ready; plain.live["mailbox"] = SettingsPreview.mailbox(.off); plain.live["carry"] = SettingsPreview.carry(.off)
        var stuck = SettingsPreview.ready; stuck.live["mailbox"] = SettingsPreview.mailbox(.noDrive); stuck.live["carry"] = SettingsPreview.carry(.waiting, .macAway)
        func deep(_ t: SettingsTab, _ p: SettingsPreview? = nil, _ m: AppModel? = nil) -> AnyView { AnyView(settings(t, p, m).environment(\.showsDeeper, true)) }
        let around: [(name: String, size: CGSize, view: AnyView)] = [
            ("settings-connections-off", page, settings(.connections, plain, ways)), ("settings-connections-ways", page, settings(.connections, .ready, ways)), ("settings-connections-stuck", page, settings(.connections, stuck, away)), ("settings-connections-small", small, settings(.connections, stuck, away)),
            ("settings-macs-alone", page, settings(.macs, alone, model(.firstRun))), ("settings-connections-alone", page, settings(.connections, .first, model(.firstRun))), ("settings-connections-deeper", tall, deep(.connections, .ready, ways)),
            ("settings-awake-all", tall, settings(.awake, aim: .all)), ("settings-awake-all-result", tall, settings(.awake, aim: .all, result: true)),
            ("settings-awake-mini", tall, AnyView(settings(.awake, aim: .mac("mini")).environment(\.showsDeeper, true))),
            ("settings-vpn-all", tall, settings(.vpn, aim: .all)), ("settings-vpn-all-result", tall, settings(.vpn, aim: .all, result: true)),
            ("settings-vpn-mini", tall, settings(.vpn, aim: .mac("mini"))),
            ("settings-vpn-asks", page, settings(.vpn, .asksVPN)), ("settings-vpn-small", small, settings(.vpn)), ("settings-vpn-deeper", CGSize(width: 960, height: 1900), deep(.vpn)),
            ("settings-general-small", small, settings(.general)), ("settings-accounts-deeper", page, deep(.accounts)), ("settings-agents-deeper", tall, deep(.agents)), ("settings-macs-small", small, settings(.macs)),
        ]
        // The saved chats themselves: cleared ones, and the two questions as they stand over the page.
        var bin = SettingsPreview.ready; bin.live["history/cleared"] = SettingsPreview.cleared(SettingsPreview.held)
        var last = SettingsPreview.ready; last.live["history/clear"] = Wire.value(SettingsPreview.clearing(lastOnes: true)); var full = SettingsPreview.ready; full.live["history/move"] = Wire.value(SettingsPreview.moving("full"))
        var none = SettingsPreview.ready; do { var p = SettingsPreview.clearing(); p.goes = .init(); none.live["history/clear"] = Wire.value(p) }
        var empty = bin; if case .object(var h)? = empty.live["history"] { h["counts"] = ["items": 0, "versions": 0, "waiting": 0, "uncopied": 0, "gone": 0, "bytes": 0]; empty.live["history"] = .object(h) }
        func sheet(_ p: SettingsPreview, _ v: some View) -> AnyView { AnyView(v.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).environment(SettingsStore(model: model(.calm), preview: p))) }
        let ask = CGSize(width: 500, height: 480), move = SavedFlow.Move(to: "ssd", title: "Work SSD")
        let saved: [(name: String, size: CGSize, view: AnyView)] = [
            ("settings-saved-cleared", page, settings(.history, bin)), ("settings-saved-all-cleared", page, settings(.history, empty)), ("settings-saved-clear", ask, sheet(.ready, SavedClearSheet(flow: SavedFlow()))), ("settings-saved-clear-last", ask, sheet(last, SavedClearSheet(flow: SavedFlow()))), ("settings-saved-clear-none", ask, sheet(none, SavedClearSheet(flow: SavedFlow()))),
            ("settings-saved-move", ask, sheet(.ready, SavedMoveSheet(ask: move))), ("settings-saved-move-full", ask, sheet(full, SavedMoveSheet(ask: move))),
        ]
        // All eight providers, three of them hidden: the switches in Accounts, and the pages without them.
        let every = model(.calm); every.fleet!.accounts += PreviewData.newerProviders(on: every.fleet!.me); every.previewHides([.codex, .grok, .copilot])
        let dated = model(.calm); dated.fleet!.macs[0].update = UpdateGlance(build: "100", version: "1.0", hasSource: false)
        let all = stripPictures(page) + around + saved + SettingsTab.allCases.map { ("settings-\($0.rawValue)", page, settings($0, nil, $0 == .general ? dated : $0 == .menubar ? menubar() : nil)) } + [
            ("settings-storage-small", small, settings(.history)), ("settings-menubar-small", small, settings(.menubar, nil, menubar())), ("settings-menubar-narrow", CGSize(width: 720, height: 1100), settings(.menubar, nil, menubar())), ("settings-menubar-more", CGSize(width: 900, height: 1500), AnyView(MenuBarTab(showsMore: true).environment(SettingsStore(model: menubar(), preview: .ready)))), ("settings-menubar-lists", CGSize(width: 520, height: 980), AnyView(SettingsPage { MenuLists(isOpen: true) }.environment(SettingsStore(model: model(.calm), preview: .ready)))),
            ("settings-accounts-shown", tall, settings(.accounts, .hiding, every)), ("settings-first-accounts", page, settings(.accounts, .first, model(.firstRun))), ("settings-first-storage", page, settings(.history, .first, model(.firstRun))), ("settings-first-macs", page, settings(.macs, .first, model(.firstRun))),
            ("settings-first-awake", page, settings(.awake, .first)), ("settings-first-vpn", page, settings(.vpn, .first, model(.firstRun))), ("settings-storage-whole", CGSize(width: 960, height: 2300), deep(.history)), ("settings-agents-whole", tall, settings(.agents)), ("settings-awake-whole", CGSize(width: 960, height: 1400), settings(.awake)),
            ("settings-general-silenced", page, settings(.general, .silenced)), ("settings-macs-sharing", page, settings(.macs, .sharing, shared)), ("settings-macs-sharing-waits", page, settings(.macs, .shares(["mini", "air"]), sharedWith(air: .waits))), ("settings-macs-sharing-older", page, settings(.macs, .shares(["mini", "air"]), sharedWith(air: .older))), ("settings-macs-sharing-away", page, settings(.macs, .shares(["mini", "air"]), sharedWith(air: .away))), ("settings-macs-sharing-ask", ask, sheet(.ready, SharingSheet(ticked: [SettingsPreview.mini]))), ("settings-agents-asked", page, settings(.agents, .asked)), ("settings-changing-folder", page, settings(.history, .changing)), ("settings-moving", page, settings(.history, .ready, model(.moving))), ("settings-down", page, settings(.history, bare, model(.down))), ("settings-down-known", page, settings(.history, .ready, model(.down))),
            ("settings-storage-paused", page, settings(.history, paused)), ("settings-storage-question", page, settings(.history, asks)), ("settings-storage-question-small", small, settings(.history, asks)), ("settings-helper-blocked", page, settings(.agents, held, model(.down))),
            ("settings-menubar-graph", page, settings(.menubar, nil, PanelPreview.graphTokens.store.model)), ("settings-menubar-graph-limits", page, settings(.menubar, nil, PanelPreview.graph.store.model)),
        ] + setupPictures
        // Each in the size its window opens in, or in the smallest one.
        func fits(_ name: String, _ size: CGSize) -> CGSize {
            let isTab = tabs(of: name) != nil
            if size == page { return isTab ? CGSize(width: 760, height: 600) : CGSize(width: 1180, height: 760) }
            if size == small { return isTab ? CGSize(width: 640, height: 460) : CGSize(width: 900, height: 600) }
            return size
        }
        return all.map { (name: $0.name, size: fits($0.name, $0.size), view: $0.view) }
    }
    /// The tabs over a picture of the Settings window. nil: it is a page of the main window, a sheet or a step of the set-up.
    public static func tabs(of picture: String) -> SettingsTabs? {
        let tab: SettingsTab? = picture == "settings-helper-blocked" ? .agents : SettingsTab.window.first { picture == "settings-" + $0.rawValue || picture.hasPrefix("settings-\($0.rawValue)-") }
        return tab.map { SettingsTabs(SettingsNavigator(tab: $0)) }
    }
    /// One Mac over Tailscale, one only by its note.
    private static var ways: AppModel {
        let m = model(.calm); guard var f = m.fleet else { return m }
        for i in f.macs.indices { switch f.macs[i].id {
            case "pro": f.macs[i].tailnet = Tailnet(.on, kind: .app, app: "/Applications/Tailscale.app")
            case "mini": f.macs[i].way = MacWay(.tailscale, since: Date().addingTimeInterval(-7200))
            case "air": f.macs[i].mail = MailSeen(note: MailNote(at: Date().addingTimeInterval(-900)), arrived: Date().addingTimeInterval(-600))
            default: break } }
        m.fleet = f; return m
    }
    /// The Mac that carries does not answer now, so nothing on the page may say it is there.
    private static var away: AppModel {
        let m = ways; guard let i = m.fleet?.macs.firstIndex(where: { $0.id == "mini" }) else { return m }
        m.fleet!.macs[i].state = .lastKnown; m.fleet!.macs[i].way = nil; m.fleet!.macs[i].takenAt = Date().addingTimeInterval(-7200); return m
    }
    /// The mini has agreed and its chats are here. The Air is what is looked at.
    private static func sharedWith(air: ChatSharing.State) -> AppModel {
        let m = model(.calm), t = Date().addingTimeInterval(-240), no = "Air has not said that its chats may be copied, so none were copied. Check sharing there."
        func row(_ id: String, _ last: Date?, _ e: String? = nil) -> SyncStatus.PeerSync { .init(id: id, reachable: e != "", route: nil, lastSynced: last, filesMoved: 0, bytesMoved: 0, conflicts: 0, error: e) }
        m.fleet?.macs[0].sync = SyncStatus(running: false, lastStarted: t, lastFinished: t, lastForced: nil, perPeer: [row("pro", t), row("mini", t), row("air", air == .away ? t.addingTimeInterval(-90000) : nil, air == .away ? "" : no)], message: "")
        if let i = m.fleet?.macs.firstIndex(where: { $0.id == "air" }) {
            m.fleet!.macs[i].state = air == .away ? .lastKnown : .live; if air == .away { m.fleet!.macs[i].way = nil; m.fleet!.macs[i].takenAt = Date().addingTimeInterval(-7200) }
            m.fleet!.macs[i].update = air == .older ? nil : UpdateGlance(build: "100", version: "1.0", hasSource: false)
        }
        return m
    }
    private static var shared: AppModel {
        let m = model(.calm), why = "Choose a folder to share chats. None were copied.", t = Date().addingTimeInterval(-60)
        func row(_ id: String, _ last: Date?, _ e: String?) -> SyncStatus.PeerSync { .init(id: id, reachable: true, route: nil, lastSynced: last, filesMoved: 0, bytesMoved: 0, conflicts: 0, error: e) }
        m.fleet?.macs[0].sync = SyncStatus(running: false, lastStarted: t, lastFinished: t, lastForced: nil, perPeer: [row("pro", nil, why), row("mini", t.addingTimeInterval(-90000), why), row("air", nil, nil)], message: ""); return m
    }
    /// The made-up Mac with chats on an SSD and copies on the network drive, as the app now asks for.
    /// The same with a report for the graph of the menu, so that the preview beside the choices has one to draw.
    private static func menubar() -> AppModel {
        let m = model(.calm), now = Date()
        if let c = m.panel.charts.first, let q = c.query(zone: TimeZone.current.identifier) { m.graph = .init(query: q, report: PreviewUse.report(c, now, .whole), at: now) }
        return m
    }
    static func model(_ s: AppModel.PreviewState) -> AppModel {
        let m = AppModel.preview(s); guard let me = m.fleet?.macs.first, var st = me.storage else { return m }
        if s == .firstRun { m.fleet!.macs[0].drives[0].freeBytes = 412_000_000_000; m.fleet!.macs[0].proxy = ProxyStatus(state: .notConfigured, provider: nil, domains: [], exitIP: nil, checkedAt: nil, blockIfDown: false, covers: [], message: ""); m.fleet!.macs[0].drives.insert(PreviewData.drive("d1", "Shuttle", "Work SSD", .external, 2000, 424), at: 1); return m }
        let ssd = StorageRoot(id: "ssd", title: "Work SSD", kind: .external, driveID: "d1", path: "/Volumes/Shuttle/AgentHelper")
        st.roots.append(ssd); for i in st.stores.indices where st.stores[i].rootID == "unas" { st.stores[i].rootID = "ssd"; if s != .moving { st.stores[i].health = .ok } }
        m.fleet!.macs[0].storage = st; m.today = PanelPreview.today(Date()); m.fleet!.macs[0].tailnet = Tailnet(.on, kind: .app, app: "/Applications/Tailscale.app")
        return m
    }
}
