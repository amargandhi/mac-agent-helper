import Foundation
import HelperCore

extension ToolTotal {
    static func base(_ name: String) -> String {
        if let model = ClaudeModel.resolve(name) { return model.name }
        return name.suffix(4).lowercased() == "[1m]" ? String(name.dropLast(4)) : name
    }
    static func read(_ b: UsageBytes, until: Double) -> Self? {
        var chat: String?, start: Int?, usage = -1, bad = false, models: [Model] = []
        func count(_ a: Int, _ e: Int) -> Int {
            guard e - a <= 16 else { bad = true; return 0 }
            var x = 0; for i in a..<e { guard (48...57).contains(b.p[i]) else { bad = true; return 0 }; x = x * 10 + Int(b.p[i] - 48) }
            if x > 1_000_000_000_000_000 { bad = true }; return x
        }
        func dollars(_ a: Int, _ e: Int) -> Double? {
            guard let x = b.number(a, e), x >= 0 else { bad = true; return nil }; return x
        }
        guard b.isWhole({ k, v, e in
            switch k {
            case "type": if b.text(v, e) != "cost-state" { bad = true }
            case "sessionId": chat = b.text(v, e)
            case "startTime": start = count(v, e)
            case "modelUsage": usage = v
            case "totalCostUSD": _ = dollars(v, e)
            case "totalAPIDuration", "totalAPIDurationWithoutRetries", "totalToolDuration", "totalLinesAdded", "totalLinesRemoved", "totalDuration": _ = count(v, e)
            default: break
            }
        }), !bad, let chat, let start, b.each(usage, { name, i, _ in
            var t = UsageTokens(), writes: Int?, short = 0, hour = 0, searches = 0, usd: Double?, output = false
            guard b.each(i, { k, v, e in
                switch k {
                case "inputTokens": t.newInput = count(v, e)
                case "outputTokens": t.output = count(v, e); output = true
                case "thinkingTokens": t.thinking = count(v, e)
                case "cacheReadInputTokens": t.cacheRead = count(v, e)
                case "cacheCreationInputTokens": writes = count(v, e)
                case "cacheCreationEphemeral5mInputTokens": short = count(v, e)
                case "cacheCreationEphemeral1hInputTokens": hour = count(v, e)
                case "webSearchRequests": searches = count(v, e)
                case "costUSD": usd = dollars(v, e)
                default: break
                }
            }), output else { bad = true; return }
            let all = writes ?? short + hour
            t.cacheWrite1h = min(all, hour); t.cacheWrite5m = all - t.cacheWrite1h
            models.append(.init(name: name.text, tokens: t, searches: searches, usd: usd))
        }), !bad else { return nil }
        return Self(chat: chat, began: Date(timeIntervalSince1970: Double(start) / 1000), until: Date(timeIntervalSince1970: until), models: models).checked()
    }
    fileprivate static func sound(_ m: Model) -> Bool {
        let t = m.tokens
        return (TokenKind.allCases.map { t[$0] } + [t.thinking, m.searches]).allSatisfy { (0...1_000_000_000_000_000).contains($0) }
            && t.thinking <= t.output && t.cacheWrite <= 1_000_000_000_000_000 && (m.usd.map { $0.isFinite && $0 >= 0 } ?? true)
    }
    func checked() -> Self? {
        guard let chat = Clean.id(chat), began.timeIntervalSince1970 >= 0, until >= began, !models.isEmpty else { return nil }
        var all: [String: Model] = [:]
        for var m in models {
            guard Self.sound(m), Clean.allowed(m.name), let name = Clean.label(Self.base(m.name)) else { return nil }
            let fast = ClaudeModel.resolve(m.name)?.fast == true || all[name].flatMap { ClaudeModel.resolve($0.name) }?.fast == true
            m.name = fast ? name + "-fast" : name
            if let old = all[name] {
                m.tokens += old.tokens; m.searches += old.searches; m.usd = old.usd.flatMap { a in m.usd.map { a + $0 } }
                guard Self.sound(m) else { return nil }
            }
            all[name] = m
        }
        return Self(chat: chat, began: began, until: until, models: all.values.sorted { $0.name < $1.name })
    }
}

extension UsageStore.Words {
    func put(_ t: ToolTotal, mac: Int64, own: Bool, _ db: isolated Database) throws {
        // A chat's total holds all its use from its start, so after a clear it would bring back what was cleared.
        if own, let cleared = try db.get("records.tokens").flatMap(Double.init), t.began.timeIntervalSince1970 <= cleared { return }
        let chat = try id(t.chat, db), end = t.until.timeIntervalSince1970
        let saved = try db.run("SELECT t.*,m.text modelName FROM usage_total t LEFT JOIN usage_name m ON m.id=t.model WHERE t.chat=?", [.int(chat)])
        if let old = saved.first, let at = old["until"]?.double {
            guard end >= at else { return }
            if end == at {
                if own, let rev = old["rev"]?.int, rev > 0 {
                    if saved.count == t.models.count, saved.allSatisfy({ $0["began"]?.double == t.began.timeIntervalSince1970 && $0["until"]?.double == end }),
                       Set(saved.compactMap(UsageStore.totalModel)) == Set(t.models) { return }
                } else {
                    guard t.models.reduce(Int128(0), { $0 + Int128($1.tokens.output) }) > saved.reduce(Int128(0), { $0 + Int128($1["output"]?.int ?? 0) }) else { return }
                }
            }
        }
        var rev: Int64 = 0
        if own {
            let last = try db.get("usage_total_rev").flatMap(Int64.init) ?? db.run("SELECT max(rev) r FROM usage_total WHERE rev>0").first?["r"]?.int ?? 0
            rev = last + 1; try db.set("usage_total_rev", String(rev))
        }
        if !saved.isEmpty { try db.run("DELETE FROM usage_total WHERE chat=?", [.int(chat)]) }
        for m in t.models {
            let u = m.tokens, counts = [u.newInput, u.cacheRead, u.cacheWrite5m, u.cacheWrite1h, u.output, u.thinking, m.searches]
            var row: [Database.Value] = [.int(chat), .int(try id(m.name, db)), .int(mac), .real(t.began.timeIntervalSince1970), .real(end)]
            row += counts.map { .int(Int64($0)) }; row += [m.usd.map(Database.Value.real) ?? .null, .int(rev)]
            try db.run("INSERT INTO usage_total VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)", row)
        }
    }
}

extension UsageStore {
    static func tokens(_ r: [String: Database.Value]) -> UsageTokens {
        func n(_ k: String) -> Int { Int(r[k]?.int ?? 0) }
        return .init(newInput: n("new_input"), cacheRead: n("cache_read"), cacheWrite5m: n("write_5m"), cacheWrite1h: n("write_1h"), output: n("output"), thinking: n("thinking"))
    }
    static func totalModel(_ r: [String: Database.Value]) -> ToolTotal.Model? {
        guard let name = r["modelName"]?.string, let searches = r["searches"]?.int,
              ["new_input", "cache_read", "write_5m", "write_1h", "output", "thinking"].allSatisfy({ r[$0]?.int != nil }) else { return nil }
        let usd = r["usd"]?.double
        if usd == nil { guard case .null? = r["usd"] else { return nil } }
        let model = ToolTotal.Model(name: name, tokens: tokens(r), searches: Int(searches), usd: usd)
        return ToolTotal.sound(model) ? model : nil
    }

    func totalPage(after: Int, limit: Int) async throws -> (chats: [ToolTotal], next: Int, more: Bool) {
        try await db.reading { db in
            let revs = try db.run("SELECT DISTINCT rev FROM usage_total WHERE rev>? AND typeof(rev)='integer' ORDER BY rev LIMIT ?", [.int(Int64(after)), .int(Int64(limit + 1))]).compactMap { $0["rev"]?.int }
            // Advance even when every row at a revision is damaged.
            let next = revs.prefix(limit).last ?? Int64(after)
            let rows = try db.run("""
                SELECT t.*,c.text name,m.text modelName FROM usage_total t LEFT JOIN usage_name c ON c.id=t.chat LEFT JOIN usage_name m ON m.id=t.model
                WHERE t.rev>? AND t.rev<=? ORDER BY t.rev,m.text
                """, [.int(Int64(after)), .int(next)])
            var chats: [ToolTotal] = []
            let groups = Dictionary(grouping: rows) { $0["rev"]?.int }
            for rev in revs.prefix(limit) {
                guard let group = groups[rev] else { continue }
                let models = group.compactMap(Self.totalModel)
                guard models.count == group.count, let r = group.first, let chat = r["name"]?.string,
                      let began = r["began"]?.double, let until = r["until"]?.double, until.isFinite,
                      group.allSatisfy({ $0["began"]?.double == began && $0["until"]?.double == until && $0["name"]?.string == chat }) else { continue }
                let total = ToolTotal(chat: chat, began: Date(timeIntervalSince1970: began), until: Date(timeIntervalSince1970: until), models: models)
                if let t = total.checked() { chats.append(t) }
            }
            return (chats, Int(next), revs.count > limit)
        }
    }

    struct ExitUse {
        var at: Date, chat: Int64, mac: Int64, app: Int64, model: String, fast: Bool, tokens: UsageTokens
        func group(_ by: UsageGroup?, _ words: Lookup, _ db: isolated Database) throws -> Int64 {
            switch by {
            case .chat: chat
            case .mac: mac
            case .app: app
            case .model: try words.id(model, db)
            case .provider: try words.id(Provider.claude.rawValue, db)
            default: 0 // No evidence for a project or an account.
            }
        }
    }

    /// The chats with a file that has not been read to its end.
    func waitingChats(_ db: isolated Database) throws -> Set<String> {
        var waiting = Set<String>()
        for r in try db.run("SELECT path FROM usage_file WHERE size=-1") {
            guard let path = r["path"]?.string else { continue }
            let parts = path.split(separator: "/")
            if let file = parts.last {
                for suffix in [".jsonl", ".jsonl.zst"] where file.hasSuffix(suffix) { waiting.insert(String(file.dropLast(suffix.count))) }
            }
            for i in parts.indices where i > 0 && parts[i] == "subagents" { waiting.insert(String(parts[i - 1])) }
        }
        return waiting
    }
    /// `since`: where the whole period starts, when these days are only a part of it.
    func outside(_ q: UsageQuery, _ p: UsagePeriod, _ coverage: UsageCoverage, _ now: Date, _ price: Pricer, _ words: Lookup, _ db: isolated Database, adding extra: inout [ExitUse], since: Date? = nil) throws -> UsageOutside? {
        guard (q.account ?? "").isEmpty, (q.project ?? "").isEmpty, q.selectedProviders?.contains(.claude) ?? true else { return nil }
        var args: [Database.Value] = [.real(p.from.timeIntervalSince1970), .real(p.to.timeIntervalSince1970)], filter = ""
        for (k, v) in [("c", q.chat), ("d", q.mac), ("a", q.app)] {
            if let v { filter += " AND \(k).text=?"; args.append(.text(v)) }
        }
        let selected = """
            SELECT t.*,c.text name,m.text modelName,d.text device,a.text app,a.id appID FROM usage_total t
            JOIN usage_name c ON c.id=t.chat JOIN usage_name m ON m.id=t.model JOIN usage_name d ON d.id=t.mac
            JOIN usage_name a ON a.id=coalesce((SELECT app FROM run_fact WHERE run=t.chat AND mac=t.mac),
              (SELECT app FROM run_fact WHERE run=t.chat ORDER BY last DESC LIMIT 1),0)
            WHERE t.until>=? AND t.until<? AND typeof(t.began) IN ('real','integer')\(filter)
            """
        let totals = try db.run(selected + " ORDER BY t.chat,t.model", args)
        guard !totals.isEmpty else { return nil }
        let waiting = try waitingChats(db)
        var lines: [Int64: [String: UsageTokens]] = [:]
        // Chat by chat: sorting all chats together wrote an 11 to 17 MB temporary file on each report. A chat whose hours are added up is read from those.
        let query = if try ProjectTables.isReady(db) {
            """
            WITH split AS MATERIALIZED (SELECT *,first>=began-1 AND last<=until+120
              AND NOT EXISTS (SELECT 1 FROM usage_dirty WHERE hour>first-3600 AND hour<=last)
              AND NOT EXISTS (SELECT 1 FROM usage_work w JOIN usage_dirty d ON d.hour=w.hour WHERE w.chat=x.chat) whole
              FROM (SELECT ?1 chat,?2 began,?3 until,(SELECT min(at) FROM usage_request WHERE chat=?1) first,(SELECT max(at) FROM usage_request WHERE chat=?1) last) x)
            SELECT m.text name,\(Self.sums) FROM (
              SELECT w.model,w.new_input,w.cache_read,w.write_5m,w.write_1h,w.output,w.thinking FROM split c CROSS JOIN usage_work w INDEXED BY usage_work_chat ON w.chat=c.chat WHERE c.whole=1
              UNION ALL
              SELECT r.model,r.new_input,r.cache_read,r.write_5m,r.write_1h,r.output,r.thinking FROM split c CROSS JOIN usage_request r INDEXED BY usage_request_chat ON r.chat=c.chat AND r.at BETWEEN c.began-1 AND c.until+120 WHERE c.whole IS NOT 1
            ) z CROSS JOIN usage_name m ON m.id=z.model GROUP BY z.model
            """
        } else {
            """
            SELECT m.text name,\(Self.sums) FROM usage_request r INDEXED BY usage_request_chat
            CROSS JOIN usage_name m ON m.id=r.model WHERE r.chat=?1 AND r.at BETWEEN ?2-1 AND ?3+120 GROUP BY r.model
            """
        }
        var previous: Int64?, periods: [(Double?, Double?)] = []
        for row in totals {
            guard let chat = row["chat"]?.int, let began = row["began"], let until = row["until"] else { continue }
            if chat != previous { periods.removeAll(keepingCapacity: true); previous = chat }
            let period = (began.double, until.double)
            if periods.contains(where: { $0 == period }) { continue }
            periods.append(period)
            for r in try db.run(query, [.int(chat), began, until]) {
                guard let name = r["name"]?.string else { continue }
                lines[chat, default: [:]][words.model(ToolTotal.base(name)).id, default: .init()] += Self.tokens(r)
            }
        }
        // One exit may list both the base and a deployment. Subtract the requests
        // once from their combined figures, including cache writes of both lengths.
        var exits: [Int64: [String: ToolTotal.Model]] = [:], fastModels: [Int64: Set<String>] = [:]
        let wanted = q.model.map { words.model(ToolTotal.base($0)).id }
        for r in totals {
            guard let chat = r["chat"]?.int, var row = Self.totalModel(r) else { continue }
            let model = words.model(row.name), id = model.id
            if model.fast { fastModels[chat, default: []].insert(id) }
            if let other = exits[chat]?[id] {
                guard row.tokens.total <= Int.max - other.tokens.total, row.searches <= Int.max - other.searches else { return nil }
                row.name = id; row.tokens += other.tokens; row.searches += other.searches
                row.usd = row.usd.flatMap { a in other.usd.map { a + $0 } }
            }
            exits[chat, default: [:]][id] = row
        }
        // An alias, an unknown model or a change from new to cached input must not
        // manufacture use. Compare the entire chat even for a single-model query.
        var conflict = Set<Int64>()
        for (chat, seen) in lines {
            for (model, tokens) in seen where tokens.missing(exits[chat]?[model]?.tokens ?? .init()).total > 0 {
                conflict.insert(chat)
            }
        }
        var pending: [ExitUse] = []
        var out = UsageOutside(), models: [String: UsageFigures] = [:], apps: [String: UsageFigures] = [:], usd: Double? = 0, last: Int64?
        for r in totals {
            guard let chat = r["chat"]?.int, let name = r["name"]?.string, let app = r["app"]?.string, let raw = r["modelName"]?.string,
                  let start = r["began"]?.double, let end = r["until"]?.double, start >= 0, end >= start, end.isFinite else { continue }
            let began = Date(timeIntervalSince1970: start), until = Date(timeIntervalSince1970: end), model = words.model(raw).id
            if let wanted, wanted != model { continue }
            guard let row = exits[chat]?.removeValue(forKey: model) else { continue }
            let first = chat != last; last = chat
            guard !waiting.contains(name), coverage.macs.first(where: { $0.id == r["device"]?.string })?.covers(began, until, now: now) == true else { if first { out.unread += 1 }; continue }
            let whole = row.tokens, t = conflict.contains(chat) ? UsageTokens() : whole.missing(lines[chat]?[model] ?? .init())
            let fast = fastModels[chat]?.contains(model) == true
            let f = UsageFigures(tokens: t, cost: price.cost(t, model: row.name, provider: .claude, at: until, band: 0, fast: fast))
            if began < since ?? p.from {
                guard t.total <= Int.max - out.edgeFigures.tokens.total else { return nil }
                if first { out.edge += 1 }; out.edgeFigures += f; continue
            }
            guard whole.total <= Int.max - out.total.total, row.searches <= Int.max - out.searches else { return nil }
            if first { out.chats += 1 }
            if t.total > 0 {
                pending.append(ExitUse(at: until, chat: chat, mac: r["mac"]?.int ?? 0, app: r["appID"]?.int ?? 0, model: row.name, fast: fast, tokens: t))
            }
            out.total += whole
            out.searches += row.searches; usd = usd.flatMap { sum in row.usd.map { sum + $0 } }
            out.figures += f; models[model, default: .init()] += f; apps[app, default: .init()] += f
        }
        func rows(_ parts: [String: UsageFigures]) -> [UsageRow] {
            let whole = Double(max(1, out.figures.tokens.total))
            return parts.sorted { ($0.value.tokens.total, $1.key) > ($1.value.tokens.total, $0.key) }.map { id, f in
                UsageRow(id: id, title: id.isEmpty ? "\(UsageGroup.app.title) not known" : id, provider: .claude, figures: f, share: Double(f.tokens.total) / whole)
            }
        }
        out.models = rows(models); out.apps = rows(apps); out.toolUSD = out.chats > 0 && usd?.isFinite == true ? usd : nil
        extra = pending
        return out.chats + out.edge + out.unread > 0 ? out : nil
    }
}

private extension UsageTokens {
    func missing(_ t: Self) -> Self {
        let writes = max(0, cacheWrite - t.cacheWrite), hour = min(writes, max(0, cacheWrite1h - t.cacheWrite1h)), reply = max(0, output - t.output)
        return .init(newInput: max(0, newInput - t.newInput), cacheRead: max(0, cacheRead - t.cacheRead), cacheWrite5m: writes - hour, cacheWrite1h: hour, output: reply, thinking: min(reply, max(0, thinking - t.thinking)))
    }
}
