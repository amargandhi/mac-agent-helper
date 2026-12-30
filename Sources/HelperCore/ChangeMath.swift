import Foundation

public enum ChangeMath {
    public static let assumedDrift: [ChangeMeasure: Double] = [.output: 0.41, .added: 0.46, .step: 0.17, .task: 0.45]

    // Merge fragments in a fixed order before capping a chat's contribution to a case.
    private static func merged(_ cells: [ChangeCell]) -> [ChangeCell] {
        let valid = cells.filter { $0.count > 0 && $0.count.isFinite && $0.sum.isFinite }
        var rows = [ChangeCell]()
        for c in valid.sorted(by: { ($0.stratum, $0.after ? 1 : 0, $0.chat, $0.count, $0.sum) <
                                    ($1.stratum, $1.after ? 1 : 0, $1.chat, $1.count, $1.sum) }) {
            if let last = rows.last, last.stratum == c.stratum, last.after == c.after, last.chat == c.chat {
                let i = rows.count - 1
                rows[i].count += c.count; rows[i].sum += c.sum
            } else { rows.append(c) }
        }
        return rows
    }

    private struct Side {
        var original = 0.0, kept = 0.0, total = 0.0
        var influence = [Int64: Double]()

        mutating func add(_ rows: [ChangeCell], h: Double, t: Double) {
            let mean = rows.reduce(0) { $0 + $1.sum } / t
            total += h * mean
            for c in rows { influence[c.chat, default: 0] += h * (c.sum - mean * c.count) / t }
        }
    }

    public static func estimate(_ cells: [ChangeCell], cap: Double = 40) -> ChangeEstimate? {
        guard cap > 0 else { return nil }
        let groups = Dictionary(grouping: merged(cells), by: \.stratum)
        var sides = [Side(), Side()]
        for s in groups.keys.sorted() {
            var rows = [[ChangeCell](), [ChangeCell]()], raw = [0.0, 0.0], t = [0.0, 0.0]
            for var c in groups[s]! {
                let i = c.after ? 1 : 0, w = min(c.count, cap) / c.count
                raw[i] += c.count
                c.count *= w; c.sum *= w
                rows[i].append(c); t[i] += c.count
            }
            for i in 0...1 { sides[i].original += raw[i] }
            guard rows[0].count >= 3, rows[1].count >= 3 else { continue }
            for i in 0...1 {
                sides[i].kept += raw[i]
                sides[i].add(rows[i], h: t[0] + t[1], t: t[i])
            }
        }
        let b = sides[0], a = sides[1]
        guard sides.allSatisfy({ $0.total > 0 && $0.total.isFinite && $0.original.isFinite }) else { return nil }
        let chats = Set(b.influence.keys).union(a.influence.keys), n = Double(chats.count)
        guard n >= 2 else { return nil }
        var squares = 0.0
        for c in chats.sorted() {
            let d = a.influence[c, default: 0] / a.total - b.influence[c, default: 0] / b.total
            squares += d * d
        }
        let change = log(a.total / b.total), error = 1.1 * sqrt(squares * n / (n - 1))
        guard change.isFinite, error.isFinite else { return nil }
        return ChangeEstimate(log: change, error: error, chatsBefore: b.influence.count, chatsAfter: a.influence.count,
                              shareBefore: b.kept / b.original, shareAfter: a.kept / a.original)
    }

    public static func drift(_ past: [ChangeEstimate]) -> Double? {
        guard past.count >= 6 else { return nil }
        let p = 0.68 * Double(past.count - 1), i = Int(p), f = p - Double(i)
        func fits(_ t: Double) -> Bool {
            let z = past.map { e in e.log == 0 ? 0 : abs(e.log) / hypot(e.error, t) }.sorted()
            if f == 0 { return z[i] <= 1 }
            return z[i] * (1 - f) + z[i + 1] * f <= 1
        }
        if fits(0) { return 0 }
        var lo = 0.0, hi = 2.0
        for _ in 0..<40 {
            let mid = (lo + hi) / 2
            if fits(mid) { hi = mid } else { lo = mid }
        }
        return hi
    }

    public static func result(_ m: ChangeMeasure, _ e: ChangeEstimate?, past: [ChangeEstimate],
                              minChats: Int = 10, minShare: Double = 0.4) -> ChangeResult {
        var r = ChangeResult(measure: m, code: .notEnoughRead)
        guard let e else { return r }
        let share = min(e.shareBefore, e.shareAfter)
        r.chatsBefore = e.chatsBefore; r.chatsAfter = e.chatsAfter; r.sameCases = share
        guard min(e.chatsBefore, e.chatsAfter) >= minChats, share >= minShare else { return r }
        let assumed = assumedDrift[m]!, history = drift(past)
        let spread = history.map { max($0, assumed / 3) } ?? assumed
        let s = hypot(e.error, spread), z = 2.6
        let low = exp(e.log - z * s), high = exp(e.log + z * s)
        r.drift = spread; r.driftSource = history == nil ? "assumed" : "history"
        r.ratio = exp(e.log); r.low = low; r.high = high; r.seenFrom = exp((z + 0.84) * s)
        r.code = low > 1 ? .more : high < 1 ? .less : .noChangeSeen
        return r
    }

    // Roll up family, effort, speed and the remaining case in order. Each prefix has its own coverage.
    public static func parts(before: [[Int]: (count: Double, sum: Double)], after: [[Int]: (count: Double, sum: Double)]) -> ChangeParts? {
        func positive(_ x: Double) -> Bool { x.isFinite && x > 0 }
        struct Pair {
            var nb = 0.0, na = 0.0, yb = 0.0, ya = 0.0
            mutating func add(_ r: Pair) { nb += r.nb; na += r.na; yb += r.yb; ya += r.ya }
        }
        var all = Pair(), rows: [([Int], Pair)] = []
        for k in Set(before.keys).union(after.keys).sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            let b = before[k], a = after[k]
            guard k.count == 4 else { return nil }
            for v in [b,a].compactMap({ $0 }) {
                guard positive(v.count), positive(v.sum) else { return nil }
            }
            let r = Pair(nb: b?.count ?? 0, na: a?.count ?? 0, yb: b?.sum ?? 0, ya: a?.sum ?? 0)
            all.add(r); rows.append((k,r))
        }
        guard [all.nb,all.na,all.yb,all.ya].allSatisfy(positive) else { return nil }
        var mid = all.yb / all.nb, factors = [Double](), matched = Pair()
        for depth in 1...4 {
            var i = 0, weighted = 0.0
            matched = Pair()
            while i < rows.count {
                let key = rows[i].0.prefix(depth)
                var group = Pair()
                repeat { group.add(rows[i].1); i += 1 } while i < rows.count && rows[i].0.prefix(depth) == key
                guard group.nb >= 20, group.na > 0 else { continue }
                matched.add(group)
                weighted += group.yb / group.nb * group.na
            }
            guard matched.na > 0, positive(weighted) else { return nil }
            let next = depth == 1 && rows.first?.0.first == rows.last?.0.first ? mid : weighted / matched.na
            factors.append(next / mid); mid = next
        }
        let p = ChangeParts(total: all.ya / all.yb, requests: all.na / all.nb, model: factors[0], effort: factors[1],
                            speed: factors[2], mix: factors[3], sameCase: (matched.ya / matched.na) / mid, covered: matched.na / all.na)
        return (factors + [p.total,p.requests,p.sameCase,p.covered]).allSatisfy(positive) ? p : nil
    }

    public static func splitDay(_ days: [(day: Int, estimate: ChangeEstimate)]) -> Int? {
        guard days.count >= 4 else { return nil }
        let rows = days.sorted { $0.day < $1.day }
        var weight = [0.0], sum = [0.0]
        for (_, e) in rows {
            let w = 1 / (e.error * e.error + 0.05 * 0.05)
            weight.append(weight.last! + w); sum.append(sum.last! + w * e.log)
        }
        var best = 0.0, day: Int?
        for k in 2...(rows.count - 2) {
            let left = weight[k], right = weight[rows.count] - left
            let diff = (sum[rows.count] - sum[k]) / right - sum[k] / left
            let score = abs(diff) / sqrt(1 / left + 1 / right)
            if score > best { best = score; day = rows[k].day }
        }
        return best >= 3.5 ? day : nil
    }
}
