import Foundation
import HelperCore

extension UsageReport {
    public func countedThroughEnd(_ now: Date) -> Bool {
        (adding ?? 0) == 0 && coverage.covers(from, to, now: now) && coverage.macs.allSatisfy { $0.state == .live }
    }
}

extension UsageFigures {
    /// What was sent and written anew. The cache is most of all tokens and read again with every request, so it says nothing about how much was done. The figure of every page.
    public var newTokens: Int { tokens.total - tokens.cacheRead }
}

/// Only the selected copy changes. The main report still owns the headline figure.
public struct ReportSelection: Sendable {
    public var report: UsageReport?
    public var failed: Bool
    public var seriesEnd: [String: Date]
    public var prices: [String: [UsageCost]]
    public var incompleteSeries: Bool

    public init(report: UsageReport?, failed: Bool = false, seriesEnd: [String: Date] = [:],
                prices: [String: [UsageCost]] = [:], incompleteSeries: Bool = false) {
        self.report = report
        self.failed = failed
        self.seriesEnd = seriesEnd
        self.prices = prices
        self.incompleteSeries = incompleteSeries
    }
}

/// New work, what was read again from the cache, and what all of it would have cost. The cache is most of all tokens, so it is never added to the first.
public enum ReportMeasure: String, CaseIterable, Sendable {
    case tokens, new, cached, cost

    public func of(_ f: UsageFigures) -> Double {
        switch self {
        case .tokens: Double(f.tokens.total)
        case .new: Double(f.newTokens)
        case .cached: Double(f.tokens.cacheRead)
        case .cost: f.cost.usd ?? 0
        }
    }

    public func used(new: [Double], cached: [Double], usd: [Double]) -> [Double] {
        switch self {
        case .tokens: zip(new, cached).map(+)
        case .new: new
        case .cached: cached
        case .cost: usd
        }
    }

    public func total(new: [Double], cached: [Double], usd: [Double]) -> Double {
        self == .tokens ? new.reduce(0, +) + cached.reduce(0, +) : used(new: new, cached: cached, usd: usd).reduce(0, +)
    }
}

/// Who used it, always in the same order. The rest is what nobody could be named for.
public struct ReportBarPart: Equatable, Sendable {
    public var provider: Provider?
    public var new: Double, cached: Double, usd: Double, unpriced: Bool

    public init(provider: Provider? = nil, new: Double, cached: Double, usd: Double, unpriced: Bool = false) {
        self.provider = provider
        self.new = new
        self.cached = cached
        self.usd = usd
        self.unpriced = unpriced
    }

    public func value(_ m: ReportMeasure) -> Double {
        switch m { case .tokens: new + cached; case .new: new; case .cached: cached; case .cost: usd }
    }
}

public struct ReportSource: Equatable, Identifiable, Sendable {
    public let provider: Provider?
    public var figures: UsageFigures
    public var id: String { provider?.rawValue ?? "" }

    public init(provider: Provider?, figures: UsageFigures) {
        self.provider = provider
        self.figures = figures
    }
}

public enum ReportRules: Sendable {
    /// Provider parts carry price coverage even when the compact lines do not.
    public static func providerPrices(_ row: UsageRow, in report: UsageReport, query: UsageQuery) -> [UsageCost]? {
        guard query.by == .provider, let provider = Provider(rawValue: row.id) else { return nil }
        let costs = report.bars.map { $0.parts.first { $0.provider == provider }?.figures.cost ?? UsageCost() }
        let total = costs.reduce(into: UsageCost()) { $0 += $1 }, expected = row.figures.cost
        guard total.priced == expected.priced, total.unpriced == expected.unpriced, total.fast == expected.fast else { return nil }
        return costs
    }

    /// Usage returns points for the largest six. Only ask for a further row when it was explicitly picked.
    public static func missing(_ c: PanelChart, query: UsageQuery, report: UsageReport?) -> [(String, UsageQuery)] {
        guard let report, let ids = c.only, let by = query.by else { return [] }
        let lines = Set((report.lines ?? []).map(\.id))
        return report.rows.compactMap { row in
            guard !row.id.isEmpty, ids.contains(c.by.selectionID(row.id)) else { return nil }
            let cost = row.figures.cost
            if c.kind == .cost && cost.isFloor && c.drawing == .running { return nil }
            if lines.contains(row.id) {
                guard c.kind == .cost, cost.isFloor, cost.priced > 0, providerPrices(row, in: report, query: query) == nil else { return nil }
            }
            var q = UsageQuery(query.range, mac: query.mac, compare: false, zone: query.zone)
            switch by {
            case .project: q.project = row.id
            case .model: q.model = row.id
            case .mac: q.mac = row.id
            case .account: q.account = row.id
            case .provider: guard let p = Provider(rawValue: row.id) else { return nil }; q.provider = p
            default: return nil
            }
            return (row.id, q)
        }
    }

    /// All views of the same unit use the same figures. Never include the rest of a report in a selection.
    /// A missing answer differs from an answer with no usable report.
    public static func selected(_ c: PanelChart, query: UsageQuery, reading: ReportSelection, now: Date,
                                result: (UsageQuery) -> (report: UsageReport?, failed: Bool)?) -> ReportSelection? {
        var read = reading
        guard let ids = c.only, var r = read.report else { return read }
        let extra = missing(c, query: query, report: r)
        r.rows = r.rows.filter { !$0.id.isEmpty && ids.contains(c.by.selectionID($0.id)) }
        let keys = Set(r.rows.map(\.id))
        if keys.count < ids.count && (r.rowsLeftOut > 0 || !r.countedThroughEnd(now)) { read.report = nil; return read }
        r.total = .init()
        for row in r.rows { r.total += row.figures }
        var lines = (r.lines ?? []).filter { keys.contains($0.id) }
        for (id, query) in extra {
            guard let more = result(query) else { return nil }
            guard let report = more.report, report.bars.map(\.from) == r.bars.map(\.from) else {
                read.incompleteSeries = true; continue
            }
            var l = UsageLine(id: id, bars: r.bars.count)
            for i in report.bars.indices { l.add(report.bars[i].figures, at: i) }
            lines.removeAll { $0.id == id }; lines.append(l)
            read.seriesEnd[id] = report.to
            read.prices[id] = report.bars.map(\.figures.cost)
            read.failed = read.failed || more.failed
            if !report.countedThroughEnd(now) { read.incompleteSeries = true }
        }
        for i in r.bars.indices { r.bars[i].figures = .init() }
        for line in lines {
            guard let row = r.rows.first(where: { $0.id == line.id }),
                  [line.new.count, line.cached.count, line.usd.count].allSatisfy({ $0 == r.bars.count }) else {
                read.incompleteSeries = true; continue
            }
            if c.kind == .cost, row.figures.cost.isFloor, read.prices[line.id] == nil {
                read.prices[line.id] = providerPrices(row, in: r, query: query)
            }
            let exact = read.prices[line.id]
            for i in r.bars.indices {
                let n = line.new[i], cache = line.cached[i], count = n + cache
                let cost = exact?[i] ?? (row.figures.cost.isFloor ? UsageCost(unpriced: count) : UsageCost(usd: line.usd[i], priced: count))
                r.bars[i].figures += UsageFigures(tokens: .init(newInput: n, cacheRead: cache), cost: cost)
            }
        }
        r.lines = lines; read.report = r; return read
    }

    // MARK: Breakdown

    /// Read the values in place so callers need no second array of figures.
    public static func rowTotal(_ total: Double, count: Int, value: (Int) -> Double) -> Double {
        max(total, (0..<count).reduce(0) { $0 + value($1) })
    }

    public static func rowShare(_ values: [ReportMeasure: Double], by m: ReportMeasure, of whole: Double) -> Double {
        whole > 0 ? (values[m] ?? 0) / whole : 0
    }

    public static func tokenShare(_ tokens: Int, of whole: Int) -> Double? {
        whole > 0 ? Double(tokens) / Double(whole) : nil
    }

    /// Thinking is part of output. Only split it out when the report supplies a usable count.
    public static func otherOutput(_ t: UsageTokens) -> (tokens: Int, share: Double)? {
        guard t.thinking > 0, t.thinking <= t.output else { return nil }
        let rest = t.output - t.thinking
        return (rest, Double(rest) / Double(t.total))
    }

    public static func elapsedCount(_ ends: [Double], at x: Double) -> Int {
        ends.count { $0 <= x + 1e-9 }
    }

    /// Keep the order of addition for each measure, including the combined tokens in each bar.
    public static func replayRow(_ m: ReportMeasure, new: [Double], cached: [Double], usd: [Double],
                                 count: Int, total: Double, values: inout [ReportMeasure: Double]) -> Double {
        for k in ReportMeasure.allCases {
            values[k] = k.used(new: new, cached: cached, usd: usd).prefix(count).reduce(0, +)
        }
        return total > 0 ? min(1, values[m]! / total) : 0
    }

    public static func value(_ values: [Double], ends: [Double], at x: Double) -> Double {
        zip(ends, values).reduce(0) { $1.0 <= x + 1e-9 ? $0 + $1.1 : $0 }
    }

    public static func cost(ends: [Double], count: Int, at x: Double, cost: (Int) -> UsageCost) -> UsageCost {
        zip(ends, 0..<count).reduce(into: UsageCost()) { if $1.0 <= x + 1e-9 { $0 += cost($1.1) } }
    }

    public static func remains(_ whole: [Double], count: Int, values: (Int) -> [Double]) -> [Double] {
        whole.indices.map { i in
            max(0, whole[i] - (0..<count).reduce(0) { sum, index in
                let line = values(index)
                return sum + (line.indices.contains(i) ? line[i] : 0)
            })
        }
    }

    public static func matchesRemainder(_ amount: Double, value: Double, measure: ReportMeasure) -> Bool {
        abs(amount - value) <= (measure == .cost ? max(1, amount) * 1e-9 : 0)
    }

    public static func barTotal(_ parts: [ReportBarPart], _ m: ReportMeasure) -> Double {
        parts.reduce(0) { $0 + $1.value(m) }
    }

    public static func parts(_ b: UsageBar) -> [ReportBarPart] {
        func part(_ p: Provider?, _ f: UsageFigures) -> ReportBarPart { .init(provider: p, new: ReportMeasure.new.of(f), cached: ReportMeasure.cached.of(f), usd: f.cost.usd ?? 0, unpriced: f.cost.usd == nil) }
        var out = Provider.allCases.compactMap { p in b.parts.first { $0.provider == p && $0.figures.tokens.total > 0 }.map { part(p, $0.figures) } }
        let all = part(nil, b.figures)
        let priced = b.parts.reduce(0) { $0 + $1.figures.cost.priced }
        let rest = ReportBarPart(provider: nil, new: all.new - out.reduce(0) { $0 + $1.new }, cached: all.cached - out.reduce(0) { $0 + $1.cached },
                            usd: max(0, all.usd - out.reduce(0) { $0 + $1.usd }), unpriced: b.figures.cost.priced == priced)
        if rest.new > 0.5 || rest.cached > 0.5 { out.append(rest) }
        return out
    }

    /// The breakdown may be truncated or cover a completely different dimension. Every bar still has all its providers.
    public static func sources(_ report: UsageReport) -> [ReportSource] {
        var sums: [Provider: UsageFigures] = [:], known = UsageFigures()
        for bar in report.bars {
            for part in bar.parts {
                sums[part.provider, default: .init()] += part.figures
                known += part.figures
            }
        }
        let total = report.total
        // A complete chat breakdown is already a distinct count, unless a chat spans providers.
        let completeChats = report.query.by == .chat && report.rowsLeftOut == 0 && total.chats == report.rows.count && known.tokens == total.tokens
            && report.rows.allSatisfy { $0.provider != nil && !$0.id.isEmpty }
        var result = Provider.allCases.compactMap { p -> ReportSource? in
            guard var f = sums[p], f.tokens.total > 0 else { return nil }
            if report.query.provider == p || sums.count == 1 && f.tokens == total.tokens { f.chats = total.chats }
            else if completeChats { f.chats = report.rows.count { $0.provider == p } }
            else if report.query.by == .provider { f.chats = report.rows.first { $0.id == p.rawValue }?.figures.chats }
            return .init(provider: p, figures: f)
        }
        if known.tokens.total < total.tokens.total {
            let t = total.tokens, k = known.tokens
            let tokens = UsageTokens(newInput: t.newInput - k.newInput, cacheRead: t.cacheRead - k.cacheRead,
                                     cacheWrite5m: t.cacheWrite5m - k.cacheWrite5m, cacheWrite1h: t.cacheWrite1h - k.cacheWrite1h,
                                     output: t.output - k.output, thinking: t.thinking - k.thinking)
            let cost = UsageCost(usd: max(0, (total.cost.usd ?? 0) - (known.cost.usd ?? 0)), priced: max(0, total.cost.priced - known.cost.priced),
                                 unpriced: max(0, total.cost.unpriced - known.cost.unpriced), fast: max(0, total.cost.fast - known.cost.fast))
            result.append(.init(provider: nil, figures: .init(tokens: tokens, cost: cost)))
        }
        return result.sorted { $0.figures.tokens.total > $1.figures.tokens.total }
    }

    public static func saving(_ report: UsageReport, incomplete: Bool) -> (amount: Double, partial: Bool)? {
        let c = report.total.cost
        if let saved = c.savedByCache { return (saved, incomplete || c.isFloor) }
        // Only show a subtotal if a priced part actually used the cache. A missing part could even be negative.
        guard c.unpriced > 0 else { return nil }
        let known = report.bars.flatMap(\.parts).compactMap { p -> Double? in
            let t = p.figures.tokens
            return t.cacheRead + t.cacheWrite > 0 ? p.figures.cost.savedByCache : nil
        }
        guard !known.isEmpty else { return nil }
        return (known.reduce(0, +), true)
    }

    // MARK: Account shares

    /// Round the sum down like the meter, then give the spare points to the
    /// largest fractions. Only the displayed shares take part, so an unknown
    /// gap never goes to a Mac. Each list uses the Macs' displayed subtotal.
    public static func wholeShares(_ points: [Double], subtotal: Double? = nil) -> [Double] {
        let total = subtotal ?? ((points.reduce(0, +) * 1e6).rounded() / 1e6).rounded(.down)
        var whole = points.map { $0.rounded(.down) }
        let extra = total - whole.reduce(0, +)
        guard extra > 0, extra <= Double(points.count) else { return whole }
        let fractions = zip(points, whole).map { (($0 - $1) * 1e6).rounded() }
        let order = points.indices.sorted { (fractions[$0], -$0) > (fractions[$1], -$1) }
        for i in order.prefix(Int(extra)) { whole[i] += 1 }
        return whole
    }

    /// Already ordered by share. The ranges have the same underlying scale,
    /// so the low and high ends of the combined row add independently.
    public static func detailRows(_ parts: [LimitShare.Part], restName: @autoclosure () -> String) -> [LimitShare.Part] {
        guard parts.count > 5 else { return parts }
        var rest = parts[4]
        rest.name = restName()
        for part in parts.dropFirst(5) {
            rest.points.middle += part.points.middle
            rest.points.low += part.points.low
            rest.points.high += part.points.high
        }
        return Array(parts.prefix(4)) + [rest]
    }
}
