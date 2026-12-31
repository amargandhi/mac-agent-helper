import Foundation
import HelperCore

/// What one Mac's own files and readings say about a run, beside its tokens. Token totals, answering models, accounts and the Mac that did the work
/// are never in it: they come from the counted requests, which all Macs settle in the same way, so no run is counted twice.
struct RunNote: Codable, Sendable, Equatable {
    var run: String, provider: Provider, chat: String? = nil, parent: String? = nil
    var word: String?, version: String?, asked: String?, effort: String?, project: String?
    var ran = 1                           // 2: its folder is in this Mac's home. 0: in a home this Mac does not have. 1: cannot tell
    var started: Double?, last: Double?, ended: Double?
    var turns: Int?, prompts: Int?
    var proof: AccountProof?, accountFrom: String?
    var stop: RunStop?, stopAt: Double?, tools: RunTools?
    var claim: String?, saved: Bool?
    var limits: [RunLimit]?, load: RunMac?, routes: [RunRoute]?, misses: [UsageMiss]?
    /// Who started it through another program, its own thread there when it started one on another Mac, and when it stood still.
    var from: RunFrom?, thread: String?, halts: RunHalts?
    static let most = 32_768              // characters of a note that another Mac takes
}

/// What a word a tool wrote about itself must look like. Anyone can start a tool under any name, a path to a program too, so one that does not
/// fit is not known: it is neither saved, nor sent, nor taken from another Mac.
enum RunWord {
    private static func fits(_ s: String?, _ most: Int, _ also: String, _ first: (UInt8) -> Bool) -> String? {
        guard let s, let a = s.utf8.first, s.utf8.count <= most, first(a), s.utf8.allSatisfy({ letter($0) || digit($0) || also.utf8.contains($0) }), Clean.allowed(s) else { return nil }; return s
    }
    private static func letter(_ c: UInt8) -> Bool { (65...90).contains(c) || (97...122).contains(c) }
    private static func digit(_ c: UInt8) -> Bool { (48...57).contains(c) }
    /// `codex_cli_rs`, `sdk-ts`, `T3 Code`.
    static func app(_ s: String?) -> String? { fits(s, 40, " ._+-") { letter($0) || digit($0) } }
    /// `2.1.358`, `v0.150.0-alpha.1`.
    static func version(_ s: String?) -> String? { fits(s, 40, "._+-") { digit($0) || $0 == 118 }.flatMap { $0.contains(where: \.isNumber) ? $0 : nil } }
    static func effort(_ s: String?) -> String? { fits(s, 24, "_-", letter) }
    static func short(_ s: String?) -> String? {
        guard let s, (1...24).contains(s.utf8.count), s.utf8.allSatisfy({ (97...122).contains($0) || digit($0) || $0 == 45 || $0 == 95 }), Clean.allowed(s) else { return nil }
        return s
    }
    /// The first 60 characters. Any other name is counted, but not said.
    static func tool(_ s: String) -> String { Clean.allowed(s) ? fits(String(s.prefix(60)), 60, "_.:-") { letter($0) || digit($0) || $0 == 95 } ?? "unknown" : "unknown" }
    static func tools(_ all: [String: Int]) -> [String: Int] { Dictionary(all.map { (tool($0.key), $0.value) }, uniquingKeysWith: +) }
    /// A model, a project or an ID can have a slash in it. None is a path or an address.
    static func name(_ s: String?, _ most: Int = 80) -> String? {
        guard let s = Clean.label(s, limit: most) else { return nil }
        if !s.utf8.contains(where: { $0 == 47 || $0 == 126 || $0 == 64 || $0 == 92 }) { return s }          // none of / ~ @ and backslash: nothing below can be in it
        return s.hasPrefix("/") || s.hasPrefix("~") || s.hasPrefix(".") && s.contains("/") || s.contains("@") || s.contains("/Users/") || s.contains("\\") || s.contains("://") ? nil : s
    }
}
extension RunNote {
    /// Only words of the right form. The same for one that is saved, sent or received.
    var plain: RunNote { plain(Date()) }
    func plain(_ now: Date) -> RunNote {
        var n = self; n.word = RunWord.app(word); n.version = RunWord.version(version); n.effort = RunWord.effort(effort); n.asked = RunWord.name(asked); n.project = RunWord.name(project); n.claim = RunWord.effort(claim)
        if let accountFrom, !["chat", "app-record", "app-record+org", "mixed"].contains(accountFrom) { n.accountFrom = nil }
        n.routes = routes?.prefix(RunRoute.most).compactMap { $0.checked(now) }
        n.misses = misses?.prefix(UsageMiss.most).map(\.checked)
        if let t = tools { n.tools!.byTool = RunWord.tools(t.byTool) }
        n.limits = limits?.compactMap { l in guard let a = RunWord.name(l.account, 160), let w = RunWord.name(l.window) else { return nil }; var l = l; l.account = a; l.window = w; return l }
        if let m = load { n.load!.power = RunWord.effort(m.power); n.load!.network = RunWord.name(m.network, 20) }
        n.from = from?.checked(now.timeIntervalSince1970 + 86400); n.thread = Clean.id(thread); n.halts = halts?.checked(now)
        return n
    }
}

/// One name for each app, from the word the tool itself writes. A word that is not here stays as it is.
enum RunApp {
    /// `cli` alone is what both tools have called their command, so the provider decides.
    static func name(_ word: String?, _ p: Provider?) -> String? {
        guard let word, !word.isEmpty else { return nil }; let low = word.lowercased()
        if low == "cli" || low == "exec", p == .codex { return Brand["codex-cli"]?.title }
        return Brand.app(word)?.title ?? word
    }
}

/// The joined runs. `run_fact` has one row for each run and the Mac that did it, `run_part` its requests added up in quarters of an hour,
/// which every time zone's days fall on, and `run_note` what each Mac says of its own runs. `run_dirty` holds the runs to join again.
enum RunTables {
    static let quarter = 900.0
    private static let kinds = ["new_input", "cache_read", "write_5m", "write_1h", "output", "thinking"]
    static let sums = kinds.map { "sum(\($0)) \($0)" }.joined(separator: ",")
    private static let dirty = "ON CONFLICT(run) DO UPDATE SET n=n+1"
    private static func named(_ id: String) -> String { "INSERT INTO run_dirty SELECT id,1 FROM usage_name WHERE text=\(id) \(dirty)" }
    private static let schema = [
        "CREATE TABLE IF NOT EXISTS run_route(run INTEGER NOT NULL, at REAL NOT NULL, app TEXT, app_how TEXT, app_version TEXT, engine TEXT, engine_version TEXT, route TEXT, asked TEXT, effort TEXT, effort_how TEXT, speed TEXT, speed_how TEXT, tier TEXT, cache_asked TEXT, ends INTEGER, PRIMARY KEY(run,at)) WITHOUT ROWID",
        // A tally can come from an older reader, or a file with only copied lines. Neither makes a span ours.
        "CREATE TABLE IF NOT EXISTS run_route_local(run INTEGER NOT NULL, at REAL NOT NULL, asked INTEGER NOT NULL, PRIMARY KEY(run,at)) WITHOUT ROWID",
        "CREATE INDEX IF NOT EXISTS run_route_unasked ON run_route_local(run,at) WHERE asked=0",
        "CREATE TABLE IF NOT EXISTS run_dirty(run INTEGER PRIMARY KEY, n INTEGER NOT NULL)",
        """
        CREATE TABLE IF NOT EXISTS run_fact(id INTEGER PRIMARY KEY, run INTEGER NOT NULL, mac INTEGER NOT NULL, chat INTEGER NOT NULL, parent INTEGER NOT NULL, provider INTEGER NOT NULL, app INTEGER NOT NULL, project INTEGER NOT NULL,
          first REAL NOT NULL, last REAL NOT NULL, requests INTEGER, answered REAL, active REAL, stop TEXT NOT NULL, verdict TEXT, note INTEGER, UNIQUE(run,mac))
        """,
        "CREATE INDEX IF NOT EXISTS run_fact_last ON run_fact(last)", "CREATE INDEX IF NOT EXISTS run_fact_chat ON run_fact(chat)",
        // `mac` is the Mac as the request has it. Of a chat only partly known to be from one Mac, the rest has 0 here.
        """
        CREATE TABLE IF NOT EXISTS run_part(fact INTEGER NOT NULL, q INTEGER NOT NULL, mac INTEGER NOT NULL, model INTEGER NOT NULL, account INTEGER NOT NULL, project INTEGER NOT NULL, fast INTEGER NOT NULL, band INTEGER NOT NULL, provider INTEGER NOT NULL,
          requests INTEGER NOT NULL, \(kinds.map { "\($0) INTEGER NOT NULL" }.joined(separator: ",")), PRIMARY KEY(fact,q,mac,model,account,project,fast,band)) WITHOUT ROWID
        """,
        "CREATE INDEX IF NOT EXISTS run_part_q ON run_part(q)",
        // `rev` numbers this Mac's own notes in the order they changed, so another Mac can ask for what is new. 0: not this Mac's to tell.
        "CREATE TABLE IF NOT EXISTS run_note(run INTEGER NOT NULL, mac INTEGER NOT NULL, rev INTEGER NOT NULL, body TEXT NOT NULL, PRIMARY KEY(run,mac)) WITHOUT ROWID",
        "CREATE INDEX IF NOT EXISTS run_note_rev ON run_note(rev) WHERE rev>0",
        // How each run went, from the file that says most of it. `body` is a RunTally.Outcome.
        "CREATE TABLE IF NOT EXISTS run_tally(run INTEGER PRIMARY KEY, file INTEGER NOT NULL, whole INTEGER NOT NULL, at REAL NOT NULL, body TEXT NOT NULL)",
        // Files that were read before anyone looked at that. They are read once more, slowly, the newest first.
        "CREATE TABLE IF NOT EXISTS run_again(path TEXT PRIMARY KEY, modified REAL NOT NULL) WITHOUT ROWID",
        // A name from beside the chat, and for a sub-agent the one that started it. Never sent to another Mac.
        "CREATE TABLE IF NOT EXISTS run_title(run TEXT PRIMARY KEY, title TEXT, parent TEXT) WITHOUT ROWID",
        // When the week of each Codex account is or was reset, by the minute. `run_later`: runs whose last reading comes after they end.
        "CREATE TABLE IF NOT EXISTS run_reset(account TEXT NOT NULL, minute INTEGER NOT NULL, PRIMARY KEY(account,minute)) WITHOUT ROWID",
        "CREATE TABLE IF NOT EXISTS run_later(run INTEGER PRIMARY KEY, due REAL NOT NULL)",
        "CREATE TABLE IF NOT EXISTS run_peer(mac TEXT PRIMARY KEY, book TEXT NOT NULL, cursor INTEGER NOT NULL, at REAL, complete INTEGER NOT NULL)",
        "CREATE TRIGGER IF NOT EXISTS run_new AFTER INSERT ON usage_request BEGIN INSERT INTO run_dirty VALUES(new.run,1) \(dirty); END",
        "CREATE TRIGGER IF NOT EXISTS run_changed AFTER UPDATE OF at,provider,model,project,chat,run,account,mac,fast,new_input,cache_read,write_5m,write_1h,output,thinking ON usage_request BEGIN INSERT INTO run_dirty VALUES(old.run,1),(new.run,1) \(dirty); END",
        "CREATE TRIGGER IF NOT EXISTS run_read AFTER INSERT ON history_runs BEGIN \(named("new.id")); END",
        "CREATE TRIGGER IF NOT EXISTS run_claimed AFTER INSERT ON history_claims BEGIN \(named("new.run")); END",
    ]
    // Old requests still belong in token reports, even when their chat has gone.
    static func visible(_ prefix: String, _ db: isolated Database) throws -> String {
        guard let since = try db.get("records.chats").flatMap(Double.init), let mac = try db.get("records.local") else { return "1" }
        let me = try db.run("SELECT id FROM usage_name WHERE text=?", [.text(mac)]).first?["id"]?.int ?? -1
        return "(\(prefix)mac NOT IN (0,\(me)) OR \(prefix)at>\(since))"
    }
    static func prepare(_ db: isolated Database) throws {
        try tables(db); try RunLinks.prepare(db)
        // Runs that were joined before their stops were written down are joined once more. They are few.
        if try db.get("run_stops") == nil {
            try db.run("INSERT INTO run_dirty SELECT run,1 FROM run_tally WHERE iif(json_valid(body),json_extract(body,'$.stop')='limit' OR json_extract(body,'$.stops') IS NOT NULL,0) ON CONFLICT DO NOTHING")
            try db.set("run_stops", "1")
        }
    }
    private static func tables(_ db: isolated Database) throws {
        let had = try db.get("run_facts"), routes = try db.get("run_routes"); guard had != "4" || routes != "1" else { return }
        for s in schema { try db.run(s) }
        // Older chats get theirs when their files are read again. That is not started here.
        if routes != "1" { try db.set("run_routes", "1") }
        guard had != "4" else { return }
        try clean(db)
        // The proof of an account was weaker: any longer limit, whenever it was said. The provider's answers are looked through again, and so are the chats.
        try db.run("DELETE FROM run_reset"); try db.run("DELETE FROM kv WHERE k='run_resets'")
        try db.run("INSERT INTO run_again SELECT path,modified FROM usage_file WHERE size>=0 AND iif(json_valid(CAST(mark AS TEXT)),json_extract(CAST(mark AS TEXT),'$.state.tally.resets'),NULL) IS NOT NULL ON CONFLICT DO NOTHING")
        // 2 and 3 had everything else but the later tables, so nothing more has to be read or joined again.
        if had == "2" || had == "3" { try db.set("run_facts", "4"); return }
        try db.run("INSERT INTO run_dirty SELECT DISTINCT run,1 FROM usage_request WHERE true ON CONFLICT DO NOTHING")
        try db.run("INSERT INTO run_dirty SELECT n.id,1 FROM history_runs h JOIN usage_name n ON n.text=h.id WHERE true ON CONFLICT DO NOTHING")
        try db.run("INSERT INTO run_again SELECT path,modified FROM usage_file WHERE size>=0 AND path NOT LIKE '%.db' AND path NOT LIKE '%/usage.json' ON CONFLICT DO NOTHING")
        try db.set("run_facts", "4")
    }
    /// Words saved before their form was checked. What was sent to another Mac is sent again without them.
    private static func clean(_ db: isolated Database) throws {
        let again = "ON CONFLICT(run) DO UPDATE SET n=n+1"; var bad: Set<String> = []
        for (column, form) in [("origin", RunWord.app), ("version", RunWord.version), ("effort", RunWord.effort), ("asked", { RunWord.name($0) })] as [(String, (String?) -> String?)] {
            for r in try db.run("SELECT DISTINCT \(column) w FROM usage_run WHERE \(column) IS NOT NULL") { if let v = r["w"], let w = v.string, form(w) != w {
                if column == "origin" { bad.insert(w) }
                try db.run("INSERT INTO run_dirty SELECT run,1 FROM usage_run WHERE \(column)=? \(again)", [v]); try db.run("UPDATE usage_run SET \(column)=NULL WHERE \(column)=?", [v])
            } }
        }
        func text<T: Encodable>(_ v: T) throws -> Database.Value { .text(String(decoding: try Wire.encoder().encode(v), as: UTF8.self)) }
        for r in try db.run("SELECT run,body FROM run_tally") { if let id = r["run"], var o = r["body"]?.string.flatMap({ try? Wire.decoder().decode(RunTally.Outcome.self, from: Data($0.utf8)) }), let t = o.tools, case let names = RunWord.tools(t.byTool), names != t.byTool {
            o.tools!.byTool = names; try db.run("UPDATE run_tally SET body=? WHERE run=?", [try text(o), id])
        } }
        var rev = try db.run("SELECT max(rev) r FROM run_note WHERE rev>0").first?["r"]?.int ?? 0
        for r in try db.run("SELECT run,mac,rev,body FROM run_note ORDER BY rev") { if let run = r["run"], let mac = r["mac"], let n = r["body"]?.string.flatMap({ try? Wire.decoder().decode(RunNote.self, from: Data($0.utf8)) }), case let p = n.plain, p != n {
            if let w = n.word, p.word == nil { bad.insert(w) }; let mine = r["rev"]?.int ?? 0 > 0; if mine { rev += 1 }
            try db.run("UPDATE run_note SET rev=?,body=? WHERE run=? AND mac=?", [.int(mine ? rev : 0), try text(p), run, mac]); try db.run("INSERT INTO run_dirty VALUES(?,1) \(again)", [run])
        } }
        for w in bad { if let id = try db.run("SELECT id FROM usage_name WHERE text=?", [.text(w)]).first?["id"] {
            try db.run("INSERT INTO run_dirty SELECT run,1 FROM run_fact WHERE app=? \(again)", [id]); try db.run("UPDATE run_fact SET app=0 WHERE app=?", [id])
            // The word itself goes too, unless something that was counted has the same name.
            let used = try db.run("SELECT 1 x WHERE EXISTS (SELECT 1 FROM usage_request WHERE ?1 IN (provider,model,project,chat,run,account,mac)) OR EXISTS (SELECT 1 FROM usage_total WHERE ?1 IN (chat,model,mac)) OR EXISTS (SELECT 1 FROM usage_copy WHERE ?1 IN (mac,folder,account)) OR EXISTS (SELECT 1 FROM run_fact WHERE ?1 IN (run,mac,chat,parent,provider,project)) OR EXISTS (SELECT 1 FROM run_note WHERE ?1 IN (run,mac)) OR EXISTS (SELECT 1 FROM usage_run WHERE run=?1) OR EXISTS (SELECT 1 FROM run_tally WHERE run=?1)", [id])
            if used.isEmpty { try db.run("DELETE FROM usage_name WHERE id=?", [id]) }
        } }
    }
}

/// Joins the runs that changed.
extension UsageStore {
    /// How the run of a file went, saved with the place reading got to. The same file replaces what it said before. Another copy of
    /// the chat only does when it says more.
    func saveTally(_ t: RunTally?, of path: String, switched: Bool = true, _ db: isolated Database) throws {
        joins.windows.saved(path); guard let t, let name = t.run else { return }
        let run = try words.id(name, db)
        // It says more now about whose limits it used: what was counted before is looked at again.
        // The same reset said again only matters to requests nobody could place, and only where a folder changed hands.
        if switched, let r = t.resets, case let old = try db.run("SELECT body FROM run_tally WHERE run=?", [.int(run)]).first?["body"]?.string.flatMap({ try? Wire.decoder().decode(RunTally.Outcome.self, from: Data($0.utf8)).resets }) ?? [], r != old,
           try r.map({ $0.prefix(2) }) != old.map({ $0.prefix(2) }) || !db.run("SELECT 1 x FROM usage_request WHERE run=? AND account=0 AND at>=? LIMIT 1", [.int(run), .real((old.last?.last ?? 0) - 60)]).isEmpty {
            try db.run("INSERT INTO usage_heard SELECT DISTINCT c.text FROM usage_request r JOIN usage_name c ON c.id=r.chat WHERE r.run=? ON CONFLICT DO NOTHING", [.int(run)])
        }
        // Equal last times are common when copies overlap. Pick the same source in either
        // reading order, and keep its time current even when the outcome has not changed.
        let body = String(decoding: try Wire.encoder().encode(t.outcome), as: UTF8.self), new = try db.run("""
            INSERT INTO run_tally VALUES(?1,?2,?3,?4,?5) ON CONFLICT(run) DO UPDATE SET file=excluded.file,whole=excluded.whole,at=excluded.at,body=excluded.body
            WHERE (file=excluded.file OR (excluded.whole,excluded.at,excluded.file)>(whole,at,file))
              AND (body<>excluded.body OR whole<>excluded.whole OR at<>excluded.at OR file<>excluded.file) RETURNING 1 x
            """, [.int(run), .int(UsageItem.key(path)), .int(t.whole ? 1 : 0), .real(t.last ?? 0), .text(body)])
        if !new.isEmpty { try db.run("INSERT INTO run_dirty VALUES(?,1) ON CONFLICT(run) DO UPDATE SET n=n+1", [.int(run)]) }
    }
    /// Files still to be read again, the newest first.
    func again(_ limit: Int) async throws -> [String] { try await db.run("SELECT path FROM run_again ORDER BY modified DESC,path LIMIT ?", [.int(Int64(limit))]).compactMap { $0["path"]?.string } }
    struct Reread: Sendable {
        var projects: [Int64: (old: String, new: String)] = [:], copies: [Int64: (from: String, to: String)] = [:]
        var owners: [ChatOwner] = [], links: [ChatLink] = [], misses: [UsageMiss] = []
        var totals: [String: ToolTotal] = [:], job = JobEvidence()

        mutating func take(_ parser: inout UsageParser) {
            for i in parser.items.values {
                if let m = i.miss { misses.append(m) }
                if let old = i.folderName, let new = i.project { projects[i.key] = (old, new) }
                if let copy = i.copiedIn { copies[i.copiedKey ?? i.key] = (copy, i.chat) }
            }
            owners += parser.owners; links += parser.links; job.add(parser.takeJob())
            totals.merge(parser.totals) { _, last in last }
            parser.items = [:]; parser.seen = [:]; parser.owners = []; parser.links = []; parser.totals = [:]
        }
    }
    /// The file was read again up to where counting stopped. Its tokens were counted then, so only what was not looked at before is saved.
    /// False: it has grown since, and the rest is still to be read.
    func saveAgain(_ path: String, _ new: UsageMark, _ found: Reread, me: String) async throws -> Bool {
        try await change { db in
            guard try db.get("records.chats") == nil || !db.run("SELECT 1 FROM run_again WHERE path=?", [.text(path)]).isEmpty else { return true }
            guard let r = try db.run("SELECT mark FROM usage_file WHERE path=?", [.text(path)]).first, case .blob(let d)? = r["mark"], var mark = try? JSONDecoder().decode(UsageMark.self, from: d) else { try db.run("DELETE FROM run_again WHERE path=?", [.text(path)]); return true }
            let mac = try words.id(me, db); var names: [String: String] = [:], sent: Set<Int64> = []
            for (key, p) in found.projects {
                names[p.old] = p.new
                let done = try db.run("UPDATE usage_request SET project=? WHERE key=? AND project=? RETURNING 1 x", [.int(try words.id(p.new, db)), .int(key), .int(try words.id(p.old, db))])
                if !done.isEmpty, try db.changes("UPDATE usage_copy SET rev=? WHERE key=? AND mac=? AND rev>0", [.int(try words.nextRev(db, counted: false)), .int(key), .int(mac)]) > 0, sent.insert(key).inserted { words.causes.otherRise() }
            }
            for (old, new) in names { try db.run("UPDATE history_runs SET project=? WHERE path=? AND project=?", [.text(new), .text(path), .text(old)]) }
            guard mark.offset == new.offset, mark.tail == new.tail else { return false }
            for t in found.totals.values { try words.put(t, mac: mac, own: true, db) }
            var changed = Set<String>()
            for (key, copy) in found.copies {
                let old = try words.id(copy.from, db), parent = try words.id(copy.to, db)
                let moved = try db.run("""
                    UPDATE usage_request SET chat=?1,run=?1 WHERE key=?2 AND chat=?3 AND run=?3 RETURNING key
                    """, [.int(parent), .int(key), .int(old)])
                guard !moved.isEmpty else { continue }
                if try db.changes("UPDATE usage_copy SET rev=? WHERE key=? AND mac=? AND rev>0", [.int(try words.nextRev(db, counted: false)), .int(key), .int(mac)]) > 0, sent.insert(key).inserted { words.causes.otherRise() }
                changed.insert(copy.from); changed.insert(copy.to)
            }
            for chat in changed {
                try db.run("INSERT OR IGNORE INTO usage_heard VALUES(?)", [.text(chat)])
                try db.run("DELETE FROM usage_run WHERE run=?1 AND NOT EXISTS(SELECT 1 FROM usage_request WHERE run=?1)", [.int(try words.id(chat, db))])
            }
            if let child = new.state.tally?.run, changed.contains(child) {
                try db.run("UPDATE usage_run SET origin=? WHERE run=?", [.optional(RunWord.app(new.state.origin)), .int(try words.id(child, db))])
            }
            for m in found.misses { try words.saveMiss(m, db) }
            let prior = mark.state
            mark.state.latest = new.state.latest; mark.state.totalsFromStart = new.state.totalsFromStart
            if new.state.tool == .claude { mark.state.origin = new.state.origin }
            if new.state.tool == .codex {
                mark.state.tier = new.state.tier; mark.state.turnEffort = new.state.turnEffort
                mark.state.model = new.state.model; mark.state.effort = new.state.effort
            }
            if new.cleared == true { mark.cleared = true; mark.goneChats = new.goneChats }           // all of it was cleared: the next new line begins
            mark.state.tally = new.state.tally; mark.state.routes = new.state.routes; mark.state.route = new.state.route; mark.state.plan = new.state.plan
            if new.state.tool == .antigravity { mark.state.run = new.state.run }
            if try db.run("SELECT 1 FROM past_total WHERE path=?", [.text(path)]).isEmpty {
                try saveOwners(found.owners, found.links, db)
                mark.state.signIn = new.state.signIn; mark.state.signInChat = new.state.signInChat; mark.state.who = new.state.who; mark.state.org = new.state.org; mark.state.lastTime = new.state.lastTime
                mark.state.firstWho = new.state.firstWho; mark.state.contextSeen = new.state.contextSeen; mark.state.ownersFromStart = new.state.ownersFromStart
            }
            mark.state.job = new.state.job
            if mark.state != prior {
                try db.run("UPDATE usage_file SET mark=? WHERE path=?", [.blob(try JSONEncoder().encode(mark)), .text(path)])
            }
            try db.run("DELETE FROM run_again WHERE path=?", [.text(path)])
            try saveJob(found.job, nil, mac: mac, db)
            try saveTally(mark.state.tally, of: path, db); try saveRoutes(mark.state, db); return true
        }
    }
    func forgetAgain(_ path: String) async throws { try await db.run("DELETE FROM run_again WHERE path=?", [.text(path)]) }
    private func note(_ r: [String: Database.Value]?) -> RunNote? { r?["body"]?.string.flatMap { try? Wire.decoder().decode(RunNote.self, from: Data($0.utf8)) } }
    private func text(_ id: Int64, _ db: isolated Database) throws -> String? { id == 0 ? nil : try db.run("SELECT text FROM usage_name WHERE id=?", [.int(id)]).first?["text"]?.string }

    /// A run that nothing was counted in has no number yet. It gets one, so it can be joined too.
    func nameRuns() async throws {
        try await db.transaction { db in
            for r in try db.run("SELECT id FROM history_runs h WHERE NOT EXISTS (SELECT 1 FROM usage_name n WHERE n.text=h.id)") { if let id = r["id"] {
                try db.run("INSERT OR IGNORE INTO usage_name(text) VALUES(?)", [id]); try db.run("INSERT INTO run_dirty SELECT id,1 FROM usage_name WHERE text=? ON CONFLICT(run) DO UPDATE SET n=n+1", [id])
            } }
        }
    }
    /// `only`: none but these.
    func dirtyRuns(_ limit: Int, holdingBefore: Double? = nil, only: Set<Int64>? = nil) async throws -> [(run: Int64, n: Int64, at: Double)] {
        // By the time noted for each run: looking through all its requests for the last one took seconds with a year of chats.
        let time = "coalesce(r.at,(SELECT last_seen FROM history_runs WHERE id=(SELECT text FROM usage_name WHERE id=d.run)))"
        var sql = "SELECT d.run,d.n,\(time) at FROM run_dirty d LEFT JOIN usage_run r ON r.run=d.run", args: [Database.Value] = []
        if let holdingBefore {
            sql += """
                 WHERE NOT (coalesce(\(time)<?,0) AND EXISTS(SELECT 1 FROM run_fact WHERE run=d.run)
                  AND EXISTS(SELECT 1 FROM usage_name n JOIN history_runs h ON h.id=n.text WHERE n.id=d.run AND
                    (EXISTS(SELECT 1 FROM past_end WHERE path=h.path) OR EXISTS(SELECT 1 FROM run_again WHERE path=h.path)
                     OR EXISTS(SELECT 1 FROM usage_file WHERE path=h.path AND size<0))))
                """
            args.append(.real(holdingBefore))
        }
        if let only { sql += "\(holdingBefore == nil ? " WHERE" : " AND") d.run IN (SELECT value FROM json_each(?))"; args.append(.text("[" + only.map(String.init).joined(separator: ",") + "]")) }
        return try await db.run(sql + " ORDER BY \(time) DESC,d.run DESC LIMIT ?", args + [.int(Int64(limit))]).compactMap { r in r["run"]?.int.map { ($0, r["n"]?.int ?? 0, r["at"]?.double ?? 0) } }
    }
    /// The numbers of the runs a question names, as "MAC/RUN" or only the run, and those of their sub-agents that wait to be joined: the answer says how many there are.
    func numbers(of runs: [String]) async throws -> Set<Int64> {
        let names = runs.flatMap { n in [n] + (n.firstIndex(of: "/").map { [String(n[n.index(after: $0)...])] } ?? []) }, list = String(decoding: try Wire.encoder().encode(names), as: UTF8.self)
        return try await db.reading { db in
            let own = Set(try db.run("SELECT id FROM usage_name WHERE text IN (SELECT value FROM json_each(?))", [.text(list)]).compactMap { $0["id"]?.int }); guard !own.isEmpty else { return own }
            // Its chat is that of its first request, as when it is joined. Of a run on another Mac there may be only what that Mac said.
            return own.union(try db.run("""
                SELECT d.run FROM run_dirty d WHERE coalesce((SELECT chat FROM usage_request INDEXED BY usage_request_run WHERE run=d.run ORDER BY at LIMIT 1),
                  (SELECT c.id FROM run_note n JOIN usage_name c ON c.text=iif(json_valid(n.body),json_extract(n.body,'$.chat'),NULL) WHERE n.run=d.run LIMIT 1)) IN (SELECT value FROM json_each(?))
                """, [.text("[" + own.map(String.init).joined(separator: ",") + "]")]).compactMap { $0["run"]?.int })
        }
    }
    /// How long a chat has to be quiet before it is no longer taken for one that is being written to.
    static let quiet = 120.0
    /// Together, runs that wait hold no more requests than this. `usage` by app and the list of runs read theirs from the requests, up to `mostRead`.
    static let mostWaiting: Int64 = 40_000
    /// What is remembered of joined runs until the helper ends. After a start every run is joined once. Touched only by the HistoryEngine actor, but for `windows`.
    final class JoinBook: @unchecked Sendable {
        struct Last: Sendable { var at: Double, stops: String }
        /// When a chat at work was last joined, and the stops by a limit it had then.
        var last: [Int64: Last] = [:]
        /// Until when, in time since the start of the Mac, the passes that come by again soon leave a run alone.
        var rests: [Int64: Double] = [:]
        /// When each other Mac last told of its runs, in time since the start of the Mac.
        var heard: [String: Double] = [:]
        /// When it was last written down that every run is joined, but those that wait on purpose.
        var wholeSaved = -Double.infinity
        /// How many runs were joined, for tests and measuring.
        var joined = 0
        let windows = WindowLooks()
        /// While somebody on another Mac looks, a chat at work is joined at most this often.
        static let again = 300.0
    }
    /// Runs that stand differently from what the other Macs were told: they are new, came to an end, or went on after one. A chat that simply goes on is not among them.
    func turned(me: String) async throws -> Set<Int64> {
        func way(_ body: String) -> String { "iif(coalesce(json_extract(\(body),'$.stop'),'open') IN ('open','unknown'),'',json_extract(\(body),'$.stop')||coalesce(json_extract(\(body),'$.stopAt'),''))" }
        return Set(try await db.run("""
            SELECT d.run FROM (SELECT run FROM run_dirty ORDER BY run DESC LIMIT 500) d CROSS JOIN run_tally t ON t.run=d.run
            LEFT JOIN run_note n ON n.run=d.run AND n.mac=(SELECT id FROM usage_name WHERE text=?)
            WHERE json_valid(t.body) AND (n.run IS NULL OR iif(json_valid(n.body),\(way("n.body")),'') IS NOT \(way("t.body")))
            """, [.text(me)]).compactMap { $0["run"]?.int })
    }
    /// Which of these runs, all being written to now, need not be joined again yet: they were joined since the present quarter of an hour began, the quarter before
    /// it adds up to the same as their requests, no limit has stopped them or let them go on since, and no account they worked on was waited for.
    /// So a chat at work is joined once in a quarter of an hour. `stops`: the stops of each, to be remembered when it is joined.
    func mayWait(_ runs: [Int64], since last: [Int64: JoinBook.Last], now: Double) async throws -> (wait: Set<Int64>, stops: [Int64: String]) {
        guard !runs.isEmpty else { return ([], [:]) }
        let ended = (now / RunTables.quarter).rounded(.down) * RunTables.quarter
        return try await db.reading { db in
            var stops: [Int64: String] = [:], out: Set<Int64> = [], room = Self.mostWaiting
            for r in try db.run("""
                SELECT r.value run,(SELECT coalesce(json_extract(body,'$.stops'),'')||iif(json_extract(body,'$.stop')='limit','|'||coalesce(json_extract(body,'$.stopAt'),''),'') FROM run_tally WHERE run=r.value AND json_valid(body)) s FROM json_each(?) r
                """, [.text("[" + runs.map(String.init).joined(separator: ",") + "]")]) { if let run = r["run"]?.int { stops[run] = r["s"]?.string ?? "" } }
            let kinds = ["new_input", "cache_read", "write_5m", "write_1h", "output", "thinking"], sums = kinds.map { "sum(\($0)) \($0)" }.joined(separator: ","), visible = try RunTables.visible("", db)
            func isSame(_ run: Int64, _ chat: Int64, _ db: isolated Database) throws -> Bool {
                // When requests of that quarter name another chat than the first one of the run, the two differ, and the run does not wait.
                let asked = try db.run("SELECT count(*) requests,sum(account) account,\(sums) FROM usage_request INDEXED BY usage_request_chat WHERE chat=? AND at>=? AND at<? AND run=? AND \(visible)", [.int(chat), .real(ended - RunTables.quarter), .real(ended), .int(run)]).first
                let had = try db.run("SELECT sum(requests) requests,sum(account*requests) account,\(sums) FROM run_part WHERE q=? AND fact IN (SELECT id FROM run_fact WHERE run=?)", [.int(Int64(ended - RunTables.quarter)), .int(run)]).first
                return (["requests", "account"] + kinds).allSatisfy { (asked?[$0]?.int ?? 0) == (had?[$0]?.int ?? 0) }
            }
            // Work on an account after one of its stops says that it goes on again. What was done up to the last joining was looked at then.
            let open = try db.run("SELECT a.id account,min(s.at) at FROM limit_stop s JOIN usage_name a ON a.text=s.account WHERE s.account_on IS NULL GROUP BY s.account").compactMap { r in r["account"]?.int.flatMap { a in r["at"]?.double.map { (a, $0) } } }
            func wentOn(_ run: Int64, _ chat: Int64, since: Double, _ db: isolated Database) throws -> Bool {
                try open.contains { a, at in try !db.run("SELECT 1 x FROM usage_request INDEXED BY usage_request_chat WHERE chat=? AND at>? AND run=? AND account=? LIMIT 1", [.int(chat), .real(max(at + LimitFacts.asked, since)), .int(run), .int(a)]).isEmpty }
            }
            for run in runs {
                guard let l = last[run], l.at >= ended, l.at <= now, l.stops == stops[run] else { continue }
                guard let f = try db.run("SELECT max(chat) chat,sum(requests) n FROM run_fact WHERE run=?", [.int(run)]).first, let chat = f["chat"]?.int, let n = f["n"]?.int, try isSame(run, chat, db), try !wentOn(run, chat, since: l.at, db) else { continue }
                room -= n; if room >= 0 { out.insert(run) }
            }
            return (out, stops)
        }
    }
    /// What the requests of a run add up to, read in one go: they lie all over the file, so looking each of them up is what costs. They are asked for by key,
    /// which is the order they lie in. By the index alone they would come by time, and a long chat reads six times as many pages.
    struct Sums: Sendable {
        var groups: [[String: Database.Value]]                                  // by Mac, quarter, model, account, project, speed, band and tool
        var chat: Int64 = 0, active = 0.0                                       // the chat of the first request, and the time between requests that was work
        var mine: (chat: Int64, provider: Int64)?, ran = 0                      // of this Mac's own copies: the first one, and how sure it is that they ran here
        var spent: (accounts: [String], from: Double, to: Double)?              // the accounts used on this Mac, the most used first, and its time there
    }
    func sums(_ run: Int64, me: Int64, isShort: Bool = true, _ db: isolated Database) throws -> Sums {
        let visible = try RunTables.visible("r.", db)
        // Nearly every chat is short, and tables of its own cost SQLite more than such a chat's requests.
        let few = isShort && visible == "1" ? try short(run, me: me, db) : nil
        let rows = try few ?? db.run("""
            WITH r AS MATERIALIZED (SELECT r.key,r.at,r.mac,r.model,r.account,r.project,r.fast,r.band,r.provider,r.chat,r.new_input,r.cache_read,r.write_5m,r.write_1h,r.output,r.thinking,
              \(visible) seen,(SELECT c.ran FROM usage_copy c WHERE c.key=r.key AND c.mac=?2 AND c.rev>0) ran FROM usage_request r WHERE r.key IN (SELECT key FROM usage_request WHERE run=?1))
            SELECT 0 kind,mac,CAST(at/900 AS INTEGER)*900 q,model,account,project,fast,band,provider,count(*) requests,\(RunTables.sums),min(at) first,max(at) last,0 chat,0 own,NULL ran,NULL active FROM r WHERE seen GROUP BY mac,q,model,account,project,fast,band,provider
            UNION ALL SELECT 1,0,0,0,0,0,0,0,(SELECT provider FROM r WHERE seen AND ran IS NOT NULL ORDER BY at,key LIMIT 1),0,0,0,0,0,0,0,0,0,(SELECT chat FROM r ORDER BY at,key LIMIT 1),
              (SELECT chat FROM r WHERE seen AND ran IS NOT NULL ORDER BY at,key LIMIT 1),(SELECT max(ran) FROM r),(SELECT sum(iif(d<=600,d,0)) FROM (SELECT at-lag(at) OVER (ORDER BY at) d FROM r WHERE seen))
            """, [.int(run), .int(me)])
        var out = Sums(groups: rows.filter { $0["kind"]?.int == 0 })
        if let r = rows.first(where: { $0["kind"]?.int == 1 }) {
            out.chat = r["chat"]?.int ?? 0; out.active = r["active"]?.double ?? 0; out.ran = Int(r["ran"]?.int ?? 0)
            if let p = r["provider"]?.int { out.mine = (r["own"]?.int ?? 0, p) }
        }
        if visible == "1" {
            var used: [Int64: Int64] = [:], from = Double.infinity, to = -Double.infinity
            for g in out.groups where g["mac"]?.int == me {
                used[g["account"]?.int ?? 0, default: 0] += g["requests"]?.int ?? 0; from = min(from, g["first"]?.double ?? from); to = max(to, g["last"]?.double ?? to)
            }
            if !used.isEmpty { out.spent = (try used.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.compactMap { try text($0.key, db) }.filter { !$0.isEmpty }, from, to) }
        } else {
            // After a clear, readings are still looked up for all of its time here.
            let all = try db.run("SELECT a.text account,min(r.at) a,max(r.at) b FROM usage_request r JOIN usage_name a ON a.id=r.account WHERE r.run=? AND r.mac=? GROUP BY r.account ORDER BY count(*) DESC", [.int(run), .int(me)])
            if let from = all.compactMap({ $0["a"]?.double }).min(), let to = all.compactMap({ $0["b"]?.double }).max() { out.spent = (all.compactMap { $0["account"]?.string }.filter { !$0.isEmpty }, from, to) }
        }
        return out
    }
    static let shortest = 48
    /// The same rows as the question in `sums`, added up here. nil: the run has more requests than are worth it.
    private func short(_ run: Int64, me: Int64, _ db: isolated Database) throws -> [[String: Database.Value]]? {
        let rows = try db.run("""
            SELECT r.*,(SELECT c.ran FROM usage_copy c WHERE c.key=r.key AND c.mac=?2 AND c.rev>0) ran FROM usage_request r INDEXED BY usage_request_run WHERE r.run=?1 LIMIT \(Self.shortest + 1)
            """, [.int(run), .int(me)])
        guard rows.count <= Self.shortest else { return nil }
        struct One { let by: [Int64], tokens: [Int64], at: Double, key: Int64, chat: Int64, provider: Int64, ran: Int64? }
        let all = rows.map { r -> One in
            func n(_ k: String) -> Int64 { r[k]?.int ?? 0 }
            let at = r["at"]?.double ?? 0
            return One(by: [n("mac"), Int64(at / 900) * 900] + Self.partColumns[2..<8].map(n), tokens: Self.partColumns[9...].map(n), at: at, key: n("key"), chat: n("chat"), provider: n("provider"), ran: r["ran"]?.int)
        }.sorted { ($0.at, $0.key) < ($1.at, $1.key) }
        var out: [[String: Database.Value]] = []
        for (by, some) in Dictionary(grouping: all, by: \.by).sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }) {
            var r: [String: Database.Value] = ["kind": .int(0), "mac": .int(by[0]), "q": .int(by[1]), "requests": .int(Int64(some.count)), "first": .real(some[0].at), "last": .real(some[some.count - 1].at)]
            for (i, k) in Self.partColumns[2..<8].enumerated() { r[k] = .int(by[i + 2]) }
            for (i, k) in Self.partColumns[9...].enumerated() { r[k] = .int(some.reduce(0) { $0 + $1.tokens[i] }) }
            out.append(r)
        }
        // SQLite adds up with the part each step loses, so this does too.
        var active = 0.0, lost = 0.0
        for (a, b) in zip(all, all.dropFirst()) where b.at - a.at <= 600 { let d = b.at - a.at, t = active + d; lost += abs(active) > abs(d) ? (active - t) + d : (d - t) + active; active = t }
        let mine = all.first { $0.ran != nil }
        out.append(["kind": .int(1), "provider": mine.map { .int($0.provider) } ?? .null, "chat": all.first.map { .int($0.chat) } ?? .null, "own": mine.map { .int($0.chat) } ?? .null,
                    "ran": all.compactMap(\.ran).max().map { .int($0) } ?? .null, "active": .real(active + lost)])
        return out
    }
    /// What this Mac's own files say of a run. nil: it has no copy of it.
    struct Pending: Sendable { let run: Int64, seen: Int64, sums: Sums; var note: RunNote?, later: Double?, asked: Set<Double> = [] }
    func pending(_ runs: [(run: Int64, n: Int64)], me: String) async throws -> [Pending] {
        try await db.reading { db in
            let mac = try db.run("SELECT id FROM usage_name WHERE text=?", [.text(me)]).first?["id"]?.int ?? -1
            return try runs.compactMap { run, _ in
                guard let n = try db.run("SELECT n FROM run_dirty WHERE run=?", [.int(run)]).first?["n"]?.int else { return nil }
                let sums = try self.sums(run, me: mac, db); return Pending(run: run, seen: n, sums: sums, note: try ownNote(run, sums, me: mac, db))
            }
        }
    }
    private func ownNote(_ run: Int64, _ sums: Sums, me: Int64, _ db: isolated Database) throws -> RunNote? {
        guard let id = try text(run, db) else { return nil }
        let r = try db.run("""
            SELECT h.tool,h.project,h.started,h.last_seen,h.ended,u.version,u.asked,u.effort,u.origin,c.outcome,t.body tally,w.parent above,(SELECT s.account FROM usage_session s WHERE s.session=coalesce((SELECT c.text FROM usage_request q JOIN usage_name c ON c.id=q.chat WHERE q.run=?2 LIMIT 1),?1) ORDER BY s.at DESC LIMIT 1) said
            FROM (SELECT 1) LEFT JOIN history_runs h ON h.id=?1 LEFT JOIN usage_run u ON u.run=?2 LEFT JOIN history_claims c ON c.run=?1 LEFT JOIN run_tally t ON t.run=?2 LEFT JOIN run_title w ON w.run=?1
            """, [.text(id), .int(run)]).first ?? [:]
        let first = sums.mine, counted = first != nil
        guard let p = try (counted ? text(first?.provider ?? 0, db) : r["tool"]?.string).flatMap(Provider.init(rawValue:)) else { return nil }
        var n = RunNote(run: id, provider: p); let chat = try text(first?.chat ?? 0, db) ?? id
        n.chat = chat == id ? nil : chat; n.parent = r["above"]?.string ?? n.chat; if counted { n.ran = sums.ran }
        if try !db.run("SELECT 1 x FROM run_route_local WHERE run=? LIMIT 1", [.int(run)]).isEmpty { n.routes = try routes(run, db) }
        if p == .claude {
            let misses = try db.run("""
                SELECT m.* FROM usage_request r JOIN usage_miss m ON m.key=r.key WHERE r.run=? ORDER BY r.at DESC,r.key DESC LIMIT ?
                """, [.int(run), .int(Int64(UsageMiss.most))]).compactMap { r -> UsageMiss? in
                guard let key = r["key"]?.int, let reason = r["reason"]?.string else { return nil }
                return UsageMiss(key: key, reason: reason, tokens: r["tokens"]?.int.map(Int.init))
            }
            if !misses.isEmpty { n.misses = misses }
        }
        n.word = r["origin"]?.string; n.version = r["version"]?.string; n.asked = r["asked"]?.string; n.effort = r["effort"]?.string; n.project = r["project"]?.string
        n.started = r["started"]?.double; n.last = r["last_seen"]?.double; n.ended = r["ended"]?.double
        if r["tool"]?.string != nil {
            let said = try db.run("SELECT count(*) turns,coalesce(sum(author='owner'),0) mine,coalesce(sum(author NOT IN ('owner','agent')),0) unsure FROM history_messages WHERE run=? AND kind='prompt'", [.text(id)]).first
            if let turns = said?["turns"]?.int, turns > 0 { n.turns = Int(turns); n.prompts = said?["unsure"]?.int == 0 ? said?["mine"]?.int.map(Int.init) : nil }
        }
        if let t = r["tally"]?.string.flatMap({ try? Wire.decoder().decode(RunTally.Outcome.self, from: Data($0.utf8)) }) { n.stop = t.stop; n.stopAt = t.stopAt; n.tools = t.tools }
        // A session that said which account it uses proves it. Otherwise it is the account its folder was signed in to.
        if let said = r["said"]?.string { n.proof = try db.run("SELECT 1 x FROM usage_request q JOIN usage_name a ON a.id=q.account WHERE q.run=? AND a.text=? LIMIT 1", [.int(run), .text(said)]).isEmpty ? .folder : .session }
        if p == .claude || p == .codex, counted {
            var about = About(); let told = try about.told(chat, p.rawValue, db)
            if !told.lines.isEmpty || !told.records.isEmpty || told.creator != nil {
                let signed = try p == .codex && !db.run("SELECT 1 FROM sqlite_master WHERE name='usage_signin'").isEmpty
                let folder = signed ? "EXISTS(SELECT 1 FROM usage_signin s WHERE s.folder<>'\(UsageRoot.coworkFolder)' AND s.folder=f.text AND s.since<=q.at AND (s.until IS NULL OR s.until>=q.at))" : "0"
                var line = false, record = false, org = false, other = false
                // Requests of the same accounts with nothing said in between give the same answer, so one of them is looked at.
                for row in try db.run("""
                    SELECT min(q.at) at,a.text account,m.text mine,\(folder) signed,
                      (SELECT max(at) FROM usage_session WHERE session=? AND at<=q.at+5) hook
                    FROM usage_request q JOIN usage_name a ON a.id=q.account
                    LEFT JOIN usage_copy c ON c.key=q.key AND c.mac=? AND c.rev>0
                    LEFT JOIN usage_name f ON f.id=c.folder LEFT JOIN usage_name m ON m.id=c.account
                    WHERE q.run=? AND (q.account<>0 OR c.account<>0)
                    GROUP BY q.account,c.account,signed,hook,(SELECT max(at) FROM usage_told WHERE chat=? AND at<=q.at)
                    """, [.text(chat), .int(me), .int(run), .text(chat)]) {
                    guard let at = row["at"]?.double else { continue }
                    // Proof still concerns the settled account. The source describes only this Mac's own evidence.
                    let creator = row["mine"]?.string != nil && row["signed"]?.int == 0 ? told.creator : nil
                    if let account = row["account"]?.string, !account.isEmpty,
                       (told.line(at) ?? told.record(at)) == account || creator == account { n.proof = .session }
                    guard let mine = row["mine"]?.string, !mine.isEmpty else { continue }
                    let hook = row["hook"]?.double
                    if told.line(at, hook: hook) == mine { line = true }
                    else if hook != nil { other = true }
                    else if told.record(at) == mine {
                        record = true
                        if told.lines.contains(where: { $0.at <= at && $0.who.isEmpty && $0.org == told.records.first?.org }) { org = true }
                    } else if creator == mine { line = true }
                    else { other = true }
                }
                if !other {
                    if record { n.accountFrom = line ? "mixed" : org ? "app-record+org" : "app-record" }
                    else if line { n.accountFrom = "chat" }
                }
            }
        }
        // Kept until there is a new reading: limits and the Mac's state are filled in by whoever has them.
        if let old = try note(db.run("SELECT body FROM run_note WHERE run=? AND mac=?", [.int(run), .int(me)]).first) { n.limits = old.limits; n.load = old.load }
        if words.savesChats ?? false { n.saved = try !db.run("SELECT 1 x FROM history_runs h JOIN copies_seen s ON s.path=h.path JOIN copies_version v ON v.id=s.version WHERE h.id=? AND \(Self.sound) LIMIT 1", [.text(id)]).isEmpty }
        try RunLinks.fill(&n, run, me: me, db)
        // One word only. A report's own words stay on this Mac.
        n.claim = r["outcome"]?.string.flatMap { $0.count <= 24 && !$0.contains(" ") ? $0 : nil }
        return n
    }
    /// A copy whose words were all read back from the drive.
    private static let sound = "v.waiting=0 AND v.damaged=0 AND v.checked IS NOT NULL"
    /// Whether chats are saved at all, and the runs whose checked copy was made since they were last joined.
    func noteCopies(me: String) async throws {
        try await change { [words] db in
            guard try db.run("SELECT count(*) n FROM sqlite_master WHERE name IN ('copies_version','copies_seen')").first?["n"]?.int == 2 else { return }
            words.savesChats = try !db.run("SELECT 1 x FROM copies_version LIMIT 1").isEmpty; guard words.savesChats == true else { return }
            try db.run("INSERT INTO run_dirty SELECT DISTINCT t.run,1 FROM copies_version v JOIN copies_seen s ON s.version=v.id JOIN history_runs h ON h.path=s.path JOIN usage_name n ON n.text=h.id JOIN run_note t ON t.run=n.id AND t.mac=(SELECT id FROM usage_name WHERE text=?) WHERE \(Self.sound) AND json_extract(t.body,'$.saved') IS NOT 1 ON CONFLICT(run) DO UPDATE SET n=n+1", [.text(me)])
        }
    }
    /// Runs whose last reading of the limits comes only after they ended.
    func dueRuns(_ now: Double) async throws {
        try await db.transaction { db in
            try db.run("INSERT INTO run_dirty SELECT run,1 FROM run_later WHERE due<=? ON CONFLICT(run) DO UPDATE SET n=n+1", [.real(now)]); try db.run("DELETE FROM run_later WHERE due<=?", [.real(now)])
        }
    }
    func later(_ run: Int64, _ due: Double, _ db: isolated Database) throws { try db.run("INSERT OR REPLACE INTO run_later VALUES(?,?)", [.int(run), .real(due)]) }
    /// Saves what this Mac says, if it changed, and joins the run again. `n`: how often it had changed when it was read, so a change since then is not missed.
    func join(_ batch: [Pending], me: String, now: Double, generation: String? = nil) async throws {
        try await change { db in
            guard try db.get("records.change") == generation else { throw CancellationError() }
            let mac = try words.id(me, db)
            for item in batch {
                let run = item.run
                guard let n = try db.run("SELECT n FROM run_dirty WHERE run=?", [.int(run)]).first?["n"]?.int else { continue }
                if let due = item.later { try later(run, due, db) }
                // Every change of a request raises that number.
                try join(run, n == item.seen ? item.sums : sums(run, me: mac, db), seen: item.seen, note: item.note, asked: item.asked, me: mac, db)
                try noteStops(run, mac: mac, now: now, db)
            }
        }
    }
    private func join(_ run: Int64, _ sums: Sums, seen n: Int64, note mine: RunNote?, asked: Set<Double>, me: Int64, _ db: isolated Database) throws {
        let requests = sums.groups; var saved: RunNote?
        func num(_ r: [String: Database.Value], _ k: String) -> Int64 { r[k]?.int ?? 0 }
        let known = Set(requests.map { num($0, "mac") }).subtracting([0])
        // The rest of a chat that only one Mac can have run is part of that chat, not another one.
        func whose(_ r: [String: Database.Value]) -> Int64 { let m = num(r, "mac"); return m == 0 && known.count == 1 ? known.first! : m }
        if let mine = mine?.plain {
            for r in mine.routes ?? [] where asked.contains(r.at) {
                try db.run("UPDATE run_route_local SET asked=1 WHERE run=? AND at=? AND EXISTS (SELECT 1 FROM run_route WHERE run=?1 AND at=?2 AND app=?3)", [.int(run), .real(r.at), .optional(r.app)])
                guard r.appVersion != nil else { continue }
                try db.run("UPDATE run_route SET app_version=? WHERE run=? AND at=? AND app=? AND app_version IS NULL", [.optional(r.appVersion), .int(run), .real(r.at), .optional(r.app)])
            }
            let body = String(decoding: try Wire.encoder().encode(mine), as: UTF8.self), old = try db.run("SELECT rev,body FROM run_note WHERE run=? AND mac=?", [.int(run), .int(me)]).first
            // Only told to the others when it can be this Mac's: a copy of a chat from another Mac is not.
            let tell = requests.isEmpty ? mine.ran > 0 : requests.contains { num($0, "mac") == me || num($0, "mac") == 0 && mine.ran > 0 }
            if old?["body"]?.string != body || tell && (old?["rev"]?.int ?? 0) == 0 {
                let rev = tell ? try max(db.get("records.rev.run_note").flatMap(Int64.init) ?? 0, db.run("SELECT max(rev) r FROM run_note WHERE rev>0").first?["r"]?.int ?? 0) + 1 : 0
                try db.run("INSERT OR REPLACE INTO run_note VALUES(?,?,?,?)", [.int(run), .int(me), .int(rev), .text(body)])
            }
            saved = mine
        }
        try join(run, sums, whose, own: saved.map { (me, $0) }, db)
        try db.run("DELETE FROM run_dirty WHERE run=? AND n=?", [.int(run), .int(n)])
    }
    /// `own`: what this Mac says of it, as it has just been written down.
    private func join(_ run: Int64, _ sums: Sums, _ whose: ([String: Database.Value]) -> Int64, own: (mac: Int64, note: RunNote)?, _ db: isolated Database) throws {
        var notes: [(mac: Int64, note: RunNote)] = own.map { [$0] } ?? []
        for r in try db.run("SELECT mac,body FROM run_note WHERE run=? AND mac IS NOT ?", [.int(run), own.map { .int($0.mac) } ?? .null]) { if let m = r["mac"]?.int, let n = note(r) { notes.append((m, n)) } }
        notes.sort { $0.mac < $1.mac }
        var groups = Dictionary(grouping: sums.groups, by: whose)
        if groups.isEmpty, !notes.isEmpty {
            // Nothing was counted in it. Whose it is, is told like a request: the only Mac its folder belongs to, or the only one that has it.
            let best = notes.map(\.note.ran).max() ?? 0, top = notes.filter { $0.note.ran == best }; groups[best > 0 && top.count == 1 ? top[0].mac : 0] = []
        }
        let id = try text(run, db) ?? ""
        for (mac, rows) in groups {
            let n = notes.first { $0.mac == mac } ?? notes.max { ($0.note.last ?? 0) < ($1.note.last ?? 0) }
            func most(_ k: String) -> Int64 { Dictionary(grouping: rows) { $0[k]?.int ?? 0 }.mapValues { $0.reduce(0) { $0 + ($1["requests"]?.int ?? 0) } }.filter { $0.key != 0 }.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? 0 }
            let times = [n?.note.started, rows.compactMap { $0["first"]?.double }.min()].compactMap { $0 }, ends = [n?.note.last, rows.compactMap { $0["last"]?.double }.max()].compactMap { $0 }
            guard let first = times.min() ?? ends.max(), let last = ends.max() ?? times.min() else { continue }
            var chat = sums.chat; if chat == 0 { chat = try words.id(n?.note.chat ?? id, db) }
            let provider = rows.first?["provider"]?.int ?? 0, project = most("project")
            // With one Mac all of it is that Mac's. A chat that several worked on is looked at once more for each.
            let active = rows.isEmpty ? nil : groups.count == 1 ? sums.active : try db.run("SELECT sum(iif(d<=600,d,0)) s FROM (SELECT at-lag(at) OVER (ORDER BY at) d FROM usage_request WHERE run=? AND \(try RunTables.visible("", db)) AND mac=?)", [.int(run), .int(mac)]).first?["s"]?.double ?? 0
            let answered = rows.compactMap { $0["last"]?.double }.max()
            let span = try db.run("SELECT app FROM run_route WHERE run=? AND at<=? ORDER BY at DESC LIMIT 1", [.int(run), .timestamp(answered)]).first
            let app = span == nil ? RunApp.name(n?.note.word, n?.note.provider) : span?["app"]?.string
            let values: [Database.Value] = [.int(run), .int(mac), .int(chat), .int(chat == run ? 0 : try words.id(n?.note.parent, db)), .int(provider != 0 ? provider : try words.id(n?.note.provider.rawValue, db)), .int(try words.id(app, db)),
                .int(project != 0 ? project : try words.id(n?.note.project, db)), .real(first), .real(last), rows.isEmpty ? .null : .int(rows.reduce(0) { $0 + ($1["requests"]?.int ?? 0) }), .timestamp(answered), .timestamp(active), .text((n?.note.stop ?? .unknown).rawValue), .null, n.map { .int($0.mac) } ?? .null]
            guard let fact = try db.run("""
                INSERT INTO run_fact(run,mac,chat,parent,provider,app,project,first,last,requests,answered,active,stop,verdict,note) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(run,mac) DO UPDATE SET
                chat=excluded.chat,parent=excluded.parent,provider=excluded.provider,app=excluded.app,project=excluded.project,first=excluded.first,last=excluded.last,requests=excluded.requests,answered=excluded.answered,active=excluded.active,stop=excluded.stop,verdict=excluded.verdict,note=excluded.note RETURNING id
                """, values).first?["id"] else { continue }
            // Only the quarters that are different are written: of a long chat that is the last one.
            func line(_ r: [String: Database.Value]) -> [Int64] { Self.partColumns.map { r[$0]?.int ?? 0 } }
            var old: [ArraySlice<Int64>: [Int64]] = [:]
            for r in try db.run("SELECT * FROM run_part WHERE fact=?", [fact]) { let l = line(r); old[l.prefix(7)] = l }
            for r in rows {
                let l = line(r); if let was = old.removeValue(forKey: l.prefix(7)) { if was == l { continue }; try drop(was, fact, db) }
                try db.run("INSERT INTO run_part VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", [fact] + l.map { .int($0) })
            }
            for was in old.values { try drop(was, fact, db) }
        }
        // A Mac that turned out not to have run it.
        for r in try db.run("SELECT id,mac FROM run_fact WHERE run=?", [.int(run)]) where groups[r["mac"]?.int ?? 0] == nil { try db.run("DELETE FROM run_part WHERE fact=?", [r["id"]!]); try db.run("DELETE FROM run_fact WHERE id=?", [r["id"]!]) }
    }
    /// The first seven name a line of `run_part`.
    private static let partColumns = ["q", "mac", "model", "account", "project", "fast", "band", "provider", "requests", "new_input", "cache_read", "write_5m", "write_1h", "output", "thinking"]
    private func drop(_ line: [Int64], _ fact: Database.Value, _ db: isolated Database) throws {
        try db.run("DELETE FROM run_part WHERE fact=? AND q=? AND mac=? AND model=? AND account=? AND project=? AND fast=? AND band=?", [fact] + line.prefix(7).map { .int($0) })
    }
}
