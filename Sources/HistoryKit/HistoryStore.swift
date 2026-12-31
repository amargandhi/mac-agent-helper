import Foundation
import HelperCore
import SQLite3

extension Database.Value {
    static func optional(_ s: String?) -> Self { s.map(Self.text) ?? .null }
    static func timestamp(_ d: Double?) -> Self { d.map(Self.real) ?? .null }
}

struct Checkpoint: Codable, Sendable {
    var offset: Int64 = 0
    var kept: Int64?                     // last message confirmed on a reread
    var skipping = false
    var deep: Int?                       // lines that were not read, because too many values stand inside each other in them
    var long: Int?                       // lines too long to read that are not known to be the output of a tool
    var cleared: Bool?
    var gone: Double?                    // what is not newer than this was cleared by a person, and this file is read from its beginning again
    var identity: UInt64 = 0
    var tail: String?
    var id: String?
    var tool: String?
    var started: Double?
    var last: Double?
    var ended: Double?
    var model: String?
    var effort: String?
    var project: String?
    var title: String?
    var author: String?
    var origin: String?
    var answerSeen: Bool?
    var mirror: String?                  // the last message, and every form it has been written in
    var mirrorKind: String?
    var lines: [String]?, waiting: [String: String]?      // the last lines, and summaries of lines not seen yet, by a hash of their id
    var named: String?, suggested: String?  // the name its owner gave a chat, and the one the tool thought of
    var ownFrom: Int?                    // a Codex helper's file starts with its parent's lines. Its own have this number or a higher one

    var isPast: Bool { gone.map { (last ?? 0) <= $0 } ?? false }
    /// Only what is needed to go on, as `RecordFiles.boundaries` keeps it.
    mutating func forget() { kept = nil; started = nil; last = nil; ended = nil; title = nil; named = nil; suggested = nil; lines = nil; waiting = nil; mirror = nil; mirrorKind = nil; answerSeen = nil }
}

struct Batch: Sendable {
    struct Message: Sendable {
        let id: String, kind: String, author: String, at: Double
        let body: String?
    }
    var messages: [Message] = []
    var bytes = 0
}

struct SavedChat: Sendable {
    let file: TranscriptFile
    var state: Checkpoint
    let batch: Batch
    let reset: Bool, complete: Bool
    let generation: String?
    /// How far the chat was read when this reading began. nil: nobody else can have read it since.
    var found: HistoryStore.Found? = nil
}

/// The rows of chats that a walk left something of behind, and the last row there was then.
struct LeftOut: Sendable { var last: Int64 = -1, some: Set<Int64> = [] }

extension HistoryEngine {
    /// Called in the restore transaction, before any restored text can be searched.
    package static func repairRestoredChats(_ db: isolated Database, after high: Int64) throws {
        try HistoryStore.maskAgain(db, fromThree: false, all: true, restoredAfter: high)
    }
}

enum HistoryStore {
    private static let schema = [
        RuleQueue.rules, RuleQueue.files, RuleQueue.running,
        """
        CREATE TABLE IF NOT EXISTS history_files(
          path TEXT PRIMARY KEY, size INTEGER, modified REAL, complete INTEGER, state BLOB)
        """,
        """
        CREATE TABLE IF NOT EXISTS history_runs(
          id TEXT PRIMARY KEY, path TEXT UNIQUE, tool TEXT, started REAL, last_seen REAL, ended REAL,
          project TEXT, model TEXT, effort TEXT, title TEXT, author TEXT)
        """,
        "CREATE INDEX IF NOT EXISTS history_recent ON history_runs(last_seen)",
        "CREATE INDEX IF NOT EXISTS history_left ON history_files(path) WHERE complete IS NOT 1",
        "CREATE TABLE IF NOT EXISTS history_claims(run TEXT PRIMARY KEY,outcome TEXT,detail TEXT)",
        """
        CREATE TABLE IF NOT EXISTS history_messages(
          seq INTEGER PRIMARY KEY,run TEXT,mid TEXT,kind TEXT,author TEXT,at REAL,UNIQUE(run,mid,kind))
        """,
        "CREATE INDEX IF NOT EXISTS history_message_time ON history_messages(at)",
        "CREATE VIRTUAL TABLE IF NOT EXISTS history_fts USING fts5(body)",
        """
        CREATE TRIGGER IF NOT EXISTS history_remove_text AFTER DELETE ON history_messages
          BEGIN DELETE FROM history_fts WHERE rowid=old.seq; END
        """,
        // Tokens are counted in usage_request now. This older table is no longer written; it is kept for chats
        // whose file went before they were counted again.
        """
        CREATE TABLE IF NOT EXISTS history_usage(
          run TEXT,mid TEXT,tool TEXT,at REAL,hour INTEGER,model TEXT,input INTEGER,output INTEGER,
          PRIMARY KEY(run,mid))
        """,
        "CREATE INDEX IF NOT EXISTS history_usage_time ON history_usage(at)",
        "CREATE INDEX IF NOT EXISTS history_usage_hour ON history_usage(tool,hour)"
    ]

    /// True for a run whose older figures still stand, because its file has not been counted to its end since. While they
    /// do, what has been counted of it so far is left out of the same sum, so it changes over in one step.
    static func onlyOld(_ run: String) -> String { "\(run) IN (SELECT run FROM usage_old)" }
    static func notOld(_ run: String) -> String { "\(run) NOT IN (SELECT n.id FROM usage_old o JOIN usage_name n ON n.text=o.run)" }
    static func createOld(_ db: isolated Database) throws {
        guard try db.run("SELECT 1 x FROM sqlite_master WHERE name='usage_old'").isEmpty else { return }
        try db.run("CREATE TABLE usage_old(run TEXT PRIMARY KEY) WITHOUT ROWID")
        try db.run("INSERT INTO usage_old SELECT DISTINCT run FROM history_usage h WHERE run IS NOT NULL AND NOT EXISTS (SELECT 1 FROM history_runs o JOIN usage_file f ON f.path=o.path AND f.size>=0 WHERE o.id=h.run)")
    }
    /// The file at this path has been counted to its end, and the text index knows which run it holds.
    static func retireOld(_ path: Database.Value, _ db: isolated Database) throws {
        for r in try db.run("DELETE FROM usage_old WHERE run IN (SELECT o.id FROM history_runs o JOIN usage_file f ON f.path=o.path AND f.size>=0 WHERE o.path=?) RETURNING run", [path]) {
            try db.run("INSERT INTO usage_dirty SELECT DISTINCT hour FROM history_usage WHERE run=? ON CONFLICT DO NOTHING", [r["run"]!])
            try db.run("INSERT INTO usage_dirty SELECT DISTINCT CAST(at/3600 AS INTEGER)*3600 FROM usage_request WHERE run=(SELECT id FROM usage_name WHERE text=?) ON CONFLICT DO NOTHING", [r["run"]!])
        }
    }

    /// "1" after the first walk. Search also checks whether that walk left gaps.
    static let readOnce = "history_read_once"
    // A completed walk with unread files is not a backlog to retry continuously.
    static let gaps = "history_index_gaps"
    /// What the last walk could not read, counted at its end. See `PastGap`.
    static let left = "history_left_out"
    // Keep the file format at 3. Raising it would make the installed reader discard every
    // checkpoint on rollback, even for a database it only opens to answer one question.
    private static let version = "3"
    private static let maskVersion = "4"
    // A previous app replacing a checkpoint also fires the trigger. The current writer
    // clears its own entry in the same transaction. Only files written by an older app
    // need attention on return, so a missing chat never loses another line on each switch.
    static func watchMask(_ table: String) -> String {
        let column = table == "history_files" ? "path" : "key"
        return """
        CREATE TRIGGER IF NOT EXISTS \(table)_mask AFTER INSERT ON \(table)
          BEGIN INSERT INTO history_mask_due VALUES('\(table)',new.\(column)) ON CONFLICT DO NOTHING; END
        """
    }
    static func prepare(_ db: Database) async throws {
        try await db.transaction { db in
            for statement in schema { try db.run(statement) }
            // Chats are not rated. The empty table an older helper made goes; ratings an earlier build saved stay.
            if try db.run("SELECT 1 x FROM sqlite_master WHERE type='table' AND name='history_verdicts'").isEmpty == false, try db.run("SELECT 1 x FROM history_verdicts LIMIT 1").isEmpty {
                try db.run("DROP TABLE history_verdicts")
            }
            try db.run("CREATE TABLE IF NOT EXISTS history_mask_due(src TEXT, file TEXT, PRIMARY KEY(src,file)) WITHOUT ROWID")
            // During a downgrade, restoring an archive bypasses file checkpoints. Keep
            // the restore marker even after the old helper removes its archive and log row.
            try db.run(Cleared.table)
            try db.run("""
                CREATE TRIGGER IF NOT EXISTS history_restore_mask AFTER UPDATE OF state ON records_cleared
                WHEN new.what='chats' AND new.state='restoring_done' AND old.state='saved'
                BEGIN INSERT OR IGNORE INTO history_mask_due VALUES('restored',new.id); END
                """)
            // Copies can first be enabled during a rollback. If the table appeared without
            // its trigger, include the older copy index before serving the first search.
            let missing = try db.run("""
                SELECT name FROM sqlite_master AS t WHERE t.type='table' AND name IN ('history_files','copies_indexed')
                  AND NOT EXISTS (SELECT 1 FROM sqlite_master WHERE type='trigger' AND name=t.name||'_mask')
                """).compactMap { $0["name"]?.string }
            for table in missing { try db.run(watchMask(table)) }
            let unchecked = try missing.contains("history_files") || (missing.contains("copies_indexed") && !db.run("SELECT 1 FROM copies_indexed LIMIT 1").isEmpty)
            let old = try db.get("history_version") ?? ""
            let all = try unchecked || old != version || db.get("history_mask") != maskVersion
            if try all || !db.run("SELECT 1 FROM history_mask_due LIMIT 1").isEmpty {
                // Older helpers leave no list of the restored row IDs. Recheck the live
                // history once. Do not re-mask unrelated saved copies.
                let restored = try !db.run("SELECT 1 FROM history_mask_due WHERE src='restored' LIMIT 1").isEmpty
                try maskAgain(db, fromThree: old == version && !restored, all: all, restoredDuringRollback: restored)
                try db.run("DELETE FROM history_mask_due")
                if all { try db.set("history_mask", maskVersion) }
                if old != version { try db.set("history_version", version) }
            }
            // The counter's number is looked at too: when it is an older one, an older version has been back in between.
            if try old != version || !["3", UsageStore.version].contains(db.get("usage_version") ?? "") {
                try db.run("UPDATE history_files SET complete=0,state=NULL"); try db.set(readOnce, "0")
                // Copies are read by the same rules. Until each has had its turn, what was read of it before can still be found.
                if try !db.run("SELECT 1 x FROM sqlite_master WHERE name='copies_indexed'").isEmpty { try db.run("UPDATE copies_indexed SET version='~'||version WHERE version NOT LIKE '~%'") }
            }
            try db.run("UPDATE history_runs SET model=NULL WHERE model='<synthetic>'")      // an older version took it for a model
        }
        try await WordIndex.history.prepare(db)
    }

    /// The old reader could have hidden the second label itself. Masking that text again would leave its value in plain sight, so what follows
    /// each mark goes as well, at once and in both indexes. The rest of the message stays: if the source never returns, it is nowhere else.
    /// The usual search and copy queues bring the exact words back from source. Neither the labels beside counts nor the counts changed.
    fileprivate static func maskAgain(_ db: isolated Database, fromThree: Bool, all: Bool, restoredDuringRollback: Bool = false, restoredAfter: Int64? = nil) throws {
        let tables = Set(try db.run("SELECT name FROM sqlite_master WHERE type='table'").compactMap { $0["name"]?.string })
        try db.run("CREATE TEMP TABLE mask_again(id INTEGER PRIMARY KEY)")
        try db.run("CREATE TEMP TABLE mask_scope(id INTEGER PRIMARY KEY)")
        for name in ["history", "copies"] where tables.contains(name + "_fts") {
            if restoredAfter != nil && name != "history" { continue }
            let restricted = !all && !(restoredDuringRollback && name == "history")
            if restricted {
                try db.run("DELETE FROM mask_scope")
                let touched = name == "history" ? """
                    SELECT m.seq FROM history_mask_due q JOIN history_runs r ON r.path=q.file
                      JOIN history_messages m ON m.run=r.id WHERE q.src='history_files'
                    """ : """
                    SELECT t.seq FROM history_mask_due q JOIN copies_indexed c ON c.key=q.file
                      JOIN copies_text t ON t.key=c.version WHERE q.src='copies_indexed'
                    """
                guard try db.changes("INSERT INTO mask_scope " + touched) > 0 else { continue }
            }
            let scope = restoredAfter.map { " AND rowid>\($0)" } ?? (restricted ? " AND rowid IN (SELECT id FROM mask_scope)" : "")
            let fts = name + "_fts", words = name + "_words", second = tables.contains(words)
            if try db.changes("INSERT INTO mask_again SELECT rowid FROM \(fts) WHERE \(fts) MATCH 'removed' AND instr(body,?)" + scope, [.text(Clean.mark)]) > 0 {
                if name == "history" {
                    try db.run("""
                        UPDATE history_files SET complete=0,state=NULL WHERE path IN (
                          SELECT r.path FROM mask_again a CROSS JOIN history_messages m ON m.seq=a.id JOIN history_runs r ON r.id=m.run)
                        """)
                    try db.set(readOnce, "0")
                } else {
                    try db.run("""
                        UPDATE copies_indexed SET version='~'||version WHERE version NOT LIKE '~%' AND version IN (
                          SELECT t.key FROM mask_again a CROSS JOIN copies_text t ON t.seq=a.id)
                        """)
                }
            }
            // In 3 only 'basic' could pass over the next label without leaving a mark. It can end a longer word or be
            // split by invisible signs, so a whole-word MATCH would miss it. Earlier readers kept raw text or nothing.
            var after: Int64 = restoredAfter ?? 0
            while let row = try db.run("""
                SELECT rowid AS id,body FROM \(fts) WHERE rowid>?\(scope) AND body IS NOT NULL AND
                  (? OR rowid IN (SELECT id FROM mask_again) OR body LIKE '%basic%' OR (length(body)<>length(CAST(body AS BLOB)) AND body LIKE '%b%'))
                ORDER BY rowid LIMIT 1
                """, [.int(after), .int(fromThree ? 0 : 1)]).first, let id = row["id"]?.int, let body = row["body"]?.string {
                after = id
                let safe = autoreleasepool { Clean.maskedAfterMarks(body) }
                guard !safe.utf8.elementsEqual(body.utf8) else { continue }
                try db.run("UPDATE \(fts) SET body=? WHERE rowid=?", [.text(safe), .int(id)])
                if second {
                    try db.run("DELETE FROM \(words) WHERE rowid=?", [.int(id)])
                    try db.run("INSERT OR IGNORE INTO \(words)_due VALUES(?)", [.int(id)])
                }
            }
            try db.run("DELETE FROM mask_again")
        }
        try db.run("DROP TABLE temp.mask_scope")
        try db.run("DROP TABLE temp.mask_again")
    }

    /// A walk is over. A file that waits and is certainly not there any more will never be read (again): it waits no longer, and no note of where
    /// to go on says that what is known of it came from an older version, or is only a part. Then what is missing is counted.
    /// True when a chat was given up on. `rows` is kept from one walk to the next, so that only what was saved since is gone through.
    @discardableResult static func finish(_ db: Database, files failed: Int, roots: [String], _ rows: inout LeftOut) async throws -> Bool {
        let waiting = try await db.run("SELECT path FROM history_files WHERE complete IS NOT 1").compactMap { $0["path"]?.string }
        let lost = waiting.filter { p in (!p.hasPrefix("/Volumes/") || roots.contains { p.hasPrefix($0 + "/") }) && HistoryEngine.isGone(p) }
        for start in stride(from: 0, to: lost.count, by: 200) {
            let some = lost[start..<min(start + 200, lost.count)]
            for r in try await db.atomically({ d in try some.flatMap { try d.run("UPDATE history_files SET complete=1,state=NULL WHERE path=? AND complete IS NOT 1 RETURNING rowid n", [.text($0)]) } }) { if let n = r["n"]?.int { rows.some.insert(n) } }
        }
        // A save gives a row a new, higher rowid. So below the last one only the rows that were among them can still be, and the others need not be read.
        let last = try await db.run("SELECT max(rowid) n FROM history_files").first?["n"]?.int ?? 0, held = "[" + rows.some.sorted().map(String.init).joined(separator: ",") + "]"
        let part = "CAST(state AS TEXT) LIKE '%\"deep\":%' OR CAST(state AS TEXT) LIKE '%\"long\":%'", found = try await db.run("""
            SELECT rowid n,state IS NOT NULL part FROM history_files WHERE rowid>?1 AND (complete=1 AND state IS NULL OR \(part))
            UNION ALL SELECT f.rowid,f.state IS NOT NULL FROM json_each(?2) j CROSS JOIN history_files f ON f.rowid=j.value WHERE f.rowid<=?1 AND (f.complete=1 AND f.state IS NULL OR \(part.replacingOccurrences(of: "state", with: "f.state")))
            """, [.int(rows.last), .text(held)])
        rows.last = last; rows.some = Set(found.compactMap { $0["n"]?.int }); let parts = found.count { $0["part"]?.int == 1 }, bare = found.compactMap { $0["part"]?.int == 1 ? nil : $0["n"]?.int }
        // An older version kept no words of a message that it left out, only that there was one.
        let gone = bare.isEmpty ? 0 : try await db.run("""
            SELECT count(*) n FROM json_each(?) j CROSS JOIN history_files f ON f.rowid=j.value JOIN history_runs r ON r.path=f.path WHERE f.complete=1 AND f.state IS NULL
              AND EXISTS (SELECT 1 FROM history_messages m WHERE m.run=r.id AND NOT EXISTS (SELECT 1 FROM history_fts_docsize z WHERE z.id=m.seq))
            """, [.text("[" + bare.map(String.init).joined(separator: ",") + "]")]).first?["n"]?.int ?? 0
        let text = "\(failed) \(parts) \(gone)"; if try await db.get(left) != text { try await db.set(left, text) }
        return !lost.isEmpty
    }

    static func save(_ db: Database, file: TranscriptFile, state: Checkpoint, batch: Batch,
                     reset: Bool, complete: Bool, generation: String? = nil) async throws -> Bool {
        let one = SavedChat(file: file, state: state, batch: batch, reset: reset, complete: complete, generation: generation)
        return try await save(db, one).outcome == .saved
    }

    static func save(_ db: Database, _ one: SavedChat) async throws -> (outcome: Outcome, kept: Int64?, found: Found?) {
        try Task.checkCancellation()         // the part of a chat since its last save is read again
        return try await db.atomically { db in
            var chat = one
            guard try !isOvertaken(one, db) else { return (.overtaken, nil, nil) }
            let outcome = try store(&chat, db) ? Outcome.saved : .shadowed
            return (outcome, chat.state.kept, chat.found)
        }
    }

    /// `overtaken`: another reading has saved this chat since. Its messages are in, and nothing of this one was written.
    enum Outcome: Sendable { case saved, shadowed, overtaken, failed }
    /// What is noted of a chat: how far it was read, as the bytes it was saved in. Two readings can be at the same chat, the slow one through
    /// everything and the one for new lines. Only the first of them to save goes on, or the place could go back to an earlier one.
    struct Found: Sendable, Equatable { var state: Data?, isThere: Bool
        init(_ row: [String: Database.Value]?) { isThere = row != nil; if case .blob(let d)? = row?["state"] { state = d } else { state = nil } }
        init(saved: Data) { state = saved; isThere = true }
    }
    private static func isOvertaken(_ one: SavedChat, _ db: isolated Database) throws -> Bool {
        guard let found = one.found else { return false }
        return try Found(db.run("SELECT state FROM history_files WHERE path=?", [.text(one.file.url.path)]).first) != found
    }

    /// Somebody holds the database, or the drive is full, can only be read or is in trouble. The same chat can be saved later.
    static func willPass(_ e: Error) -> Bool { (e as? Database.SQLError).map { [SQLITE_BUSY, SQLITE_LOCKED, SQLITE_FULL, SQLITE_READONLY, SQLITE_IOERR].contains($0.code & 0xff) } ?? false }

    static func save(_ db: Database, group: [SavedChat]) async throws -> [Outcome] {
        try await db.atomically { db in
            var results = [Outcome]()
            for var one in group {
                try db.run("SAVEPOINT chat")
                do { results.append(try isOvertaken(one, db) ? .overtaken : try store(&one, db) ? .saved : .shadowed) }
                catch is CancellationError { throw CancellationError() }
                catch where willPass(error) { throw error }
                catch {
                    try db.run("ROLLBACK TO chat")
                    results.append(.failed)
                }
                try db.run("RELEASE chat")
            }
            return results
        }
    }

    private static func store(_ one: inout SavedChat, _ db: isolated Database) throws -> Bool {
        guard try db.get("records.change") == one.generation else { throw CancellationError() }
        let file = one.file, state = one.state, reset = one.reset, complete = one.complete
        let path = Database.Value.text(file.url.path)
        // A synced or archived copy can share a session ID. Only the newest
        // file supplies the run, including its message offsets and usage.
        let dates = try db.run("""
            SELECT (SELECT f.modified FROM history_runs r JOIN history_files f ON f.path=r.path WHERE r.id=?1 AND r.path<>?2) other,
                   (SELECT modified FROM history_files WHERE path=?2) before
            """, [.optional(state.id), path]).first, other = dates?["other"]?.double
        let shadowed = other.map { $0 >= file.modified } ?? false
        // Of a chat that was cleared, not even its title is noted. One that goes on begins with what came after.
        let isPast = state.isPast; var stored = shadowed ? Checkpoint() : state; if isPast, !shadowed { stored.forget(); stored.cleared = true }
        if shadowed, file.compressed { stored.tail = state.tail }
        if reset || other != nil || isPast { stored.kept = nil }
        // Put back from a backup, or by sync, with an older date: a copy that gave way to it can now be the newer one.
        var copiesAgain = !shadowed && dates?["before"]?.double.map { $0 > file.modified + 0.001 } == true
        if reset || other != nil {
            let removed = try db.run("""
                SELECT id,path FROM history_runs WHERE (path=? AND ?=1) OR (id=? AND path<>?)
                """, [path, .int(reset ? 1 : 0), .optional(stored.id), path])
            // The same chat from its beginning: what is here is compared with it, and only what differs is written. Not beside messages that
            // were cleared and put back: the file does not say where among them the rest belongs.
            if reset, other == nil, !shadowed, !isPast, let run = stored.id,
               removed.count == 1, removed[0]["path"]?.string == file.url.path, removed[0]["id"]?.string == run,
               try state.gone.map({ try db.run("SELECT 1 x FROM history_messages WHERE run=? AND at<=? LIMIT 1", [.text(run), .real($0)]).isEmpty }) ?? true {
                stored.kept = 0
            }
            for row in removed where stored.kept == nil {
                guard let id = row["id"] else { continue }
                // What is as old as what was cleared is here only because it was put back, and is not read from the file again.
                try db.run("DELETE FROM history_messages WHERE run=? AND at>?", [id, .real(state.gone ?? -.greatestFiniteMagnitude)])
                if state.gone == nil || id.string != stored.id { try db.run("DELETE FROM history_messages WHERE run=?", [id]) } else if try !db.run("SELECT 1 x FROM history_messages WHERE run=? LIMIT 1", [id]).isEmpty { continue }
                try db.run("DELETE FROM history_runs WHERE id=?", [id])
            }
            // This file held a run it holds no longer. An older copy that gave way to it may now be the only one, so it is read again.
            if reset, removed.contains(where: { $0["path"]?.string == file.url.path && $0["id"]?.string != stored.id }) { copiesAgain = true }
        }
        if copiesAgain { try db.run("UPDATE history_files SET complete=0 WHERE complete=1 AND path<>? AND path NOT IN (SELECT path FROM history_runs WHERE path IS NOT NULL)", [path]) }
        func isNew(_ m: Batch.Message) -> Bool { state.gone.map { m.at > $0 } ?? true }
        let comparing = stored.kept != nil
        if let kept = stored.kept, let run = stored.id {
            stored.kept = try MessageDiff.apply(one.batch.messages.filter { isNew($0) }, run: run, after: kept, complete: complete, db)
        }
        let encoded = try JSONEncoder().encode(stored)
        try db.run("INSERT OR REPLACE INTO history_files(path,size,modified,complete,state) VALUES(?,?,?,?,?)",
            [path, .int(file.size), .real(file.modified), .int(complete || shadowed ? 1 : 0), .blob(encoded)])
        try db.run("DELETE FROM history_mask_due WHERE src='history_files' AND file=?", [path])
        try RuleQueue.saved(.search, path, db)
        if let run = stored.id, let tool = stored.tool, !isPast {
            let old = state.gone == nil || comparing ? nil : try db.run("SELECT started,title FROM history_runs WHERE id=?", [.text(run)]).first
            // An earlier reading came further and its messages are still here. Until this one gets as far, the chat keeps its date, title and model.
            let isBehind = comparing && !complete ? try !db.run("SELECT 1 x FROM history_runs WHERE id=? AND last_seen>?", [.text(run), .real(state.last ?? -.greatestFiniteMagnitude)]).isEmpty : false
            if !isBehind {
                let row: [Database.Value] = [.text(run), path, .text(tool), old?["started"] ?? .timestamp(state.started),
                    .real(state.last ?? file.modified), .timestamp(state.ended), .optional(state.project),
                    .optional(state.model), .optional(state.effort), .optional(state.named ?? state.suggested ?? old?["title"]?.string ?? state.title), .optional(state.author)]
                try keep(row, hasNews: comparing || !one.batch.messages.isEmpty, db)
            }
            try retireOld(path, db)
            if !comparing {
                for message in one.batch.messages where isNew(message) {
                    try MessageDiff.insert(message, run: run, db)
                }
            }
        }
        one.state.kept = stored.kept; if one.found != nil { one.found = Found(saved: encoded) }
        return !shadowed
    }

    /// The row of a chat, its id and path first. New lines nearly always change only its last date. REPLACE took the row out of the table and
    /// all three indexes and put it back at the end, so a chat that is still at the same path is changed where it is.
    /// REPLACE also set off `run_read`, which says that the run has to be joined again. An update says so here, unless nothing about the
    /// chat is new: many lines hold neither a message nor a date that counts.
    private static func keep(_ row: [Database.Value], hasNews: Bool, _ db: isolated Database) throws {
        let columns = "(tool,started,last_seen,ended,project,model,effort,title,author)", values = "(?3,?4,?5,?6,?7,?8,?9,?10,?11)"
        let isChanged = try db.changes("UPDATE history_runs SET \(columns)=\(values) WHERE id=?1 AND path=?2 AND \(columns) IS NOT \(values)", row) > 0
        if !isChanged, try db.run("SELECT 1 x FROM history_runs WHERE id=? AND path=?", Array(row.prefix(2))).isEmpty {
            try db.run("INSERT OR REPLACE INTO history_runs(id,path,tool,started,last_seen,ended,project,model,effort,title,author) VALUES(?,?,?,?,?,?,?,?,?,?,?)", row)
        } else if isChanged || hasNews {
            try db.run("INSERT INTO run_dirty SELECT id,1 FROM usage_name WHERE text=? ON CONFLICT(run) DO UPDATE SET n=n+1", [row[0]])
        }
    }
}
