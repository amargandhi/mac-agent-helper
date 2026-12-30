import Foundation
import HelperCore

/// A year of days for one small picture. The same sums as a report's bars, kept by day in memory: a day is added up again
/// only when something in it changed. Nothing is stored beside the hourly sums but which of them were touched.
extension UsageStore {
    /// Used only inside the reader's own transaction, like `ModelCache`.
    final class DayCache: @unchecked Sendable {
        struct Key: Hashable {
            let account: String?, mac: String?, providers: [Provider]?, model: String?, prices: String?, aliases: [UsageAlias]?
            let since: Date, zone: String, book: String
        }
        struct Kept { var stamp: Int, tokens = 0, chats = 0, usd: Double?, isFloor = false, model = "" }
        fileprivate var kept: [Key: [Date: Kept]] = [:], order: [Key] = []
        static let most = 6
        fileprivate func keep(_ days: [Date: Kept], for k: Key) {
            order.removeAll { $0 == k }; order.append(k); kept[k] = days
            if order.count > Self.most { kept[order.removeFirst()] = nil }
        }
    }

    func year(_ q: UsageQuery, me: String, prices: PriceBook?, now: Date, coverage: @Sendable (isolated Database) throws -> UsageCoverage) async throws -> UsageYear {
        try await split(at: prices, me: me)
        return try await side.open(db).reading { db in try year(q, prices, try coverage(db), now, Lookup(prices), db) }
    }

    private func year(_ asked: UsageQuery, _ prices: PriceBook?, _ coverage: UsageCoverage, _ now: Date, _ words: Lookup, _ db: isolated Database) throws -> UsageYear {
        var q = asked; try q.normaliseProviders(); q.by = .day; q.compare = false; q.lines = nil
        let period = try UsagePeriod(q, now: now), bars = period.bars, new = try dirty(period.from, period.to, db), names = try filters(q, period, words, db)
        let zone = try UsagePeriod.calendar(q.zone).timeZone.identifier
        func day(_ t: Double) -> Int? { Self.last(bars.count) { bars[$0].start.timeIntervalSince1970 <= t }.flatMap { t < bars[$0].end.timeIntervalSince1970 ? $0 : nil } }

        // Which project, chat or app a request belongs to can change without a change in any hour, so those are read each time.
        let keeps = q.project == nil && q.chat == nil && q.app == nil
        let state = try db.run("SELECT k,v FROM kv WHERE k IN ('usage_book','usage_steps','records.change','records.separate','usage_work') ORDER BY k").map { "\($0["k"]?.string ?? "")=\($0["v"]?.string ?? "")" }.joined(separator: " ")
        let key = DayCache.Key(account: q.account, mac: q.mac, providers: q.selectedProviders, model: q.model, prices: prices?.version, aliases: q.aliases, since: period.from, zone: zone, book: state)
        let (stamps, unsettled) = keeps ? try stamps(q, bars, coverage, now, day, db) : ([], [])
        let before = keeps ? dayCache.kept[key] ?? [:] : [:]
        var found: [Date: DayCache.Kept] = [:], left: [Int] = []
        for i in bars.indices {
            if keeps, !unsettled.contains(i), let k = before[bars[i].start], k.stamp == stamps[i] { found[bars[i].start] = k } else { left.append(i) }
        }

        // The same steps as a report takes, only for the days that are left.
        let some = left.map { bars[$0] }, price = Pricer(prices)
        var figures = [UsageFigures](repeating: .init(), count: some.count), models = [[String: Int]](repeating: [:], count: some.count)
        func add(_ t: UsageTokens, _ model: String, _ cost: UsageCost, to i: Int) {
            figures[i].tokens += t; figures[i].cost += cost
            if !model.isEmpty { models[i][words.model(model).id, default: 0] += t.total }
        }
        for s in try sums(some, group: nil, who: "account", names, prices, new.read, db) {
            add(s.tokens, s.model, price.cost(s.tokens, model: s.model, provider: s.provider, at: Date(timeIntervalSince1970: s.at), band: s.band, fast: s.fast == true), to: s.bar)
        }
        var at = 0
        while at < left.count {
            var end = at; while end + 1 < left.count, left[end + 1] == left[end] + 1 { end += 1 }
            var part = period, exits: [ExitUse] = []; part.from = some[at].start; part.to = some[end].end
            _ = try outside(q, part, coverage, now, price, words, db, adding: &exits, since: period.from)
            for e in exits {
                guard let d = day(e.at.timeIntervalSince1970), left[at] <= d, d <= left[end] else { continue }
                add(e.tokens, e.model, price.cost(e.tokens, model: e.model, provider: .claude, at: e.at, band: 0, fast: e.fast), to: at + d - left[at])
            }
            at = end + 1
        }
        let chats = try dayChats(some, names, new.read, db)
        for (n, i) in left.enumerated() {
            let f = figures[n], top = models[n].max { ($0.value, $1.key) < ($1.value, $0.key) }
            found[bars[i].start] = .init(stamp: keeps ? stamps[i] : 0, tokens: f.tokens.total, chats: chats[n], usd: f.cost.usd, isFloor: f.cost.isFloor, model: top?.key ?? "")
        }
        // The last day goes on, and a day with an hour that waits to be added up can change without another sign of it.
        if keeps { dayCache.keep(found.filter { d in guard let i = day(d.key.timeIntervalSince1970) else { return false }; return !unsettled.contains(i) }, for: key) }

        var lines: [UsageYear.Day] = [], place: [String: Int] = [:], titles: [String] = []
        let failed = coverage.macs.contains { ($0.failed ?? 0) > 0 && !($0.removed == true && ($0.to.map { period.from >= $0 } ?? true)) }
        for (i, b) in bars.enumerated() {
            guard let k = found[b.start], k.tokens > 0 || k.chats > 0 else { continue }
            var line = UsageYear.Day(n: i, tokens: k.tokens, chats: k.chats, usd: k.usd, isFloor: k.isFloor || failed && !coverage.covers(b.start, b.end, now: now) ? true : nil)
            if !k.model.isEmpty { if place[k.model] == nil { place[k.model] = titles.count; titles.append(k.model) }; line.model = place[k.model] }
            lines.append(line)
        }
        let chatsInAll = try dayChats([DateInterval(start: period.from, end: period.to)], names, new.read, db)[0]
        return UsageYear(from: period.from, to: period.to, zone: zone, first: try first(keeps, names, db), days: lines, models: titles, distinctChats: chatsInAll, adding: new.left.isEmpty ? nil : new.left.count, summed: left.count, now: now) {
            coverage.covers(bars[$0].start, bars[$0].end, now: now)
        }
    }

    /// The last of `n` things in order for which this is true.
    private static func last(_ n: Int, _ isBefore: (Int) -> Bool) -> Int? { var a = 0, b = n; while a < b { let m = (a + b) / 2; if isBefore(m) { a = m + 1 } else { b = m } }; return a > 0 ? a - 1 : nil }

    /// A number for each day that is another one as soon as anything its figures rest on is different, and the days that have none yet.
    private func stamps(_ q: UsageQuery, _ bars: [DateInterval], _ coverage: UsageCoverage, _ now: Date, _ day: (Double) -> Int?, _ db: isolated Database) throws -> ([Int], Set<Int>) {
        guard let first = bars.first?.start.timeIntervalSince1970, let end = bars.last?.end.timeIntervalSince1970 else { return ([], []) }
        let span: [Database.Value] = [.real(first - 3600), .real(end)]
        let touched = try db.run("SELECT hour,n FROM usage_touched WHERE hour>=? AND hour<? ORDER BY hour", span).map { (hour: $0["hour"]?.double ?? Double($0["hour"]?.int ?? 0), n: Int($0["n"]?.int ?? 0)) }
        let waits = try db.run("SELECT hour FROM usage_dirty WHERE hour>=? AND hour<? ORDER BY hour", span).map { Double($0["hour"]?.int ?? 0) }
        var before = [0]; for t in touched { before.append(before.last! + t.n) }
        func place(_ all: Int, _ t: Double, _ hour: (Int) -> Double) -> Int { Self.last(all) { hour($0) < t }.map { $0 + 1 } ?? 0 }
        /// What was touched in the hours that this time is part of: how many of them, and how often in all.
        func marks(_ a: Double, _ b: Double) -> (Int, Int) { let i = place(touched.count, a - 3599, { touched[$0].hour }), j = max(i, place(touched.count, b, { touched[$0].hour })); return (j - i, before[j] - before[i]) }
        func isWaiting(_ a: Double, _ b: Double) -> Bool { let i = place(waits.count, a - 3599, { waits[$0] }); return i < waits.count && waits[i] < b }

        var unsettled = Set<Int>(); if end >= now.timeIntervalSince1970 - 1 { unsettled.insert(bars.count - 1) }
        var all = bars.indices.map { i -> Hasher in
            let a = bars[i].start.timeIntervalSince1970, b = bars[i].end.timeIntervalSince1970; var h = Hasher()
            // Two historical periods can end in the same hour but include different requests.
            h.combine(b)
            let m = marks(a, b); h.combine(m.0); h.combine(m.1); if isWaiting(a, b) { unsettled.insert(i) }
            // How far a Mac has been read decides which finished chats count whole.
            for m in coverage.macs {
                h.combine(m.id); h.combine(m.removed); h.combine(m.complete); h.combine(m.failed); h.combine(m.from)
                let isPast = m.to.map { $0 >= bars[i].end } ?? false; h.combine(isPast); if !isPast { h.combine(m.to); h.combine(m.state); h.combine(m.filesLeft) }
            }
            return h
        }
        if (q.account ?? "").isEmpty, q.selectedProviders?.contains(.claude) ?? true {
            let waiting = try waitingChats(db)
            for r in try db.run("SELECT c.text name,t.mac,min(t.began) began,max(t.until) until,count(*) n,max(t.rev) rev,\(Self.sums) FROM usage_total t JOIN usage_name c ON c.id=t.chat WHERE t.until>=? AND t.until<? GROUP BY t.chat", [.real(first), .real(end)]) {
                guard let until = r["until"]?.double, let i = day(until) else { continue }
                let name = r["name"]?.string ?? "", began = r["began"]?.double ?? until, t = Self.tokens(r)
                all[i].combine(name); all[i].combine(t); all[i].combine(until); all[i].combine(began); all[i].combine(waiting.contains(name))
                for k in ["mac", "n", "rev"] { all[i].combine(r[k]?.int) }
                let m = marks(began - 1, until + 120); all[i].combine(m.0); all[i].combine(m.1); if isWaiting(began - 1, until + 120) { unsettled.insert(i) }
            }
        }
        return (all.map { $0.finalize() }, unsettled)
    }

    /// How many chats there were on each day. One that went on for three days counts on each of them.
    private func dayChats(_ days: [DateInterval], _ names: [(column: String, id: Int64)], _ new: [Int64], _ db: isolated Database) throws -> [Int] {
        var out = [Int](repeating: 0, count: days.count); guard !days.isEmpty else { return out }
        let sums = try !hasApp(names) && ProjectTables.isReady(db), only = Self.sql(names), new = new.sorted()
        var whole: [String] = [], asked: [String] = []
        for (n, d) in days.enumerated() {
            let a = d.start.timeIntervalSince1970, b = d.end.timeIntervalSince1970, up = (a / 3600).rounded(.up) * 3600, down = (b / 3600).rounded(.down) * 3600
            guard sums, up < down else { asked.append("(\(n),\(a),\(b))"); continue }
            if a < up { asked.append("(\(n),\(a),\(up))") }; if down < b { asked.append("(\(n),\(down),\(b))") }
            var at = Int64(up); for h in new where Double(h) >= up && Double(h) < down { if at < h { whole.append("(\(n),\(at),\(h))") }; asked.append("(\(n),\(h),\(h + 3600))"); at = h + 3600 }
            if at < Int64(down) { whole.append("(\(n),\(at),\(Int64(down)))") }
        }
        func part(_ list: [String], _ table: String, _ time: String) -> String? { list.isEmpty ? nil : "SELECT DISTINCT s.n n,chat FROM (SELECT column1 n,column2 a,column3 b FROM (VALUES \(list.joined(separator: ",")))) s CROSS JOIN \(table) ON \(time)>=s.a AND \(time)<s.b WHERE chat<>0\(only)" }
        let halves = [part(whole, "usage_work", "hour"), part(asked, "usage_request", "at")].compactMap { $0 }
        for r in try db.run("SELECT n,count(*) c FROM (\(halves.joined(separator: " UNION "))) GROUP BY n") { if let n = r["n"]?.int { out[Int(n)] = Int(r["c"]?.int ?? 0) } }
        return out
    }

    private func first(_ byHour: Bool, _ names: [(column: String, id: Int64)], _ db: isolated Database) throws -> Date? {
        let only = Self.sql(names)
        func request(_ more: String = "") throws -> Double? { try db.run("SELECT at FROM usage_request WHERE 1\(only)\(more) ORDER BY at LIMIT 1").first?["at"]?.double }
        guard byHour, let hour = try db.run("SELECT hour FROM usage_hour WHERE 1\(only) ORDER BY hour LIMIT 1").first?["hour"]?.int else { return try request().map { Date(timeIntervalSince1970: $0) } }
        // Requests that were never added up can be older than every sum.
        let older = try db.run("SELECT 1 x FROM usage_dirty WHERE hour<? LIMIT 1", [.int(hour)]).isEmpty ? nil : request(" AND at<\(hour)")
        return try Date(timeIntervalSince1970: older ?? request(" AND at>=\(hour) AND at<\(hour + 3600)") ?? Double(hour))
    }
}

extension HistoryEngine: UsageYears {
    public func usageYear(_ q: UsageQuery, prices: PriceBook?, macs others: [String: String], now: Date) async throws -> UsageYear {
        try await prepare(); let counter = await usageCounter()
        if q.app != nil { _ = try await join(counter, until: ProcessInfo.processInfo.systemUptime + 0.5, rest: 0) }
        let cover = await usageCoverage(q, macs: others, now: now)
        return try await counter.store.year(q, me: counter.me, prices: prices, now: now, coverage: cover)
    }
}
