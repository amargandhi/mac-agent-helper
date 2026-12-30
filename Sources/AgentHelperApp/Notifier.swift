import AppKit
import UserNotifications
import AppUI
import HelperCore

/// macOS for `NoticeSender`: Notification Centre, sleep and wake, and the click. What to say and when is decided there, where it can be tested.
/// Everything else that is told comes from the helper as codes, through `NewsSender`.
@MainActor final class Notifier: NSObject, UNUserNotificationCenterDelegate, NoticeCentre {
    private let model: AppModel, centre: UNUserNotificationCenter, open: (_ settings: Bool) -> Void
    private var sender: NoticeSender!, news: NewsSender!

    /// nil outside an app bundle, where macOS stops any program that asks for its notifications.
    init?(model: AppModel, isLookedAt: @escaping () -> Bool, open: @escaping (_ settings: Bool) -> Void) {
        guard Bundle.main.bundleIdentifier != nil, !model.isPreview else { return nil }
        self.model = model; self.open = open; centre = .current(); super.init()
        centre.delegate = self; centre.setNotificationCategories(NoticeText.categories); for k in ["toldRequests", "toldInterruption"] { UserDefaults.standard.removeObject(forKey: k) }
        sender = NoticeSender(source: HelperNotices(), centre: self, state: model.notices, isLookedAt: isLookedAt, reread: { [model] in await model.refresh() })
        news = NewsSender(source: HelperNotices(), isLookedAt: isLookedAt, isBusy: { [weak self] in self?.sender.isGathering == true }, access: { [weak self] in await self?.access() ?? NoticeAccess(isAllowed: nil) }, show: { [centre] id, title, body, sound in
            let c = UNMutableNotificationContent(); c.title = title; c.body = body; c.threadIdentifier = "news"; c.categoryIdentifier = NoticeText.category; c.interruptionLevel = .active; c.sound = sound ? .default : nil
            try await centre.add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
        }, remove: { [centre] in centre.removeDeliveredNotifications(withIdentifiers: $0) })
        sender.also = { [weak self] in await self?.news.along() ?? [] }; sender.settled = { [weak self] in self?.tell() }
        let w = NSWorkspace.shared.notificationCenter
        w.addObserver(self, selector: #selector(sleeps), name: NSWorkspace.willSleepNotification, object: nil); w.addObserver(self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
    }
    func update() { sender.update(model.fleet, isLive: model.connection == .live); tell() }
    private func tell() { news.update(isPaused: model.me?.awake?.report?.interruption != nil) }
    func looked() { sender.looked(); news.looked() }
    @objc private func sleeps() { sender.willSleep() }
    @objc private func woke() { sender.didWake() }

    func access() async -> NoticeAccess { NoticeAccess(await centre.notificationSettings()) }
    func add(_ id: String, _ text: NoticeText) async throws { try await centre.add(UNNotificationRequest(identifier: id, content: text.content, trigger: nil)) }
    func remove(_ ids: [String]) { centre.removePendingNotificationRequests(withIdentifiers: ids); centre.removeDeliveredNotifications(withIdentifiers: ids) }

    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { ["awake", "test"].contains(n.request.identifier) ? [.banner, .sound] : [] }
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        guard r.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let id = r.notification.request.identifier; await MainActor.run { open(sender.isAboutSettings(id)); if UUID(uuidString: id) != nil { Task { await sender.clicked(id) } } }
    }
}
