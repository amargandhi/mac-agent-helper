import Foundation
import HelperCore

/// Sessions, what may be undone, and what is paused for now. Rules and limits are in config.json.
struct AwakeStore: Sendable {
    let db: Database
    struct Part: Codable, Sendable, Equatable { var key: String, before: JSONValue?, after: JSONValue? }
    struct Change: Sendable { var shown: AwakeChange, who: String, parts: [Part] }
    struct Paused: Codable, Sendable, Equatable { var auto = false, rules: Set<String> = [], boot = "", hot = false, low = false
        init(auto: Bool = false, rules: Set<String> = [], boot: String = "", hot: Bool = false, low: Bool = false) { self.auto = auto; self.rules = rules; self.boot = boot; self.hot = hot; self.low = low }
        init(from d: Decoder) throws { let c = try d.container(keyedBy: CodingKeys.self); auto = try c.decodeIfPresent(Bool.self, forKey: .auto) ?? false; rules = try c.decodeIfPresent(Set<String>.self, forKey: .rules) ?? []; boot = try c.decodeIfPresent(String.self, forKey: .boot) ?? ""; hot = try c.decodeIfPresent(Bool.self, forKey: .hot) ?? false; low = try c.decodeIfPresent(Bool.self, forKey: .low) ?? false }
    }

    func prepare() async throws {
        try await db.run("CREATE TABLE IF NOT EXISTS power_sleep(id TEXT PRIMARY KEY, at REAL NOT NULL, item TEXT NOT NULL)")
        try await db.run("CREATE TABLE IF NOT EXISTS power_session(id TEXT PRIMARY KEY, started REAL NOT NULL, item TEXT NOT NULL)")
        try await db.run("CREATE TABLE IF NOT EXISTS power_change(id TEXT PRIMARY KEY, at REAL NOT NULL, by TEXT NOT NULL, who TEXT NOT NULL, person INTEGER NOT NULL, what TEXT NOT NULL, parts TEXT NOT NULL, undone INTEGER NOT NULL DEFAULT 0)")
        try await db.run("CREATE TABLE IF NOT EXISTS power_unread(id TEXT PRIMARY KEY, at REAL NOT NULL, item TEXT NOT NULL)")
    }
    private static func text<T: Encodable>(_ v: T) throws -> String { String(decoding: try exact.encode(v), as: UTF8.self) }
    // Times to a fraction of a second: the shared format rounds to whole ones, which would end a session early.
    private static let exact = JSONEncoder()
    /// One damaged row must not hide the others. It is set aside as it is, not thrown away, and counted.
    func sessions() async throws -> (good: [AwakeLogic.Item], unread: Int) {
        var good: [AwakeLogic.Item] = [], bad = 0
        for r in try await db.run("SELECT id,item FROM power_session ORDER BY started") {
            let id = r["id"]?.string ?? "", text = r["item"]?.string ?? ""
            if let i = try? JSONDecoder().decode(AwakeLogic.Item.self, from: Data(text.utf8)), i.id == id { good.append(i); continue }
            bad += 1; try await db.transaction { t in try t.run("INSERT OR REPLACE INTO power_unread VALUES(?,?,?)", [.text(id), .real(Date().timeIntervalSince1970), .text(text)]); try t.run("DELETE FROM power_session WHERE id=?", [.text(id)]) }
        }
        return (good, bad)
    }
    func save(_ i: AwakeLogic.Item) async throws { try await db.run("INSERT OR REPLACE INTO power_session VALUES(?,?,?)", [.text(i.id), .real(i.startedAt.timeIntervalSince1970), .text(try Self.text(i))]) }
    func delete(_ id: String) async throws { try await db.run("DELETE FROM power_session WHERE id=?", [.text(id)]) }

    func paused(boot: String) async throws -> Paused { guard let t = try await db.get("power.paused"), let p = try? JSONDecoder().decode(Paused.self, from: Data(t.utf8)), p.boot == boot else { return Paused(boot: boot) }; return p }
    func save(_ p: Paused) async throws { try await db.set("power.paused", try Self.text(p)) }

    private struct Automatic: Codable { var boot: String, work: [AwakeWork] }
    func automatic(boot: String) async throws -> [AwakeWork] {
        guard boot != "unknown", let text = try await db.get("power.automatic") else { return [] }
        let saved = try JSONDecoder().decode(Automatic.self, from: Data(text.utf8))
        return saved.boot == boot ? saved.work : []
    }
    func save(work: [AwakeWork], boot: String) async throws {
        try await db.set("power.automatic", try Self.text(Automatic(boot: boot, work: work)))
    }
    func sleeps() async throws -> [AwakeSlept] {
        try await db.run("SELECT item FROM power_sleep ORDER BY at DESC,rowid DESC LIMIT 10").map {
            try JSONDecoder().decode(AwakeSlept.self, from: Data(($0["item"]?.string ?? "").utf8))
        }
    }
    func save(_ s: AwakeSlept) async throws {
        let text = try Self.text(s)
        try await db.transaction { t in
            try t.run("INSERT OR REPLACE INTO power_sleep VALUES(?,?,?)", [.text(s.id), .real(s.at.timeIntervalSince1970), .text(text)])
            if s.until == nil { try t.run("DELETE FROM power_sleep WHERE id NOT IN (SELECT id FROM power_sleep ORDER BY at DESC,rowid DESC LIMIT 50)") }
        }
    }

    /// `undoing`: marks that change as undone in the same step, so there is never both a change and its undo, or neither.
    func add(_ c: Change, undoing: String? = nil) async throws {
        let parts = try Self.text(c.parts)
        try await db.transaction { db in
            if let undoing { guard try !db.run("UPDATE power_change SET undone=1 WHERE id=? AND undone=0 RETURNING id", [.text(undoing)]).isEmpty else { throw Failure(.failed, "That was already undone.") } }
            try db.run("INSERT INTO power_change(id,at,by,who,person,what,parts) VALUES(?,?,?,?,?,?,?)", [.text(c.shown.id), .real(c.shown.at.timeIntervalSince1970), .text(c.shown.by), .text(c.who), .int(c.shown.person ? 1 : 0), .text(c.shown.what), .text(parts)])
            try db.run("DELETE FROM power_change WHERE id NOT IN (SELECT id FROM power_change ORDER BY at DESC LIMIT 200)")
        }
    }
    func changes(limit: Int = 10) async throws -> [Change] { try await db.run("SELECT * FROM power_change ORDER BY at DESC, rowid DESC LIMIT ?", [.int(Int64(limit))]).compactMap { try? Self.change($0) } }      // one that cannot be read hides nothing else
    func change(_ id: String) async throws -> Change? { try await db.run("SELECT * FROM power_change WHERE id=?", [.text(id)]).first.map(Self.change) }
    private static func change(_ r: [String: Database.Value]) throws -> Change {
        Change(shown: AwakeChange(id: r["id"]?.string ?? "", at: Date(timeIntervalSince1970: r["at"]?.double ?? 0), by: r["by"]?.string ?? "", person: r["person"]?.int == 1, what: r["what"]?.string ?? "", undone: r["undone"]?.int == 1),
               who: r["who"]?.string ?? "", parts: try JSONDecoder().decode([Part].self, from: Data((r["parts"]?.string ?? "[]").utf8)))
    }
}
