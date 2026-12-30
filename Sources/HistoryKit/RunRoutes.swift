import Foundation
import HelperCore

/// From this request until the next change in the same run. A provider can be named after anything, even an address.
struct RunRoute: Codable, Sendable, Equatable {
    var at: Double, app: String? = nil, how: String? = nil, appVersion: String? = nil, engine: String? = nil, engineVersion: String? = nil, route: String? = nil
    var asked: String? = nil, effort: String? = nil, effortHow: String? = nil, speed: String? = nil, speedHow: String? = nil, tier: String? = nil, cacheAsked: String? = nil
    var ends: Bool? = nil                 // only the start and the end of the file were read, so what lies between is not known
    static let most = 60
    func checked(_ now: Date) -> RunRoute? {
        guard at.isFinite, at > 0, at < now.timeIntervalSince1970 + 86400 else { return nil }
        func one(_ s: String?, _ words: [String]) -> String? { s.flatMap { words.contains($0) ? $0 : nil } }
        let effort = RunWord.effort(self.effort), speed = RunWord.short(self.speed), ways = ["said", "setting", "name"]
        return Self(at: at, app: RunWord.app(app), how: one(how, ["said", "inherited"]), appVersion: RunWord.version(appVersion),
                    engine: one(engine, ["claude-code", "codex", "antigravity"]), engineVersion: RunWord.version(engineVersion), route: one(route, ["plan", "key", "cloud", "router", "local", "other"]),
                    asked: RunWord.name(asked), effort: effort, effortHow: effort == nil ? nil : one(effortHow, ways), speed: speed, speedHow: speed == nil ? nil : one(speedHow, ways),
                    tier: RunWord.short(tier), cacheAsked: RunWord.short(cacheAsked), ends: ends == true ? true : nil)
    }
    mutating func fill(from r: RunRoute) {
        asked = asked ?? r.asked
        effort = effort ?? r.effort
        if effort == r.effort { effortHow = effortHow ?? r.effortHow }
        speed = speed ?? r.speed
        if speed == r.speed { speedHow = speedHow ?? r.speedHow }
        tier = tier ?? r.tier; cacheAsked = cacheAsked ?? r.cacheAsked
    }
    /// Only a provider's name is looked at. How the person signed in is never read, so a plan and a key are not told apart here.
    static func claude(_ provider: String?) -> String? {
        let p = provider?.lowercased() ?? ""
        if p.contains("bedrock") || p.contains("vertex") || p.contains("foundry") { return "cloud" }
        return ["", "anthropic", "unrecorded"].contains(p) ? nil : p == "openrouter" ? "router" : "other"
    }
    static func codex(provider: String?, plan: Bool) -> String? {
        switch provider?.lowercased() ?? "" {
        case "": nil
        case "openai": plan ? "plan" : nil
        case "amazon-bedrock", "azure": "cloud"
        case "openrouter": "router"
        case "ollama", "ollama-chat", "lmstudio", "oss": "local"
        default: "other"
        }
    }
}

extension UsageState {
    /// Both tools can say how a request went out only after they have written its count.
    mutating func learned(_ value: String?) {
        guard let value else { return }; route = value
        if let n = routes?.count, n > 0, n < RunRoute.most, routes?.last?.route == nil { routes?[n - 1].route = value }
    }
    /// After a parser was given only the start and the end of an old file. What the chat says from now on is sure again.
    mutating func routesFromEnds() { routes = routes?.map { var r = $0; r.ends = true; return r } }
    mutating func span(_ at: Double, _ word: String?, _ version: String?, inherited: Bool = false, asked: String? = nil, effort: String? = nil, speed: String? = nil, tier: String? = nil, cacheAsked: String? = nil) {
        // A mark from before this count waits for a reading from the start.
        guard let tool, let n = routes?.count, n < RunRoute.most else { return }
        let app = RunWord.app(RunApp.name(word, tool)), v = RunWord.version(version)
        let how: String? = app == nil ? nil : inherited ? "inherited" : "said"
        let effort = RunWord.effort(effort), speed = RunWord.short(speed)
        let source = tool == .claude ? "said" : tool == .codex ? "setting" : "name"
        let r = RunRoute(at: at, app: app, how: how, engine: tool == .claude ? "claude-code" : tool.rawValue, engineVersion: v, route: route,
                         asked: RunWord.name(asked), effort: effort, effortHow: effort == nil ? nil : source, speed: speed, speedHow: speed == nil ? nil : "said",
                         tier: RunWord.short(tier), cacheAsked: RunWord.short(cacheAsked))
        if var last = routes?.last { last.at = at; if last == r { return } }
        if routes?.last?.at == at { routes?[n - 1] = r } else { routes?.append(r) }
    }
}

extension UsageStore {
    // These sums already combine requests. A different effort at either end rules out
    // assigning the final effort to the whole group.
    static let groupedEffort = """
        CASE WHEN NOT EXISTS (SELECT 1 FROM run_route z WHERE z.run=u.run AND z.ends=1 AND z.effort IS NOT u.effort)
             THEN nullif(u.effort,'') END
        """

    /// A run may have moved to another Mac and back. Only the Mac of the request knows which version it had.
    func unasked(_ run: Int64, me: String) async throws -> Set<Double> {
        let rows = try await db.run("""
            SELECT l.at FROM run_route_local l JOIN usage_request r ON r.run=l.run AND r.at=l.at
            WHERE l.run=? AND l.asked=0 AND r.mac=(SELECT id FROM usage_name WHERE text=?)
            """, [.int(run), .text(me)])
        return Set(rows.compactMap { $0["at"]?.double })
    }
    func routes(_ run: Int64, _ db: isolated Database) throws -> [RunRoute] {
        try db.run("SELECT * FROM run_route WHERE run=? ORDER BY at", [.int(run)]).compactMap { r in
            guard let at = r["at"]?.double else { return nil }
            return RunRoute(at: at, app: r["app"]?.string, how: r["app_how"]?.string, appVersion: r["app_version"]?.string, engine: r["engine"]?.string, engineVersion: r["engine_version"]?.string, route: r["route"]?.string,
                            asked: r["asked"]?.string, effort: r["effort"]?.string, effortHow: r["effort_how"]?.string, speed: r["speed"]?.string, speedHow: r["speed_how"]?.string,
                            tier: r["tier"]?.string, cacheAsked: r["cache_asked"]?.string, ends: r["ends"]?.int == 1 ? true : nil)
        }
    }
    func saveRoutes(_ s: UsageState, _ db: isolated Database) throws {
        guard let spans = s.routes, !spans.isEmpty, let name = s.tool == .claude ? s.tally?.run : s.run else { return }
        try saveRoutes(spans, run: words.id(name, db), local: true, db)
    }
    func saveRoutes(_ spans: [RunRoute], run: Int64, local: Bool, now: Date = Date(), _ db: isolated Database) throws {
        guard !spans.isEmpty else { return }
        let id = Database.Value.int(run), mine = try !db.run("SELECT 1 x FROM run_route_local WHERE run=? LIMIT 1", [id]).isEmpty
        guard local || !mine else { return }
        let old = try routes(run, db)
        var byTime: [Double: RunRoute] = [:]
        for r in spans.prefix(RunRoute.most) { if let r = r.checked(now) { byTime[r.at] = r } }
        var list = byTime.values.sorted { $0.at < $1.at }; guard let first = list.first else { return }
        // What a whole file says replaces what its ends said, never the other way round.
        let had = old.contains { $0.ends == true }, marked = list.contains { $0.ends == true }
        if marked, !had, !old.isEmpty { return }
        if list.allSatisfy({ $0.ends == true }), old.contains(where: { $0.ends != true }) { return }
        // A local file takes precedence over a note. A shorter copy cannot take away the end of a longer one.
        if mine == local, marked || !had, let start = old.first, list.count <= old.count {
            if first.at < start.at, list.count < old.count {
                list = Array((list.filter { $0.at < start.at } + old).prefix(RunRoute.most))
            } else if first.at >= start.at, list.map(\.at) != old.map(\.at) { list = old }
        }
        for i in list.indices {
            let r = list[i]
            if let more = byTime[r.at], more.app == r.app { list[i].fill(from: more) }
            if let prior = old.first(where: { $0.at == r.at && $0.app == r.app }) {
                list[i].appVersion = prior.appVersion ?? r.appVersion
                if prior.ends == true, r.ends != true { continue }
                list[i].route = r.route ?? prior.route
                list[i].fill(from: prior)
            }
        }
        guard old != list || local && !mine else { return }
        if local {
            for r in old where !list.contains(where: { $0.at == r.at && $0.app == r.app }) {
                try db.run("DELETE FROM run_route_local WHERE run=? AND at=?", [id, .real(r.at)])
            }
            for r in list { try db.run("INSERT INTO run_route_local(run,at,asked) VALUES(?,?,?) ON CONFLICT DO NOTHING", [id, .real(r.at), .int(r.app == nil || r.appVersion != nil ? 1 : 0)]) }
        }
        try db.run("DELETE FROM run_route WHERE run=?", [id])
        for r in list { try db.run("INSERT INTO run_route(run,at,app,app_how,app_version,engine,engine_version,route,asked,effort,effort_how,speed,speed_how,tier,cache_asked,ends) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            [id, .real(r.at), .optional(r.app), .optional(r.how), .optional(r.appVersion), .optional(r.engine), .optional(r.engineVersion), .optional(r.route),
             .optional(r.asked), .optional(r.effort), .optional(r.effortHow), .optional(r.speed), .optional(r.speedHow), .optional(r.tier), .optional(r.cacheAsked), r.ends == true ? .int(1) : .null]) }
        try db.run("INSERT INTO run_dirty VALUES(?,1) ON CONFLICT(run) DO UPDATE SET n=n+1", [id])
    }
}
