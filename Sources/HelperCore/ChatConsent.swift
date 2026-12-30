import Foundation

/// The owner's yes to sharing chats, kept on this Mac: the switch, and each other Mac by its hardware id.
///
/// A `syncEnabled` or `syncChats` in the settings is not a yes by itself. Older versions saved both before chats could be copied.
/// The helper keeps `syncChats` off wherever there is no yes here, so whatever reads the list of Macs reads only what was chosen.
/// `SyncEngine.setCopiesChats` writes the switch.
public struct ChatConsent: Sendable {
    public struct State: Codable, Sendable, Equatable {
        public var on: Bool
        public var with: Set<String>
        public init(on: Bool = false, with: Set<String> = []) { self.on = on; self.with = with }

        public func allows(_ peer: PeerSpec) -> Bool {
            peer.syncChats && peer.uuid.map { with.contains($0.uppercased()) } == true
        }
    }

    public static let switchKey = "sync.chats.on"
    private static let prefix = "sync.chats.with."
    private let db: Database
    public init(_ db: Database) { self.db = db }

    public func macs() async throws -> Set<String> {
        let rows = try await db.run("SELECT k FROM kv WHERE k>=? AND k<?", [.text(Self.prefix), .text("sync.chats.with/")])
        return Set(rows.compactMap { $0["k"]?.string.map { String($0.dropFirst(Self.prefix.count)) } })
    }
    public func state() async throws -> State {
        State(on: try await db.get(Self.switchKey) == "1", with: try await macs())
    }
    /// When settings are restored the list and the database may be from different days.
    /// Clear the grants before putting the file in place so an interrupted recovery also fails closed.
    public func resetForRestoredSettings() async throws {
        try await db.transaction { d in
            try d.run("DELETE FROM kv WHERE k='sync.chats.on' OR k GLOB 'sync.chats.with.*' OR k GLOB 'sync.shared.*' OR k GLOB 'sync.agreed.*'")
        }
    }
    /// Exactly these Macs from now on.
    public func keep(_ macs: Set<String>) async throws {
        let ids = Set(macs.map { $0.uppercased() })
        try await db.transaction { d in
            try d.run("DELETE FROM kv WHERE k>=? AND k<?", [.text(Self.prefix), .text("sync.chats.with/")])
            for id in ids { try d.run("INSERT INTO kv VALUES(?,?)", [.text(Self.prefix + id), .text("1")]) }
        }
    }
    public func add(_ mac: String) async throws { try await db.set(Self.prefix + mac.uppercased(), "1") }
    public func remove(_ mac: String) async throws { try await db.run("DELETE FROM kv WHERE k=?", [.text(Self.prefix + mac.uppercased())]) }

    /// Turns `syncChats` off for every Mac without a yes here. The Macs it did that for.
    @discardableResult public func settle(_ config: ConfigStore) async throws -> [String] {
        let yes = State(with: try await macs())
        return try await config.edit { c in
            var off: [String] = []
            for i in c.peers.indices where c.peers[i].syncChats && !yes.allows(c.peers[i]) {
                c.peers[i].syncChats = false
                off.append(c.peers[i].id)
            }
            return off
        }
    }

    /// A change that stopped half way never leaves more shared than before it, and never more than now.
    /// `was`: how it stood before the change. Nil: an older version wrote it down.
    func takeBack(_ fields: [String], _ was: State?) async throws {
        let now = try await state()
        if fields.contains("macs.share_chats"), now.on, was?.on != true { try await db.set(Self.switchKey, "0") }
        if fields.contains("macs.others"), let was { try await keep(now.with.intersection(was.with)) }
    }
}
