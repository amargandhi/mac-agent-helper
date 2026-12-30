import Foundation

public enum RecordGroup: String, Codable, Sendable, CaseIterable { case tokens, limits, chats }

public struct RecordsPreview: Codable, Sendable, Equatable {
    public let group: RecordGroup, rows: Int, from: Date?, to: Date?, bytes: Int64, mark: String
    public init(group: RecordGroup, rows: Int, from: Date?, to: Date?, bytes: Int64, mark: String) {
        self.group = group; self.rows = rows; self.from = from; self.to = to; self.bytes = bytes; self.mark = mark
    }
}

public struct ClearedRecords: Codable, Sendable, Equatable, Identifiable {
    public let id: String, group: RecordGroup, at: Date, until: Date, rows: Int, bytes: Int64
    public init(id: String, group: RecordGroup, at: Date, until: Date, rows: Int, bytes: Int64) {
        self.id = id; self.group = group; self.at = at; self.until = until; self.rows = rows; self.bytes = bytes
    }
}

public protocol RecordsService: Sendable {
    func preview(_ group: RecordGroup) async throws -> RecordsPreview
    func clear(_ group: RecordGroup, mark: String) async throws -> ClearedRecords
    func cleared() async -> [ClearedRecords]
    func restore(_ id: String) async throws
    func deleteNow(_ id: String) async throws
    func purgeOld() async
    /// What was deleted for good goes from the database's free pages, its search index and its log too. True when nothing is left to do.
    /// `isQuiet`: nobody is at the Mac, so the file may be written anew. It is asked right before.
    @discardableResult func wipe(isQuiet: @Sendable () async -> Bool) async -> Bool
}

/// When a person cleared the app's own records of each kind. `records.chats` in kv is the newest of these times that was not put back.
/// It counts only for a file that was read before. One that comes in later was never cleared, however old it is, and is on the list `records_late` until the next clear.
public enum Cleared {
    package static let table = "CREATE TABLE IF NOT EXISTS records_cleared(id TEXT PRIMARY KEY, what TEXT, at REAL, state TEXT, rows INTEGER, bytes INTEGER, from_at REAL, to_at REAL)"

    public static func all(_ group: String, _ d: isolated Database) throws -> [Double] {
        try (d.get("records.\(group).all") ?? d.get("records." + group) ?? "").split(separator: ",").compactMap { Double($0) }
    }
    public static func set(_ group: String, _ times: [Double], _ d: isolated Database) throws {
        guard let last = times.max() else { try d.run("DELETE FROM kv WHERE k IN (?,?)", [.text("records." + group), .text("records.\(group).all")]); return }
        // Whatever came in late until now is in this clear.
        if try !d.run("SELECT 1 x FROM sqlite_master WHERE name='records_late'").isEmpty { try d.run("DELETE FROM records_late WHERE list LIKE '%.'||? AND at<?", [.text(group), .real(last)]) }
        try d.set("records.\(group).all", times.map { String($0) }.joined(separator: ",")); try d.set("records." + group, String(last))
    }
    /// What is not newer than this stays gone when a file is read from its beginning. nil: nothing of it was cleared.
    /// `files`: the lists of what was read, the reader's own first. A tool may move a chat to another folder or pack it, so a name of its own, long and with figures, is looked for too.
    public static func since(_ group: String, _ path: String, files: [String], _ d: isolated Database) throws -> Double? {
        guard let at = try d.get("records." + group).flatMap(Double.init) else { return nil }
        try d.run("CREATE TABLE IF NOT EXISTS records_late(list TEXT NOT NULL, name TEXT NOT NULL, at REAL NOT NULL, PRIMARY KEY(list,name)) WITHOUT ROWID")
        let file = (path as NSString).lastPathComponent, last = file.hasSuffix(".zst") ? String(file.dropLast(4)) : file, isOwn = last.utf8.count >= 20 && last.contains(where: \.isNumber), name = isOwn ? "/" + last : path, list = files[0] + "." + group
        if let late = try d.run("SELECT at FROM records_late WHERE list=? AND name=?", [.text(list), .text(name)]).first?["at"]?.double, late >= at { return nil }
        for f in files where try !d.run("SELECT 1 x FROM sqlite_master WHERE name=?", [.text(f)]).isEmpty {
            if try !d.run("SELECT 1 x FROM \(f) WHERE path=?", [.text(path)]).isEmpty { return at }
            if isOwn, try !d.run("SELECT 1 x FROM \(f) WHERE substr(path,-length(?1))=?1 OR substr(path,-length(?2))=?2 LIMIT 1", [.text(name), .text(name + ".zst")]).isEmpty { return at }
            // The list itself was lost. What was cleared before that is told by its date.
            if let lost = try d.get("records.lost." + f).flatMap(Double.init), let before = try all(group, d).filter({ $0 <= lost }).max() { return before }
        }
        try d.run("INSERT OR REPLACE INTO records_late VALUES(?,?,?)", [.text(list), .text(name), .real(at)]); return nil
    }
}
