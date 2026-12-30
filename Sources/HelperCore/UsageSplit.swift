import Foundation

/// How the rise of one limit splits between the owner's Macs and work that none of them saw: a phone, the web, cloud agents, another computer.
/// The provider's own figure counts all of it. The Macs' requests, weighed by the learned work for 1%, explain their share; the rest is `other`.
/// Codes and values only: every word a person reads is written elsewhere. Unknown is never zero.
public struct UsageSplit: Codable, Sendable, Hashable {
    public enum Why: String, Codable, Sendable {
        case noReading      // the provider's figure was not read in this time
        case notLearned     // the work for 1% is not learned yet, so requests cannot be turned into points
        case macsUnread     // a Mac's requests for this time are not all read: see `unread`
        case reset          // the limit reset while it was not read, so this part of the rise is not known
        case unpriced       // more than a tenth of the requests have no price, so they cannot be weighed
    }
    public struct Part: Codable, Sendable, Hashable {
        public var from: Date, to: Date
        public var rose: Double?                    // percentage points the provider's figure rose. nil: not read in this time
        public var macs: [String: Double]?          // points each Mac's requests for this account explain, by Mac id. "" is a Mac that is not known. nil: not known
        public var unassigned: Double?              // points of requests on these Macs for this provider whose account is not known. Part of `macs` in no way
        public var other: Double?                   // the rest: not seen on these Macs. nil: not known
        public var otherLow: Double?, otherHigh: Double?   // how far `other` can be off. With `other` nil, what is still known: at least, at most
        public var why: Why?                        // why something above is nil. nil: everything here is known
        public init(from: Date, to: Date) { self.from = from; self.to = to }
        enum CodingKeys: String, CodingKey { case from, to, rose, macs, unassigned, other, why, otherLow = "other_low", otherHigh = "other_high" }
    }
    public var account: String, window: String
    public var from: Date, to: Date
    public var step: Double                         // seconds in each part: 3600 or 86400
    public var parts: [Part]
    public var total: Part                          // the whole time. Its `why` is set when any part is not known: then `other` is what the known parts hold
    public var size: Double?, sizeLow: Double?, sizeHigh: Double?   // list-price dollars of work that takes 1%, and how far that can be off
    public var unread: [String]? = nil              // Macs whose requests are not all read for this time
    public var missed: [String]? = nil              // Macs with chats that could not be read: their work, if any, is in `other`
    public var titles: [String: String]? = nil      // Mac id → its name in the owner's list
    public var at: Date
    public init(account: String, window: String, from: Date, to: Date, step: Double, parts: [Part], total: Part, at: Date) { self.account = account; self.window = window; self.from = from; self.to = to; self.step = step; self.parts = parts; self.total = total; self.at = at }
    enum CodingKeys: String, CodingKey { case account, window, from, to, step, parts, total, size, unread, missed, titles, at, sizeLow = "size_low", sizeHigh = "size_high" }
}

/// What a split is asked for. The windows, aliases and plan are those of the pace (`PaceAsk`).
public struct SplitAsk: Sendable {
    public var pace: PaceAsk, window: String, from: Date, to: Date, step: Double
    public var macs: [String: String]               // the other Macs on the owner's list now, id → name
    public init(pace: PaceAsk, window: String, from: Date, to: Date, step: Double, macs: [String: String]) { self.pace = pace; self.window = window; self.from = from; self.to = to; self.step = step; self.macs = macs }
}
/// HistoryKit.HistoryEngine. Only when somebody asks: nothing here runs by itself.
public protocol UsageSplitting: Sendable { func usageSplit(_ ask: SplitAsk, prices: any PriceBook, now: Date) async throws -> UsageSplit }

/// The arithmetic of a split, apart from the database so it can be checked on made-up figures.
public enum SplitMath {
    /// One rise of the provider's figure, and the time its requests are looked for in: after the rise before it, up to this reading.
    public struct Rise: Sendable, Hashable {
        public var from: Double, to: Double, points: Double
        public var reset: Bool                      // the figure dropped to a new period while it was not read: the rise is not known
        public init(from: Double, to: Double, points: Double, reset: Bool = false) { self.from = from; self.to = to; self.points = points; self.reset = reset }
    }
    /// The weighed requests in one rise's time. Weights are list-price dollars of work, as the pace uses them.
    public struct Seen: Sendable, Hashable {
        public var macs: [String: Double] = [:]     // this account, by Mac id
        public var unassigned = 0.0                 // this provider, account not known
        public var unpriced = 0, tokens = 0         // tokens without a price, and all tokens
        public var known = true                     // every Mac's requests are read for this time
        public init() {}
        public var any: Bool { tokens > 0 }
        public var weighed: Bool { unpriced * 10 <= tokens }
    }
    public struct Size: Sendable, Hashable {
        public var work: Double, low: Double, high: Double
        public init(work: Double, low: Double, high: Double) { self.work = work; self.low = low; self.high = high }
    }
    /// A longer silence than this, with a drop across it, means a reset that was not seen.
    public static let longGap: Double = 3 * 3600

    /// The rises in `[from, to]`. Readings before `from` only set where the first one starts.
    /// A small dip and its recovery is not a rise: the figure counts from the highest it reached. A drop of more than 1.5 points is a new period.
    public static func rises(_ readings: [SeriesPoint], from: Double, to: Double) -> [Rise] {
        var out: [Rise] = [], base: Double?, anchor: Double?, last: Double?
        for p in readings {
            guard let v = p.value, v.isFinite else { continue }
            let t = p.at.timeIntervalSince1970
            guard t <= to else { break }
            defer { last = t }
            guard let b = base, let a = anchor, let l = last else { base = v; anchor = t; continue }
            if b - v > 1.5 {
                // A new period. Seen as it happened, its first rise is `v`. Across a long silence nobody knows how much came before the reset.
                if t >= from, v > 0 { out.append(Rise(from: a, to: t, points: v, reset: t - l > longGap)) }
                base = v; anchor = t; continue
            }
            let rise = ((v - b) * 1000).rounded() / 1000
            if rise > 0 { if t >= from { out.append(Rise(from: a, to: t, points: rise)) }; base = v; anchor = t }
        }
        return out
    }

    /// Parts of `step` seconds from `from` to `to`, each with the rises that ended in it. `edges` are the starts of the parts and the end of the last.
    public static func split(edges: [Double], rises: [Rise], seen: [Seen], read: [ClosedRange<Double>], size: Size?) -> [UsageSplit.Part] {
        precondition(rises.count == seen.count)
        var out: [UsageSplit.Part] = []
        var i = 0
        for (a, b) in zip(edges, edges.dropFirst()) {
            var part = UsageSplit.Part(from: Date(timeIntervalSince1970: a), to: Date(timeIntervalSince1970: b))
            var mine: [(Rise, Seen)] = []
            while i < rises.count, rises[i].to < b { if rises[i].to >= a { mine.append((rises[i], seen[i])) }; i += 1 }
            let wasRead = read.contains { $0.lowerBound < b && $0.upperBound >= a }
            guard wasRead || !mine.isEmpty else { part.why = .noReading; out.append(part); continue }
            fill(&part, mine, size)
            out.append(part)
        }
        return out
    }

    static func fill(_ part: inout UsageSplit.Part, _ list: [(rise: Rise, seen: Seen)], _ size: Size?) {
        let rose = list.reduce(0) { $0 + $1.rise.points }
        part.rose = round(rose)
        if list.contains(where: { $0.rise.reset }) { part.why = .reset }
        else if list.contains(where: { !$0.seen.known }) { part.why = .macsUnread }
        else if list.contains(where: { !$0.seen.weighed }) { part.why = .unpriced }
        // Rises without a single request of this provider on any Mac are elsewhere, whatever 1% is worth.
        let alone = list.filter { !$0.seen.any }.reduce(0) { $0 + $1.rise.points }
        guard let size else {
            if part.why == nil { part.why = .notLearned; part.otherLow = round(alone); part.otherHigh = round(rose) }
            return
        }
        var macs: [String: Double] = [:], unassigned = 0.0
        for (_, s) in list { for (m, w) in s.macs { macs[m, default: 0] += w }; unassigned += s.unassigned }
        let ours = macs.values.reduce(0, +)
        let pointsOurs = ours / size.work, pointsUnassigned = unassigned / size.work
        // More explained than the figure rose: the provider gave more, or 1% is worth more now. Nothing is left over then.
        let scale = pointsOurs + pointsUnassigned > rose && pointsOurs + pointsUnassigned > 0 ? rose / (pointsOurs + pointsUnassigned) : 1
        part.macs = macs.mapValues { round($0 / size.work * scale) }
        part.unassigned = round(pointsUnassigned * scale)
        guard part.why == nil else {
            // What these Macs did is still at least this; how much came from elsewhere is not known.
            part.otherHigh = round(max(0, rose - ours / size.high)); return
        }
        part.other = round(max(0, rose - (pointsOurs + pointsUnassigned) * scale))
        part.otherLow = round(max(alone, rose - (ours + unassigned) / size.low))
        part.otherHigh = round(max(0, rose - ours / size.high))
        part.otherLow = min(part.otherLow!, part.other!); part.otherHigh = max(part.otherHigh!, part.other!)
    }

    /// The whole time from its parts. Known parts add up; when any is not known, `why` says so and `other` is what the known parts hold.
    public static func total(_ parts: [UsageSplit.Part], from: Date, to: Date) -> UsageSplit.Part {
        var t = UsageSplit.Part(from: from, to: to)
        func add(_ a: Double?, _ b: Double?) -> Double? { a.map { $0 + (b ?? 0) } ?? b }
        var macs: [String: Double]? = nil
        for p in parts {
            t.rose = add(t.rose, p.rose); t.unassigned = add(t.unassigned, p.unassigned)
            if let m = p.macs { macs = macs ?? [:]; for (k, v) in m { macs![k, default: 0] += v } }
            if p.why == nil { t.other = add(t.other, p.other); t.otherLow = add(t.otherLow, p.otherLow); t.otherHigh = add(t.otherHigh, p.otherHigh) }
            else if t.why == nil || t.why == .noReading { t.why = p.why }
        }
        t.macs = macs.map { $0.mapValues(round) }
        for k in [\UsageSplit.Part.rose, \.unassigned, \.other, \.otherLow, \.otherHigh] { t[keyPath: k] = t[keyPath: k].map(round) }
        if t.rose == nil { t.why = .noReading }
        return t
    }

    /// The work for 1% from the stretches the pace learned: its upper quarter, as the pace uses it, with the middle and the upper tenth as the range.
    /// Work elsewhere only makes 1% look smaller, so the middle is the lowest it can be.
    public static func size(_ stretches: [(points: Double, weight: Double)]) -> Size? {
        let r = stretches.filter { $0.points > 0 && $0.weight > 0 }.map { $0.weight / $0.points }.sorted()
        guard r.count >= 3, stretches.reduce(0, { $0 + $1.points }) >= 5 else { return nil }
        func q(_ part: Double) -> Double { let at = part * Double(r.count - 1), i = Int(at); return i + 1 < r.count ? r[i] + (at - Double(i)) * (r[i + 1] - r[i]) : r[i] }
        let work = q(0.75)
        return Size(work: work, low: min(q(0.5), work * 0.9), high: max(q(0.9), work * 1.1))
    }

    static func round(_ v: Double) -> Double { (v * 10).rounded() / 10 }

    /// Starts of whole hours or local days from `from`, and `to` at the end.
    public static func edges(from: Date, to: Date, step: Double, calendar: Calendar = .current) -> [Double] {
        let unit: Calendar.Component = step >= 86400 ? .day : .hour
        var out: [Double] = [], d = calendar.dateInterval(of: unit, for: from)?.start ?? from
        while d < to { out.append(max(d, from).timeIntervalSince1970); guard let n = calendar.date(byAdding: unit, value: 1, to: d) else { break }; d = n }
        out.append(to.timeIntervalSince1970)
        return out
    }
}
