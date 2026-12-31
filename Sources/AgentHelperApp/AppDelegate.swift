import AppKit
import AppUI
import HelperCore

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let model = AppModel()
    private lazy var windows = Windows(model: model)
    private lazy var status: StatusItem = StatusItem(model: model, links: PanelLinks(
        openDashboard: { [weak self] in self?.leavePanel { $0.windows.showDashboard() } },
        openSettings: { [weak self] tab in self?.leavePanel { $0.windows.showSettings(tab: tab) } },
        quit: { NSApp.terminate(nil) }, close: { [weak self] in self?.status.closePanel() }))
    private lazy var notifier = Notifier(model: model, isLookedAt: { [weak self] in NSApp.isActive || self?.status.isShown == true }) { [weak self] settings in self?.checkedFirstRun = true; if settings { self?.windows.showSettings(tab: "setup") } else { self?.status.review() } }      // what was clicked comes before set-up
    private lazy var shortcuts = Shortcuts(model: model, press: { [weak self] in self?.status.shortcut($0) }, taken: { [weak self] in self?.status.shortcutTaken() })
    private let mail = MailCarrier(); private var mailTurn = MailTurn()          // the sealed notes to and from iCloud Drive, once the owner turned that on
    private var checkedFirstRun = false, isRunning = false
    private lazy var view = ViewMenu(model, isFront: { [weak self] in self?.windows.isMainFront == true }, isOpen: { [weak self] in self?.windows.main?.isVisible == true }) { [weak self] in self?.openDashboard() }

    func applicationDidBecomeActive(_ note: Notification) { if isRunning { notifier?.looked(); Task { await model.checkApproval() } } }
    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.mainMenu = MainMenu.make(target: self, settings: #selector(openSettings), dashboard: #selector(openDashboard), about: #selector(showAbout), updates: #selector(lookForUpdates), view: view)
        // A copy that is not the installed one, or whose helper is not set to start, only offers to put that right. Two copies must never both sit in the menu bar.
        // Asked here and not later, because a click on a notification that opened the app is only delivered to who listens before this returns.
        let need = InstallNeed.atLaunch(); guard need != .none else { return run() }
        windows.showWelcome { [weak self] in
            guard let self, InstallNeed.atLaunch() == .none else { return NSApp.terminate(nil) }
            run(); if need == .install { openSetup() }      // installed where it stands, so the installer opened no other copy with --open setup
        }
    }
    private func run() {
        guard !isRunning else { return }; isRunning = true
        AppRoots.applyLoginDefault()
        windows.setupSaved = { [weak self] in self?.status.arrive(from: $0) }
        _ = status; _ = notifier
        SettingsLinker.opener = { [weak self] tab in self?.windows.showSettings(tab: tab, inWindow: true) }
        model.whenRefreshed { [weak self] in
            guard let self else { return }
            status.update(); notifier?.update(); shortcuts.update(); firstRun(); agentFinished(); FarAsks.shared.look(model); if mailTurn.isNeeded() { mail.look() }
        }
        status.opened = { [weak self] in self?.notifier?.looked() }
        SparkleDoor.hang(); model.start(); mail.start(); Task { await UpdateFinish.look(model) }
        if let i = arguments.firstIndex(of: "--open"), i + 1 < arguments.count {   // --open panel | dashboard | settings
            switch arguments[i + 1] {
            case "panel": Task { try? await Task.sleep(for: .seconds(1)); status.showPanel() }   // the icon needs a moment to get its place
            case "dashboard": windows.showDashboard()
            case "setup": openSetup()
            default: windows.showSettings(tab: "")
            }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool { if isRunning { windows.reopen() } else { windows.frontWelcome() }; return false }

    @objc func openSettings() { guard isRunning else { return windows.frontWelcome() }; windows.showSettings(tab: "") }
    @objc func showAbout() { guard isRunning else { return windows.frontWelcome() }; windows.showSettings(tab: "about") }
    @objc func lookForUpdates() { guard isRunning else { return windows.frontWelcome() }; UpdateFlow.one.look(model); windows.showSettings(tab: "general") }
    func validateMenuItem(_ i: NSMenuItem) -> Bool { if i.action == #selector(lookForUpdates) { i.isHidden = !UpdateFlow.canCheck(model) }; return true }
    @objc func openDashboard() { guard isRunning else { return windows.frontWelcome() }; windows.showDashboard() }

    private func leavePanel(_ then: (AppDelegate) -> Void) { status.closePanel(); then(self) }

    /// An agent has finished the set-up and macOS still waits for a person: the set-up window says what, once.
    private func agentFinished() {
        guard let p = model.me?.setup?.progress, let at = p.finishedAt, abs(at.timeIntervalSinceNow) < 600, model.me?.setup?.asked == nil else { return }
        let key = "agentFinishShown", was = UserDefaults.standard.double(forKey: key); guard at.timeIntervalSince1970 > was else { return }
        UserDefaults.standard.set(at.timeIntervalSince1970, forKey: key)
        Task { if await AppRoots.isLeftToPerson(model) { windows.showSettings(tab: "setup") } }
    }
    /// Opens Settings at Setup at each launch until set-up is done on this Mac, or answers of it are kept: then History and General offer to go on.
    private func firstRun() {
        guard !checkedFirstRun else { return }
        checkedFirstRun = true
        let key = "firstRunShown"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        Task {
            let done = (try? await model.send("config"))?.data?["setupDone"]?.bool ?? false   // no answer: show Setup, which says why
            if AppRoots.isFirstRunSettled(done: done) { UserDefaults.standard.set(true, forKey: key) } else { windows.showSettings(tab: "setup") }
        }
    }
    /// Straight after a first install. Not marked as shown: a set-up that was opened and left with nothing kept opens again next time.
    private func openSetup() { checkedFirstRun = true; windows.showSettings(tab: "setup") }
}
