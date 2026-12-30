import Foundation
import HelperCore

/// How many runs match, and how much is known of them. Worked out for the first page, and the same on every later one.
struct RunFactCount: Sendable { var total: Int, coverage: FactCoverage }
struct RunFactAsked: Hashable { var generation: String?; var query: RunQuery, aliases: [UsageAlias]?, macs: [String: String] }

/// Answers from the joined runs, read beside the count and never holding it up. Filters, order and pages are the database's work: only the rows of one page are ever read out.
extension UsageStore {
    struct Where { var sql: String, values: [Database.Value], who: String }
    private static func isUnknown(_ s: String) -> Bool { s.isEmpty || s == "unknown" }
    private func id(_ word: String, _ words: Lookup, _ db: isolated Database) throws -> Int64 { Self.isUnknown(word) ? 0 : try words.id(word, db) }
    /// Whose the tokens in `run_part` are, by the names of this Mac's list. The same rule as in UsageReports.
    private func account(_ list: [UsageAlias]?, _ words: Lookup, _ db: isolated Database) throws -> String {
        guard let list, !list.isEmpty else { return "p.account" }
        var out = ""
        for a in list { out += " WHEN p.mac=\(try words.id(a.mac, db)) AND p.account=\(try words.id(a.id, db)) THEN \(try words.id(a.account, db))" }
        for (id, group) in Dictionary(grouping: list, by: \.id).sorted(by: { $0.key < $1.key }) {
            let to = Set(group.map(\.account)); out += " WHEN p.mac=0 AND p.account=\(try words.id(id, db)) THEN \(to.count == 1 && !list.contains { $0.account == id } ? try words.id(to.first!, db) : 0)"
        }
        return "(CASE\(out) ELSE p.account END)"
    }
    /// The project a run is shown under: where somebody or a rule put its chat, else the folder it ran in.
    private static func shown(_ column: String) -> String { "coalesce((SELECT l.p FROM project_place l WHERE l.c=f.chat AND l.w=\(column)),\(column))" }
    /// The runs that were at work in the period and match. `part`: what a request of theirs must also be, so a run with two accounts is found under both.
    private func matching(_ q: RunQuery, _ aliases: [UsageAlias]?, _ words: Lookup, _ db: isolated Database) throws -> (runs: Where, part: String) {
        let who = try account(aliases, words, db), from = q.from.timeIntervalSince1970, to = q.to.timeIntervalSince1970; var part = "", idle = "", run = ""
        if let m = q.model {
            let ids = try words.modelIDs(Self.isUnknown(m) ? "" : m, among: "SELECT model FROM run_part", [], db)
            part += " AND p.model IN (\(ids))"; if !Self.isUnknown(m) { idle += " AND 0" }
        }
        if let a = q.account { part += " AND \(who)=\(try id(a, words, db))"; if !Self.isUnknown(a) { idle += " AND 0" } }
        if let p = q.project { let i = try id(ProjectNames.word(p, db), words, db); part += " AND \(Self.shown("p.project"))=\(i)"; idle += " AND \(Self.shown("f.project"))=\(i)" }
        var values: [Database.Value] = []
        func add(_ sql: String, _ v: Database.Value) { values.append(v); run += " AND \(sql)?" }
        if let p = q.provider { run += " AND f.provider=\(try id(p, words, db))" }
        if let m = q.mac { run += " AND f.mac=\(try id(m, words, db))" }
        if let a = q.app { run += " AND f.app=\(try id(a, words, db))" }
        if let s = q.stop { add("f.stop=", .text(Self.isUnknown(s) ? RunStop.unknown.rawValue : s)) }
        if let p = q.parent { let i = try id(p.split(separator: "/").last.map(String.init) ?? p, words, db); run += " AND f.run<>f.chat AND (f.chat=\(i) OR f.parent=\(i))" } else if !q.subagents, q.runs == nil { run += " AND f.run=f.chat" }
        // Another program started these for it. Each is a chat of its own, so they are found with and without the sub-agents.
        if let p = q.startedBy {
            let name = p.split(separator: "/").map(String.init), i = try id(name.last ?? p, words, db); run += " AND f.run IN (\(RunLinks.startedBy(String(i))))"
            if name.count > 1 { run += " AND EXISTS (SELECT 1 FROM run_fact b WHERE b.run=\(i) AND b.mac=\(Self.isUnknown(name[0]) ? 0 : try id(name[0], words, db)))" }
        }
        if let list = q.runs {
            // Named ones are found whenever they ran: this is how a review looks up what it rests on. "MAC/RUN" or only the run.
            var any: [String] = []
            for name in list.prefix(500) {
                if let i = name.firstIndex(of: "/"), try id(String(name[..<i]), words, db) >= 0, try id(String(name[name.index(after: i)...]), words, db) > 0 { any.append("(f.mac=\(try id(String(name[..<i]), words, db)) AND f.run=\(try id(String(name[name.index(after: i)...]), words, db)))") }
                else { any.append("f.run=\(try id(name, words, db))") }
            }
            return (Where(sql: "(\(any.isEmpty ? "0" : any.joined(separator: " OR ")))\(part.isEmpty ? "" : " AND EXISTS (SELECT 1 FROM run_part p WHERE p.fact=f.id\(part))")\(run)", values: values, who: who), part)
        }
        let quarter = (from / RunTables.quarter).rounded(.down) * RunTables.quarter
        return (Where(sql: "f.last>=\(from) AND f.first<\(to) AND (EXISTS (SELECT 1 FROM run_part p WHERE p.fact=f.id AND p.q>=\(Int64(clamping: Int(quarter))) AND p.q<\(to)\(part)) OR f.requests IS NULL\(idle))\(run)", values: values, who: who), part)
    }

    /// Whether runs still have to be joined. `recent`: a list, as JSON, of those that wait on purpose. Nothing is missing because of them.
    /// `among`: the chats a question names. What is missing of others is not missing in its answer.
    static func isLeftToJoin(_ recent: String, among: Set<Int64>? = nil, _ db: isolated Database) throws -> Bool {
        let some = among.map { "[" + $0.map(String.init).joined(separator: ",") + "]" }
        return try !db.run("SELECT 1 x FROM run_dirty WHERE run NOT IN (SELECT value FROM json_each(?1))\(some == nil ? "" : " AND run IN (SELECT value FROM json_each(?2))") LIMIT 1", [.text(recent)] + (some.map { [.text($0)] } ?? [])).isEmpty
    }

    // MARK: One page
    func facts(_ q: RunQuery, _ ask: RunFactAsk, first: RunFactCount?, coverage: @Sendable (isolated Database) throws -> FactCoverage) async throws -> RunFactPage {
        var place: (Double, Int64)?       // figures only: the next command must never hold text from a chat
        if let after = q.after {
            guard let i = after.firstIndex(of: "_"), after.allSatisfy({ "0123456789._".contains($0) }), let t = Double(after[..<i]), t.isFinite, let row = Int64(after[after.index(after: i)...]) else { throw Failure(.usage, "That is not the start of a page.", fix: "Copy it from the answer before, or leave out after.") }
            place = (t, row)
        }
        let limit = min(1000, max(1, q.limit)), from = place
        return try await side.open(db).reading { db in
            let words = Lookup(ask.prices), (w, _) = try matching(q, ask.aliases, words, db)
            let rows = try db.run("""
                SELECT f.*,n.body,z.at span,z.app_how,z.app_version,z.engine,z.engine_version,z.route,z.asked,z.effort,r.text run_text,m.text mac_text,c.text chat_text,d.text parent_text,p.text provider_text,a.text app_text,j.text project_text,(SELECT count(*) FROM run_fact s WHERE s.chat=f.run AND s.run<>f.run AND s.mac=f.mac) subs FROM run_fact f JOIN usage_name r ON r.id=f.run JOIN usage_name m ON m.id=f.mac JOIN usage_name c ON c.id=f.chat JOIN usage_name d ON d.id=f.parent
                JOIN usage_name p ON p.id=f.provider JOIN usage_name a ON a.id=f.app JOIN usage_name j ON j.id=\(Self.shown("f.project")) LEFT JOIN run_note n ON n.run=f.run AND n.mac=f.note
                LEFT JOIN run_route z ON z.run=f.run AND z.at=(SELECT max(at) FROM run_route WHERE run=f.run AND at<=f.answered)
                WHERE \(w.sql)\(from.map { " AND (f.last<\($0.0) OR (f.last=\($0.0) AND f.id>\($0.1)))" } ?? "") ORDER BY f.last DESC,f.id LIMIT \(limit + 1)
                """, w.values)
            let page = Array(rows.prefix(limit)), all = try first ?? count(w, coverage, db)
            var out = RunFactPage(runs: try facts(page, w.who, ask, q.uses == true, words, db), next: rows.count > limit ? page.last.map { "\($0["last"]?.double ?? 0)_\($0["id"]?.int ?? 0)" } : nil, total: all.total, coverage: all.coverage)
            try others(&out.runs, page, w.who, words, db); try links(&out.runs, page, db)
            if q.branch == true, let r = page.first, let fact = r["id"]?.int, let run = r["run"]?.int, let chat = r["chat"]?.int { out.branch = try branch(of: fact, run, chat, ask, words, db) }
            if ask.titles, !out.runs.isEmpty { let ids = out.runs.map(\.run) + (out.branch?.nodes.map(\.run) ?? []), given = try RunTitles.given(ids, db); out.titles = try RunTitles.find(ids, db); out.named = given.isEmpty ? nil : given.keys.sorted() }
            return out
        }
    }
    /// What is said of all the runs that match, not only of one page.
    private func count(_ w: Where, _ coverage: (isolated Database) throws -> FactCoverage, _ db: isolated Database) throws -> RunFactCount {
        let r = try db.run("SELECT count(*) n,sum(f.stop<>'unknown') stop,sum(EXISTS (SELECT 1 FROM run_part p WHERE p.fact=f.id) AND NOT EXISTS (SELECT 1 FROM run_part p WHERE p.fact=f.id AND p.account=0)) account FROM run_fact f WHERE \(w.sql)", w.values).first, n = Int(r?["n"]?.int ?? 0)
        var c = try coverage(db); if n > 0 { c.stopKnown = Double(r?["stop"]?.int ?? 0) / Double(n); c.accountKnown = Double(r?["account"]?.int ?? 0) / Double(n) }
        return .init(total: n, coverage: c)
    }
    private func facts(_ rows: [[String: Database.Value]], _ who: String, _ ask: RunFactAsk, _ includeUses: Bool, _ words: Lookup, _ db: isolated Database) throws -> [RunFact] {
        guard !rows.isEmpty else { return [] }
        let price = Pricer(ask.prices), changes = (ask.prices?.changes(from: Date(timeIntervalSince1970: rows.compactMap { $0["first"]?.double }.min() ?? 0), to: Date(timeIntervalSince1970: rows.compactMap { $0["last"]?.double }.max().map { $0.nextUp } ?? 0)) ?? []).map(\.timeIntervalSince1970).sorted()
        // Which price list counts, by its starting day.
        let age = changes.isEmpty ? "p.fact" : "(" + changes.map { "(p.q>=\($0))" }.joined(separator: "+") + ")"
        let ids = rows.compactMap { $0["id"]?.int }.map(String.init).joined(separator: ",")
        let parts = Dictionary(grouping: try db.run("""
            SELECT x.*,m.text model_text,a.text account_text FROM (
              SELECT p.fact,p.model,\(who) who,p.fast,p.band,min(p.q) q,sum(p.requests) requests,\(RunTables.sums) FROM run_part p WHERE p.fact IN (\(ids)) GROUP BY p.fact,p.model,who,p.fast,p.band,\(age)) x
              JOIN usage_name m ON m.id=x.model LEFT JOIN usage_name a ON a.id=x.who
            """)) { $0["fact"]?.int ?? 0 }
        // As in the summary, a request with no Mac goes to the sole known Mac if there is one.
        // In usage_proof, 4 means the reply named the model. No bits at all: an older version saved it, which did not look.
        let uses = Dictionary(grouping: includeUses ? try db.run("""
            SELECT f.id fact,nullif(m.text,'') model_text,CASE WHEN p.bits&4 THEN 1 WHEN p.bits&3 THEN 0 END model_told,CASE WHEN z.at IS NULL AND NOT EXISTS (SELECT 1 FROM run_route WHERE run=r.run AND ends=1) THEN u.effort ELSE z.effort END effort,
              CASE WHEN z.ends=1 AND z.effort IS NOT NULL THEN 'ends' ELSE z.effort_how END effort_how,z.speed,z.tier,r.fast,count(*) requests,\(RunTables.sums),CASE WHEN count(h.key)=count(*) OR NOT EXISTS (SELECT 1 FROM run_route WHERE run=r.run AND ends=1)
                   THEN count(h.key) END misses
            FROM run_fact f CROSS JOIN usage_request r INDEXED BY usage_request_run ON r.run=f.run
              LEFT JOIN usage_proof p ON p.key=r.key LEFT JOIN usage_name m ON m.id=r.model
              LEFT JOIN usage_run u ON u.run=r.run LEFT JOIN usage_miss h ON h.key=r.key
              LEFT JOIN run_route z ON z.run=r.run AND z.at=(SELECT max(at) FROM run_route WHERE run=r.run AND at<=r.at)
                AND (z.ends IS NOT 1 OR z.at=r.at OR NOT EXISTS (SELECT 1 FROM run_route WHERE run=r.run AND ends=1 AND at>z.at))
            WHERE f.id IN (\(ids)) AND (f.mac=r.mac OR r.mac=0 AND NOT EXISTS (SELECT 1 FROM run_fact g WHERE g.run=r.run AND g.mac=0))
            GROUP BY 1,2,3,4,5,6,7,8 ORDER BY f.id,min(r.at),min(r.key)
            """) : []) { $0["fact"]?.int ?? 0 }
        func date(_ d: Double?) -> Date? { d.map { Date(timeIntervalSince1970: $0) } }
        return try rows.compactMap { r in
            guard let run = r["run_text"]?.string, let provider = r["provider_text"]?.string.flatMap(Provider.init(rawValue:)), let id = r["id"]?.int else { return nil }
            func word(_ k: String) -> String? { r[k]?.string.flatMap { $0.isEmpty ? nil : $0 } }
            let n = r["body"]?.string.flatMap { try? Wire.decoder().decode(RunNote.self, from: Data($0.utf8)) }, mac = word("mac_text")
            var f = RunFact(mac: mac, run: run, provider: provider, stop: r["stop"]?.string.flatMap(RunStop.init(rawValue:)) ?? .unknown)
            f.chat = word("chat_text"); f.parent = word("parent_text") ?? (r["run"]?.int != r["chat"]?.int ? f.chat : nil)
            f.chosenModel = n?.asked ?? word("asked"); f.effort = n?.effort ?? word("effort"); f.app = word("app_text"); f.appWord = n?.word; f.toolVersion = n?.version; f.project = try word("project_text").map { try ProjectNames.title($0, db) }
            if r["span"]?.double != nil {
                f.appHow = word("app_how"); f.appVersion = word("app_version"); f.engine = word("engine"); f.toolVersion = word("engine_version"); f.route = word("route")
            }
            f.started = date(r["first"]?.double); f.ended = date(n?.ended); f.stopAt = date(n?.stopAt); f.turns = n?.turns; f.ownerPrompts = n?.prompts; f.activeSeconds = r["active"]?.double; f.tools = n?.tools
            f.claim = n?.claim; f.saved = n?.saved; f.halts = n?.halts; f.subagents = f.parent == nil ? r["subs"]?.int.map { Int($0) } : nil
            // Readings belong to the Mac that did the work. A copy's own Mac has none for it.
            if r["note"]?.int == r["mac"]?.int, r["mac"]?.int != 0 { f.limits = n?.limits ?? []; f.load = n?.load }
            if let list = ask.aliases { for i in f.limits.indices { if let a = list.first(where: { $0.mac == mac && $0.id == f.limits[i].account }) { f.limits[i].account = a.account } } }
            guard let mine = parts[id], !mine.isEmpty else { return f }
            if includeUses {
                let told = UsageTold.amounts(provider)
                f.uses = (uses[id] ?? []).map { row in
                    func amount(_ kind: UsageTold.Amount, _ key: String) -> Int? { told.contains(kind) ? row[key]?.int.map(Int.init) : nil }
                    var u = RunUse(requests: Int(row["requests"]?.int ?? 0))
                    u.model = row["model_text"]?.string; u.modelTold = row["model_told"]?.int.map { $0 != 0 }; u.effort = row["effort"]?.string; u.effortHow = row["effort_how"]?.string
                    u.speed = row["speed"]?.string; u.tier = row["tier"]?.string; u.fast = row["fast"]?.int.map { $0 != 0 }
                    if provider == .antigravity && u.fast == false { u.fast = nil }
                    u.input = amount(.newInput, "new_input"); u.cacheRead = amount(.cacheRead, "cache_read")
                    u.cacheWrite5m = amount(.cacheWrite5m, "write_5m"); u.cacheWrite1h = amount(.cacheWrite1h, "write_1h")
                    if told.contains(.cacheWrite) || (u.cacheWrite5m != nil && u.cacheWrite1h != nil) {
                        u.cacheWrite = Int((row["write_5m"]?.int ?? 0) + (row["write_1h"]?.int ?? 0))
                    }
                    u.output = amount(.output, "output"); u.thinking = amount(.thinking, "thinking")
                    // Antigravity says it only in its database, so 0 may mean that there was none to ask.
                    if provider == .antigravity, let n = row["write_5m"]?.int, n > 0 { u.cacheWrite = Int(n) }
                    if provider == .antigravity, let n = row["thinking"]?.int, n > 0 { u.thinking = Int(n) }
                    u.cacheMisses = provider == .claude ? row["misses"]?.int.map(Int.init) : nil
                    return u
                }
            }
            f.lastRequest = date(r["answered"]?.double)
            var models: [String: RunModel] = [:], accounts: [String: RunAccount] = [:], t = UsageTokens(), cost = UsageCost(), requests = 0
            for p in mine {
                func c(_ k: String) -> Int { Int(p[k]?.int ?? 0) }
                let k = UsageTokens(newInput: c("new_input"), cacheRead: c("cache_read"), cacheWrite5m: c("write_5m"), cacheWrite1h: c("write_1h"), output: c("output"), thinking: c("thinking")), model = p["model_text"]?.string ?? "", name = ClaudeModel.resolve(model)?.name ?? model
                t += k; requests += c("requests"); models[name, default: .init(id: name, requests: 0, tokens: 0)].requests += c("requests"); models[name]!.tokens += k.total
                let a = p["account_text"]?.string ?? words.word(p["who"]?.int ?? 0) ?? ""; accounts[a, default: .init(id: a, requests: 0, tokens: 0)].requests += c("requests"); accounts[a]!.tokens += k.total
                cost += price.cost(k, model: model, provider: provider, at: Date(timeIntervalSince1970: p["q"]?.double ?? 0), band: c("band"), fast: c("fast") != 0 || words.model(model).fast)
            }
            f.models = models.values.sorted { ($0.tokens, $1.id) > ($1.tokens, $0.id) }; f.requests = requests
            f.tokens = RunTokens(t); if ask.prices != nil, let usd = cost.usd { f.usd = usd; f.usdPartial = cost.isFloor ? true : nil }
            // One account is only said of a chat when all of it used that one. A part that is not known makes the whole not known.
            let every = accounts.values.sorted { ($0.tokens, $1.id) > ($1.tokens, $0.id) }, named = every.filter { !$0.id.isEmpty }; if every.count > 1 { f.accounts = every }
            f.account = named.count > 1 || every.count == 1 ? named.first?.id : nil
            f.accountFrom = n?.accountFrom
            f.accountProof = named.count > 1 ? .mixed : f.account == nil ? .unknown : n?.proof == .session ? .session : .folder
            return f
        }
    }

    /// How many other chats used the same account while a run was at work, on every Mac, to the quarter of an hour.
    private func others(_ runs: inout [RunFact], _ rows: [[String: Database.Value]], _ who: String, _ words: Lookup, _ db: isolated Database) throws {
        for i in runs.indices where !runs[i].limits.isEmpty {
            guard let row = rows.first(where: { $0["run_text"]?.string == runs[i].run && $0["mac_text"]?.string ?? "" == runs[i].mac ?? "" }), let a = row["first"]?.double, let b = row["last"]?.double, let chat = row["chat"]?.int else { continue }
            for account in Set(runs[i].limits.map(\.account)) {
                let n = try db.run("SELECT count(DISTINCT f.chat) n FROM run_part p JOIN run_fact f ON f.id=p.fact WHERE p.q>=? AND p.q<=? AND f.chat<>? AND \(who)=?", [.real((a / RunTables.quarter).rounded(.down) * RunTables.quarter), .real(b), .int(chat), .int(try words.id(account, db))]).first?["n"]?.int ?? 0
                for l in runs[i].limits.indices where runs[i].limits[l].account == account { runs[i].limits[l].others = Int(n) }
            }
        }
    }

    /// Who started each of them through another program, and how many each started so.
    private func links(_ runs: inout [RunFact], _ rows: [[String: Database.Value]], _ db: isolated Database) throws {
        let ids = Dictionary(rows.compactMap { r in r["run_text"]?.string.flatMap { t in r["run"]?.int.map { (t, $0) } } }) { a, _ in a }
        let from = try RunLinks.starters(Array(ids.values), db), n = try RunLinks.counts(Array(ids.values), db)
        for i in runs.indices { if let id = ids[runs[i].run] { runs[i].startedBy = from[id]; runs[i].startedOthers = n[id].flatMap { $0 > 0 ? $0 : nil } } }
    }

    // MARK: Totals
    func summary(_ q: RunQuery, _ ask: RunFactAsk, coverage: @Sendable (isolated Database) throws -> FactCoverage) async throws -> RunFactSummary {
        let c = try UsagePeriod.calendar(ask.zone)
        return try await side.open(db).reading { db in
            let words = Lookup(ask.prices); var all = q; all.subagents = true; all.after = nil
            let (w, part) = try matching(all, ask.aliases, words, db), a = q.from.timeIntervalSince1970, b = q.to.timeIntervalSince1970
            // Whole quarters from the sums, and what is cut off at either end from the requests themselves, so the total is exactly that of `usage`.
            let up = (a / RunTables.quarter).rounded(.up) * RunTables.quarter, down = (b / RunTables.quarter).rounded(.down) * RunTables.quarter, columns = "mac,model,account,project,fast,band,provider"
            let visible = try RunTables.visible("r.", db)
            let sums = RunTables.sums, named = q.runs != nil
            var halves = ["SELECT p.fact,p.q,\(columns.split(separator: ",").map { "p.\($0)" }.joined(separator: ",")),p.requests,p.new_input,p.cache_read,p.write_5m,p.write_1h,p.output,p.thinking FROM run_part p\(named ? "" : " WHERE p.q>=\(up) AND p.q<\(down)")"]
            let ends = named ? [] : up >= down ? [(a, b)] : [(a, up), (down, b)].filter { $0.0 < $0.1 }
            for (x, y) in ends { halves.append("""
                SELECT f.id fact,CAST(r.at/900 AS INTEGER)*900 q,\(columns.split(separator: ",").map { "r.\($0)" }.joined(separator: ",")),count(*) requests,\(sums) FROM usage_request r INDEXED BY usage_request_at JOIN run_fact f ON f.run=r.run AND (f.mac=r.mac OR r.mac=0 AND NOT EXISTS (SELECT 1 FROM run_fact g WHERE g.run=r.run AND g.mac=0))
                WHERE r.at>=\(x) AND r.at<\(y) AND \(visible) GROUP BY 1,2,3,4,5,6,7,8,9
                """) }
            let rows = try db.run("""
                SELECT p.fact,p.q,p.mac,p.model,\(w.who) who,\(Self.shown("p.project")) project,p.fast,p.band,p.provider,f.app,f.stop,f.run=f.chat top,p.requests,p.new_input,p.cache_read,p.write_5m,p.write_1h,p.output,p.thinking FROM (\(halves.joined(separator: " UNION ALL "))) p JOIN run_fact f ON f.id=p.fact WHERE 1\(part) AND \(w.sql)
                """, w.values)
            let price = Pricer(ask.prices)
            var names: [Int64: String] = [0: ""]
            func name(_ i: Int64, _ db: isolated Database) throws -> String { if let n = names[i] { return n }; let t = try db.run("SELECT text FROM usage_name WHERE id=?", [.int(i)]).first?["text"]?.string ?? words.word(i) ?? ""; names[i] = t; return t }
            var g = Groups(), days: [Double: Double] = [:]
            func day(_ q: Double) -> String { let d = days[q] ?? c.startOfDay(for: Date(timeIntervalSince1970: q)).timeIntervalSince1970; days[q] = d; return Date(timeIntervalSince1970: d).ISO8601Format() }
            for r in rows {
                func n(_ k: String) -> Int { Int(r[k]?.int ?? 0) }
                let t = UsageTokens(newInput: n("new_input"), cacheRead: n("cache_read"), cacheWrite5m: n("write_5m"), cacheWrite1h: n("write_1h"), output: n("output"), thinking: n("thinking")), fact = r["fact"]?.int ?? 0, q = r["q"]?.double ?? 0, model = try name(r["model"]?.int ?? 0, db)
                let cost = price.cost(t, model: model, provider: Provider(rawValue: try name(r["provider"]?.int ?? 0, db)), at: Date(timeIntervalSince1970: q), band: n("band"), fast: n("fast") != 0 || words.model(model).fast)
                func add(_ k: Groups.Kind, _ id: String) { g.add(k, id, fact, top: r["top"]?.int == 1, requests: n("requests"), t, cost) }
                add(.total, ""); add(.day, day(q)); add(.model, words.model(model).id); add(.account, try name(r["who"]?.int ?? 0, db)); add(.project, try ProjectNames.title(name(r["project"]?.int ?? 0, db), db)); add(.mac, try name(r["mac"]?.int ?? 0, db)); add(.app, try name(r["app"]?.int ?? 0, db)); add(.stop, r["stop"]?.string ?? "unknown")
            }
            // Runs without a count are there too, with nothing beside them that could be taken for zero.
            let bare = try db.run("SELECT f.id,f.mac,f.app,\(Self.shown("f.project")) project,f.stop,f.last,f.run=f.chat top FROM run_fact f WHERE f.requests IS NULL AND \(w.sql)", w.values)
            for r in bare {
                let fact = r["id"]?.int ?? 0; func add(_ k: Groups.Kind, _ id: String) { g.bare(k, id, fact, top: r["top"]?.int == 1) }
                let last = min(r["last"]?.double ?? 0, b - 0.001)
                add(.total, ""); add(.day, day(last)); add(.model, ""); add(.account, ""); add(.project, try ProjectNames.title(name(r["project"]?.int ?? 0, db), db)); add(.mac, try name(r["mac"]?.int ?? 0, db)); add(.app, try name(r["app"]?.int ?? 0, db)); add(.stop, r["stop"]?.string ?? "unknown")
            }
            var out = RunFactSummary(from: q.from, to: q.to, zone: c.timeZone.identifier, total: g.rows(.total, ask.prices != nil).first ?? .init(id: ""), notCounted: bare.count, coverage: try coverage(db))
            func list(_ k: Groups.Kind) -> [RunFactSummary.Row] { g.rows(k, ask.prices != nil) }
            out.days = list(.day).sorted { $0.id < $1.id }; out.apps = list(.app); out.models = list(.model); out.accounts = list(.account); out.projects = list(.project); out.macs = list(.mac); out.stops = list(.stop)
            let known = Set(g.sets[.stop]?.filter { $0.key != "unknown" }.values.flatMap { $0 } ?? []).count, every = Set(g.sets[.total]?[""] ?? []).count
            if every > 0 { out.coverage.stopKnown = Double(known) / Double(every); out.coverage.accountKnown = Double(every - Set(g.sets[.account]?[""] ?? []).count) / Double(every) }
            return out
        }
    }
    private struct Groups {
        enum Kind: Hashable { case total, day, app, model, account, project, mac, stop }
        struct Sum { var chats: Set<Int64> = [], subs: Set<Int64> = [], counted = false, bare = 0, requests = 0, tokens = UsageTokens(), cost = UsageCost() }
        var all: [Kind: [String: Sum]] = [:]
        var sets: [Kind: [String: Set<Int64>]] { all.mapValues { $0.mapValues { $0.chats.union($0.subs) } } }
        mutating func add(_ k: Kind, _ id: String, _ fact: Int64, top: Bool, requests: Int, _ t: UsageTokens, _ c: UsageCost) {
            func put(_ s: inout Sum) { if top { s.chats.insert(fact) } else { s.subs.insert(fact) }; s.counted = true; s.requests += requests; s.tokens += t; s.cost += c }
            put(&all[k, default: [:]][id, default: Sum()])
        }
        /// One without a count is counted as a run, and nothing is said of its tokens.
        mutating func bare(_ k: Kind, _ id: String, _ fact: Int64, top: Bool) {
            func put(_ s: inout Sum) { if top { s.chats.insert(fact) } else { s.subs.insert(fact) }; s.bare += 1 }
            put(&all[k, default: [:]][id, default: Sum()])
        }
        func rows(_ k: Kind, _ priced: Bool) -> [RunFactSummary.Row] {
            (all[k] ?? [:]).map { id, s in var r = RunFactSummary.Row(id: id, chats: s.chats.count, subagents: s.subs.count, requests: s.counted ? s.requests : nil, tokens: s.counted ? RunTokens(s.tokens) : nil); r.notCounted = s.bare > 0 ? s.bare : nil; if priced, s.counted, let usd = s.cost.usd { r.usd = usd; r.usdPartial = s.cost.isFloor || s.bare > 0 ? true : nil }; return r }
                .sorted { ($0.tokens?.total ?? 0, $0.chats, $1.id) > ($1.tokens?.total ?? 0, $1.chats, $0.id) }
        }
    }
}
extension RunTokens { init(_ t: UsageTokens) { self.init(input: t.newInput, cacheRead: t.cacheRead, cacheWrite: t.cacheWrite, output: t.output, thinking: t.thinking) } }

extension HistoryEngine: RunFacting {
    public func runFacts(_ q: RunQuery, _ ask: RunFactAsk) async throws -> RunFactPage {
        var all = q; all.after = nil; all.limit = 0; let key = RunFactAsked(generation: try await context.db.get("records.change"), query: all, aliases: ask.aliases, macs: ask.macs), now = ProcessInfo.processInfo.systemUptime
        // A later page goes on from the first one, so what was joined, counted and covered then is not worked out again.
        firstPages = firstPages.filter { now - $0.value.at < 120 }; let first = q.after == nil ? nil : firstPages[key]?.count
        let (c, left, only) = first == nil ? try await ready(q, ask) : (await usageCounter(), false, nil), p = try await c.store.facts(q, ask, first: first, coverage: coverage(c, ask, left: left, among: only))
        if first == nil, p.next != nil { if firstPages.count >= 8 { firstPages = [:] }; firstPages[key] = (now, .init(total: p.total ?? 0, coverage: p.coverage)) }
        return p
    }
    public func runFactSummary(_ q: RunQuery, _ ask: RunFactAsk) async throws -> RunFactSummary {
        let (c, left, only) = try await ready(q, ask), cover = coverage(c, ask, left: left, among: only); return try await c.store.summary(q, ask, coverage: cover)
    }
    /// `left`: the moment was too short for all of them. `only`: the chats that were looked at, when the question names its chats.
    private func ready(_ q: RunQuery, _ ask: RunFactAsk) async throws -> (UsageCounter, left: Bool, only: Set<Int64>?) {
        guard q.from < q.to, q.to.timeIntervalSince(q.from) < 400_000 * 86400 else { throw Failure(.usage, "The end must be after the start.") }
        try await prepare(); let c = await usageCounter(); try await c.store.split(at: ask.prices, me: c.me)
        // Someone is looking: what changed since the last join is taken in now, for a moment. The rest follows in the background.
        // A question about certain chats needs none but those and their sub-agents.
        var only: Set<Int64>?; if let runs = q.runs, q.branch != true { try await c.store.nameRuns(); only = try await c.store.numbers(of: runs) }
        // On a full drive nothing can be joined. What is known is told all the same, and that something waits.
        return (c, (try? await join(c, until: ProcessInfo.processInfo.systemUptime + 0.5, rest: 0, only: only)) ?? true, only)
    }
    /// How far the runs of each Mac are known. A Mac that has sent none is there with no date, never as one that did nothing.
    /// `left`: not every run was joined for this answer. Then the ones that wait on purpose are missing in it like any other.
    private func coverage(_ c: UsageCounter, _ ask: RunFactAsk, left isShort: Bool, among only: Set<Int64>?) -> @Sendable (isolated Database) throws -> FactCoverage {
        let me = c.me, title = c.title, others = ask.macs, recent = isShort ? "[]" : recentlyJoined()
        return { db in
            let mine = try UsageCounter.saved(db, me, title), left = try UsageStore.isLeftToJoin(recent, among: only, db)
            var out = FactCoverage(macs: [.init(mac: me, title: title, to: mine.to, complete: mine.complete && mine.filesLeft == 0 && (mine.failed ?? 0) == 0 && !left)]), had: Set<String> = [me]
            for r in try db.run("SELECT mac,at,complete FROM run_peer ORDER BY mac") { if let m = r["mac"]?.string { had.insert(m); out.macs.append(.init(mac: m, title: others[m] ?? m, to: r["at"]?.double.map { Date(timeIntervalSince1970: $0) }, complete: r["complete"]?.int == 1)) } }
            for (id, title) in others.sorted(by: { $0.key < $1.key }) where !had.contains(id) { out.macs.append(.init(mac: id, title: title, to: nil, complete: false)) }
            func first(_ prefix: String, _ db: isolated Database) throws -> Date? { try db.seriesNames(prefix: prefix).compactMap { try db.run("SELECT min(at) t FROM sample WHERE series=?", [.text($0)]).first?["t"]?.double }.min().map { Date(timeIntervalSince1970: $0) } }
            out.limitsSince = try first("usage/", db); out.macStateSince = try first("cpu/", db); return out
        }
    }
    @discardableResult public func joinRuns(_ readings: RunReadings?, deadline: TimeInterval) async -> Bool {
        await joinRuns(readings, deadline: deadline, rest: rest)
    }
    /// Another Mac asks what is new, so the chats that ended since the last pass, or went on after an end, are joined now and together. That Mac hears of an end
    /// with its next question, and nothing is joined for it while nobody asks. `all`: somebody there looks, so chats at work are taken in too, each every five minutes at most.
    public func joinForOthers(all: Bool) async { await joinForOthers(all: all, at: nil) }
    func joinForOthers(all: Bool, at given: Double?) async {
        do {
            try await prepare(); let c = await usageCounter(), book = c.store.joins, now = given ?? Date().timeIntervalSince1970; var runs = try await c.store.turned(me: c.me)
            if all { runs.formUnion(try await c.store.dirtyRuns(60).map(\.run).filter { abs(now - (book.last[$0]?.at ?? 0)) >= UsageStore.JoinBook.again }) }
            guard !runs.isEmpty else { return }
            _ = try await join(c, until: ProcessInfo.processInfo.systemUptime + 0.5, rest: 0, waiting: false, only: runs, at: given)
        } catch { FileHandle.standardError.write(Data("Runs could not be joined for another Mac: \(error)\n".utf8)) }
    }
    /// `at`: what time it is, for tests.
    @discardableResult func joinRuns(_ readings: RunReadings?, deadline: TimeInterval, rest: Double, calm: Bool = false, at: Double? = nil) async -> Bool {
        guard !joining, deadline > 0, !Task.isCancelled else { return true }
        joining = true; defer { joining = false }
        do {
            try await prepare()
            if let readings {
                // A question may have joined these runs before the service supplied its readings.
                if self.readings == nil {
                    try await context.db.run("""
                        INSERT INTO run_dirty SELECT DISTINCT l.run,1 FROM run_route_local l CROSS JOIN usage_request r ON r.run=l.run AND r.at=l.at
                        WHERE l.asked=0 AND r.mac=(SELECT id FROM usage_name WHERE text=?) ON CONFLICT DO NOTHING
                        """, [.text(await usageCounter().me)])
                }
                self.readings = readings
            }
            return try await join(usageCounter(), until: ProcessInfo.processInfo.systemUptime + deadline, rest: rest, waiting: false, calm: calm, at: at)
        }
        catch { FileHandle.standardError.write(Data("Runs could not be joined: \(error)\n".utf8)); return true }
    }
    /// `joined`: runs that wait on purpose, each with the time until which that is so.
    func trimJoined(at now: Double = ProcessInfo.processInfo.systemUptime) { joined = joined.filter { now < $0.value } }
    /// Longer than from one count to the next and the count itself, also when the counts come every ten minutes. The next pass says it again.
    static let nextPass = 1260.0
    /// How many runs are joined at once after so many took the database for so long.
    static func together(after n: Int, _ held: Double) -> Int { held > 0.05 ? max(20, n / 2) : held < 0.02 ? min(160, n * 2) : n }
    /// True when some are left. `waiting`: a person waits for it. `calm`: a run that was joined is left alone for a minute; this comes by again soon.
    /// When nobody waits, a chat that is being written to is joined once in a quarter of an hour, and at the first pass after it has gone quiet.
    /// When a person waits, the second half of the time takes in chats at work without the Mac's readings. Those follow with a later pass.
    /// `only`: these and no others. Then nothing is said of how far the runs are joined.
    func join(_ c: UsageCounter, until end: Double, rest: Double, waiting: Bool = true, calm: Bool = false, only: Set<Int64>? = nil, at given: Double? = nil) async throws -> Bool {
        let store = c.store, me = c.me, book = store.joins; var pace = Pace(rest: rest, end: end); let now = given ?? Date().timeIntervalSince1970, began = ProcessInfo.processInfo.systemUptime
        // What is due is only a last reading, which nobody waits for.
        if only == nil {
            try await store.nameRuns(); if !waiting { try await store.dueRuns(now) }
            // Looking for new copies reads every note, so once an hour is enough.
            if abs(now - copiesAt) > 3600 { copiesAt = now; do { try await store.noteCopies(me: me) } catch { copiesAt = now - 3540; throw error } }
        }
        // Saved together, a page that each of these runs changes is written once. So many that nobody else waits long for the database: what the last ones took says how many come next.
        var size = waiting ? 1 : 20; var once: Set<Int64> = [], stops: [Int64: String] = [:]
        while !Task.isCancelled {
            trimJoined(); let generation = try await context.db.get("records.change")
            let holding = !waiting && only == nil && ProcessInfo.processInfo.systemUptime < holdsUntil
            let time = given ?? Date().timeIntervalSince1970
            func isBusy(_ at: Double) -> Bool { abs(time - at) < UsageStore.quiet }
            func due(_ before: Double?) async throws -> [(run: Int64, n: Int64, at: Double)] {
                let up = ProcessInfo.processInfo.systemUptime; book.rests = book.rests.filter { up < $0.value }
                let all = try await store.dirtyRuns(-1, holdingBefore: before, only: only).filter { !once.contains($0.run) && (!calm || book.rests[$0.run] == nil) }; if waiting { return all }
                let (wait, had) = try await store.mayWait(all.filter { isBusy($0.at) }.map(\.run), since: book.last, now: time); stops.merge(had) { $1 }; if only != nil { return all }
                // One that is due now is missing until it is joined, whatever was said of it before.
                for r in all { joined[r.run] = wait.contains(r.run) ? up + Self.nextPass : nil }
                return all.filter { !wait.contains($0.run) }
            }
            let some = try await due(holding ? now - 86400 : nil)
            if some.isEmpty {
                if only != nil { return false }
                if holding, try await !due(nil).isEmpty { return true }
                // Every question comes by here, and once a minute is enough. The other Macs are told what is on the disk: on a full drive nothing new is counted, so nothing
                // waits either, and only a time that could be saved says how far the runs are known.
                if abs(now - book.wholeSaved) >= 60 { do { try await context.db.set("run_joined", "\(now)") } catch { if !waiting { throw error } }; book.wholeSaved = now }      // whoever asks gets the answer all the same
                return false
            }
            var start = 0
            while start < some.count {
                guard ProcessInfo.processInfo.systemUptime < end, !Task.isCancelled else { return true }
                let these = some[start..<min(start + size, some.count)], asked = ProcessInfo.processInfo.systemUptime; start += these.count
                var batch = try await store.pending(these.map { ($0.run, $0.n) }, me: me); let read = ProcessInfo.processInfo.systemUptime - asked
                for i in batch.indices {
                    let run = batch[i].run
                    if waiting, isBusy(these[these.startIndex].at), ProcessInfo.processInfo.systemUptime > (began + end) / 2 { if readings != nil { batch[i].later = now }; continue }
                    guard var note = batch[i].note, let readings, let s = batch[i].sums.spent else { continue }
                    let from = Date(timeIntervalSince1970: s.from), to = Date(timeIntervalSince1970: s.to); var limits: [RunLimit] = []
                    if var spans = note.routes, spans.contains(where: { $0.app != nil && $0.appVersion == nil }) {
                        let pending = try await store.unasked(run, me: me)
                        for k in spans.indices where spans[k].appVersion == nil && pending.contains(spans[k].at) {
                            if let app = spans[k].app {
                                let at = spans[k].at; batch[i].asked.insert(at)
                                spans[k].appVersion = await readings.appVersion(app, at: Date(timeIntervalSince1970: at))
                            }
                        }
                        note.routes = spans
                    }
                    for a in s.accounts.prefix(4) { limits += await readings.limitsAround(account: a, from: from, to: to) }
                    let load = await readings.macDuring(from: from, to: to)
                    // Readings are thinned out after two weeks. What was found while they were there stays.
                    if !limits.isEmpty { note.limits = limits }
                    if let load, load.covered ?? 0 >= note.load?.covered ?? 0 { note.load = load == RunMac() ? nil : load }
                    batch[i].note = note
                    if now - s.to < 1260 { batch[i].later = s.to + 1260 }
                    await pace.breathe()
                    if Task.isCancelled || ProcessInfo.processInfo.systemUptime >= end { batch.removeSubrange((i + 1)...); break }
                }
                if Task.isCancelled { return true }
                let from = ProcessInfo.processInfo.systemUptime; try await store.join(batch, me: me, now: now, generation: generation)
                let at = ProcessInfo.processInfo.systemUptime; if !waiting { size = Self.together(after: size, max(read, at - from)) }; let busy = Set(these.filter { isBusy($0.at) }.map(\.run))
                for item in batch {
                    let run = item.run; once.insert(run); book.joined += 1; joined[run] = busy.contains(run) ? at + Self.nextPass : calm ? at + 60 : nil
                    if calm { book.rests[run] = at + 60 }
                    if !waiting { book.last[run] = busy.contains(run) ? stops[run].map { UsageStore.JoinBook.Last(at: now, stops: $0) } : nil }
                }
                await pace.breathe()
            }
        }
        return true
    }

    // MARK: Between Macs
    /// What this Mac says of its own runs, after a number that only rises. Numbers, names and ids: no title, email or path is ever in a note.
    public func runNotes(after cursor: Int, book: String?, limit: Int) async throws -> RunNotePage {
        try await prepare(); let db = context.db, id = try await db.get("usage_book") ?? "", after = book == id ? max(0, cursor) : 0, limit = min(1000, max(1, limit))
        let rows = try await db.run("SELECT rev,body FROM run_note WHERE rev>? AND rev>0 ORDER BY rev LIMIT ?", [.int(Int64(after)), .int(Int64(limit))])
        let recent = recentlyJoined(), left = try await db.reading { db in
            let read = try UsageCounter.saved(db, "", "")
            return try (read.failed ?? 0) > 0 || read.filesLeft > 0 || UsageStore.isLeftToJoin(recent, db) || !db.run("SELECT 1 x FROM run_again LIMIT 1").isEmpty
        }
        let whole = try await db.get("run_joined").flatMap(Double.init)
        // Looked at once more on the way out, whatever is in the table.
        let notes = try rows.compactMap { r -> String? in guard let s = r["body"]?.string, let n = try? Wire.decoder().decode(RunNote.self, from: Data(s.utf8)) else { return nil }
            var p = n.plain; if p == n, s.utf8.count <= RunNote.most { return s }; func text() throws -> String { String(decoding: try Wire.encoder().encode(p), as: UTF8.self) }
            if s.utf8.count > RunNote.most { p.misses = nil }; var out = try text()      // the other Mac takes no longer line
            while out.utf8.count > RunNote.most, p.halts?.shorten() == true { out = try text() }
            return out
        }
        return RunNotePage(book: id, notes: notes, next: Int(rows.last?["rev"]?.int ?? Int64(after)), more: rows.count == limit, to: whole.map { Date(timeIntervalSince1970: $0) }, complete: !left)
    }
    public func runNotesCursor(of mac: String) async throws -> (book: String?, cursor: Int) {
        try await prepare(); let r = try await context.db.run("SELECT book,cursor FROM run_peer WHERE mac=?", [.text(mac)]).first; return (r?["book"]?.string, Int(r?["cursor"]?.int ?? 0))
    }
    public func runsHeard(of mac: String) async -> TimeInterval? { await usageCounter().store.joins.heard[mac].map { ProcessInfo.processInfo.systemUptime - $0 } }
    /// From another Mac, so every word is tidied and every figure checked before it is kept. A line that makes no sense is left out and said to be missing.
    public func addRunNotes(_ page: RunNotePage, from mac: String, now: Date) async throws {
        try await prepare(); let c = await usageCounter(); guard mac != c.me else { return }
        let good = page.notes.prefix(1000).compactMap { $0.utf8.count <= RunNote.most ? (try? Wire.decoder().decode(RunNote.self, from: Data($0.utf8)))?.checked(now) : nil }, bad = good.count < page.notes.count
        let book = Clean.label(page.book) ?? "", to = page.more ? nil : page.to.map { min($0, now).timeIntervalSince1970 }, whole = page.complete && !page.more, store = c.store
        try await store.change { db in
            let id = try store.words.id(mac, db)
            for var n in good {
                let run = try store.words.id(n.run, db)
                if let misses = n.misses {
                    n.misses = try misses.filter { try !db.run("SELECT 1 x FROM usage_request WHERE key=? AND run=?", [.int($0.key), .int(run)]).isEmpty }
                    for m in n.misses ?? [] { try store.words.saveMiss(m, db) }
                }
                if let spans = n.routes { try store.saveRoutes(spans, run: run, local: false, now: now, db) }
                try db.run("INSERT OR REPLACE INTO run_note VALUES(?,?,0,?)", [.int(run), .int(id), .text(String(decoding: try Wire.encoder().encode(n), as: UTF8.self))])
                try RunLinks.take(n, run, mac: id, store.words, db)
                try db.run("INSERT INTO run_dirty VALUES(?,1) ON CONFLICT(run) DO UPDATE SET n=n+1", [.int(run)])
            }
            // 2: a line could not be read. It stays out until that Mac starts a new book, so the answer goes on saying that something is missing.
            let was = try db.run("SELECT complete FROM run_peer WHERE mac=? AND book=?", [.text(mac), .text(book)]).first?["complete"]?.int
            try db.run("INSERT INTO run_peer VALUES(?,?,?,?,?) ON CONFLICT(mac) DO UPDATE SET book=excluded.book,cursor=excluded.cursor,at=coalesce(excluded.at,at),complete=excluded.complete", [.text(mac), .text(book), .int(Int64(page.next)), to.map { .real($0) } ?? .null, .int(bad || was == 2 ? 2 : whole ? 1 : 0)])
        }
        if !page.more { store.joins.heard[mac] = ProcessInfo.processInfo.systemUptime }
    }
}
extension RunNote {
    /// nil when it cannot be a run. A figure that cannot be true is left out, which is not the same as 0.
    func checked(_ now: Date) -> RunNote? {
        guard Clean.id(run) == run else { return nil }; var n = plain(now); let most = now.timeIntervalSince1970 + 86400
        func time(_ t: Double?) -> Double? { t.flatMap { $0.isFinite && $0 > 0 && $0 < most ? $0 : nil } }
        func count(_ i: Int?) -> Int? { i.flatMap { (0...1_000_000_000).contains($0) ? $0 : nil } }
        n.chat = RunWord.name(chat, 160); n.parent = RunWord.name(parent, 160); n.ran = min(2, max(0, ran))
        n.started = time(started); n.last = time(last); n.ended = time(ended); n.stopAt = time(stopAt); n.turns = count(turns); n.prompts = count(prompts)
        if let t = n.tools {
            var u = RunTools(used: count(t.used) ?? -1, failed: count(t.failed) ?? -1, filesChanged: count(t.filesChanged), linesAdded: count(t.linesAdded), linesRemoved: count(t.linesRemoved))
            for (k, v) in t.byTool.prefix(RunTally.names + 1) { if let v = count(v) { u.byTool[k, default: 0] += v } }
            n.tools = u.used < 0 || u.failed < 0 ? nil : u
        }
        n.limits = n.limits?.prefix(40).map { l in
            var l = l; l.others = nil
            func share(_ d: Double?) -> Double? { d.flatMap { $0.isFinite && (0...1000).contains($0) ? $0 : nil } }; l.before = share(l.before); l.after = share(l.after); return l
        }
        if var m = n.load {
            func part(_ k: WritableKeyPath<RunMac, Double?>, _ most: Double) { m[keyPath: k] = m[keyPath: k].flatMap { $0.isFinite && $0 >= 0 && $0 <= most ? $0 : nil } }
            part(\.covered, 1); part(\.cpuAverage, 100); part(\.cpuMost, 100); part(\.pressureMost, 100); part(\.heatMost, 100); part(\.swapMostBytes, 1e15); part(\.noRoomSeconds, 1e10)
            m.agentsMost = count(m.agentsMost); n.load = m
        }
        return n
    }
}
