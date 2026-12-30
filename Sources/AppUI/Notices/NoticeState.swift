import Foundation
import Observation
import HelperCore

/// What a click on the notification is about, and whether the last one could be shown. The main window and Settings read it.
@MainActor @Observable public final class NoticeState {
    public internal(set) var review: NoticeReview?
    /// Said in Settings until one gets through. The requests themselves are not affected.
    public internal(set) var trouble: String?
    public static let unavailable = say("NoticeState.notificationUnavailableRequestsRemain")
    public init() {}
    /// The review has been shown.
    public func reviewed() { review = nil }
}

/// The items one notification stood for, as they are now. Empty: which ones is no longer known.
public struct NoticeReview: Equatable, Sendable {
    public enum Standing: Equatable, Sendable { case due, cleared, snoozed(Date), unknown(lastChecked: Date?) }
    public struct Item: Equatable, Sendable, Identifiable { public var id: String, standing: Standing }      // id: `NeedItem.key`
    public var items: [Item]
    /// The one to show first. nil: none of them still waits.
    public var first: String? { items.first { $0.standing == .due }?.id }

    init(_ keys: [String], in f: FleetSnapshot?, isLive: Bool, now: Date) {
        let needs = Dictionary((f?.needs ?? []).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let all = keys.map { k -> (Item, Date) in
            let source = String(k.prefix { $0 != "/" }), m = f?.macs.first { $0.desk?.source == source }, n = needs[k]
            guard isLive, let m, m.needsState == .live else { return (.init(id: k, standing: .unknown(lastChecked: m?.desk?.at)), .distantFuture) }
            guard let n, n.clearedAt == nil else { return (.init(id: k, standing: .cleared), .distantFuture) }
            return (.init(id: k, standing: n.isDue(at: now) ? .due : .snoozed(n.snoozedUntil!)), n.createdAt)
        }
        items = all.sorted { ($0.1, $0.0.id) < ($1.1, $1.0.id) }.map(\.0)
    }
}
