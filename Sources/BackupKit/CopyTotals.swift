import Foundation
import HelperCore

/// One set of counts, keyed by the exact inputs to the queries. The database also has writers outside CopiesEngine.
/// The triggers are local to the helper's connection and roll back with the write. Other connections change data_version.
struct CopyTotals: Sendable {
    struct Stamp: Equatable, Sendable {
        var place: String, mac: String, roots: [String], revision: Int64, external: Int64
    }
    var counts = CopyCounts(), byProvider: [String: CopiesStatus.Tally] = [:], skipped: [String: Int] = [:]
    var damaged = 0, older = 0, away = 0, complete = true

    static func watch(_ db: Database) async throws {
        try await db.run("CREATE TEMP TABLE IF NOT EXISTS copies_change(id INTEGER PRIMARY KEY, revision INTEGER NOT NULL)")
        try await db.run("INSERT OR IGNORE INTO temp.copies_change VALUES(1,0)")
        for table in ["copies_version", "copies_part", "copies_seen"] {
            for action in ["INSERT", "UPDATE", "DELETE"] {
                try await db.run("CREATE TEMP TRIGGER IF NOT EXISTS \(table)_\(action) AFTER \(action) ON main.\(table) BEGIN UPDATE copies_change SET revision=revision+1; END")
            }
        }
    }

    static func stamp(_ db: Database, _ place: String, _ mac: String, _ roots: [String]) async throws -> Stamp? {
        guard let r = try await db.run("SELECT revision,data_version FROM temp.copies_change,pragma_data_version").first,
              let revision = r["revision"]?.int, let external = r["data_version"]?.int else { return nil }
        return Stamp(place: place, mac: mac, roots: roots, revision: revision, external: external)
    }

    /// Keep separate reads so that a caller can get in between two large counts. As before, a failed query leaves the others intact.
    static func read(_ db: Database, _ place: String, _ mac: String, _ roots: [String], previous: CopyTotals?) async -> CopyTotals {
        let here: [Database.Value] = [.text(place), .text(mac)]
        var o = CopyTotals(), complete = true
        func rows(_ sql: String, _ args: [Database.Value]) async -> [[String: Database.Value]]? {
            do { return try await db.run(sql, args) }
            catch { complete = false; return nil }
        }
        func number(_ sql: String, _ args: [Database.Value]) async -> Int? {
            guard let value = await rows(sql, args)?.first?["n"]?.int else { complete = false; return nil }
            return Int(value)
        }
        o.counts.items = await number("SELECT COUNT(DISTINCT key) AS n FROM copies_version WHERE place=? AND mac=? AND waiting=0 AND damaged=0", here) ?? previous?.counts.items ?? 0
        o.counts.versions = await number("SELECT COUNT(*) AS n FROM copies_version WHERE place=? AND mac=? AND waiting=0 AND damaged=0", here) ?? previous?.counts.versions ?? 0
        o.counts.waiting = await number("SELECT COUNT(DISTINCT key) AS n FROM copies_version WHERE place=? AND mac=? AND waiting=1 AND damaged=0", here) ?? previous?.counts.waiting ?? 0
        o.counts.bytes = await rows("SELECT COALESCE(SUM(bytes),0) AS n FROM copies_part WHERE place=? AND mac=?", here)?.first?["n"]?.int ?? previous?.counts.bytes ?? 0
        if let group = await rows("SELECT provider,COUNT(DISTINCT CASE WHEN waiting=0 AND damaged=0 THEN key END) AS a,COUNT(DISTINCT CASE WHEN waiting=1 AND damaged=0 THEN key END) AS b FROM copies_version WHERE place=? AND mac=? AND kind IN ('chats','subagents','archived') GROUP BY provider", here) {
            for r in group { if let p = r["provider"]?.string { o.byProvider[p] = .init(saved: Int(r["a"]?.int ?? 0), left: Int(r["b"]?.int ?? 0)) } }
        } else { o.byProvider = previous?.byProvider ?? [:] }
        o.damaged = await number("SELECT COUNT(DISTINCT key) AS n FROM copies_version v WHERE place=? AND mac=? AND damaged=1 AND NOT EXISTS(SELECT 1 FROM copies_version w WHERE w.place=v.place AND w.key=v.key AND w.damaged=0)", here) ?? previous?.damaged ?? 0
        if let group = await rows("SELECT left,COUNT(*) AS n FROM copies_seen WHERE left IS NOT NULL AND left NOT LIKE 'kind:%' AND left<>'empty' GROUP BY left", []) {
            for r in group { if let why = r["left"]?.string { o.skipped[why] = Int(r["n"]?.int ?? 0) } }
        } else { o.skipped = previous?.skipped ?? [:] }
        o.older = await number("SELECT COUNT(*) AS n FROM copies_version WHERE kind<>'pictures' AND json_extract(record,'$.rules')<?", [.int(Int64(ChatFilter.rules))]) ?? previous?.older ?? 0
        let places = String(decoding: (try? JSONEncoder().encode(roots)) ?? Data("[]".utf8), as: UTF8.self)
        o.away = await number("SELECT COUNT(DISTINCT key) AS n FROM copies_version WHERE waiting=1 AND damaged=0 AND place NOT IN (SELECT value FROM json_each(?))", [.text(places)]) ?? previous?.away ?? 0
        o.complete = complete
        return o
    }
}
