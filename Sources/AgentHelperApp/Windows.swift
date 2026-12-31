import AppKit
import SwiftUI
import AppUI

/// The dashboard and Settings as normal windows. The app has a Dock icon only while one is open.
@MainActor final class Windows: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var dashboard: NSWindow?, settings: NSWindow?, setup: NSWindow?, welcome: NSWindow?
    private var tabs: SettingsTabs?
    private var welcomed: (() -> Void)?
    var setupSaved: ((NSRect?) -> Void)?      // set-up was finished and its window is closed. Where it was; nil: he is in the menu bar already
    /// The close button asks the set-up first, as Escape does.
    private let setupDoor = SetupDoor()
    /// The first window and the set-up after it keep one place, so the installed app goes on where its installer stood.
    private static let first = "SetUp"
    private var seen: Set<ObjectIdentifier> = []   // windows somebody can see now
    private var dashboardOpen = false
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
    var main: NSWindow? { dashboard }; var preferences: NSWindow? { settings }      // for the menus, and for the run that presses the buttons
    /// A sheet over it does not count: what it asks comes first.
    var isMainFront: Bool { dashboard?.isKeyWindow == true && dashboard?.attachedSheet == nil }
    init(model: AppModel) {
        self.model = model; super.init()
        pressure.setEventHandler { [weak self] in MainActor.assumeIsolated { if self?.dropClosedDashboard() == true, let self { AppRoots.discardDashboard(self.model) } } }; pressure.activate()
    }
    /// A closed window opens again at once for a while. Then its views go. The page it stood at is kept, and whether its side bar was hidden.
    private lazy var rest = WindowRest { [weak self] in _ = self?.dropClosedDashboard() }
    /// True when no main window is left, open or kept.
    private func dropClosedDashboard() -> Bool {
        guard !dashboardOpen, dashboard?.isVisible != true, dashboard?.isMiniaturized != true else { return false }
        rest.opened()   // memory pressure may have got here before the deadline
        letDashboardGo()
        AppRoots.releaseDashboardReadings(model)
        return true
    }
    private var hidesSidebar = false
    private func letDashboardGo() {
        hidesSidebar = AppRoots.hidesSidebar(dashboard, model) ?? hidesSidebar
        dashboard?.delegate = nil; dashboard?.contentViewController = nil; dashboard = nil
    }

    func showDashboard(inWindow: Bool = false) {
        rest.opened()
        AppRoots.prepareDashboard(model)
        if dashboard == nil { dashboard = make(AppName.current, AppRoots.dashboard(model, hidesSidebar: hidesSidebar), size: .init(width: 1180, height: 760), least: .init(width: 900, height: 600), name: say("Windows.dashboard")) }
        dashboardOpen = true
        if dashboard?.isVisible != true { ChartOpening.windowOpens() }
        show(dashboard, inWindow: inWindow)
    }
    /// What a link names, in the window that has it: a tab of Settings, or a page of the main window. `inWindow`: something in one of these windows asked for it.
    func showSettings(tab: String, inWindow: Bool = false) {
        if tab == "setup" { return showSetup(inWindow: inWindow) }
        if AppRoots.goes(to: tab, model) { return showDashboard(inWindow: inWindow) }
        AppRoots.showSettings(tab: tab)
        // Its size is kept under a new name: the window that held every page was much larger.
        if settings == nil {
            settings = make(say("Windows.settings", AppName.current), AppRoots.settings(model), size: AppRoots.settingsSize, least: .init(width: 640, height: 460), name: "settings.tabs", hasTabs: true)
            tabs = SettingsTabs(); tabs?.hang(on: settings!)
        }
        settings?.collectionBehavior.insert(.fullScreenAuxiliary)      // else it opens behind a main window that fills the screen
        if settings?.isVisible != true { ChartOpening.settingsOpens() }
        show(settings, inWindow: inWindow)
    }

    private func showSetup(inWindow: Bool) {
        if setup == nil {
            // Only a set-up that was saved flies to the menu bar: leaving it half-way must never look like the end.
            setup = make(AppName.current, AppRoots.setup(model, door: setupDoor) { [weak self] exit in
                let at = self?.setup?.frame ?? .zero; self?.setup?.close()
                switch exit { case .left: break; case .saved: self?.setupSaved?(at); case .arrived: self?.setupSaved?(nil) }
            }, size: AppRoots.setupSize, least: AppRoots.setupLeast, name: Self.first)
            setup?.titleVisibility = .hidden; setup?.titlebarAppearsTransparent = true
            setup?.collectionBehavior.insert(.fullScreenAuxiliary)
        }
        show(setup, inWindow: inWindow)
    }

    /// Only for a copy that is not the installed one, or needs repair. `done` runs once, when the window closes.
    func showWelcome(done: @escaping () -> Void) {
        welcomed = done
        welcome = make(AppName.current, AppRoots.welcome(model) { [weak self] in self?.welcome?.close() }, size: AppRoots.welcomeSize, least: AppRoots.setupLeast, name: Self.first)
        welcome?.titleVisibility = .hidden; welcome?.titlebarAppearsTransparent = true
        show(welcome)
    }
    func frontWelcome() { if welcome != nil { show(welcome) } }

    private func make(_ title: String, _ view: some View, size: NSSize, least: NSSize, name: String, hasTabs: Bool = false) -> NSWindow {
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []   // the window decides its size, not the content
        host.sceneBridgingOptions = hasTabs ? [] : [.title, .toolbars]   // without this SwiftUI toolbars and page titles never appear
        // The window first, then its view: the other way round the first page's name never reaches the title.
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = title; w.isReleasedWhenClosed = false; w.contentMinSize = least
        w.setContentSize(size); w.center(); w.setFrameAutosaveName(name)
        WindowPlace.fill(w, with: host); w.delegate = self
        w.collectionBehavior.insert(.moveToActiveSpace)      // a window left on another Space comes to the one that asked
        return w
    }
    private func show(_ w: NSWindow?, inWindow: Bool = false) {
        guard let w else { return }
        // Who asked: the window of this click or key, before the app or its windows change. The panel is one too, and tells the screen.
        let own = [dashboard, settings, setup, welcome], shown = NSApp.orderedWindows.filter { x in own.contains { $0 === x } && x.isVisible && !x.isMiniaturized && x.isOnActiveSpace }
        let asker = WindowPlace.asker(for: w, event: NSApp.currentEvent?.window, key: NSApp.keyWindow, shown: shown, inWindow: inWindow)
        let screen = asker?.screen ?? NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? w.screen ?? NSScreen.main
        if let screen, !w.styleMask.contains(.fullScreen) {
            let over = asker.flatMap { $0.styleMask.contains(.titled) && $0.isVisible ? $0.frame : nil }
            let to = WindowPlace.frame(w.frame, asker: over, screen: screen.visibleFrame, isShown: w.isVisible && !w.isMiniaturized)
            if to != w.frame { w.setFrame(to, display: w.isVisible) }
        }
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if w.isMiniaturized { raising = w; w.deminiaturize(nil) }
        NSApp.activate(); w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()      // also while macOS has not made the app the active one yet
        watch(w)
    }
    /// macOS puts a window that leaves the Dock back at its old place in the order, after the movement: Settings came back wholly hidden behind the main window, and the gear looked dead.
    private weak var raising: NSWindow?
    func windowDidDeminiaturize(_ note: Notification) {
        guard let w = note.object as? NSWindow else { return }
        if w === raising { raising = nil; w.makeKeyAndOrderFront(nil); w.orderFrontRegardless() }; watch(w)
    }
    /// The Dock icon: what is open comes back as it was, with Settings still over the main window. Nothing open: the main window.
    func reopen() {
        let open = NSApp.orderedWindows.filter { w in [dashboard, settings, setup].contains { $0 === w } && w.isVisible }
        guard let front = open.first(where: { !$0.isMiniaturized }) ?? open.first ?? [settings, setup, dashboard].compactMap(\.self).first(where: \.isMiniaturized) else { return showDashboard() }
        if front === dashboard { showDashboard() } else { show(front) }
    }
    /// A covered or minimised window is not being looked at, so it stops asking the helper.
    func windowDidChangeOcclusionState(_ note: Notification) { if let w = note.object as? NSWindow { watch(w) } }
    func windowDidMiniaturize(_ note: Notification) { if let w = note.object as? NSWindow { watch(w) } }
    private func watch(_ w: NSWindow, closing: Bool = false) {
        let id = ObjectIdentifier(w), visible = !closing && (w !== dashboard || dashboardOpen) && w.isVisible && !w.isMiniaturized && w.occlusionState.contains(.visible)
        guard visible != seen.contains(id) else { return }
        if w === dashboard { AppRoots.dashboardVisible(visible, model) } else if w === settings { model.isSettingsHidden = !visible }
        if visible { seen.insert(id); model.viewerOpened() } else { seen.remove(id); model.viewerClosed() }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { sender === setup ? setupDoor.mayClose() : true }
    func windowWillClose(_ note: Notification) {
        guard let w = note.object as? NSWindow else { return }
        if w === dashboard { dashboardOpen = false }
        watch(w, closing: true)
        if w === dashboard {
            let keep = AppRoots.closeDashboardKeepingHost(model)
            if !keep { letDashboardGo() }
            // Settings may stay open for hours. Only reopening this dashboard needs its views.
            rest.dashboardClosed(model, keepingHost: keep)
        } else { w.contentViewController = nil }
        if w === settings { settings = nil; tabs = nil } else if w === setup { setup = nil } else if w === welcome { welcome = nil; if let f = welcomed { welcomed = nil; f() } }
        if ![dashboard, settings, setup].contains(where: { $0 != nil && $0 !== w && ($0!.isVisible || $0!.isMiniaturized) }) { NSApp.setActivationPolicy(.accessory) }
    }
}
