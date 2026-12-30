import Foundation
import HelperCore

private func utc(_ date: Date) -> Int { Int(floor(date.timeIntervalSince1970 / 86400)) }
private func midnight(_ day: Int) -> Date { Date(timeIntervalSince1970: Double(day) * 86400) }
private func days(_ seconds: Double) -> Int { Int(min(28, max(1, (seconds / 86400).rounded()))) }
private typealias Row = [String: Database.Value]

private let sumDay = """
    INSERT INTO change_sum
    SELECT ?1,run,model,band,fast,min(chat),min(provider),max(run<>chat),count(*),sum(min(output,20000)),sum(prev IS NOT NULL),
     sum(CASE WHEN prev IS NULL THEN 0 ELSE min(100000,max(0,ctx-prev)) END),
     sum(min(400000,new_input+0.1*cache_read+5.0*output+CASE WHEN coalesce(gap,1e9)<still THEN writes ELSE 0 END)),
     sum(new_input+0.1*cache_read+5.0*output+writes),
     sum(coalesce(prev,0)>20000 AND ctx<0.7*coalesce(prev,0)),sum(coalesce(prev,0)>20000 AND coalesce(gap,1e9)<still),
     sum(coalesce(prev,0)>20000 AND ctx>=0.7*coalesce(prev,0) AND cache_read<0.5*coalesce(prev,0) AND coalesce(gap,1e9)<still),
     max(CASE WHEN prev IS NULL THEN ctx END)
    FROM (SELECT *,lag(ctx) OVER w prev,at-lag(at) OVER w gap,CASE WHEN run<>chat THEN 300 ELSE 3600 END still,CASE WHEN ctx<60000 THEN 0 WHEN ctx<150000 THEN 1 WHEN ctx<300000 THEN 2 ELSE 3 END band
          FROM (SELECT run,chat,model,provider,fast<>0 fast,at,key,new_input,cache_read,output,1.25*write_5m+2.0*write_1h writes,new_input+cache_read+write_5m+write_1h ctx
                FROM usage_request WHERE at>=(?1-1)*86400.0 AND at<(?1+1)*86400.0 AND run<>0) WINDOW w AS (PARTITION BY run ORDER BY at,key)) q
    WHERE at>=?1*86400.0 GROUP BY run,model,fast,band
    """

// A day depends on its own requests and the previous day's lag. Remove only the
// completion marks, in the same transaction as the correction. A batch of writes
// to the same day then costs just the indexed lookups after the first one.
private func watchDays(_ db: isolated Database) throws {
    guard try db.run("""
        SELECT name FROM sqlite_master WHERE type='trigger' AND tbl_name='usage_request'
          AND name IN ('change_insert','change_update','change_delete')
        """).count != 3 else { return }
    // A count saved by an earlier helper cannot establish that the figures are current.
    try db.run("DELETE FROM change_day")
    func invalidate(_ row: String) -> String {
        let at = "\(row).at", whole = "CAST(\(at)/86400.0 AS INTEGER)"
        let day = "(\(whole) - (\(at)<\(whole)*86400.0))"
        return "DELETE FROM change_day WHERE day BETWEEN \(day) AND \(day)+1;"
    }
    try db.run("CREATE TRIGGER IF NOT EXISTS change_insert AFTER INSERT ON usage_request BEGIN \(invalidate("new")) END")
    try db.run("CREATE TRIGGER IF NOT EXISTS change_delete AFTER DELETE ON usage_request BEGIN \(invalidate("old")) END")
    try db.run("""
        CREATE TRIGGER IF NOT EXISTS change_update AFTER UPDATE OF
          key,at,provider,model,chat,run,fast,new_input,cache_read,write_5m,write_1h,output ON usage_request
        BEGIN \(invalidate("old")) \(invalidate("new")) END
        """)
}

private func fill(_ span: Range<Int>, until: ContinuousClock.Instant, _ db: Database) async throws {
    let done = try await db.atomically { db in
        try db.run("""
            CREATE TABLE IF NOT EXISTS change_sum(day INTEGER NOT NULL, run INTEGER NOT NULL, model INTEGER NOT NULL, band INTEGER NOT NULL, fast INTEGER NOT NULL, chat INTEGER NOT NULL, provider INTEGER NOT NULL, sub INTEGER NOT NULL,
              requests INTEGER NOT NULL, output REAL NOT NULL, later INTEGER NOT NULL, added REAL NOT NULL, step REAL NOT NULL, cost REAL NOT NULL, shortened INTEGER NOT NULL, warm INTEGER NOT NULL, lost INTEGER NOT NULL, first INTEGER, PRIMARY KEY(day,run,model,fast,band)) WITHOUT ROWID
            """)
        try db.run("CREATE INDEX IF NOT EXISTS change_sum_run ON change_sum(run,day)")
        try db.run("CREATE TABLE IF NOT EXISTS change_day(day INTEGER PRIMARY KEY, n INTEGER NOT NULL)")
        try db.run("""
            CREATE TABLE IF NOT EXISTS change_note(at REAL NOT NULL, model TEXT NOT NULL, before_model TEXT NOT NULL, measure TEXT NOT NULL, code TEXT NOT NULL, ratio REAL, low REAL, high REAL, day REAL, PRIMARY KEY(model,before_model,measure,code,at)) WITHOUT ROWID
            """)
        // A write can arrive while daily findings are being calculated off the
        // writer. Count withdrawals of completed days, not individual requests.
        try db.run("INSERT OR IGNORE INTO kv VALUES('change.revision','0')")
        try db.run("""
            CREATE TRIGGER IF NOT EXISTS change_withdrawn AFTER DELETE ON change_day
            BEGIN UPDATE kv SET v=v+1 WHERE k='change.revision'; END
            """)
        try watchDays(db)
        return try valid(span, db)
    }
    for day in span.reversed() where !done.contains(day) {
        guard !Task.isCancelled, ContinuousClock.now < until else { break }
        try await db.atomically { db in
            let d = Database.Value.int(Int64(day))
            guard try db.run("SELECT 1 FROM change_day WHERE day=? AND n>=0", [d]).isEmpty else { return }
            try db.run("DELETE FROM change_sum WHERE day=?", [d])
            let n = try db.run("SELECT count(*) n FROM usage_request WHERE at>=?1*86400.0 AND at<(?1+1)*86400.0", [d]).first!["n"]!
            if n.int != 0 { try db.run(sumDay, [d]) }
            try db.run("INSERT OR REPLACE INTO change_day VALUES(?,?)", [d, n])
        }
    }
}

// Recheck in the reader's snapshot. A write after fill may already have withdrawn a mark.
private func valid(_ span: Range<Int>, _ db: isolated Database) throws -> Set<Int> {
    let bounds: [Database.Value] = [.int(Int64(span.lowerBound)), .int(Int64(span.upperBound))]
    return Set(try db.run("SELECT day FROM change_day WHERE day>=? AND day<? AND n>=0", bounds).map { Int($0["day"]!.int!) })
}

extension HistoryEngine: ChangeReading {
    public func change(_ ask: ChangeAsk, now: Date, limit: Double) async throws -> ChangeReport? {
        try await prepare()
        let end = utc(now)+1, span = (end-days(ask.since)-56)..<end
        try await fill(span, until: .now.advanced(by: .seconds(max(0, limit))), context.db)
        let reader = try await usageCounter().store.side.open(context.db)
        let work = try await reader.reading { db in
            try Comparison(ask, now, span, valid(span, db), routes(db), db)
        }
        return work?.report()
    }

    public func noteChanges(now: Date) async throws -> [ChangeNote] {
        try await prepare()
        let db = context.db, today = utc(now), end = today+1, span = (end-63)..<end
        guard try await db.get("change_checked") != String(today) else { return [] }
        try await fill(span, until: .now.advanced(by: .seconds(5)), db)
        let reader = try await usageCounter().store.side.open(db)
        let work: (comparisons: [Comparison], revision: String?)? = try await reader.reading { db in
            let good = try valid(span, db)
            guard good.isSuperset(of: (end-14)..<end) else { return nil }
            let route = try routes(db)
            let models = try db.run("""
                SELECT m.text FROM change_sum s JOIN usage_name m ON m.id=s.model
                WHERE day>=? AND day<? AND s.model<>0 GROUP BY s.model HAVING count(DISTINCT chat)>=10
                ORDER BY sum(requests) DESC,s.model LIMIT 6
                """, [.int(Int64(end-7)), .int(Int64(end))])
            let comparisons = try models.compactMap { try Comparison(ChangeAsk(model: $0["text"]!.string!), now, span, good, route, db) }
            return (comparisons, try db.get("change.revision"))
        }
        let reports = work?.comparisons.map { $0.report() }
        return try await db.atomically { db in
            guard try db.get("change_checked") != String(today) else { return [] }
            if let work, try db.get("change.revision") != work.revision { return [] }
            for table in ["change_sum","change_day"] { try db.run("DELETE FROM \(table) WHERE day<?", [.int(Int64(today-120))]) }
            guard let reports, !Task.isCancelled, reports.allSatisfy({ $0.before.readWhole && $0.after.readWhole }) else { return [] }
            var notes: [ChangeNote] = []
            let t = now.timeIntervalSince1970
            for r in reports {
                for m in r.measures where m.code == .more || m.code == .less {
                    guard let ratio = m.ratio, let low = m.low, let high = m.high else { continue }
                    let key: [Database.Value] = [.text(r.after.model), .text(r.before.model), .text(m.measure.rawValue), .text(m.code.rawValue)]
                    guard try db.run("SELECT 1 FROM change_note WHERE model=? AND before_model=? AND measure=? AND code=? AND at>? LIMIT 1", key + [.real(t-14*86400)]).isEmpty else { continue }
                    let day = r.day.map { Database.Value.real($0.timeIntervalSince1970) } ?? .null
                    try db.run("INSERT INTO change_note VALUES(?,?,?,?,?,?,?,?,?)", [.real(t)] + key + [.real(ratio), .real(low), .real(high), day])
                    notes.append(.init(at: now, model: r.after.model, beforeModel: r.before.model, measure: m.measure, code: m.code, ratio: ratio, low: low, high: high, day: r.day))
                }
            }
            try db.set("change_checked", String(today))
            return notes
        }
    }
}

private func routes(_ db: isolated Database) throws -> Bool {
    try !db.run("SELECT 1 FROM sqlite_master WHERE type='table' AND name='run_route'").isEmpty
}

private func family(_ name: String) -> String {
    name.split(separator: "-").filter { !$0.allSatisfy { $0.isNumber || $0 == "." } }.joined(separator: "-")
}

private struct Stratum: Hashable {
    let effort, app: String?
    let fast: Bool, sub, band: Int
}

private struct Sum: Sendable {
    let day, start, stratum, rest, task: Int                    // app is in rest only: with it in the like cases, 9 of 21 quiet weeks could still be compared and the drift not learned
    let chat, run, model, provider: Int64
    let effort, app, version: String?
    let fast, sub: Bool, requests, later, shortened, warm, lost: Int
    let output, added, step, cost: Double, first: Double?

    var speed: String? { fast ? "fast" : "normal" }

    init(_ r: Row, _ ids: inout [Stratum: Int]) {
        func n(_ key: String) -> Int { Int(r[key]!.int!) }
        func id(_ key: Stratum) -> Int {
            if let i = ids[key] { return i }
            let i = ids.count; ids[key] = i; return i
        }
        day = n("day"); start = Int(r["start"]?.int ?? r["day"]!.int!)
        chat = r["chat"]!.int!; run = r["run"]!.int!; model = r["model"]!.int!; provider = r["provider"]!.int!
        effort = r["effort"]?.string; app = r["app"]?.string; version = r["version"]?.string
        fast = n("fast") != 0; sub = n("sub") == 1; requests = n("requests"); later = n("later")
        shortened = n("shortened"); warm = n("warm"); lost = n("lost")
        output = r["output"]!.double!; added = r["added"]!.double!; step = r["step"]!.double!; cost = r["cost"]!.double!; first = r["initial"]?.double
        stratum = id(.init(effort: effort, app: nil, fast: fast, sub: n("sub"), band: n("band")))
        rest = id(.init(effort: effort, app: app ?? "", fast: fast, sub: n("sub"), band: n("band")))
        task = sub ? id(.init(effort: effort, app: nil, fast: fast, sub: 1, band: -1)) : 0
    }
}

private struct Comparison: Sendable {
    let at: Date, provider: String, current, old, providerID: Int64, name, prior: String
    let names: [Int64: String]
    let before, after: Range<Int>, good: Set<Int>, rows: [Sum], notes: [ChangeNote]

    init?(_ ask: ChangeAsk, _ now: Date, _ span: Range<Int>, _ valid: Set<Int>, _ route: Bool, _ db: isolated Database) throws {
        func model(_ name: String, _ db: isolated Database) throws -> Int64? {
            try db.run("SELECT id FROM usage_name WHERE text=? AND id<>0", [.text(name)]).first?["id"]?.int
        }
        guard let m = try model(ask.model, db) else { return nil }
        let cut = span.upperBound-days(ask.since), lo = cut-days(ask.against)
        at = now; name = ask.model; current = m; before = lo..<cut; after = cut..<span.upperBound; good = valid
        let p = try db.run("""
            SELECT n.id,n.text FROM usage_name n WHERE n.id=coalesce(
              (SELECT provider FROM change_sum JOIN change_day USING(day) WHERE model=?1 AND day<?2 AND n>=0 ORDER BY day DESC LIMIT 1),
              (SELECT provider FROM usage_request WHERE model=?1 AND at<?2*86400.0 ORDER BY at DESC LIMIT 1))
            """, [.int(m), .int(Int64(span.upperBound))]).first
        let pid = p?["id"]?.int ?? 0
        providerID = pid; provider = p?["text"]?.string ?? ""
        let usable = valid.isEmpty ? "NULL" : valid.sorted().map(String.init).joined(separator: ",")
        if let explicit = ask.beforeModel {
            guard let id = try model(explicit, db) else { return nil }
            old = id; prior = explicit
        } else {
            let candidates = try db.run("""
                SELECT model,n.text,count(DISTINCT chat) chats FROM change_sum s JOIN usage_name n ON n.id=s.model
                WHERE provider=? AND day>=? AND day<? AND day IN (\(usable))
                GROUP BY model ORDER BY sum(requests) DESC,model
                """, [.int(pid), .int(Int64(lo)), .int(Int64(cut))])
            let same = candidates.contains { $0["model"]?.int == m && $0["chats"]!.int! >= 10 }
            let match = same ? nil : candidates.first { family($0["text"]!.string!) == family(ask.model) }
            old = match?["model"]?.int ?? m; prior = match?["text"]?.string ?? ask.model
        }
        let app = route ? "(SELECT nullif(app,'') FROM run_route WHERE run=s.run ORDER BY at DESC LIMIT 1)" : "NULL"
        let effort = route ? UsageStore.groupedEffort : "nullif(u.effort,'')"
        var ids: [Stratum: Int] = [:], models: [Int64: String] = [:]
        // Runs can resume across a gap of several days. Resolve the true start
        // through the (run,at) index so an older correction cannot leave a second
        // first step, or make a task appear to have begun on the other side.
        rows = try db.run("""
            SELECT s.*,n.text,\(effort) effort,u.version,coalesce(\(app),a.text) app,
                   CASE WHEN s.day>=?3 AND s.model IN (?1,?2) AND s.first IS NOT NULL AND s.sub=0 AND NOT EXISTS
                     (SELECT 1 FROM usage_request o WHERE o.run=s.run AND o.at<(s.day-1)*86400.0) THEN s.first END initial,
                   CASE WHEN s.sub=1 AND s.model IN (?1,?2) THEN
                     (SELECT CAST(min(o.at)/86400.0 AS INTEGER) FROM usage_request o WHERE o.run=s.run) END start
            FROM change_sum s LEFT JOIN usage_name n ON n.id=s.model LEFT JOIN usage_run u ON u.run=s.run
            LEFT JOIN usage_name a ON a.id=nullif((SELECT f.app FROM run_fact f WHERE f.run=s.run LIMIT 1),0)
            WHERE s.day IN (\(usable)) AND (s.model=?1 OR (s.day>=?3 AND (s.model=?2 OR s.provider=?4)))
            ORDER BY s.day,s.run,s.model,s.fast,s.band
            """, [.int(old), .int(m), .int(Int64(lo)), .int(pid)]).map {
                let r = Sum($0, &ids)
                if models[r.model] == nil { models[r.model] = $0["text"]?.string ?? "" }
                return r
            }
        names = models
        notes = try db.run("""
            SELECT * FROM change_note WHERE model=? AND at>=? AND at<=? ORDER BY at DESC,measure LIMIT 20
            """, [.text(ask.model), .real(now.timeIntervalSince1970-60*86400), .real(now.timeIntervalSince1970)]).compactMap { r in
                guard let measure = ChangeMeasure(rawValue: r["measure"]!.string!), let code = ChangeCode(rawValue: r["code"]!.string!),
                      let ratio = r["ratio"]?.double, let low = r["low"]?.double, let high = r["high"]?.double else { return nil }
                return ChangeNote(at: Date(timeIntervalSince1970: r["at"]!.double!), model: ask.model, beforeModel: r["before_model"]!.string!,
                                  measure: measure, code: code, ratio: ratio, low: low, high: high, day: r["day"]?.double.map(Date.init(timeIntervalSince1970:)))
            }
    }

    func report() -> ChangeReport {
        let b = rows.filter { $0.model == old && before.contains($0.day) }, a = rows.filter { $0.model == current && after.contains($0.day) }
        let length = after.count, cut = after.lowerBound
        let unknown = b.contains { $0.effort == nil } || a.contains { $0.effort == nil }
        var estimates: [ChangeMeasure: ChangeEstimate] = [:], includeUnknown = Set<ChangeMeasure>()
        for m in ChangeMeasure.allCases {
            let e = estimate(m, b, a, before.lowerBound, cut, false)
            if ChangeMath.result(m, e, past: []).code == .notEnoughRead {
                includeUnknown.insert(m)
                estimates[m] = unknown ? estimate(m, b, a, before.lowerBound, cut, true) : e
            } else { estimates[m] = e }
        }
        let history = rows.filter { $0.model == old && $0.day < cut }
        var past: [ChangeMeasure: [ChangeEstimate]] = [:]
        for end in stride(from: cut, through: cut-56+2*length, by: -max(1,length/2)).prefix(12) {
            let start = end-2*length, middle = end-length
            guard good.isSuperset(of: start..<end) else { continue }
            let pair = history.filter { (start..<end).contains($0.day) }
            let left = pair.filter { $0.day < middle }, right = pair.filter { $0.day >= middle }
            for m in ChangeMeasure.allCases where estimates[m] != nil {
                if let e = estimate(m, left, right, start, middle, includeUnknown.contains(m)), min(e.chatsBefore,e.chatsAfter) >= 10, min(e.shareBefore,e.shareAfter) >= 0.4 {
                    past[m, default: []].append(e)
                }
            }
        }
        let measures = ChangeMeasure.allCases.map { m in
            var result = ChangeMath.result(m, estimates[m], past: past[m] ?? [])
            if includeUnknown.contains(m) { result.effort = "with_unknown" }
            return result
        }
        var day: Date?
        if measures.contains(where: { $0.measure == .step && ($0.code == .more || $0.code == .less) }) {
            var points: [(day: Int, estimate: ChangeEstimate)] = []
            for d in before.lowerBound..<after.upperBound {
                let right = (d < cut ? b : a).filter { $0.day == d }
                if !right.isEmpty, let e = estimate(.step, b.filter { $0.day != d }, right, before.lowerBound, d, includeUnknown.contains(.step)) { points.append((d,e)) }
            }
            day = ChangeMath.splitDay(points).map(midnight)
        }
        let providerRows = rows.filter { $0.provider == providerID && $0.day >= before.lowerBound }
        var report = ChangeReport(at: at, provider: provider, before: side(prior,before,b), after: side(name,after,a), measures: measures,
                                  parts: parts(b,a), day: day, beside: beside(), noted: notes)
        report.providerParts = parts(providerRows.filter { $0.day < cut }, providerRows.filter { $0.day >= cut }, names)
        report.choices = choices(providerRows, cut, names)
        return report
    }

    func side(_ model: String, _ span: Range<Int>, _ sums: [Sum]) -> ChangeSide {
        func total(_ key: KeyPath<Sum,Int>) -> Double { Double(sums.reduce(0) { $0 + $1[keyPath: key] }) }
        let n = total(\.requests), warm = total(\.warm), first = sums.compactMap { $0.sub ? nil : $0.first }.sorted()
        var side = ChangeSide(model: model, from: midnight(span.lowerBound), to: midnight(span.upperBound), chats: Set(sums.map(\.chat)).count,
                              runs: Set(sums.map(\.run)).count, requests: Int(n), readWhole: good.isSuperset(of: span))
        if n > 0 {
            side.shortened = 1000 * total(\.shortened) / n
            side.noEffort = Double(sums.reduce(0) { $0 + ($1.effort == nil ? $1.requests : 0) }) / n
        }
        if warm > 0 { side.lostCache = 1000 * total(\.lost) / warm }
        if !first.isEmpty { side.firstSize = (first[(first.count-1)/2] + first[first.count/2])/2 }
        return side
    }

    func beside() -> [ChangeBeside] {
        let span = before.lowerBound..<after.upperBound
        var out: [ChangeBeside] = []
        let selected = rows.filter { span.contains($0.day) && $0.provider == providerID && ($0.model == old || $0.model == current) }
        if old != current, let d = selected.first(where: { $0.model == current })?.day {
            out.append(.init(kind: "model", value: name, day: midnight(d)))
        }
        var totals = [0,0]
        for r in selected { totals[r.day < after.lowerBound ? 0 : 1] += r.requests }
        let fields: [(String,KeyPath<Sum,String?>)] = [("effort",\.effort),("speed",\.speed),("app",\.app),("version",\.version)]
        for (kind,key) in fields {
            var counts: [String: [Int]] = [:], first: [String: Int] = [:]
            for r in selected {
                guard let value = r[keyPath: key], !value.isEmpty else { continue }
                counts[value, default: [0,0]][r.day < after.lowerBound ? 0 : 1] += r.requests
                if first[value] == nil { first[value] = r.day }
            }
            for (value,c) in counts {
                let b = Double(c[0])/Double(max(1,totals[0])), a = Double(c[1])/Double(max(1,totals[1]))
                guard abs(a-b) >= 0.2-1e-12 || (c[0] == 0 && a >= 0.05) else { continue }
                out.append(.init(kind: kind, value: kind == "effort" ? value : Text.safe(value, max: 40), day: midnight(first[value]!),
                                 shareBefore: totals[0] == 0 ? nil : b, shareAfter: totals[1] == 0 ? nil : a))
            }
        }
        for offer in LimitOffer.known where offer.provider == provider {
            for (kind,date) in [("offer_start",offer.from),("offer_end",offer.to)] where span.contains(utc(date)) {
                out.append(.init(kind: kind, value: offer.id, day: midnight(utc(date))))
            }
        }
        return Array(out.sorted { ($0.day,$0.kind,$0.value) < ($1.day,$1.kind,$1.value) }.prefix(20))
    }
}

private func parts(_ b: [Sum], _ a: [Sum], _ names: [Int64: String] = [:]) -> ChangeParts? {
    var families: [String: Int] = [:], efforts: [String: Int] = [:]
    var models: [Int64: Int] = [:]
    for id in names.keys.sorted() {
        let key = family(names[id]!)
        if families[key] == nil { families[key] = families.count }
        models[id] = families[key]!
    }
    func costs(_ rows: [Sum]) -> [[Int]: (count: Double, sum: Double)] {
        var out: [[Int]: (count: Double, sum: Double)] = [:]
        for r in rows {
            let effort = r.effort ?? ""
            if efforts[effort] == nil { efforts[effort] = efforts.count }
            let key = [models[r.model] ?? 0, efforts[effort]!, r.fast ? 1 : 0, r.rest]
            out[key, default: (0,0)].count += Double(r.requests)
            out[key]!.sum += r.cost
        }
        return out
    }
    return ChangeMath.parts(before: costs(b), after: costs(a))
}

private func choices(_ rows: [Sum], _ cut: Int, _ names: [Int64: String]) -> [ChangeChoice] {
    struct Key: Hashable { let model: Int64, effort: String?, fast: Bool }
    struct Cost { var n = 0, sum = 0.0
        var mean: Double? { n > 0 ? sum / Double(n) : nil }
    }
    var groups: [Key: [Cost]] = [:], totals = [0,0]
    for r in rows {
        let i = r.day < cut ? 0 : 1, key = Key(model: r.model, effort: r.effort, fast: r.fast)
        totals[i] += r.requests
        groups[key, default: [Cost(),Cost()]][i].n += r.requests
        groups[key]![i].sum += r.cost
    }
    var out: [ChangeChoice] = []
    for (key,pair) in groups {
        let b = Double(pair[0].n)/Double(max(1,totals[0])), a = Double(pair[1].n)/Double(max(1,totals[1]))
        guard max(b,a) >= 0.02 else { continue }
        out.append(.init(model: names[key.model] ?? "", effort: key.effort, speed: key.fast ? "fast" : "normal",
                         stepsBefore: pair[0].n, stepsAfter: pair[1].n, shareBefore: b, shareAfter: a,
                         weightedBefore: pair[0].mean, weightedAfter: pair[1].mean))
    }
    func order(_ c: ChangeChoice) -> (Double,String,String,String) { (-max(c.shareBefore,c.shareAfter),c.model,c.effort ?? "",c.speed) }
    return Array(out.sorted { order($0) < order($1) }.prefix(20))
}

private func estimate(_ m: ChangeMeasure, _ b: [Sum], _ a: [Sum], _ lo: Int, _ cut: Int, _ includeUnknown: Bool) -> ChangeEstimate? {
    var cells: [ChangeCell] = []
    for (rows,start,after) in [(b,lo,false),(a,cut,true)] {
        var runs = [[Int64: Int](), [Int64: Int]()]
        for r in rows where includeUnknown || r.effort != nil {
            let count: Int, sum: Double
            switch m {
            case .output: count = r.requests; sum = r.output
            case .added: count = r.later; sum = r.added
            case .step: count = r.requests; sum = r.step
            case .task:
                guard r.sub, r.start >= start else { continue }
                let speed = r.fast ? 1 : 0
                if let i = runs[speed][r.run] { cells[i].sum = min(5_000_000,cells[i].sum+r.cost); continue }
                runs[speed][r.run] = cells.count; count = 1; sum = min(5_000_000,r.cost)
            }
            if count > 0 { cells.append(.init(chat: r.chat, after: after, stratum: m == .task ? r.task : r.stratum, count: Double(count), sum: sum)) }
        }
    }
    return ChangeMath.estimate(cells, cap: m == .task ? 20 : 40)
}
