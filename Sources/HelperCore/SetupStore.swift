import Foundation

/// What the other files do not hold: choices with no machinery yet, who set each field, every change, and what agents may do.
/// All of it is in the helper's database, so a change and its history are saved together or not at all.
public struct SetupStore: Sendable {
    public struct Mark: Sendable, Equatable { public var by: SetBy, name: String, at: Date
        public init(by: SetBy, name: String, at: Date) { self.by = by; self.name = name; self.at = at } }
    let db: Database
    public init(_ db: Database) { self.db = db }

    /// `existing`: this Mac was in use before there were levels, so it starts with what agents could do then. A new Mac starts at `tasks`.
    public func prepare(existing: Bool) async throws {
        for s in ["CREATE TABLE IF NOT EXISTS setup_choice(field TEXT PRIMARY KEY, value TEXT NOT NULL)",
                  "CREATE TABLE IF NOT EXISTS setup_mark(field TEXT PRIMARY KEY, person INTEGER NOT NULL, name TEXT NOT NULL, at REAL NOT NULL)",
                  "CREATE TABLE IF NOT EXISTS setup_history(id TEXT PRIMARY KEY, at REAL NOT NULL, by TEXT NOT NULL, person INTEGER NOT NULL, run TEXT, what TEXT NOT NULL, fields TEXT NOT NULL, undoes TEXT, undo TEXT)",
                  "CREATE INDEX IF NOT EXISTS setup_history_i ON setup_history(at)"] { try await db.run(s) }
        let have = Set(try await db.run("PRAGMA table_info(setup_history)").compactMap { $0["name"]?.string }); for c in ["service", "service_id", "asked_by"] where !have.contains(c) { try await db.run("ALTER TABLE setup_history ADD COLUMN \(c) TEXT") }
        try await db.run("CREATE TABLE IF NOT EXISTS setup_pending(id TEXT PRIMARY KEY, body TEXT NOT NULL)")
        try await prepareAsks()
        if try await db.get(Self.start) == nil { try await db.set(Self.start, (existing ? AgentAccess.today : .tasks).rawValue) }
        // Noted once, before anything new can be chosen: whether this Mac saved chats, now or before, when the first list was shorter.
        if try await db.run("SELECT k FROM kv WHERE k IN (?,?)", [.text(HistoryPlan.firstKey), .text(HistoryPlan.levelKey)]).count < 2 {
            let was = try await db.run("SELECT fields FROM setup_history WHERE fields LIKE '%history.on%'").contains { Self.parts($0).contains { $0.field == "history.on" && $0.after?.bool == true } }, on = try await choices()["history.on"]?.bool == true
            if try await db.get(HistoryPlan.firstKey) == nil { try await db.set(HistoryPlan.firstKey, was || on ? "older" : "whole") }
            if try await db.get(HistoryPlan.levelKey) == nil { try await db.set(HistoryPlan.levelKey, was || on ? "light" : "core") }
        }
    }
    private static let start = "setup.start"

    // MARK: What agents may do
    /// Nobody has chosen: the level this Mac started at. A word this version does not know allows the least, never the most.
    public func access() async throws -> AgentAccess {
        guard let v = try await db.run("SELECT value FROM setup_choice WHERE field='access.level'").first?["value"]?.string else { return try await db.get(Self.start).flatMap(AgentAccess.init) ?? .read }
        return Self.read(v)?.string.flatMap(AgentAccess.init) ?? .read
    }

    // MARK: Choices
    private static func read(_ s: String) -> JSONValue? { try? Wire.decoder().decode(JSONValue.self, from: Data(s.utf8)) }
    static func words(_ v: JSONValue) throws -> String { String(decoding: try Wire.encoder().encode(v), as: UTF8.self) }
    public func choices() async throws -> [String: JSONValue] {
        HistoryPlan.levelled(HistoryPlan.filled(try await db.run("SELECT field,value FROM setup_choice").reduce(into: [:]) { o, r in if let k = r["field"]?.string, let v = r["value"]?.string.flatMap(Self.read) { o[k] = v } }, first: try await db.get(HistoryPlan.firstKey)), first: try await db.get(HistoryPlan.levelKey))
    }
    public func marks() async throws -> [String: Mark] {
        try await db.run("SELECT * FROM setup_mark").reduce(into: [:]) { o, r in if let k = r["field"]?.string { o[k] = Mark(by: r["person"]?.int == 1 ? .person : .agent, name: r["name"]?.string ?? "", at: Date(timeIntervalSince1970: r["at"]?.double ?? 0)) } }
    }

    // MARK: Changes
    /// Saves a change, who set each field, and the values kept here. `keep` names the fields whose value has no other home. A nil value removes the choice.
    /// `touched`: the fields it changed, when `fields` does not say. `ends`: what was written down before it began, no longer needed.
    /// The order of the rows is the order things happened. A clock can be put back.
    public func save(_ c: SetupChange, keep: Set<String>, touched: [String] = [], ends pending: String? = nil) async throws {
        let fields = String(decoding: try Wire.encoder().encode(c.fields), as: UTF8.self), at = c.at.timeIntervalSince1970
        func opt(_ s: String?) -> Database.Value { s.map { .text($0) } ?? .null }
        let kept = try c.fields.filter { keep.contains($0.field) }.map { ($0.field, try $0.after.map(Self.words)) }
        try await db.transaction { d in
            for (f, v) in kept { if let v { try d.run("INSERT OR REPLACE INTO setup_choice VALUES(?,?)", [.text(f), .text(v)]) } else { try d.run("DELETE FROM setup_choice WHERE field=?", [.text(f)]) } }
            // Undone, and there was no choice before it: then nobody has chosen, and nobody is named for it.
            let gone = c.undoes == nil ? [] : Set(kept.filter { $0.1 == nil }.map(\.0)); for f in gone { try d.run("DELETE FROM setup_mark WHERE field=?", [.text(f)]) }
            if let pending { try d.run("DELETE FROM setup_pending WHERE id=?", [.text(pending)]) }
            for f in Set(c.fields.map(\.field) + touched).subtracting(gone) { try d.run("INSERT OR REPLACE INTO setup_mark VALUES(?,?,?,?)", [.text(f), .int(c.person ? 1 : 0), .text(c.by), .real(at)]) }
            try d.run("INSERT INTO setup_history(id,at,by,person,run,what,fields,undoes,undo,service,service_id,asked_by) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)", [.text(c.id), .real(at), .text(c.by), .int(c.person ? 1 : 0), opt(c.run), .text(c.what), .text(fields), opt(c.undoes), opt(c.undo), opt(c.service), opt(c.serviceID), opt(c.askedBy)])
        }
    }
    /// Newest first.
    public func history(limit: Int = 50, agentsSince: Date? = nil) async throws -> [SetupChange] {
        let undone = try await undone()
        let rows = if let t = agentsSince { try await db.run("SELECT * FROM setup_history WHERE person=0 AND at>? ORDER BY rowid DESC LIMIT ?", [.real(t.timeIntervalSince1970), .int(Int64(limit))]) }
                   else { try await db.run("SELECT * FROM setup_history ORDER BY rowid DESC LIMIT ?", [.int(Int64(limit))]) }
        return rows.map { r in Self.change(r, undone) }
    }
    /// An undo can itself be undone, which brings the first change back.
    private func undone() async throws -> Set<String> {
        try await db.run("SELECT id,undoes FROM setup_history WHERE undoes IS NOT NULL ORDER BY rowid DESC").reduce(into: Set<String>()) { o, r in if let u = r["undoes"]?.string, let i = r["id"]?.string, !o.contains(i) { o.insert(u) } }
    }
    /// The change a service knows by its own id.
    public func change(of service: String, _ id: String) async throws -> String? { try await db.run("SELECT id FROM setup_history WHERE service=? AND service_id=? ORDER BY rowid DESC LIMIT 1", [.text(service), .text(id)]).first?["id"]?.string }
    public func change(_ id: String) async throws -> SetupChange? {
        let undone = try await undone()
        return try await db.run("SELECT * FROM setup_history WHERE id=?", [.text(id)]).first.map { Self.change($0, undone) }
    }
    private static func parts(_ r: [String: Database.Value]) -> [SetupChange.Part] { (r["fields"]?.string).flatMap { try? Wire.decoder().decode([SetupChange.Part].self, from: Data($0.utf8)) } ?? [] }
    private static func change(_ r: [String: Database.Value], _ undone: Set<String>) -> SetupChange {
        let id = r["id"]?.string ?? "", gone = undone.contains(id)
        let fields = parts(r)
        var c = SetupChange(id: id, at: Date(timeIntervalSince1970: r["at"]?.double ?? 0), by: r["by"]?.string ?? "", person: r["person"]?.int == 1, run: r["run"]?.string, what: r["what"]?.string ?? "", fields: fields, undoes: r["undoes"]?.string, undone: gone, undo: gone ? nil : r["undo"]?.string)
        c.service = r["service"]?.string; c.serviceID = r["service_id"]?.string; c.askedBy = r["asked_by"]?.string; return c
    }
}
/// For a kit that starts to act on a choice kept here.
public struct SetupChoices: Sendable {
    let store: SetupStore
    public init(_ db: Database) { store = SetupStore(db) }
    /// Nil: nobody has chosen, so use the default.
    public func value(_ field: String) async throws -> JSONValue? { try await store.choices()[field] }
}
