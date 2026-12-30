import SwiftUI
import ServiceManagement
import UserNotifications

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

    @ObservationIgnored private var isAsking = false
    /// Under load macOS can take minutes to say this. Nothing on a page may wait for it, and it is not asked again meanwhile.
    func load() async {
        guard isReal, !isAsking else { return }; isAsking = true; defer { isAsking = false }
        login = await Self.readLogin(); helperBlocked = await HelperApproval.isNeeded(); await loadAlerts()
    }
    func setLogin(_ on: Bool) async -> Bool {
        guard isReal else { login = on ? .on : .off; return true }
        loginFailed = await !Self.change(on); login = await Self.readLogin(); return !loginFailed
    }
    /// macOS asks the owner here, and only here.
    func requestAlerts() async {
        guard isReal else { alerts = .on; return }
        if Bundle.main.bundleIdentifier != nil { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
        await loadAlerts()
    }
    private func loadAlerts() async { access = await Self.readAlerts(); alerts = access.map { $0.isAllowed == nil ? .notAsked : $0.isAllowed == true ? .on : .off } ?? .unknown }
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
