import Foundation
import HelperCore

extension HistoryEngine: PaceReading {
    public func paceFacts(_ asks: [PaceAsk], prices: any PriceBook, now: Date) async throws -> [String: [PaceFacts]] {
        guard !asks.isEmpty else { return [:] }
        try await prepare()
        let store = await usageCounter().store
        return try await context.db.atomically { db in
            try db.run("DROP TABLE IF EXISTS limit_rate")
            try db.run("""
                CREATE TABLE IF NOT EXISTS speed_gain(provider INTEGER NOT NULL, model INTEGER NOT NULL, at REAL NOT NULL,
                  middle REAL, low REAL, high REAL, PRIMARY KEY(provider,model)) WITHOUT ROWID
                """)
            let rates = prices as? any RateBook, mark = "1/\(prices.version)/" + (rates?.rateMark ?? "")
            try db.run("""
                CREATE TABLE IF NOT EXISTS limit_work(account TEXT NOT NULL, window TEXT NOT NULL, a REAL NOT NULL, b REAL NOT NULL,
                  points REAL NOT NULL, weight REAL, unseen REAL NOT NULL, plan TEXT, mark TEXT NOT NULL, PRIMARY KEY(account,window,a)) WITHOUT ROWID
                """)
            let t = now.timeIntervalSince1970, words = UsageStore.Lookup()
            let latest = try db.run("SELECT max(at) t FROM usage_request WHERE at<=?", [.real(t)]).first?["t"]?.double
            // Chats wait to be read, and none has been for half an hour: silence is then the count's, not the work's.
            let cover = try db.get("usage_coverage").flatMap { try? Wire.decoder().decode(UsageCoverage.Mac.self, from: Data($0.utf8)) }
            let counted = cover.flatMap { c in c.filesLeft > 0 && (c.to.map { $0 < now.addingTimeInterval(-1800) } ?? true) ? c.to?.timeIntervalSince1970 ?? 0 : nil }
            var result: [String: [PaceFacts]] = [:]
            for ask in asks {
                let windows = try ask.windows.map { try PaceWindow($0, ask, t, rates, mark, counted, db) }
                var q = UsageQuery(); q.aliases = ask.aliases
                let who = try store.account(q, words, db), account = try words.id(ask.account, db), provider = try words.id(ask.provider.rawValue, db)
                let filter = "provider=\(provider) AND account<>0 AND \(who)=\(account)"
                let work = try PaceWork(windows, filter, ask, prices, t, db)
                let stopped = (ask.agentsWorking.map { $0 > 0 } == true) && (latest.map { $0 < t - 1800 } ?? true)
                // A limit for one model is filled by that model's work only.
                var parts: [String: (work: PaceWork, speed: (facts: SpeedFacts?, why: SpeedAdvice.Why?)?)] = [:]
                for w in windows {
                    let only = LimitWindow.only(w.facts.windowID) ?? ""
                    var part = parts[only] ?? (only.isEmpty ? work : work.only(only), nil)
                    var answer = try w.answer(part.work, counted != nil ? .countBehind : stopped ? .noTokens : nil, db)
                    if answer.tokens != nil, let size = answer.size {
                        let speed = try part.speed ?? part.work.speed(ask, provider, prices, db); part.speed = speed
                        answer.speed = speed.facts.map { $0.scaled(by: 1 / size) }; answer.noSpeed = speed.why
                    }
                    parts[only] = part; result[ask.account, default: []].append(answer)
                }
            }
            return result
        }
    }
}

private struct PaceWindow {
    struct Rise { var from, to, points: Double }
    struct Stretch { var a, b, points: Double; var rises: [Rise] }
    let key: [Database.Value], plan, mark: Database.Value, size: LimitSize?, since: Double?
    var facts: PaceFacts, stretches: [Stretch] = []

    init(_ w: LimitWindow, _ ask: PaceAsk, _ now: Double, _ rates: (any RateBook)?, _ revision: String, _ counted: Double?, _ db: isolated Database) throws {
        key = [.text(ask.account), .text(w.id)]; plan = ask.plan.map(Database.Value.text) ?? .null
        mark = .text(revision)
        size = ask.sizes.first { $0.windowID == w.id && $0.work.isFinite && $0.low.isFinite && $0.high.isFinite && $0.low > 0 && $0.low <= $0.work && $0.work <= $0.high }
        try db.run("DELETE FROM limit_work WHERE account=? AND window=? AND mark<>?", key + [mark])
        let read = w.readAt ?? ask.readAt
        if let read, let reset = w.resetsAt, let length = w.durationSeconds {
            since = max(read.timeIntervalSince1970, reset.timeIntervalSince1970 - length)
        } else { since = read?.timeIntervalSince1970 }
        let start = try db.run("SELECT b FROM limit_work WHERE account=? AND window=? ORDER BY a DESC LIMIT 1", key).first?["b"]?.double ?? now - 21 * 86400
        let week = now - 7 * 86400, end = read?.timeIntervalSince1970 ?? now
        let from = Date(timeIntervalSince1970: min(start, week, end - 5400)), to = Date(timeIntervalSince1970: now)
        let aliases = (ask.aliases ?? []).filter { $0.account == ask.account }.map(\.id)
        var samples: [SeriesPoint] = []
        for id in Set(aliases + [ask.account]).sorted() { samples += try db.points("usage/\(id)/\(w.id)", from: from, to: to) }
        if !aliases.isEmpty { samples.sort { $0.at < $1.at } }
        var points: [SeriesPoint] = []
        for p in samples {
            if let last = points.last, p.at.timeIntervalSince(last.at) <= 1 {
                if last.value == nil && p.value != nil { points[points.count - 1] = p }
            } else { points.append(p) }
        }
        facts = PaceFacts(windowID: w.id, used: w.usedPercent, readAt: read, resetsAt: w.resetsAt, length: w.durationSeconds,
                          readings: points.filter { (end - 5400...end).contains($0.at.timeIntervalSince1970) }, agentsWorking: ask.agentsWorking)

        func factor(_ d: Date) -> Double { rates?.offer(ask.provider, plan: ask.plan, at: d)?.included ?? 1 }
        let current = factor(to)
        if let reset = w.resetsAt, reset > to, current > 0 {
            for d in (rates?.rateChanges(from: to, to: reset) ?? []).sorted() {
                let next = factor(d)
                if next == current { continue }
                if next > 0 { facts.turnsAt = d; facts.turnsBy = next / current }
                break
            }
        }
        var first: Double?, previous: Double?, total = 0.0, known = true
        var a = start, base: Double?, whole = true, last = start, used = 0.0, rises: [Rise] = []
        for p in points {
            guard let v = p.value else { continue }
            let t = p.at.timeIntervalSince1970
            if t >= week {
                if let previous {
                    let rise = previous - v > 1.5 ? v : max(0, v - previous)
                    if rise > 0 {
                        let then = factor(p.at)
                        if then > 0 { total += rise * current / then } else { known = false }
                    }
                } else { first = t }
                previous = v
            }
            guard t >= start, t <= now - 600 else { continue }
            defer { last = t; used = v }
            if base == nil || used - v > 1.5 || t - last > 10800 {
                a = t; base = v; whole = v == v.rounded(); rises = []; continue
            }
            whole = whole && v == v.rounded()
            if v > used { rises.append(Rise(from: last, to: t, points: v - used)) }
            let gain = ((v - base!) * 10).rounded() / 10
            if gain >= (whole ? 5 : 1) || v >= 100 {
                if gain > 0 { stretches.append(Stretch(a: a, b: t, points: gain, rises: rises)) }
                a = t; base = v; whole = v == v.rounded(); rises = []
            }
        }
        if known, let first, now - first >= 3 * 86400 { facts.usual = total * 3600 / (now - first) }
        // What is not counted yet would be learned as work elsewhere, and stay so.
        if let counted { stretches.removeAll { $0.b > counted } }
        stretches = Array(stretches.suffix(200))
    }

    func answer(_ work: PaceWork, _ silent: LimitPace.Why?, _ db: isolated Database) throws -> PaceFacts {
        for s in stretches {
            let missed = s.rises.reduce(0.0) { $0 + (work.seen($1) ? 0 : $1.points) }
            let unseen = (missed * 10).rounded() / 10
            let seen = max(0, ((s.points - unseen) * 10).rounded() / 10)
            let weight = seen > 0 ? work.sum(s.a, s.b) : nil
            try db.run("INSERT INTO limit_work VALUES(?,?,?,?,?,?,?,?,?)", key + [.real(s.a), .real(s.b), .real(seen), weight.map(Database.Value.real) ?? .null, .real(unseen), plan, mark])
        }
        if !stretches.isEmpty {
            try db.run("DELETE FROM limit_work WHERE account=?1 AND window=?2 AND a < (SELECT a FROM limit_work WHERE account=?1 AND window=?2 ORDER BY a DESC LIMIT 1 OFFSET 199)", key)
        }
        var out = facts; out.noSpeed = .noPace
        if let silent { out.noTokens = silent; return out }
        var rows = try db.run("""
            SELECT a,points,weight FROM limit_work WHERE account=? AND window=? AND plan IS ? AND weight>0 AND points>0 ORDER BY a DESC LIMIT 12
            """, key + [plan])
        // Work that is not counted here only ever makes 1% look smaller, never larger. So the size of a limit is in the upper quarter of the
        // stretches, not in their middle: on two weeks of real Codex readings that is right to 2%, where the middle of a busy evening was 45% off.
        func high(_ slice: some Collection<[String: Database.Value]>, _ part: Double = 0.75) -> Double {
            let r = slice.map { $0["weight"]!.double! / $0["points"]!.double! }.sorted(), at = part * Double(r.count - 1), i = Int(at)
            return i + 1 < r.count ? r[i] + (at - Double(i)) * (r[i + 1] - r[i]) : r[i]
        }
        if rows.count >= 6 {
            let change = high(rows.prefix(3), 0.5) / high(rows.dropFirst(3), 0.5)
            if !(0.67...1.5).contains(change) { out.sizeMoved = change }
            // Larger: the provider gave more. Smaller is more often work elsewhere, and is believed only after six in a row.
            if change > 1.5 { rows = Array(rows.prefix(3)) }
            else if rows.count >= 9, high(rows.prefix(6)) < 0.67 * high(rows.dropFirst(6), 0.5) { rows = Array(rows.prefix(6)) }
        }
        let ratio: Double
        if let size {
            ratio = size.work
            out.spread = (ratio / size.high)...(ratio / size.low)
        } else {
            func sum(_ name: String) -> Double { rows.reduce(0) { $0 + $1[name]!.double! } }
            // Compare in tenths so exactly 30% still qualifies.
            let seen = (sum("points") * 10).rounded()
            guard rows.count >= 3, seen >= 50, let oldest = rows.last?["a"] else { out.noTokens = .notLearned; return out }
            // From every stretch since, also those that were not ours at all.
            let unseen = try db.run("SELECT sum(unseen) n FROM limit_work WHERE account=? AND window=? AND plan IS ? AND a>=?", key + [plan, oldest]).first?["n"]?.double.map { ($0 * 10).rounded() } ?? 0
            guard unseen * 10 <= (seen + unseen) * 3 else { out.noTokens = .unseenWork; return out }
            ratio = high(rows)
        }
        guard let since else { out.noTokens = .noReading; return out }
        out.size = ratio
        // The provider's figure went up lately and our requests do not explain half of it: work elsewhere, or chats that are not being counted.
        // Then their silence must not pass for nothing working.
        // When they explain more than half, the rest is taken to go on beside ours.
        var beside = 1.0
        let lately = facts.readings.filter { $0.value != nil && $0.at.timeIntervalSince1970 >= work.now - 6000 }
        let step = lately.allSatisfy { $0.value == $0.value?.rounded() } ? 1.0 : 0.1
        if let a = lately.first, let b = lately.last, let from = a.value, let to = b.value, to - from >= (step == 1 ? 3 : 1),
           let ours = work.sum(a.at.timeIntervalSince1970, b.at.timeIntervalSince1970).map({ $0 / ratio }) {
            guard ours >= (to - from) / 2 else { out.noTokens = .unseenWork; return out }
            let more = (to - from - step) / ours
            if more > 1.1 { beside = more }
        }
        if beside > 1 { out.beside = beside }
        out.tokens = work.tokens(since, ratio / beside)
        if out.tokens == nil { out.noTokens = .noTokens }
        return out
    }
}

/// All windows share the same requests. Split a minute at each boundary that could put part of its weight in a different sum.
/// Intervals are open on the left, closed on the right, so a request at a reading belongs to the stretch just finished.
private struct PaceWork {
    struct Part {
        var first, last: Double, count: Int, weight: Double?
        var model: String, id: Int64, fast: Bool, base, included: Double?
    }
    let now: Double
    var parts: [Part], lastAt: Date?, beganAt: Date?

    init(_ windows: [PaceWindow], _ filter: String, _ ask: PaceAsk, _ prices: any PriceBook, _ t: Double, _ db: isolated Database) throws {
        now = t
        let provider = ask.provider, rates = prices as? any RateBook
        let recent = t - 6000, live = min(recent.nextDown, windows.compactMap(\.since).min() ?? recent)
        var ranges = [(live, t)], cuts: Set<Double> = [t - 300, t - 900, t - 1800, t - 3600, recent.nextDown]
        for w in windows {
            if let since = w.since, since < t { cuts.insert(since) }
            for s in w.stretches {
                ranges.append(((s.a - 1200).nextDown, s.b)); cuts.insert(s.a)
                for rise in s.rises { cuts.insert(rise.to) }
            }
        }
        let earliest = ranges.map(\.0).min()!
        let from = Date(timeIntervalSince1970: earliest), to = Date(timeIntervalSince1970: t.nextUp)
        for date in prices.changes(from: from, to: to) + (rates?.rateChanges(from: from, to: to) ?? []) {
            cuts.insert(date.timeIntervalSince1970.nextDown)
        }
        // Skip gaps between finished stretches. The index only visits each request once even where windows overlap.
        for (a, b) in ranges { cuts.insert(a); cuts.insert(b) }
        let edges = cuts.sorted()
        var spans: [String] = [], through = earliest, i = 0
        ranges.sort { $0.0 < $1.0 }
        for (a, b) in zip(edges, edges.dropFirst()) {
            while i < ranges.count && ranges[i].0 <= a { through = max(through, ranges[i].1); i += 1 }
            if b <= through { spans.append("(\(a),\(b))") }
        }
        let rows = try db.run("""
            WITH spans(lo,hi) AS (VALUES \(spans.joined(separator: ",")))
            SELECT x.*,m.text name FROM (
              SELECT min(at) a,max(at) b,model,band,fast,\(UsageStore.sums)
              FROM spans CROSS JOIN usage_request ON at>lo AND at<=hi WHERE \(filter)
              GROUP BY lo,CASE WHEN at>=? THEN CAST((?-at)/60 AS INTEGER) END,model,band,fast
            ) x LEFT JOIN usage_name m ON m.id=x.model
            """, [.real(recent), .real(t)])
        let price = Pricer(prices)
        var sums: [Part] = []
        for r in rows {
            func n(_ k: String) -> Int { Int(r[k]!.int!) }
            let tokens = paceTokens(r), a = r["a"]!.double!, b = r["b"]!.double!, at = Date(timeIntervalSince1970: a)
            let model = r["name"]?.string ?? "", fast = n("fast") != 0
            let cost = price.cost(tokens, model: model, provider: provider, at: at, band: n("band"), fast: fast)
            let usd = cost.unpriced == 0 ? cost.usd : nil
            let weight = usd.flatMap { dollars in prices.use(fast: fast, model: model, provider: provider, plan: ask.plan, at: at).map { dollars * $0 } }
            let base = fast ? usd.map { $0 * (rates?.offer(provider, plan: ask.plan, at: at)?.included ?? 1) } : weight
            let inc = !fast && b > t - 3600 ? rates?.rate(.fast, model: model, provider: provider, plan: ask.plan, at: at)?.included : nil
            sums.append(Part(first: a, last: b, count: tokens.total, weight: weight, model: model, id: r["model"]!.int!, fast: fast, base: base, included: inc))
        }
        sums.sort { $0.last < $1.last }; parts = sums
        beganAt = Self.began(sums, t)
        if let last = sums.last?.last, last >= recent { lastAt = Date(timeIntervalSince1970: last) }
        else {
            let last = try db.run("SELECT at FROM usage_request WHERE at>=? AND at<? AND \(filter) ORDER BY at DESC LIMIT 1", [.real(t - 86400), .real(recent)]).first?["at"]?.double
            lastAt = last.map { Date(timeIntervalSince1970: $0) }
        }
    }

    /// Start of the work that goes on now, nil when it began too long ago to be seen here.
    private static func began(_ parts: [Part], _ t: Double) -> Date? {
        var start: Double?, gap = false
        for part in parts.reversed() {
            if part.last < t - 6000 { break }
            if let start, start - part.last > 1200 { gap = true; break }
            start = min(start ?? part.first, part.first)
        }
        return start.flatMap { $0 >= t - 4800 || gap ? Date(timeIntervalSince1970: $0) : nil }
    }
    func only(_ word: String) -> PaceWork {
        var w = self; w.parts = parts.filter { $0.model.lowercased().contains(word) }
        w.beganAt = Self.began(w.parts, now); w.lastAt = w.parts.last.map { Date(timeIntervalSince1970: $0.last) }
        return w
    }

    private func after(_ t: Double) -> Int {
        var a = 0, b = parts.count
        while a < b { let i = (a + b) / 2; if parts[i].last <= t { a = i + 1 } else { b = i } }
        return a
    }
    func seen(_ rise: PaceWindow.Rise) -> Bool {
        let i = after(rise.to)
        return i > 0 && parts[i - 1].last >= rise.from - 1200
    }
    func sum(_ a: Double, _ b: Double) -> Double? {
        var total = 0.0, count = 0, missing = 0
        guard a < b else { return total }
        for p in parts[after(a)..<after(b)] {
            count += p.count
            if let w = p.weight { total += w } else { missing += p.count }
        }
        return missing <= count / 10 ? total : nil
    }
    func tokens(_ since: Double, _ ratio: Double) -> PaceFacts.Tokens? {
        guard let add = sum(since, now), let five = sum(now - 300, now), let quarter = sum(now - 900, now),
              let half = sum(now - 1800, now), let hour = sum(now - 3600, now) else { return nil }
        return .init(sinceReading: add / ratio, last5: five * 12 / ratio, last15: quarter * 4 / ratio,
                     last30: half * 2 / ratio, last60: hour / ratio, lastAt: lastAt, beganAt: beganAt)
    }
}

private func paceTokens(_ row: [String: Database.Value]) -> UsageTokens {
    func n(_ k: String) -> Int { Int(row[k]!.int!) }
    return UsageTokens(newInput: n("new_input"), cacheRead: n("cache_read"), cacheWrite5m: n("write_5m"), cacheWrite1h: n("write_1h"), output: n("output"), thinking: n("thinking"))
}

private extension SpeedFacts {
    func scaled(by k: Double) -> SpeedFacts {
        .init(ordinary: ordinary * k, fast: fast * k, ordinaryAsFast: ordinaryAsFast * k, fastAsOrdinary: fastAsOrdinary * k, gain: gain, rate: rate)
    }
}

private extension PaceWork {
    // The mix and gain are the same for every window. Only the size of one point differs.
    func speed(_ ask: PaceAsk, _ provider: Int64, _ prices: any PriceBook, _ db: isolated Database) throws -> (facts: SpeedFacts?, why: SpeedAdvice.Why?) {
        guard let half = sum(now - 1800, now), let hour = sum(now - 3600, now) else { return (nil, .unpriced) }
        // Fast work that is paid apart weighs nothing here, but it is work.
        func any(_ from: Double) -> Bool { parts[after(from)...].contains { ($0.base ?? 0) > 0 } }
        let near = half > 0 || (hour == 0 && any(now - 1800))
        guard near || hour > 0 || any(now - 3600) else { return (nil, .noWork) }
        var ordinary = 0.0, fast = 0.0, asFast = 0.0, asOrdinary = 0.0, missing = 0.0
        var models: [Int64: Double] = [:]
        let recent = parts[after(now - (near ? 1800 : 3600))...]
        for p in recent {
            guard let weight = p.weight, let base = p.base else { continue }
            models[p.id, default: 0] += base
            if p.fast { fast += weight; asOrdinary += base }
            else {
                ordinary += base
                if let inc = p.included { asFast += base * inc } else { missing += base }
            }
        }
        guard missing <= ordinary * 0.1 else { return (nil, .noMultiplier) }
        if missing > 0 { asFast *= ordinary / (ordinary - missing) }
        guard let id = models.keys.sorted().max(by: { models[$0]! < models[$1]! }),
              let model = recent.first(where: { $0.id == id })?.model else { return (nil, .noWork) }
        let at = Date(timeIntervalSince1970: now)
        let rate = (prices as? any RateBook)?.rate(.fast, model: model, provider: ask.provider, plan: ask.plan, at: at)
        let key: [Database.Value] = [.int(provider), .int(id)]
        let gain: SpeedFacts.Gain
        if let measured = try self.gain(key, model, ask.provider, prices, rate?.gain, db) { gain = measured }
        else if let g = rate?.gain { gain = .init(middle: sqrt(g), low: 1, high: g, isLearned: false) }
        else { return (nil, .notLearned) }
        let facts = SpeedFacts(ordinary: ordinary, fast: fast, ordinaryAsFast: asFast, fastAsOrdinary: asOrdinary, gain: gain, rate: rate)
        return (facts.scaled(by: near ? 2 : 1), nil)
    }

    func gain(_ key: [Database.Value], _ model: String, _ provider: Provider, _ prices: any PriceBook, _ catalogue: Double?, _ db: isolated Database) throws -> SpeedFacts.Gain? {
        if let row = try db.run("SELECT middle,low,high FROM speed_gain WHERE provider=? AND model=? AND at>? AND at<=?", key + [.real(now - 86400), .real(now)]).first {
            guard let middle = row["middle"]?.double, let low = row["low"]?.double, let high = row["high"]?.double else { return nil }
            return .init(middle: middle, low: low, high: high, isLearned: true)
        }
        let args = key + [.real(now - 14 * 86400), .real(now)]
        let filter = "provider=? AND model=? AND at>=? AND at<?"
        var result: SpeedFacts.Gain?
        if try db.run("SELECT EXISTS(SELECT 1 FROM usage_request WHERE \(filter) AND fast<>0) found", args).first?["found"]?.int == 1 {
            let rows = try db.run("""
                WITH steps AS (
                  SELECT run,fast,band,new_input,cache_read,write_5m,write_1h,output,thinking,
                    at-lag(at) OVER w gap,lag(fast) OVER w prior
                  FROM usage_request WHERE \(filter) WINDOW w AS (PARTITION BY run ORDER BY at)
                )
                SELECT run,fast,band,count(*) n,sum(gap) seconds,\(UsageStore.sums)
                FROM steps WHERE gap>0 AND gap<300 AND prior=fast GROUP BY run,fast,band
                """, args)
            result = estimate(rows, model, provider, prices, catalogue)
        }
        let values = [result?.middle, result?.low, result?.high].map { $0.map(Database.Value.real) ?? .null }
        try db.run("INSERT OR REPLACE INTO speed_gain VALUES(?,?,?,?,?,?)", key + [.real(now)] + values)
        return result
    }

    func estimate(_ rows: [[String: Database.Value]], _ model: String, _ provider: Provider, _ prices: any PriceBook, _ catalogue: Double?) -> SpeedFacts.Gain? {
        struct Chat { var steps: Int64 = 0, seconds = 0.0, cost = 0.0, priced = true }
        let price = Pricer(prices), at = Date(timeIntervalSince1970: now)
        var chats: [Bool: [Int64: Chat]] = [:]
        for row in rows {
            let fast = row["fast"]!.int! != 0, run = row["run"]!.int!
            let cost = price.cost(paceTokens(row), model: model, provider: provider, at: at, band: Int(row["band"]!.int!), fast: fast)
            var chat = chats[fast]?[run] ?? Chat()
            chat.steps += row["n"]!.int!; chat.seconds += row["seconds"]!.double!
            if cost.unpriced == 0, let usd = cost.usd { chat.cost += usd } else { chat.priced = false }
            chats[fast, default: [:]][run] = chat
        }
        func measure(_ fast: Bool) -> (rate: Double, error: Double)? {
            guard let runs = chats[fast] else { return nil }
            let sample = runs.values.filter { $0.steps >= 10 && $0.priced }
            let seconds = sample.reduce(0) { $0 + $1.seconds }, cost = sample.reduce(0) { $0 + $1.cost }
            guard sample.count >= 8, seconds >= 3600, cost > 0 else { return nil }
            let rate = cost / (seconds / 3600)
            let squares = sample.reduce(0.0) { sum, chat in
                let d = chat.cost - rate * (chat.seconds / 3600)
                return sum + d * d
            }
            return (rate, sqrt(squares) / cost)
        }
        guard let f = measure(true), let o = measure(false) else { return nil }
        let g = f.rate / o.rate, width = 1.645 * sqrt(f.error * f.error + o.error * o.error)
        let ceiling = catalogue.map { 1.1 * $0 } ?? 3
        func clamp(_ x: Double) -> Double { max(1, min(x, ceiling)) }
        return .init(middle: clamp(g), low: clamp(g * exp(-width)), high: clamp(g * exp(width)), isLearned: true)
    }
}
