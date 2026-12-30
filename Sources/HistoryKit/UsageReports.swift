import Foundation
import HelperCore

/// Answers "how much, when, by whom" from the hourly sums. An hour cut in two by the range, a day in a half-hour time
/// zone or a new price is read from the requests themselves, so nothing is spread or guessed.
extension UsageStore {
    private struct Piece { var bar: Int, from: Double, to: Double }                          // one price throughout
    struct Sum { var bar: Int, at: Double, provider: Provider?, model: String, effort: String?, fast: Bool?, incomplete: Bool, band: Int, group: Int64, tokens: UsageTokens, requests: Int, seconds: Double? }

    /// Accessed only inside the same reader's isolated transaction. Reuse the last
    /// model breakdown, before pricing, for unchanged bars with the same filters.
    final class ModelCache: @unchecked Sendable {
        private var version: Int64?, writes: Int64?, filter = ""
        fileprivate var kept: [DateInterval: [Sum]] = [:]
        fileprivate func snapshot(_ selection: String, _ db: isolated Database) throws -> [DateInterval: [Sum]] {
            let next = try db.run("PRAGMA data_version").first?["data_version"]?.int
            let local = try db.run("SELECT total_changes() n").first?["n"]?.int
            if next == nil || local == nil || next != version || local != writes || selection != filter { kept = [:] }
            filter = selection
            version = next; writes = local; return kept
        }
    }

    private struct Mode: Hashable { var effort: String?, fast: Bool? }
    private struct Part { var ids = Set<String>(), figures = UsageFigures() }

    /// Requests of hours not added up yet that one answer reads by itself. More of them would take longer than whoever asks will wait.
    static let mostRead = 60_000
    /// Words as numbers, only looked up. One nobody has counted yet gets a number of its own here, below zero.
    final class Lookup { var made: [String: Int64] = [:], known: [String: Int64] = [:]
        private let exact: Set<String>
        private var models: [String: Catalogue.UsageModel] = [:]
        init(_ prices: PriceBook? = nil) { exact = (prices as? CataloguePrices)?.exactModels ?? [] }
        func model(_ raw: String) -> Catalogue.UsageModel {
            if let kept = models[raw] { return kept }
            var value = Catalogue.usageModel(raw, exact: exact)
            // Older helpers sent the cloud provider's spelling. It is read as the same model, without rewriting old requests or their shared keys.
            if !value.known, let alias = ClaudeModel.resolve(raw), alias.name != raw {
                value = Catalogue.usageModel(alias.name, exact: exact); value.fast = value.fast || alias.fast
            }
            models[raw] = value; return value
        }
        /// Only numbers from usage_name enter SQL. Never interpolate a recorded or requested name.
        func modelIDs(_ raw: String, among sql: String, _ args: [Database.Value], _ db: isolated Database) throws -> String {
            if raw.isEmpty { return "0" }
            let wanted = model(raw).id
            let ids = try db.run("SELECT id,text FROM usage_name WHERE id IN (\(sql))", args)
                .compactMap { r in model(r["text"]?.string ?? "").id == wanted ? r["id"]?.int : nil }
            return ids.isEmpty ? "-1" : ids.map(String.init).joined(separator: ",")
        }
        func id(_ s: String, _ db: isolated Database) throws -> Int64 {
            if s.isEmpty { return 0 }; if let i = known[s] ?? made[s] { return i }
            if let i = try db.run("SELECT id FROM usage_name WHERE text=?", [.text(s)]).first?["id"]?.int { known[s] = i; return i }
            made[s] = -Int64(made.count) - 2; return made[s]!
        }
        func word(_ i: Int64) -> String? { made.first { $0.value == i }?.key }
    }
    /// All of it is read in one go. A page from another Mac that lands half way would put its chats in the count and not its tokens.
    /// It is read beside the count, never after it: what the count has not added up yet is read from the requests, or said to be missing.
    func report(_ q: UsageQuery, me: String, prices: PriceBook?, now: Date, coverage: @Sendable (isolated Database) throws -> UsageCoverage) async throws -> UsageReport {
        try await split(at: prices, me: me)
        return try await side.open(db).reading { db in try report(q, prices: prices, coverage: try coverage(db), now: now, Lookup(prices), db) }
    }
    /// Everything that has to be written before an answer can be read.
    func split(at prices: PriceBook?, me: String) async throws {
        if let prices, try await !Set(prices.sizeSteps).isSubset(of: side.open(db).run("SELECT v FROM kv WHERE k='usage_steps'").first?["v"]?.string?.split(separator: ",").compactMap { Int($0) } ?? [200_000, 272_000]) {
            // A model with a new size step. This is done once, and the answer waits for it.
            try await change { db in try use(steps: prices.sizeSteps, db) }; try await sumHours(me: me)
        }
    }
    /// The hours that changed since they were added up, inside this time. `read` are read from the requests, the rest keep the sums there are.
    func dirty(_ a: Date, _ b: Date, _ db: isolated Database) throws -> (read: [Int64], left: [Int64]) {
        let hours = try db.run("SELECT hour FROM usage_dirty WHERE hour>=? AND hour<? ORDER BY hour DESC", [.real(a.timeIntervalSince1970 - 3600), .real(b.timeIntervalSince1970)]).compactMap { $0["hour"]?.int }
        var room = Self.mostRead, read: [Int64] = []
        for h in hours {
            let n = Int(try db.run("SELECT count(*) n FROM (SELECT 1 FROM usage_request WHERE at>=? AND at<? LIMIT ?)", [.int(h), .int(h + 3600), .int(Int64(room + 1))]).first?["n"]?.int ?? 0)
            guard n <= room else { break }; room -= n; read.append(h)
        }
        return (read, Array(hours.dropFirst(read.count)))
    }
    private func report(_ asked: UsageQuery, prices: PriceBook?, coverage: UsageCoverage, now: Date, _ words: Lookup, _ db: isolated Database) throws -> UsageReport {
        var q = asked; try q.normaliseProviders()
        let period = try UsagePeriod(q, now: now), new = try dirty(period.before?.start ?? period.from, period.to, db)
        let names = try filters(q, period, words, db)
        let byRow = q.by.map { $0 != .day && $0 != .hour } ?? false
        let price = Pricer(prices)
        var sums = try self.sums(period.bars, group: byRow ? q.by : nil, who: try account(q, words, db), names, prices, new.read, db, pending: new.left)

        // These are residuals of the latest exit, never invented requests. Recompute
        // on read so a late sub-agent or another Mac displaces its share immediately.
        var extra: [ExitUse] = []
        let detail = try outside(q, period, coverage, now, Pricer(prices), words, db, adding: &extra)
        func addExits(_ exits: [ExitUse], _ bars: [DateInterval], _ group: UsageGroup?, _ db: isolated Database, to sums: inout [Sum]) throws {
            var bar = 0
            for e in exits.sorted(by: { $0.at < $1.at }) {
                while bar < bars.count && bars[bar].end <= e.at { bar += 1 }
                guard bar < bars.count, bars[bar].start <= e.at else { continue }
                sums.append(Sum(bar: bar, at: e.at.timeIntervalSince1970, provider: .claude, model: e.model, effort: nil, fast: e.fast ? true : nil, incomplete: false, band: 0,
                                group: try e.group(group, words, db), tokens: e.tokens, requests: 0, seconds: nil))
            }
        }
        try addExits(extra, period.bars, byRow ? q.by : nil, db, to: &sums)
        var total = UsageFigures(), bars = period.bars.map { UsageBar(from: $0.start, to: $0.end, counted: coverage.covers($0.start, $0.end, now: now)) }, parts = [[Provider: UsageFigures]](repeating: [:], count: bars.count)
        var groups: [Int64: UsageFigures] = [:], lines: [Int64: UsageLine] = [:], whose: [Int64: Set<Provider>] = [:]
        var modes: [Int64: [Mode: Part]] = [:], incomplete = Set<Int64>()
        for s in sums {
            var f = UsageFigures(tokens: s.tokens, cost: price.cost(s.tokens, model: s.model, provider: s.provider, at: Date(timeIntervalSince1970: s.at), band: s.band, fast: s.fast == true), requests: s.requests); f.seconds = s.seconds
            total += f; bars[s.bar].figures += f; if let p = s.provider { parts[s.bar][p, default: .init()] += f }
            guard byRow else { continue }
            var key = s.group
            if q.by == .model {
                let model = words.model(s.model)
                key = try words.id(model.id, db)
                if s.incomplete { incomplete.insert(key) }
                let mode = Mode(effort: model.effort ?? s.effort, fast: s.fast)
                modes[key, default: [:]][mode, default: Part()].ids.insert(s.model)
                modes[key, default: [:]][mode, default: Part()].figures += f
            }
            groups[key, default: .init()] += f
            if q.lines == true { lines[key, default: UsageLine(id: "", bars: bars.count)].add(f, at: s.bar) }
            if let p = s.provider { whose[key, default: []].insert(p) }
        }
        for i in bars.indices { bars[i].parts = Provider.allCases.compactMap { p in parts[i][p].map { .init(provider: p, figures: $0) } } }
        total.chats = try chats(period.from, period.to, names, new.read, db)

        var previous: UsagePrevious?
        // What has no price is said of the time that was asked for, not of the time before it.
        let missing = price.missing.sorted(), gaps = price.gaps
        // Both periods must be fully read and added up, or the comparison would show a rise that never happened.
        if new.left.isEmpty, let b = period.before, coverage.covers(b.start, b.end, now: now), coverage.covers(period.from, period.to, now: now), try reachesBack(to: b.start, during: period, q, words, new.read, db) {
            // Bar by bar only for a chart: each bar is one more stretch to read.
            var f = UsageFigures(), cut = [b]; if q.lines == true { var o = q; (o.range, o.from, o.to, o.by, o.compare) = (.custom, b.start, b.end, period.hourly ? .hour : .day, false); cut = try UsagePeriod(o, now: now).bars }
            var line = UsageLine(id: "", bars: cut.count)
            var earlier = try self.sums(cut, group: nil, who: "account", names, prices, new.read, db)
            var prior = period, exits: [ExitUse] = []
            prior.from = b.start; prior.to = b.end
            _ = try outside(q, prior, coverage, now, Pricer(prices), words, db, adding: &exits)
            try addExits(exits, cut, nil, db, to: &earlier)
            for s in earlier { let g = UsageFigures(tokens: s.tokens, cost: price.cost(s.tokens, model: s.model, provider: s.provider, at: Date(timeIntervalSince1970: s.at), band: s.band, fast: s.fast == true), requests: s.requests); f += g; line.add(g, at: s.bar) }
            f.chats = try chats(b.start, b.end, names, new.read, db); previous = UsagePrevious(from: b.start, to: b.end, figures: f); if q.lines == true { previous?.line = line }
        }
        let whole = Double(max(1, total.tokens.total))
        var rows: [UsageRow] = [], first: [UsageLine] = []
        if byRow, let by = q.by {
            var top = groups.sorted { a, b in
                if a.value.tokens.total != b.value.tokens.total { return a.value.tokens.total > b.value.tokens.total }
                if by == .provider {
                    func rank(_ id: Int64) -> Int { whose[id]?.first.flatMap { Provider.allCases.firstIndex(of: $0) } ?? Int.max }
                    return (rank(a.key), a.key) < (rank(b.key), b.key)
                }
                return a.key < b.key
            }
            // A project somebody made is never left out for being small, or it would look as if it had used nothing. Only folders are.
            if by == .project, top.count > 200 {
                let made = Set(try db.run("SELECT id FROM usage_name WHERE text GLOB 'project/*'").compactMap { $0["id"]?.int })
                top = Array(top.prefix(200)) + top.dropFirst(200).filter { made.contains($0.key) }
            } else { top = Array(top.prefix(200)) }
            rows = try titles(by, top.map(\.key), in: period, words, db).enumerated().map { i, t in
                let (id, f) = top[i]; if i < UsageLine.most, var l = lines[id] { l.id = t.id; first.append(l) }
                var row = UsageRow(id: t.id, title: t.title, detail: t.detail, provider: whose[id]?.count == 1 ? whose[id]!.first : nil, figures: f, share: Double(f.tokens.total) / whole)
                if let parts = modes[id] {
                    if incomplete.contains(id) { row.variantsIncomplete = true }
                    row.variants = parts.map { mode, part in
                        UsageVariant(effort: mode.effort, fast: mode.fast, ids: part.ids.sorted(), figures: part.figures)
                    }.sorted { ($0.effort ?? "", $0.fast?.description ?? "") < ($1.effort ?? "", $1.fast?.description ?? "") }
                    if f.cost.priced == 0 && Catalogue.unlisted[t.id] != nil { row.noPublicPrice = true }
                }
                return row
            }
        } else if q.by != nil {
            let c = try UsagePeriod.calendar(q.zone), style = Date.FormatStyle(locale: Locale(identifier: "en_GB"), calendar: c, timeZone: c.timeZone)
            func title(_ d: Date) -> String { d.formatted(q.by == .day ? style.weekday(.abbreviated).day().month(.abbreviated) : style.day().month(.abbreviated).hour().minute()) }
            // When the clocks go back an hour comes twice. Each says which it is.
            let twice = Dictionary(grouping: bars.map { title($0.from) }) { $0 }.filter { $0.value.count > 1 }
            func zone(_ d: Date) -> String { let m = c.timeZone.secondsFromGMT(for: d) / 60; return String(format: " UTC%@%02d", m < 0 ? "-" : "+", abs(m) / 60) + (m % 60 == 0 ? "" : String(format: ":%02d", abs(m) % 60)) }
            // An hour or a day nobody has counted is left out: 0 there would say that nothing was used.
            rows = bars.reversed().filter { $0.counted || $0.figures.tokens.total > 0 }.map { UsageRow(id: $0.from.ISO8601Format(), title: title($0.from) + (twice[title($0.from)] == nil ? "" : zone($0.from)), figures: $0.figures, share: Double($0.figures.tokens.total) / whole) }
        }
        var out = UsageReport(query: q, from: period.from, to: period.to, zone: try UsagePeriod.calendar(q.zone).timeZone.identifier, hourly: period.hourly, total: total, previous: previous, bars: bars, rows: rows, rowsLeftOut: max(0, groups.count - rows.count), coverage: coverage, unpricedModels: missing, prices: prices?.version)
        out.adding = new.left.isEmpty ? nil : new.left.count; out.unpricedUse = gaps; out.lines = byRow && q.lines == true ? first : nil; out.older = try older(q, period, db)
        let join = names.isEmpty ? "" : " CROSS JOIN usage_request ON usage_request.key=usage_t3.k"
        // Those hours still have the sums from before, so what was found in them since is not in the total yet.
        let waiting = new.left.isEmpty ? "" : " AND CAST(stamp/3600 AS INTEGER)*3600 NOT IN (\(new.left.map(String.init).joined(separator: ",")))"
        let t3 = try db.run("""
            SELECT sum(amount) n,min(stamp) first,max(stamp) last FROM usage_t3\(join)
            WHERE stamp>=? AND stamp<?\(waiting)\(Self.sql(names))
            """, [.real(period.from.timeIntervalSince1970), .real(period.to.timeIntervalSince1970)]).first
        let n = Int(t3?["n"]?.int ?? 0), failed = coverage.macs.contains { $0.t3Failed == true }
        let skipped = coverage.macs.reduce(0) { $0 + min(1_000_000_000, max(0, $1.t3Skipped ?? 0)) }
        if n > 0 || skipped > 0 || failed {
            out.t3 = T3Use(tokens: n, from: t3?["first"]?.double.map { Date(timeIntervalSince1970: $0) },
                           to: t3?["last"]?.double.map { Date(timeIntervalSince1970: $0) }, skipped: skipped, failed: failed)
        }
        out.outside = detail; out.outsideIncluded = detail == nil ? nil : true; return out
    }
    private func older(_ q: UsageQuery, _ p: UsagePeriod, _ db: isolated Database) throws -> Int? {
        guard q.account == nil, q.mac == nil, q.model == nil, q.project == nil, q.chat == nil, try !db.run("SELECT 1 x FROM usage_old LIMIT 1").isEmpty else { return nil }
        let selected = q.selectedProviders ?? []
        let only = selected.isEmpty ? "" : " AND tool IN (\(selected.map { _ in "?" }.joined(separator: ",")))"
        let n = try db.run("""
            SELECT sum(max(0,o-coalesce(n,0))) n FROM (SELECT sum(output) o,(SELECT sum(output) FROM usage_request WHERE run=(SELECT id FROM usage_name WHERE text=h.run) AND at>=?1 AND at<?2) n
              FROM history_usage h WHERE at>=?1 AND at<?2 AND \(HistoryStore.onlyOld("h.run"))\(only) GROUP BY run)
            """, [.real(p.from.timeIntervalSince1970), .real(p.to.timeIntervalSince1970)] + selected.map { .text($0.rawValue) }).first?["n"]?.int ?? 0
        return n > 0 ? Int(n) : nil
    }

    // MARK: Reading sums
    /// Use only the numeric ids from the lookup, just as for a model with several spellings.
    private func providerFilters(_ q: UsageQuery, _ words: Lookup, _ db: isolated Database) throws -> [(column: String, id: Int64)] {
        if let p = q.provider { return [("provider", try words.id(p.rawValue, db))] }
        guard let providers = q.providers else { return [] }
        let ids = try providers.map { String(try words.id($0.rawValue, db)) }
        return [("(provider IN (\(ids.joined(separator: ","))))", 1)]
    }
    /// Conditions on the columns both tables have. A word that was never seen matches nothing.
    func filters(_ q: UsageQuery, _ period: UsagePeriod, _ words: Lookup, _ db: isolated Database) throws -> [(column: String, id: Int64)] {
        var out = try providerFilters(q, words, db)
        for (column, word) in [(try account(q, words, db), q.account), ("mac", q.mac), (ProjectTables.place, try q.project.map { try ProjectNames.word($0, db) }), ("chat", q.chat), (Self.app, q.app)] {
            if let word { out.append((column, try words.id(word, db))) }
        }
        if let raw = q.model {
            // Look up just the model names in these hours. Dirty hours can contain previously unseen ids.
            let ids = try words.modelIDs(raw, among: """
                  SELECT model FROM usage_hour WHERE hour>=?1 AND hour<?2
                  UNION SELECT r.model FROM usage_dirty d CROSS JOIN usage_request r ON r.at>=d.hour AND r.at<d.hour+3600
                    WHERE d.hour>=?1 AND d.hour<?2
                """, [.real((period.before?.start ?? period.from).timeIntervalSince1970 - 3600), .real(period.to.timeIntervalSince1970)], db)
            out.append(("(model IN (\(ids)))", 1))
        }
        return out
    }
    /// Whose the tokens are, by the names of this Mac's list. When nobody can say which Mac did the work, an id that two accounts share is nobody's.
    func account(_ q: UsageQuery, _ words: Lookup, _ db: isolated Database) throws -> String {
        guard let list = q.aliases, !list.isEmpty else { return "account" }
        var out = ""
        for a in list { out += " WHEN mac=\(try words.id(a.mac, db)) AND account=\(try words.id(a.id, db)) THEN \(try words.id(a.account, db))" }
        for (id, group) in Dictionary(grouping: list, by: \.id).sorted(by: { $0.key < $1.key }) {
            let to = Set(group.map(\.account)); out += " WHEN mac=0 AND account=\(try words.id(id, db)) THEN \(to.count == 1 && !list.contains { $0.account == id } ? try words.id(to.first!, db) : 0)"
        }
        return "(CASE\(out) ELSE account END)"
    }
    /// The app belongs to the run. Of a run that went on on another Mac, it is the app there.
    private static let app = "coalesce((SELECT f.app FROM run_fact f WHERE f.run=usage_request.run ORDER BY f.mac=usage_request.mac DESC LIMIT 1),0)"
    /// As in run_use, one span at most per request. A gap between sampled spans
    /// stays unknown. A run's last effort belongs only to the request at that time.
    private static let withSettings = """
        (SELECT r.*, CASE WHEN z.at IS NULL AND NOT EXISTS (SELECT 1 FROM run_route WHERE run=r.run AND ends=1)
          THEN (SELECT effort FROM usage_run WHERE run=r.run AND at=r.at AND model=(SELECT text FROM usage_name WHERE id=r.model))
          ELSE z.effort END effort,
          (z.speed IS NOT NULL OR (z.tier IS NOT NULL AND EXISTS (SELECT 1 FROM usage_name WHERE id=r.provider AND text='codex'))) speed_known
        FROM usage_request r LEFT JOIN run_route z ON z.run=r.run AND z.at=(SELECT max(at) FROM run_route WHERE run=r.run AND at<=r.at)
          AND (z.ends IS NOT 1 OR z.at=r.at OR NOT EXISTS (SELECT 1 FROM run_route WHERE run=r.run AND ends=1 AND at>z.at))) usage_request
        """
    /// The same as in the hours by chat, for the hour that goes on.
    private static let worked = "sum(coalesce((SELECT usage_request.at-max(z.at) FROM usage_request z WHERE z.chat=usage_request.chat AND z.at<=usage_request.at AND (z.at<usage_request.at OR z.key<usage_request.key) AND z.at>=usage_request.at-\(ProjectTables.gap)),0.0))"
    func hasApp(_ f: [(column: String, id: Int64)]) -> Bool { f.contains { $0.column == Self.app } }
    static func sql(_ f: [(column: String, id: Int64)]) -> String { f.map { " AND \($0.column)=\($0.id)" }.joined() }

    func sums(_ bars: [DateInterval], group: UsageGroup?, who: String, _ names: [(column: String, id: Int64)], _ prices: PriceBook?, _ new: [Int64], _ db: isolated Database, pending: [Int64] = []) throws -> [Sum] {
        guard let first = bars.first?.start, let last = bars.last?.end else { return [] }
        let changes = prices?.changes(from: first, to: last).map(\.timeIntervalSince1970).sorted() ?? []
        var pieces: [Piece] = []
        for (i, b) in bars.enumerated() {
            var a = b.start.timeIntervalSince1970; let e = b.end.timeIntervalSince1970
            for c in changes where c > a && c < e { pieces.append(.init(bar: i, from: a, to: c)); a = c }
            if a < e { pieces.append(.init(bar: i, from: a, to: e)) }
        }
        let details = group == .model
        let reuse = details && pending.isEmpty
        let cached = try reuse ? modelCache.snapshot(Self.sql(names), db) : [:]
        var result: [Sum] = []
        // The hours do not know the app. The quarters of the joined runs do.
        let app = group == .app || names.contains { $0.column == Self.app }
        // Nor do they know the chat, and with it the project. The hours by chat do.
        let byChat = group == .chat || group == .project || names.contains { $0.column == "chat" || $0.column == ProjectTables.place }
        let joined = try app && !details ? Self.joined(db) : .all
        let requestsOnly = try joined == .useless || byChat && !app && !ProjectTables.isReady(db)
        let table = app ? Self.quarters(joined) : byChat ? "usage_work" : "usage_hour"
        var whole: [String] = [], edges: [String] = []; let new = Set(new)
        for (n, x) in pieces.enumerated() {
            let a = (x.from / 3600).rounded(.up) * 3600, b = (x.to / 3600).rounded(.down) * 3600
            if details {
                let span = DateInterval(start: Date(timeIntervalSince1970: x.from), end: Date(timeIntervalSince1970: x.to))
                if let hit = cached[span] {
                    for var sum in hit { sum.bar = x.bar; result.append(sum) }
                    continue
                }
                // Only the hours over the reading allowance keep their previous totals.
                var from = x.from
                for hour in pending.reversed() where Double(hour) >= a && Double(hour) < b {
                    let h = Double(hour)
                    if from < h { edges.append("(\(n),\(from),\(h))") }
                    if !requestsOnly { whole.append("(\(n),\(h),\(h + 3600))") }
                    from = h + 3600
                }
                if from < x.to { edges.append("(\(n),\(from),\(x.to))") }
                continue
            }
            if requestsOnly || a >= b { edges.append("(\(n),\(x.from),\(x.to))"); continue }
            // Hours that changed are left out of the saved sums and read from their requests.
            var at = Int64(a); for h in new.filter({ Double($0) >= a && Double($0) < b }).sorted() { if at < h { whole.append("(\(n),\(at),\(h))") }; edges.append("(\(n),\(h),\(h + 3600))"); at = h + 3600 }
            if at < Int64(b) { whole.append("(\(n),\(at),\(Int64(b)))") }; if x.from < a { edges.append("(\(n),\(x.from),\(a))") }; if b < x.to { edges.append("(\(n),\(b),\(x.to))") }
        }
        let by = group == .account ? who : group == .project ? ProjectTables.place : group.map(\.rawValue) ?? "0", timed = byChat && !app, keys = "n,provider,model,fast,band,g" + (details ? ",effort,speed_known" : "")
        func times(_ list: [String]) -> String { "(SELECT column1 n,column2 a,column3 b FROM (VALUES \(list.joined(separator: ",")))) s" }
        func part(_ list: [String], _ table: String, _ time: String, _ count: String, waiting: Bool = false) -> String? {
            let runs = time == "at", by = by == "app" && runs ? Self.app : by, names = runs ? names : names.map { (column: $0.column == Self.app ? "app" : $0.column, id: $0.id) }
            let settings = details ? (runs ? "effort,speed_known," : "NULL effort,NULL speed_known,") : ""
            return list.isEmpty ? nil : "SELECT s.n n,provider,model,fast,band,\(settings)\(by) g,\(count) requests,\(timed ? runs ? Self.worked : "sum(secs)" : "NULL") secs,\(Self.sums) FROM \(waiting ? "\(table) CROSS JOIN \(times(list)) ON" : "\(times(list)) CROSS JOIN \(table) ON") \(time)>=s.a AND \(time)<s.b WHERE 1\(Self.sql(names)) GROUP BY \(keys)"
        }
        // Agents write all the time, so some runs always wait to be joined again. Only theirs are read from the requests.
        let waiting = joined == .some ? part(whole, Self.waiting(from: pieces.map(\.from).min() ?? 0, to: pieces.map(\.to).max() ?? 0), "at", "count(*)", waiting: true) : nil
        let halves = [part(whole, table, "hour", "sum(requests)"), part(edges, details ? Self.withSettings : "usage_request", "at", "count(*)"), waiting].compactMap { $0 }
        guard !halves.isEmpty else { return result }
        let read: [Sum] = try db.run("SELECT x.*,p.text tool,m.text name FROM (\(halves.joined(separator: " UNION ALL "))) x JOIN usage_name p ON p.id=x.provider JOIN usage_name m ON m.id=x.model").map { r in
            func n(_ k: String) -> Int { Int(r[k]?.int ?? 0) }
            let piece = pieces[n("n")], model = r["name"]?.string ?? ""
            let fast = n("fast") != 0 || model.lowercased().contains("-fast") && Catalogue.usageModel(model).fast
            return Sum(bar: piece.bar, at: piece.from, provider: r["tool"]?.string.flatMap(Provider.init(rawValue:)), model: model, effort: RunWord.effort(r["effort"]?.string)?.lowercased(), fast: fast ? true : n("speed_known") != 0 ? false : nil, incomplete: details && r["speed_known"]?.int == nil, band: n("band"), group: r["g"]?.int ?? 0,
                       tokens: UsageTokens(newInput: n("new_input"), cacheRead: n("cache_read"), cacheWrite5m: n("write_5m"), cacheWrite1h: n("write_1h"), output: n("output"), thinking: n("thinking")), requests: n("requests"), seconds: r["secs"]?.double)
        }
        result += read
        if reuse {
            modelCache.kept = [:]
            if result.count <= 4096 && pieces.count <= 4096 {
                let sums = Dictionary(grouping: result, by: \.at)
                for x in pieces where x.to < last.timeIntervalSince1970 || x.to.truncatingRemainder(dividingBy: 3600) == 0 {
                    let span = DateInterval(start: Date(timeIntervalSince1970: x.from), end: Date(timeIntervalSince1970: x.to))
                    modelCache.kept[span] = sums[x.from] ?? []
                }
            }
        }
        return result
    }
    /// How far the joined runs can be used: all of them, all but those that wait to be joined again, or not at all.
    private enum Joined { case all, some, useless }
    private static func joined(_ db: isolated Database) throws -> Joined {
        // After a clear, the joined runs and the requests that were kept can cover different dates.
        if try db.get("records.separate") != nil { return .useless }
        let n = try db.run("SELECT count(*) n FROM (SELECT 1 FROM run_dirty d LEFT JOIN usage_request r INDEXED BY usage_request_run ON r.run=d.run LIMIT \(mostRead + 1))").first?["n"]?.int ?? 0
        return n == 0 ? .all : n > mostRead ? .useless : .some
    }
    /// The requests of the runs that wait, of this time alone, and by their keys: a page of the table is then read once. By time, a long chat goes back and forth between all of them.
    static func waiting(from: Double, to: Double) -> String {
        "(SELECT run waits FROM run_dirty) CROSS JOIN usage_request NOT INDEXED ON usage_request.key IN (SELECT w.key FROM usage_request w INDEXED BY usage_request_run WHERE w.run=waits AND w.at>=\(from) AND w.at<\(to))"
    }
    private static func quarters(_ j: Joined) -> String { "(SELECT p.q hour,p.*,f.app,f.chat FROM run_part p JOIN run_fact f ON f.id=p.fact\(j == .some ? " WHERE f.run NOT IN (SELECT run FROM run_dirty)" : ""))" }
    /// From the hours by chat, and from the requests only where those hours do not say it. `new`: the hours that are read from their requests, as in the sums.
    func chats(_ a: Date, _ b: Date, _ names: [(column: String, id: Int64)], _ new: [Int64], _ db: isolated Database) throws -> Int {
        Int(try db.run("SELECT count(DISTINCT nullif(chat,0)) n FROM (\(chatList("chat", a, b, names, new, db)))").first?["n"]?.int ?? 0)
    }
    /// The same count for each project and folder, in the same time and with the same choice of Mac and account as the report.
    func projectChats(_ q: UsageQuery, now: Date, _ db: isolated Database) throws -> [String: Int] {
        let period = try UsagePeriod(q, now: now), names = try filters(q, period, Lookup(), db), new = try dirty(period.from, period.to, db).read
        let list = try chatList("chat,\(ProjectTables.place) p", period.from, period.to, names, new, db)
        return try db.run("SELECT n.text t,z.n FROM (SELECT p,count(DISTINCT nullif(chat,0)) n FROM (\(list)) GROUP BY p) z JOIN usage_name n ON n.id=z.p").reduce(into: [:]) { if let t = $1["t"]?.string { $0[t] = Int($1["n"]?.int ?? 0) } }
    }
    private func chatList(_ columns: String, _ a: Date, _ b: Date, _ names: [(column: String, id: Int64)], _ new: [Int64], _ db: isolated Database) throws -> String {
        let x = a.timeIntervalSince1970, y = b.timeIntervalSince1970, up = (x / 3600).rounded(.up) * 3600, down = (y / 3600).rounded(.down) * 3600, only = Self.sql(names)
        func asked(_ from: Double, _ to: Double) -> String { "SELECT \(columns) FROM usage_request WHERE at>=\(from) AND at<\(to)\(only)" }
        guard up < down, !names.contains(where: { $0.column == Self.app }), try ProjectTables.isReady(db) else { return asked(x, y) }
        let read = new.filter { Double($0) >= up && Double($0) < down }.sorted()
        var parts = ["SELECT \(columns) FROM usage_work WHERE hour>=\(Int64(up)) AND hour<\(Int64(down))\(read.isEmpty ? "" : " AND hour NOT IN (\(read.map(String.init).joined(separator: ",")))")\(only)"]
        if x < up { parts.append(asked(x, up)) }; if down < y { parts.append(asked(down, y)) }
        // Hours that follow one another are one search.
        var from: Int64?; for (i, h) in read.enumerated() { from = from ?? h; if i + 1 == read.count || read[i + 1] != h + 3600 { parts.append(asked(Double(from!), Double(h + 3600))); from = nil } }
        // SQLite joins at most 500 questions into one.
        guard parts.count < 400 else { return asked(x, y) }
        return parts.joined(separator: " UNION ")
    }
    /// Claude Code deletes old chats, so when a tool's records start after the earlier period began, that period is not whole.
    private func reachesBack(to d: Date, during p: UsagePeriod, _ q: UsageQuery, _ words: Lookup, _ new: [Int64], _ db: isolated Database) throws -> Bool {
        let only = try Self.sql(providerFilters(q, words, db))
        var hours = "SELECT provider,hour FROM usage_hour WHERE hour<?1\(only)"
        // When the comparison is possible, every changed hour in the period is read from requests.
        // A newly seen provider must have the same effect before and after its first hourly sum.
        if let first = new.min() {
            hours += """
                 AND hour NOT IN (SELECT hour FROM usage_dirty WHERE hour>=\(first) AND hour<?1)
                UNION ALL SELECT provider,hour FROM usage_dirty CROSS JOIN usage_request ON at>=hour AND at<hour+3600
                WHERE hour>=\(first) AND hour<?1\(only)
                """
        }
        let end = p.to.timeIntervalSince1970, edge = (end / 3600).rounded(.down) * 3600
        var args: [Database.Value] = [.real(edge), .real(d.timeIntervalSince1970 + 86400)]
        if edge < end {
            // A provider first seen later in the same hour is outside this comparison.
            hours += " UNION ALL SELECT provider,?1 hour FROM usage_request WHERE at>=?1 AND at<?3\(only)"
            args.append(.real(end))
        }
        return try db.run("SELECT 1 x FROM (\(hours)) GROUP BY provider HAVING min(hour)>?2 LIMIT 1", args).isEmpty
    }

    private func titles(_ by: UsageGroup, _ ids: [Int64], in p: UsagePeriod, _ words: Lookup, _ db: isolated Database) throws -> [(id: String, title: String, detail: String?)] {
        var out: [(String, String, String?)] = []
        for id in ids {
            let word = id == 0 ? "" : try words.word(id) ?? db.run("SELECT text FROM usage_name WHERE id=?", [.int(id)]).first?["text"]?.string ?? ""
            guard !word.isEmpty else { out.append(("", by == .project ? "No project" : "\(by.title) not known", nil)); continue }
            switch by {
            case .project: out.append((word, try ProjectNames.title(word, db), nil))
            case .provider: out.append((word, Provider(rawValue: word)?.title ?? word, nil))
            case .chat:
                // The title stays on the Mac the chat is on; another Mac's chat shows its project and id.
                // Every project it worked in during this time, most used first.
                let projects = try db.run("SELECT n.text t FROM (SELECT \(ProjectTables.place) project FROM usage_request WHERE chat=? AND at>=? AND at<? AND project<>0) r JOIN usage_name n ON n.id=r.project GROUP BY r.project ORDER BY count(*) DESC,t", [.int(id), .real(p.from.timeIntervalSince1970), .real(p.to.timeIntervalSince1970)]).compactMap { try $0["t"]?.string.map { try ProjectNames.title($0, db) } }
                out.append((word, try RunTitles.find([word], db)[word] ?? "Chat \(word.prefix(8))", projects.isEmpty ? nil : projects.prefix(3).joined(separator: ", ") + (projects.count > 3 ? " and \(projects.count - 3) more" : "")))
            default: out.append((word, word, nil))
            }
        }
        return out
    }
}

/// Looks each price up once.
final class Pricer {
    private struct Ask: Hashable { var model: String, provider: Provider, at: Date, band: Int }
    private let book: PriceBook?; private var kept: [Ask: [Double?]] = [:], use: [String: UnpricedUse] = [:]
    var missing: [String] { use.keys.map { $0.isEmpty ? "unknown" : $0 } }; var gaps: [UnpricedUse] { use.sorted { $0.key < $1.key }.map(\.value) }
    init(_ b: PriceBook?) { book = b }
    private func miss(_ model: String, _ p: Provider?, _ kinds: [TokenKind], _ at: Date, _ n: Int) {
        var u = use[model] ?? .init(model: model, provider: p, kinds: [], from: at, to: at, tokens: 0)
        for k in kinds where !u.kinds.contains(k) { u.kinds.append(k) }; u.from = min(u.from, at); u.to = max(u.to, at); u.tokens += n; use[model] = u
    }
    func cost(_ t: UsageTokens, model: String, provider: Provider?, at: Date, band: Int, fast: Bool) -> UsageCost {
        guard t.total > 0 else { return .init() }
        guard let book, let provider, !model.isEmpty else { miss(model, provider, TokenKind.allCases.filter { t[$0] > 0 }, at, t.total); return .init(unpriced: t.total, savedByCache: t.cacheRead + t.cacheWrite == 0 ? 0 : nil) }
        let ask = Ask(model: model, provider: provider, at: at, band: band)
        // Codex and Antigravity give a write count without a duration. Never charge it as a five-minute write.
        let rates: [Double?]
        if let k = kept[ask] { rates = k } else {
            var r = book.rates(model: model, provider: provider, at: at, inputTokens: band + 1)
            if r.allSatisfy({ $0 == nil }), let alias = ClaudeModel.resolve(model), alias.name != model {
                r = book.rates(model: alias.name, provider: provider, at: at, inputTokens: band + 1)
            }
            if provider == .codex || provider == .antigravity { r[2] = nil }
            rates = r; kept[ask] = r
        }
        var c = UsageCost(), usd = 0.0, saved = 0.0, sure = true; let input = rates[0]
        for (k, rate) in zip(TokenKind.allCases, rates) where t[k] > 0 {
            guard let rate else { c.unpriced += t[k]; miss(model, provider, [k], at, t[k]); if k != .output { sure = false }; continue }
            c.priced += t[k]; usd += Double(t[k]) * rate / 1e6
            if k != .newInput, k != .output { if let input { saved += Double(t[k]) * (input - rate) / 1e6 } else { sure = false } }
        }
        return UsageCost(usd: usd, priced: c.priced, unpriced: c.unpriced, fast: (fast || (model.contains("fast") && ClaudeModel.resolve(model)?.fast == true)) ? c.priced : 0, savedByCache: t.cacheRead + t.cacheWrite == 0 ? 0 : sure ? saved : nil)
    }
}
