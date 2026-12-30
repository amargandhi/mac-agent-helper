import Foundation
import Synchronization

/// How a Mac is on the network. Never the Wi-Fi network's name, an address or a hardware number.
public struct Connection: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case wifi, ethernet, thunderbolt, hotspot, none, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown }
        public var title: String { switch self { case .wifi: "Wi-Fi"; case .ethernet: "Ethernet"; case .thunderbolt: "Thunderbolt"; case .hotspot: "Phone hotspot"; case .none: "Not connected"; case .unknown: "Not known" } }
    }
    public enum Signal: String, Codable, Sendable { case strong, fair, weak, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown }
        /// Near a border the last word stays, so a signal that wavers is not a list of changes.
        public static func of(dBm: Int, last: Signal? = nil) -> Signal? {
            guard dBm < 0, dBm > -120 else { return nil }      // 0 is what macOS gives when there is none
            func word(_ x: Int) -> Signal { x >= -60 ? .strong : x >= -72 ? .fair : .weak }
            if let last, last != .unknown, word(dBm + 3) == last || word(dBm - 3) == last { return last }; return word(dBm)
        }
    }
    public var kind: Kind
    /// What the two ends of the link agreed, not what gets through it. nil: macOS does not say.
    public var linkMbps: Double?
    public var signal: Signal?       // Wi-Fi only
    public var since: Date?          // when it last changed. nil: not known, for example because nobody was watching
    public init(_ kind: Kind, linkMbps: Double? = nil, signal: Signal? = nil, since: Date? = nil) { self.kind = kind; self.linkMbps = linkMbps; self.signal = signal; self.since = since }

    /// The speed of a Wi-Fi link moves all the time. Only another way of being connected, another cable speed or another word for the signal is a change.
    public func isSame(as o: Connection) -> Bool { kind == o.kind && signal == o.signal && (kind == .wifi || kind == .hotspot || linkMbps == o.linkMbps) }
    /// "Wi-Fi, strong signal, 1.2 Gbps link"
    public var words: String { ([kind.title] + [signal.flatMap { $0 == .unknown ? nil : "\($0.rawValue) signal" }, linkMbps.map { Self.rate($0) + " link" }].compactMap { $0 }).joined(separator: ", ") }
    /// Whether Apple's name for a port means a cable from Mac to Mac. The Ethernet port of a dock can be called "Thunderbolt Ethernet Slot 1".
    public static func isThunderbolt(_ hardware: String?) -> Bool { hardware?.contains("Thunderbolt") == true && hardware?.contains("Ethernet") == false }
    /// Whether a port, by the name macOS gives it, belongs to a VPN.
    public static func isTunnel(_ port: String) -> Bool { ["utun", "ipsec", "ppp", "tun", "tap", "wg"].contains { port.hasPrefix($0) } }
    public static func rate(_ mbps: Double) -> String {
        if mbps >= 1000 { let g = (mbps / 100).rounded() / 10; return (g == g.rounded() ? "\(Int(g))" : "\(g)") + " Gbps" }
        return mbps >= 10 ? "\(Int(mbps.rounded())) Mbps" : "\((mbps * 10).rounded() / 10) Mbps"
    }
}

/// One line of how a Mac's connection changed.
public struct ConnectionChange: Codable, Sendable, Hashable {
    public var at: Date; public var connection: Connection
    public init(at: Date, connection: Connection) { self.at = at; self.connection = connection }
}

/// A helper that is told of changes in the connection. Only its events are used: nothing is asked again and again.
public protocol ConnectionWatching: Sendable {
    func connections() async -> AsyncStream<Connection>
    /// One network port by the name macOS gives it, such as "bridge0". It need not be the one that leads to the internet.
    func connection(through port: String) async -> Connection?
}

/// What was measured. Speeds are in bytes a second; people see internet and Mac to Mac in Mbps, drives in MB/s.
public struct SpeedFigures: Codable, Sendable, Hashable {
    public var down: Double?, up: Double?            // into this Mac (download, received, read) and out of it (upload, sent, written)
    public var roundTripMs: Double?
    public var usedBytes: Int64
    public var limit: String?                        // what held it back, as a code for SpeedLimit. nil: not known
    public init(down: Double? = nil, up: Double? = nil, roundTripMs: Double? = nil, usedBytes: Int64 = 0, limit: String? = nil) { self.down = down; self.up = up; self.roundTripMs = roundTripMs; self.usedBytes = usedBytes; self.limit = limit }
}

public struct SpeedResult: Codable, Sendable, Identifiable, Hashable {
    public enum Kind: String, Codable, Sendable { case internet, mac, drive, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    public var id: String, kind: Kind, at: Date
    public var from: String                          // the Mac that ran it
    public var to: String?, toTitle: String?         // the other Mac or the drive. nil for the internet
    public var figures: SpeedFigures
    public var here: Connection?, there: Connection? // how each end was connected at the time
    public var vpn: Bool?                            // whether it went through a VPN. nil: not known
    public var overTailscale: Bool? = nil            // a Mac test that went over Tailscale
    public var medium: String?                       // a drive: internal, ssd, hdd, network. nil: macOS does not say
    public init(id: String, kind: Kind, at: Date, from: String, to: String? = nil, toTitle: String? = nil, figures: SpeedFigures, here: Connection? = nil, there: Connection? = nil, vpn: Bool? = nil, medium: String? = nil) { self.id = id; self.kind = kind; self.at = at; self.from = from; self.to = to; self.toTitle = toTitle; self.figures = figures; self.here = here; self.there = there; self.vpn = vpn; self.medium = medium }

    public static func rate(_ bytes: Double, _ kind: Kind) -> String {
        if kind != .drive { return Connection.rate(bytes * 8 / 1e6) }
        let m = bytes / 1e6; return m >= 1000 ? "\((m / 100).rounded() / 10) GB/s" : m >= 10 ? "\(Int(m.rounded())) MB/s" : "\((m * 10).rounded() / 10) MB/s"
    }
    /// "Down 541 Mbps, up 179 Mbps, round trip 112 ms"
    public var words: String {
        let w = kind == .drive ? ("Read", "write") : kind == .mac ? ("Receive", "send") : ("Down", "up")
        func one(_ n: String, _ v: Double?) -> String { "\(n) " + (v.map { Self.rate($0, kind) } ?? "not measured") }
        return ([one(w.0, figures.down), one(w.1, figures.up)] + (figures.roundTripMs.map { ["round trip " + ($0 < 10 ? "\(($0 * 10).rounded() / 10)" : "\(Int($0.rounded()))") + " ms"] } ?? [])).joined(separator: ", ")
    }
}

/// What held a test back, where the figures show it. Anything less certain is left unsaid.
public enum SpeedLimit {
    /// `sshBusy`: how much of one processor core the SSH connection used here, 0 to 1.
    public static func of(_ kind: SpeedResult.Kind, _ f: SpeedFigures, here: Connection?, there: Connection? = nil, sshBusy: Double? = nil, shared: Bool = false) -> String? {
        if kind == .mac, shared { return "shared" }
        // A Thunderbolt cable carries several times what SSH can: 38 Gbps without it and 9 with it, measured between two Macs. There SSH is what holds it back, although the work is spread
        // over the core that encrypts here, the one there and macOS, so none of them is quite full.
        if kind == .mac, let b = sshBusy, b >= (here?.kind == .thunderbolt && there?.kind == .thunderbolt ? 0.6 : 0.85) { return "ssh" }
        guard let best = [f.down, f.up].compactMap({ $0 }).max().map({ $0 * 8 / 1e6 }), best > 0 else { return nil }
        // A cable gives nearly all of its speed. Wi-Fi gives well under what the link says, even with nothing else on it.
        func full(_ c: Connection?) -> Double? { guard let c, let m = c.linkMbps, m > 0, best / m < 1.1 else { return nil }; return best / m >= (c.kind == .wifi ? 0.5 : c.kind == .hotspot ? 2 : 0.8) ? m : nil }
        switch (full(here), kind == .mac ? full(there) : nil) {
        case (nil, nil): return nil
        case (let a?, let b?): return b < a ? "far-link" : "link"
        case (_?, nil): return "link"
        case (nil, _?): return "far-link"
        }
    }
    public static func words(_ r: SpeedResult) -> String? {
        func link(_ c: Connection?) -> String { c.map { $0.kind == .wifi ? "Wi-Fi" : "\($0.kind.title) cable" } ?? "connection" }
        switch r.figures.limit {
        case "ssh": return "SSH encryption was the limit, not the network."
        case "shared": return "Other work was using the same SSH connection, so the true speed may be higher."
        case "link": return "The \(link(r.here)) of the Mac that ran it was the limit."
        case "far-link": return "The other Mac’s \(link(r.there)) was the limit."
        default: return nil
        }
    }
    /// The same as a code. docs/CONTRACT.md, "Sentences in other languages".
    public static func said(_ r: SpeedResult) -> Said? {
        guard let l = r.figures.limit, ["ssh", "shared", "link", "far-link"].contains(l) else { return nil }; let c = l == "link" ? r.here : l == "far-link" ? r.there : nil
        guard l == "link" || l == "far-link" else { return Said("speed.limit.\(l)") }
        return Said("speed.limit.\(l == "link" ? "link" : "far").\([.wifi, .ethernet, .thunderbolt].contains(c?.kind) ? c!.kind.rawValue : "other")")
    }
}

/// What a test will do, said before it starts.
public struct SpeedPlan: Codable, Sendable, Hashable {
    public var kind: SpeedResult.Kind, seconds: Int
    public var maxBytes: Int64?                      // nil: the test itself has no limit but its time
    public var text: String
    public var refused: String?                      // why it will not start as asked
    public var said: [Said]? = nil, refusedSaid: Said? = nil      // both texts as codes. nil from an older helper
    public var route: MacRoute.Kind? = nil           // which way a test to another Mac would take. nil: not a Mac, not known, or an older helper
    public init(kind: SpeedResult.Kind, seconds: Int, maxBytes: Int64?, text: String, refused: String? = nil) { self.kind = kind; self.seconds = seconds; self.maxBytes = maxBytes; self.text = text; self.refused = refused }
}

/// Each test is short and moves at most this much.
public enum SpeedCaps {
    public static let internetSeconds = 12, secondsEachWay = 4.0
    public static let macBytes: Int64 = 500_000_000, driveBytes: Int64 = 1_000_000_000      // each way for a Mac; written, then read back, for a drive
    /// Over a cable the time is the limit. 500 MB are through a Thunderbolt cable in half a second, which is too short for a steady figure.
    public static let cableBytes: Int64 = 6_000_000_000
    public static func macBytes(over k: MacRoute.Kind?) -> Int64 { k == .thunderbolt || k == .ethernet ? cableBytes : macBytes }
}

/// The tests that need nothing but this Mac.
public protocol SpeedTesting: Sendable {
    func internetSpeed() async throws -> LinkResult
    /// Writes one new file of our own in `folder`, reads it back past macOS's own memory, and removes it.
    func driveSpeed(folder: URL, bytes: Int64, seconds: Double) async throws -> SpeedFigures
}
/// Over SSH, the way the app reaches that Mac. Cancelling the task stops any of these tests soon after, and leaves nothing behind.
public protocol LinkTesting: Sendable {
    func linkSpeed(peer: String, bytes: Int64, seconds: Double) async throws -> LinkResult
    /// The same over one certain way, whichever is in use. It never falls back to another one.
    func linkSpeed(peer: String, over: MacRoute.Kind, bytes: Int64, seconds: Double) async throws -> LinkResult
    /// The ways to that Mac, fastest first, without their tests. `now`: reach it first and take the best way there is. Otherwise only what is known and answers.
    func routes(to peer: String, now: Bool) async -> [MacRoute]
    /// Why that Mac cannot be reached, when it was just tried. Nothing is asked for this. nil: it was reached, or nobody tried.
    func silence(of peer: String) async -> String?
}
public extension LinkTesting {
    func silence(of peer: String) async -> String? { nil }
    func routes(to peer: String, now: Bool) async -> [MacRoute] { [] }
    func linkSpeed(peer: String, over: MacRoute.Kind, bytes: Int64, seconds: Double) async throws -> LinkResult { throw Failure(.failed, "This helper cannot choose the way for a test. Nothing was tested.") }
}
/// `sshBusy`: the part of one processor core that SSH used here. `port`: the network port the test really went through, when that is known.
/// `shared`: it had to use a connection that other work was sending over at that moment.
/// `there`: what kind of port the other Mac had this very connection on, as it says itself. nil: it did not say.
public struct LinkResult: Sendable { public var figures: SpeedFigures, sshBusy: Double?, port: String?, shared: Bool, there: Connection.Kind?, overTailscale = false
    public init(figures: SpeedFigures, sshBusy: Double? = nil, port: String?, shared: Bool = false, there: Connection.Kind? = nil) { self.figures = figures; self.sshBusy = sshBusy; self.port = port; self.shared = shared; self.there = there } }
/// Tells a thread that is measuring that nobody wants the result any more.
public final class SpeedStop: Sendable {
    private let on = Atomic(false); public init() {}
    public var isOn: Bool { on.load(ordering: .relaxed) }
    public func stop() { on.store(true, ordering: .relaxed) }
}
