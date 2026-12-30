import Foundation

/// The two public price lists the app may read. The addresses are fixed here and are not settings.
public enum PriceList: String, Codable, Sendable, CaseIterable {
    case litellm = "LiteLLM", modelsDev = "models.dev"
    public var address: String { self == .litellm ? "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json" : "https://models.dev/api.json" }
}
/// What one list says about one model. Outside data: nothing here is used until `CatalogueRules` has passed it.
public struct ListFigure: Codable, Sendable, Equatable {
    public var rates: TokenRates, above: LongRates?, name: String?
    public var changed: Day?              // the day this list was seen to change this price; nil when it never has been
    public init(_ rates: TokenRates, above: LongRates? = nil, name: String? = nil, changed: Day? = nil) { self.rates = rates; self.above = above; self.name = name; self.changed = changed }
    /// A cache price only one side knows is not a difference. A dearer step for long requests is.
    public func same(_ r: TokenRates, _ a: LongRates?) -> Bool {
        func rates(_ x: TokenRates, _ y: TokenRates) -> Bool { zip(x.all, y.all).allSatisfy { a, b in a.flatMap { a in b.map { Self.near(a, $0) } } ?? true } }
        return rates(self.rates, r) && above?.tokens == a?.tokens && (above.flatMap { x in a.map { rates(x.rates, $0.rates) } } ?? true)
    }
    static func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= 1e-9 * a }     // 1.2 x 1.5 is 1.8, whatever the last binary digit says
    public func same(_ f: ListFigure) -> Bool { same(f.rates, f.above) }
    func same(_ p: ModelPrice) -> Bool { same(p.rates, p.above) }
    /// Every figure this list gives is held there, and is the same. One that is not known there proves nothing.
    func within(_ r: TokenRates, _ a: LongRates?) -> Bool {
        func has(_ x: TokenRates, _ y: TokenRates) -> Bool { zip(x.all, y.all).allSatisfy { $0 == nil || $1 != nil } }
        return same(r, a) && has(rates, r) && (above.flatMap { x in a.map { has(x.rates, $0.rates) } } ?? true)
    }
    func within(_ p: ModelPrice) -> Bool { within(p.rates, p.above) }
    func within(_ f: ListFigure) -> Bool { within(f.rates, f.above) }
}
/// Both lists, by provider and model: "claude/claude-opus-5-6".
public struct PriceReading: Sendable {
    public var litellm: [String: ListFigure], modelsDev: [String: ListFigure]
    public init(litellm: [String: ListFigure], modelsDev: [String: ListFigure]) { self.litellm = litellm; self.modelsDev = modelsDev }
    public static func key(_ p: Provider, _ id: String) -> String { p.rawValue + "/" + id }
    /// What each list says. For a prefix, only when every model it covers has one price on each list, and the lists have one of those models in common.
    func find(_ id: String, _ p: Provider, _ c: Catalogue) -> (litellm: ListFigure?, modelsDev: ListFigure?) {
        let k = Self.key(p, id); guard id.hasSuffix("*") else { return (litellm[k], modelsDev[k]) }
        let stem = String(k.dropLast()), start = Self.key(p, "").count
        // A model with an entry of its own, or a longer prefix, is not covered by this one.
        func covered(_ d: [String: ListFigure]) -> [String: ListFigure] { d.filter { $0.key.hasPrefix(stem) && (c.matches(String($0.key.dropFirst(start)), provider: p).first.map { $0.id == id } ?? true) } }
        func one(_ d: [String: ListFigure]) -> ListFigure? { let l = d.sorted { $0.key < $1.key }.map(\.value); return l.indices.allSatisfy { i in l[..<i].allSatisfy(l[i].same) } ? l.first : nil }
        let a = covered(litellm), b = covered(modelsDev); guard !Set(a.keys).isDisjoint(with: b.keys) else { return (nil, nil) }
        return (one(a), one(b))
    }
}
/// Where automatic prices come from. What it reads goes to `CatalogueStore.take`, which decides what may be used.
public protocol CatalogueSource: Sendable { func read(now: Date) async throws -> PriceReading }

/// The owner's setting, the last finished check and what was undone. Kept in catalogue.json and sent to the owner's other Macs, so one Mac checks for all of them.
public struct CatalogueAuto: Codable, Sendable, Equatable {
    public struct Refused: Codable, Sendable, Equatable { public var model: String, rates: TokenRates, above: LongRates? }
    public var on = true, onAt: Date?
    public var onNo: Int?                            // which change in that second. nil: the first
    public var at: Date?, mac: String?, changed = 0, waiting = 0
    public var confirmed: [String: Day] = [:]        // catalogue model id: the last day both lists agreed with its price
    public var refused: [Refused] = []               // undone by hand, so never applied again
    public init() {}

    static let maxRefused = 300
    mutating func refuse(_ model: String, _ p: ModelPrice) {
        let r = Refused(model: model, rates: p.rates, above: p.above); guard !refused.contains(r) else { return }
        refused.append(r); refused = refused.suffix(Self.maxRefused)
    }
    func refuses(_ model: String, _ f: ListFigure) -> Bool { refused.contains { $0.model == model && f.within($0.rates, $0.above) } }
    /// The owner's switch. Two changes in one second still have an order.
    mutating func turn(_ to: Bool, _ now: Date) {
        let t = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)), again = onAt.map { $0 >= t } ?? false
        onNo = again ? (onNo ?? 0) + 1 : nil; if !again { onAt = t }; on = to
    }
    /// From a file or another Mac: only what could have been written here.
    func cleaned(now: Date) -> CatalogueAuto {
        var o = self; let last = Day(now).adding(1)
        o.onAt = onAt.map { min($0, now) }; o.onNo = onNo.map { min(max(0, $0), 1_000_000) }; o.at = at.map { min($0, now) }; o.mac = mac.map { Text.safe($0, max: 40) }; o.changed = max(0, changed); o.waiting = max(0, waiting)
        o.confirmed = confirmed.count > CatalogueRules.maxModels ? [:] : confirmed.filter { CatalogueRules.isID($0.key) && $0.value <= last }
        o.refused = refused.suffix(Self.maxRefused).filter { CatalogueRules.isID($0.model) }; return o
    }
    mutating func merge(_ f: CatalogueAuto) {
        if let t = f.onAt {
            let new = onAt.map { t != $0 ? t > $0 : (f.onNo ?? 0) != (onNo ?? 0) ? (f.onNo ?? 0) > (onNo ?? 0) : on && !f.on } ?? true      // when nothing tells them apart, off
            if new { on = f.on; onAt = t; onNo = f.onNo }
        }
        if let t = f.at, at.map({ t > $0 }) ?? true { at = t; mac = f.mac; changed = f.changed; waiting = f.waiting; confirmed = f.confirmed }
        for r in f.refused where !refused.contains(r) { refused.append(r) }; refused = refused.suffix(Self.maxRefused)
    }
}

/// Compares the lists with the catalogue. Changes nothing.
public struct PriceFinding: Sendable {
    public enum Verdict: Sendable, Equatable {
        case agrees                    // both lists match our price, and neither has a figure to add that the other gives too
        case known                     // different, but every figure is one we hold for another date
        case apply(ModelPrice)
        case wait([ModelPrice])        // not settled here: each list's figure, or the one they share
        case refused                   // the same price was undone before
        case missing                   // not in both lists
    }
    public var id: String, provider: Provider, verdict: Verdict, ours: ModelPrice?, litellm: ListFigure?, modelsDev: ListFigure?
    /// Both lists have our price today, and every figure of it is on at least one of them. A figure that nobody lists has not been checked.
    public var confirms: Bool {
        guard let ours, let a = litellm, let b = modelsDev, a.same(ours), b.same(ours), a.same(b) else { return false }
        return ListFigure(ours.rates, above: ours.above).within(a.filled(from: b))
    }

    /// Every model in the catalogue, then models in use that it does not have. Nothing else on the lists is looked at.
    public static func all(_ r: PriceReading, in c: Catalogue, auto: CatalogueAuto = .init(), used: [String], now: Date) -> [PriceFinding] {
        var tracked = c.models.map { one($0.id, $0.provider, $0, r, c, auto, now) }
        // Where the models under one prefix have different prices, each one in use is looked at by itself.
        let mixed = Set(tracked.filter { $0.id.hasSuffix("*") && $0.verdict == .missing }.map(\.id))
        for id in Set(used.map(Catalogue.plain)).sorted() where CatalogueRules.isID(id) && !id.hasSuffix("*") { if let m = c.model(id), mixed.contains(m.id) { tracked.append(one(id, m.provider, nil, r, c, auto, now)) } }
        let new: [PriceFinding] = c.unpriced(used, at: now).filter { c.model($0) == nil && CatalogueRules.isID($0) && !$0.hasSuffix("*") }.compactMap { id in
            let p = Provider.allCases.filter { r.litellm[PriceReading.key($0, id)] != nil && r.modelsDev[PriceReading.key($0, id)] != nil }
            return p.count == 1 ? one(id, p[0], nil, r, c, auto, now) : nil
        }
        return tracked + new
    }
    static func one(_ id: String, _ p: Provider, _ m: CatalogueModel?, _ r: PriceReading, _ c: Catalogue, _ auto: CatalogueAuto, _ now: Date) -> PriceFinding {
        let today = Day(now), ours = c.price(model: id.hasSuffix("*") ? String(id.dropLast()) : id, provider: p, at: now)
        let (a, b) = r.find(id, p, c)
        let model = m ?? CatalogueModel(id: id, provider: p, name: id, prices: []), held = model.prices
        func price(_ f: ListFigure, _ l: PriceList) -> ModelPrice { var x = ModelPrice(from: today, rates: f.rates, above: f.above, source: l.address, checked: today); x.basis = .firstSeen; return x }
        func judge() -> Verdict {
            guard let a, let b else { return .missing }
            // Two that differ from each other settle nothing, even when ours has too little to differ from either. Nor when only one differs from ours: the other just has less to say.
            guard a.same(b), ours.map({ a.same($0) == b.same($0) }) ?? true else {
                if held.contains(where: a.within) && held.contains(where: b.within) { return .known }
                let left = [(a, PriceList.litellm), (b, .modelsDev)].filter { !auto.refuses(id, $0.0) }
                return left.contains { f, _ in ours.map { !f.within($0) } ?? true } ? .wait(left.map { price($0.0, $0.1) }) : .refused
            }
            // A figure that only one list gives is known to one list. It is not used.
            var both = a.shared(with: b)
            if let ours, both.within(ours) { return .agrees }
            // A price we have for a later day stays on its day, even when the lists show it early.
            func have(_ which: (ModelPrice) -> Bool) -> Bool { held.contains { which($0) && both.within($0) } }
            if have({ $0.from > today }) { return .known }
            if auto.refuses(id, both) { return .refused }
            guard let ours else { let x = price(both, .litellm); return CatalogueRules.needsOwner(x, for: model, now: c) ? .wait([x]) : .apply(x) }
            let adds = both.same(ours)
            if both.rates.fits(ours.rates) { both = both.filled(from: ListFigure(ours.rates, above: ours.above)) }
            let new = price(both, .litellm), owners = ours.owner == true || model.accepted == ours
            // An official page beats the lists, unless both were seen to change after it was read. What only fills a gap in an automatic price needs no such change.
            let later = adds && ours.basis != nil || [a, b].allSatisfy { $0.changed.map { $0 > ours.checked } ?? false }
            if !owners, !later, have({ $0.from <= today }) { return .known }
            // A price that starts today is already in use, and a dated price is never changed.
            return owners || !later || held.contains { $0.from == today } || CatalogueRules.needsOwner(new, for: model, now: c) ? .wait([new]) : .apply(new)
        }
        return PriceFinding(id: id, provider: p, verdict: judge(), ours: ours, litellm: a, modelsDev: b)
    }
}
extension TokenRates {
    func fits(_ o: TokenRates) -> Bool { ListFigure.near(input, o.input) && ListFigure.near(output, o.output) }
    /// Keeps its own figures and takes the cache prices it does not have.
    func shared(with o: TokenRates) -> TokenRates { TokenRates(input, output, o.cacheRead == nil ? nil : cacheRead, o.cacheWrite5m == nil ? nil : cacheWrite5m, o.cacheWrite1h == nil ? nil : cacheWrite1h) }
    func filled(from o: TokenRates) -> TokenRates { TokenRates(input, output, cacheRead ?? o.cacheRead, cacheWrite5m ?? o.cacheWrite5m, cacheWrite1h ?? o.cacheWrite1h) }
}
extension ListFigure {
    func filled(from o: ListFigure) -> ListFigure { ListFigure(rates.filled(from: o.rates), above: above.map { x in LongRates(tokens: x.tokens, rates: o.above.map { $0.tokens == x.tokens && x.rates.fits($0.rates) ? x.rates.filled(from: $0.rates) : x.rates } ?? x.rates) }, name: o.name ?? name) }
    /// Only what both give, at each size. For two that are the same wherever both speak.
    func shared(with o: ListFigure) -> ListFigure { ListFigure(rates.shared(with: o.rates), above: above.flatMap { x in o.above.map { LongRates(tokens: x.tokens, rates: x.rates.shared(with: $0.rates)) } }, name: o.name ?? name) }
}
