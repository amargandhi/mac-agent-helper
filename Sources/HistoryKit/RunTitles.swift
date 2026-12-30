import Foundation
import HelperCore
import SQLite3

/// The best name each chat really has. In order: the one a person or an agent gave it here, what T3 Code calls it or what a sub-agent was started for, the name its tool gave it or
/// its owner chose, the first line that was typed, and for a sub-agent with none of those the chat it belongs to.
/// Names stay on the Mac that has the chat, but for the ones given here: those are choices and are told to every Mac of the owner.
enum RunTitles {
    /// Before the id of a chat, in the list of choices. "chat/" says which project it is in.
    static let key = "title/"
    /// The first words, up to an empty line, without the marks of a list or a heading. nil when nothing can be shown.
    static func line(_ text: String) -> String? {
        guard Clean.allowed(text) else { return nil }
        let start = text.prefix(4000).drop { !$0.isLetter && !$0.isNumber && !"/\"'(“‘".contains($0) }, end = start.range(of: "\n\n")?.lowerBound ?? start.endIndex
        return Clean.label(String(start[..<end]))
    }
    static func isInside(_ path: String?) -> Bool { path?.contains("/subagents/") ?? false }
    /// The names given here, for chats of any Mac.
    static func given(_ ids: [String], _ db: isolated Database) throws -> [String: String] {
        var out: [String: String] = [:]; for start in stride(from: 0, to: ids.count, by: 400) { let part = ids[start..<min(start + 400, ids.count)]
            for r in try db.run("SELECT k,v FROM project_entry WHERE v IS NOT NULL AND k IN (\(repeatElement("?", count: part.count).joined(separator: ",")))", part.map { .text(key + $0) }) { if let k = r["k"]?.string, let v = r["v"]?.string { out[String(k.dropFirst(key.count))] = v } } }
        return out
    }
    /// Worked out when it is asked for, so nothing has to be read again when a chat gets a better name.
    static func find(_ ids: [String], _ db: isolated Database) throws -> [String: String] { try find(ids, inner: false, db) }
    private static func find(_ ids: [String], inner: Bool, _ db: isolated Database) throws -> [String: String] {
        var out: [String: String] = [:], left: [(id: String, chat: String?)] = []; let ids = Array(Set(ids))
        for start in stride(from: 0, to: ids.count, by: 400) { let whole = ids[start..<min(start + 400, ids.count)]
            out.merge(try given(Array(whole), db)) { $1 }
            let part = whole.filter { out[$0] == nil }; if part.isEmpty { continue }
            for r in try db.run("""
                SELECT h.id,h.title,h.path,t.title given,(SELECT c.text FROM usage_name n JOIN usage_request q ON q.run=n.id JOIN usage_name c ON c.id=q.chat WHERE n.text=h.id LIMIT 1) chat
                FROM history_runs h LEFT JOIN run_title t ON t.run=h.id WHERE h.id IN (\(repeatElement("?", count: part.count).joined(separator: ",")))
                """, part.map(Database.Value.text)) {
                guard let id = r["id"]?.string else { continue }
                if let t = r["given"]?.string ?? r["title"]?.string { out[id] = t; continue }
                let path = r["path"]?.string, inside = isInside(path)
                // .../CHAT/subagents/agent-x.jsonl
                let folder = inside ? path?.range(of: "/subagents/").map { String(path![..<$0.lowerBound]) }.map { ($0 as NSString).lastPathComponent } : nil
                let chat = r["chat"]?.string.flatMap { $0 == id || $0.isEmpty ? nil : $0 } ?? folder
                if inside || chat != nil { left.append((id, chat)); continue }
                try Task.checkCancellation()        // cleaning a name takes longer than finding it, and nobody waits for those of a caller who has gone
                if let words = try db.run("SELECT substr(f.body,1,4000) t FROM history_messages m JOIN history_fts f ON f.rowid=m.seq WHERE m.run=? AND m.kind='prompt' ORDER BY m.at,m.seq LIMIT 1", [.text(id)]).first?["t"]?.string, let t = line(words) { out[id] = t }
            }
        }
        if !left.isEmpty {
            let above = inner ? [:] : try find(left.compactMap(\.chat), inner: true, db)
            for (id, chat) in left { out[id] = chat.flatMap { above[$0] }.map { Text.safe("Sub-agent of " + $0, max: 80) } ?? "Sub-agent" }
        }
        return out
    }

    /// Claude Code keeps what a sub-agent was started for in a small file beside its chat.
    static func inside(_ db: Database, rest: Double? = nil, since: Double? = nil) async throws -> Int {
        var titles = 0, pace = Pace(rest: rest ?? 0, end: .infinity)
        while !Task.isCancelled {
            let batch = try await insideBatch(db, atMost: 500, since: since); titles += batch.titles
            if rest == nil || batch.looked < 500 { break }
            await pace.breathe()
        }
        return titles
    }
    private static func insideBatch(_ db: Database, atMost n: Int, since: Double?) async throws -> (looked: Int, titles: Int) {
        struct About: Decodable { var description: String?, parentAgentId: String? }
        let rows = try await db.run("SELECT h.id,h.path FROM history_runs h LEFT JOIN run_title t ON t.run=h.id WHERE t.run IS NULL AND h.id IS NOT NULL AND h.tool='claude' AND h.path LIKE '%/subagents/%'\(since == nil ? "" : " AND h.last_seen>=?2") ORDER BY h.last_seen DESC LIMIT ?1", [.int(Int64(n))] + (since.map { [.real($0)] } ?? []))
        let found = rows.compactMap { r -> (String, String?, String?)? in
            guard let id = r["id"]?.string, let p = r["path"]?.string else { return nil }
            let url = URL(fileURLWithPath: String(p.dropLast(p.hasSuffix(".zst") ? 10 : 6)) + ".meta.json"), size = (try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]))
            guard Clean.canRead(url), size?.isRegularFile == true, size?.fileSize ?? .max < 1 << 20, let d = try? Data(contentsOf: url), !JSONDepth.isTooDeep(d, limit: JSONDepth.object), let a = try? JSONDecoder().decode(About.self, from: d) else { return (id, nil, nil) }
            return (id, a.description.flatMap(line), Clean.id(a.parentAgentId))
        }
        guard !found.isEmpty else { return (0, 0) }
        try await db.transaction { db in for (id, title, parent) in found {
            try db.run("INSERT INTO run_title SELECT ?1,?2,?3 WHERE EXISTS (SELECT 1 FROM history_runs WHERE id=?1) ON CONFLICT DO NOTHING", [.text(id), .optional(title), .optional(parent)])
            if parent != nil { try db.run("INSERT INTO run_dirty SELECT id,1 FROM usage_name WHERE text=? ON CONFLICT(run) DO UPDATE SET n=n+1", [.text(id)]) }
        } }
        return (rows.count, found.filter { $0.1 != nil }.count)
    }

    /// The names of T3 Code's threads, by the id of the Claude or Codex chat behind each. Only those two things are read from its database.
    static func t3(_ url: URL) -> [String: String]? {
        // A link on the way to it is followed once, here. The file itself must be no link.
        guard let folder = realpath(url.deletingLastPathComponent().path, nil) else { return nil }; let place = String(cString: folder) + "/" + url.lastPathComponent; free(folder)
        var p: OpaquePointer?; guard Clean.canRead(URL(fileURLWithPath: place)), sqlite3_open_v2(place, &p, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else { sqlite3_close(p); return nil }
        defer { sqlite3_close(p) }; sqlite3_busy_timeout(p, 500); sqlite3_exec(p, "PRAGMA trusted_schema=OFF", nil, nil, nil)
        var s: OpaquePointer?; let sql = """
            SELECT json_extract(p.payload_json,'$.nativeThreadRef.nativeId'),t.title FROM orchestration_v2_projection_provider_threads p JOIN orchestration_v2_projection_threads t ON t.thread_id=p.thread_id
            WHERE t.deleted_at IS NULL AND t.title IS NOT NULL AND json_valid(p.payload_json) ORDER BY p.updated_at
            """
        guard sqlite3_prepare_v2(p, sql, -1, &s, nil) == SQLITE_OK else { return nil }; defer { sqlite3_finalize(s) }
        func text(_ i: Int32) -> String? { sqlite3_column_text(s, i).map { String(cString: $0) } }
        var out: [String: String] = [:]
        while true { switch sqlite3_step(s) { case SQLITE_ROW: if let id = Clean.id(text(0)), let t = text(1).flatMap(line), !["New thread", "New chat", "Untitled"].contains(t) { out[id] = t }; case SQLITE_DONE: return out; default: return nil } }
    }
    static func save(t3 new: [String: String], _ db: Database) async throws -> Int {
        let old = Dictionary(try await db.run("SELECT run,title FROM run_title").compactMap { r in r["run"]?.string.map { ($0, r["title"]?.string) } }, uniquingKeysWith: { a, _ in a })
        let changed = new.filter { old[$0.key] != .some($0.value) }; guard !changed.isEmpty else { return 0 }
        try await db.transaction { db in for (id, t) in changed { try db.run("INSERT INTO run_title(run,title) SELECT ?1,?2 WHERE NOT EXISTS (SELECT 1 FROM kv WHERE k='records.chats') OR EXISTS (SELECT 1 FROM history_runs WHERE id=?1) ON CONFLICT(run) DO UPDATE SET title=excluded.title", [.text(id), .text(t)]) } }
        return changed.count
    }
}
