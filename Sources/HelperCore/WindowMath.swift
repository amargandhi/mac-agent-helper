import Foundation

public enum WindowMath {
    /// Claude fitted to 32 full windows on 27 December 2026. Other providers use list prices.
    public static let weights: [Provider: WindowWeights] = [.claude: .init(read: 0.48, write: 1, output: 0.84, models: ["fable": 1.85]),
        .codex: .init(read: 1, write: 1, output: 1, models: [:]), .antigravity: .init(read: 1, write: 1, output: 1, models: [:])]

    package static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        let x = Double(sorted.count - 1) * p, i = Int(x)
        return sorted[i] + (sorted[Int(ceil(x))] - sorted[i]) * (x - Double(i))
    }
    public static func size(_ samples: [WindowSample], account: String?) -> Capacity.Size? {
        let all = samples.filter(\.isClean)
        func estimate(_ group: [WindowSample], _ basis: Capacity.Basis) -> Capacity.Size? {
            guard group.count >= 5 else { return nil }
            let sorted = group.map(\.size).sorted(), cutoff = 0.75 * percentile(sorted, 0.5)
            let a = sorted.filter { $0 >= cutoff }
            guard a.count >= 5 else { return nil }
            let m = percentile(a, 0.5)
            return .init(work: m, low: min(m * 0.9, percentile(a, 0.1)), high: max(m * 1.1, percentile(a, 0.9)), windows: a.count, missing: group.count - a.count, basis: basis)
        }
        if let account, let own = estimate(all.filter { $0.account == account }, .account) { return own }
        return estimate(all, .allAccounts)
    }

    public static func takes(jobs: Int, job: JobSize, size: Capacity.Size, offer: Double) -> Capacity.Range {
        let n = Double(jobs), work = n * job.mean, margin = 1.28 * sqrt(n) * job.spread
        return .init(middle: work * offer / size.work, low: max(0, work - margin) * offer / size.high, high: (work + margin) * offer / size.low)
    }

    public static func fit(full: Capacity.Size, share: Double, offer: Double, job: JobSize) -> Capacity.Range {
        guard offer > 0, job.mean > 0 else { return .init(middle: 0, low: 0, high: 0) }
        let middle = floor(full.work * share / offer / job.mean)
        // Solve in sqrt(n), then check the integer boundary without squaring a rounded root.
        func count(_ work: Double, _ b: Double) -> Double {
            let room = work * share / offer, d = sqrt(b*b + 4 * job.mean * room)
            let x = b > 0 ? 2 * room / (d + b) : (d - b) / (2 * job.mean), n = floor(x*x)
            func fits(_ k: Double) -> Bool { k * job.mean + b * sqrt(k) <= room }
            return fits(n+1) ? n+1 : fits(n) ? n : max(0, n-1)
        }
        let cap = job.middle > 0 ? floor(full.high * share / offer / job.middle) : Double.infinity
        return .init(middle: middle, low: count(full.low, 1.28 * job.spread), high: max(middle, min(cap, count(full.high, -1.28 * job.spread))))
    }

    public struct Week: Sendable {
        public var left: Double, perWindow: Double?, resetsAt: Date?
        public init(left: Double, perWindow: Double?, resetsAt: Date?) {
            self.left = left; self.perWindow = perWindow; self.resetsAt = resetsAt
        }
    }

    public struct Slot: Sendable {
        public var account: String, size: Capacity.Size, offer: Double, left: Double, resetsAt: Date?, length: Double
        public var modelWeeks: [Week] = []
        public var weekLeft: Double?, weekPerWindow: Double?, weekResetsAt: Date?, offerEnds: Date?
        public init(account: String, size: Capacity.Size, offer: Double, left: Double, resetsAt: Date?, length: Double, weekLeft: Double? = nil, weekPerWindow: Double? = nil, weekResetsAt: Date? = nil, offerEnds: Date? = nil) {
            self.account = account; self.size = size; self.offer = offer; self.left = left; self.resetsAt = resetsAt; self.length = length
            self.weekLeft = weekLeft; self.weekPerWindow = weekPerWindow; self.weekResetsAt = weekResetsAt; self.offerEnds = offerEnds
        }
    }

    public static func split(jobs: Int, accounts: [Slot], job: JobSize, now: Date) -> Capacity.Plan {
        let limit = now.addingTimeInterval(14 * 86400)
        var slots = accounts, parts: [Capacity.Part] = [], remaining = jobs
        var weeks = accounts.map { s in
            var limits = s.modelWeeks
            if let left = s.weekLeft { limits.append(Week(left: left, perWindow: s.weekPerWindow, resetsAt: s.weekResetsAt)) }
            return limits
        }
        var queue: [(id: Int, from: Date, end: Date)] = []
        for (i,s) in slots.enumerated() where s.length > 0 && s.size.low > 0 && job.mean > 0 {
            if weeks[i].contains(where: { $0.left <= 0 && $0.resetsAt == nil }) { continue }
            // A missing reset gives a planning horizon, never a refill.
            var end = now.addingTimeInterval(s.length)
            if let reset = s.resetsAt {
                if reset > now { end = reset } else { slots[i].left = 1 }
            }
            if end > now && end <= limit { queue.append((i, now, end)) }
        }
        while remaining > 0, let i = queue.indices.min(by: {
            let a = queue[$0], b = queue[$1]
            return (a.from != now ? 1 : 0, a.end, a.id) < (b.from != now ? 1 : 0, b.end, b.id)
        }) {
            let (id, start, end) = queue.remove(at: i)
            var s = slots[id], from = start
            while from < end && remaining > 0 {
                // The offer can end while a limit of the week is waited for.
                let offer = s.offerEnds.map { from >= $0 } == true ? 1 : s.offer
                let cost = job.mean * offer / s.size.low
                var until = end, share = s.left
                for k in weeks[id].indices {
                    var w = weeks[id][k]
                    if let reset = w.resetsAt, reset <= from {
                        w.left = 100
                        w.resetsAt = reset.addingTimeInterval((floor(from.timeIntervalSince(reset) / 604800) + 1) * 604800)
                        weeks[id][k] = w
                    }
                    until = min(until, w.resetsAt ?? end)
                    if w.left <= 0 { share = 0 }
                    else if let per = w.perWindow, per > 0 { share = min(share, w.left / per) }
                }
                let room = offer > 0 ? s.size.low * share / offer : 0
                if room >= job.mean {
                    let n = min(remaining, Int(exactly: floor(room / job.mean)) ?? remaining)
                    parts.append(.init(account: s.account, from: from, until: until, jobs: n))
                    remaining -= n; s.left -= Double(n) * cost
                    for k in weeks[id].indices {
                        if let per = weeks[id][k].perWindow, per > 0 {
                            weeks[id][k].left = max(0, weeks[id][k].left - Double(n) * cost * per)
                        }
                    }
                }
                from = until
            }
            s.left = 1; slots[id] = s
            let next = end.addingTimeInterval(s.length)
            if s.resetsAt != nil && next > end && next <= limit { queue.append((id, end, next)) }
        }
        return .init(jobs: jobs, parts: parts, notPlaced: remaining, doneBy: parts.map(\.until).max())
    }
}
