import CryptoKit
import Foundation

/// One changed item. No model, limit, panel, stale item or rate means "as the app shipped it", which is how an undo reaches the other Macs.
public struct CatalogueEntry: Codable, Sendable, Equatable {
    public var at: Date, by: String, owner: Bool
    public var model: CatalogueModel?, limit: CatalogueLimit?, panel: CataloguePanel?, stale: StaleItem?, rate: UseRate?
    public var parts: [String: CatalogueStamp]?      // for a model: when each piece of it was changed. See `ModelPieces`
    var isDefault: Bool { model == nil && limit == nil && panel == nil && stale == nil && rate == nil }
    func same(as o: CatalogueEntry?) -> Bool { model == o?.model && limit == o?.limit && panel == o?.panel && stale == o?.stale && rate == o?.rate }
    var words: String { var e = self; e.at = Date(timeIntervalSince1970: 0); return (try? String(decoding: Wire.encoder().encode(e), as: UTF8.self)) ?? "" }
}
public struct CatalogueRevision: Codable, Sendable, Identifiable {
    public struct Change: Codable, Sendable { public var key: String, before: CatalogueEntry?, after: CatalogueEntry }
    public var id: String, at: Date, by: String, owner: Bool
    public var what: String               // set, undo, accept, sync
    public var undoes: String?, changes: [Change]
}

/// The only writer of the catalogue's files. One per folder, so sync and commands never overwrite each other.
/// catalogue.later.json holds all that differs from `Catalogue.builtIn`, with who and when. catalogue.json is the same as far as the version
/// installed on 26 December 2026 (dffaa77) can read it, so going back a version works. What that version changes there is taken in again.
/// Every change is first added to catalogue-history.jsonl.
public actor CatalogueStore {
    static let schema = "catalogue/1"
    private struct File: Codable { var schema: String; var entries: [String: JSONValue]; var auto: JSONValue? = nil      // each entry is read by itself, so a bad one never loses the others
        var colours: JSONValue? = nil                   // the panel's colours and its graph, beside its entry: a version that does not know them refuses the whole layout when they are in it
        var files: [String]? = nil }                    // in catalogue.later.json: the marks of the catalogue.json it goes with, and of the one before
    private struct Head: Codable { var schema: String }
    /// `of`: when the layout they go with was changed. Written with every layout, also empty, so one without them is known to come from an older version.
    private struct Colours: Codable { var of: Date, colours: [String: String]; var chart: PanelChart?; var usageChart: JSONValue? }
    private static func apart(_ all: [String: CatalogueEntry]) -> (entries: [String: JSONValue], colours: JSONValue?) {
        var o = all.mapValues { Wire.value($0) }; guard var e = all["panel"], let p = e.panel else { return (o, nil) }
        e.panel!.colours = nil; e.panel!.chart = nil; e.panel!.usageChart = nil; o["panel"] = Wire.value(e); return (o, Wire.value(Colours(of: e.at, colours: p.colours ?? [:], chart: p.chart ?? .init(), usageChart: .string(p.usageChart?.rawValue ?? "default"))))
    }
    /// `mine`: what stays when an older version, which cannot know them, sent the layout.
    private static func together(_ e: CatalogueEntry, _ raw: JSONValue?, mine: CataloguePanel?) -> CatalogueEntry {
        guard e.panel != nil else { return e }; var e = e, raw = raw
        // Older Macs have no usage chart. Preserve ours unless a peer explicitly reset it.
        if e.panel!.usageChart == nil { e.panel!.usageChart = mine?.usageChart }
        guard e.panel!.colours == nil else { e.panel!.chart = e.panel!.chart ?? mine?.chart; return e }
        // A graph this version does not know the words of costs only the graph. One without any word of it comes from a version that has none.
        let chart = raw?["chart"].flatMap { try? Wire.decode(PanelChart.self, from: $0) }; if case .object(var o)? = raw { o["chart"] = nil; raw = .object(o) }
        guard let raw, let c = try? Wire.decode(Colours.self, from: raw), c.of == e.at else { e.panel!.colours = mine?.colours; e.panel!.chart = e.panel!.chart ?? mine?.chart; return e }
        e.panel!.chart = chart.map { $0 == .init() ? nil : $0 } ?? mine?.chart
        if let name = c.usageChart?.string {
            if name == "default" { e.panel!.usageChart = nil }
            else if let choice = CataloguePanel.UsageChart(rawValue: name) { e.panel!.usageChart = choice }
        }
        // Colours that break the rules never cost the layout.
        if !c.colours.isEmpty { e.panel!.colours = c.colours; if (try? CatalogueRules.check(e.panel!)) == nil { e.panel!.colours = mine?.colours } }; return e
    }
    /// Which of two of the same second is used, the same on every Mac. A layout that lost its colours on the way through an older version never wins.
    private static func isLater(_ e: CatalogueEntry, _ m: CatalogueEntry) -> Bool {
        if e.at != m.at { return e.at > m.at }; let a = e.panel?.colours != nil || e.panel?.chart != nil || e.panel?.usageChart != nil, b = m.panel?.colours != nil || m.panel?.chart != nil || m.panel?.usageChart != nil; return a == b ? e.words > m.words : a
    }

    public static let checker = "automatic check"
    public private(set) var value: Catalogue
    public private(set) var auto = CatalogueAuto()
    public private(set) var trouble: [String: String] = [:]       // "file", or the Mac it came from: what was not used, and why
    private var entries: [String: CatalogueEntry] = [:], blocked: String?
    private let place: Place; private var plain: String?       // the mark of catalogue.json as it is now
    /// Off while the files cannot be written: a check that could forget the owner's choice must not run.
    public var checksPrices: Bool { auto.on && blocked == nil }

    private final class Weak { weak var it: CatalogueStore?; init(_ s: CatalogueStore) { it = s } }
    private final class Shelf: @unchecked Sendable { let lock = NSLock(); var open: [String: Weak] = [:] }
    private static let shelf = Shelf()
    public static func at(_ folder: URL) -> CatalogueStore {
        shelf.lock.lock(); defer { shelf.lock.unlock() }
        let k = folder.standardizedFileURL.path; if let s = shelf.open[k]?.it { return s }
        let s = CatalogueStore(folder); shelf.open[k] = Weak(s); return s
    }
    private init(_ folder: URL) {
        let place = Place(folder), was = Result { try place.recover() }, a = Self.load(place.full), b = Self.load(place.file)
        var all = a.entries, auto = a.auto, save = a.repair || b.repair, stop = a.blocked ?? b.blocked, said = [a.trouble, b.trouble].compactMap { $0 }, plain = b.mark
        if case .failure = was { stop = Self.notSafe; said.append(Self.notSafe) }
        if a.mark == nil { all = b.entries; auto = b.auto }                                    // the first time, or only catalogue.json was left whole
        else if let m = b.mark { if a.files?.contains(m) != true { Self.takeOlder(b.entries, &all); auto.merge(b.auto); save = true } } else { save = true }
        if save, stop == nil { do { let d = try Self.packed(all, auto, over: plain); plain = try place.write(d) ?? plain } catch { stop = Self.notSafe; said.append(Self.notSafe) } }
        self.place = place; entries = all; self.auto = auto; self.plain = plain; blocked = stop; value = Self.laid(all); if !said.isEmpty { trouble = ["file": said.joined(separator: " ")] }
    }
    private static let notSafe = "The catalogue's files could not be set right, so nothing is written over them.", moveOut = "Move the files whose names start with catalogue out of the Mac Agent Helper folder, then restart the helper."

    private struct Loaded { var entries: [String: CatalogueEntry] = [:], auto = CatalogueAuto(), files: [String]?, mark: String?, repair = false, trouble: String?, blocked: String? }
    /// Good entries are used, and the whole file is copied aside first. A file of no use is moved aside. Neither is ever deleted. One that cannot be read just now stays where it is.
    private static func load(_ u: URL) -> Loaded {
        var o = Loaded(), st = stat(); if lstat(u.path, &st) == -1, errno == ENOENT { return o }
        guard let d = try? Data(contentsOf: u) else { o.blocked = notSafe; o.trouble = "The saved catalogue could not be read just now, so nothing is written over it."; return o }
        let aside = u.deletingLastPathComponent().appending(path: u.lastPathComponent + ".bad-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(4))")
        var why: [String] = []; let today = max(Day(Date()), Catalogue.seeded)      // a clock that lost its date must not throw good entries out
        do {
            guard d.count <= CatalogueRules.maxBytes else { throw Failure(.failed, "it is over 256 KB") }
            guard try Wire.decoder().decode(Head.self, from: d).schema == schema else { throw Failure(.failed, "it is from another version of the app") }
            let f = try Wire.decoder().decode(File.self, from: d); var bad: [String] = []; o.files = f.files
            for (k, raw) in f.entries.sorted(by: { $0.key < $1.key }) { do { let e = together(try CatalogueEntry.read(raw), f.colours, mine: nil); try check(k, e, today: today); o.entries[k] = e } catch { bad.append(k) } }
            try size(laid(o.entries))
            if !bad.isEmpty { why.append("\(bad.count) of its entries broke the rules (\(bad.prefix(3).map(CatalogueRules.q).joined(separator: ", ")))") }
            if let raw = f.auto { do { o.auto = try Wire.decode(CatalogueAuto.self, from: raw).cleaned(now: Date()) } catch {
                o.auto.turn(raw["on"]?.bool ?? false, Date()); why.append("its record of the automatic check could not be read" + (o.auto.on ? "" : ", so that check is off")) } }
        } catch {
            let why = (error as? Failure)?.message ?? "it could not be read"; o = Loaded()
            do { try FileManager.default.moveItem(at: u, to: aside); o.trouble = "The saved catalogue was not used because \(why). It was kept as \(aside.lastPathComponent)." }
            catch { o.blocked = notSafe; o.trouble = "The saved catalogue was not used because \(why). It could not be moved aside." }
            return o
        }
        o.mark = mark(d); guard !why.isEmpty else { return o }
        do { try WholeFile.save(d, to: aside); o.repair = true; o.trouble = "The saved catalogue was not used in full because \(why.joined(separator: ", and ")). It was kept as \(aside.lastPathComponent)." }
        catch { o.blocked = notSafe; o.trouble = "The saved catalogue was not used in full because \(why.joined(separator: ", and ")). It could not be copied aside." }
        return o
    }
    /// The older version wrote catalogue.json. What it changed there is newer than what is here. What it could not hold is still here.
    private static func takeOlder(_ theirs: [String: CatalogueEntry], _ all: inout [String: CatalogueEntry]) {
        for (k, e) in theirs {
            guard let was = all[k] else { all[k] = e; continue }
            guard let raw = was.forOlder, let given = try? CatalogueEntry.read(raw), given != e else { continue }
            let at = Date(timeIntervalSince1970: max(min(e.at, Date()), was.at.addingTimeInterval(1)).timeIntervalSince1970.rounded(.down))
            if k.hasPrefix("model:") { var p = ModelPieces(k, was); p.put(from: ModelPieces(k, given), to: ModelPieces(k, e), CatalogueStamp(at: at, by: e.by, owner: e.owner)); all[k] = p.stamps.isEmpty ? was : p.entry; continue }
            var n = e; n.at = at
            if let new = e.panel, var mine = was.panel, let old = given.panel {      // the rest of the layout is not known there, nor are the sections that only reading it adds
                if new.sections != old.sections { mine.sections = new.sections.filter { mine.shows($0) || !old.shows($0) } }; mine.size = new.size; n.panel = mine
            }
            all[k] = n
        }
    }

    private static func laid(_ entries: [String: CatalogueEntry]) -> Catalogue {
        var c = Catalogue.builtIn
        for (k, e) in entries.sorted(by: { $0.key < $1.key }) {
            if k.hasPrefix("model:") { if let m = ModelPieces(k, e).model { c = c.with(m) } }
            else if let l = e.limit { if let i = c.limits.firstIndex(where: { $0.limit == l.limit }) { c.limits[i] = l } else { c.limits.append(l) } }
            else if let p = e.panel, k == "panel" { c.panel = p }
            else if let s = e.stale { if let i = c.stale.firstIndex(where: { $0.id == s.id }) { c.stale[i] = s } else { c.stale.append(s) } }
            else if let s = e.rate { if let i = c.rates.firstIndex(where: { $0.id == s.id }) { c.rates[i] = s } else { c.rates.append(s) } }
        }
        return c
    }
    private static func check(_ k: String, _ e: CatalogueEntry, today: Day) throws {
        guard e.by == Text.safe(e.by, max: 24) else { throw CatalogueRules.no("The name of who changed it is not allowed.") }
        let held = [e.model.map { "model:" + $0.id }, e.limit.map { "limit:" + $0.limit }, e.panel.map { _ in "panel" }, e.stale.map { "stale:" + $0.id }, e.rate.map { "rate:" + $0.id }].compactMap { $0 }
        let limit = k.hasPrefix("rate:") ? 512 : 90     // model, speed, up to twelve plans and a time
        let known = k.hasPrefix("rate:") || k == "panel" || k.hasPrefix("model:") || k.hasPrefix("limit:") || k.hasPrefix("stale:")
        guard held == [k] || held.isEmpty && known && k.utf8.count <= limit && k == Text.safe(k, max: limit) else { throw CatalogueRules.no("An entry does not match its name.") }
        if let p = e.parts { guard k.hasPrefix("model:"), p.count <= 400, p.allSatisfy({ ModelPieces.isPiece($0.key) && $0.value.by == Text.safe($0.value.by, max: 24) }) else { throw CatalogueRules.no("The dates of an entry are not allowed.") } }
        if let m = e.model { try CatalogueRules.check(m, today: today) }; if k.hasPrefix("model:"), let m = ModelPieces(k, e).model { try CatalogueRules.check(m, today: today) }; if let l = e.limit { try CatalogueRules.check(l) }; if let p = e.panel { try CatalogueRules.check(p) }; if let s = e.stale { try CatalogueRules.check(s, today: today) }
        if let r = e.rate { try CatalogueRules.check(r, today: today) }
    }
    private static func size(_ c: Catalogue) throws {
        guard c.models.count <= CatalogueRules.maxModels else { throw CatalogueRules.no("There would be more than \(CatalogueRules.maxModels) models.") }
        guard c.limits.count <= CatalogueRules.maxLimits else { throw CatalogueRules.no("There would be more than \(CatalogueRules.maxLimits) limits.") }
        guard c.stale.count <= CatalogueRules.maxStale else { throw CatalogueRules.no("There would be more than \(CatalogueRules.maxStale) stale items.") }
        guard c.rates.count <= CatalogueRules.maxRates else { throw CatalogueRules.no("There would be more than \(CatalogueRules.maxRates) rates.") }
    }

    // MARK: Changing it
    /// `v` is one entry or a list. All of it is saved or none of it. Nil when everything was already so.
    public func set(_ v: JSONValue, source: String?, by: String, owner: Bool = false, now: Date = Date()) throws -> CatalogueRevision? {
        let list: [JSONValue] = if case .array(let a) = v { a } else { [v] }
        guard !list.isEmpty else { throw CatalogueRules.no("Add at least one entry.") }
        guard try Wire.encoder().encode(v).count <= CatalogueRules.maxBytes else { throw CatalogueRules.no("The entries are over 256 KB.") }
        let today = Day(now); var next = value, new: [String: CatalogueEntry] = [:]
        for one in list {
            var e = entry(by, owner, now)
            switch try CatalogueRules.edit(one, source: source, today: today) {
            case .limit(let l): e.limit = l; new["limit:" + l.limit] = e; if let i = next.limits.firstIndex(where: { $0.limit == l.limit }) { next.limits[i] = l } else { next.limits.append(l) }
            case .panel(let v): let p = try next.panel.changed(by: v); e.panel = p; new["panel"] = e; next.panel = p
            case .stale(let s): e.stale = s; new["stale:" + s.id] = e
            case .rate(let s): e.rate = s; new["rate:" + s.id] = e
            case .model(let id, let provider, let name, let prices):
                let i = next.models.firstIndex { $0.id == id }, known = next.model(id.hasSuffix("*") ? String(id.dropLast()) : id)
                guard let whose = provider ?? known?.provider else { throw CatalogueRules.no("A new model needs its provider: claude, codex or antigravity.") }
                guard known == nil || known?.provider == whose else { throw CatalogueRules.no("That model is already on another provider's list.") }
                guard let name = name ?? i.map({ next.models[$0].name }) else { throw CatalogueRules.no("A new model needs a name.") }
                var m = i.map { next.models[$0] } ?? CatalogueModel(id: id, provider: whose, name: name, prices: []); m.name = name
                for var p in prices.sorted(by: { $0.from < $1.from }) { try CatalogueRules.check(p, of: id, provider: whose, today: today)
                    // Checking the owner's price again does not make it anyone else's.
                    p.owner = owner || m.prices.contains { $0.from == p.from && $0.rates == p.rates && $0.above == p.above && $0.owner == true } ? true : nil
                    let wait = CatalogueRules.needsOwner(p, for: m, now: next); Self.put(p, in: &m, wait: wait)
                    if !wait, m.first == nil, Catalogue.builtIn.price(model: id, at: .distantFuture) == nil { m.first = p }
                    next = next.with(m)                                  // the next one is held to this one
                }
                next = next.with(m)
                e.model = m; new["model:" + id] = e
            }
        }
        return try save(new, what: "set", by: by, owner: owner, now: now)
    }
    /// Prices from other days stay, so old usage keeps the price of its own date.
    private static func put(_ p: ModelPrice, in m: inout CatalogueModel, wait: Bool) {
        var waiting = (m.proposed ?? []).filter { $0.from != p.from }
        if wait { waiting.append(p) } else { m.prices = (m.prices.filter { $0.from != p.from } + [p]).sorted { $0.from < $1.from } }
        m.proposed = waiting.isEmpty ? nil : waiting.sorted { $0.from < $1.from }
    }
    public func accept(_ proposal: String, now: Date = Date()) throws -> CatalogueRevision {
        for m in value.models { for p in m.proposed ?? [] where m.proposalID(p) == proposal {
            var n = m, e = entry("owner", true, now); Self.put(p, in: &n, wait: false); n.accepted = p; e.model = n
            // The other list's figure was turned down, so it is not offered again.
            let r = try saving({ a in for x in m.proposed ?? [] where x.basis != nil && x.from == p.from && x.source != p.source { a.refuse(m.id, x) } }) { try save(["model:" + m.id: e], what: "accept", by: "owner", owner: true, now: now) }
            if let r { return r }
        } }
        throw Failure(.notFound, "No price with that id is waiting. The catalogue was not changed.", fix: "MacAgentHelper catalogue check")
    }
    /// The last change that still stands, or the one named. An undo is a change too, and can be undone by its own id.
    public func undo(_ id: String?, by: String, owner: Bool = false, now: Date = Date()) throws -> CatalogueRevision {
        let all = try history(), undone = Self.undone(all)
        guard let r = id.map({ id in all.first { $0.id == id } }) ?? all.first(where: { $0.undoes == nil && $0.what != "sync" && !undone.contains($0.id) }) else { throw Failure(.notFound, id == nil ? "There is no change to undo. The catalogue was not changed." : "There is no change with that id. The catalogue was not changed.", fix: "MacAgentHelper catalogue history") }
        guard owner || !r.owner else { throw Failure(.ownerOnly, "The owner made that change, so only the owner can undo it. The catalogue was not changed.", fix: "Ask the owner to run MacAgentHelper catalogue undo \(r.id) --owner.") }
        let later = Failure(.failed, "Part of that was changed again later. The catalogue was not changed.", fix: "Undo the later change first. MacAgentHelper catalogue history lists them.")
        let standing = trouble["history"] == nil ? Self.standing(all) : []      // with a gap in the history only the dates can tell
        for c in r.changes { let now = CatalogueRevision.Change(key: c.key, before: nil, after: entries[c.key] ?? CatalogueEntry(at: .distantPast, by: "", owner: false))
            for t in c.touched where t.value { guard c.sets(t.piece, like: now), standing.contains(r.id + " " + c.name(t.piece)) || c.stamp(t.piece).map({ $0 == now.stamp(t.piece) }) ?? false else { throw later } }
        }
        var new: [String: CatalogueEntry] = [:]
        for c in r.changes {
            var e = entry(by, owner, now)
            if c.key.hasPrefix("model:") {
                var p = ModelPieces(c.key, entries[c.key]); let was = ModelPieces(c.key, c.before); for t in c.touched where t.value { p.values[t.piece] = was.values[t.piece] }
                e.model = p.model; guard e.model != nil || !p.hasPrices else { throw later }; new[c.key] = e; continue      // a price set later still needs the model
            }
            e.limit = c.before?.limit; e.panel = c.before?.panel; e.stale = c.before?.stale; e.rate = c.before?.rate; new[c.key] = e }
        // An automatic price that was undone must not come back by itself.
        let done = try saving({ a in
            guard r.by == Self.checker, r.what == "set" else { return }
            for c in r.changes { if let m = c.after.model {
                let had = c.before?.model ?? Catalogue.builtIn.models.first { $0.id == m.id }, then = had?.price(at: r.at)
                for p in m.prices where p.basis != nil && had?.prices.contains(p) != true { a.refuse(m.id, p) }
                for p in m.proposed ?? [] where p.basis != nil && had?.proposed?.contains(p) != true && !(p.rates == then?.rates && p.above == then?.above) { a.refuse(m.id, p) }
            } }
        }) { try save(new, what: "undo", by: by, owner: owner, undoes: r.id, now: now) }
        guard let done else { throw Failure(.failed, "That change had already been undone. Nothing was changed.") }
        return done
    }
    /// Undone, unless the undo was itself undone. Newest first, so an undo is always met before what it undoes.
    public static func undone(_ all: [CatalogueRevision]) -> Set<String> { var o: Set<String> = []; for r in all { if let u = r.undoes, !o.contains(r.id) { o.insert(u) } }; return o }

    /// The changes that the values now come from, as "id item" or "id item/piece". An undo hands an item back to the change before the one undone, and can itself be undone while nothing else touched it.
    private static func standing(_ newestFirst: [CatalogueRevision]) -> Set<String> {
        var from: [String: String] = [:], before: [String: [String: String]] = [:], undo: [String: String] = [:]
        for r in newestFirst.reversed() { for c in r.changes { for t in c.touched {
            let k = c.name(t.piece); before[r.id, default: [:]][k] = from[k]
            if let u = r.undoes { from[k] = before[u]?[k]; undo[k] = r.id } else { from[k] = r.id; undo[k] = nil }
        } } }
        return Set((Array(from) + Array(undo)).map { $0.value + " " + $0.key })
    }

    // MARK: The automatic check
    public struct Taken: Sendable { public var id: String, price: ModelPrice?, revision: CatalogueRevision }      // a nil price means only the waiting ones changed
    /// Uses what both lists agree on, one revision for each model so each can be undone. The rest waits, or is left alone.
    public func take(_ r: PriceReading, used: [String], mac: String, now: Date = Date()) throws -> [Taken] {
        guard checksPrices else { return [] }
        var out: [Taken] = [], bad = 0, confirmed: [String: Day] = [:]
        for f in PriceFinding.all(r, in: value, auto: auto, used: used, now: now) {
            if f.confirms { confirmed[f.id] = Day(now) }; if f.verdict == .missing { continue }
            let name = [f.modelsDev?.name, f.id.replacingOccurrences(of: "_", with: " ")].compactMap { $0 }.first { (try? CatalogueRules.title($0)) != nil }
            let was = value.models.first { $0.id == f.id }
            guard var m = was ?? name.map({ CatalogueModel(id: f.id, provider: f.provider, name: $0, prices: []) }) else { bad += 1; continue }
            if m.name == m.id, let name { m.name = name }                 // only a missing title is filled in
            var applied: ModelPrice?, waiting: [ModelPrice] = []
            switch f.verdict {
            case .apply(let p): Self.put(p, in: &m, wait: false); applied = p; if m.first == nil, Catalogue.builtIn.price(model: m.id, at: .distantFuture) == nil { m.first = p }
            case .wait(let p): waiting = p
            default: break
            }
            // Only the figures count here: the same ones waiting since yesterday are not news.
            func figures(_ l: [ModelPrice]) -> [ModelPrice] { l.map { var x = $0; x.from = Catalogue.seeded; x.checked = Catalogue.seeded; return x } }
            let mine = (m.proposed ?? []).filter { $0.basis != nil }, others = (m.proposed ?? []).filter { $0.basis == nil }
            if figures(mine) != figures(waiting), others.count + waiting.count <= CatalogueRules.maxProposed { m.proposed = others.isEmpty && waiting.isEmpty ? nil : (others + waiting).sorted { $0.from < $1.from } }
            guard m != was, was != nil || applied != nil || !waiting.isEmpty else { continue }
            var e = entry(Self.checker, false, now); e.model = m
            do { if let r = try save(["model:" + m.id: e], what: "set", by: Self.checker, owner: false, now: now) { out.append(Taken(id: m.id, price: applied, revision: r)) } }
            catch let e as Failure where e.code == .usage { bad += 1 }     // broke the rules: left out, and counted below
        }
        trouble["lists"] = bad == 0 ? nil : "\(bad) price\(bad == 1 ? "" : "s") from the public lists broke the rules and \(bad == 1 ? "was" : "were") not used."
        let waiting = value.models.filter { ($0.proposed ?? []).contains { $0.basis != nil } }.count
        try saving({ a in a.at = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)); a.mac = Text.safe(mac, max: 40); a.changed = out.filter { $0.price != nil }.count; a.confirmed = confirmed; a.waiting = waiting }) { try persist() }
        return out
    }
    /// The owner's setting. The newest one wins on every Mac.
    public func setAuto(_ on: Bool, now: Date = Date()) throws { try saving({ $0.turn(on, now) }) { try persist() } }

    private func saving<T>(_ f: (inout CatalogueAuto) -> Void, _ save: () throws -> T) throws -> T { let old = auto; f(&auto); do { return try save() } catch { auto = old; throw error } }
    /// Both files: all of it, and what the installed version can read.
    private struct Packed { var full: Data, file: Data }
    private static func packed(_ all: [String: CatalogueEntry], _ auto: CatalogueAuto, over plain: String?) throws -> Packed {
        let auto = auto == .init() ? nil : Wire.value(auto), d = try Wire.encoder(pretty: true).encode(File(schema: schema, entries: all.filter { !$0.key.hasPrefix("rate:") }.compactMapValues(\.forOlder), auto: auto))
        let (whole, colours) = apart(all), f = try Wire.encoder(pretty: true).encode(File(schema: schema, entries: whole, auto: auto, colours: colours, files: [mark(d)] + (plain.map { [$0] } ?? [])))
        guard f.count <= CatalogueRules.maxBytes else { throw CatalogueRules.no("The saved catalogue would be over 256 KB.") }; return Packed(full: f, file: d)
    }
    /// For the automatic check's record alone.
    private func persist() throws { try open(); try place.clear(); try write(Self.packed(entries, auto, over: plain)) }
    private func open() throws { if let blocked { throw Failure(.failed, blocked, fix: Self.moveOut) } }
    private func write(_ d: Packed) throws { if let m = try place.write(d) { plain = m; trouble["older"] = nil } else { trouble["older"] = "The catalogue was saved, but not its copy for an older version of the app." } }
    private static func mark(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    /// Whole seconds, because that is what survives the trip to another Mac.
    private func entry(_ by: String, _ owner: Bool, _ now: Date) -> CatalogueEntry { CatalogueEntry(at: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)), by: Text.safe(by, max: 24), owner: owner) }
    private func save(_ new: [String: CatalogueEntry], what: String, by: String, owner: Bool, undoes: String? = nil, now: Date) throws -> CatalogueRevision? {
        var all = entries, changes: [CatalogueRevision.Change] = []
        for (k, var e) in new.sorted(by: { $0.key < $1.key }) {
            if what == "sync" { if all[k] == e { continue } }                 // the same value set again later still counts, or an older copy could undo it
            else if k.hasPrefix("model:") {
                var p = ModelPieces(k, all[k]); let at = max(e.at, all[k]?.at.addingTimeInterval(1) ?? .distantPast)      // two changes in one second must still be in order elsewhere
                guard p.set(e.model, CatalogueStamp(at: at, by: e.by, owner: e.owner)) else { continue }; e = p.entry
            } else if e.same(as: all[k]) || all[k] == nil && (e.isDefault || what == "set" && Self.isBuiltIn(e)) { continue }
            else if let old = all[k] { e.at = max(e.at, old.at.addingTimeInterval(1)) }
            changes.append(.init(key: k, before: all[k], after: e)); all[k] = e
        }
        guard !changes.isEmpty else { return nil }
        try open()
        for c in changes { try Self.check(c.key, c.after, today: Day(now)) }
        let c = Self.laid(all); try Self.size(c)
        let d = try Self.packed(all, auto, over: plain)
        let r = CatalogueRevision(id: "c_" + UUID().uuidString.prefix(8).lowercased(), at: now, by: Text.safe(by, max: 24), owner: owner, what: what, undoes: undoes, changes: changes)
        // Should the helper stop between the history and the file, the next start sees which of them was reached.
        let end = try place.begin(Self.mark(d.full))
        do { try place.append(r); try write(d) } catch { do { try place.cut(to: end); try place.clear() } catch { blocked = Self.notSafe }; throw error }
        try? place.clear(); entries = all; value = c; return r
    }
    private static func isBuiltIn(_ e: CatalogueEntry) -> Bool {
        e.limit.map { Catalogue.builtIn.limits.contains($0) } ?? e.panel.map { $0 == Catalogue.builtIn.panel } ?? e.stale.map { Catalogue.builtIn.stale.contains($0) } ?? e.rate.map { Catalogue.builtIn.rates.contains($0) } ?? false
    }

    // MARK: History
    /// For tests: half a line, and then an error.
    @TaskLocal static var historyBreaks = false
    /// The files, and the order in which they are written.
    private struct Place: Sendable {
        let folder: URL, file: URL, full: URL, past: URL, pending: URL
        init(_ f: URL) { folder = f; file = f.appending(path: "catalogue.json"); full = f.appending(path: "catalogue.later.json"); past = f.appending(path: "catalogue-history.jsonl"); pending = f.appending(path: "catalogue-history.pending") }
        private struct Pending: Codable { var length: UInt64, mark: String }

        /// The change is made when the full file is in place. The other one only serves an older version. The mark of that one, or nil when it could not be written.
        func write(_ d: Packed) throws -> String? { try WholeFile.save(d.full, to: full); do { try WholeFile.save(d.file, to: file); return CatalogueStore.mark(d.file) } catch { return nil } }
        /// How long the history is before the next change, noted with the file that change will make.
        func begin(_ mark: String) throws -> UInt64 { let end = try length(); try WholeFile.save(Wire.encoder().encode(Pending(length: end, mark: mark)), to: pending); return end }
        func clear() throws { if unlink(pending.path) != 0, errno != ENOENT { throw POSIXError(.EIO) } }
        private func length() throws -> UInt64 {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: past.path) { guard FileManager.default.createFile(atPath: past.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw Failure(.failed, "The catalogue's history could not be written, so the catalogue was not changed.") } }
            let h = try FileHandle(forUpdating: past); defer { try? h.close() }; let end = try h.seekToEnd(); guard end > 0 else { return 0 }
            // Half a line from another time gets a line of its own, so it stays to be seen and spoils nothing after it.
            try h.seek(toOffset: end - 1); if try h.read(upToCount: 1) == Data([10]) { return end }; try h.write(contentsOf: Data([10])); try h.synchronize(); return end + 1
        }
        func append(_ r: CatalogueRevision) throws {
            let h = try FileHandle(forWritingTo: past), d = try Wire.encoder().encode(r) + [10]; defer { try? h.close() }; try h.seekToEnd()
            if CatalogueStore.historyBreaks { try h.write(contentsOf: d.prefix(d.count / 2)); throw POSIXError(.ENOSPC) }
            try h.write(contentsOf: d); try h.synchronize()
        }
        func cut(to end: UInt64) throws { let h = try FileHandle(forWritingTo: past); defer { try? h.close() }; try h.truncate(atOffset: end); try h.synchronize() }
        /// A change that is in the history but was never saved did not happen.
        func recover() throws {
            guard FileManager.default.fileExists(atPath: pending.path) else { return }
            if let p = try? Wire.decoder().decode(Pending.self, from: Data(contentsOf: pending)) {
                let now = FileManager.default.fileExists(atPath: full.path) ? CatalogueStore.mark(try Data(contentsOf: full)) : ""
                if now != p.mark, let n = try FileManager.default.attributesOfItem(atPath: past.path)[.size] as? NSNumber, n.uint64Value > p.length { try cut(to: p.length) }
            }
            try clear()
        }
    }
    /// Newest first.
    public func history() throws -> [CatalogueRevision] {
        guard FileManager.default.fileExists(atPath: place.past.path) else { trouble["history"] = nil; return [] }
        let lines = try Data(contentsOf: place.past).split(separator: 10), ok = lines.compactMap { try? Wire.decoder().decode(CatalogueRevision.self, from: Data($0)) }
        trouble["history"] = ok.count == lines.count ? nil : "\(lines.count - ok.count) lines of the catalogue's history could not be read."
        return ok.reversed()
    }

    // MARK: Other Macs
    public func shared() -> JSONValue { let (whole, colours) = Self.apart(entries); return Wire.value(File(schema: Self.schema, entries: whole, auto: auto == .init() ? nil : Wire.value(auto), colours: colours)) }
    /// Takes newer entries from another Mac. The rules are applied again: that Mac may have an older app, or a damaged file.
    @discardableResult public func merge(_ v: JSONValue, from mac: String, now: Date = Date()) throws -> CatalogueRevision? {
        let mac = Text.safe(mac, max: 40), today = Day(now); trouble[mac] = nil
        guard v["schema"]?.string == Self.schema, case .object(let far)? = v["entries"], try Wire.encoder().encode(v).count <= CatalogueRules.maxBytes else { trouble[mac] = "The catalogue from another Mac could not be used. It may have a different version of the app."; return nil }
        var new: [String: CatalogueEntry] = [:], bad = 0; let old = auto
        if let raw = v["auto"], raw != .null { if let a = try? Wire.decode(CatalogueAuto.self, from: raw) { auto.merge(a.cleaned(now: now)) } else { bad += 1 } }
        var c = value
        for (k, raw) in far.sorted(by: { $0.key < $1.key }) {
            do {
                var e = Self.together(try CatalogueEntry.read(raw), v["colours"], mine: entries[k]?.panel); try Self.check(k, e, today: today)
                func then(_ d: Date) -> Date { Date(timeIntervalSince1970: min(d, now).timeIntervalSince1970.rounded(.down)) }      // a fast clock must not win for ever
                e.at = then(e.at); e.parts = e.parts?.mapValues { var s = $0; s.at = then(s.at); return s }
                if k.hasPrefix("model:") {
                    var p = ModelPieces(k, entries[k]); let was = p; p.take(ModelPieces(k, e), in: c); guard p != was else { continue }
                    e = p.entry; try Self.check(k, e, today: today); if let m = p.model { c = c.with(m) }
                } else if let m = entries[k], m == e || !Self.isLater(e, m) { continue }
                var all = entries; for (a, b) in new { all[a] = b }; all[k] = e; try Self.size(Self.laid(all)); new[k] = e
            } catch { bad += 1 }
        }
        if bad > 0 { trouble[mac] = "\(bad) catalogue entries from another Mac broke the rules and were not used." }
        do {
            let by = new.contains { k, e in CatalogueRevision.Change(key: k, before: entries[k], after: e).touched.contains { e.parts?[$0.piece]?.owner ?? e.owner } }
            if let r = try save(new, what: "sync", by: mac, owner: by, now: now) { return r }
            if auto != old { try persist() }; return nil
        } catch { auto = old; throw error }
    }
}
extension CatalogueRevision.Change {
    /// What it changed: the pieces of a model, or the item itself as "". `value` is false for a piece that only got a later date.
    var touched: [(piece: String, value: Bool)] {
        guard key.hasPrefix("model:") else { return [("", true)] }; let a = ModelPieces(key, before), b = ModelPieces(key, after), v = Set(ModelPieces.differ(a, b))
        let dates = after.parts == nil ? [] : b.stamps.filter { k, s in a.stamps[k].map { $0.at != s.at || $0.by != s.by } ?? true }.map(\.key)
        return v.union(dates).sorted().map { ($0, v.contains($0)) }
    }
    func name(_ piece: String) -> String { piece.isEmpty ? key : key + "/" + piece }
    /// Who set it and when. Nil when an earlier version did not keep that.
    func stamp(_ piece: String) -> String? {
        func words(_ at: Date, _ by: String, _ owner: Bool) -> String { "\(at.timeIntervalSince1970) \(by) \(owner)" }
        return piece.isEmpty ? words(after.at, after.by, after.owner) : after.parts?[piece].map { words($0.at, $0.by, $0.owner) }
    }
    func sets(_ piece: String, like o: Self) -> Bool { piece.isEmpty ? after.same(as: o.after) : ModelPieces(key, after).values[piece] == ModelPieces(key, o.after).values[piece] }
}
public extension HelperContext {
    /// Beside config.json, and the same store for everyone who asks.
    var catalogue: CatalogueStore { .at(folder) }
    var folder: URL { config.url.deletingLastPathComponent() }
}
