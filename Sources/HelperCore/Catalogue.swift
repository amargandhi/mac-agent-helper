import CryptoKit
import Foundation

/// A calendar day, written 2026-12-26. Prices start at midnight UTC.
public struct Day: Codable, Sendable, Hashable, Comparable, CustomStringConvertible {
    public let text: String
    public var description: String { text }
    static let calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    public init?(_ s: String) {
        guard s.utf8.count == 10, s.utf8.enumerated().allSatisfy({ $0.offset == 4 || $0.offset == 7 ? $0.element == 45 : (48...57).contains($0.element) }) else { return nil }
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, DateComponents(calendar: Self.calendar, year: p[0], month: p[1], day: p[2]).isValidDate(in: Self.calendar) else { return nil }
        text = s
    }
    public init(_ d: Date) { let c = Self.calendar.dateComponents([.year, .month, .day], from: d); text = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0) }
    public init(from d: Decoder) throws {
        let c = try d.singleValueContainer(), s = try c.decode(String.self)
        guard let v = Day(s) else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "not a day such as 2026-12-26") }; self = v
    }
    public func encode(to e: Encoder) throws { var c = e.singleValueContainer(); try c.encode(text) }
    public static func < (a: Day, b: Day) -> Bool { a.text < b.text }
    public var start: Date { let p = text.split(separator: "-").compactMap { Int($0) }; return Self.calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) ?? .distantFuture }
    public func adding(_ days: Int) -> Day { Day(start.addingTimeInterval(Double(days) * 86400)) }
}

/// US dollars per million tokens. Nil is not known, and must never be shown or added up as zero.
public struct TokenRates: Codable, Sendable, Equatable {
    public var input: Double, output: Double, cacheRead: Double?, cacheWrite5m: Double?, cacheWrite1h: Double?
    public init(_ input: Double, _ output: Double, _ cacheRead: Double? = nil, _ cacheWrite5m: Double? = nil, _ cacheWrite1h: Double? = nil) { self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite5m = cacheWrite5m; self.cacheWrite1h = cacheWrite1h }
    enum CodingKeys: String, CodingKey { case input, output, cacheRead = "cache_read", cacheWrite5m = "cache_write_5m", cacheWrite1h = "cache_write_1h" }
    var all: [Double?] { [input, output, cacheRead, cacheWrite5m, cacheWrite1h] }
}
/// What the whole request costs once its input passes `tokens`.
public struct LongRates: Codable, Sendable, Equatable {
    public var tokens: Int, rates: TokenRates
    public init(tokens: Int, rates: TokenRates) { self.tokens = tokens; self.rates = rates }
    enum CodingKeys: String, CodingKey { case tokens }
    public init(from d: Decoder) throws { rates = try TokenRates(from: d); tokens = try d.container(keyedBy: CodingKeys.self).decode(Int.self, forKey: .tokens) }
    public func encode(to e: Encoder) throws { try rates.encode(to: e); var c = e.container(keyedBy: CodingKeys.self); try c.encode(tokens, forKey: .tokens) }
}
public struct ModelPrice: Codable, Sendable, Equatable {
    public var from: Day, rates: TokenRates, above: LongRates?, source: String, checked: Day
    public var currency = "USD"
    public enum Basis: String, Codable, Sendable { case firstSeen = "first_seen" }
    public var basis: Basis?              // set only by the automatic check: `from` is the day the lists first showed it, not a published day
    public var owner: Bool?               // set by the owner, so the automatic check only proposes
    public init(from: Day, rates: TokenRates, above: LongRates? = nil, source: String, checked: Day) { self.from = from; self.rates = rates; self.above = above; self.source = source; self.checked = checked }
    enum CodingKeys: String, CodingKey { case from, above, source, checked, currency, basis, owner }
    public init(from d: Decoder) throws {
        rates = try TokenRates(from: d); let c = try d.container(keyedBy: CodingKeys.self)
        from = try c.decode(Day.self, forKey: .from); above = try c.decodeIfPresent(LongRates.self, forKey: .above); source = try c.decode(String.self, forKey: .source); checked = try c.decode(Day.self, forKey: .checked); currency = try c.decode(String.self, forKey: .currency); basis = try c.decodeIfPresent(Basis.self, forKey: .basis); owner = try c.decodeIfPresent(Bool.self, forKey: .owner)
    }
    public func encode(to e: Encoder) throws {
        try rates.encode(to: e); var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(from, forKey: .from); try c.encodeIfPresent(above, forKey: .above); try c.encode(source, forKey: .source); try c.encode(checked, forKey: .checked); try c.encode(currency, forKey: .currency); try c.encodeIfPresent(basis, forKey: .basis); try c.encodeIfPresent(owner, forKey: .owner)
    }
    /// The rates for one request with this many input tokens, cached ones included.
    public func rates(inputTokens n: Int) -> TokenRates { if let a = above, n > a.tokens { a.rates } else { rates } }
}

public struct CatalogueModel: Codable, Sendable, Equatable, Identifiable {
    public var id: String                 // exact, or a prefix ending in *
    public var provider: Provider         // whose price list it is on, not which tool ran it
    public var name: String
    public var prices: [ModelPrice]       // oldest first, one per starting day
    public var proposed: [ModelPrice]?    // waiting for the owner, never used: moved more than three times, or not settled by the automatic check
    public var accepted: ModelPrice?      // the last one the owner accepted
    public var first: ModelPrice?         // for a model the app did not ship: the first price it was given
    public init(id: String, provider: Provider, name: String, prices: [ModelPrice], proposed: [ModelPrice]? = nil, accepted: ModelPrice? = nil) { self.id = id; self.provider = provider; self.name = name; self.prices = prices; self.proposed = proposed; self.accepted = accepted }
    enum CodingKeys: String, CodingKey { case id = "model", provider, name, prices, proposed, accepted, first }
    public func price(at d: Date) -> ModelPrice? { prices.last { $0.from.start <= d } }
    /// Names one proposal by its contents, so what the owner accepts is what the owner was shown.
    public func proposalID(_ p: ModelPrice) -> String {
        struct Key: Encodable { var model: String, price: ModelPrice }
        guard let d = try? Wire.encoder().encode(Key(model: id, price: p)) else { return "p_none" }      // no proposal has this id, so it cannot be accepted
        return "p_" + SHA256.hash(data: d).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
public struct CatalogueLimit: Codable, Sendable, Equatable { public var limit: String, title: String
    public init(_ limit: String, _ title: String) { self.limit = limit; self.title = title } }

/// Facts that change more often than the app does: model prices, rates, titles for limits, the order of the panel, and what the makers have made stale.
/// Agents may correct it with `MacAgentHelper catalogue`. `CatalogueRules` decides what they can put in.
public struct Catalogue: Codable, Sendable, Equatable {
    public var models: [CatalogueModel], limits: [CatalogueLimit], panel: CataloguePanel, stale: [StaleItem], rates: [UseRate]
    public init(models: [CatalogueModel], limits: [CatalogueLimit], panel: CataloguePanel, stale: [StaleItem] = [], rates: [UseRate] = []) { self.models = models; self.limits = limits; self.panel = panel; self.stale = stale; self.rates = rates }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        models = try c.decode([CatalogueModel].self, forKey: .models); limits = try c.decode([CatalogueLimit].self, forKey: .limits); panel = try c.decode(CataloguePanel.self, forKey: .panel)
        stale = try c.decodeIfPresent([StaleItem].self, forKey: .stale) ?? []; rates = try c.decodeIfPresent([UseRate].self, forKey: .rates) ?? []
    }

    /// Lower case, without the [1m] that Claude Code adds for the long context. Nothing else in brackets is known, so it stays.
    static func plain(_ id: String) -> String { let s = id.lowercased(); return s.hasPrefix("claude-") && s.hasSuffix("[1m]") ? String(s.dropLast(4)) : s }
    /// One name for one model, so that a dated or effort name is not asked about on its own. An entry under the exact name comes first.
    func settled(_ id: String) -> String {
        let p = Self.plain(id), key = Self.routed(p)
        if models.contains(where: { $0.id == p || (key != p && Self.rank($0.id, for: p, named: nil) != nil) }) { return p }
        return Self.names[key] ?? key
    }
    private static func rank(_ key: String, for id: String, named: String?) -> Int? {
        if key == id { return .max }; if key == named { return .max - 1 }; guard key.hasSuffix("*") else { return nil }
        if let all = versions[key] { return all.contains(id) || key.dropLast() == id ? .max - 2 : nil }
        return id.hasPrefix(key.dropLast()) ? key.count : nil
    }
    /// Every entry that matches, best first: the exact id, the id a listed name stands for, then the longest prefix.
    func matches(_ id: String, provider: Provider? = nil) -> [CatalogueModel] {
        func ranked(_ key: String) -> [CatalogueModel] {
            let named = Self.names[key]
            return models.compactMap { m in provider == nil || m.provider == provider ? Self.rank(m.id, for: key, named: named).map { (m, $0) } : nil }.sorted { $0.1 > $1.1 }.map(\.0)
        }
        let raw = Self.plain(id), routed = Self.routed(raw)
        return raw == routed ? ranked(raw) : ranked(raw) + ranked(routed)
    }
    public func rate(_ speed: UseRate.Speed, model: String, provider: Provider, plan: String?, at: Date) -> UseRate? {
        let raw = Self.plain(model), routed = Self.routed(raw)
        if raw != routed, let own = best(speed, model: raw, provider: provider, plan: plan, at: at) { return own }
        return best(speed, model: routed, provider: provider, plan: plan, at: at)
    }
    public func offer(_ provider: Provider, plan: String?, at: Date) -> UseRate? { best(.any, model: nil, provider: provider, plan: plan, at: at) }
    private func best(_ speed: UseRate.Speed, model: String?, provider: Provider, plan: String?, at: Date) -> UseRate? {
        let named = model.flatMap { Self.names[$0] }, plan = plan?.lowercased(), words = plan?.split(whereSeparator: { "_- ".contains($0) }) ?? []
        var found: UseRate?, score: (Int, Int, Date)?
        for r in rates where r.provider == provider && r.speed == speed && r.holds(at: at) {
            let rank: Int
            if let model { guard let key = r.model, let n = Self.rank(key, for: model, named: named) else { continue }; rank = n }
            else { guard r.model == nil else { continue }; rank = 0 }
            if let plans = r.plans { guard let plan, plans.contains(where: { $0 == plan || words.contains($0[...]) }) else { continue } }
            let next = (rank, r.plans == nil ? 0 : 1, r.from ?? Date.distantPast)
            if let score, next <= score { continue }; found = r; score = next
        }
        return found
    }
    /// `provider` is whose price list to look on; nil looks on all of them.
    public func model(_ id: String, provider: Provider? = nil) -> CatalogueModel? { matches(id, provider: provider).first }
    /// Nil when there is no confirmed price for that model on that date. Say so; never fall back to zero or to a similar model.
    public func price(model id: String, provider: Provider? = nil, at: Date = Date()) -> ModelPrice? { matches(id, provider: provider).lazy.compactMap { $0.price(at: at) }.first }
    public func title(model id: String) -> String? {
        let key = Self.plain(id)
        return model(id)?.name ?? Self.unlisted[key] ?? models.first { Self.usageGroups[$0.id] == key }?.name
    }
    public func title(limit key: String) -> String? { limits.first { $0.limit == key }?.title }
    /// Models with no price on that date, each once. Names such as <synthetic> are not models, and those a maker gives no price for are not missing one.
    public func unknownModels(in ids: some Sequence<String>, at: Date = Date()) -> [String] { unpriced(ids, at: at).filter { Self.unlisted[$0] == nil } }
    func unpriced(_ ids: some Sequence<String>, at: Date) -> [String] { once(ids).filter { price(model: $0, at: at) == nil } }

    public struct Staleness: Codable, Sendable, Equatable {
        public var unknown: [String], old: [String], unsettled: [String], proposed: Int
        public var needsLook: Bool { !unknown.isEmpty || !old.isEmpty || !unsettled.isEmpty }
    }
    /// Only models in use count: a price nobody needs is not worth an agent's time.
    /// `confirmed` is the last day the public lists agreed with a price, which counts as a check.
    public func staleness(inUse ids: some Sequence<String>, now: Date = Date(), days: Int = 30, confirmed: [String: Day] = [:]) -> Staleness {
        let used = once(ids), limit = Day(now).adding(-days)
        func held(_ id: String) -> (m: CatalogueModel, p: ModelPrice)? { matches(id).lazy.compactMap { m in m.price(at: now).map { (m, $0) } }.first }
        return Staleness(unknown: unknownModels(in: used, at: now), old: used.filter { id in held(id).map { max($0.p.checked, confirmed[id] ?? confirmed[$0.m.id] ?? $0.p.checked) < limit } ?? false },
                         unsettled: used.filter { id in held(id).map { m, p in p.owner != true && m.accepted != p && matches(id).flatMap({ $0.proposed ?? [] }).contains { $0.basis == .firstSeen && $0.from > p.checked } } ?? false },
                         proposed: models.reduce(0) { $0 + ($1.proposed?.count ?? 0) })
    }
    private func once(_ ids: some Sequence<String>) -> [String] { Array(Set(ids.map(settled).filter { !$0.isEmpty && !$0.hasPrefix("<") && $0 != "unknown" })).sorted() }
}
