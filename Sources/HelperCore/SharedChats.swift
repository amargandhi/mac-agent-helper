import Foundation

/// Where another Mac's chats lie in the shared folder, as the last complete copy left them. SyncKit notes it, `SharedChatSearching` reads it.
/// It is no permission. `now` asks the owner's choice each time, and a Mac that said no has no note.
public struct SharedChatFolder: Codable, Sendable, Equatable {
    /// The other Mac's hardware id, `StorageRoot.id`, the library's own id, and the name of the folder below `chats`.
    public var mac: String, root: String, library: String, folder: String
    /// When all of its chats were last surely copied.
    public var at: Date
    public init(mac: String, root: String, library: String, folder: String, at: Date) { self.mac = mac.uppercased(); self.root = root; self.library = library; self.folder = folder; self.at = at }
    /// One plain name. It becomes part of a path.
    public var isPlain: Bool { !folder.hasPrefix(".") && (1...200).contains(folder.utf8.count) && folder.utf8.allSatisfy { $0 > 32 && $0 != 47 && $0 < 127 } && UUID(uuidString: mac) != nil }
}

public struct SharedChats: Sendable {
    public struct Place: Sendable { public var peer: PeerSpec, folder: SharedChatFolder, root: StorageRoot }
    private static let prefix = "sync.shared."
    /// A file of the search in these folders, so that taking the app away finds it.
    package static func isIndex(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && UUID(uuidString: String(parts[0])) != nil && ["sqlite", "sqlite-wal", "sqlite-shm"].contains(parts[1])
    }
    private let db: Database
    public init(_ db: Database) { self.db = db }

    public func keep(_ f: SharedChatFolder) async throws {
        guard f.isPlain else { return }
        let text = String(decoding: try Wire.encoder().encode(f), as: UTF8.self)
        if try await db.get(Self.prefix + f.mac) != text { try await db.set(Self.prefix + f.mac, text) }
    }
    /// That Mac said no, or it was taken off the list. Silence is not a no.
    public func forget(_ mac: String) async throws { try await db.run("DELETE FROM kv WHERE k=?", [.text(Self.prefix + mac.uppercased())]) }
    /// The folders whose chats may be searched at this moment: sharing is on here, that Mac is chosen here, it has not said no, and the folder is the one in use.
    public func now(_ c: Config) async throws -> [Place] {
        let consent = try await ChatConsent(db).state()
        guard c.syncEnabled, consent.on, let root = c.roots.first(where: { $0.id == c.libraryRootID }) else { return [] }
        var out: [Place] = []
        for p in c.peers where consent.allows(p) {
            guard let mac = p.uuid?.uppercased(), let text = try await db.get(Self.prefix + mac),
                  let f = try? Wire.decoder().decode(SharedChatFolder.self, from: Data(text.utf8)), f.mac == mac, f.root == root.id, f.isPlain else { continue }
            out.append(Place(peer: p, folder: f, root: root))
        }
        return out
    }
}

/// What the shared copies of one Mac say, while that Mac does not answer.
public struct SharedFound: Sendable {
    public var chats: [PastChat], at: Date, root: String
    /// Every copy was read for finding.
    public var isComplete: Bool
    public init(chats: [PastChat], at: Date, root: String, isComplete: Bool) { self.chats = chats; self.at = at; self.root = root; self.isComplete = isComplete }
}
/// Finding a chat of another Mac in its shared copy. HistoryKit.SharedSearch. Nothing here is counted, so no token is counted twice.
public protocol SharedChatSearching: Sendable {
    /// Reads what is new in the shared folders, and drops everything that may no longer be searched. False when something is left to read.
    @discardableResult func index(deadline: TimeInterval) async -> Bool
    /// `peer`: the id on this Mac's list. nil: its chats are not shared here, or their folder cannot be read now.
    func past(_ words: String, of peer: String, project: String?, skip: String?, limit: Int) async throws -> SharedFound?
    /// Drops what may no longer be searched. Asked after every change to sharing.
    func settle() async
}
