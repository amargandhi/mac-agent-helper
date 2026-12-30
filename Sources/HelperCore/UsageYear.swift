import Foundation

/// A year of days, for a picture in squares or a few facts in words. Everything that has to be decided is decided here: how strong each day is,
/// what an empty day means, the runs of days, the busiest day and the months. Whoever shows it only draws it. See `usage-year` in docs/CONTRACT.md.
/// The figures of a day are those of its bar in a `UsageReport` of the same dates: cached and uncached tokens, and the same estimate.
public struct UsageYear: Codable, Sendable, Equatable {
    public enum Measure: String, Codable, Sendable, CaseIterable { case tokens, cost, chats }
    public struct Day: Codable, Sendable, Equatable {
        public var n: Int                 // which day, from `from`. A day without use has no line
        public var tokens: Int, chats: Int
        public var usd: Double?           // at API prices. nil: none of it has a price
        public var isFloor: Bool?         // some of it has no price, so it is at least that
        public var model: Int?            // the one with the most tokens, as a place in `models`. nil: not known
        /// 1 to 4 for tokens, cost and chats, in this order. 0: there is no figure for it.
        public var levels: [Int] = [0, 0, 0]
        public init(n: Int, tokens: Int, chats: Int, usd: Double? = nil, isFloor: Bool? = nil, model: Int? = nil) { self.n = n; self.tokens = tokens; self.chats = chats; self.usd = usd; self.isFloor = isFloor; self.model = model }
        enum CodingKeys: String, CodingKey { case n, tokens, chats, usd, isFloor = "floor", model, levels }
        public func value(_ m: Measure) -> Double? { switch m { case .tokens: Double(tokens); case .chats: Double(chats); case .cost: usd } }
        public func level(_ m: Measure) -> Int { let i = Measure.allCases.firstIndex(of: m)!; return i < levels.count ? levels[i] : 0 }
    }
    /// Why days have no line. `before`: there is no record of that time. `unknown`: it has not been read whole on every Mac. `none`: counted, and nothing was used.
    public enum Empty: String, Codable, Sendable { case before, unknown, none }
    public struct Gap: Codable, Sendable, Equatable { public var from: Int, to: Int, why: Empty; public init(_ from: Int, _ to: Int, _ why: Empty) { self.from = from; self.to = to; self.why = why } }
    /// Days one after another with use, by first and last day.
    public struct Run: Codable, Sendable, Equatable { public var from: Int, to: Int; public var days: Int { to - from + 1 }; public init(_ from: Int, _ to: Int) { self.from = from; self.to = to } }
    public struct Month: Codable, Sendable, Equatable { public var from: Int, to: Int, start: Date, active: Int, tokens: Int, chats: Int, usd: Double?, isFloor: Bool?
        /// A month without use says why, like its days. One day that was not read makes the whole month `unknown`.
        public var why: Empty?
        enum CodingKeys: String, CodingKey { case from, to, start, active, tokens, chats, usd, isFloor = "floor", why } }
    public struct Facts: Codable, Sendable, Equatable {
        /// Chats are counted on each of their days, so their sum here is `chat_days` and not a number of chats.
        public var total: Double?, isFloor: Bool?, busiest: Int?
        /// The most that levels 1, 2 and 3 hold: the quarters of the days with use, never parts of the largest day.
        public var steps: [Double] = []
        enum CodingKeys: String, CodingKey { case total, isFloor = "floor", busiest, steps }
    }
    public var from: Date, to: Date, zone: String, length: Int
    /// When the first request with this choice was, of all that was ever counted, and the calendar years since then.
    public var first: Date?, years: [Int]
    public var days: [Day], gaps: [Gap], months: [Month], models: [String]
    /// The run that goes on today. A day that has nothing yet does not end the run of yesterday. nil in a year that is over.
    public var current: Run?, longest: Run?
    public var active: Int
    public var tokens: Facts, cost: Facts, chats: Facts
    /// Different chats in the whole time.
    public var distinctChats: Int
    /// Hours with new requests that were too many to add up for this answer.
    public var adding: Int?
    /// How many days were added up for this answer. The others had not changed.
    public var summed: Int
    enum CodingKeys: String, CodingKey { case from, to, zone, length, first, years, days, gaps, months, models, current, longest, active, tokens, cost, chats, distinctChats = "distinct_chats", adding, summed }

    /// `isCounted`: whether day n was read whole on every Mac.
    public init(from: Date, to: Date, zone: String, first: Date?, days: [Day], models: [String], distinctChats: Int, adding: Int? = nil, summed: Int = 0, now: Date, isCounted: (Int) -> Bool) {
        self.from = from; self.to = to; self.zone = zone; self.first = first; self.models = models; self.distinctChats = distinctChats; self.adding = adding; self.summed = summed
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: zone) ?? .current
        let start = c.startOfDay(for: from), last = c.dateComponents([.day], from: start, to: c.startOfDay(for: to.addingTimeInterval(-0.001))).day ?? 0
        length = last + 1; let days = days.filter { $0.n >= 0 && $0.n <= last }.sorted { $0.n < $1.n }
        years = first.map { Array(min(c.component(.year, from: $0), c.component(.year, from: now))...c.component(.year, from: now)) } ?? []
        active = days.count

        // The four levels are the person's own quarters: one huge day is one dark square and does not make the others pale.
        var facts: [Measure: Facts] = [:], out = days
        for (at, m) in Measure.allCases.enumerated() {
            let values = days.compactMap { d in d.value(m).flatMap { $0 > 0 ? $0 : nil } }.sorted(); var f = Facts()
            guard let top = values.last else { if m != .cost || days.allSatisfy({ $0.usd != nil }) { f.total = 0 } else { f.isFloor = true }; facts[m] = f; continue }
            f.total = values.reduce(0, +); f.steps = (1...3).map { values[Int((Double($0 * values.count) / 4).rounded(.up)) - 1] }
            f.busiest = days.first { $0.value(m) == top }?.n
            if m == .cost, days.contains(where: { $0.usd == nil || $0.isFloor == true }) { f.isFloor = true }
            for i in days.indices { guard let v = days[i].value(m), v > 0 else { continue }; out[i].levels[at] = v == top ? 4 : 1 + f.steps.count { v > $0 } }
            facts[m] = f
        }
        self.days = out; tokens = facts[.tokens]!; cost = facts[.cost]!; chats = facts[.chats]!

        var runs: [Run] = []; for d in days { if let r = runs.last, r.to == d.n - 1 { runs[runs.count - 1].to = d.n } else { runs.append(.init(d.n, d.n)) } }
        // Of two as long, the later one.
        longest = runs.max { $0.days < $1.days || $0.days == $1.days && $0.from < $1.from }
        let isNow = c.isDate(to.addingTimeInterval(-0.001), inSameDayAs: now); current = isNow ? runs.last.flatMap { $0.to >= last - 1 ? $0 : nil } : nil

        // The day of the first record is one that counts: there may be only a chat's end in it.
        let begins = first.map { c.dateComponents([.day], from: start, to: c.startOfDay(for: $0)).day ?? 0 } ?? length, used = Set(days.map(\.n))
        gaps = []; for n in 0..<length where !used.contains(n) {
            let why: Empty = n < begins ? .before : isCounted(n) ? .none : .unknown
            if let g = gaps.last, g.to == n - 1, g.why == why { gaps[gaps.count - 1].to = n } else { gaps.append(.init(n, n, why)) }
        }
        months = []; var a = 0
        while a < length {
            let d = c.date(byAdding: .day, value: a, to: start) ?? start, next = c.dateInterval(of: .month, for: d)?.end ?? to
            let b = min(length, max(a + 1, c.dateComponents([.day], from: start, to: next).day ?? length)), part = days.filter { $0.n >= a && $0.n < b }, priced = part.compactMap(\.usd)
            months.append(.init(from: a, to: b - 1, start: c.startOfDay(for: d), active: part.count, tokens: part.reduce(0) { $0 + $1.tokens }, chats: part.reduce(0) { $0 + $1.chats }, usd: priced.isEmpty ? part.isEmpty ? 0 : nil : priced.reduce(0, +), isFloor: part.contains { $0.usd == nil || $0.isFloor == true } ? true : nil))
            if part.isEmpty { let all = Set(gaps.filter { $0.from < b && $0.to >= a }.map(\.why)); months[months.count - 1].why = all.contains(.unknown) ? .unknown : all.contains(.none) ? Empty.none : .before }
            a = b
        }
    }

    public var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: zone) ?? .current; return c }
    public func start(of n: Int) -> Date { let c = calendar; return c.startOfDay(for: c.date(byAdding: .day, value: n, to: c.startOfDay(for: from)) ?? from) }
    public subscript(_ m: Measure) -> Facts { switch m { case .tokens: tokens; case .cost: cost; case .chats: chats } }

    /// The dates of what was asked: nil is the twelve months up to today, in which the same date a year ago is not; a number is that calendar year.
    /// `weeks`: this week and the ones before it, whole weeks as `c` begins them, for a small picture whose figures are only about what it shows.
    public static func dates(year: Int?, weeks: Int? = nil, now: Date, _ c: Calendar) throws -> (from: Date, to: Date) {
        if let weeks {
            guard (1...53).contains(weeks), year == nil else { throw Failure(.usage, "Weeks go from 1 to 53, without a year.", fix: "MacAgentHelper usage year --weeks 24") }
            let today = c.startOfDay(for: now), back = (c.component(.weekday, from: today) - c.firstWeekday + 7) % 7 + (weeks - 1) * 7
            return (c.startOfDay(for: c.date(byAdding: .day, value: -back, to: today) ?? today), now)
        }
        if let year {
            guard (2000...c.component(.year, from: now)).contains(year), let a = c.date(from: DateComponents(year: year, month: 1, day: 1)), let b = c.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else { throw Failure(.usage, "That is not a year with use.", fix: "MacAgentHelper usage year \(c.component(.year, from: now))") }
            return (a, min(b, now))
        }
        let today = c.startOfDay(for: now), ago = c.date(byAdding: .year, value: -1, to: today) ?? today
        return (c.startOfDay(for: c.date(byAdding: .day, value: 1, to: ago) ?? ago), now)
    }
}
extension UsageYear {
    /// Without a year, weeks or dates, ask for the twelve months up to today.
    public struct Ask: Hashable, Sendable {
        /// `weeks` in place of a year: this one and those before it. Weeks start as they do for the person who asks.
        public var year: Int?, weeks: Int?, account: String?, mac: String?, provider: Provider?, model: String?, app: String?, project: String?, chat: String?
        public var providers: [Provider]? = nil
        public var from: Date? = nil, to: Date? = nil
        public init(year: Int? = nil, weeks: Int? = nil, account: String? = nil, mac: String? = nil, provider: Provider? = nil, model: String? = nil, app: String? = nil, project: String? = nil, chat: String? = nil) {
            self.year = year; self.weeks = weeks; self.account = account; self.mac = mac; self.provider = provider; self.model = model; self.app = app; self.project = project; self.chat = chat
        }
        public func args(zone: TimeZone = .current, firstWeekday: Int = Calendar.current.firstWeekday) -> [String: JSONValue] {
            var a: [String: JSONValue] = ["zone": .string(zone.identifier)]; a["year"] = year.map { .number(Double($0)) }
            func instant(_ date: Date) -> JSONValue {
                let seconds = date.timeIntervalSince1970
                return .string(date.ISO8601Format(.init(includingFractionalSeconds: seconds != seconds.rounded())))
            }
            a["from"] = from.map(instant); a["to"] = to.map(instant)
            if let providers {
                let ordered = Provider.allCases.filter(providers.contains)
                if provider == nil, ordered.count == 1, let only = ordered.first { a["provider"] = .string(only.rawValue) }
                else { a["providers"] = .array(ordered.map { .string($0.rawValue) }) }
            }
            if let weeks { a["weeks"] = .number(Double(weeks)); a["first_weekday"] = .number(Double(firstWeekday)) }
            for (k, v) in [("account", account), ("mac", mac), ("provider", provider?.rawValue), ("model", model), ("app", app), ("project", project), ("chat", chat)] { if let v { a[k] = .string(v.isEmpty ? "unknown" : v) } }
            return a
        }
    }
}
/// Kept apart from UsageCounting, so a history without it still works.
public protocol UsageYears: Sendable { func usageYear(_ q: UsageQuery, prices: PriceBook?, macs: [String: String], now: Date) async throws -> UsageYear }
