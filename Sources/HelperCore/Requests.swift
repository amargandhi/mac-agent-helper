import Foundation

// Requests for the owner: which list one came from, whether that list can be trusted now, and what the app keeps about its one notification.

/// One Mac's own list of requests, and its one choice about notifications.
public struct NeedDesk: Codable, Sendable, Hashable {
    public var source: String             // made once at random, so it survives a new name and a new route
    public var state: Freshness           // of the list. The Mac's load readings say nothing about it
    public var at: Date?                  // the last good read, also of an empty list
    public var change: Int                // grows when the list or the choice does
    public var on: Bool                   // the choice: false is Menu only
    public var target: String?            // "local", or the installation that notifies instead. nil: chosen before there was a target, so local
    public var sound: Bool
    public var sees: [String]             // installations whose lists this Mac reads itself
    // Of Notices.swift. nil from an older version, which tells of requests only.
    public var kinds: [String]? = nil     // what is told here, when it is told here
    public var news: [Notice]? = nil      // what happened on this Mac lately, for the Mac that tells
    public var told: [String]? = nil      // what this Mac has told, so no other one does
    public init(source: String, state: Freshness, at: Date?, change: Int = 0, on: Bool = false, target: String? = nil, sound: Bool = false, sees: [String] = []) {
        self.source = source; self.state = state; self.at = at; self.change = change; self.on = on; self.target = target; self.sound = sound; self.sees = sees
    }
    /// This Mac shows its own requests and those sent to it.
    public var receives: Bool { on && (target ?? "local") == "local" }
    /// Where a request raised there now would notify. nil: nowhere.
    public var sendsTo: String? { !on ? nil : receives ? source : target }
}

extension NeedItem {
    /// The same request by whatever route it came, and never another Mac's with the same id.
    public var key: String { (source ?? mac) + "/" + id }
    /// Belongs in the menu now.
    public func isDue(at now: Date = Date()) -> Bool { clearedAt == nil && (snoozedUntil ?? .distantPast) <= now }
    /// One reason to interrupt: raised, or back at the time the owner chose. The deadline is part of the second, so a new one is a new occasion.
    public func occasion(at now: Date = Date()) -> String? { isDue(at: now) ? key + (snoozedUntil.map { "@\(Int($0.timeIntervalSince1970))" } ?? "") : nil }
    /// An agent asked for input in so many words. Everything else stays in the menu.
    public static let asked = "request"
    /// The author in words that can go anywhere: a tool we know, or "agent".
    public var knownAuthor: String { Provider(rawValue: by) != nil || by == Self.helper ? by : "agent" }
    public static let helper = "Mac Agent Helper"
}

extension MacSnapshot {
    /// Whether this Mac's list of requests is current. Older versions say nothing about it, so the Mac's own state stands in.
    public var needsState: Freshness { desk?.state ?? state }
}

/// The one way every reader sorts the requests.
public struct RequestList: Sendable {
    public var pending: [NeedItem] = [], snoozed: [NeedItem] = [], lastKnown: [NeedItem] = []
    /// Macs whose list is not current. What waits there now is unknown.
    public var silent: [String] = []
    public var current: [String] = []
    public init(_ f: FleetSnapshot, on mac: String? = nil, id: String? = nil, now: Date = Date()) {
        for m in f.macs where mac == nil || m.id == mac { if m.needsState == .live { current.append(m.id) } else { silent.append(m.id) } }
        for n in f.needs.sorted(by: { ($0.createdAt, $0.key) < ($1.createdAt, $1.key) }) where n.clearedAt == nil && (mac == nil || n.mac == mac) && (id == nil || n.id == id) {
            if !current.contains(n.mac) { lastKnown.append(n) } else if n.isDue(at: now) { pending.append(n) } else { snoozed.append(n) }
        }
    }
    /// For an empty list: never "none" about a Mac that did not say so.
    public var nothing: String { silent.isEmpty ? "No pending items." : current.isEmpty ? "Pending items unknown." : "No pending items on responding Macs." }
}

/// What the app keeps in the helper's database about notifications. Keys only: no words, never synced, and no agent can write it.
public struct NoticeLedger: Codable, Sendable, Equatable {
    public struct Delivery: Codable, Sendable, Equatable {
        public var id: String, members: [String], at: Date, outcome: String      // reserved, accepted, failed or withdrawn
        public init(id: String, members: [String], at: Date, outcome: String = "reserved") { self.id = id; self.members = members; self.at = at; self.outcome = outcome }
    }
    public var considered: [String] = []              // occasions that were notified, or that never will be
    public var causes: [String: [String]] = [:]       // a checked condition -> the requests that wait for it, until all of them are closed
    public var delivery: Delivery?                    // the last try. One left at "reserved" by a crash counts as a try
    public var isUpgraded = false                     // the notice of the version before this was taken away
    public init() {}
    public static let gap: TimeInterval = 15 * 60
    /// A clock that was put back never earns another try.
    public func mayTry(at now: Date) -> Bool { delivery.map { abs(now.timeIntervalSince($0.at)) >= Self.gap } ?? true }
}
