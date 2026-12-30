import Foundation
import UserNotifications

/// Everything a notification can say. The words are ours and never change with what an agent wrote: nobody's name, question or path is in them.
public struct NoticeText: Equatable, Sendable {
    public var new: Int, returning: Int, sound: Bool
    public var also = ""            // news that goes with it, a line for each
    public init(new: Int, returning: Int, sound: Bool = false) { self.new = new; self.returning = returning; self.sound = sound && new > 0 }
    var count: Int { new + returning }
    public var title: String { say("Notice.title", count) }
    public var body: String { also.isEmpty ? own : own + "\n" + also }
    private var own: String { new > 0 ? say("Notice.body", AppName.current) : count == 1 ? say("Notice.body.youAskedToSee.one") : say("Notice.body.youAskedToSee.more") }

    public static let category = "requests", hidden = say("Notice.hidden"), old = "needs-you"      // `old`: the one id the version before used
    public var content: UNMutableNotificationContent {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.categoryIdentifier = Self.category; c.threadIdentifier = Self.category; c.interruptionLevel = .active; c.sound = sound ? .default : nil
        return c
    }
    public static var categories: Set<UNNotificationCategory> { [UNNotificationCategory(identifier: category, actions: [], intentIdentifiers: [], hiddenPreviewsBodyPlaceholder: hidden, options: [])] }
}

/// What macOS allows this app, place by place. `isAllowed` nil: not asked yet, or not known.
public struct NoticeAccess: Equatable, Sendable {
    public var isAllowed: Bool?, desktop: Bool, centre: Bool, lockScreen: Bool, sound: Bool
    public init(isAllowed: Bool?, desktop: Bool = false, centre: Bool = false, lockScreen: Bool = false, sound: Bool = false) { self.isAllowed = isAllowed; self.desktop = desktop; self.centre = centre; self.lockScreen = lockScreen; self.sound = sound }
    public init(_ s: UNNotificationSettings) {
        let allowed: Bool? = switch s.authorizationStatus { case .authorized, .provisional: true; case .denied: false; default: nil }
        self.init(isAllowed: allowed,
                  desktop: s.alertSetting == .enabled && s.alertStyle != .none, centre: s.notificationCenterSetting == .enabled, lockScreen: s.lockScreenSetting == .enabled, sound: s.soundSetting == .enabled)
    }
    public var canShow: Bool { isAllowed == true && (desktop || centre || lockScreen) }
    /// The one thing worth saying in Settings. nil: nothing is in the way, or nobody has asked yet.
    public func exception(wantsSound: Bool) -> String? {
        if isAllowed == false { return say("Notice.exception") }
        guard isAllowed == true else { return nil }
        if !desktop { return centre && lockScreen ? say("Notice.exception.desktopAlertsAreOff") : centre ? say("Notice.exception.notificationCentreOnly") : lockScreen ? say("Notice.exception.lockScreenOnly") : say("Notice.exception.noNotificationLocationsSelected") }
        return wantsSound && !sound ? say("Notice.exception.soundIsOffIn") : nil
    }
}
