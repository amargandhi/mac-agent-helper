import Foundation
import HelperCore

/// Finding a chat again, by what its checked copy says. The live index has the words of a chat of this Mac already, up to when it was copied.
/// Every other copy, from another Mac or of a chat that has gone or was changed since, is read once, so it is found with the drive away.
extension HistoryEngine: CopyIndexing {
    /// A chat whose copy was read back from the drive. Never a file that only belongs to a chat.
    static func sound(_ v: String = "") -> String { "\(v)waiting=0 AND \(v)damaged=0 AND \(v)checked IS NOT NULL AND \(v)kind IN ('chats','subagents','archived','t3')" }
    /// Same order as BackupKit's Copy.earlier. Old saves have no sequence and some have an empty record.
    static let copyOrder = "COALESCE(CASE WHEN json_valid(record) THEN json_extract(record,'$.sequence') END,0) DESC,copied DESC,rowid DESC"
    private static let copyRank = "row_number() OVER (PARTITION BY key,mac ORDER BY \(copyOrder)) AS position"
    /// The very file that `v` was copied from is in the live index, and nothing it had when it was copied has gone from it.
    private static let live = "FROM copies_seen s JOIN history_runs r ON r.path=s.path WHERE s.version=v.id AND NOT EXISTS (SELECT 1 FROM copies_short h WHERE h.key=v.key) AND NOT EXISTS (SELECT 1 FROM history_files f WHERE f.path=s.path AND f.complete=1 AND f.state IS NULL)"
    // ChatFilter 3 stopped hiding a second label in place of its value.
    // An absent or unrecognised rule gives no such assurance.
    private static let current = "CASE WHEN json_valid(record) THEN json_type(record,'$.rules')='integer' AND json_extract(record,'$.rules')=3 END IS TRUE"
    /// The newest sound copy of every chat whose words are nowhere yet.
    private static let unread = """
        SELECT v.key,v.mac,v.id,v.provider,v.kind,v.last,v.at,
          (SELECT min(\(current)) FROM copies_version WHERE id=v.id) modern FROM
          (SELECT key,mac,id,provider,kind,last,COALESCE(last,copied) at,\(copyRank) FROM copies_version WHERE \(sound())) v
        LEFT JOIN copies_indexed x ON x.key=v.mac||'/'||v.key
        WHERE v.position=1 AND (x.version IS NULL OR x.version!=v.id) AND NOT EXISTS (SELECT 1 \(live))
        """
    /// Holds what one chat said, up to a sensible amount. A line of T3 Code's is read as one of Claude's, which the reader knows.
    private final class Words: @unchecked Sendable {
        var parser: TranscriptParser, isCut = false
        private let most = 32 << 20, isT3: Bool, legacy: Bool
        init(_ provider: String, at: Double, legacy: Bool) { self.legacy = legacy; var c = Checkpoint(); isT3 = provider == "t3"; c.tool = isT3 ? "claude" : provider; parser = TranscriptParser(state: c, file: TranscriptFile(url: URL(fileURLWithPath: "/copy.jsonl"), size: 0, modified: at)) }
        private static func line(_ d: Data) -> Data? {
            guard let o = try? JSONDepth.safeObject(with: d) as? [String: Any], let r = o["role"] as? String, r == "user" || r == "assistant", let t = o["text"] as? String, let id = o["id"] as? String else { return nil }
            return try? JSONSerialization.data(withJSONObject: ["type": r, "uuid": id, "timestamp": o["timestamp"] ?? "", "entrypoint": "t3code", "message": ["role": r, "content": t]])
        }
        func add(_ d: Data) {
            guard d.count <= 16 << 20, parser.batch.bytes < most else { isCut = true; return }
            autoreleasepool {
                guard let l = isT3 ? Self.line(d) : d else { return }
                let start = parser.batch.messages.count
                _ = parser.consume(l)
                guard legacy else { return }
                for i in start..<parser.batch.messages.count {
                    let m = parser.batch.messages[i]
                    guard let b = m.body, b.contains(Clean.mark) else { continue }
                    parser.batch.messages[i] = .init(id: m.id, kind: m.kind, author: m.author, at: m.at, body: Clean.maskedAfterMarks(b))
                }
            }
            parser.state.offset += Int64(d.count + 1)
        }
    }

    // A previous reader could import marked words after the general history repair.
    // Cover existing versions once, then only checkpoints replaced during rollback.
    private static func repairCopies(_ db: Database, until end: Double) async throws {
        let missing = "SELECT 1 FROM sqlite_master WHERE name='copies_watch_marks'"
        if try await db.run(missing).isEmpty {
            try await db.transaction { d in
                guard try d.run(missing).isEmpty else { return }
                try d.run("CREATE INDEX IF NOT EXISTS copies_version_id ON copies_version(id)")
                try d.run("CREATE TABLE IF NOT EXISTS copies_check_marks(version TEXT PRIMARY KEY) WITHOUT ROWID")
                try d.run("""
                    CREATE TRIGGER copies_watch_marks AFTER INSERT ON copies_indexed BEGIN
                      INSERT INTO copies_check_marks VALUES(new.version) ON CONFLICT DO NOTHING;
                    END
                    """)
                try d.run("""
                    INSERT OR IGNORE INTO copies_check_marks
                    SELECT t.key FROM copies_fts f CROSS JOIN copies_text t ON t.seq=f.rowid
                    WHERE copies_fts MATCH 'removed' AND instr(f.body,'[removed]')
                    """)
            }
        }
        while let id = try await db.run("SELECT version FROM copies_check_marks LIMIT 1").first?["version"] {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < end else { throw CancellationError() }
            try await db.transaction { d in
                guard try !d.run("SELECT 1 FROM copies_check_marks WHERE version=?", [id]).isEmpty else { return }
                let rules = try d.run("SELECT min(\(current)) modern FROM copies_version WHERE id=?", [id])
                if rules.first?["modern"]?.int != 1 {
                    var after: Int64 = 0
                    while let row = try d.run("""
                        SELECT t.seq,f.body FROM copies_text t CROSS JOIN copies_fts f ON f.rowid=t.seq
                        WHERE t.key=? AND t.seq>? AND instr(f.body,'[removed]') ORDER BY t.seq LIMIT 1
                        """, [id, .int(after)]).first, let n = row["seq"]?.int, let body = row["body"]?.string {
                        after = n
                        let safe = autoreleasepool { Clean.maskedAfterMarks(body) }
                        guard !safe.utf8.elementsEqual(body.utf8) else { continue }
                        try d.run("UPDATE copies_fts SET body=? WHERE rowid=?", [.text(safe), .int(n)])
                        try d.run("DELETE FROM copies_words WHERE rowid=?", [.int(n)])
                        try d.run("INSERT OR IGNORE INTO copies_words_due VALUES(?)", [.int(n)])
                    }
                }
                try d.run("DELETE FROM copies_check_marks WHERE version=?", [id])
            }
        }
    }

    public func index(copies: CopyService, deadline: TimeInterval) async -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + deadline
        guard deadline > 0, !Task.isCancelled, let db = await ready() else { return false }
        do {
            try await Self.repairCopies(db, until: end)
            // One position per connection. A missed drive cannot pin every slice
            // to its newest 50 chats. Each slice wraps at most once.
            try await db.run("CREATE TEMP TABLE IF NOT EXISTS copies_cursor(slot INTEGER PRIMARY KEY,at REAL,id TEXT)")
            let first = try await db.run("SELECT at,id FROM temp.copies_cursor").first
            var after = first, wrapped = false, failures = 0
            while ProcessInfo.processInfo.systemUptime < end, !Task.isCancelled {
                guard try await WordIndex.copies.work(db, until: end, rest: rest) else { return false }
                var query = Self.unread, args: [Database.Value] = []
                if let at = after?["at"], let id = after?["id"] { query += " AND (v.at,v.id)<(?,?)"; args += [at, id] }
                if wrapped, let at = first?["at"], let id = first?["id"] { query += " AND (v.at,v.id)>=(?,?)"; args += [at, id] }
                let rows = try await db.run(query + " ORDER BY v.at DESC,v.id DESC LIMIT 50", args)
                if rows.isEmpty {
                    if first == nil && after == nil { return true }
                    if first != nil && !wrapped { wrapped = true; after = nil; continue }
                    try await db.run("DELETE FROM temp.copies_cursor")
                    return try await db.run(Self.unread + " LIMIT 1").isEmpty
                }
                for r in rows {
                    guard ProcessInfo.processInfo.systemUptime < end, !Task.isCancelled else { return false }
                    guard let id = r["id"]?.string, let key = r["key"]?.string, let mac = r["mac"]?.string,
                          let at = r["at"], let modern = r["modern"] else { return false }
                    after = r
                    let words = Words(r["kind"]?.string == "t3" ? "t3" : r["provider"]?.string ?? "", at: r["last"]?.double ?? 0, legacy: modern.int != 1), name = mac + "/" + key
                    do { try await copies.lines(id) { words.add($0) } }
                    catch {
                        try Task.checkCancellation()
                        failures += 1
                        try await db.run("INSERT OR REPLACE INTO temp.copies_cursor VALUES(1,?,?)", [at, .text(id)])
                        if failures >= 50 { return false }
                        continue
                    }
                    try Task.checkCancellation()
                    let said = words.parser.batch.messages, cut = words.isCut
                    try await db.transaction { d in
                        try Task.checkCancellation()
                        // A clear, damage report or newer check can win while the drive is being read.
                        let latest = try d.run("""
                            SELECT v.id,(SELECT min(\(Self.current)) FROM copies_version WHERE id=v.id) modern FROM copies_version v
                            WHERE key=? AND mac=? AND \(Self.sound()) ORDER BY \(Self.copyOrder) LIMIT 1
                            """, [.text(key), .text(mac)]).first
                        guard latest?["id"]?.string == id, latest?["modern"]?.int == modern.int else { return }
                        // Kept by version, so that what is found is what that version says. The version before gives way.
                        for o in [.text(id)] + (try d.run("SELECT version FROM copies_indexed WHERE key=?", [.text(name)]).compactMap { $0["version"]?.string }.map { .text($0.hasPrefix("~") ? String($0.dropFirst()) : $0) }) as [Database.Value] { try d.run("DELETE FROM copies_text WHERE key=?", [o]); try d.run("DELETE FROM copies_cut WHERE version=?", [o]) }
                        for m in said {
                            guard let body = m.body else { continue }
                            try d.run("INSERT INTO copies_text(key,at) VALUES(?,?)", [.text(id), .real(m.at)])
                            try d.run("INSERT INTO copies_fts(rowid,body) VALUES(last_insert_rowid(),?)", [.text(body)])
                        }
                        if cut { try d.run("INSERT OR IGNORE INTO copies_cut VALUES(?)", [.text(id)]) }
                        try d.run(HistoryStore.watchMask("copies_indexed"))
                        try d.run("INSERT OR REPLACE INTO copies_indexed(key,version) VALUES(?,?)", [.text(name), .text(id)])
                        try d.run("DELETE FROM copies_check_marks WHERE version=?", [.text(id)])
                        try d.run("DELETE FROM history_mask_due WHERE src='copies_indexed' AND file=?", [.text(name)])
                        try RuleQueue.saved(.copies, .text(name), d)
                    }
                }
            }
        } catch { return false }
        return false
    }

    // A title or project can come from a truncated line. Its prefix is all
    // that is unambiguous, both for matching and for showing the result.
    private static func labelPrefix(_ column: String) -> String {
        "CASE WHEN instr(\(column),'[removed]') THEN substr(\(column),1,instr(\(column),'[removed]')-1) ELSE \(column) END"
    }

    public func find(copies q: CopySearch, here: Set<String>, titles: [String: String]) async throws -> HistoryFound {
        guard let db = await ready() else { throw Failure(.failed, "Could not read the list of saved chats. Nothing was changed.") }
        let title = Self.labelPrefix("title"), project = Self.labelPrefix("project")
        let limit = max(1, min(q.limit, 100)); var clauses: [String] = [], values: [Database.Value] = [], said: [String: (index: WordIndex, seq: Database.Value, isFirst: Bool, asked: WordIndex.Asked)] = [:]        // said: where a version says it
        if let words = q.words, !words.trimmingCharacters(in: .whitespaces).isEmpty {
            let w = Array(SearchText.words(words).prefix(24)); guard !w.isEmpty else { return HistoryFound(note: "No matches. Clear filters.") }
            try await Self.repairCopies(db, until: .infinity)
            func look(_ any: WordIndex.Question) async throws {
                let c = WordIndex.copies.find(any, limit: 1_000_000), h = WordIndex.history.find(any, limit: 1_000_000)
                for (index, asked, sql) in [(WordIndex.copies, c, "SELECT t.key AS id,f.id AS seq,f.first FROM (\(c.sql)) f JOIN copies_text t ON t.seq=f.id ORDER BY f.place LIMIT 2000"),
                      (.history, h, "SELECT v.id AS id,f.id AS seq,f.first FROM (\(h.sql)) f JOIN history_messages m ON m.seq=f.id JOIN history_runs r ON r.id=m.run JOIN copies_seen s ON s.path=r.path JOIN copies_version v ON v.id=s.version WHERE COALESCE(m.at,0)<=v.last+0.01 AND NOT EXISTS (SELECT 1 FROM copies_short h WHERE h.key=v.key) ORDER BY f.place LIMIT 2000")] {
                    for r in try await db.run(sql, asked.values) { if let v = r["id"]?.string, let n = r["seq"], said[v] == nil { said[v] = (index, n, r["first"]?.int == 1, asked) } } }
            }
            try await look(w.map { [[$0]] }); if said.count < limit { let none = said.isEmpty; for i in [WordIndex.history, .copies] where said.count < limit { if let more = try await i.wider(w, isEmpty: none, db) { try await look(more) } } }
            let like = w.map { _ in "helper_fold(\(title)||' '||COALESCE(\(project),'')) LIKE ?" }.joined(separator: " AND ")
            clauses.append("(id IN (SELECT value FROM json_each(?)) OR (\(like)))")
            values += [.text(Self.json(said.keys))] + w.map { .text("%\(SearchText.folded($0.text))%") }
        }
        if let p = q.provider { clauses.append("provider=?"); values.append(.text(p)) }
        if let m = q.mac { clauses.append("mac=? COLLATE NOCASE"); values.append(.text(m)) }
        if let d = q.day { clauses.append("COALESCE(last,copied)>=? AND COALESCE(started,last,copied)<?"); values += [.real(d.start.timeIntervalSince1970), .real(d.end.timeIntervalSince1970)] }
        // The newest version that fits, for each chat. Its words, title and dates are its own, never those of another version or chat.
        let picked = try await db.run("""
            SELECT key,mac,id FROM (
              SELECT key,mac,id,COALESCE(last,copied) AS at,\(Self.copyRank) FROM copies_version
              WHERE \(Self.sound())\(clauses.map { " AND " + $0 }.joined())
            ) WHERE position=1 ORDER BY at DESC LIMIT ?
            """, values + [.int(Int64(limit + 1))])
        var out: [FoundCopy] = []
        for p in picked.prefix(limit) {
            guard let key = p["key"], let mac = p["mac"], let id = p["id"] else { continue }
            // Keep the match even when it is older than the first 50, then show the saves newest first.
            let rows = try await db.run("""
                SELECT * FROM (
                  SELECT id,place,provider,kind,chat,COALESCE(NULLIF(trim(\(title)),''),'Untitled chat') title,NULLIF(trim(\(project)),'') project,started,last,checked,bytes,\(Self.copyRank)
                  FROM copies_version WHERE key=? AND mac=? AND \(Self.sound()) ORDER BY id<>?,position LIMIT 50
                ) ORDER BY position
                """, [key, mac, id])
            func date(_ v: Database.Value?) -> Date? { v?.double.map { Date(timeIntervalSince1970: $0) } }
            func isHere(_ r: [String: Database.Value]) -> Bool { here.contains(r["place"]?.string ?? "") }
            // One version in two folders is one version, and can be read when either is here.
            let near = Set(rows.filter(isHere).compactMap { $0["id"]?.string }); var once = Set<String>()
            let lines = rows.filter { once.insert($0["id"]?.string ?? "").inserted }.map { r in CopyVersionLine(id: r["id"]?.string ?? "", checkedAt: date(r["checked"]), lastAt: date(r["last"]), bytes: r["bytes"]?.int ?? 0, waiting: false, here: near.contains(r["id"]?.string ?? "")) }
            let ours = rows.filter { $0["id"]?.string == id.string }; guard let r = ours.first(where: isHere) ?? ours.first, let v = id.string else { continue }
            var excerpt: String?; if let x = said[v] { excerpt = try await db.reading { d in
                // Only when that message is still the one that was found.
                try d.run(x.index.name == "copies" ? "SELECT 1 n FROM copies_text WHERE seq=? AND key=?" : "SELECT 1 n FROM history_messages m JOIN history_runs r ON r.id=m.run JOIN copies_seen s ON s.path=r.path WHERE m.seq=? AND s.version=?", [x.seq, id]).isEmpty ? nil : Text.safe(try x.index.excerpt(x.seq, isFirst: x.isFirst, x.asked, d), max: 240) } }
            out.append(FoundCopy(id: v, chat: r["chat"]?.string ?? "", provider: r["provider"]?.string ?? "", kind: r["kind"]?.string ?? "", title: Text.safe(r["title"]?.string ?? "Untitled chat", max: 80), project: r["project"]?.string.map { Text.safe($0, max: 60) }, mac: mac.string ?? "", startedAt: date(r["started"]), lastAt: date(r["last"]), snippet: excerpt, here: near.contains(v), place: r["place"]?.string.map { titles[$0] ?? $0 }, versions: lines))
        }
        // What was not read yet is said, never passed off as nothing found.
        var complete = true, why: String?
        if q.words != nil {
            let some = try await db.run(Self.unread + " LIMIT 1").isEmpty, cut = Int(try await db.run("SELECT count(*) AS n FROM copies_cut").first?["n"]?.int ?? 0)
            let old = try await db.run("SELECT 1 AS n FROM history_files WHERE complete=0 LIMIT 1").isEmpty
            let wordsHere = try await WordIndex.history.isDone(db), wordsThere = try await WordIndex.copies.isDone(db), gaps = try await leftOut()
            complete = some && old && wordsHere && wordsThere && cut == 0 && gaps.isEmpty
            if some && old && wordsHere && wordsThere, !complete { why = ((cut == 0 ? [] : [PastGap(.long, cut).words]) + gaps.map(\.words)).joined(separator: " ") }
        }
        let late = try await db.run("SELECT 1 AS n FROM copies_version WHERE waiting=1 AND damaged=0 LIMIT 1"), note = !complete ? why ?? "Index incomplete. More results may appear." : out.isEmpty ? "No matches. Clear filters." : picked.count > limit ? "There are more. Narrow the search." : !late.isEmpty ? "Saved chats that still wait for their drive are not listed." : nil
        return HistoryFound(items: out, complete: complete, note: note)
    }
    private static func json(_ k: some Collection<String>) -> String { (try? JSONEncoder().encode(Array(k))).map { String(decoding: $0, as: UTF8.self) } ?? "[]" }
}
