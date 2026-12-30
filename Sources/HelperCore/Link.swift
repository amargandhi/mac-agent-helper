import Foundation

// Linking Macs through iCloud. Design: the project’s own notes. Contract: docs/CONTRACT.md, "Linking Macs".
// iCloud is a noticeboard only: each Mac leaves one card there and reads the others. Nothing else of the owner's goes to iCloud.
// The list of Macs (Config.peers) and the keys each Mac lets in stay on each Mac, so a deleted folder unlinks nothing.

/// Where linking keeps its files. AGENTHELPER_ICLOUD moves the shared folder, for tests and for a second copy.
public enum LinkPaths {
    /// The shared folder of cards: one file per Mac, named by its hardware ID.
    public static var cards: URL {
        if let h = ProcessInfo.processInfo.environment["AGENTHELPER_ICLOUD"] { return URL(fileURLWithPath: h) }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/Mac Agent Helper/Macs")
    }
    /// This Mac's own folder for linking: the app's key and the host keys it learnt from cards. 0700.
    public static var folder: URL { Paths.base.appending(path: "link") }
    /// The app's own SSH key, never the owner's. Made with ssh-keygen, ed25519, no passphrase, comment "mah:<hardware ID>".
    public static var key: URL { folder.appending(path: "mah_ed25519") }
    /// Host keys of the other Macs, written from their cards. Passed to ssh next to the owner's own known_hosts, never in place of it.
    public static var knownHosts: URL { folder.appending(path: "known_hosts") }
    /// The owner's file that sshd reads. The app only ever edits the lines between its own two markers.
    public static var authorizedKeys: URL {
        if let h = ProcessInfo.processInfo.environment["AGENTHELPER_SSH_DIR"] { return URL(fileURLWithPath: h).appending(path: "authorized_keys") }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh/authorized_keys")
    }
    public static let beginMark = "# >>> Mac Agent Helper: other Macs of this owner. Edited by the app; remove it in Settings, Macs <<<"
    public static let endMark = "# <<< Mac Agent Helper >>>"
    /// The namespace for `ssh-keygen -Y sign` and `verify` of a card.
    public static let signNamespace = "mah-card"
}

/// One Mac's card. Each Mac writes only its own, and only from its own helper.
public struct LinkCard: Codable, Sendable, Hashable {
    public var v: Int = 1
    public var uuid: String                 // hardware ID (IOPlatformUUID). The file name too
    public var id: String                   // the id this Mac gives itself (Config.macID)
    public var title: String                // the computer name, after Text.safe
    public var modelCode: String?           // "Mac16,10"
    public var user: String                 // the login name to use over SSH
    public var mahKey: String               // "ssh-ed25519 AAAA… mah:<uuid>": the app's public key on this Mac
    public var hostKeys: [String]           // this Mac's SSH host public keys, "ssh-ed25519 AAAA…"
    public var hosts: [String]              // ways to reach it, best first: "name.local", home IPv4, VPN names and addresses
    public var remoteLogin: Bool?           // whether Remote Login was on when the card was written. nil: not known
    public var appVersion: String?
    public var at: Date                     // when the card was written
    /// What this Mac's owner decided about other Macs, by hardware ID. Across all cards the newest decision about a Mac wins.
    public var decisions: [String: LinkDecision] = [:]
    /// `ssh-keygen -Y sign` over `LinkCard.signed(self)` with the app's private key. nil only while it is being made.
    public var sig: String?
    public init(uuid: String, id: String, title: String, modelCode: String? = nil, user: String, mahKey: String, hostKeys: [String], hosts: [String], remoteLogin: Bool? = nil, appVersion: String? = nil, at: Date = Date(), decisions: [String: LinkDecision] = [:], sig: String? = nil) {
        self.uuid = uuid; self.id = id; self.title = title; self.modelCode = modelCode; self.user = user; self.mahKey = mahKey; self.hostKeys = hostKeys; self.hosts = hosts; self.remoteLogin = remoteLogin; self.appVersion = appVersion; self.at = at; self.decisions = decisions; self.sig = sig
    }
    /// The exact bytes that are signed: the card without `sig`, keys sorted, dates in Wire's form.
    public static func signed(_ c: LinkCard) throws -> Data { var c = c; c.sig = nil; let e = Wire.encoder(); e.outputFormatting = [.sortedKeys]; return try e.encode(c) }
}
public struct LinkDecision: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case removed, added }
    public var kind: Kind, at: Date
    public init(_ kind: Kind, at: Date = Date()) { self.kind = kind; self.at = at }
}

/// What this Mac knows of another Mac it found through a card.
public struct LinkMac: Codable, Sendable, Identifiable, Hashable {
    public enum State: String, Codable, Sendable {
        case ready                          // on the list, and it answered over SSH lately
        case joining                        // trusted both ways from here, its answer is awaited
        case needsRemoteLogin = "needs_remote_login"   // its card says Remote Login is off
        case away                           // tried, no answer on any of its ways: asleep or another network
        case keyChanged = "key_changed"     // its card holds another app key than the one first seen. Ignored until a person decides
        case badCard = "bad_card"           // the signature does not match. Ignored
        case removed                        // the newest decision about it is "removed"
        case unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown }
    }
    public var id: String                   // hardware ID
    public var macID: String                // the id it gives itself
    public var title: String
    public var modelCode: String?
    public var hosts: [String]
    public var state: State
    public var why: String?                 // a plain sentence when the state is not ready. Never outside text unquoted
    public var cardAt: Date?                // when its card was written
    public var joinedAt: Date?              // when this Mac first trusted it
    public var listed: Bool                 // on Config.peers
    public var user: String?                // the login name its card gives, for `user@address`. nil: no good card
    /// Joining, but the owner has not approved it yet: not let in, not put on the list, not reached. Allow is link-readd. nil: not waiting
    public var waiting: Bool?
    public init(id: String, macID: String, title: String, modelCode: String? = nil, hosts: [String], state: State, why: String? = nil, cardAt: Date? = nil, joinedAt: Date? = nil, listed: Bool, user: String? = nil, waiting: Bool? = nil) {
        self.id = id; self.macID = macID; self.title = title; self.modelCode = modelCode; self.hosts = hosts; self.state = state; self.why = why; self.cardAt = cardAt; self.joinedAt = joinedAt; self.listed = listed; self.user = user; self.waiting = waiting
    }
    public var isWaiting: Bool { waiting == true }
}

/// Linking on this Mac, as one reading.
public struct LinkStatus: Codable, Sendable {
    public enum Folder: String, Codable, Sendable {
        case ok, off                        // off: linking is turned off on this Mac
        case noICloud = "no_icloud"         // iCloud Drive is not on, or not signed in
        case denied                         // macOS refused the folder
        case missing                        // the folder was gone and is being written again
        case unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown }
    }
    public var on: Bool
    public var folder: Folder
    public var remoteLoginHere: Bool?       // nil: not known
    public var me: LinkCard?                // this Mac's card as last written
    public var macs: [LinkMac]              // every other Mac with a card, newest decision applied
    public var at: Date
    /// Trouble that is not about one Mac, as `said` codes (`link.authorized_keys_marks`, `link.agentbar_missing`, ...). Empty when there is none.
    public var problems: [String]
    public init(on: Bool, folder: Folder, remoteLoginHere: Bool?, me: LinkCard?, macs: [LinkMac], at: Date = Date(), problems: [String] = []) { self.on = on; self.folder = folder; self.remoteLoginHere = remoteLoginHere; self.me = me; self.macs = macs; self.at = at; self.problems = problems }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        on = try c.decode(Bool.self, forKey: .on); folder = try c.decode(Folder.self, forKey: .folder); remoteLoginHere = try c.decodeIfPresent(Bool.self, forKey: .remoteLoginHere)
        me = try c.decodeIfPresent(LinkCard.self, forKey: .me); macs = try c.decode([LinkMac].self, forKey: .macs); at = try c.decode(Date.self, forKey: .at)
        problems = try c.decodeIfPresent([String].self, forKey: .problems) ?? []
    }
}

/// Something that happened in a round, for notices and the list of changes.
public struct LinkEvent: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case joined, waiting, removed, keyChanged = "key_changed", badCard = "bad_card", cardRewritten = "card_rewritten", removedHere = "removed_here", authorizedKeysMarks = "authorized_keys_marks", unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    public var kind: Kind, mac: String, title: String, at: Date
    public init(kind: Kind, mac: String, title: String, at: Date = Date()) { self.kind = kind; self.mac = mac; self.title = title; self.at = at }
}

/// LinkKit.LinkEngine. The helper calls `round` about once a minute and after a wake or a network change.
public protocol LinkService: Sendable {
    func status() async -> LinkStatus
    /// Writes this Mac's card if it is missing, changed or older than an hour; reads the others; brings the app's lines in
    /// authorized_keys and its known_hosts in line with the trusted cards. `listed`: the hardware IDs on Config.peers now.
    /// Returns what changed. Never throws: a problem is in `status().folder` and in the events.
    /// `answered`: when each Mac on the list (by hardware ID) last answered this Mac over SSH with a live reading. A listed Mac is `ready`
    /// only after such an answer lately; until then it is `joining`.
    func round(listed: Set<String>, answered: [String: Date]) async -> [LinkEvent]
    /// A person removed a Mac: writes the decision into this Mac's card and drops its key here at once.
    func remove(_ uuid: String) async throws
    /// A person added a Mac again after it was removed, or said yes to a changed key.
    func readd(_ uuid: String) async throws
    /// Turns linking on or off on this Mac. Off takes this Mac's card away and its lines out of authorized_keys; the list of Macs stays.
    func setOn(_ on: Bool) async throws
    /// Is Remote Login on here? Asked of the port, never of systemsetup, which needs Full Disk Access.
    func remoteLoginHere() async -> Bool?
}
extension LinkService {
    /// A round that brings no answers: no listed Mac becomes `ready` from it.
    public func round(listed: Set<String>) async -> [LinkEvent] { await round(listed: listed, answered: [:]) }
}
