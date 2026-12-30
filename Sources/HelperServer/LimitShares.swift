import HelperIntelligence
import Foundation
import HelperCore

/// A local read alongside the pace. No polling, peer requests or chat reads.
struct LimitShares: Sendable {
    typealias Result = [String: [String: LimitShare]]
    let macs: Set<String>, coverage: [UsageCoverage.Mac], periods: [LimitPeriod], plans: [PlanSpan]
    let now: Date, prices: any PriceBook, cleared: Date
    let pending: [String: [SeriesPoint]]

    static func accountsComplete(_ db: isolated Database) throws -> Bool {
        try db.get("usage_work") == "done" && db.get("usage_ends_pass") == "done" &&
            db.get("usage_whole") == nil && db.get("usage_past") == nil &&
            db.run("SELECT 1 FROM run_again UNION ALL SELECT 1 FROM usage_heard UNION ALL SELECT 1 FROM past_end UNION ALL SELECT 1 FROM usage_dirty LIMIT 1").isEmpty
    }

    static func confirmed(_ page: UsagePage, _ db: isolated Database) throws -> Bool {
        guard !page.more, page.moved != nil, let moved = page.movedNext, let totals = page.totalsNext,
              try db.get("usage_book") == page.book, try accountsComplete(db) else { return false }
        return try db.run("""
            SELECT 1 FROM usage_copy WHERE rev>? AND rev>0
            UNION ALL SELECT 1 FROM usage_moved WHERE rev>?
            UNION ALL SELECT 1 FROM usage_total WHERE rev>? LIMIT 1
            """, [.int(Int64(page.next)), .int(Int64(moved)), .int(Int64(totals))]).isEmpty
    }

    static func ready(_ me: String, _ macs: Set<String>, _ now: Date, _ db: isolated Database) throws -> [UsageCoverage.Mac]? {
        guard try accountsComplete(db) else { return nil }
        var coverage: [UsageCoverage.Mac] = []
        for id in macs {
            let text: String?
            if id == me { text = try db.get("usage_coverage") }
            else {
                guard try db.get("usage_later.\(id)") == nil,
                      try db.run("SELECT 1 FROM usage_inbox WHERE mac=?1 UNION ALL SELECT 1 FROM usage_move_wait WHERE mac=?1 LIMIT 1", [.text(id)]).isEmpty else { return nil }
                text = try db.run("SELECT coverage FROM usage_peer WHERE mac=?", [.text(id)]).first?["coverage"]?.string
            }
            guard let text, let m = try? Wire.decoder().decode(UsageCoverage.Mac.self, from: Data(text.utf8)),
                  let to = m.to, (0...UsageCoverage.Mac.delay).contains(now.timeIntervalSince(to)),
                  m.id == id, id == me || m.accountsComplete == true, m.notRead == 0, m.filesLeft == 0, (m.failed ?? 0) == 0, m.reading?.isLeft != true else { return nil }
            coverage.append(m)
        }
        return coverage
    }

    static func read(_ asks: [PaceAsk], me: String, macs: Set<String>, prices: any PriceBook, now: Date, pending: [String: [SeriesPoint]] = [:], _ db: isolated Database) throws -> Result {
        func unknown(_ why: LimitShare.Why) -> Result {
            var result: Result = [:]
            for a in asks { for w in a.windows { result[a.account, default: [:]][w.id] = .init(why: why) } }
            return result
        }
        // Even a Mac that is signed out now could have used this account earlier.
        guard macs.contains(me) else { return unknown(.macAway) }
        guard let coverage = try ready(me, macs, now, db), let through = coverage.compactMap(\.to).min(), asks.contains(where: { ($0.readAt ?? .distantFuture) <= through }) else { return unknown(.countBehind) }
        let cleared = try Cleared.all("tokens", db).max().map { Date(timeIntervalSince1970: $0) } ?? .distantPast
        let periods = try LimitLog.periods(from: max(cleared, now.addingTimeInterval(-90 * 86400)), now: now, db)
        let book = LimitShares(macs: macs, coverage: coverage, periods: periods, plans: try LimitLog.plans(db), now: now, prices: prices, cleared: cleared, pending: pending)
        var result: Result = [:]
        for a in asks {
            for w in a.windows {
                try Task.checkCancellation()
                result[a.account, default: [:]][w.id] = try book.share(a, w, db)
            }
        }
        return result
    }

    private func share(_ a: PaceAsk, _ w: LimitWindow, _ db: isolated Database) throws -> LimitShare {
        guard w.isCurrent(at: now), let read = a.readAt, (0...Hub.accountsFresh).contains(now.timeIntervalSince(read)),
              let used = w.usedPercent, (0...100).contains(used), let reset = w.resetsAt,
              let length = w.durationSeconds, length.isFinite, length > 0 else { return .init(why: .oldReading) }
        let start = reset.addingTimeInterval(-length)
        guard start < read, coverage.allSatisfy({ $0.covers(read) && ($0.to ?? .distantPast) >= read }) else { return .init(why: .countBehind) }
        // A model alone cannot distinguish a surface-specific week (CLI, web, …).
        guard w.extra != true, !w.id.contains("-on-") else { return .init(why: .notLearned) }
        let aliases = (a.aliases ?? []).filter { $0.account == a.account }
        let ids = Set(aliases.map(\.id) + [a.account])
        guard !a.account.hasSuffix("/unknown"), !(a.aliases ?? []).contains(where: { ids.contains($0.id) && $0.account != a.account }) else { return .init(why: .unknownAccount) }
        let spans = plans.filter { ids.contains($0.account) }
        guard let plan = a.plan, let since = spans.first(where: { $0.account == a.account && $0.until == nil && $0.plan == plan })?.from,
              since <= read, !spans.contains(where: { $0.plan != plan && ($0.until ?? now) > start }) else { return .init(why: .changed) }
        let history = periods.filter { ids.contains($0.account) && $0.window == w.id }
        guard !history.contains(where: { $0.from <= read && ($0.resetsAt ?? $0.lastAt ?? .distantPast) > start &&
            (abs($0.from.timeIntervalSince(start)) > 60 || abs(($0.resetsAt ?? start).timeIntervalSince(reset)) > 60) }) else { return .init(why: .changed) }
        let prior = history.filter { p in
            guard p.account == a.account, p.complete, let end = p.resetsAt, end <= start, p.from >= since, p.from >= cleared,
                  abs(end.timeIntervalSince(p.from) - length) <= 60, let most = p.most, most >= 30, most <= 100,
                  most == p.last, coverage.allSatisfy({ $0.covers(p.from) }) else { return false }
            return !spans.contains { $0.plan != plan && $0.from < end && ($0.until ?? now) > p.from }
        }
        guard let line = try readings(ids, w.id, start, read, reset, used, db) else { return .init(why: .changed) }
        // Paid work after the allowance filled cannot explain its earlier use.
        let through: Date
        if used == 100 {
            let hits = history.filter { abs(($0.resetsAt ?? start).timeIntervalSince(reset)) <= 60 }.compactMap(\.first100)
            guard let hit = hits.min(), hit >= start, hit <= read,
                  line.first(where: { $0.value == 100 })?.at == hit else { return .init(why: .changed) }
            through = hit
        } else { through = read }
        // First install may be part way through a week. A witnessed rise
        // needs only its own interval, never a guess about the earlier days.
        let covered = coverage.compactMap { $0.complete ? nil : $0.from }.max() ?? .distantPast
        let begin = max(start, since, cleared, covered)
        guard begin < through else { return .init(why: .countBehind) }
        let visible = line.filter { $0.at >= begin && $0.at <= through }
        let current = try work(a, w.id, begin, through, db)
        // A missing price rules out a fit but cannot hide an idle rise:
        // the request check in quiet() needs no prices or model weights.
        if let why = current.why, why != .noPrice { return .init(why: why) }
        let rises = try quiet(visible, macs: macs, db)
        if current.why == .noPrice {
            var only = LimitShare(why: .noPrice)
            only.from = begin; only.readAt = through; only.used = used; only.include(rises)
            return only
        }
        var samples: [WindowSample] = []
        for p in prior.prefix(12) {
            try Task.checkCancellation()
            guard let end = p.resetsAt, let used = p.most, let last = used == 100 ? p.first100 : p.lastAt,
                  last < end, !samples.contains(where: { $0.resetsAt == end }),
                  let old = try readings(ids, w.id, p.from, last, end, used, db),
                  try quiet(old, macs: [], db).isEmpty else { continue }
            let past = try work(a, w.id, p.from, last, db)
            guard past.why == nil else { continue }
            let full = past.rows.reduce(0) { $0 + $1.weight } * 100 / used
            guard full > 0 else { continue }
            samples.append(.init(resetsAt: end, hitAt: last, low: full, high: full, offer: 1, account: a.account))
            if samples.count == 8 { break }
        }
        var pairs: [WindowSample] = []
        if length == 604800, samples.count < 5 {
            pairs = try intervals(visible, a, w.id, db)
            // Never take both a whole week and part of it. Agent samples are
            // thinned after 14 days, so older pairs cannot prove continuity.
            for p in history.prefix(4) where samples.count + pairs.count < 5 {
                guard p.account == a.account, let end = p.resetsAt, end <= start,
                      !samples.contains(where: { $0.resetsAt == end }), p.from >= max(since, cleared, covered),
                      abs(end.timeIntervalSince(p.from) - length) <= 60, let last = p.lastAt, last < end,
                      last > now.addingTimeInterval(-14 * 86400), let used = p.last, used < 100,
                      !spans.contains(where: { $0.plan != plan && $0.from < end && ($0.until ?? now) > p.from }),
                      let old = try readings(ids, w.id, p.from, last, end, used, db) else { continue }
                pairs += try intervals(old, a, w.id, db)
            }
        }
        var share: LimitShare
        if begin == start {
            share = WindowMath.share(account: a.account, from: start, readAt: through, used: used,
                                     samples: samples, work: current.rows, pairs: pairs)
        } else {
            share = .init(why: .countBehind)
            share.from = begin; share.readAt = through; share.used = used
            share.cleanWindows = samples.count; share.cleanPairs = pairs.count
        }
        share.include(rises)
        return share
    }

    /// One active stretch estimates work per point of this same weekly limit.
    /// Use disjoint stretches, not every combination of overlapping readings.
    /// Require a request behind each rise, quiet edges to limit reporting lag,
    /// continuous Mac observations and at least 14 points to bound rounding.
    /// Unknown work elsewhere can depress this scale, making Other harder to claim.
    private func intervals(_ line: [SeriesPoint], _ a: PaceAsk, _ window: String, _ db: isolated Database) throws -> [WindowSample] {
        var samples: [WindowSample] = [], first: SeriesPoint?
        let only = LimitWindow.only(window) ?? ""
        for (l,r) in zip(line, line.dropFirst()) {
            try Task.checkCancellation()
            guard let x = l.value, let y = r.value, y < 100, r.at > l.at,
                  r.at.timeIntervalSince(l.at) <= 1800 else { first = nil; continue }
            if y > x {
                // A request on another account cannot vouch for this rise.
                // Older aliases still count in work(), but do not train a pair.
                guard try !db.run("""
                    SELECT 1 FROM usage_request r INDEXED BY usage_request_at
                    WHERE r.at>? AND r.at<=? AND r.account=(SELECT id FROM usage_name WHERE text=?)
                      AND r.provider=(SELECT id FROM usage_name WHERE text=?)
                      AND instr(lower((SELECT text FROM usage_name WHERE id=r.model)),?)>0 LIMIT 1
                    """, [.real(l.at.timeIntervalSince1970), .real(r.at.timeIntervalSince1970),
                          .text(a.account), .text(a.provider.rawValue), .text(only)]).isEmpty else { first = nil; continue }
                if first == nil { first = l }
            }
            guard let start = first, let base = start.value else { continue }
            if r.at.timeIntervalSince(start.at) > 86400 { first = nil; continue }
            let rise = y - base
            guard rise >= 14 else { continue }
            first = nil
            let lo = start.at.timeIntervalSince1970, hi = r.at.timeIntervalSince1970
            guard try db.run("""
                SELECT 1 FROM usage_request WHERE at BETWEEN ? AND ?
                UNION ALL SELECT 1 FROM usage_request WHERE at BETWEEN ? AND ? LIMIT 1
                """, [.real(lo - 120), .real(lo), .real(hi - 120), .real(hi)]).isEmpty,
                  try heard(macs, start.at, r.at, idle: false, db) else { continue }
            let slice = try work(a, window, start.at, r.at, db)
            guard slice.why == nil else { continue }
            let full = slice.rows.reduce(0) { $0 + $1.weight } * 100 / rise
            if full > 0 {
                samples.append(.init(resetsAt: r.at, hitAt: r.at, low: full, high: full, offer: 1, account: a.account))
            }
        }
        return samples
    }

    /// Compare Claude's exit totals as in UsageTotals, keeping the models and
    /// token kinds separate. Thinking is already in output. Both write lifetimes count.
    static func missingRequests(_ from: Date, _ to: Date, _ db: isolated Database) throws -> Bool {
        let rows = try db.run("""
            WITH exits AS (SELECT * FROM usage_total WHERE until BETWEEN ? AND ?),
              chats AS (SELECT DISTINCT chat,began,until FROM exits)
            SELECT e.chat,n.text model,e.new_input i,e.cache_read c,e.write_5m+e.write_1h w,e.output o
            FROM exits e LEFT JOIN usage_name n ON n.id=e.model
            UNION ALL
            SELECT r.chat,n.text,-sum(r.new_input),-sum(r.cache_read),-sum(r.write_5m+r.write_1h),-sum(r.output)
            FROM chats e CROSS JOIN usage_request r INDEXED BY usage_request_chat
              ON r.chat=e.chat AND r.at BETWEEN e.began-1 AND e.until+120
            JOIN usage_name n ON n.id=r.model GROUP BY r.chat,r.model
            """, [.real(from.timeIntervalSince1970), .real(to.timeIntervalSince1970)])
        var missing: [Int64: [String: [Double]]] = [:]
        for r in rows {
            guard let chat = r["chat"]?.int, var name = r["model"]?.string else { return true }
            // One name for one model, as in UsageTotals: the exit can say fast where the request keeps that beside the name.
            let model = Catalogue.usageModel(name)
            if model.known { name = model.id } else if name.last == "]", let i = name.lastIndex(of: "[") { name = String(name[..<i]) }
            for (i, key) in ["i","c","w","o"].enumerated() {
                guard let n = r[key]?.double else { return true }
                missing[chat, default: [:]][name, default: [0,0,0,0]][i] += n
            }
        }
        return missing.values.contains { $0.values.contains { $0.contains { $0 > 0 } } }
    }

    /// A retained drop, changed reset or conflicting alias invalidates the entire comparison.
    private func readings(_ ids: Set<String>, _ window: String, _ from: Date, _ to: Date, _ reset: Date, _ used: Double, _ db: isolated Database) throws -> [SeriesPoint]? {
        var line: [SeriesPoint] = [], seen = false
        for id in ids {
            let resets = try db.points("resets/\(id)/\(window)", from: from, to: to)
            guard resets.allSatisfy({ abs(($0.value ?? 0) - reset.timeIntervalSince1970) <= 60 }) else { return nil }
            seen = seen || !resets.isEmpty
            line += try db.points("usage/\(id)/\(window)", from: from, to: to)
        }
        guard seen || used == 0 else { return nil }
        line.sort { $0.at < $1.at }
        line.append(.init(at: to, value: used))
        var last = 0.0
        for p in line { if let v = p.value { guard v >= last, v <= used else { return nil }; last = v } }
        return line
    }

    private func heard(_ ids: Set<String>, _ start: Date, _ end: Date, idle: Bool, _ db: isolated Database) throws -> Bool {
        try ids.allSatisfy { mac in
            let from = start.addingTimeInterval(-FactReadings.holds)
            let saved = try db.points("agents/\(mac)", from: from, to: end)
            let points = Recorder.joined(saved, pending[mac]?.filter { $0.at >= from && $0.at <= end } ?? [])
            guard let i = points.lastIndex(where: { $0.at <= start }) else { return false }
            var last = points[i].at
            for p in points[i...] {
                guard let value = p.value, !idle || value == 0, p.at.timeIntervalSince(last) <= FactReadings.holds else { return false }
                last = p.at
            }
            return end.timeIntervalSince(last) <= FactReadings.holds
        }
    }

    /// Discard training windows with unaccompanied jumps. For a dated claim also
    /// require positive evidence of idle agents throughout, on every Mac.
    private func quiet(_ line: [SeriesPoint], macs: Set<String>, _ db: isolated Database) throws -> [LimitShare.Rise] {
        var out: [LimitShare.Rise] = []
        for (a,b) in zip(line, line.dropFirst()) {
            guard let x = a.value, let y = b.value, y - x > 2, b.at > a.at,
                  try db.run("SELECT 1 FROM usage_request WHERE at BETWEEN ? AND ? LIMIT 1", [.real(a.at.timeIntervalSince1970 - 1200), .real(b.at.timeIntervalSince1970)]).isEmpty else { continue }
            let idle = try heard(macs, a.at, b.at, idle: true, db)
            if idle { out.append(.init(from: a.at, to: b.at, points: y - x)) }
        }
        return out
    }
}

private extension LimitShares {
    /// Read the existing hourly totals. Only the two partial hours need individual
    /// requests. Split again at price and offer changes so past and present use one scale.
    func work(_ a: PaceAsk, _ window: String, _ from: Date, _ to: Date, _ db: isolated Database) throws -> (rows: [LimitShare.Work], why: LimitShare.Why?) {
        let bounds = [from.timeIntervalSince1970, to.timeIntervalSince1970]
        // Older output can survive after a chat disappears. Only reject runs
        // whose new request rows still fall short, as in the token report.
        if try !db.run("SELECT 1 FROM usage_old LIMIT 1").isEmpty, try !db.run("""
            SELECT 1 FROM history_usage h WHERE at>=?1 AND at<=?2 AND tool=?3
              AND h.run IN (SELECT run FROM usage_old) GROUP BY h.run
            HAVING sum(output)>coalesce((SELECT sum(output) FROM usage_request
              WHERE run=(SELECT id FROM usage_name WHERE text=h.run) AND at>=?1 AND at<=?2),0) LIMIT 1
            """, [.real(bounds[0]), .real(bounds[1]), .text(a.provider.rawValue)]).isEmpty { return ([], .countBehind) }
        if a.provider == .claude, try Self.missingRequests(from, to, db) { return ([], .unknownAccount) }
        let rateChanges = (prices as? any RateBook)?.rateChanges(from: from, to: to) ?? []
        let edges = Set(bounds + (prices.changes(from: from, to: to) + rateChanges).map(\.timeIntervalSince1970)).sorted()
        guard let weights = WindowMath.weights[a.provider] else { return ([], .notLearned) }
        let only = LimitWindow.only(window), factors = [1.0, weights.read, weights.write, weights.write, weights.output]
        var result: [LimitShare.Work] = []
        for (lo, hi) in zip(edges, edges.dropFirst()) {
            let start = ceil(lo / 3600) * 3600, end = max(start, floor(hi / 3600) * 3600)
            // Same chat placement as the project view, including the owner's changes.
            let cols = "account,mac,coalesce((SELECT p FROM project_place WHERE c=chat AND w=project),project) project,model,band,fast,new_input,cache_read,write_5m,write_1h,output"
            let rows = try db.run("""
                WITH parts AS (
                  SELECT \(cols) FROM usage_work WHERE hour>=?3 AND hour<?4 AND provider=(SELECT id FROM usage_name WHERE text=?5)
                  UNION ALL SELECT \(cols) FROM usage_request WHERE at>=?1 AND at<?3 AND at<=?2 AND provider=(SELECT id FROM usage_name WHERE text=?5)
                  UNION ALL SELECT \(cols) FROM usage_request WHERE at>=?4 AND at<=?2 AND provider=(SELECT id FROM usage_name WHERE text=?5)
                )
                SELECT a.text who,m.text computer,coalesce(json_extract(e.v,'$.name'),p.text) projectName,n.text modelName,r.band,r.fast,
                       sum(new_input) i,sum(cache_read) c,sum(write_5m) s,sum(write_1h) h,sum(output) o
                FROM parts r LEFT JOIN usage_name a ON a.id=r.account LEFT JOIN usage_name m ON m.id=r.mac
                LEFT JOIN usage_name p ON p.id=r.project LEFT JOIN usage_name n ON n.id=r.model
                LEFT JOIN project_entry e ON e.k=p.text AND p.text LIKE 'project/%' AND json_valid(e.v)
                GROUP BY r.account,r.mac,r.project,r.model,r.band,r.fast
                """, [.real(lo), .real(hi == bounds[1] ? hi : hi.nextDown), .real(start), .real(end), .text(a.provider.rawValue)])
            let at = Date(timeIntervalSince1970: lo)
            for row in rows {
                let model = row["modelName"]?.string ?? "", mac = row["computer"]?.string ?? "", id = row["who"]?.string ?? ""
                if let only, !model.isEmpty, !Text.slug(model).contains(only) { continue }
                guard !id.isEmpty, !id.hasSuffix("/unknown"), !id.contains("/unnamed-") else { return ([], .unknownAccount) }
                let aliases = (a.aliases ?? []).filter { $0.id == id }
                if mac.isEmpty && !aliases.isEmpty { return ([], .unknownAccount) }
                let owner = aliases.first { $0.mac == mac }?.account ?? id
                guard owner == a.account else { continue }
                guard macs.contains(mac) else { return ([], .macAway) }
                guard !model.isEmpty, let band = row["band"]?.int, band >= 0, band < Int.max,
                      let factor = prices.use(fast: row["fast"]?.int != 0, model: model, provider: a.provider, plan: a.plan, at: at) else { return ([], .noPrice) }
                let rates = prices.rates(model: model, provider: a.provider, at: at, inputTokens: Int(band) + 1)
                var work = 0.0
                for (i,k) in ["i","c","s","h","o"].enumerated() {
                    guard let n = row[k]?.double, n >= 0 else { return ([], .countBehind) }
                    if n == 0 { continue }
                    guard rates.indices.contains(i), let price = rates[i], price > 0, !(a.provider == .codex && k == "s") else { return ([], .noPrice) }
                    work += n * price / 1e6 * factors[i]
                }
                work *= weights.model(model) * factor
                guard work.isFinite, work >= 0 else { return ([], .noPrice) }
                if work > 0 { result.append(.init(mac: mac, project: Text.safe(row["projectName"]?.string ?? "", max: 160), model: Text.safe(model, max: 160), weight: work)) }
            }
        }
        return (result, nil)
    }
}
