import Foundation

/// Keep what the Mac said so silence alone never means sleep.
public struct MacLife: Codable, Sendable, Hashable {
    /// A newer Mac may know other ways to leave.
    public enum State: String, Codable, Sendable {
        case here, asleep, off, signedOut = "signed_out", unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown }
    }
    /// An unfamiliar reason need not cost us the state.
    public enum Because: String, Codable, Sendable {
        case lid, restart, shutdown, logout, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown }
    }
    public var isAway: Bool { state == .asleep || state == .off || state == .signedOut }
    public var asked: Bool? = nil    // macOS asked about idle sleep just before leaving
    public var state: State, because: Because?, at: Date     // when this Mac heard it, by its own clock
    public init(state: State, because: Because? = nil, at: Date) { self.state = state; self.because = because; self.at = at }
}

/// Number each word so a late one cannot undo a newer one.
public struct LifeWord: Codable, Sendable, Hashable {
    public var n: Int64, state: MacLife.State, because: MacLife.Because?, uuid: String
    public init(n: Int64, state: MacLife.State, because: MacLife.Because? = nil, uuid: String) { self.n = n; self.state = state; self.because = because; self.uuid = uuid }
    public var args: [String: JSONValue] {
        var a: [String: JSONValue] = ["n": .number(Double(n)), "life": .string(state.rawValue), "uuid": .string(uuid)]
        if let because { a["because"] = .string(because.rawValue) }
        return a
    }
    public init?(_ args: [String: JSONValue]) {
        guard let number = args["n"]?.double, let n = Int64(exactly: number), (0..<(1 << 53)).contains(n),
              let life = args["life"]?.string, let state = MacLife.State(rawValue: life), state != .unknown,
              let uuid = args["uuid"]?.string, UUID(uuidString: uuid) != nil else { return nil }
        self.init(n: n, state: state, because: args["because"]?.string.map { MacLife.Because(rawValue: $0) ?? .unknown }, uuid: uuid)
    }
}

/// A move can break the old connections just as sleep can.
public enum BackAgain: Sendable { case woke, moved }

/// Let the helper hear about sleep without waiting for its next reading.
public protocol LifeWatching: Sendable {
    /// macOS waits up to two seconds for leaving. Back means awake or on another network and ready to call.
    func followLife(leaving: @escaping @Sendable (MacLife) async -> Void, back: @escaping @Sendable (BackAgain) async -> Void) async
    /// nil when only this program is stopping.
    func ending() async -> MacLife?
    /// Check with every ordinary reading in case we missed the wake.
    func lookAwake() async
    func askBeforeSleep(_ keep: @escaping @Sendable () async -> Bool) async
}
public extension LifeWatching {
    func askBeforeSleep(_ keep: @escaping @Sendable () async -> Bool) async {}
}

/// Neon's words. The table in all languages is the project’s own notes. What crosses between Macs is `MacLife`, so each one can say it in its own language.
public enum LifeWords {
    public static func sentence(_ l: MacLife, clock: (Date) -> String) -> String {
        let t = clock(l.at)
        switch (l.state, l.because) {
        case (.asleep, .lid): return "It went to sleep at \(t), lid closed."
        case (.asleep, _): return "It went to sleep at \(t)."
        case (.off, .restart): return "A restart began at \(t)."
        case (.off, _): return "It was shutting down at \(t)."
        case (.signedOut, _): return "The user was logging out at \(t)."
        case (.here, _), (.unknown, _): return ""
        }
    }
    /// For the list of what happened, where the time stands beside it.
    public static func event(_ l: MacLife, mac: String) -> String {
        switch (l.state, l.because) {
        case (.off, .restart): "\(mac) began restarting."
        case (.off, _): "\(mac) started shutting down."
        case (.signedOut, _): "The user on \(mac) logged out."
        case (.asleep, _), (.here, _), (.unknown, _): "\(mac) went to sleep."
        }
    }
}
