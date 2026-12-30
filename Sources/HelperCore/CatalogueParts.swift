import Foundation

/// When one piece of a model was last changed, and by whom.
public struct CatalogueStamp: Codable, Sendable, Equatable { public var at: Date, by: String, owner: Bool
    public var shipped: Bool?             // true: changed back to what the app ships, or taken away when the app has none
    init(at: Date, by: String, owner: Bool) { self.at = at; self.by = by; self.owner = owner }
}

/// One model in pieces: its name, the price from each day, and what waits. Two Macs can change different pieces, and both changes stay.
/// A piece without a stamp is as the app ships it, so a missing day never means that somebody took it away.
struct ModelPieces: Equatable {
    enum Value: Equatable { case name(String), provider(Provider), price(ModelPrice), wait([ModelPrice]) }
    let id: String, base: [String: Value], old: Bool     // `old`: from a version that kept one date for the whole model
    var values: [String: Value], stamps: [String: CatalogueStamp] = [:]
    /// The stamp of a whole model put back by such a version. It covers every piece changed before it.
    static let all = "all"

    init(_ key: String, _ e: CatalogueEntry?) {
        id = String(key.dropFirst(6)); base = Self.split(Catalogue.shipped(id)); values = base; old = e?.parts == nil
        guard let e else { return }; let own = Self.split(e.model), stamp = CatalogueStamp(at: e.at, by: e.by, owner: e.owner)
        if let p = e.parts { stamps = p; for (k, s) in p where s.shipped != true && k != Self.all { values[k] = own[k] } }
        else if e.model == nil { stamps[Self.all] = stamp } else { for (k, v) in own where v != base[k] { values[k] = v; stamps[k] = stamp } }
    }
    static func == (a: Self, b: Self) -> Bool { a.values == b.values && a.stamps == b.stamps }
    static func split(_ m: CatalogueModel?) -> [String: Value] {
        guard let m else { return [:] }; var o: [String: Value] = ["name": .name(m.name), "provider": .provider(m.provider)]
        if let a = m.accepted { o["accepted"] = .price(a) }; if let f = m.first { o["first"] = .price(f) }
        for p in m.prices { o[p.from.text] = .price(p) }
        for (d, l) in Dictionary(grouping: m.proposed ?? [], by: \.from) { o["wait:" + d.text] = .wait(l) }
        return o
    }
    static func isPiece(_ k: String) -> Bool { ["all", "name", "provider", "accepted", "first"].contains(k) || Day(k.hasPrefix("wait:") ? String(k.dropFirst(5)) : k) != nil }
    private static func isDay(_ k: String) -> Bool { k.utf8.first.map { (48...57).contains($0) } ?? false }
    private func price(_ k: String) -> ModelPrice? { if case .price(let p)? = values[k] { p } else { nil } }
    private func waiting(_ k: String) -> [ModelPrice] { if case .wait(let l)? = values[k] { l } else { [] } }
    /// Prices or proposals are left, whoever they are from.
    var hasPrices: Bool { values.keys.contains { Self.isDay($0) || $0.hasPrefix("wait:") } }

    /// Nil when nothing is known about it.
    var model: CatalogueModel? {
        guard case .name(let name)? = values["name"], case .provider(let whose)? = values["provider"] else { return nil }
        let keys = values.keys.sorted(), wait = keys.filter { $0.hasPrefix("wait:") }.flatMap(waiting)
        var m = CatalogueModel(id: id, provider: whose, name: name, prices: keys.filter(Self.isDay).compactMap(price), proposed: wait.isEmpty ? nil : wait, accepted: price("accepted")); m.first = price("first"); return m
    }
    /// The whole model goes along for Macs with an older version.
    var entry: CatalogueEntry {
        var parts = stamps; for k in parts.keys { parts[k]!.shipped = k != Self.all && values[k] == base[k] ? true : nil }
        let last = parts.values.max { ($0.at, $0.by, $0.owner ? 1 : 0) < ($1.at, $1.by, $1.owner ? 1 : 0) } ?? CatalogueStamp(at: .distantPast, by: "", owner: false), m = model
        return CatalogueEntry(at: last.at, by: last.by, owner: last.owner, model: m == Catalogue.shipped(id) ? nil : m, parts: parts)
    }
    static func differ(_ a: Self, _ b: Self) -> [String] { Set(a.values.keys).union(b.values.keys).filter { a.values[$0] != b.values[$0] }.sorted() }

    /// A change made here. False when nothing was different.
    mutating func set(_ m: CatalogueModel?, _ s: CatalogueStamp) -> Bool {
        let new = m.map { Self.split($0) } ?? base, keys = Set(new.keys).union(values.keys).filter { new[$0] != values[$0] }
        for k in keys { values[k] = new[k]; stamps[k] = s }; tidy(); return !keys.isEmpty
    }
    /// What an older version changed while it was the one in use: from the copy it was given to the one it left.
    mutating func put(from a: Self, to b: Self, _ s: CatalogueStamp) { let mine = values; for k in Self.differ(a, b) { values[k] = b.values[k]; stamps[k] = s }; self = named(mine, b.values); tidy() }

    /// Takes each piece that is newer on another Mac. A price that moves too far waits for the owner here too, unless the owner set it there.
    mutating func take(_ o: ModelPieces, in c: Catalogue) {
        let was = values; var news = o.stamps
        if let r = news.removeValue(forKey: Self.all) {
            if stamps[Self.all].map({ $0.at < r.at }) ?? true { stamps[Self.all] = r }
            for (k, s) in stamps where k != Self.all && news[k] == nil && s.at < r.at { news[k] = r }
        }
        func turn(_ k: String) -> String { (Self.isDay(k) ? "3" : k.hasPrefix("wait:") ? "2" : "1") + k }      // what the owner accepted first, and then the days in order
        for (k, s) in news.sorted(by: { turn($0.key) < turn($1.key) }) {
            let v = o.stamps[k] == nil ? base[k] : o.values[k]; guard wins(k, v, s) else { continue }
            if v == values[k] { stamps[k] = s; continue }                       // the same again later: only its date moves
            if k == "accepted", !s.owner, !o.old { continue }
            if Self.isDay(k), !s.owner {
                if case .price(let p)? = v, v != base[k] {
                    guard let m = named(was, o.values).model else { continue }
                    if CatalogueRules.needsOwner(p, for: m, now: c.with(m)), !(m.accepted.map { $0.from <= p.from && !CatalogueRules.moved(p, $0) } ?? false) {
                        let w = "wait:" + k; if stamps[w].map({ $0.at <= s.at }) ?? true { values[w] = .wait(waiting(w).filter { $0 != p } + [p]); stamps[w] = s }; continue
                    }
                } else if let p = price(k) {                                   // an undo there must not move a price too far here
                    var t = self; t.values[k] = v; if let m = t.model, let then = c.with(m).price(model: Catalogue.stem(id), at: p.from.start), CatalogueRules.moved(p, then) { continue }
                }
            }
            values[k] = v; stamps[k] = s
        }
        self = named(was, o.values); tidy()
    }
    /// A model that was taken away on one Mac and given a price on another keeps its name.
    private func named(_ mine: [String: Value], _ theirs: [String: Value]) -> Self { var t = self; if t.hasPrices { for k in ["name", "provider"] where t.values[k] == nil { t.values[k] = mine[k] ?? theirs[k] } }; return t }
    /// The newest wins, and in one second the same one on every Mac. The first price a model was given is the oldest.
    private func wins(_ k: String, _ v: Value?, _ s: CatalogueStamp) -> Bool {
        guard let mine = stamps[k] else { return stamps[Self.all].map { s.at >= $0.at } ?? true }
        if k == "first", v != nil, values[k] != nil, v != values[k], s.at != mine.at { return s.at < mine.at }
        func words(_ v: Value?, _ s: CatalogueStamp) -> String { (v.map { "\($0)" } ?? "") + "\n" + s.by + (s.owner ? "!" : "") }
        return s.at != mine.at ? s.at > mine.at : words(v, s) > words(values[k], mine)
    }
    /// A price in use does not wait as well, and one that waited is settled by a later price for the same day.
    private mutating func tidy() {
        for k in values.keys where k.hasPrefix("wait:") {
            let day = String(k.dropFirst(5)), used = price(day), late = stamps[day].flatMap { d in stamps[k].map { d.at > $0.at } } ?? false
            let l = late ? [] : waiting(k).filter { p in !(used.map { $0.rates == p.rates && $0.above == p.above && $0.source == p.source } ?? false) }; values[k] = l.isEmpty ? nil : .wait(l)
        }
        // Half a year is longer than any Mac is away.
        if let last = stamps.values.map(\.at).max() { for (k, s) in stamps where k.hasPrefix("wait:") && values[k] == nil && last.timeIntervalSince(s.at) > 180 * 86400 { stamps[k] = nil } }
    }
}
extension Catalogue {
    static func shipped(_ id: String) -> CatalogueModel? { builtIn.models.first { $0.id == id } }
    static func stem(_ id: String) -> String { id.hasSuffix("*") ? String(id.dropLast()) : id }
    func with(_ m: CatalogueModel) -> Catalogue { var c = self; if let i = c.models.firstIndex(where: { $0.id == m.id }) { c.models[i] = m } else { c.models.append(m) }; return c }
}
extension CatalogueEntry {
    /// From a file or another Mac. A field this version does not know is refused: skipping it could turn a change into an undo.
    static func read(_ raw: JSONValue) throws -> CatalogueEntry {
        if let r = raw["rate"], r != .null { _ = try CatalogueRules.fields(r, CatalogueRules.useRateFields, "A rate") }
        let e = try CatalogueRules.typed(CatalogueEntry.self, raw, "An entry")
        func extra(_ a: JSONValue, _ b: JSONValue) -> String? {
            switch (a, b) {
            case (.object(let x), .object(let y)): for (k, v) in x.sorted(by: { $0.key < $1.key }) where v != .null { guard let w = y[k] else { return k }; if let bad = extra(v, w) { return bad } }; return nil
            case (.array(let x), .array(let y)) where x.count == y.count: return zip(x, y).lazy.compactMap { extra($0, $1) }.first
            default: return nil
            }
        }
        if let k = extra(raw, Wire.value(e)) { throw CatalogueRules.no("An entry cannot have a field called \(CatalogueRules.q(k)).") }; return e
    }
    /// As the installed version, dffaa77, can read it. Nil: it cannot hold this at all.
    var forOlder: JSONValue? {
        guard stale == nil, rate == nil else { return nil }; var e = self; e.parts = nil; guard let p = panel, case .object(var o) = Wire.value(e) else { return Wire.value(e) }
        var s: [String] = []; for x in p.sections where ![.today, .sync, .history].contains(x) { let n = x == .agents ? "macs" : x.rawValue; if !s.contains(n) { s.append(n) } }      // there `macs` stands for agents too
        o["panel"] = .object(["sections": .array(s.map(JSONValue.string)), "size": .string(p.size.rawValue)]); return .object(o)
    }
}
