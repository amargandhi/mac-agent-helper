import Foundation
import HelperCore
import UserNotifications

/// A notice the helper raises about linking: a Mac that joined by itself through iCloud, or one whose card now carries another key.
///
/// An item in `needs` from the helper itself (`by` is "Mac Agent Helper") whose `ref` is `link.joined/<hardware ID>/<name>` or
/// `link.key_changed/<hardware ID>/<name>` (HelperServer/Links.swift). Without a name the helper's own sentence is shown.
struct LinkNotice: Equatable {
    enum Kind: String { case joined, waiting, keyChanged = "key_changed" }
    let kind: Kind, mac: String, title: String?, need: NeedItem
    init?(_ n: NeedItem) {
        guard n.by == PanelFacts.helper, let ref = n.ref, ref.hasPrefix("link.") else { return nil }
        let parts = ref.dropFirst(5).split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, let k = Kind(rawValue: parts[0]), !parts[1].isEmpty else { return nil }
        kind = k; mac = parts[1]; need = n
        let t = parts.count == 3 ? Text.safe(parts[2], max: 40) : ""; title = t.isEmpty ? nil : t
    }

    /// For a notification of its own, with Remove. A title holds no outside text, so the Mac is named only in the body.
    /// Not sent yet: the app target's `Notifier` posts notifications and has to take this category and its button.
    static let category = "link", removeAction = "link.remove", allowAction = "link.allow"
    var content: UNMutableNotificationContent {
        let c = UNMutableNotificationContent()
        c.title = kind.title
        c.body = title.map(kind.body) ?? Text.safe(need.text, max: 200)
        c.categoryIdentifier = Self.category; c.threadIdentifier = Self.category; c.interruptionLevel = .active; c.userInfo = ["mac": mac]
        return c
    }
    static var notificationCategory: UNNotificationCategory {
        UNNotificationCategory(identifier: category, actions: [UNNotificationAction(identifier: allowAction, title: LinkWords.noticeAllow, options: []), UNNotificationAction(identifier: removeAction, title: LinkWords.noticeRemove, options: [.destructive])], intentIdentifiers: [], hiddenPreviewsBodyPlaceholder: NoticeText.hidden, options: [])
    }
}

extension LinkNotice.Kind {
    var title: String { switch self { case .joined: LinkWords.joinedTitle; case .waiting: LinkWords.waitingTitle; case .keyChanged: LinkWords.keyChangedTitle } }
    func body(_ mac: String) -> String { switch self { case .joined: LinkWords.joinedBody(mac); case .waiting: LinkWords.waitingBody(mac); case .keyChanged: LinkWords.keyChangedBody(mac) } }
}
