import Foundation

/// One way from a Mac to another, as the helper of the first one found it. Every screen and the command line only show this.
public struct MacRoute: Codable, Sendable, Hashable, Identifiable {
    /// Fastest first, which is the order they are taken in. other: through a router, a tunnel or something that cannot be told.
    public enum Kind: String, Codable, Sendable, CaseIterable { case thunderbolt, ethernet, wifi, tailscale, other
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .other }
        public init(_ k: Connection.Kind?) { switch k { case .thunderbolt: self = .thunderbolt; case .ethernet: self = .ethernet; case .wifi: self = .wifi; default: self = .other } }
        public var title: String { switch self { case .thunderbolt: "Thunderbolt"; case .ethernet: "Ethernet"; case .wifi: "Wi-Fi"; case .tailscale: "Tailscale"; case .other: "Another way" } }
        /// A cable or a network that both Macs are on, with nothing between.
        public var isLocal: Bool { self == .thunderbolt || self == .ethernet || self == .wifi }
    }
    public var kind: Kind
    public var inUse: Bool                           // the one that chats, sync and questions take now
    public var found: Bool                           // the two Macs told each other of it. No SSH name on the list leads there
    public var last: SpeedResult?                    // the last speed test over it, with what limited it. nil: never tested
    public var id: String { kind.rawValue }
    public init(_ kind: Kind, inUse: Bool = false, found: Bool = false, last: SpeedResult? = nil) { self.kind = kind; self.inUse = inUse; self.found = found; self.last = last }
}
/// The ways to one Mac, fastest first. Empty: it cannot be reached now.
public struct MacRoutes: Codable, Sendable, Hashable, Identifiable {
    public var to: String, title: String, routes: [MacRoute]
    public var id: String { to }
    public init(to: String, title: String, routes: [MacRoute]) { self.to = to; self.title = title; self.routes = routes }
}
public extension SpeedResult {
    /// Which way a test between two Macs took.
    var route: MacRoute.Kind { overTailscale == true ? .tailscale : vpn == true ? .other : MacRoute.Kind(here?.kind) }
}
