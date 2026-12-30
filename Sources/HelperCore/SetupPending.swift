import Foundation

/// A change writes the settings file first and its history after that. What the file held is kept here in between,
/// so a helper that stopped half way puts it back when it starts. Then either both are new, or both are as they were.
extension SetupStore {
    struct Pending: Codable { var fields: [String], config: Config, sharing: ChatConsent.State? = nil }     // sharing: nil from an older version

    public func begin(_ id: String, _ fields: Set<String>, _ old: Config) async throws {
        let sharing = try await ChatConsent(db).state()
        try await db.run("INSERT OR REPLACE INTO setup_pending VALUES(?,?)", [.text(id), .text(String(decoding: try Wire.encoder().encode(Pending(fields: fields.sorted(), config: old, sharing: sharing)), as: UTF8.self))])
    }
    public func drop(_ id: String) async throws { try await db.run("DELETE FROM setup_pending WHERE id=?", [.text(id)]) }
    /// Before anything reads the settings. Doing it twice does no harm. The fields it put back.
    @discardableResult public func recover(_ store: ConfigStore) async throws -> [String] {
        try await recoverWithReport(store).restored
    }
    /// One field, as it was in `o`. The rest may be somebody else's since.
    public static func putBack(_ field: String, _ c: inout Config, _ o: Config) throws {
        guard let spec = SetupFields.byID[field], spec.canRestore else {
            throw Failure(.failed, "These could not be put back: \(Text.safe(field)).")
        }
        switch spec.other {
        case nil: spec.config?.undo(&c, o)
        case .peers: c.peers = o.peers
        case .driveNames: c.driveLabels = o.driveLabels
        case .accountNames: c.accountNames = o.accountNames
        case .folders: c.extraClaudeConfigDirs = o.extraClaudeConfigDirs
        case .historyPlace: c.roots.removeAll { r in !o.roots.contains { $0.id == r.id } }      // only a place this change put on the list
        case .awakeMode:
            c.awakeMode = o.awakeMode
            c.awakeUntil = o.awakeUntil
        case .proxy: c.proxy = o.proxy
        case .keptElsewhere: return
        }
    }
}
