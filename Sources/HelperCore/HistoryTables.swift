import Foundation

/// The list of copies, in the helper's database. BackupKit writes it, HistoryKit searches it. The lists on the drive hold the
/// same, so it can be made again from them.
public enum HistoryTables {
    public static func prepare(_ db: Database) async throws {
        for s in ["""
            CREATE TABLE IF NOT EXISTS copies_version(
              id TEXT NOT NULL, place TEXT NOT NULL, mac TEXT NOT NULL, provider TEXT NOT NULL, kind TEXT NOT NULL, key TEXT NOT NULL,
              chat TEXT NOT NULL, title TEXT NOT NULL, project TEXT, started REAL, last REAL, copied REAL NOT NULL, checked REAL,
              waiting INTEGER NOT NULL, bytes INTEGER NOT NULL, damaged INTEGER NOT NULL DEFAULT 0, record TEXT NOT NULL, PRIMARY KEY(place,id))
            """,
            "CREATE INDEX IF NOT EXISTS copies_version_key ON copies_version(key,copied)",
            "CREATE INDEX IF NOT EXISTS copies_version_chat ON copies_version(chat)",
            "CREATE INDEX IF NOT EXISTS copies_version_time ON copies_version(checked)",
            "CREATE TABLE IF NOT EXISTS copies_part(place TEXT NOT NULL, name TEXT NOT NULL, mac TEXT NOT NULL, bytes INTEGER NOT NULL, waiting INTEGER NOT NULL, looked REAL NOT NULL, bad INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(place,name))",
            "CREATE TABLE IF NOT EXISTS copies_list(place TEXT NOT NULL, mac TEXT NOT NULL, name TEXT NOT NULL, PRIMARY KEY(place,mac,name))",
            "CREATE TABLE IF NOT EXISTS copies_seen(path TEXT PRIMARY KEY, provider TEXT NOT NULL, kind TEXT NOT NULL, key TEXT NOT NULL, stamp TEXT NOT NULL, rules INTEGER NOT NULL, version TEXT, left TEXT)",
            // Where the next copy of a file goes on, without reading what comes before. See `Resume` in BackupKit/CopiesWriter.swift.
            "CREATE TABLE IF NOT EXISTS copies_resume(path TEXT PRIMARY KEY, resume TEXT NOT NULL)",
            "CREATE TRIGGER IF NOT EXISTS copies_forget_resume AFTER DELETE ON copies_seen BEGIN DELETE FROM copies_resume WHERE path=old.path; END",
            "CREATE TABLE IF NOT EXISTS copies_run(job TEXT PRIMARY KEY, started REAL NOT NULL, finished REAL, why TEXT NOT NULL, state TEXT NOT NULL, checked INTEGER NOT NULL DEFAULT 0, waiting INTEGER NOT NULL DEFAULT 0, skipped INTEGER NOT NULL DEFAULT 0, uncopied INTEGER NOT NULL DEFAULT 0, problem TEXT)",
            // The last whole copy of a chat whose original got shorter, or was written over. It stays until the original has all of it again.
            "CREATE TABLE IF NOT EXISTS copies_short(key TEXT PRIMARY KEY, version TEXT NOT NULL)",
            // The very drive and folder behind a place. `was`: this queue belonged to a place whose name now means another drive.
            "CREATE TABLE IF NOT EXISTS copies_place(place TEXT PRIMARY KEY, drive TEXT NOT NULL, path TEXT NOT NULL, was TEXT)",
            // Every version that was deleted because it was past its days. Written in the same step.
            "CREATE TABLE IF NOT EXISTS copies_gone(id TEXT PRIMARY KEY, place TEXT NOT NULL, mac TEXT NOT NULL, key TEXT NOT NULL, title TEXT NOT NULL, copied REAL NOT NULL, bytes INTEGER NOT NULL, at REAL NOT NULL, days INTEGER NOT NULL, who TEXT NOT NULL)",
            // The words of one version. `key` is that version. copies_cut: one that was too long to read all of.
            "CREATE TABLE IF NOT EXISTS copies_cut(version TEXT PRIMARY KEY)",
            "CREATE INDEX IF NOT EXISTS copies_seen_version ON copies_seen(version)",
            "CREATE TABLE IF NOT EXISTS copies_text(seq INTEGER PRIMARY KEY, key TEXT NOT NULL, at REAL)",
            "CREATE INDEX IF NOT EXISTS copies_text_key ON copies_text(key)",
            "CREATE TABLE IF NOT EXISTS copies_indexed(key TEXT PRIMARY KEY, version TEXT NOT NULL)",
            "CREATE VIRTUAL TABLE IF NOT EXISTS copies_fts USING fts5(body)",
            "CREATE TRIGGER IF NOT EXISTS copies_remove_text AFTER DELETE ON copies_text BEGIN DELETE FROM copies_fts WHERE rowid=old.seq; END"
        ] { try await db.run(s) }
        // Raise the number when what was noted down here can no longer be relied on. Every file is then looked at once more, and every copy read for searching again.
        if try await db.get("copies.tables") != "2" { for t in ["seen", "text", "indexed"] { try await db.run("DELETE FROM copies_" + t) }; try await db.set("copies.tables", "2") }
    }
}

/// The choices as they are inside one transaction, so that a change made meanwhile is either seen or comes after.
public struct HistoryPolicy: Sendable, Equatable {
    public var plan: HistoryPlan, daysChosenAt: Date?, paused: Bool             // daysChosenAt: nil when it was not a person
    public var mark = ""                                                        // every choice about history and when the days were chosen. Another one: something was changed
    public static func read(_ d: isolated Database) throws -> HistoryPolicy {
        let rows = try d.run("SELECT field,value FROM setup_choice ORDER BY field"), v = rows.reduce(into: [String: JSONValue]()) { o, r in if let k = r["field"]?.string, let x = r["value"]?.string.flatMap({ try? Wire.decoder().decode(JSONValue.self, from: Data($0.utf8)) }) { o[k] = x } }
        let m = try d.run("SELECT person,at FROM setup_mark WHERE field='history.keep_days'").first, p = try d.run("SELECT v FROM kv WHERE k='history.paused'").first?["v"]?.string, first = try d.run("SELECT v FROM kv WHERE k=?", [.text(HistoryPlan.firstKey)]).first?["v"]?.string, level = try d.run("SELECT v FROM kv WHERE k=?", [.text(HistoryPlan.levelKey)]).first?["v"]?.string
        let mark = rows.filter { $0["field"]?.string?.hasPrefix("history.") == true }.map { "\($0["field"]?.string ?? "")=\($0["value"]?.string ?? "")" }.joined(separator: "\n") + "\n\(m?["person"]?.int ?? 0) \(m?["at"]?.double ?? 0)"
        return HistoryPolicy(plan: HistoryPlan(HistoryPlan.levelled(HistoryPlan.filled(v, first: first), first: level)), daysChosenAt: m?["person"]?.int == 1 ? m?["at"]?.double.map { Date(timeIntervalSince1970: $0) } : nil, paused: p == "1", mark: mark)
    }
}
