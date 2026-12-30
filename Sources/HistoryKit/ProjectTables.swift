import Foundation
import HelperCore

/// Where chats are shown. The counts keep the folder each request ran in; a choice is kept beside them, so nothing that was counted ever changes
/// and every choice can be taken back.
enum ProjectTables {
    static let schema = [
        // The hours once more, by chat: a project is a set of chats, and one chat can change its place at any time.
        """
        CREATE TABLE IF NOT EXISTS usage_work(hour INTEGER NOT NULL, chat INTEGER NOT NULL, provider INTEGER NOT NULL, model INTEGER NOT NULL, project INTEGER NOT NULL, account INTEGER NOT NULL, mac INTEGER NOT NULL,
          fast INTEGER NOT NULL, band INTEGER NOT NULL, requests INTEGER NOT NULL, secs REAL NOT NULL, new_input INTEGER NOT NULL,cache_read INTEGER NOT NULL,write_5m INTEGER NOT NULL,write_1h INTEGER NOT NULL,output INTEGER NOT NULL,thinking INTEGER NOT NULL,
          PRIMARY KEY(hour,chat,provider,model,project,account,mac,fast,band)) WITHOUT ROWID
        """,
        "CREATE INDEX IF NOT EXISTS usage_work_chat ON usage_work(chat,project)",
        // `rev` numbers what changed here in order, so another Mac can ask for what is new.
        "CREATE TABLE IF NOT EXISTS project_entry(k TEXT PRIMARY KEY, v TEXT, at REAL NOT NULL, person INTEGER NOT NULL, who TEXT NOT NULL, why TEXT, act TEXT NOT NULL, rev INTEGER NOT NULL) WITHOUT ROWID",
        "CREATE INDEX IF NOT EXISTS project_entry_rev ON project_entry(rev)",
        // c: the chat, w: the folder's name as it was counted, p: where it is shown, how: PlacedBy, k: the choice that says so.
        "CREATE TABLE IF NOT EXISTS project_place(c INTEGER NOT NULL, w INTEGER NOT NULL, p INTEGER NOT NULL, how INTEGER NOT NULL, k TEXT NOT NULL, PRIMARY KEY(c,w)) WITHOUT ROWID",
        // Which chats of each Mac a folder or a title rule fits. Only that Mac knows their folders and titles.
        "CREATE TABLE IF NOT EXISTS project_fit(mac TEXT NOT NULL, k TEXT NOT NULL, chat TEXT NOT NULL, PRIMARY KEY(mac,k,chat)) WITHOUT ROWID",
        "CREATE TABLE IF NOT EXISTS project_where(path TEXT PRIMARY KEY, modified REAL NOT NULL, chat TEXT, cwd TEXT) WITHOUT ROWID",
        "CREATE TABLE IF NOT EXISTS project_act(n INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, at REAL NOT NULL, person INTEGER NOT NULL, who TEXT NOT NULL, why TEXT, action TEXT NOT NULL, what TEXT NOT NULL, before TEXT NOT NULL, undone INTEGER NOT NULL DEFAULT 0)",
        "CREATE TABLE IF NOT EXISTS project_peer(mac TEXT PRIMARY KEY, book TEXT NOT NULL, after INTEGER NOT NULL, told TEXT NOT NULL)",
    ]
    static func prepare(_ db: isolated Database) throws { for s in schema { try db.run(s) } }

    /// Where a request is shown. Written so that it can stand in any query with the columns `chat` and `project`.
    static let place = "coalesce((SELECT p FROM project_place WHERE c=chat AND w=project),project)"
    /// A longer gap between two requests of a chat is not work. The same as for a run.
    static let gap = 600

    /// Adds up these hours by chat. `hours`: SQL that gives a column `hour`.
    static func fill(_ hours: String, _ db: isolated Database) throws {
        // The first gap of the next hour can change too. Find it before deleting its rows.
        let following = try db.run("""
            SELECT d.hour+3600 hour FROM \(hours) d
            WHERE EXISTS (SELECT 1 FROM usage_work w WHERE w.hour=d.hour+3600) AND d.hour+3600 NOT IN \(hours)
            """).compactMap { $0["hour"]?.int }
        let hours = following.isEmpty ? hours : "(SELECT hour FROM \(hours) UNION ALL VALUES \(following.map { "(\($0))" }.joined(separator: ",")))"
        try db.run("DELETE FROM usage_work WHERE hour IN \(hours)")
        try db.run("""
            INSERT INTO usage_work SELECT hour,chat,provider,model,project,account,mac,fast,band,count(*),sum(iif(gap<=\(gap),gap,0.0)),\(UsageStore.sums) FROM (
              SELECT hour,r.*,coalesce(at-coalesce(was,(SELECT max(q.at) FROM usage_request q WHERE q.chat=r.chat AND q.at<hour AND q.at>=hour-\(gap))),0.0) gap FROM (
                SELECT d.hour hour,x.*,lag(x.at) OVER (PARTITION BY d.hour,x.chat ORDER BY x.at,x.key) was FROM \(hours) d CROSS JOIN usage_request x ON x.at>=d.hour AND x.at<d.hour+3600) r)
            GROUP BY hour,chat,provider,model,project,account,mac,fast,band
            """)
    }
    /// The same after a count, with the project of what is new in these hours. The rest stays where it is: a choice, a rule or a fit that changes is settled where that happens.
    static func fill(_ hours: String, _ words: UsageStore.Words, _ db: isolated Database) throws {
        guard try words.placed == age(db), try !db.run("SELECT 1 x FROM project_entry LIMIT 1").isEmpty else { try fill(hours, db); return }
        func here(_ db: isolated Database) throws -> Set<Pair> { Set(try db.run("SELECT DISTINCT chat,project FROM usage_work WHERE hour IN \(hours)").compactMap { r in r["chat"]?.int.flatMap { c in r["project"]?.int.map { Pair(c: c, w: $0) } } }) }
        let before = try here(db); try fill(hours, db); let after = try here(db)
        for at in before.subtracting(after) where try db.run("SELECT 1 x FROM usage_work WHERE chat=? AND project=? LIMIT 1", [.int(at.c), .int(at.w)]).isEmpty {
            try db.run("DELETE FROM project_place WHERE c=? AND w=?", [.int(at.c), .int(at.w)])
        }
        // One that was in these hours, or is in any other, has its place already.
        let new = try after.subtracting(before).filter { at in try db.run("SELECT 1 x FROM usage_work WHERE chat=? AND project=? AND hour NOT IN \(hours) LIMIT 1", [.int(at.c), .int(at.w)]).isEmpty }
        if !new.isEmpty { try place(new, words, db) }
    }
    /// Changes when records were cleared or brought back. Chats can then have come or gone without a count.
    static func age(_ db: isolated Database) throws -> String { try db.get("records.change") ?? "" }
    static func isReady(_ db: isolated Database) throws -> Bool { try db.get("usage_work") == "done" }
    /// What was counted before this table was there, a few hundred hours at a time, newest first. True while there is more.
    static func catchUp(_ db: isolated Database) throws -> Bool {
        let at = try db.get("usage_work"); if at == "done" { return false }
        let hours = try db.run("SELECT DISTINCT hour FROM usage_hour WHERE hour<? ORDER BY hour DESC LIMIT 200", [.int(at.flatMap(Int64.init) ?? .max)]).compactMap { $0["hour"]?.int }
        guard let last = hours.last else { try db.set("usage_work", "done"); return false }
        try fill("(SELECT column1 hour FROM (VALUES \(hours.map { "(\($0))" }.joined(separator: ","))))", db); try db.set("usage_work", "\(last)"); return true
    }

    // MARK: The choices
    static func entry(_ r: [String: Database.Value]) -> OrganiseEntry? {
        guard let k = r["k"]?.string, let at = r["at"]?.double, let who = r["who"]?.string, let act = r["act"]?.string else { return nil }
        return OrganiseEntry(key: k, value: r["v"]?.string, at: at, person: r["person"]?.int == 1, who: who, why: r["why"]?.string, act: act)
    }
    static func entries(_ db: isolated Database) throws -> [String: OrganiseEntry] { Dictionary(try db.run("SELECT * FROM project_entry").compactMap(entry).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a }) }
    static func save(_ e: OrganiseEntry, _ db: isolated Database) throws {
        try db.run("INSERT OR REPLACE INTO project_entry VALUES(?,?,?,?,?,?,?,(SELECT coalesce(max(rev),0)+1 FROM project_entry))", [.text(e.key), .optional(e.value), .real(e.at), .int(e.person ? 1 : 0), .text(e.who), .optional(e.why), .text(e.act)])
    }
    static func fits(_ db: isolated Database) throws -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        for r in try db.run("SELECT k,chat FROM project_fit") { if let k = r["k"]?.string, let c = r["chat"]?.string { out[k, default: []].insert(c) } }; return out
    }

    /// Works out where every chat is shown and saves what is different. True when something was.
    @discardableResult static func settle(_ words: UsageStore.Words, _ db: isolated Database) throws -> Bool {
        words.placed = try age(db)
        let all = try entries(db); if all.isEmpty { return false }
        let known = try fits(db), found = try pairs(db), new = try Placer(all, fits: known).places(found, db)
        var old: [Pair: (p: Int64, how: Int64, k: String)] = [:]
        for r in try db.run("SELECT * FROM project_place") { if let c = r["c"]?.int, let w = r["w"]?.int, let p = r["p"]?.int { old[Pair(c: c, w: w)] = (p, r["how"]?.int ?? 0, r["k"]?.string ?? "") } }
        var changed = false
        for (at, x) in new {
            let p = try x.project.map { try words.id("project/" + $0, db) } ?? at.w, was = old.removeValue(forKey: at)
            if let was, was.p == p, was.how == x.how, was.k == x.key { continue }
            try db.run("INSERT OR REPLACE INTO project_place VALUES(?,?,?,?,?)", [.int(at.c), .int(at.w), .int(p), .int(x.how), .text(x.key)]); changed = true
        }
        for at in old.keys { try db.run("DELETE FROM project_place WHERE c=? AND w=?", [.int(at.c), .int(at.w)]); changed = true }
        return changed
    }
    /// Puts a few chats that have no place yet where the choices say.
    private static func place(_ new: Set<Pair>, _ words: UsageStore.Words, _ db: isolated Database) throws {
        func text(_ i: Int64, _ db: isolated Database) throws -> String { try db.run("SELECT text FROM usage_name WHERE id=?", [.int(i)]).first?["text"]?.string ?? "" }
        var chats: [Int64: String] = [:], fits: [String: Set<String>] = [:]
        for c in Set(new.map(\.c)) { chats[c] = try text(c, db) }
        let list = Database.Value.text(String(decoding: try JSONEncoder().encode(Array(chats.values)), as: UTF8.self))
        for r in try db.run("SELECT k,chat FROM project_fit WHERE chat IN (SELECT value FROM json_each(?))", [list]) { if let k = r["k"]?.string, let c = r["chat"]?.string { fits[k, default: []].insert(c) } }
        let placer = Placer(try entries(db), fits: fits)
        for at in new {
            guard let x = placer.place(chat: chats[at.c] ?? "", folder: try text(at.w, db)) else { try db.run("DELETE FROM project_place WHERE c=? AND w=?", [.int(at.c), .int(at.w)]); continue }
            let p = try x.project.map { try words.id("project/" + $0, db) } ?? at.w
            try db.run("INSERT OR REPLACE INTO project_place VALUES(?,?,?,?,?)", [.int(at.c), .int(at.w), .int(p), .int(x.how), .text(x.key)])
        }
    }
    struct Pair: Hashable, Sendable { var c: Int64, w: Int64 }
    /// Every chat with each folder it ran in, and the tokens used there.
    static func pairs(_ db: isolated Database) throws -> [Pair: (tokens: Int64, last: Double)] {
        var out: [Pair: (tokens: Int64, last: Double)] = [:]
        // The hours that are not added up yet are read from the requests themselves.
        let table = try isReady(db) ? "SELECT chat,project,sum(new_input+cache_read+write_5m+write_1h+output) t,max(hour) last FROM usage_work WHERE hour NOT IN (SELECT hour FROM usage_dirty) GROUP BY 1,2 UNION ALL SELECT x.chat,x.project,sum(x.new_input+x.cache_read+x.write_5m+x.write_1h+x.output),max(x.at) FROM usage_dirty d CROSS JOIN usage_request x ON x.at>=d.hour AND x.at<d.hour+3600 GROUP BY 1,2" : "SELECT chat,project,sum(new_input+cache_read+write_5m+write_1h+output) t,max(at) last FROM usage_request GROUP BY 1,2"
        for r in try db.run(table) { if let c = r["chat"]?.int, let w = r["project"]?.int { let k = Pair(c: c, w: w), was = out[k]; out[k] = ((was?.tokens ?? 0) + (r["t"]?.int ?? 0), max(was?.last ?? 0, r["last"]?.double ?? 0)) } }
        return out
    }
}

/// The rules of who wins, in one place: a person's word, then an agent's, then a rule, then the folder the chat ran in.
/// Of two words of the same person the one about the chat wins, and of two folders the one that lies deeper.
struct Placer {
    struct Place: Sendable, Equatable { let project: String?; let how: Int64; let key: String }      // project nil: its own folder, because somebody said so
    struct RuleValue: Codable { var kind: ProjectRule.Kind, text: String, project: String, n: Double }
    let specs: [String: ProjectSpec], chosen: [String: OrganiseEntry]
    private var chats: [Bool: [String: String]] = [:], names: [Bool: [String: (id: String, key: String)]] = [:], paths: [Bool: [(path: String, id: String, key: String)]] = [:]
    private var rules: [(id: String, rule: RuleValue)] = [], fits: [String: Set<String>]

    init(_ all: [String: OrganiseEntry], fits: [String: Set<String>]) {
        chosen = all; self.fits = fits; var found: [String: ProjectSpec] = [:]
        for (k, e) in all { guard let v = e.value else { continue }
            if k.hasPrefix("project/") { found[String(k.dropFirst(8))] = Self.read(v) }
            else if let c = Self.part(k, "chat/") { chats[c.person, default: [:]][c.text] = v }
            else if let f = Self.part(k, "folder/") { if Self.isPath(f.text) { paths[f.person, default: []].append((f.text, v, k)) } else { names[f.person, default: [:]][Self.fold(f.text)] = (v, k) } }
            else if k.hasPrefix("rule/"), let r: RuleValue = Self.read(v) { rules.append((k, r)) }
        }
        specs = found; rules.sort { ($0.rule.n, $0.id) < ($1.rule.n, $1.id) }
        for p in [true, false] { paths[p]?.sort { ($0.path.count, $1.path) > ($1.path.count, $0.path) } }
    }
    static func read<T: Decodable>(_ s: String) -> T? { try? JSONDecoder().decode(T.self, from: Data(s.utf8)) }
    static func write<T: Encodable>(_ v: T) -> String { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return String(decoding: (try? e.encode(v)) ?? Data(), as: UTF8.self) }
    static func isPath(_ s: String) -> Bool { s.hasPrefix("/") || s.hasPrefix("~") }
    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil) }
    static func key(_ kind: String, _ text: String, person: Bool) -> String { "\(kind)/\(text)/\(person ? "p" : "a")" }
    static func part(_ k: String, _ kind: String) -> (text: String, person: Bool)? { guard k.hasPrefix(kind), k.hasSuffix("/p") || k.hasSuffix("/a"), k.count > kind.count + 2 else { return nil }; return (String(k.dropFirst(kind.count).dropLast(2)), k.hasSuffix("/p")) }
    /// Follows a project that was joined with another.
    func end(_ id: String) -> String? { var at = id; for _ in 0..<20 { guard let s = specs[at] else { return nil }; guard let to = s.into, specs[to] != nil else { return at }; at = to }; return nil }
    /// Keys whose chats only the Mac that has them can tell.
    static func needsFit(_ k: String, _ v: String?) -> Bool { if let f = part(k, "folder/") { return isPath(f.text) }; guard k.hasPrefix("rule/"), let v, let r: RuleValue = read(v) else { return false }; return r.kind == .title || r.kind == .folder && isPath(r.text) }

    func place(chat: String, folder: String) -> Place? {
        let name = Self.fold(folder)
        for (person, how) in [(true, Int64(0)), (false, 1)] {
            if let id = chats[person]?[chat] { let k = Self.key("chat", chat, person: person); if id.isEmpty { return Place(project: nil, how: how, key: k) }; if let p = end(id) { return Place(project: p, how: how, key: k) } }
            for x in paths[person] ?? [] where fits[x.key]?.contains(chat) == true { if x.id.isEmpty { return Place(project: nil, how: how, key: x.key) }; if let p = end(x.id) { return Place(project: p, how: how, key: x.key) } }
            if !folder.isEmpty, let x = names[person]?[name] { if x.id.isEmpty { return Place(project: nil, how: how, key: x.key) }; if let p = end(x.id) { return Place(project: p, how: how, key: x.key) } }
        }
        for (k, r) in rules {
            let isFit = switch r.kind { case .title: fits[k]?.contains(chat) == true; case .folder where Self.isPath(r.text): fits[k]?.contains(chat) == true; case .folder, .repo: !folder.isEmpty && Self.fold(r.text) == name }
            if isFit, let p = end(r.project) { return Place(project: p, how: 2, key: k) }
        }
        return nil
    }
    func places(_ pairs: [ProjectTables.Pair: (tokens: Int64, last: Double)], _ db: isolated Database) throws -> [ProjectTables.Pair: Place] {
        // Only chats somebody spoke of need their id as text; the rest is decided by the folder's name alone.
        var ids: [Int64: String] = [:], folders: [Int64: String] = [:], byName: [Int64: Place?] = [:]
        for c in Set(chats.values.flatMap(\.keys)).union(fits.values.joined()) { if let i = try db.run("SELECT id FROM usage_name WHERE text=?", [.text(c)]).first?["id"]?.int { ids[i] = c } }
        for r in try db.run("SELECT id,text FROM usage_name WHERE id IN (SELECT DISTINCT project FROM usage_hour UNION SELECT x.project FROM usage_dirty d CROSS JOIN usage_request x ON x.at>=d.hour AND x.at<d.hour+3600)") { if let i = r["id"]?.int { folders[i] = r["text"]?.string ?? "" } }
        var out: [ProjectTables.Pair: Place] = [:]
        for at in pairs.keys {
            let folder = folders[at.w] ?? ""
            if let c = ids[at.c] { if let p = place(chat: c, folder: folder) { out[at] = p }; continue }
            if byName[at.w] == nil { byName[at.w] = .some(place(chat: "", folder: folder)) }
            if let p = byName[at.w] ?? nil { out[at] = p }
        }
        return out
    }
}
