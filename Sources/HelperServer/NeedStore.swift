import Foundation
import HelperCore

/// Requests raised on this Mac, and what agents reported. Every step that looks and then writes is one database step.
struct NeedStore: Sendable {
    let db: Database, mac: String, source: String
    static let maxOpenPerRun = 5

    /// Whose request it is. `isCertain`: a named run, or one living process. Without it two callers can look the same, so nothing is matched or cleared by the key.
    struct Asker: Sendable { var key: String, isCertain: Bool, isRun = false, by: String, via: String?, claimed: Bool }
    /// What would settle a request, kept only when it was seen not to be so at the time.
    struct Condition: Codable, Sendable, Equatable { enum Kind: String, Codable, Sendable { case drive, mac, account, move }
        var kind: Kind, id: String, place: String? = nil        // move: the place that was asked for. nil: the original
    }
    struct Row: Sendable { var item: NeedItem; var run: String; var isCertain: Bool; var condition: Condition? }
    struct New: Sendable { var text: String, asker: Asker, ref: String? = nil, condition: Condition? = nil, kind: String? = nil, to: String? = nil, cause: String? = nil, agentRun: String? = nil, agent: String? = nil, runID: String? = nil }
    enum Ended: Sendable, Equatable { case now(Date), before(Date?), changed, missing }
    enum Snoozed: Sendable, Equatable { case until(Date), cleared, changed, missing }

    func prepare() async throws {
        try await db.run("CREATE TABLE IF NOT EXISTS server_need(id TEXT PRIMARY KEY, text TEXT NOT NULL, by TEXT NOT NULL, run TEXT NOT NULL, ref TEXT, there INTEGER NOT NULL, created REAL NOT NULL, cleared REAL, snoozed REAL)")
        try await db.run("CREATE TABLE IF NOT EXISTS server_report(id TEXT PRIMARY KEY, at REAL NOT NULL, agent TEXT NOT NULL, run TEXT, kind TEXT NOT NULL, text TEXT NOT NULL, ref TEXT)")
        try await db.run("CREATE TABLE IF NOT EXISTS server_need_change(n INTEGER PRIMARY KEY, need TEXT NOT NULL, at REAL NOT NULL, what TEXT NOT NULL, text TEXT, until REAL, req TEXT)")
        try await db.run("CREATE INDEX IF NOT EXISTS server_need_change_i ON server_need_change(need, at)")
        // Rows from before these columns stay readable, stay in the menu, and are cleared by hand.
        let have = Set(try await db.run("PRAGMA table_info(server_need)").compactMap { $0["name"]?.string })
        for c in ["kind TEXT", "dest TEXT", "cause TEXT", "cond TEXT", "certain INTEGER", "via TEXT", "claimed INTEGER", "why TEXT", "session TEXT"] where !have.contains(String(c.prefix { $0 != " " })) { try await db.run("ALTER TABLE server_need ADD COLUMN \(c)") }
    }
    /// This installation's own name, made once.
    static func installation(_ db: Database) async throws -> String {
        try await db.atomically { d in if let s = try d.get("installation") { return s }; let s = UUID().uuidString.lowercased(); try d.set("installation", s); return s }
    }

    private func read(_ r: [String: Database.Value]) -> Row {
        func d(_ k: String) -> Date? { r[k]?.double.map { Date(timeIntervalSince1970: $0) } }
        var i = NeedItem(id: r["id"]?.string ?? "", mac: mac, text: r["text"]?.string ?? "", by: r["by"]?.string ?? "unknown", ref: r["ref"]?.string, createdAt: d("created") ?? .distantPast, clearedAt: d("cleared"), snoozedUntil: d("snoozed"))
        i.kind = r["kind"]?.string; i.source = source; i.to = r["dest"]?.string; i.cause = r["cause"]?.string; i.agentRun = r["session"]?.string
        return Row(item: i, run: r["run"]?.string ?? "", isCertain: r["certain"]?.int == 1, condition: r["cond"]?.string.flatMap { try? Wire.decoder().decode(Condition.self, from: Data($0.utf8)) })
    }
    func open() async throws -> [Row] { try await db.run("SELECT * FROM server_need WHERE cleared IS NULL ORDER BY created, id").map(read) }
    func get(_ id: String) async throws -> Row? { try await db.run("SELECT * FROM server_need WHERE id=?", [.text(id)]).first.map(read) }

    private static func text(_ s: String?) -> Database.Value { s.map { .text($0) } ?? .null }
    private static func note(_ d: isolated Database, _ id: String, _ what: String, at: Date, text: String? = nil, until: Date? = nil, req: String? = nil) throws {
        try d.run("INSERT INTO server_need_change(need,at,what,text,until,req) VALUES(?,?,?,?,?,?)", [.text(id), .real(at.timeIntervalSince1970), .text(what), Self.text(text), until.map { .real($0.timeIntervalSince1970) } ?? .null, Self.text(req)])
    }
    private static func log(_ d: isolated Database, agent: String, run: String?, kind: String, text: String, ref: String?, at: Date) throws {
        try d.run("INSERT INTO server_report VALUES(?,?,?,?,?,?,?)", [.text(UUID().uuidString), .real(at.timeIntervalSince1970), .text(agent), Self.text(run), .text(kind), .text(text), Self.text(ref)])
    }

    /// The same run asking about the same thing updates its one item, and keeps its time, its snooze and where it notifies.
    /// Looking, the limit of five, the write and the report happen together or not at all.
    func raise(_ n: New, limit: Int? = maxOpenPerRun, now: Date = Date()) async throws -> (item: NeedItem, isNew: Bool) {
        let id = "n_" + UUID().uuidString.lowercased(), cond = try n.condition.map { String(decoding: try Wire.encoder().encode($0), as: UTF8.self) }
        let isNew = try await db.atomically { d -> (String, Bool) in
            let mine = try d.run("SELECT id,text,ref FROM server_need WHERE run=? AND cleared IS NULL ORDER BY created", [.text(n.asker.key)])
            if let a = n.agent { try Self.log(d, agent: a, run: n.runID, kind: "needs-owner", text: n.text, ref: n.ref, at: now) }
            if n.asker.isCertain, let old = mine.first(where: { n.ref != nil ? $0["ref"]?.string == n.ref : ($0["ref"]?.string == nil && $0["text"]?.string == n.text) }), let same = old["id"]?.string {
                try d.run("UPDATE server_need SET text=? WHERE id=?", [.text(n.text), .text(same)])
                if n.condition?.kind == .move || old["text"]?.string != n.text { try d.run("UPDATE server_need SET cond=? WHERE id=?", [Self.text(cond), .text(same)]) }     // another question waits for its own thing, and a move can be asked for a different place
                try Self.note(d, same, "edit", at: now, text: n.text); return (same, false)
            }
            if let limit, mine.count >= limit { throw Failure(.limit, "\(limit) pending items for this run. Nothing was added.", fix: "MacAgentHelper show needs") }
            try d.run("INSERT INTO server_need(id,text,by,run,ref,there,created,kind,dest,cause,cond,certain,via,claimed,session) VALUES(?,?,?,?,?,0,?,?,?,?,?,?,?,?,?)", [.text(id), .text(n.text), .text(n.asker.by), .text(n.asker.key), Self.text(n.ref), .real(now.timeIntervalSince1970), Self.text(n.kind), Self.text(n.to), Self.text(n.cause), Self.text(cond), .int(n.asker.isCertain ? 1 : 0), Self.text(n.asker.via), .int(n.asker.claimed ? 1 : 0), Self.text(n.agentRun)])
            try Self.note(d, id, "create", at: now, text: n.text); return (id, true)
        }
        guard let row = try await get(isNew.0) else { throw Failure(.failed, "The item could not be read back.", retry: "look_up_first") }
        return (row.item, isNew.1)
    }
    /// Saves what a run said of itself. Only `done` clears anything: every request of a named run, or the one thing a single living process names.
    /// Two jobs in one app share its process, so without a run id nothing else of theirs is touched.
    func finish(agent: String, run: String?, kind: String, text: String, ref: String?, asker: Asker, about: String? = nil, now: Date = Date()) async throws -> (cleared: [String], left: Int) {
        try await db.atomically { d in
            try Self.log(d, agent: agent, run: run, kind: kind, text: text, ref: ref, at: now)
            guard kind == "done" else { return ([], 0) }
            var ids: [String] = []
            if asker.isCertain, asker.isRun || about != nil { ids = try d.run("UPDATE server_need SET cleared=?, why='done' WHERE run=? AND certain=1 AND cleared IS NULL\(asker.isRun ? "" : " AND ref=?") RETURNING id", [.real(now.timeIntervalSince1970), .text(asker.key)] + (asker.isRun ? [] : [Self.text(about)])).compactMap { $0["id"]?.string } }
            for id in ids { try Self.note(d, id, "clear", at: now, text: "done") }
            return (ids, Int(try d.run("SELECT COUNT(*) AS n FROM server_need WHERE run=? AND cleared IS NULL", [.text(asker.key)]).first?["n"]?.int ?? 0))
        }
    }
    /// `why`: owner, met (what it waited for came true) or done. `reading`: the words that were looked at. Others that came since under the same id are not cleared with them.
    @discardableResult func clear(_ id: String, why: String, reading: String? = nil, req: String? = nil, now: Date = Date()) async throws -> Ended {
        try await db.atomically { d in
            if try !d.run("UPDATE server_need SET cleared=?, why=? WHERE id=? AND cleared IS NULL AND text=COALESCE(?,text) RETURNING id", [.real(now.timeIntervalSince1970), .text(why), .text(id), reading.map { .text($0) } ?? .null]).isEmpty { try Self.note(d, id, "clear", at: now, text: why, req: req); return .now(now) }
            guard let r = try d.run("SELECT cleared FROM server_need WHERE id=?", [.text(id)]).first else { return .missing }
            return r["cleared"]?.double.map { .before(Date(timeIntervalSince1970: $0)) } ?? .changed
        }
    }
    /// The deadline is kept in whole seconds, as it travels, so every Mac means the same moment by it.
    func snooze(_ id: String, until: Date, reading: String? = nil, req: String? = nil, now: Date = Date()) async throws -> Snoozed {
        let t = Date(timeIntervalSince1970: until.timeIntervalSince1970.rounded())
        return try await db.atomically { d in
            if try !d.run("UPDATE server_need SET snoozed=? WHERE id=? AND cleared IS NULL AND text=COALESCE(?,text) RETURNING id", [.real(t.timeIntervalSince1970), .text(id), reading.map { .text($0) } ?? .null]).isEmpty { try Self.note(d, id, "snooze", at: now, until: t, req: req); return .until(t) }
            guard let r = try d.run("SELECT cleared FROM server_need WHERE id=?", [.text(id)]).first else { return .missing }
            return r["cleared"]?.double == nil ? .changed : .cleared
        }
    }
    enum Undone: Sendable, Equatable { case back(String), changed, missing }
    /// Takes back one clear or snooze, named by the request that made it, while nothing has settled or snoozed the item since.
    func undo(_ req: String, now: Date = Date()) async throws -> Undone {
        try await db.atomically { d in
            guard let c = try d.run("SELECT n,need,what FROM server_need_change WHERE req=?", [.text(req)]).first, let n = c["n"]?.int, let id = c["need"]?.string else { return .missing }
            guard try d.run("SELECT n FROM server_need_change WHERE need=? AND n>? AND what<>'edit'", [.text(id), .int(n)]).isEmpty else { return .changed }
            let before = try d.run("SELECT until FROM server_need_change WHERE need=? AND n<? AND what='snooze' ORDER BY n DESC LIMIT 1", [.text(id), .int(n)]).first?["until"]?.double
            try d.run("UPDATE server_need SET cleared=NULL, why=NULL, snoozed=? WHERE id=?", [before.map { .real($0) } ?? .null, .text(id)])
            try Self.note(d, id, "snooze", at: now, until: before.map { Date(timeIntervalSince1970: $0) }); return .back(id)
        }
    }
    /// The requests as they stood then, with the words they had then. Words from before changes were kept are not invented.
    func asItWas(_ at: Date) async throws -> [NeedItem] {
        let t = Database.Value.real(at.timeIntervalSince1970)
        let rows = try await db.run("SELECT * FROM server_need WHERE created<=? AND (cleared IS NULL OR cleared>?) ORDER BY created, id", [t, t]).map(read)
        var out: [NeedItem] = []
        for r in rows {
            var i = r.item; let past = try await db.run("SELECT what,text,until FROM server_need_change WHERE need=? AND at<=? ORDER BY n", [.text(i.id), t])
            i.text = past.last { ["create", "edit"].contains($0["what"]?.string) }?["text"]?.string ?? "Not recorded"
            i.snoozedUntil = past.last { $0["what"]?.string == "snooze" }?["until"]?.double.map { Date(timeIntervalSince1970: $0) }; i.clearedAt = nil; out.append(i)
        }
        return out
    }

    // MARK: What the app keeps about its notification
    private static let ledgerKey = "notices"
    static func ledger(_ d: isolated Database) throws -> NoticeLedger { try d.get(ledgerKey).map { try Wire.decoder().decode(NoticeLedger.self, from: Data($0.utf8)) } ?? NoticeLedger() }
    static func keep(_ l: NoticeLedger, _ d: isolated Database) throws { try d.set(ledgerKey, String(decoding: try Wire.encoder().encode(l), as: UTF8.self)) }
}
