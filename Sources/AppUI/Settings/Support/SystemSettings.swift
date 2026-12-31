import SwiftUI
import ServiceManagement
import UserNotifications
import HelperCore

enum LoginDefault {
    static func shouldRegister(firstRun: Bool, status: SMAppService.Status, chosen: Bool?) -> Bool {
        firstRun && status == .notRegistered && chosen == nil
    }

    /// Only an empty marker created by the installer can be consumed, once.
    static func consume(in folder: URL) -> Bool {
        rmdir(folder.appending(path: ".first-login-default").path) == 0
    }
}

extension AppRoots {
    public static func applyLoginDefault() {
        guard ProcessInfo.processInfo.environment["AGENTHELPER_HOME"] == nil,
              InstallNeed.isHere(Bundle.main.bundleURL, in: InstallNeed.places(URL(fileURLWithPath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser)),
              LoginDefault.consume(in: Paths.base) else { return }
        SystemSettings.startLoginDefault()
    }
}

/// What macOS itself holds: opening at login, and whether alerts are allowed. Asked off the main thread, and only while a page shows it.
@MainActor @Observable final class SystemSettings {
    enum Login: Sendable { case unknown, on, off, needsApproval }
    enum Alerts: Sendable { case unknown, notAsked, on, off }
    var login = Login.unknown
    var alerts = Alerts.unknown
    /// Where macOS lets a notification appear, for the one thing worth saying about it.
    var access: NoticeAccess?
    /// macOS is holding the background helper back. It has its own entry in Login Items, apart from the menu app's.
    var helperBlocked = false
    private(set) var loginFailed = false
    @ObservationIgnored let isReal: Bool
    init(isReal: Bool) { self.isReal = isReal }
    /// A plain executable without a bundle, such as a test run, has no login item of its own to read or change.
    var hasLoginItem: Bool { isReal && Bundle.main.bundleIdentifier != nil }

    private static let loginKey = "loginItemChosen"
    private static var startingLogin: Task<Void, Never>?
    var initialLogin: Bool {
        if login != .unknown { return login == .on || login == .needsApproval }
        return UserDefaults.standard.object(forKey: Self.loginKey) as? Bool ?? (Self.startingLogin != nil)
    }

    static func startLoginDefault() {
        let defaults = UserDefaults.standard
        let firstRun = !defaults.bool(forKey: "firstRunShown") && !SetupGuide.isUnfinished
        guard firstRun else { return }
        startingLogin = Task {
            defer { startingLogin = nil }
            let status = await offPool { SMAppService.mainApp.status }
            let chosen = defaults.object(forKey: loginKey) as? Bool
            guard LoginDefault.shouldRegister(firstRun: firstRun, status: status, chosen: chosen) else { return }
            if await change(true) { defaults.set(true, forKey: loginKey) }
        }
    }

    @ObservationIgnored private var isAsking = false
    /// Under load macOS can take minutes to say this. Nothing on a page may wait for it, and it is not asked again meanwhile.
    func load() async {
        guard isReal, !isAsking else { return }; isAsking = true; defer { isAsking = false }
        await Self.startingLogin?.value
        login = await Self.readLogin(); helperBlocked = await HelperApproval.isNeeded(); await loadAlerts()
    }
    func setLogin(_ on: Bool) async -> Bool {
        guard hasLoginItem else { login = on ? .on : .off; return true }
        await Self.startingLogin?.value
        UserDefaults.standard.set(on, forKey: Self.loginKey)
        if login == .unknown { login = await Self.readLogin() }
        if on == (login == .on || login == .needsApproval) { loginFailed = false; return true }
        loginFailed = await !Self.change(on); login = await Self.readLogin(); return !loginFailed
    }
    /// Finishing setup only depends on notifications. A Login Items lookup can
    /// take minutes, and must not delay or suppress the permission request.
    func allowSetupAlerts() async {
        if alerts == .unknown { await loadAlerts() }
        if alerts == .notAsked || alerts == .unknown { await requestAlerts() }
    }

    @ObservationIgnored var previewRequest: (() -> Alerts)?
    /// macOS asks the owner here, and only here.
    func requestAlerts() async {
        guard isReal else { alerts = previewRequest?() ?? .on; return }
        if Bundle.main.bundleIdentifier != nil { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
        await loadAlerts()
    }
    @ObservationIgnored private var readingAlerts: Task<Void, Never>?
    private func loadAlerts() async {
        guard isReal else { return }
        if let readingAlerts { await readingAlerts.value; return }
        let read = Task {
            access = await Self.readAlerts()
            alerts = access.map { $0.isAllowed == nil ? .notAsked : $0.isAllowed == true ? .on : .off } ?? .unknown
            readingAlerts = nil
        }
        readingAlerts = read
        await read.value
    }
    /// One notification as it will look, on the owner's click. False: macOS did not take it, or does not show any.
    func sendTest(sound: Bool) async -> Bool {
        guard isReal else { return true }; guard Bundle.main.bundleIdentifier != nil else { return false }
        if alerts == .notAsked { await requestAlerts() } else { await loadAlerts() }; guard access?.canShow == true else { return false }
        let c = UNMutableNotificationContent(); c.title = say("News.test.title"); c.body = say("News.test.body"); c.sound = sound ? .default : nil
        return (try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "test", content: c, trigger: nil))) != nil
    }
    static func openLoginItems() { HelperApproval.open() }
    static func openAlertSettings() { open("com.apple.Notifications-Settings.extension") }
    /// The list, with the helper selected in Finder so it can be dragged in. The switch itself is the owner's.
    static func openFullDisk() {
        open("com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")
        let helper = Bundle.main.bundleURL.appending(path: "Contents/MacOS/agent-helperd")
        if FileManager.default.fileExists(atPath: helper.path) { NSWorkspace.shared.activateFileViewerSelecting([helper]) }
    }
    static func open(_ pane: String) { if let u = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(u) } }

    private static func readLogin() async -> Login { await offPool { switch SMAppService.mainApp.status { case .enabled: .on; case .requiresApproval: .needsApproval; default: .off } } }
    /// A call that can stand still for long gets a thread of its own, so the app's other work goes on.
    nonisolated static func offPool<T: Sendable>(_ f: @escaping @Sendable () -> T) async -> T { await withCheckedContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: f()) } } }
    @concurrent private static func change(_ on: Bool) async -> Bool { do { if on { try SMAppService.mainApp.register() } else { try await SMAppService.mainApp.unregister() }; return true } catch { return false } }
    /// A plain executable without a bundle has no notification centre, and asking for it would stop the app.
    @concurrent private static func readAlerts() async -> NoticeAccess? {
        guard Bundle.main.bundleIdentifier != nil else { return nil }
        return NoticeAccess(await UNUserNotificationCenter.current().notificationSettings())
    }
}
