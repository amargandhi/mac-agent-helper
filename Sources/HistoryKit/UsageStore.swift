import Foundation
import HelperCore

/// The counted requests, who has a copy of each, and hourly sums. Tokens only, never dollars.
/// Words (models, projects, chat ids, Macs, accounts) are kept once in `usage_name`; 0 is "not known".
struct UsageStore: Sendable {
    let db: Database
    let batches = BatchWatch()
    let words = Words(), joins = JoinBook(), jobs = JobBook(), side = Reader(), modelCache = ModelCache(), dayCache = DayCache()
    /// Answers are read over a connection of their own, so they never wait for a count that is under way. Opened at the first question.
    actor Reader { private var db: Database?
        func open(_ main: Database) async throws -> Database {
            if let db { return db }; guard let d = try await main.reader() else { return main }
            // The lists of all words are tables of this connection alone and hold nothing. They are made before anybody has it, and from then on it only reads.
            try await d.run("PRAGMA query_only=0"); for x in WordIndex.history.lists { try await d.run(x) }; try await d.run("PRAGMA query_only=1")
            guard try await d.run("PRAGMA query_only").first?.values.first?.int == 1 else { return main }
            db = db ?? d; return db!
        } }
    /// Touched only while the database is held.
    final class Words: @unchecked Sendable { var ids: [String: Int64] = [:], ownerChanges = 0, rev: Int64?, steps: [Int] = [], savesChats: Bool?, about: About?, hasT3: Bool?, sample: Int64??, causes = RevisionCounts()
        /// Every chat has been put in its project since the helper started or since records were cleared or brought back (`records.change`), so a count only looks at what it added up.
        var placed: String? }

    /// All or nothing. After a failure the ids remembered for words may not be there, so they are forgotten before anyone else gets the database.
    func change<T: Sendable>(_ f: @Sendable (isolated Database) throws -> T) async throws -> T { try await db.change(words, f) }

    /// For a change of the tables. When only the way lines are read changes, raise its rule in ReaderRules: then only those chats are read again.
    static let version = "4"
    private static let kinds = "new_input INTEGER NOT NULL,cache_read INTEGER NOT NULL,write_5m INTEGER NOT NULL,write_1h INTEGER NOT NULL,output INTEGER NOT NULL,thinking INTEGER NOT NULL"
    static let sums = "sum(new_input) new_input,sum(cache_read) cache_read,sum(write_5m) write_5m,sum(write_1h) write_1h,sum(output) output,sum(thinking) thinking"
    private static let schema = [
        "CREATE TABLE IF NOT EXISTS usage_name(id INTEGER PRIMARY KEY, text TEXT NOT NULL UNIQUE)",
        "INSERT OR IGNORE INTO usage_name VALUES(0,'')",
        """
        CREATE TABLE IF NOT EXISTS usage_request(key INTEGER PRIMARY KEY, at REAL NOT NULL, provider INTEGER NOT NULL, model INTEGER NOT NULL, project INTEGER NOT NULL,
          chat INTEGER NOT NULL, run INTEGER NOT NULL, account INTEGER NOT NULL, mac INTEGER NOT NULL, fast INTEGER NOT NULL, band INTEGER NOT NULL, \(kinds))
        """,
        "CREATE TABLE IF NOT EXISTS usage_t3(k INTEGER PRIMARY KEY,stamp REAL NOT NULL,origin INTEGER,amount INTEGER NOT NULL)",
        "CREATE INDEX IF NOT EXISTS usage_t3_stamp ON usage_t3(stamp,amount)",
        "CREATE INDEX IF NOT EXISTS usage_t3_origin ON usage_t3(origin) WHERE origin IS NOT NULL",
        "CREATE INDEX IF NOT EXISTS usage_t3_anon ON usage_t3(stamp) WHERE origin IS NOT NULL",
        "CREATE TRIGGER IF NOT EXISTS usage_forget_t3 AFTER DELETE ON usage_request BEGIN DELETE FROM usage_t3 WHERE k=old.key; END",
        "CREATE INDEX IF NOT EXISTS usage_request_at ON usage_request(at,chat)",
        "CREATE INDEX IF NOT EXISTS usage_request_chat ON usage_request(chat,at,project)",
        "CREATE TABLE IF NOT EXISTS usage_total(chat INTEGER NOT NULL,model INTEGER NOT NULL,mac INTEGER NOT NULL,began REAL NOT NULL,until REAL NOT NULL,\(kinds),searches INTEGER NOT NULL,usd REAL,rev INTEGER NOT NULL,PRIMARY KEY(chat,model)) WITHOUT ROWID",
        "CREATE INDEX IF NOT EXISTS usage_total_rev ON usage_total(rev)",
        "CREATE INDEX IF NOT EXISTS usage_total_until ON usage_total(until)",
        // Which sighting of a request its figures are from. No row: counted by an older version. Older versions add rows to the
        // other tables by position, so a table they know never gets another column and they can still open this database.
        "CREATE TABLE IF NOT EXISTS usage_withdrawn(key INTEGER PRIMARY KEY,rev INTEGER UNIQUE NOT NULL)",
        "CREATE TABLE IF NOT EXISTS usage_gravity_key(alias INTEGER PRIMARY KEY, key INTEGER NOT NULL, linked INTEGER NOT NULL)",
        "CREATE INDEX IF NOT EXISTS usage_gravity_target ON usage_gravity_key(key)",
        "CREATE TABLE IF NOT EXISTS usage_proof(key INTEGER PRIMARY KEY, seen INTEGER NOT NULL, bits INTEGER NOT NULL)",
        "CREATE TABLE IF NOT EXISTS usage_miss(key INTEGER PRIMARY KEY, reason TEXT NOT NULL, tokens INTEGER)",
        "CREATE TRIGGER IF NOT EXISTS usage_forget_miss AFTER DELETE ON usage_request BEGIN DELETE FROM usage_miss WHERE key=old.key; END",
        // With the time, what a chat adds stands at its end, on one page. An older version finds the name and leaves the index as it is.
        "CREATE INDEX IF NOT EXISTS usage_request_run ON usage_request(run,at)",
        // `rev` numbers this Mac's own copies in the order they changed, so another Mac can ask for what is new.
        "CREATE TABLE IF NOT EXISTS usage_copy(key INTEGER NOT NULL, mac INTEGER NOT NULL, ran INTEGER NOT NULL, folder INTEGER NOT NULL, account INTEGER NOT NULL, rev INTEGER NOT NULL, own INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(key,mac)) WITHOUT ROWID",
        // Which account a Claude session said it uses, from its start hook. An id, never an email.
        "CREATE TABLE IF NOT EXISTS usage_session(session TEXT NOT NULL, at REAL NOT NULL, account TEXT NOT NULL, entry TEXT, PRIMARY KEY(session,at))",
        "CREATE TABLE IF NOT EXISTS usage_told(chat TEXT,at REAL,who TEXT,org TEXT,how TEXT,PRIMARY KEY(chat,at,who,org,how)) WITHOUT ROWID",
        "CREATE INDEX IF NOT EXISTS usage_told_pair ON usage_told(who,org,chat)",
        "CREATE TABLE IF NOT EXISTS usage_link(who TEXT,org TEXT,chat TEXT,account TEXT,PRIMARY KEY(who,org,chat)) WITHOUT ROWID",
        // Sessions that have spoken since their requests were last looked at.
        "CREATE TABLE IF NOT EXISTS usage_heard(session TEXT PRIMARY KEY) WITHOUT ROWID",
        "CREATE TABLE IF NOT EXISTS past_end(path TEXT PRIMARY KEY, modified REAL NOT NULL) WITHOUT ROWID",
        "CREATE INDEX IF NOT EXISTS past_modified ON past_end(modified)",
        "CREATE TABLE IF NOT EXISTS past_total(path TEXT PRIMARY KEY) WITHOUT ROWID",
        "CREATE TRIGGER IF NOT EXISTS past_total_done AFTER DELETE ON past_end BEGIN DELETE FROM past_total WHERE path=old.path; END",
        "CREATE TABLE IF NOT EXISTS whole_heard(session TEXT PRIMARY KEY) WITHOUT ROWID",
        // Even a duplicate insert means a hook, owner or link spoke again. Leave it for the next look.
        "CREATE TRIGGER IF NOT EXISTS heard_again BEFORE INSERT ON usage_heard BEGIN DELETE FROM whole_heard WHERE session=new.session; END",
        "CREATE TABLE IF NOT EXISTS usage_moved(run INTEGER PRIMARY KEY, rev INTEGER NOT NULL)",
        "CREATE INDEX IF NOT EXISTS usage_moved_rev ON usage_moved(rev)",
        "CREATE TABLE IF NOT EXISTS usage_sent_whole(run INTEGER PRIMARY KEY, rev INTEGER NOT NULL)",
        "CREATE INDEX IF NOT EXISTS usage_copy_rev ON usage_copy(rev) WHERE rev>0",
        """
        CREATE TABLE IF NOT EXISTS usage_hour(hour INTEGER NOT NULL, provider INTEGER NOT NULL, model INTEGER NOT NULL, project INTEGER NOT NULL, account INTEGER NOT NULL, mac INTEGER NOT NULL,
          fast INTEGER NOT NULL, band INTEGER NOT NULL, requests INTEGER NOT NULL, \(kinds), PRIMARY KEY(hour,provider,model,project,account,mac,fast,band)) WITHOUT ROWID
        """,
        "CREATE TABLE IF NOT EXISTS usage_dirty(hour INTEGER PRIMARY KEY)",
        // How often an hour began to change, so that a day somebody looks at again is added up again only then. Two steps: an outer OR IGNORE would also be the inner one's.
        "CREATE TABLE IF NOT EXISTS usage_touched(hour INTEGER PRIMARY KEY, n INTEGER NOT NULL)",
        "CREATE TRIGGER IF NOT EXISTS usage_touch AFTER INSERT ON usage_dirty BEGIN INSERT OR IGNORE INTO usage_touched VALUES(new.hour,0); UPDATE usage_touched SET n=n+1 WHERE hour=new.hour; END",
        "CREATE TRIGGER IF NOT EXISTS usage_new AFTER INSERT ON usage_request BEGIN INSERT INTO usage_dirty VALUES(CAST(new.at/3600 AS INTEGER)*3600) ON CONFLICT DO NOTHING; END",
        "CREATE TRIGGER IF NOT EXISTS usage_changed AFTER UPDATE ON usage_request BEGIN INSERT INTO usage_dirty VALUES(CAST(old.at/3600 AS INTEGER)*3600),(CAST(new.at/3600 AS INTEGER)*3600) ON CONFLICT DO NOTHING; END",
        // The latest reply of each run says which model answered, which was chosen, at what effort, and which version of the tool wrote it.
        "CREATE TABLE IF NOT EXISTS usage_run(run INTEGER PRIMARY KEY, at REAL NOT NULL, model TEXT, asked TEXT, effort TEXT, version TEXT, origin TEXT)",
        "CREATE TABLE IF NOT EXISTS usage_file(path TEXT PRIMARY KEY, size INTEGER NOT NULL, modified REAL NOT NULL, mark BLOB)",
        "CREATE INDEX IF NOT EXISTS usage_waiting ON usage_file(path) WHERE size=-1",
        // A row holds a few thousand bytes of where reading stopped, so counting must not go through them. These list only what is left to read: nothing is written to them while chats go on.
        "CREATE INDEX IF NOT EXISTS usage_left ON usage_file(path) WHERE size<0",
        // Codex's own figures for its limits, as its chats give them. Read by UsageKit. `body` is a SeenLimit. Kept for a day.
        "CREATE TABLE IF NOT EXISTS usage_seen_limit(folder TEXT NOT NULL, name TEXT NOT NULL, resets INTEGER NOT NULL, at REAL NOT NULL, body TEXT NOT NULL, PRIMARY KEY(folder,name,resets)) WITHOUT ROWID",
        // Full pages from another Mac, packed, until all of them are here. The place that Mac is asked from next is that of the last one.
        "CREATE TABLE IF NOT EXISTS usage_inbox(n INTEGER PRIMARY KEY, mac TEXT NOT NULL, book TEXT NOT NULL, next INTEGER NOT NULL, body BLOB NOT NULL)",
        movesWait,
        "CREATE TABLE IF NOT EXISTS usage_peer(mac TEXT PRIMARY KEY, book TEXT NOT NULL, cursor INTEGER NOT NULL, coverage TEXT NOT NULL)",
    ]

    func prepare() async throws {
        let words = words
        try await change { db in
            // Older versions had the requests of a chat in the order of their keys there, so each new one changed a page of its own. Made anew once.
            if try !db.run("SELECT 1 x FROM sqlite_master WHERE name='usage_request_run' AND sql NOT LIKE '%(run,at)'").isEmpty { try db.run("DROP INDEX usage_request_run") }
            for s in Self.schema { try db.run(s) }; try ProjectTables.prepare(db); try LimitLog.prepare(db)
            if try db.run("SELECT 1 x FROM pragma_table_info('usage_copy') WHERE name='own'").isEmpty { try db.run("ALTER TABLE usage_copy ADD COLUMN own INTEGER NOT NULL DEFAULT 0") }
            try db.run("CREATE INDEX IF NOT EXISTS usage_desktop ON usage_copy(mac,key) WHERE own=1 AND account=0")
            if try db.get("usage_book") == nil { try db.set("usage_book", UUID().uuidString) }
            try HistoryStore.createOld(db); try RunTables.prepare(db); try JobTables.prepare(db); try RuleTexts.prepare(db); try GitFactTables.prepare(db)
            try db.run("CREATE TRIGGER IF NOT EXISTS past_again_done AFTER DELETE ON run_again BEGIN DELETE FROM past_total WHERE path=old.path AND NOT EXISTS (SELECT 1 FROM past_end WHERE path=old.path); END")
            if try db.get("run_account_from") == nil {
                try db.run("INSERT OR IGNORE INTO run_dirty SELECT DISTINCT r.run,1 FROM usage_told t JOIN usage_name n ON n.text=t.chat JOIN usage_request r ON r.chat=n.id")
                try db.set("run_account_from", "1")
            }
            if try db.get("usage_heard") != "all" { try db.run("INSERT INTO usage_heard SELECT DISTINCT session FROM usage_session WHERE true ON CONFLICT DO NOTHING"); try db.set("usage_heard", "all") }
            if try db.get("usage_owners") != "3" {
                try db.run("""
                    INSERT OR IGNORE INTO past_end SELECT path,modified FROM usage_file f
                    WHERE CASE WHEN json_valid(CAST(mark AS TEXT)) THEN
                      json_extract(CAST(mark AS TEXT),'$.state.ownersFromStart') IS NOT 1 AND
                      CASE json_extract(CAST(mark AS TEXT),'$.state.tool')
                        WHEN 'codex' THEN 1
                        WHEN 'claude' THEN instr(path,'/subagents/')=0 OR NOT EXISTS
                          (SELECT 1 FROM usage_file WHERE path=substr(f.path,1,instr(f.path,'/subagents/')-1)||'.jsonl')
                      END END
                    """)
                try db.set("usage_owners", "3")
            }
            // A new session in the same file was taken for another sign-in, and the chat lost its account. What was said that way is
            // dropped, and those few files are read once more: a real change is found again. Without its file a chat keeps what it has.
            if try db.get("usage_sessions") != "1" {
                let files = "SELECT path,modified FROM usage_file f WHERE f.path LIKE '%/'||t.chat||'.jsonl' OR f.path LIKE '%/'||t.chat||'/subagents/%'"
                for r in try db.run("SELECT DISTINCT chat FROM usage_told t WHERE how='line' AND who='' AND org='' AND EXISTS (\(files))") {
                    guard let chat = r["chat"] else { continue }
                    try db.run("INSERT OR IGNORE INTO run_again SELECT path,modified FROM (SELECT ?1 chat) t, usage_file f WHERE f.path LIKE '%/'||t.chat||'.jsonl' OR f.path LIKE '%/'||t.chat||'/subagents/%'", [chat])
                    try db.run("DELETE FROM usage_told WHERE chat=? AND how='line' AND who='' AND org=''", [chat])
                    try db.run("INSERT INTO usage_heard VALUES(?) ON CONFLICT DO NOTHING", [chat])
                }
                try db.set("usage_sessions", "1")
            }
            let version = try db.get("usage_version")
            if version == "2" { try Self.mend(db) }
            if version == "3" || version == "2" {
                // Reparse the source, keeping history whose files have already gone.
                // The metadata-only run_again pass deliberately preserves token counts.
                try db.run("""
                    UPDATE usage_file SET size=-2,mark=NULL WHERE path LIKE '%.db' OR
                      CASE WHEN json_valid(CAST(mark AS TEXT)) THEN
                        json_extract(CAST(mark AS TEXT),'$.state.tool') IN ('claude','codex','antigravity')
                      ELSE 1 END
                    """)
                try db.run("DELETE FROM kv WHERE k='usage_coverage'")
            } else if version != Self.version { try db.run("DELETE FROM usage_file"); if version != nil { try db.set("records.lost.usage_file", String(Date().timeIntervalSince1970)) } }
            // An older version may have been back in between, and it merges in its own way.
            if version != Self.version && version != "3" { try db.run("DELETE FROM usage_proof") }
            try db.set("usage_version", Self.version)
            if try db.get("usage_ends_pass") == nil, try db.run("SELECT 1 FROM usage_file LIMIT 1").isEmpty {
                try db.set("usage_ends_pass", "done")
            }
            // Start an empty count with the catalogue's actual bands. Otherwise the first priced report
            // can rewrite thousands of requests, dirty their hours and rebuild the affected runs.
            // With existing requests, a missing key still means the older two bands until split(at:me:) migrates them.
            if try db.get("usage_steps") == nil, try db.run("SELECT 1 FROM usage_request LIMIT 1").isEmpty {
                let steps = Set(Catalogue.builtIn.models.flatMap { $0.prices.compactMap { $0.above?.tokens } }).sorted()
                try db.set("usage_steps", steps.map(String.init).joined(separator: ","))
            }
            // Antigravity's chats were counted without their model, their thinking and their folder, which are in a database beside them. They are read once more:
            // their requests keep their keys, so nothing is counted twice.
            if try db.get("usage_gravity") != "1" { try db.run("UPDATE usage_file SET size=-1,mark=NULL WHERE path LIKE '%/.system_generated/logs/%'"); try db.set("usage_gravity", "1") }
            words.steps = try db.get("usage_steps").map { $0.split(separator: ",").compactMap { Int($0) } } ?? [200_000, 272_000]
            try RuleQueue.prepare(db)
        }
    }

    /// What version 2 kept is still right, so tens of gigabytes are not read again: only what it got wrong is put right.
    private static func mend(_ db: isolated Database) throws {
        // Where reading stopped was saved with the folder and the tool's name as they stood in the chat.
        // It also passed over what Codex wrote about its limits. The last day of that is still of use, so those few chats are read from
        // their start. Their requests keep their keys, so nothing is counted twice.
        let recent = Date().timeIntervalSince1970 - 86400
        for r in try db.run("SELECT path,mark,modified FROM usage_file") {
            guard case .blob(let d)? = r["mark"], var m = try? JSONDecoder().decode(UsageMark.self, from: d) else { continue }
            if m.state.tool == .codex, r["modified"]?.double ?? 0 > recent { try db.run("UPDATE usage_file SET size=-1,mark=NULL WHERE path=?", [r["path"]!]); continue }
            let old = (m.state.cwd, m.state.origin)
            m.state.cwd = old.0.flatMap { Clean.allowed($0) ? $0 : nil }; m.state.origin = Clean.label(old.1, limit: 40)
            if (m.state.cwd, m.state.origin) != old { try db.run("UPDATE usage_file SET mark=? WHERE path=?", [.blob(try JSONEncoder().encode(m)), r["path"]!]) }
        }
        for r in try db.run("SELECT DISTINCT origin FROM usage_run WHERE origin IS NOT NULL") where Clean.label(r["origin"]?.string, limit: 40) != r["origin"]?.string { try db.run("UPDATE usage_run SET origin=NULL WHERE origin=?", [r["origin"]!]) }
        // The graphs also counted chats copied here from another Mac.
        try db.run("INSERT INTO usage_dirty SELECT DISTINCT hour FROM usage_hour WHERE true ON CONFLICT DO NOTHING")
    }

    // MARK: Saving
    struct Read: Sendable { var items: [UsageItem], folder: String, seen: [String: (at: Double, limit: SeenLimit)] = [:], obsolete: [Int64: UsageTokens] = [:] }
    struct Done: Sendable { var file: TranscriptFile, mark: UsageMark, finished: Bool, owners: [ChatOwner] = [], links: [ChatLink] = [], totals: [ToolTotal] = [], job: JobEvidence? = nil }

    /// Requests and the place reading got to are saved together, so a crash repeats work but never loses or doubles it.
    func save(_ reads: [Read], _ files: [Done], me: String, signIns: SignIns, generation: String? = nil) async throws {
        _ = try await db.saveBatch(self, generation, requests: reads.reduce(0) { $0 + $1.items.count }) { db in
            let mac = try saveStart(files, me, signIns, db); for f in files { try removeRecovered(f, db) }
            var about = About(first: Self.first(reads))
            try saveItems(reads, mac, signIns, &about, db)
            try saveEnd(reads, files, mac, signIns, about.earlier, db)
        }
    }

    func saveStart(_ files: [Done], _ me: String, _ signIns: SignIns, _ db: isolated Database) throws -> Int64 {
        let mac = try words.id(me, db)
        try saveOwners(files.flatMap(\.owners), files.flatMap(\.links), db)
        for f in files {
            try saveTally(f.mark.state.tally, of: f.file.url.path, switched: !signIns.resets.isEmpty, db)
            try saveRoutes(f.mark.state, db)
            try saveJob(f.job, f.mark.state.tally, mac: mac, db)
            for t in f.totals { try words.put(t, mac: mac, own: true, db) }
        }
        return mac
    }

    /// The chat itself is there again, so what T3 Code said of it goes. Only as far as the chat is there: what comes later in it is not written yet, or is still missing.
    func removeRecovered(_ f: Done, _ db: isolated Database) throws {
        guard f.finished, try words.hasRecovered(db) else { return }
        let file = UsageItem.key(T3Cache.plain(f.file.url.path)), until = (f.mark.state.latest ?? 0) + 0.0005
        while true {
            let keys = try db.run("SELECT k FROM usage_t3 WHERE origin=? AND stamp<=? LIMIT 384", [.int(file), .real(until)])
            for row in keys { if let k = row["k"]?.int { try words.removeT3(k, db) } }
            if keys.count < 384 { break }
            try Task.checkCancellation()
        }
    }

    static func first(_ reads: [Read]) -> [String: Double] {
        var first: [String: Double] = [:]
        for r in reads { for i in r.items { first[i.chat] = min(first[i.chat] ?? i.at, i.at) } }
        return first
    }

    func account(_ i: UsageItem, _ folder: String, _ signIns: SignIns, _ about: inout About, _ db: isolated Database) throws -> Int64 {
        let name = try signIns.account(folder, chat: i.chat, own: i.ownSignIn, at: i.at, told: try about.told(i.chat, i.provider.rawValue, db), began: { try about.began(i.chat, self, db) }, resets: { try about.resets(i.run, self, db) })
        return try words.id(name, db)
    }

    func saveItems(_ reads: [Read], _ mac: Int64, _ signIns: SignIns, _ about: inout About, _ db: isolated Database, plan: RequestPlan? = nil) throws {
        for (n, r) in reads.enumerated() {
            let folder = try words.id(r.folder, db)
            for (key, expected) in r.obsolete {
                let k = Database.Value.int(key)
                guard let row = try db.run("SELECT r.* FROM usage_request r JOIN usage_copy c ON c.key=r.key WHERE r.key=? AND c.mac=? AND c.rev>0", [k, .int(mac)]).first,
                      Self.tokens(row) == expected else { continue }
                try words.withdraw(key, db)
                if r.items.contains(where: { $0.key == key }) {
                    // A corrected snapshot can legitimately be smaller at the same time.
                    try db.run("DELETE FROM usage_proof WHERE key=?", [k])
                } else {
                    try db.run("DELETE FROM usage_copy WHERE key=? AND mac=?", [k, .int(mac)])
                    if try db.run("SELECT 1 FROM usage_copy WHERE key=? LIMIT 1", [k]).isEmpty { try words.retire(key, db) }
                    else { try words.settle(k, db) }
                }
            }
            for j in r.items.indices where plan?.deferred.contains(r.items[j].key) ?? true {
                let i = r.items[j]
                let id = try plan?.account(n, j, words) ?? account(i, r.folder, signIns, &about, db)
                try words.put(i, mac: mac, own: true, folder: folder, account: id, db)
            }
        }
    }

    func heard(_ earlier: [String: Double], _ signIns: SignIns, _ db: isolated Database) throws {
        for (chat, at) in earlier where signIns.changed(after: at) { try db.run("INSERT INTO usage_heard VALUES(?) ON CONFLICT DO NOTHING", [.text(chat)]) }
    }

    func saveEnd(_ reads: [Read], _ files: [Done], _ mac: Int64, _ signIns: SignIns, _ earlier: [String: Double], _ db: isolated Database) throws {
        let copies = Set(reads.flatMap { $0.items.compactMap(\.copiedIn) })
        for copy in copies {
            let id = try words.id(copy, db)
            try db.run("DELETE FROM usage_run WHERE run=?1 AND NOT EXISTS(SELECT 1 FROM usage_request WHERE run=?1)", [.int(id)])
        }
        // Antigravity's list of chats has no project, and often no model. A sub-agent goes with the chat that started it.
        var gravity: [String: UsageItem] = [:]; for r in reads { for i in r.items where i.provider == .antigravity { gravity[i.run] = i } }
        for i in gravity.values {
            try db.run("UPDATE history_runs SET project=coalesce(project,?1),model=coalesce(model,?2) WHERE id=?3 AND (project IS NULL AND ?1 IS NOT NULL OR model IS NULL AND ?2 IS NOT NULL)", [.optional(i.project), .optional(i.model), .text(i.run)])
            guard i.chat != i.run else { continue }; let run = try words.id(i.run, db)
            try db.run("INSERT INTO run_title(run,parent) VALUES(?1,?2) ON CONFLICT(run) DO UPDATE SET parent=?2 WHERE parent IS NULL", [.text(i.run), .text(i.chat)])
            for k in try db.run("UPDATE usage_request SET chat=? WHERE run=? AND chat=? RETURNING key", [.int(try words.id(i.chat, db)), .int(run), .int(run)]) { if try db.changes("UPDATE usage_copy SET rev=? WHERE key=? AND mac=? AND rev>0", [.int(try words.nextRev(db, counted: false)), k["key"]!, .int(mac)]) > 0 { words.causes.otherRise() } }
        }
        // An older part of a chat came in after a newer one, which was then given to the account the folder had changed to.
        try heard(earlier, signIns, db)
        var latest: [String: UsageItem] = [:]
        for r in reads { for i in r.items where !i.isAdvice && latest[i.run].map({ $0.at <= i.at }) ?? true { latest[i.run] = i } }
        for (run, i) in latest {
            if copies.contains(run) { try db.run("UPDATE usage_run SET origin=NULL WHERE run=? AND at<=? AND origin IS NOT NULL", [.int(try words.id(run, db)), .real(i.at)]) }
            try db.run("""
                INSERT INTO usage_run VALUES(?,?,?,?,?,?,?) ON CONFLICT(run) DO UPDATE SET at=excluded.at,model=excluded.model,asked=excluded.asked,effort=excluded.effort,version=excluded.version,origin=coalesce(origin,excluded.origin)
                WHERE excluded.at>at OR (excluded.at=at AND (model IS NOT excluded.model OR asked IS NOT excluded.asked
                    OR effort IS NOT excluded.effort OR version IS NOT excluded.version OR (origin IS NULL AND excluded.origin IS NOT NULL)))
                """, [.int(try words.id(run, db)), .real(i.at), .optional(i.model), .optional(RunWord.name(i.asked)), .optional(RunWord.effort(i.effort)), .optional(RunWord.version(i.version)), .optional(RunWord.app(i.origin))])
        }
        let day = Date().timeIntervalSince1970 - 86400
        // The figures themselves are kept for good when they change, so that old chats can say how high a limit went. UsageKit finds out whose they are.
        for r in reads { for (name, s) in r.seen { func f(_ w: SeenLimit.Window?) -> LimitLog.Figure? { w.map { .init(used: $0.usedPercent, minutes: $0.windowDurationMins, resets: $0.resetsAt) } }
            try LimitLog.codex(folder: r.folder, name: name, at: s.at, title: s.limit.limitName, f(s.limit.primary), f(s.limit.secondary), db) } }
        let ceiling = day + 86400 + UsageParser.slack
        var pruned = false
        for r in reads { for (name, s) in r.seen where s.at > day {
            // Servers give the same reset a few seconds apart, so it is rounded to ten minutes here. The exact one is in the body.
            try db.run("INSERT INTO usage_seen_limit VALUES(?,?,?,?,?) ON CONFLICT DO UPDATE SET at=excluded.at,body=excluded.body WHERE excluded.at>at",
                       [.text(r.folder), .text(name), .int(Int64((s.limit.resets + 300) / 600)), .real(s.at), .text(String(decoding: try JSONEncoder().encode(s.limit), as: UTF8.self))])
            // Every row in the batch has the same cut-off. A future row must still go immediately
            // so it cannot mask a later reading of the same reset.
            if !pruned || s.at > ceiling {
                try db.run("DELETE FROM usage_seen_limit WHERE at<? OR at>?", [.real(day), .real(ceiling)])
                pruned = true
            }
        } }
        for f in files {
            // A chat that goes on keeps its row. Replaced, the row moved to the end each time, and its name, the list of free pages and the first page of the database were written with it.
            let row: [Database.Value] = [.int(f.finished ? f.file.size : -1), .real(f.file.modified), .blob(try JSONEncoder().encode(f.mark)), .text(f.file.url.path)]
            if try db.changes("UPDATE usage_file SET size=?,modified=?,mark=? WHERE path=? AND size>=0", row) == 0 { try db.run("INSERT OR REPLACE INTO usage_file(size,modified,mark,path) VALUES(?,?,?,?)", row) }
            try RuleQueue.saved(.tokens, .text(f.file.url.path), db)
            let state = f.mark.state, path = Database.Value.text(f.file.url.path)
            // An old whole tally can survive an append while an owner change still needs a full read.
            if state.tally?.whole == true, state.routes != nil, state.tool != .claude || state.ownersFromStart == true && state.totalsFromStart == true {
                try db.run("DELETE FROM run_again WHERE path=?", [path])
            }
            // A creator retry needs the first line even if an append carried the old mark forward.
            if state.ownersFromStart == true, state.tool != .codex || state.who == nil || !f.owners.isEmpty {
                try db.run("DELETE FROM past_end WHERE path=?1 AND NOT EXISTS (SELECT 1 FROM past_total WHERE path=?1)", [path])
            }
            if f.finished { try HistoryStore.retireOld(.text(f.file.url.path), db) }
        }
    }

    func add(_ items: [(item: UsageItem, account: String)], from mac: String, totals: [ToolTotal] = [], withdrawn: [Int64] = [], then: @Sendable (isolated Database) throws -> Void) async throws {
        let words = words
        try await change { db in
            let mac = try words.id(mac, db)
            for key in withdrawn {
                let k = Database.Value.int(key)
                // A correction from a peer may only withdraw that peer's copy.
                guard try !db.run("DELETE FROM usage_copy WHERE key=? AND mac=? AND rev=0 RETURNING key", [k, .int(mac)]).isEmpty else { continue }
                if try db.run("SELECT 1 FROM usage_copy WHERE key=? LIMIT 1", [k]).isEmpty { try words.retire(key, db) }
                else {
                    // Another Mac still has the figures that were taken back here. They stay, but prove nothing any more: the corrected ones replace them, also when they are smaller.
                    // What this Mac counted itself is only a moment weaker, so that an earlier part of the same answer does not replace it.
                    if try db.run("SELECT 1 FROM usage_copy WHERE key=? AND rev>0", [k]).isEmpty { try db.run("DELETE FROM usage_proof WHERE key=?", [k]) }
                    else { try db.run("UPDATE usage_proof SET seen=seen-1 WHERE key=?", [k]) }
                    try words.settle(k, db)
                }
            }
            for (i, account) in items { try words.put(i, mac: mac, own: false, folder: 0, account: try words.id(account, db), db) }
            for t in totals { try words.put(t, mac: mac, own: false, db) }
            try then(db)
        }
    }

    /// Adds up again only the hours that changed.
    /// A day of them at a time, newest first, so that nobody waits for the database while hundreds are done.
    func sumHours(me: String) async throws {
        let words = words; var older = false
        while try await change({ db in try sumHours(me: me, db) }) { try Task.checkCancellation(); await Task.yield() }
        while try await change({ db in try ProjectTables.catchUp(db) }) { older = true; try Task.checkCancellation(); await Task.yield() }
        let all = older; try await change { db in if try all || words.placed != ProjectTables.age(db) { try ProjectTables.settle(words, db) } }
    }
    /// True while there are more.
    private func sumHours(me: String, _ db: isolated Database) throws -> Bool {
        try words.causes.save(db)
        let hours = try db.run("SELECT hour FROM usage_dirty ORDER BY hour DESC LIMIT 25").compactMap { $0["hour"]?.int }; guard !hours.isEmpty else { return false }
        let more = hours.count > 24, first = more ? hours[23] : hours.last!, some = "(SELECT hour FROM usage_dirty WHERE hour>=\(first))"
        try db.run("DELETE FROM usage_hour WHERE hour IN \(some)")
        try db.run("""
            INSERT INTO usage_hour SELECT d.hour,provider,model,project,account,mac,fast,band,count(*),\(Self.sums)
            FROM \(some) d CROSS JOIN usage_request r ON r.at>=d.hour AND r.at<d.hour+3600 GROUP BY d.hour,provider,model,project,account,mac,fast,band
            """)
        // A new chat, or one that went on in another folder, may belong to a project.
        try ProjectTables.fill(some, words, db)
        // The order of the joins is fixed: left to itself SQLite reads every request for every hour.
        // The graphs show output for each hour of what ran on this Mac, so a chat copied here from another is left out. Chats counted by an older version, whose file has gone since, keep their old figure.
        // All providers in one pass: every request of the hour is looked up for it, and it was once for each provider.
        let mac = try words.id(me, db), tools = Provider.allCases.map { "'\($0.rawValue)'" }.joined(separator: ",")
        for p in Provider.allCases { try db.run("DELETE FROM sample WHERE series=? AND at IN \(some) AND src='history'", [.text("tokens/" + p.rawValue)]) }
        try db.run("""
            INSERT INTO sample(at,series,value,src) SELECT hour,'tokens/'||tool,sum(output),'history' FROM (
              SELECT hour,(SELECT text FROM usage_name WHERE id=provider) tool,output FROM (
                SELECT d.hour hour,r.provider provider,sum(r.output) output FROM \(some) d CROSS JOIN usage_request r INDEXED BY usage_request_at ON r.at>=d.hour AND r.at<d.hour+3600 WHERE r.mac=? AND \(HistoryStore.notOld("r.run")) GROUP BY 1,2)
              UNION ALL SELECT d.hour,h.tool,h.output FROM \(some) d CROSS JOIN history_usage h ON h.tool IN (\(tools)) AND h.hour=d.hour WHERE \(HistoryStore.onlyOld("h.run"))) WHERE tool IN (\(tools)) GROUP BY hour,tool
            """, [.int(mac)])
        try db.run("DELETE FROM usage_dirty WHERE hour>=?", [.int(first)]); return more
    }

    static func band(_ steps: [Int]) -> String { steps.isEmpty ? "0" : "CASE " + steps.sorted().reversed().map { "WHEN new_input+cache_read+write_5m+write_1h>\($0) THEN \($0)" }.joined(separator: " ") + " ELSE 0 END" }
    /// A model that costs more above some size needs its requests split at that size. New sizes are rare; the sums are then made again.
    func use(steps: [Int], _ db: isolated Database) throws {
        guard !Set(steps).isSubset(of: words.steps) else { return }
        let all = Array(Set(steps + words.steps)).sorted()
        let band = Self.band(all)
        try db.run("INSERT INTO run_dirty SELECT DISTINCT run,1 FROM usage_request WHERE band<>\(band) ON CONFLICT(run) DO UPDATE SET n=n+1")
        try db.run("UPDATE usage_request SET band=\(band) WHERE band<>\(band)")
        try db.set("usage_steps", all.map(String.init).joined(separator: ",")); words.steps = all
    }

    // MARK: What the tools wrote in the chat
    private typealias Native = (account: String, email: String, native: String)
    private static func natives(_ db: isolated Database) throws -> [Native] {
        guard try db.run("SELECT name FROM sqlite_master WHERE name IN ('usage_account','usage_terms')").count == 2 else { return [] }
        return try db.run("SELECT a.id,a.email,t.native FROM usage_account a JOIN usage_terms t ON t.account=a.id WHERE a.provider='codex'").compactMap { r in
            guard let id = r["id"]?.string, let email = r["email"]?.string, !email.isEmpty, let native = r["native"]?.string, native.utf8.count == 10, native.allSatisfy(\.isHexDigit) else { return nil }
            return (id, email, native)
        }
    }
    static func newCreators(_ db: isolated Database) throws -> Bool {
        let tried = Set(try db.get("usage_natives")?.components(separatedBy: ",") ?? [])
        return try natives(db).contains { !tried.contains($0.native) }
    }
    func retryCreators(_ available: Set<String>) async throws {
        try await change { db in
            let rows = try Self.natives(db); guard !rows.isEmpty else { return }
            let tried = Set(try db.get("usage_natives")?.components(separatedBy: ",") ?? []), fresh = rows.filter { !tried.contains($0.native) }
            guard !fresh.isEmpty else { return }
            for row in fresh where try db.run("SELECT 1 x FROM usage_link WHERE org='codex' AND account=? LIMIT 1", [.text(row.account)]).isEmpty {
                var queued: Set<String> = []
                for r in try db.run("""
                    WITH files AS (
                      SELECT path,modified,coalesce(json_extract(CAST(mark AS TEXT),'$.state.who'),
                        (SELECT who FROM usage_told WHERE org='codex' AND chat=json_extract(CAST(mark AS TEXT),'$.state.chat') LIMIT 1)) who
                      FROM usage_file WHERE iif(json_valid(CAST(mark AS TEXT)),json_extract(CAST(mark AS TEXT),'$.state.tool')='codex',0))
                    SELECT path,modified,who FROM files WHERE who IN
                      (SELECT who FROM usage_told t WHERE org='codex' AND NOT EXISTS
                        (SELECT 1 FROM usage_link l WHERE l.who=t.who AND l.org=t.org))
                    ORDER BY modified DESC,path
                    """) {
                    guard let path = r["path"]?.string, available.contains(path), let who = r["who"]?.string, queued.insert(who).inserted else { continue }
                    try db.run("INSERT OR IGNORE INTO past_end VALUES(?,?)", [.text(path), r["modified"]!])
                    try db.run("DELETE FROM past_total WHERE path=?", [.text(path)])
                }
                break
            }
            try db.set("usage_natives", tried.union(fresh.map { $0.native }).sorted().joined(separator: ","))
        }
    }

    private static func linked(_ who: String, _ org: String, _ db: isolated Database) throws -> String {
        try db.run("""
            SELECT account FROM usage_link WHERE who=?1 AND org=?2 GROUP BY account
            HAVING count(*)*100>=95*(SELECT count(*) FROM usage_link WHERE who=?1 AND org=?2)
            """, [.text(who), .text(org)]).first?["account"]?.string ?? ""
    }
    func saveOwners(_ owners: [ChatOwner], _ links: [ChatLink], _ db: isolated Database, how: String = "line", past: Bool = false) throws {
        if !owners.isEmpty || !links.isEmpty { words.about = nil; words.ownerChanges &+= 1 }
        var links = links
        if owners.contains(where: { $0.creator != nil }) {
            let rows = try Self.natives(db)
            for o in owners where o.org == "codex" {
                guard let creator = o.creator else { continue }
                for r in rows where Text.shortHash(r.email + "|" + creator) == r.native { links.append((o.who, o.org, r.account, o.chat)) }
            }
        }
        var before: [String: (who: String, org: String, account: String)] = [:]
        for l in links {
            let key = l.who + l.org
            if !past, before[key] == nil { before[key] = (l.who, l.org, try Self.linked(l.who, l.org, db)) }
            try db.run("INSERT INTO usage_link VALUES(?,?,?,?) ON CONFLICT DO NOTHING", [.text(l.who), .text(l.org), .text(l.chat), .text(l.account)])
        }
        for l in before.values {
            guard try Self.linked(l.who, l.org, db) != l.account else { continue }
            try db.run("INSERT INTO usage_heard SELECT chat FROM usage_told WHERE who=? AND org=? ON CONFLICT DO NOTHING", [.text(l.who), .text(l.org)])
        }
        for o in owners {
            if how == "line", !o.org.isEmpty, let last = try db.run("SELECT who,org FROM usage_told WHERE chat=? AND at<=? AND how='line' ORDER BY at DESC LIMIT 1", [.text(o.chat), .real(o.at)]).first,
               last["who"]?.string == o.who, last["org"]?.string == o.org { continue }
            let wrote = try db.run("INSERT INTO usage_told VALUES(?,?,?,?,?) ON CONFLICT DO NOTHING RETURNING 1 x", [.text(o.chat), .real(o.at), .text(o.who), .text(o.org), .text(how)])
            if !past, !wrote.isEmpty { try db.run("INSERT INTO usage_heard VALUES(?) ON CONFLICT DO NOTHING", [.text(o.chat)]) }
        }
    }
    struct Told {
        typealias Row = (at: Double, who: String, org: String, account: String)
        var lines: [Row] = [], records: [Row] = [], creator: String?
        // nil leaves the question open. An empty answer rules out the folder.
        func line(_ at: Double, hook: Double? = nil) -> String? {
            let last = lines.last { $0.at <= at && !$0.who.isEmpty }
            for row in lines.reversed() where row.at <= at {
                if let last, row.at <= last.at { break }
                if row.org.isEmpty || last != nil && row.org != last?.org { return (hook ?? -.infinity) > row.at ? nil : "" }
            }
            return last?.account
        }
        func record(_ at: Double) -> String? {
            if lines.contains(where: { $0.at <= at && $0.org.isEmpty }) { return "" }
            guard let r = records.first else { return nil }
            guard records.count == 1, !lines.contains(where: { !$0.who.isEmpty && $0.who != r.who }),
                  (lines.last { $0.at <= at }?.org ?? r.org) == r.org else { return "" }
            return r.account
        }
    }

    // MARK: Sign-ins
    /// Which account each settings folder was signed in to, and when, as UsageKit saw it. Outside those times nobody knows.
    struct SignIns: Sendable {
        struct Row: Sendable, Equatable { var account: String, since: Double, until: Double? }
        var rows: [String: [Row]] = [:]
        /// What sessions said, and the Claude accounts known by a sign-in we can ask. A claim for any other account is not used.
        var sessions: [String: [(at: Double, account: String)]] = [:], known: Set<String> = []
        /// When the week of each Codex account is or was reset, from the provider's own answers.
        var resets: [String: [Double]] = [:]
        /// Servers work out a reset afresh each time, so it can differ by a moment. The same as in UsageKit's SeenLimits.
        private func has(_ account: String, _ reset: Double) -> Bool { resets[account]?.contains { abs($0 - reset) <= 120 } ?? false }
        /// True when a folder went from one account to another after this time.
        func changed(after t: Double) -> Bool { rows.values.contains { r in r.indices.dropFirst().contains { r[$0].since > t && r[$0].account != r[$0 - 1].account } } }
        /// A session's own word comes first. Without one the folder's account is used, except for the desktop app: it saves its
        /// chats in the same folder but signs in by itself, so there the folder proves nothing.
        /// One that began before the folder changed hands can go on with the sign-in it started with. Then what Codex said about
        /// its week around that very request must fit exactly one of the accounts the folder had since the chat began. Without that nobody knows, and it is never simply given to the new one.
        func account(_ folder: String, chat: String, own: Bool, at: Double, told: Told = Told(), began: () throws -> Double?, resets seen: () throws -> [[Double]]) rethrows -> String {
            let hook = sessions[chat]?.last { $0.at <= at + 5 }
            if let account = told.line(at, hook: hook?.at) { return account }
            let list: [Row] = folder == UsageRoot.coworkFolder ? [] : (rows[folder] ?? [])
            let i = list.lastIndex { $0.since <= at && at <= $0.until ?? .infinity }, signedIn = i.map { list[$0].account } ?? ""
            if let said = hook?.account { return said == signedIn || known.contains(said) ? said : "" }
            if let account = told.record(at) { return account }
            guard var j = i else { return told.creator ?? "" }
            guard !own else { return "" }
            while j > 0, list[j - 1].account == signedIn { j -= 1 }
            guard j > 0, let start = try began(), start < list[j].since else { return signedIn }
            guard folder.hasPrefix("codex:"), let reset = RunTally.reset(in: try seen(), at: at) else { return "" }
            let fits = Set(list[...i!].filter { $0.until ?? .infinity >= start }.map(\.account)).filter { has($0, reset) }; return fits.count == 1 ? fits.first! : ""
        }
        var stamp: String { rows.sorted { $0.key < $1.key }.map { k, v in k + v.map { "\($0.account)\($0.since)\($0.until ?? 0)" }.joined() }.joined() + known.sorted().joined() }
    }
    /// Each chat and each pair are looked up once in a transaction.
    struct About {
        var first: [String: Double], begun: [String: Double] = [:], said: [String: [[Double]]] = [:], earlier: [String: Double] = [:]
        private var chats: [String: Told] = [:], accounts: [String: String] = [:]
        mutating func told(_ chat: String, _ provider: String, _ db: isolated Database) throws -> Told {
            guard provider == "claude" || provider == "codex" else { return Told() }
            let id = provider + chat
            if let t = chats[id] { return t }
            var t = Told()
            for r in try db.run("SELECT at,who,org,how FROM usage_told WHERE chat=? ORDER BY at", [.text(chat)]) {
                guard let who = r["who"]?.string, let org = r["org"]?.string, let at = r["at"]?.double else { continue }
                guard (org == "codex") == (provider == "codex") else { continue }
                let key = who + org
                if !who.isEmpty, accounts[key] == nil { accounts[key] = try UsageStore.linked(who, org, db) }
                let row = (at, who, org, accounts[key] ?? "")
                if org == "codex" {
                    guard r["how"]?.string == "line" else { continue }
                    let account = accounts[key] ?? ""
                    t.creator = t.creator == nil || t.creator == account ? account : ""
                }
                else if r["how"]?.string == "line" { t.lines.append(row) } else if r["how"]?.string == "record" { t.records.append(row) }
            }
            if chats.count >= 5000 { chats = [:]; accounts = [:]; begun = [:]; said = [:] }
            chats[id] = t; return t
        }
        init(first: [String: Double] = [:]) { self.first = first }
        mutating func began(_ chat: String, _ s: UsageStore, _ db: isolated Database) throws -> Double? {
            if let b = begun[chat] { return b }
            let old = try db.run("SELECT min(at) t FROM usage_request WHERE chat=?", [.int(try s.words.id(chat, db))]).first?["t"]?.double, new = first[chat], b = [old, new].compactMap { $0 }.min()
            if let old, let new, new < old { earlier[chat] = new }; begun[chat] = b; return b
        }
        mutating func resets(_ run: String, _ s: UsageStore, _ db: isolated Database) throws -> [[Double]] {
            if let r = said[run] { return r }
            let body = try db.run("SELECT body FROM run_tally WHERE run=?", [.int(try s.words.id(run, db))]).first?["body"]?.string
            let r = body.flatMap { try? Wire.decoder().decode(RunTally.Outcome.self, from: Data($0.utf8)) }?.resets ?? []; said[run] = r; return r
        }
    }
    /// The resets of each account are kept for good: readings are thinned out after two weeks, and an old chat would lose its proof.
    private func keepResets(_ tables: Set<String>) async throws {
        var found: Set<String> = []; func add(_ account: String, _ t: Double) { if t > 0, t < 1e11 { found.insert("\(Int64(t / 60)) \(account)") } }
        if tables.contains("usage_terms"), try await !db.run("SELECT 1 x FROM pragma_table_info('usage_terms') WHERE name='resets'").isEmpty {
            for r in try await db.run("SELECT account,resets FROM usage_terms WHERE account LIKE 'codex/%' AND resets IS NOT NULL") {
                guard let a = r["account"]?.string, let all = r["resets"]?.string.flatMap({ try? JSONDecoder().decode([String: Double].self, from: Data($0.utf8)) }) else { continue }
                if let t = all["week"] { add(a, t) }
            }
        }
        for name in try await db.seriesNames(prefix: "resets/codex/") {
            let p = name.split(separator: "/"); guard p.count == 4, p[3] == "week" else { continue }
            for r in try await db.run("SELECT DISTINCT value FROM sample WHERE series=? AND value IS NOT NULL", [.text(name)]) { if let t = r["value"]?.double { add("codex/\(p[2])", t) } }
        }
        let have = Set(try await db.run("SELECT account,minute FROM run_reset").compactMap { r in r["account"]?.string.map { "\(r["minute"]?.int ?? 0) \($0)" } }), new = found.subtracting(have); guard !new.isEmpty else { return }
        try await db.transaction { db in for n in new { let p = n.split(separator: " ", maxSplits: 1); try db.run("INSERT OR IGNORE INTO run_reset VALUES(?,?)", [.text(String(p[1])), .int(Int64(p[0]) ?? 0)]) } }
    }
    func signIns() async throws -> SignIns {
        var s = SignIns(); let tables = Set(try await db.run("SELECT name FROM sqlite_master WHERE name IN ('usage_signin','usage_account','usage_terms')").compactMap { $0["name"]?.string })
        for r in try await db.run("SELECT * FROM usage_session ORDER BY at") { if let id = r["session"]?.string, let t = r["at"]?.double, let a = r["account"]?.string { s.sessions[id, default: []].append((t, a)) } }
        if tables.contains("usage_account") { s.known = Set(try await db.run("SELECT id FROM usage_account WHERE provider='claude'").compactMap { $0["id"]?.string }) }
        guard tables.contains("usage_signin") else { return s }
        for r in try await db.run("SELECT * FROM usage_signin ORDER BY since") {
            guard let f = r["folder"]?.string, let a = r["account"]?.string, let t = r["since"]?.double else { continue }
            guard f != UsageRoot.coworkFolder else { continue }
            s.rows[f, default: []].append(.init(account: a, since: t, until: r["until"]?.double))
        }
        // Only of use where a folder of Codex changed hands.
        if s.rows.contains(where: { k, v in k.hasPrefix("codex:") && Set(v.map(\.account)).count > 1 }) {
            try await keepResets(tables); for r in try await db.run("SELECT account,minute FROM run_reset") { if let a = r["account"]?.string, let m = r["minute"]?.int { s.resets[a, default: []].append(Double(m) * 60 + 30) } }
        }
        return s
    }
    /// A switch is noticed a little after it happened, so requests from around then are looked at again. So is a chat
    /// whose session has spoken since. Nothing is looked at when neither has changed. It goes page by page, so others get
    /// the database in between, and it is only called done after the last one: if it stops before, it starts again.
    @discardableResult func apply(_ s: SignIns, me: String, until end: Double = .infinity) async throws -> Bool {
        let stamp = Text.shortHash(s.stamp + "3"), all = try await db.get("usage_signins") != stamp
        let resets = Text.shortHash(s.resets.sorted { $0.key < $1.key }.map { "\($0.key)\($0.value.map { Int($0 / 600) }.sorted())" }.joined()), before = try await db.get("run_resets"), news = !s.resets.isEmpty && before != resets
        if all, let first = s.rows.values.compactMap(\.first?.since).min() { try await look(s, me, "r.at>=?", [.real(first)]) }
        if news, !all {
            // A full pass above already covered these chats.
            // Another reset of an account is known. Only chats that went on after their folder changed hands can gain from it.
            for (folder, r) in s.rows where folder.hasPrefix("codex:") { for i in r.indices.dropFirst() where r[i].account != r[i - 1].account {
                for c in try await db.run("SELECT DISTINCT n.text t FROM usage_request q JOIN usage_name n ON n.id=q.chat WHERE q.at>=?1 AND q.at<?1+1209600 AND EXISTS (SELECT 1 FROM usage_request o WHERE o.chat=q.chat AND o.at<?1)", [.real(r[i].since)]) { if let t = c["t"]?.string { try await look(s, me, "r.at>=? AND r.chat=(SELECT id FROM usage_name WHERE text=?)", [.real(r[i].since), .text(t)]) } }
            } }
        }
        if news { try await db.set("run_resets", resets) }
        if all {
            try await db.run("INSERT INTO run_dirty SELECT DISTINCT r.run,1 FROM usage_told t JOIN usage_name n ON n.text=t.chat JOIN usage_request r ON r.chat=n.id WHERE t.org='codex' ON CONFLICT(run) DO UPDATE SET n=n+1")
            try await db.set("usage_signins", stamp)
        }
        let many = try await !db.run("SELECT 1 FROM usage_heard LIMIT 1 OFFSET 200").isEmpty
        if many { try await startWhole() }
        let recent = many ? "AND EXISTS (SELECT 1 FROM usage_session WHERE session=h.session AND at>=?3)" : ""
        let lastHour: [Database.Value] = many ? [.real(Date().timeIntervalSince1970 - 3600)] : []
        var after: String?
        while true {
            let heard = try await db.run("SELECT session,EXISTS(SELECT 1 FROM usage_told WHERE chat=h.session) told FROM usage_heard h WHERE session>=?1 AND (?2 OR session>?1) \(recent) ORDER BY session LIMIT 256", [.text(after ?? ""), .int(after == nil ? 1 : 0)] + lastHour)
            for row in heard {
                if after != nil, ProcessInfo.processInfo.systemUptime >= end { return true }
                guard let session = row["session"]?.string else { continue }; after = session
                let said = s.sessions[session] ?? [], id = Database.Value.text(session), told = row["told"]?.int == 1
                if !told, let first = said.first {
                    try await look(s, me, "r.at>=? AND r.chat=(SELECT id FROM usage_name WHERE text=?)", [.real(first.at - 5), id])
                } else {
                    try await look(s, me, "r.chat=(SELECT id FROM usage_name WHERE text=?)", [id])
                }
                // Proof may have changed even where the account stayed the same.
                try await change { db in
                    if told { try db.run("INSERT INTO run_dirty SELECT DISTINCT run,1 FROM usage_request WHERE chat=(SELECT id FROM usage_name WHERE text=?) ON CONFLICT(run) DO UPDATE SET n=n+1", [id]) }
                    // Later pages may still use the previous sign-in. Keep anything newer for a final check.
                    try db.run("""
                        DELETE FROM usage_heard WHERE session=?1 AND (SELECT count(*) FROM usage_session WHERE session=?1)=?2
                          AND (NOT EXISTS (SELECT 1 FROM kv WHERE k='usage_whole') OR EXISTS (SELECT 1 FROM whole_heard WHERE session=?1))
                        """, [id, .int(Int64(said.count))])
                }
            }
            if heard.count < 256 { break }
        }
        if try await db.get("usage_whole") != nil { return false }     // The rest waits for catch-up.
        return try await !db.run("SELECT 1 x FROM usage_heard LIMIT 1").isEmpty
    }
    @discardableResult func startWhole(afterPast: Bool = false) async throws -> Bool {
        try await change { db in
            let changed = try afterPast && db.get("usage_past") != nil
            if !changed {
                if try db.get("usage_whole") != nil { return true }
                guard try !db.run("SELECT 1 FROM usage_heard LIMIT 1 OFFSET 200").isEmpty else { return false }
            }
            words.about = nil
            try db.run("DELETE FROM whole_heard")
            try db.run("INSERT INTO whole_heard SELECT session FROM usage_heard")
            try db.set("usage_whole", String(Int64.min))
            if changed { try db.run("DELETE FROM kv WHERE k='usage_past'") }
            return true
        }
    }

    /// The next key and the requests before it are committed together.
    func wholePage(_ s: SignIns, me: String) async throws -> Bool {
        try await change { db in
            guard let from = try db.get("usage_whole").flatMap(Int64.init) else { return false }
            var about = words.about ?? About(); words.about = nil
            if let next = try page(s, me, "1", [], from, &about, db) {
                try db.set("usage_whole", String(next)); words.about = about
                return true
            }
            try db.run("""
                INSERT INTO run_dirty SELECT DISTINCT r.run,1 FROM usage_told t
                JOIN usage_name n ON n.text=t.chat JOIN usage_request r ON r.chat=n.id
                WHERE true ON CONFLICT(run) DO UPDATE SET n=n+1
                """)
            // heard_again removes sessions from this snapshot even when their queue entry already existed.
            try db.run("DELETE FROM usage_heard WHERE session IN (SELECT session FROM whole_heard)")
            try db.run("DELETE FROM whole_heard")
            try db.run("DELETE FROM kv WHERE k='usage_whole'")
            return false
        }
    }
    private func look(_ s: SignIns, _ me: String, _ which: String, _ values: [Database.Value]) async throws {
        var next: Int64? = .min
        while let from = next {
            try Task.checkCancellation()
            next = try await change { db in
                var about = About()
                return try page(s, me, which, values, from, &about, db)
            }
        }
    }
    private func page(_ s: SignIns, _ me: String, _ which: String, _ values: [Database.Value], _ from: Int64, _ about: inout About, _ db: isolated Database) throws -> Int64? {
        let mac = try words.id(me, db), rows = try db.run("""
            SELECT r.key,r.run run_id,c.own,r.at,p.text provider,a.text account,f.text folder,h.text chat,u.text run FROM usage_request r CROSS JOIN usage_copy c ON c.key=r.key AND c.mac=? AND c.rev>0 JOIN usage_name p ON p.id=r.provider JOIN usage_name a ON a.id=c.account JOIN usage_name f ON f.id=c.folder JOIN usage_name h ON h.id=r.chat JOIN usage_name u ON u.id=r.run
            WHERE \(which) AND r.key>=? ORDER BY r.key LIMIT 1000
            """, [.int(mac)] + values + [.int(from)])
        var moved = Set<Int64>()
        for r in rows {
            guard let runID = r["run_id"]?.int, let key = r["key"], let at = r["at"]?.double, let old = r["account"]?.string, let folder = r["folder"]?.string, let chat = r["chat"]?.string, let run = r["run"]?.string else { continue }
            let new = try s.account(folder, chat: chat, own: r["own"]?.int == 1, at: at, told: try about.told(chat, r["provider"]?.string ?? "", db), began: { try about.began(chat, self, db) }, resets: { try about.resets(run, self, db) }); guard new != old else { continue }
            try db.run("UPDATE usage_copy SET account=? WHERE key=? AND mac=?", [.int(try words.id(new, db)), key, .int(mac)]); try words.settle(key, db)
            moved.insert(runID)
        }
        for run in moved {
            try db.run("INSERT OR REPLACE INTO usage_moved SELECT ?,coalesce(max(rev),0)+1 FROM usage_moved", [.int(run)])
        }
        guard rows.count == 1000, let last = rows.last?["key"]?.int, last < Int64.max else { return nil }
        return last + 1
    }
}
extension Database {
    func saveBatch<T: Sendable>(_ store: UsageStore, _ generation: String?, requests: Int? = nil, _ f: @Sendable (isolated Database) throws -> T) throws -> (T, Double) {
        let start = ProcessInfo.processInfo.systemUptime
        let result = try change(store.words) { db in
            guard try db.get("records.change") == generation else { throw CancellationError() }
            return try f(db)
        }
        let hold = ProcessInfo.processInfo.systemUptime - start
        store.batches.record(requests, hold)
        return (result, hold)
    }

    fileprivate func change<T>(_ w: UsageStore.Words, _ f: (isolated Database) throws -> T) throws -> T {
        let steps = w.steps, causes = w.causes; var out: T?
        w.hasT3 = nil; w.sample = nil
        do { try transaction { out = try f($0) }; return out! } catch { w.ids = [:]; w.rev = nil; w.about = nil; w.placed = nil; w.steps = steps; w.causes = causes; throw error }
    }
}

extension UsageStore.Words {
    func id(_ s: String?, _ db: isolated Database) throws -> Int64 {
        guard let s, !s.isEmpty else { return 0 }; if let i = ids[s] { return i }
        if ids.count > 20_000 { ids = [:] }
        try db.run("INSERT OR IGNORE INTO usage_name(text) VALUES(?)", [.text(s)])
        guard let i = try db.run("SELECT id FROM usage_name WHERE text=?", [.text(s)]).first?["id"]?.int else { throw Failure(.failed, "A name could not be saved with the token counts.") }
        ids[s] = i; return i
    }
    func nextRev(_ db: isolated Database, counted: Bool = true) throws -> Int64 {
        if counted { causes.otherRise() }
        let r = try (rev ?? max(db.get("records.rev.usage_copy").flatMap(Int64.init) ?? 0, db.run("SELECT max(coalesce((SELECT max(rev) FROM usage_copy WHERE rev>0),0),coalesce((SELECT max(rev) FROM usage_withdrawn),0)) r").first?["r"]?.int ?? 0)) + 1; rev = r; return r
    }
    func withdraw(_ key: Int64, _ db: isolated Database) throws {
        try db.run("INSERT OR REPLACE INTO usage_withdrawn VALUES(?,?)", [.int(key), .int(try nextRev(db))])
    }
    func retire(_ key: Int64, _ db: isolated Database) throws {
        let args = [Database.Value.int(key)]
        try db.run("INSERT OR IGNORE INTO usage_dirty SELECT CAST(at/3600 AS INTEGER)*3600 FROM usage_request WHERE key=?", args)
        try db.run("INSERT INTO run_dirty SELECT run,1 FROM usage_request WHERE key=? ON CONFLICT(run) DO UPDATE SET n=n+1", args)
        try db.run("DELETE FROM usage_proof WHERE key=?", args)
        try db.run("DELETE FROM usage_request WHERE key=?", args)
    }
    func put(_ i: UsageItem, mac: Int64, own: Bool, folder: Int64, account: Int64, _ db: isolated Database) throws {
        if i.t3 { _ = try learn(i, mac: mac, own: own, db); return }
        let key = try gravityKey(i, db)
        try put(SavedRequest(i, self, db), key: key, ran: i.ran, ownSignIn: i.ownSignIn, mac: mac, own: own, folder: folder, account: account, copiedIn: i.provider == .claude && i.chat == i.run ? i.copiedIn : nil, db)
        if let miss = i.miss { try saveMiss(miss, db) }
    }
    func put(_ found: SavedRequest, key: Int64, ran: Int, ownSignIn: Bool, mac: Int64, own: Bool, folder: Int64, account: Int64, copiedIn: String? = nil, learnt: Bool = false, _ db: isolated Database) throws {
        if !learnt, try hasRecovered(db) { try replaceT3(found, key, db) }
        let here = ran > 0 ? mac : 0, mine = account; var new = found
        let old = try db.run("SELECT r.*,p.seen,p.bits FROM usage_request r LEFT JOIN usage_proof p ON p.key=r.key WHERE r.key=?", [.int(key)]).first, was = old.map(SavedRequest.init)
        if let was { let named = new.project; new = try was.joined(new) { a, b in try text(a, db) < text(b, db) }
            // The transcript time can be later than the database time. The transcript
            // omits writes and reasoning even when both describe the very same answer.
            new.fast = was.fast || found.fast
            if was.tokens != found.tokens || was.grade != found.grade, try text(found.provider, db) == Provider.antigravity.rawValue {
                let other = new.tokens == found.tokens ? was.tokens : found.tokens
                if new.tokens.newInput == other.newInput, new.tokens.cacheRead == other.cacheRead {
                    if new.tokens.cacheWrite == 0 { new.tokens.cacheWrite5m = other.cacheWrite }
                    if new.tokens.thinking == 0 { new.tokens.thinking = min(other.thinking, new.tokens.output) }
                }
                if was.grade != found.grade { new.at = was.grade > found.grade ? was.at : found.at }
            }
            if let copiedIn, was.chat != found.chat, try id(copiedIn, db) == was.chat {
                new.chat = found.chat; new.run = found.run
                try db.run("INSERT OR IGNORE INTO usage_heard SELECT text FROM usage_name WHERE id IN (?,?)", [.int(was.chat), .int(found.chat)])
            }
            // The Mac whose own folder it is knows the repository it belongs to. Its word replaces one from a Mac that only has a copy.
            if !own, ran == 2, named != 0, named != new.project, try db.run("SELECT 1 x FROM usage_copy WHERE key=? AND mac<>? AND ran=2", [.int(key), .int(mac)]).isEmpty { new.project = named }
        }
        let changed = was != new
        if changed {
            if was?.sameRow(as: new) != true {
                let t = new.tokens, size = t.input, band = steps.last { $0 < size } ?? 0
                let figures: [Database.Value] = [.real(new.at), .int(new.provider), .int(new.model), .int(new.project), .int(new.chat), .int(new.run), .int(new.fast ? 1 : 0), .int(Int64(band))] + [t.newInput, t.cacheRead, t.cacheWrite5m, t.cacheWrite1h, t.output, t.thinking].map { .int(Int64($0)) }
                if let was {
                    if was.at == new.at, was.chat == new.chat, was.run == new.run, was.project == new.project {
                        try db.run("UPDATE usage_request SET provider=?,model=?,fast=?,band=?,new_input=?,cache_read=?,write_5m=?,write_1h=?,output=?,thinking=? WHERE key=?", [figures[1], figures[2]] + figures.dropFirst(6) + [.int(key)])
                    } else {
                        try db.run("UPDATE usage_request SET at=?,provider=?,model=?,project=?,chat=?,run=?,fast=?,band=?,new_input=?,cache_read=?,write_5m=?,write_1h=?,output=?,thinking=? WHERE key=?", figures + [.int(key)])
                    }
                } else {
                    try db.run("INSERT INTO usage_request(at,provider,model,project,chat,run,fast,band,new_input,cache_read,write_5m,write_1h,output,thinking,key,account,mac) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", figures + [.int(key), .int(mine), .int(here)])
                }
            }
            try db.run("INSERT INTO usage_proof(key,seen,bits) VALUES(?,?,?) ON CONFLICT(key) DO UPDATE SET seen=excluded.seen,bits=excluded.bits", [.int(key), .int(new.seen), .int(new.bits)])
        }
        var moved = false
        // A sample of T3 Code came before the chat itself. Only the chat's own folder says whose it is, even when every figure is the same.
        if own, old != nil, folder != 0, let sample = try sampleFolder(db), folder != sample,
           try !db.run("UPDATE usage_copy SET folder=?,account=?,own=?,rev=? WHERE key=? AND mac=? AND folder=? RETURNING 1 x", [.int(folder), .int(account), .int(ownSignIn ? 1 : 0), .int(try nextRev(db, counted: false)), .int(key), .int(mac), .int(sample)]).isEmpty { moved = true; try settle(.int(key), db) }
        let row = changed ? old ?? ["mac": .int(here), "account": .int(mine)] : nil
        let copied = try db.changes(own ? Self.ownCopy : Self.peerCopy, [.int(key), .int(mac), .int(Int64(ran)), .int(folder), .int(account), .int(own ? try nextRev(db, counted: false) : 0), .int(changed ? 1 : 0), .int(ownSignIn ? 1 : 0)]) > 0
        if moved, !copied { causes.otherRise() }
        if own, copied { causes.rise(was, new, changed: changed) }
        if row.map({ $0["mac"]?.int != here || $0["account"]?.int != account }) ?? copied { try settle(.int(key), db) }
    }
    private static let ownCopy = copy("CASE WHEN account=0 THEN excluded.account ELSE account END", "?7 OR excluded.ran>ran"), peerCopy = copy("excluded.account", "?7 IS NOT NULL AND (excluded.ran>ran OR excluded.account<>account)")
    private static func copy(_ account: String, _ when: String) -> String { """
        INSERT INTO usage_copy VALUES(?1,?2,?3,?4,?5,?6,?8) ON CONFLICT(key,mac) DO UPDATE SET ran=max(ran,excluded.ran), rev=excluded.rev, account=\(account)
        WHERE \(when)
        """ }
    func saveMiss(_ m: UsageMiss, _ db: isolated Database) throws {
        let changed = try db.changes("""
            INSERT INTO usage_miss(key,reason,tokens) SELECT key,?2,?3 FROM usage_request WHERE key=?1
            ON CONFLICT(key) DO UPDATE SET reason=iif(reason='other',excluded.reason,reason),tokens=coalesce(tokens,excluded.tokens)
            WHERE (reason='other' AND excluded.reason<>'other') OR (tokens IS NULL AND excluded.tokens IS NOT NULL)
            """, [.int(m.key), .text(m.reason), m.tokens.map { .int(Int64($0)) } ?? .null])
        if changed > 0 { try db.run("INSERT INTO run_dirty SELECT run,1 FROM usage_request WHERE key=? ON CONFLICT(run) DO UPDATE SET n=n+1", [.int(m.key)]) }
    }
    /// nil while no sample was ever counted here. Looked up once in a transaction.
    private func sampleFolder(_ db: isolated Database) throws -> Int64? {
        if let now = ids[UsageRoot.sampleFolder] { return now }; if let known = sample { return known }
        let id = try db.run("SELECT id FROM usage_name WHERE text=?", [.text(UsageRoot.sampleFolder)]).first?["id"]?.int
        sample = .some(id); return id
    }
    private func text(_ id: Int64, _ db: isolated Database) throws -> String { try db.run("SELECT text FROM usage_name WHERE id=?", [.int(id)]).first?["text"]?.string ?? "" }
    /// A copied chat belongs to the Mac that ran it: the only one its folder belongs to, or the only one that has it. Otherwise nobody can say.
    func settle(_ key: Database.Value, _ db: isolated Database) throws {
        let copies = try db.run("SELECT mac,ran,account FROM usage_copy WHERE key=?", [key]), best = copies.compactMap { $0["ran"]?.int }.max() ?? 0
        let top = copies.filter { $0["ran"]?.int == best }, accounts = Set(copies.compactMap { $0["account"]?.int })
        let mac = best > 0 && top.count == 1 ? top[0]["mac"]?.int ?? 0 : 0, account = mac != 0 ? top[0]["account"]?.int ?? 0 : accounts.count == 1 ? accounts.first! : 0
        try db.run("UPDATE usage_request SET mac=?1,account=?2 WHERE key=?3 AND (mac<>?1 OR account<>?2)", [.int(mac), .int(account), key])
    }
}

/// One request as it is saved, with its words as numbers.
struct SavedRequest: Equatable {
    var at: Double, provider: Int64, model: Int64, project: Int64, chat: Int64, run: Int64, tokens: UsageTokens, seen: Int64, grade: Int, told: Bool, advice: Bool, fast: Bool
    var bits: Int64 { Int64(grade) | (told ? 4 : 0) | (advice ? 8 : 0) }
    func sameRow(as o: Self) -> Bool {
        at == o.at && provider == o.provider && model == o.model && project == o.project &&
            chat == o.chat && run == o.run && fast == o.fast && tokens == o.tokens
    }
    private var evidence: [Int64] { UsageItem.evidence(grade: grade, seen: seen, told: told, fast: fast, tokens) }
    /// The same choice as `UsageItem.join`.
    func joined(_ o: Self, before: (Int64, Int64) throws -> Bool) rethrows -> Self {
        let first = at <= o.at ? self : o, second = at <= o.at ? o : self; var a = self, b = o
        if try UsageItem.beats(b.evidence, a.evidence) || b.evidence == a.evidence && a.model != b.model && before(a.model, b.model) { swap(&a, &b) }
        a.tokens.takeHour(from: b.tokens)
        if a.model == 0 || !a.told && b.told { a.model = b.model; a.told = b.told }
        a.at = first.at; a.chat = first.chat; a.run = first.run; a.project = first.project != 0 ? first.project : second.project; return a
    }
}
extension SavedRequest {
    init(_ i: UsageItem, _ w: UsageStore.Words, _ db: isolated Database) throws {
        self.init(at: i.at, provider: try w.id(i.provider.rawValue, db), model: try w.id(i.model, db), project: try w.id(i.project, db), chat: try w.id(i.chat, db), run: try w.id(i.run, db), tokens: i.tokens, seen: i.seen, grade: i.grade, told: i.told, advice: i.isAdvice, fast: i.fast)
    }
    init(_ r: [String: Database.Value]) {
        func n(_ k: String) -> Int64 { r[k]?.int ?? 0 }
        let t = UsageTokens(newInput: Int(n("new_input")), cacheRead: Int(n("cache_read")), cacheWrite5m: Int(n("write_5m")), cacheWrite1h: Int(n("write_1h")), output: Int(n("output")), thinking: Int(n("thinking"))), b = n("bits")
        self.init(at: r["at"]?.double ?? 0, provider: n("provider"), model: n("model"), project: n("project"), chat: n("chat"), run: n("run"), tokens: t, seen: n("seen"), grade: Int(b & 3), told: b & 4 != 0, advice: b & 8 != 0, fast: n("fast") != 0)
    }
}
