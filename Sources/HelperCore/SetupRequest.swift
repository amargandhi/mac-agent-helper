import Foundation

/// The exact choices an agent asks for when its level is too low. One yes from a person makes these changes and no others. Nobody's level changes.
public struct SetupRequest: Codable, Sendable, Identifiable, Equatable {
    /// `saving` lasts only while the yes is carried out.
    public enum State: String, Codable, Sendable { case waiting, saving, approved, declined, withdrawn, stopped, expired, replaced }
    public var id: String, by: String, run: String?, at: Date, until: Date
    public var fields: [SetupChange.Part]           // what each one is now, and what it would be
    public var same: [SetupChange.Part]? = nil      // what it asked for that is so already. The yes counts only while it still is
    public var each: Bool                           // each group stands alone when it is carried out
    public var state: State, endedAt: Date?, changes: [String]      // the changes that came of it
    /// The Mac whose app says a person chose this there. It is only that Mac's word, so it opens nothing: a person here still has to say yes. nil: an agent asked.
    public var from: String? = nil
    public init(by: String, run: String?, fields: [SetupChange.Part], same: [SetupChange.Part] = [], each: Bool, from: String? = nil, at: Date = Date()) {
        id = Self.newID(); self.by = by; self.run = run; self.at = at; self.from = from; until = at.addingTimeInterval(from == nil ? Self.lasts : Self.lastsFar); self.fields = fields; self.each = each; state = .waiting; changes = []; self.same = same.isEmpty ? nil : same
    }
    static func newID() -> String { "a_" + UUID().uuidString.prefix(8).lowercased() }
    public static let lasts: TimeInterval = 86400
    /// Another Mac may stay closed over a weekend, so what was chosen for it waits longer.
    public static let lastsFar: TimeInterval = 7 * 86400
    public var isOpen: Bool { state == .waiting || state == .saving }
    /// The same choices beside today's settings. It has a new id, so a yes to the old picture does not count for this one.
    public func again(_ f: [SetupChange.Part], same: [SetupChange.Part]) -> SetupRequest { var a = self; a.id = Self.newID(); a.fields = f; a.same = same.isEmpty ? nil : same; a.state = .waiting; return a }
}

extension SetupStore {
    func prepareAsks() async throws {
        try await db.run("CREATE TABLE IF NOT EXISTS setup_ask(id TEXT PRIMARY KEY, at REAL NOT NULL, who TEXT NOT NULL, state TEXT NOT NULL, body TEXT NOT NULL)")
        try await db.run("UPDATE setup_ask SET state='waiting' WHERE state='saving'")       // the helper stopped in the middle. What it had saved shows as already done
    }
    private static func ask(_ r: [String: Database.Value], _ now: Date) -> (ask: SetupRequest, who: String)? {
        guard var a = r["body"]?.string.flatMap({ try? Wire.decoder().decode(SetupRequest.self, from: Data($0.utf8)) }), let w = r["who"]?.string, let s = r["state"]?.string.flatMap(SetupRequest.State.init) else { return nil }
        a.state = s == .waiting && a.until <= now ? .expired : s; return (a, w)
    }
    /// The newest one, and whose it is.
    public func asked(_ id: String? = nil, now: Date = Date()) async throws -> (ask: SetupRequest, who: String)? {
        let rows = if let id { try await db.run("SELECT * FROM setup_ask WHERE id=?", [.text(id)]) } else { try await db.run("SELECT * FROM setup_ask ORDER BY rowid DESC LIMIT 1") }
        return rows.first.flatMap { Self.ask($0, now) }
    }
    /// A person said yes to this caller's choices in the last day.
    public func wasApproved(_ who: String, now: Date = Date()) async throws -> Bool { try await !db.run("SELECT 1 FROM setup_ask WHERE who=? AND state='approved' AND at>? LIMIT 1", [.text(who), .real(now.timeIntervalSince1970 - SetupRequest.lasts)]).isEmpty }
    /// Saves a new one in place of the caller's last. Only one waits at a time, so there is one thing to say yes to.
    public func save(_ a: SetupRequest, who: String, replacing old: String? = nil, now: Date = Date()) async throws {
        let body = try Self.words(Wire.value(a))
        try await db.transaction { d in
            for r in try d.run("SELECT * FROM setup_ask WHERE state IN ('waiting','saving')") {
                guard let x = Self.ask(r, now), x.ask.isOpen else { continue }
                guard x.ask.id == old || x.who == who && x.ask.state == .waiting else { throw Failure(.notMet, "Other choices are waiting for the owner. Nothing was sent.", fix: "MacAgentHelper setup status", retry: "safe") }
                try d.run("UPDATE setup_ask SET state='replaced' WHERE id=?", [.text(x.ask.id)])
            }
            try d.run("INSERT INTO setup_ask VALUES(?,?,?,?,?)", [.text(a.id), .real(now.timeIntervalSince1970), .text(who), .text(a.state.rawValue), .text(body)])
            try d.run("DELETE FROM setup_ask WHERE state NOT IN ('waiting','saving') AND rowid NOT IN (SELECT rowid FROM setup_ask ORDER BY rowid DESC LIMIT 50)")
        }
    }
    /// From one state to another, once. False: somebody was first, or its time has passed.
    public func turn(_ id: String, from: SetupRequest.State, to: SetupRequest.State, changes: [String] = [], now: Date = Date()) async throws -> Bool {
        guard var a = try await asked(id, now: now)?.ask, a.state == from else { return false }
        if to != .waiting, to != .saving { a.endedAt = now }; a.state = to; a.changes = changes; let body = try Self.words(Wire.value(a))
        return try await !db.run("UPDATE setup_ask SET state=?, body=? WHERE id=? AND state=? RETURNING id", [.text(to.rawValue), .text(body), .text(id), .text(from.rawValue)]).isEmpty
    }
}
