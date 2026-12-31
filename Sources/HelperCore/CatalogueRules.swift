import Foundation

/// What may go in the catalogue. Checked when an agent sets it, when it arrives from another Mac, and when the file is read.
public enum CatalogueRules {
    public static let maxBytes = 262_144, maxModels = 500, maxRates = 300, maxLimits = 200, maxPrices = 40, maxProposed = 5, maxDollars = 1000.0, maxAhead = 60, jump = 3.0

    static func no(_ s: String, fix: String? = nil) -> Failure { Failure(.usage, s + " The catalogue was not changed.", fix: fix ?? "MacAgentHelper catalogue --help") }
    static func q(_ s: String) -> String { "\"" + Text.safe(s, max: 60).replacingOccurrences(of: "\"", with: "'") + "\"" }

    // MARK: Reading what an agent sent
    /// An unknown field is refused, not ignored, so nobody believes something was saved that was not.
    static func fields(_ v: JSONValue, _ allowed: Set<String>, _ what: String) throws -> [String: JSONValue] {
        guard case .object(let o) = v else { throw no("\(what) must be a JSON object.") }
        if let k = o.keys.sorted().first(where: { !allowed.contains($0) }) { throw no("\(what) cannot have a field called \(q(k)). Allowed: \(allowed.sorted().joined(separator: ", ")).") }
        return o
    }
    static func typed<T: Decodable>(_ t: T.Type, _ v: JSONValue, _ what: String) throws -> T {
        do { return try Wire.decode(t, from: v) } catch let e as DecodingError {
            let (path, why): ([CodingKey], String) = switch e {
            case .keyNotFound(let k, let c): (c.codingPath + [k], "is missing")
            case .valueNotFound(_, let c): (c.codingPath, "is empty")
            case .typeMismatch(_, let c): (c.codingPath, "has the wrong kind of value")
            case .dataCorrupted(let c): (c.codingPath, "is not allowed here")
            @unknown default: ([], "could not be read")
            }
            throw no("\(what): \(path.last.map { q($0.stringValue) } ?? "the value") \(why).")
        }
    }
    private static let rateFields: Set = ["input", "output", "cache_read", "cache_write_5m", "cache_write_1h"]
    static func price(_ v: JSONValue, source: String?, today: Day) throws -> ModelPrice {
        var o = try fields(v, rateFields.union(["from", "above", "source", "checked", "currency"]), "A price")
        if let a = o["above"], a != .null { _ = try fields(a, rateFields.union(["tokens"]), "The price above a size") }
        if o["source"] == nil { o["source"] = source.map { .string($0) } }
        guard o["source"] != nil else { throw no("A price needs the page it was read from.", fix: "Add --source https://… with the provider's own pricing page.") }
        if o["checked"] == nil { o["checked"] = .string(today.text) }; if o["currency"] == nil { o["currency"] = "USD" }
        return try typed(ModelPrice.self, .object(o), "A price")
    }
    enum Edit { case model(id: String, provider: Provider?, name: String?, prices: [ModelPrice]), limit(CatalogueLimit), panel(JSONValue), stale(StaleItem), rate(UseRate) }
    static func edit(_ v: JSONValue, source: String?, today: Day) throws -> Edit {
        if v["model"] != nil {
            let o = try fields(v, ["model", "provider", "name", "prices"], "A model")
            guard let id = o["model"]?.string else { throw no("model must be text.") }
            var prices: [ModelPrice] = []
            if let p = o["prices"] { guard case .array(let a) = p else { throw no("prices must be a list.") }; prices = try a.map { try price($0, source: source, today: today) } }
            guard Set(prices.map(\.from)).count == prices.count else { throw no("\(q(id)) has two prices from the same day. Use one for each day.") }
            return .model(id: Catalogue.plain(id), provider: try o["provider"].map { try typed(Provider.self, $0, "provider (\(Provider.idList))") }, name: try o["name"].map { try typed(String.self, $0, "name") }, prices: prices)
        }
        if v["limit"] != nil { _ = try fields(v, ["limit", "title"], "A limit"); return .limit(try typed(CatalogueLimit.self, v, "A limit")) }
        if v["panel"] != nil {
            return .panel(try fields(v, ["panel"], "The panel")["panel"]!)
        }
        if let s = v["stale"] { _ = try fields(v, ["stale"], "A stale item"); return .stale(try stale(s, source: source, today: today)) }
        if let r = v["rate"] { _ = try fields(v, ["rate"], "A rate"); return .rate(try rate(r, source: source, today: today)) }
        throw no("Each entry must have model, limit, panel, stale or rate. Nothing else about the app can be changed here.")
    }

    static let useRateFields: Set = ["provider", "model", "speed", "gain", "included", "credits", "plans", "from", "until", "mayEndEarly", "source", "checked", "off"]
    static func rate(_ v: JSONValue, source: String?, today: Day) throws -> UseRate {
        var o = try fields(v, useRateFields, "A rate")
        if o["source"] == nil { o["source"] = source.map { .string($0) } }
        guard o["source"] != nil else { throw no("A rate needs the maker's page.", fix: "Add --source https://… with the maker's own page.") }
        if o["checked"] == nil { o["checked"] = .string(today.text) }
        for k in ["from", "until"] { if let s = o[k]?.string, let d = Day(s) { o[k] = Wire.value(d.start) } }
        let r = try typed(UseRate.self, .object(o), "A rate"); try check(r, today: today); return r
    }

    // MARK: Checking the values
    static func check(_ r: UseRate, today: Day) throws {
        switch r.speed {
        case .fast, .ultrafast:
            guard let model = r.model else { throw no("Fast and Ultrafast need a model.") }; try id(model)
        case .any:
            guard r.model == nil, r.included != nil, r.until != nil else { throw no("An offer needs included and until. Leave out model.") }
        default: throw no("Use fast, ultrafast or any for speed.")
        }
        if let plans = r.plans {
            guard (1...12).contains(plans.count), Set(plans).count == plans.count else { throw no("Give 1 to 12 different plans or leave plans out.") }
            for p in plans {
                guard (1...30).contains(p.utf8.count), p.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 45 }) else { throw no("A plan can only have small letters, digits, _ and -, 30 characters at most.") }
            }
        }
        guard r.included != nil || r.credits != nil else { throw no("A rate needs included or credits.") }
        for (key, figure, low) in [("gain", r.gain, 1.0), ("included", r.included, 0.0), ("credits", r.credits, 1.0)] {
            if let figure { guard figure.isFinite, (low...20).contains(figure) else { throw no("\(key) must be between \(Int(low)) and 20.") } }
        }
        if let from = r.from {
            guard from >= Day("2020-01-01")!.start, Day(from) <= today.adding(366) else { throw no("A rate must start on or after 2020-01-01 and at most a year ahead.") }
            if let until = r.until, until <= from { throw no("A rate must end after it starts.") }
        }
        if let until = r.until, until > Day.calendar.date(byAdding: .year, value: 3, to: today.start)! { throw no("A rate cannot end more than three years ahead.") }
        guard r.checked <= today.adding(1) else { throw no("A rate cannot have been checked in the future.") }
        try source(r.source, provider: r.provider, rate: true)
    }
    static func check(_ m: CatalogueModel, today: Day) throws {
        try id(m.id); try title(m.name)
        guard m.prices.count <= maxPrices, (m.proposed?.count ?? 0) <= maxProposed else { throw no("\(q(m.id)) can have at most \(maxPrices) prices and \(maxProposed) waiting for the owner.") }
        let days = m.prices.map(\.from); guard days == Set(days).sorted() else { throw no("The prices of \(q(m.id)) are not in date order.") }
        for p in m.prices + (m.proposed ?? []) + [m.accepted, m.first].compactMap({ $0 }) { try check(p, of: m.id, provider: m.provider, today: today) }
    }
    static func check(_ p: ModelPrice, of id: String, provider: Provider, today: Day) throws {
        guard p.currency == "USD" else { throw no("Prices must be in USD.") }
        guard p.from <= today.adding(maxAhead) else { throw no("The price of \(q(id)) starts more than \(maxAhead) days ahead.") }
        guard p.from >= Day("2020-01-01")! else { throw no("The price of \(q(id)) starts too early. Use a day from 2020-01-01.") }
        guard p.checked <= today.adding(1) else { throw no("A price cannot have been checked in the future.") }   // a day of slack for time zones
        for r in [p.rates] + (p.above.map { [$0.rates] } ?? []) {
            for v in r.all.compactMap({ $0 }) { guard v.isFinite, v > 0, v <= maxDollars else { throw no("A price for \(q(id)) is not between 0 and \(Int(maxDollars)) dollars a million tokens. If one is not known, leave it out.") } }
            // Without this, a cache price that was unknown until now could be anything.
            guard (r.cacheRead ?? 0) <= r.input, max(r.cacheWrite5m ?? 0, r.cacheWrite1h ?? 0) <= r.input * jump else { throw no("A cache price for \(q(id)) is too high. A cache read costs at most the input price, and a cache write at most three times that.") }
        }
        if let a = p.above { guard (1000...100_000_000).contains(a.tokens) else { throw no("The size limit for \(q(id)) is not between 1,000 and 100 million tokens.") } }
        // Only the automatic check can set a basis, and it only reads these two addresses.
        if p.basis != nil { guard PriceList.allCases.contains(where: { $0.address == p.source }) else { throw no("An automatic price must come from one of the two public lists.") } } else { try source(p.source, provider: provider) }
    }
    static func check(_ l: CatalogueLimit) throws {
        guard !l.limit.isEmpty, l.limit.utf8.count <= 60, l.limit.utf8.allSatisfy({ isWord($0) || "._-".utf8.contains($0) }) else { throw no("A limit's key can only have letters, digits and . _ - in it, 60 at most.") }
        try title(l.title)
    }
    static func isWord(_ b: UInt8) -> Bool { (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b) }
    private static func id(_ s: String) throws {
        let stem = s.hasSuffix("*") ? String(s.dropLast()) : s
        guard !stem.isEmpty, s.utf8.count <= 80, s == s.lowercased(), stem.utf8.allSatisfy({ isWord($0) || "._-:@ ()".utf8.contains($0) }), stem.first != " ", stem.last != " " || stem != s else { throw no("\(q(s)) is not a model id. Use small letters, digits and . _ - : @ ( ), 80 at most.") }
        // "claude-*" would put a price on models nobody has looked up yet.
        if stem != s { guard stem.utf8.count >= 6, stem.contains(where: \.isNumber), stem.utf8.last.map(isWord) == true else { throw no("\(q(s)) would match too many models. A prefix needs at least 6 characters with a version number, and must not stop at a dot or dash.") } }
    }
    static func isID(_ s: String) -> Bool { (try? id(s)) != nil }
    static func title(_ s: String) throws {
        guard !s.isEmpty, s.utf8.count <= 40, s.utf8.allSatisfy({ isWord($0) || " .,()+-&'".utf8.contains($0) }), s == Text.safe(s) else { throw no("A name can only have plain letters, digits, spaces and . , ( ) + - & ' in it, 40 characters at most.") }
    }
    /// Only ever shown. Nothing in the app opens or fetches it.
    static func source(_ s: String, provider: Provider, rate: Bool = false) throws {
        let sites = switch provider { case .claude: ["anthropic.com", "claude.com"]; case .codex: rate ? ["openai.com", "chatgpt.com"] : ["openai.com"]; case .antigravity, .gemini: ["google.dev", "google.com"]; case .grok: ["x.ai", "grok.com"]; case .opencode: ["opencode.ai"]; case .copilot: ["github.com"]; case .muse: ["meta.com"] }
        let bad = no("The source must be an https page on \(sites.joined(separator: " or "))" + (rate ? "." : ", or a pinned BerriAI/litellm file on raw.githubusercontent.com."))
        guard s.utf8.count <= 300, s.utf8.allSatisfy({ isWord($0) || "-._~/:#%".utf8.contains($0) }), let u = URLComponents(string: s), u.scheme == "https", let host = u.host, u.user == nil, u.password == nil, u.port == nil, u.query == nil else { throw bad }
        if sites.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return }
        // Pinned means one commit, so the page cannot change after it was read.
        let p = u.path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard !rate, host == "raw.githubusercontent.com", p.count >= 4, p[1] == "BerriAI", p[2] == "litellm", p[3].utf8.count == 40, p[3].allSatisfy({ $0.isHexDigit }), !p.contains(".."), !s.contains("%") else { throw bad }
    }

    // MARK: The three-times rule
    static func moved(_ a: ModelPrice, _ b: ModelPrice) -> Bool {
        // Compared at every size where either changes, or a cheap start could hide a dear second step.
        for n in Set([0, a.above?.tokens, b.above?.tokens].compactMap { $0 }) {
            for (x, y) in zip(a.rates(inputTokens: n + 1).all, b.rates(inputTokens: n + 1).all) { if let x, let y, max(x, y) > min(x, y) * jump * 1.000001 { return true } }
        }
        return false
    }
    /// Against the price it replaces, and against one that can be trusted (the last the owner accepted, else the app's own, else the first it was given), so small steps cannot add up to a big one. The price after it counts too.
    static func needsOwner(_ p: ModelPrice, for m: CatalogueModel, now c: Catalogue) -> Bool {
        let id = m.id
        let stem = id.hasSuffix("*") ? String(id.dropLast()) : id, at = p.from.start
        func before(_ c: Catalogue) -> ModelPrice? { c.price(model: stem, at: at) ?? c.models.first { $0.id == id }?.prices.first ?? c.matches(stem).lazy.compactMap(\.prices.first).first }
        let trusted = m.accepted.flatMap { $0.from <= p.from ? $0 : nil } ?? before(.builtIn) ?? m.first
        let was = before(c); if [was, trusted].contains(where: { $0.map { moved(p, $0) } ?? false }) { return true }
        // Put in before a later price it must not make a jump there that was not there already.
        guard let next = m.prices.first(where: { $0.from > p.from }), moved(p, next) else { return false }; return !(was.map { moved($0, next) } ?? false)
    }

    /// Every digit that tells one price from another, and no 1e-05.
    private static let exact = FloatingPointFormatStyle<Double>(locale: Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...17))
    /// One price in words, for the owner and for logs. Built from numbers and days only.
    public static func words(_ p: ModelPrice) -> String {
        func usd(_ d: Double) -> String { "$" + (d == d.rounded() ? String(Int(d)) : d * 100 == (d * 100).rounded() ? String(format: "%.2f", d) : d.formatted(exact)) }
        func rates(_ r: TokenRates) -> String { [("in", r.input), ("out", r.output), ("cache read", r.cacheRead), ("5 min cache write", r.cacheWrite5m), ("1 h cache write", r.cacheWrite1h)].compactMap { k, v in v.map { "\(usd($0)) \(k)" } }.joined(separator: ", ") }
        return "\(rates(p.rates))" + (p.above.map { "; above \($0.tokens) input tokens \(rates($0.rates))" } ?? "") + ", from \(p.from)\(p.basis == nil ? "" : " (first seen)")"
    }
}
