import Foundation
import HelperCore

/// What was measured over a connection, and how the screen, lid and charger of this Mac changed. The connection itself and the power are in the series `net/`, `signal/`, `link/` and `power/`, which are written when they change.
struct LinkLog: Sendable {
    let db: Database, mac: String
    static let mostTests = 300, longest: TimeInterval = 180 * 86400

    func prepare(now: Date = Date()) async throws {
        try await db.run("CREATE TABLE IF NOT EXISTS server_speed(n INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, at REAL NOT NULL, kind TEXT NOT NULL, target TEXT NOT NULL, result TEXT NOT NULL)")
        try await db.run("CREATE TABLE IF NOT EXISTS server_condition(n INTEGER PRIMARY KEY, at REAL NOT NULL, part TEXT NOT NULL, value TEXT)")
        try await db.run("CREATE INDEX IF NOT EXISTS server_condition_part ON server_condition(part,n)")
        let seen = try await db.run("SELECT max(at) AS at FROM sample").first?["at"]?.double ?? 0
        for c in try await latestConditions() where c.value != nil { try await add(c.part, nil, at: min(now, max(c.at, Date(timeIntervalSince1970: seen)))) }
    }

    // MARK: The connection
    /// What was on record at one moment, from the last row of each series.
    private struct Seen { var net: Double?, signal: Double?, link: Double?, power: Double?
        mutating func take(_ name: String, _ v: Double?) { switch name { case "net": net = v; case "signal": signal = v; case "link": link = v; default: power = v } }
        var connection: Connection { NetSeries.connection(net: net, signal: signal, link: link) }
    }
    private func last(_ name: String, _ t: Date) async throws -> (at: Date, value: Double?)? {
        try await db.run("SELECT at,value FROM sample WHERE series=? AND at<=? ORDER BY at DESC,rowid DESC LIMIT 1", [.text("\(name)/\(mac)"), .real(t.timeIntervalSince1970)]).first.flatMap { r in r["at"]?.double.map { (Date(timeIntervalSince1970: $0), r["value"]?.double) } }
    }
    /// How it was at that moment. nil: nothing was recorded that far back.
    func at(_ t: Date) async throws -> ConnectionChange? {
        guard let n = try await last("net", t) else { return nil }; var s = Seen(net: n.value), at = n.at
        for name in ["signal", "link"] { if let x = try await last(name, t) { s.take(name, x.value); at = max(at, x.at) } }
        var c = s.connection; c.since = at; return ConnectionChange(at: at, connection: c)
    }
    /// Begins with how it was at the start, so the first change has something before it. The newest are kept when there are too many.
    func changes(from: Date, to: Date, limit: Int = 200) async throws -> [ConnectionChange] {
        var s = Seen(), out: [ConnectionChange] = []; if let b = try await at(from) { out.append(b); for name in ["net", "signal", "link"] { s.take(name, try await last(name, from)?.value) } }
        var rows: [(at: Date, name: String, value: Double?)] = []; for name in ["net", "signal", "link"] { rows += try await db.points("\(name)/\(mac)", from: from, to: to).filter { $0.at > from }.map { ($0.at, name, $0.value) } }
        // What was written together is one change.
        for (at, all) in Dictionary(grouping: rows, by: \.at).sorted(by: { $0.key < $1.key }) {
            for x in all { s.take(x.name, x.value) }; var c = s.connection; if let l = out.last?.connection, l.isSame(as: c) { continue }; c.since = at; out.append(ConnectionChange(at: at, connection: c))
        }
        return out.suffix(limit)
    }

    func save(_ r: SpeedResult) async throws {
        try await db.run("INSERT INTO server_speed(id,at,kind,target,result) VALUES(?,?,?,?,?)", [.text(r.id), .real(r.at.timeIntervalSince1970), .text(r.kind.rawValue), .text(r.to ?? ""), .text(String(decoding: try Wire.encoder().encode(r), as: UTF8.self))])
        try await db.run("DELETE FROM server_speed WHERE n<=(SELECT max(n) FROM server_speed)-?", [.int(Int64(Self.mostTests))])
    }
    /// Newest first.
    func tests(kind: String? = nil, to: String? = nil, limit: Int = 20) async throws -> [SpeedResult] {
        try await db.run("SELECT result FROM server_speed WHERE (? IS NULL OR kind=?) AND (? IS NULL OR target=?) ORDER BY n DESC LIMIT ?", [kind.map { .text($0) } ?? .null, kind.map { .text($0) } ?? .null, to.map { .text($0) } ?? .null, to.map { .text($0) } ?? .null, .int(Int64(limit))]).compactMap(Self.test)
    }
    /// The last one of each kind and target.
    func lastTests(limit: Int = 8) async throws -> [SpeedResult] { try await db.run("SELECT result FROM server_speed WHERE n IN (SELECT max(n) FROM server_speed GROUP BY kind,target) ORDER BY n DESC LIMIT ?", [.int(Int64(limit))]).compactMap(Self.test) }
    private static func test(_ r: [String: Database.Value]) -> SpeedResult? { r["result"]?.string.flatMap { try? Wire.decoder().decode(SpeedResult.self, from: Data($0.utf8)) } }
    // MARK: The screen, the lid and the charger
    static let mostConditions = 5000
    private func add(_ p: MacCondition.Part, _ v: String?, at: Date) async throws {
        try await db.run("INSERT INTO server_condition(at,part,value) VALUES(?,?,?)", [.real(at.timeIntervalSince1970), .text(p.rawValue), v.map { .text($0) } ?? .null])
        try await db.run("DELETE FROM server_condition WHERE n<=(SELECT max(n) FROM server_condition)-? AND n NOT IN (SELECT max(n) FROM server_condition GROUP BY part)", [.int(Int64(Self.mostConditions))])
    }
    /// Writes only what differs from last time, and gives back since when each part is known to be like this.
    func note(_ c: MacCondition, at: Date = Date()) async throws -> [String: Date] {
        var since: [String: Date] = [:]; let last = Dictionary(try await latestConditions().map { ($0.part, $0) }, uniquingKeysWith: { a, _ in a })
        for p in MacCondition.Part.allCases where p != .power {
            let w = c.word(p); if let l = last[p], l.value == w { if w != nil { since[p.rawValue] = l.at }; continue }
            if last[p] == nil, w == nil { continue }; try await add(p, w, at: at); if w != nil { since[p.rawValue] = at }
        }
        if let p = try await self.last("power", at), let v = p.value, c.onMains == (v == 0) { since["power"] = p.at }
        return since
    }
    private static func condition(_ r: [String: Database.Value]) -> ConditionChange? {
        guard let at = r["at"]?.double, let p = r["part"]?.string.flatMap(MacCondition.Part.init) else { return nil }; return ConditionChange(at: Date(timeIntervalSince1970: at), part: p, value: r["value"]?.string)
    }
    func latestConditions() async throws -> [ConditionChange] { try await db.run("SELECT * FROM server_condition WHERE n IN (SELECT max(n) FROM server_condition GROUP BY part)").compactMap(Self.condition) }
    private static func power(_ at: Date, _ v: Double?) -> ConditionChange { ConditionChange(at: at, part: .power, value: v.map { $0 == 0 ? "mains" : "battery" }) }
    /// How each part was at that moment. A part that is missing was not recorded.
    func conditions(at t: Date) async throws -> [ConditionChange] {
        try await db.run("SELECT * FROM server_condition WHERE n IN (SELECT max(n) FROM server_condition WHERE at<=? GROUP BY part)", [.real(t.timeIntervalSince1970)]).compactMap(Self.condition) + (try await last("power", t).map { [Self.power($0.at, $0.value)] } ?? [])
    }
    func conditionChanges(from: Date, to: Date, limit: Int = 200) async throws -> [ConditionChange] {
        let new = try await db.run("SELECT * FROM (SELECT * FROM server_condition WHERE at>? AND at<=? ORDER BY at DESC,n DESC LIMIT ?) ORDER BY at,n", [.real(from.timeIntervalSince1970), .real(to.timeIntervalSince1970), .int(Int64(limit))]).compactMap(Self.condition)
            + (try await db.points("power/\(mac)", from: from, to: to).filter { $0.at > from }.map { Self.power($0.at, $0.value) })
        return (new.count < limit ? try await conditions(at: from) : []) + new.sorted { $0.at < $1.at }.suffix(limit)
    }

    func prune(now: Date = Date()) async throws {
        let old = now.addingTimeInterval(-Self.longest).timeIntervalSince1970
        try await db.run("DELETE FROM server_condition WHERE at<? AND n NOT IN (SELECT max(n) FROM server_condition WHERE at<? GROUP BY part)", [.real(old), .real(old)])
        try await db.run("DELETE FROM server_speed WHERE at<?", [.real(old)])
    }
}

extension Hub {
    /// Follows what macOS says. Nothing is asked between two events.
    func followConnection() async {
        guard let w = readings.mac as? ConnectionWatching else { return }
        for await c in await w.connections() { if Task.isCancelled { return }; await connected(c) }
    }
    func followCondition() async {
        guard let w = maintenance.conditions else { return }
        // Several messages come at once when a lid closes. The last word counts, so it is read once they are over.
        for await _ in await w.conditions() { if Task.isCancelled { return }; await refreshCondition(); try? await Task.sleep(for: .seconds(1)) }
    }
}
