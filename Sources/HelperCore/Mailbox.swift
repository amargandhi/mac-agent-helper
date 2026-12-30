import Foundation

// The mailbox: one small sealed note from each Mac in the owner's own iCloud Drive, for Macs that cannot reach each other.
// Reached directly at home, then over Tailscale, then by note, then what was last known.

/// What one Mac says of itself in its note. No titles, folders, addresses or anything an agent wrote. nil: that Mac did not know.
public struct MailNote: Codable, Sendable, Equatable {
    public struct Limit: Codable, Sendable, Equatable, Hashable {
        public var account: String, window: String, used: Int?, resets: Date?       // `account` is an `AccountUsage.id`, `window` a `LimitWindow.id`
        public init(account: String, window: String, used: Int?, resets: Date?) { self.account = account; self.window = window; self.used = used; self.resets = resets }
        public var left: Int? { used.map { max(0, 100 - $0) } }
    }
    public struct Job: Codable, Sendable, Equatable, Hashable {
        public var tool: String, since: Date?, waiting: Bool                         // waiting: for the owner
        public init(tool: String, since: Date?, waiting: Bool) { self.tool = tool; self.since = since; self.waiting = waiting }
    }
    public var n: Int64 = 0, at: Date, holds: Int = 3600                             // counter, when it was written, and for how many seconds that Mac expects it to stay true
    public var life: MacLife.State = .here, because: MacLife.Because?
    public var mains: Bool?, battery: Int?                                           // battery in percent, only off mains
    public var net: Net?, spareBytes: Int64?, room: Room.Answer?
    public var awakeUntil: Date?                                                     // it has been told to stay awake until then. nil: nothing says so
    public var working: Int?, jobs: [Job] = [], limits: [Limit] = []                 // `working` counts them all, `jobs` has eight at most
    public enum Net: String, Codable, Sendable { case cable, wifi, hotspot, none, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    public init(at: Date) { self.at = at }
}

/// The newest note of another Mac.
public struct MailSeen: Codable, Sendable, Equatable {
    public var note: MailNote, arrived: Date                                         // `arrived` by this Mac's own clock
    public init(note: MailNote, arrived: Date) { self.note = note; self.arrived = arrived }
    /// iCloud takes a while, so half as long again. After that it is only what was last known.
    public func isCurrent(at now: Date = Date()) -> Bool { note.life == .here && now.timeIntervalSince(note.at) < Double(note.holds) * 1.5 + 300 }
}

/// For the settings and the window: codes only, never a sentence.
public struct MailboxReport: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable, CaseIterable {
        case off
        case starting                                // switched on, and nothing has been tried yet
        case waitingForApp = "waiting_for_app"       // the app carries the notes and is not open
        case noDrive = "no_drive"                    // no iCloud Drive on this Mac
        case notAllowed = "not_allowed"              // macOS does not let the app into iCloud Drive
        case keyTrouble = "key_trouble"              // the Keychain did not give or take the key
        case failed                                  // the note could not be written. The next round tries again
        case waitingForMacs = "waiting_for_macs"     // all is well here, and no other Mac has left a note yet
        case ready
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .failed }
    }
    public struct Mac: Codable, Sendable, Equatable, Identifiable {
        public enum State: String, Codable, Sendable, CaseIterable {
            case ready                               // its note is here
            case needsKey = "needs_key"              // the two Macs have to reach each other once, so that both have the key
            case off                                 // the mailbox is off there
            case older                               // its app does not know the mailbox yet
            case waiting                             // both have the key. Its note has not come yet
            case otherAccount = "other_account"      // it uses another Apple Account, so its notes never come here
            case unreadable                          // a note is there, but it is damaged, sealed with another key, or an old one put back
            public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .waiting }
        }
        public var id: String, title: String, state: State, seen: MailSeen?
        public init(id: String, title: String, state: State, seen: MailSeen?) { self.id = id; self.title = title; self.state = state; self.seen = seen }
    }
    public var on: Bool, state: State, everyMac: Bool          // everyMac: switched on for all the owner's Macs, so one that is away joins when it is next reached
    public var wrote: Date?, macs: [Mac]                       // `wrote`: this Mac's own note in iCloud Drive
    public init(on: Bool, state: State, everyMac: Bool, wrote: Date?, macs: [Mac]) { self.on = on; self.state = state; self.everyMac = everyMac; self.wrote = wrote; self.macs = macs }
}

public protocol MailboxPresence: Sendable {
    /// Called on the beat with what this Mac would write now. `live`: the Macs that answer directly. Returns true when a note of another Mac came or went.
    func beat(_ note: MailNote, _ glance: Glance, live: Set<String>) async -> Bool
    /// This Mac goes to sleep or off: written at once.
    func leaving(_ note: MailNote) async
    /// By peer id. Empty while it is off.
    func notes() async -> [String: MailSeen]
}
public protocol MailboxService: MailboxPresence { // SyncKit.Mailbox
    func report() async -> MailboxReport
    func set(on: Bool, everyMac: Bool) async throws
    /// A new key for every Mac on the list. Notes sealed with the old one can no longer be read by it.
    func newKey() async throws
    /// A word from another Mac's helper, over SSH only. It can carry the key, so it is never logged or kept as a request.
    func heard(_ word: [String: JSONValue]) async throws -> JSONValue
}

/// What the helper and the app leave for each other in `mailbox`, a folder only the owner can open. The app carries sealed files and never has the key.
public struct MailErrand: Codable, Sendable, Equatable {
    public var on: Bool, mine: String?, others: [String], drop: [String]             // file names in the iCloud folder. `drop`: this Mac's own old notes, to be taken away
    public init(on: Bool, mine: String?, others: [String], drop: [String]) { self.on = on; self.mine = mine; self.others = others; self.drop = drop }
}
public struct MailCarried: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case ok, noDrive = "no_drive", notAllowed = "not_allowed", failed
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .failed } }
    public var at: Date, state: State, wrote: Date?, dropped: [String]
    public init(at: Date, state: State, wrote: Date?, dropped: [String]) { self.at = at; self.state = state; self.wrote = wrote; self.dropped = dropped }
}
public struct MailPlace: Sendable {
    public let folder: URL
    public init(_ base: URL = Paths.base) { folder = base.appending(path: "mailbox") }
    public var errand: URL { folder.appending(path: "errand.json") }
    public var carried: URL { folder.appending(path: "carried.json") }
    public func out(_ name: String) -> URL { folder.appending(path: "out").appending(path: name) }
    public func `in`(_ name: String) -> URL { folder.appending(path: "in").appending(path: name) }
    public func prepare() throws { for u in [folder, folder.appending(path: "out"), folder.appending(path: "in")] { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } }
    public func save<T: Encodable>(_ v: T, to u: URL) throws { try WholeFile.save(Wire.bytes(v), to: u) }
    public func load<T: Decodable>(_ t: T.Type, _ u: URL) -> T? { (try? Data(contentsOf: u)).flatMap { try? Wire.decoder().decode(t, from: $0) } }
    /// Nothing but our own names, so neither side can be sent to another file.
    public static func isName(_ s: String) -> Bool { s.wholeMatch(of: #/[0-9a-f]{24}\.note/#) != nil }
    public static let most = 16_384
    /// How every note begins.
    public static let mark = Data("MAHN1".utf8)
}
