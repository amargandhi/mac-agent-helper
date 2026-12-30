import Foundation
import HelperCore

/// What was deleted for good leaves the database too: its free pages, the parts of the search index that held it, and its log.
/// Each step is one short piece of writing with a rest after it, and it goes on where it was after a restart.
/// SQLite can leave a piece of a row in the unused middle of a page it once divided. Only writing the whole file anew takes that away. Nobody can write meanwhile, a second
/// for each 100 MB, so it waits until nobody is at the Mac (`isQuiet`). By then what is left is not findable by any search, only in the raw bytes.
extension RecordsStore {
    @discardableResult public func wipe(isQuiet: @Sendable () async -> Bool = { true }) async -> Bool {
        guard !isWiping else { return false }; isWiping = true; longest = .zero; defer { isWiping = false }
        do {
            guard let due = try await db.get(Wipe.key), !due.isEmpty else { return true }
            guard let file = await db.file() else { return false }
            while !Task.isCancelled {
                let stage = try await db.get(Wipe.key)?.split(separator: ",").first.map(String.init) ?? ""
                // Its rows have gone just now, and the daily copies still have the titles. The minute's look makes a new one.
                if stage == "history_fts!" { try DatabaseCare.forget(file) }
                if stage == "rewrite" { guard await isQuiet(), try await rewrite(file) else { return false }; continue }
                // Once, and not again each time the log could not be emptied.
                if stage == "files" { try DatabaseCare.forget(file, all: true); try await turn { try Wiping.done("files", $0) }; continue }
                let (more, took) = try await turn { d in let c = ContinuousClock(), a = c.now, more = try Wiping.step(d); return (more, c.now - a) }; longest = max(longest, took)
                guard more else { return try await db.get(Wipe.key) == nil }
                try await Task.sleep(for: .milliseconds(20))
            }
        } catch { report(error) }
        return false
    }
    /// False when there is no room for it now.
    private func rewrite(_ file: URL) async throws -> Bool {
        let size = Int64((try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0), free = try FileManager.default.attributesOfFileSystem(forPath: file.path)[.systemFreeSize] as? NSNumber
        guard let free, free.int64Value > size * 5 / 2 + 1_000_000_000 else { return false }
        try await vacuum(); return true
    }
}

enum Wiping {
    static func has(_ t: String, _ d: isolated Database) throws -> Bool { try !d.run("SELECT 1 x FROM sqlite_master WHERE name=?", [.text(t)]).isEmpty }
    /// This stage is over. `as`: it goes on under this name.
    static func next(as s: String? = nil, _ d: isolated Database) throws {
        let left = (try d.get(Wipe.key) ?? "").split(separator: ",").dropFirst().map(String.init); try d.set(Wipe.key, ((s.map { [$0] } ?? []) + left).joined(separator: ","))
    }
    /// Only when it is still the one: something else may have been cleared meanwhile, and that begins at the front.
    static func done(_ stage: String, _ d: isolated Database) throws {
        try d.transaction { d in if try first(d) == stage { try next(d) } }
    }
    static func first(_ d: isolated Database) throws -> String? { try d.get(Wipe.key)?.split(separator: ",").first.map(String.init) }
    static func changes(_ d: isolated Database) throws -> Int64 { try d.run("SELECT total_changes() n").first?["n"]?.int ?? 0 }

    /// False when nothing more can be done now.
    static func step(_ d: isolated Database) throws -> Bool {
        guard let now = try first(d) else { return false }
        if now == "wal" || now == "log" {
            // Somebody may be reading what is in the log. Then it is tried again in a minute.
            guard try d.run("PRAGMA wal_checkpoint(TRUNCATE)").first?["busy"]?.int == 0 else { return false }
            if now == "wal" { try done(now, d); return true }; try d.run("DELETE FROM kv WHERE k=? AND v='log'", [.text(Wipe.key)]); return try first(d) != nil
        }
        try d.run("PRAGMA secure_delete=" + (now == "blank" ? "FAST" : "ON")); try d.run("BEGIN IMMEDIATE")
        do { if try first(d) == now { try work(now, d) }; try d.run("COMMIT") } catch { _ = try? d.run("ROLLBACK"); throw error }; return true
    }
    private static func work(_ now: String, _ d: isolated Database) throws {
        switch now {
        case "words": if try !forgetWords(d) { try next(d) }
        case "pages":
            // Whatever is free is taken into use once, full of zeros.
            let size = try d.run("PRAGMA page_size").first?["page_size"]?.int ?? 4096, free = try d.run("PRAGMA freelist_count").first?["freelist_count"]?.int ?? 0
            try d.run("CREATE TABLE IF NOT EXISTS wipe_blank(x BLOB)"); if free > 0 { try d.run("INSERT INTO wipe_blank VALUES(zeroblob(?))", [.int(min(1024, free) * (size - 4))]) } else { try next(d) }
        case "blank":
            // They are empty already, so nothing is written to them again.
            if try has("wipe_blank", d) { try d.run("DELETE FROM wipe_blank WHERE rowid IN (SELECT rowid FROM wipe_blank LIMIT 4)"); if try d.run("SELECT 1 x FROM wipe_blank LIMIT 1").isEmpty { try d.run("DROP TABLE wipe_blank"); try next(d) } } else { try next(d) }
        default:
            // A search index is joined into one part, which leaves out what was deleted. The first step says that all of it is to be joined, the others go on.
            let isFirst = now.hasSuffix("!"), t = isFirst ? String(now.dropLast()) : now; guard try has(t, d) else { return try next(d) }
            if isFirst, t.hasSuffix("_words"), try dropDue(t, d) { return }
            let was = try changes(d); try d.run("INSERT INTO \(t)(\(t),rank) VALUES('merge',?)", [.int(isFirst ? -256 : 256)]); if try changes(d) - was < 2 { try next(d) } else if isFirst { try next(as: t, d) }
        }
    }
    /// The second index takes away what has gone only when it next looks. Here it goes first. True while there is more.
    private static func dropDue(_ t: String, _ d: isolated Database) throws -> Bool {
        let rows = t == "copies_words" ? "copies_text" : "history_messages"; guard try has(t + "_due", d) else { return false }
        let ids = try d.run("SELECT id FROM \(t)_due q WHERE NOT EXISTS (SELECT 1 FROM \(rows) r WHERE r.seq=q.id) LIMIT 200").compactMap { $0["id"] }
        for i in ids { try d.run("DELETE FROM \(t) WHERE rowid=?", [i]); try d.run("DELETE FROM \(t)_due WHERE id=?", [i]) }; return !ids.isEmpty
    }
    /// The words of chats that a person cleared with their words, and that the tool has no longer. True while there is more.
    private static func forgetWords(_ d: isolated Database) throws -> Bool {
        guard try has("kept_gone", d), try has("history_runs", d), let g = try d.run("SELECT rowid AS n,name FROM kept_gone WHERE clear NOT IN (SELECT id FROM kept_clear) LIMIT 1").first, let n = g["n"], let name = g["name"]?.string else { return false }
        // A path, or the id of the chat when no file of it was known any more.
        let isPath = name.contains("/"); guard isPath || name.utf8.count >= 20 else { try d.run("DELETE FROM kept_gone WHERE rowid=?", [n]); return true }
        for r in try d.run("SELECT id,path FROM history_runs WHERE \(isPath ? "substr(path,-length(?1))=?1" : "instr(path,?1)>0")", [.text(isPath && !name.hasPrefix("/") ? "/" + name : name)]) {
            guard let id = r["id"], let path = r["path"]?.string, !FileManager.default.fileExists(atPath: path) else { continue }
            // First spaces take the place of the words, just as long, and only then the rows go. While rows go, SQLite joins half empty pages, and what it moved stays readable in the
            // unused middle of a page. So nothing of these words may be there by then.
            let mine = "\(id.string ?? "")\n", from = try d.get("wipe.at").flatMap { $0.hasPrefix(mine) ? Int64($0.dropFirst(mine.count)) : nil } ?? 0
            let next = try d.run("SELECT seq FROM history_messages WHERE run=? AND seq>? ORDER BY seq LIMIT 200", [id, .int(from)]).compactMap { $0["seq"] }
            if let end = next.last?.int {
                for n in next { try d.run("UPDATE history_fts SET body=printf('%*s',length(CAST(body AS BLOB)),'') WHERE rowid=?", [n]) }; try d.set("wipe.at", mine + "\(end)"); return true
            }
            try d.run("DELETE FROM history_messages WHERE seq IN (SELECT seq FROM history_messages WHERE run=? LIMIT 200)", [id]); if try d.run("SELECT changes() n").first?["n"]?.int ?? 0 > 0 { return true }
            for (t, c) in [("history_claims", "run"), ("history_verdicts", "run"), ("run_title", "run"), ("history_runs", "id")] where try has(t, d) { try d.run("DELETE FROM \(t) WHERE \(c)=?", [id]) }
            try d.run("DELETE FROM history_files WHERE path=?", [.text(path)]); try d.run("DELETE FROM kv WHERE k='wipe.at'")
            if try has("reader_file", d) { try d.run("DELETE FROM reader_file WHERE path=?", [.text(path)]) }
        }
        try d.run("DELETE FROM kept_gone WHERE rowid=?", [n]); return true
    }
}
