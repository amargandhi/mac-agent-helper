import Foundation

/// Tailscale on one Mac, as its own command tells it. This app only reads it: nothing in Tailscale is ever changed, started or signed in to.
public struct Tailnet: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable, CaseIterable {
        case absent                                    // not on this Mac
        case off                                       // there, but switched off or not running
        case signedOut = "signed_out"                  // only its owner can sign in
        case waiting                                   // signed in, and an administrator still has to let this Mac in
        case starting, on, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown }
    }
    public enum Kind: String, Codable, Sendable { case app, brew, other
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .other } }
    public var state: State
    public var kind: Kind?                             // the copy that was asked. nil: none here
    public var app: String?                            // the full path of its app, for a button that opens it. nil: there is only a command
    public var copies: Int                             // how many run or could run here. Two of them get in each other's way
    public var node: String?                           // which one on the owner's tailnet this Mac is. Only between his own Macs, never in facts.json, never on a screen
    public var at: Date
    public init(_ state: State, kind: Kind? = nil, app: String? = nil, copies: Int = 0, node: String? = nil, at: Date = Date()) { self.state = state; self.kind = kind; self.app = app; self.copies = copies; self.node = node; self.at = at }
    public var bare: Tailnet { var t = self; t.node = nil; t.app = nil; return t }
    /// The same but for when it was read, so that a new reading of the same is no news.
    public func isSame(as o: Tailnet?) -> Bool { guard var o else { return false }; o.at = at; return o == self }
}

/// How this Mac reaches another one now. Set by the Mac that asks.
public struct MacWay: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case home, tailscale, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    public var kind: Kind, since: Date                 // since: when this way was taken
    public init(_ kind: Kind, since: Date) { self.kind = kind; self.since = since }
}

/// "Available until 16:00": somebody's word that this Mac stays where it is, on and reachable. It keeps nothing awake.
/// It ends by itself at that time, and when the Mac sleeps, restarts or its user signs out.
public struct HereUntil: Codable, Sendable, Hashable {
    public var until: Date, since: Date
    public var by: String                              // "owner", or the agent that said it
    public init(until: Date, since: Date = Date(), by: String) { self.until = until; self.since = since; self.by = by }
    public static let longest: TimeInterval = 7 * 86400
    public func holds(at now: Date = Date()) -> Bool { until > now }
}

/// What matters to a job that takes a while: does the Mac stay, on mains, with an internet connection that has not dropped. nil is not known, never no.
public struct Staying: Sendable, Hashable {
    public var until: Date?, mains: Bool?, steady: Bool?
    /// An internet connection counts as steady when it has been the same for this long.
    public static let settled: TimeInterval = 600
    public init(_ m: MacSnapshot, now: Date = Date()) {
        until = m.here.flatMap { $0.holds(at: now) ? $0.until : nil }
        mains = m.condition?.onMains ?? m.host?.knownOnBattery.map { !$0 }
        if let n = m.network { steady = !n.online || n.connection?.kind == .hotspot ? false : n.connection?.since.map { now.timeIntervalSince($0) >= Self.settled } }
    }
    /// Among Macs with the same answer the higher goes first. `end`: when the job would be done.
    public func rank(until end: Date?) -> Int { (until.map { end == nil || $0 >= end! } == true ? 4 : 0) + (mains == true ? 2 : mains == nil ? 1 : 0) + (steady == true ? 2 : steady == nil ? 1 : 0) }
}
