import Foundation
import HelperCore

/// `usage-split`: how one limit's rise splits between the Macs and work none of them saw. Reads only; the arithmetic is `SplitMath`.
extension HistoryEngine: UsageSplitting {
    public func usageSplit(_ ask: SplitAsk, prices: any PriceBook, now: Date) async throws -> UsageSplit {
        try await prepare()
        let counter = await usageCounter(), me = counter.me, title = counter.title, store = counter.store
        let from = ask.from, to = min(ask.to, now), step = ask.step
        return try await context.db.reading { db in
            let pace = ask.pace, words = UsageStore.Lookup()
            let t0 = from.timeIntervalSince1970, t1 = to.timeIntervalSince1970
            // The readings, from a little before so the first rise knows where it starts.
            let aliases = (pace.aliases ?? []).filter { $0.account == pace.account }.map(\.id)
            var samples: [SeriesPoint] = []
            for id in Set(aliases + [pace.account]).sorted() { samples += try db.points("usage/\(id)/\(ask.window)", from: from.addingTimeInterval(-SplitMath.longGap), to: to) }
            samples.sort { $0.at < $1.at }
            let rises = SplitMath.rises(samples, from: t0, to: t1)
            var read: [ClosedRange<Double>] = []
            for p in samples where p.value != nil {
                let t = p.at.timeIntervalSince1970
                if let last = read.last, t - last.upperBound <= SplitMath.longGap { read[read.count - 1] = last.lowerBound...t } else { read.append(t...t) }
            }

            // How far each Mac's requests are read, as `usage` says it.
            var macs = [try UsageCounter.saved(db, me, title)]
            for r in try db.run("SELECT mac,coverage FROM usage_peer ORDER BY mac") {
                guard let id = r["mac"]?.string, let s = r["coverage"]?.string, var m = try? Wire.decoder().decode(UsageCoverage.Mac.self, from: Data(s.utf8)) else { continue }
                m.id = id; if ask.macs[id] == nil { m.removed = true }; macs.append(m)
            }
            for (id, name) in ask.macs where !macs.contains(where: { $0.id == id }) { macs.append(.init(id: id, title: name)) }
            for i in macs.indices { macs[i].state = macs[i].to.map { now.timeIntervalSince($0) < UsageCoverage.Mac.delay ? .live : .lastKnown } ?? .unknown }
            macs[0].state = .live

            // Every request of this provider in each rise's time, by Mac and by whose it is.
            var seen = Array(repeating: SplitMath.Seen(), count: rises.count)
            if !rises.isEmpty {
                var q = UsageQuery(); q.aliases = pace.aliases
                let who = try store.account(q, words, db), account = try words.id(pace.account, db), provider = try words.id(pace.provider.rawValue, db)
                let only = LimitWindow.only(ask.window)
                // One pass over the requests by minute, each minute in the rise it began in. A minute across a reading is off by under a minute's work.
                let rows = try db.run("""
                    SELECT CAST(r.at/60 AS INTEGER) minute, min(r.at) a, \(who) who, r.band band, r.fast fast, mn.text mac, m.text model, \(UsageStore.sums)
                    FROM usage_request r LEFT JOIN usage_name m ON m.id=r.model LEFT JOIN usage_name mn ON mn.id=r.mac
                    WHERE r.at>? AND r.at<=? AND r.provider=? GROUP BY minute, who, r.mac, r.model, r.band, r.fast
                    """, [.real(rises[0].from), .real(rises[rises.count - 1].to), .int(provider)])
                let ends = rises.map(\.to)
                func rise(_ t: Double) -> Int? {
                    var lo = 0, hi = ends.count; while lo < hi { let m = (lo + hi) / 2; if ends[m] < t { lo = m + 1 } else { hi = m } }
                    return lo < rises.count && rises[lo].from < t ? lo : nil
                }
                let price = Pricer(prices)
                for r in rows {
                    guard let at0 = r["a"]?.double, let i = rise(at0) else { continue }
                    let whose = r["who"]?.int ?? 0, model = r["model"]?.string ?? ""
                    if let only, !model.lowercased().contains(only) { continue }
                    guard whose == account || whose == 0 else { continue }      // another account of this provider
                    func n(_ k: String) -> Int { Int(r[k]?.int ?? 0) }
                    let tokens = UsageTokens(newInput: n("new_input"), cacheRead: n("cache_read"), cacheWrite5m: n("write_5m"), cacheWrite1h: n("write_1h"), output: n("output"), thinking: n("thinking"))
                    let at = Date(timeIntervalSince1970: r["a"]?.double ?? rises[i].to), fast = n("fast") != 0
                    let cost = price.cost(tokens, model: model, provider: pace.provider, at: at, band: n("band"), fast: fast)
                    seen[i].tokens += tokens.total
                    guard cost.unpriced == 0, let usd = cost.usd, let use = prices.use(fast: fast, model: model, provider: pace.provider, plan: pace.plan, at: at) else { seen[i].unpriced += tokens.total; continue }
                    let weight = usd * use
                    if whose == account { seen[i].macs[r["mac"]?.string ?? "", default: 0] += weight } else { seen[i].unassigned += weight }
                }
                for i in rises.indices {
                    let a = Date(timeIntervalSince1970: rises[i].from), b = Date(timeIntervalSince1970: rises[i].to)
                    seen[i].known = macs.allSatisfy { Self.splitReads($0, a, b, now) }
                }
            }

            // The work for 1%: what another Mac learned first, as the pace does, then the stretches learned here.
            var size: SplitMath.Size?
            if let s = pace.sizes.first(where: { $0.windowID == ask.window && $0.work.isFinite && $0.low > 0 && $0.low <= $0.work && $0.work <= $0.high }) {
                size = .init(work: s.work, low: s.low, high: s.high)
            } else if try !db.run("SELECT 1 x FROM sqlite_master WHERE type='table' AND name='limit_work'").isEmpty {
                let rows = try db.run("SELECT points,weight FROM limit_work WHERE account=? AND window=? AND plan IS ? AND weight>0 AND points>0 ORDER BY a DESC LIMIT 12",
                                      [.text(pace.account), .text(ask.window), pace.plan.map(Database.Value.text) ?? .null])
                size = SplitMath.size(rows.compactMap { r in r["points"]?.double.flatMap { p in r["weight"]?.double.map { (p, $0) } } })
            }

            let parts = SplitMath.split(edges: SplitMath.edges(from: from, to: to, step: step), rises: rises, seen: seen, read: read, size: size)
            var out = UsageSplit(account: pace.account, window: ask.window, from: from, to: to, step: step, parts: parts, total: SplitMath.total(parts, from: from, to: to), at: now)
            out.size = size?.work; out.sizeLow = size?.low; out.sizeHigh = size?.high
            let unread = macs.filter { !Self.splitReads($0, from, to, now) }.map(\.id), missed = macs.filter { !$0.complete && ($0.notRead > 0 || ($0.failed ?? 0) > 0) }.map(\.id)
            out.unread = unread.isEmpty ? nil : unread; out.missed = missed.isEmpty ? nil : missed
            var titles = ask.macs; titles[me] = title; out.titles = titles
            return out
        }
    }

    /// Whether a Mac's requests are read for this time. Unlike `covers`, chats that could not be read do not count here: they are in `missed`,
    /// so a Mac with one broken file still shows what it did, and the answer says that its other work may be in `other`.
    static func splitReads(_ m: UsageCoverage.Mac, _ a: Date, _ b: Date, _ now: Date) -> Bool {
        if m.removed == true, m.to.map({ a >= $0 }) ?? true { return true }
        guard let to = m.to, m.from.map({ $0 <= a }) ?? true else { return false }
        let end = min(b, m.removed == true ? to : now)
        return to >= end || m.state == .live && m.filesLeft == 0 && end.timeIntervalSince(to) < UsageCoverage.Mac.delay
    }
}
