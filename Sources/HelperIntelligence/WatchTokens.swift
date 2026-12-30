import Foundation
import HelperCore

/// What the chats of this Mac used in the last minutes, for whoever watches. Every look reads only the requests that changed since the one before, by the number the counter gives each of them.
/// One request is one key, so what is counted again replaces what was there, and nothing is ever added twice. Requests another Mac made and that were only copied here are left out.
/// It has a connection of its own that only reads, from the first look until `close`.
package actor WatchTokens {
    package struct Use: Sendable, Equatable {
        package var tokens = 0, output = 0, usd = 0.0, bare = 0, priced = 0       // `bare`: requests of which some tokens have no known price, or were dearer than it
        mutating func add(_ h: Held, _ n: Int = 1) { tokens += n * h.tokens; output += n * h.output; usd += Double(n) * h.usd; if h.isBare { bare += n }; if h.isPriced { priced += n } }
        static func + (a: Self, b: Self) -> Self { Self(tokens: a.tokens + b.tokens, output: a.output + b.output, usd: a.usd + b.usd, bare: a.bare + b.bare, priced: a.priced + b.priced) }
        private var money: Double { max(0, (usd * 1e6).rounded() / 1e6) }
        package var shown: WatchUse { WatchUse(tokens: max(0, tokens), output: max(0, output), usd: priced > 0 ? money : nil, atLeast: priced > 0 && bare > 0 ? true : nil) }
        func bar(_ at: Double) -> WatchBar { WatchBar(at: at, tokens: max(0, tokens), output: max(0, output), usd: priced > 0 ? money : nil, atLeast: priced > 0 && bare > 0 ? true : nil) }
    }
    /// One chat or sub-agent. `chat` is the one a person or a program started. `own` is nil when a part of it has not been added up yet.
    package struct Run: Sendable, Equatable {
        package var run: String, chat: String, parent: String?, provider: String, model: String?, project: String?
        /// Only when all of the last ten minutes is known to be from one.
        package var account: String?
        package var first: Double, last: Double, own: WatchUse?, branch: WatchUse?, children: Int?, bars: [WatchBar]
        /// What its own record says: finished, limit, error, interrupted, open. nil: nothing.
        package var stop: String?, stopAt: Double?
        package var isInner: Bool { run != chat }
    }
    package struct Picture: Sendable { package var at: Double, bars: [WatchBar], runs: [String: Run] }
    /// For tests and measuring: how often the database was asked for anything, how often it was read anew, and how many requests came out of it.
    package private(set) var looks = 0, loads = 0, rows = 0, isOpen = false

    struct Held: Equatable { var run, chat, provider, model, project, account: String, at: Double, tokens, output: Int, usd: Double, isBare, isPriced: Bool }
    /// A run and what it used before `from`, as it was joined. nil: not joined yet, though it has older requests.
    private struct Node { var parent: String?, began: Double?, base: Use?, held = Use(); var whole: Use? { base.map { $0 + held } } }
    private let db: Database, mac: String
    private var reader: Database?, me: Int64?, book: String?, rev: Int64 = 0, taken: Int64 = 0, from = 0.0, loadedAt = 0.0, again = 0.0
    private var held: [Int64: Held] = [:], keys: [String: Set<Int64>] = [:], all: [Double: Use] = [:]
    private var chats: [String: [String: Node]] = [:], shown: [String: Run] = [:]
    // A partial family cannot give a branch total or a child count until the next full read.
    private var partialChats: Set<String> = []
    private var prices: (any PriceBook)?
    /// The most changed requests one look takes one by one. Beyond it, while old chats are being counted, the last minutes are read anew instead, and not at every look.
    static let most = 400, everyLoad = 300.0
    private static let requestLimit = 20_000, factLimit = 2_000
    package init(db: Database, mac: String) { self.db = db; self.mac = mac }

    /// A nil picture means there is nothing new to send. Only a current reading confirms that no changes are waiting.
    package enum Reading: Sendable { case current(Picture?), pending }
    package func look(prices new: (any PriceBook)?, now: Double = Date().timeIntervalSince1970) async throws -> Picture? {
        switch try await poll(prices: new, now: now) {
        case .current(let picture): return picture
        case .pending: return nil
        }
    }

    /// What a look had taken before it failed cannot be trusted, so the next one reads the last minutes anew: after a second, then after longer and longer, half a minute at most. Until one has succeeded every look throws.
    package func poll(prices new: (any PriceBook)?, now: Double) async throws -> Reading {
        if let p = pause, now >= p.from, now < p.until { throw NotYet() }
        do { let p = try await read(new, now); try Task.checkCancellation(); pause = nil; failed = 0; return p }
        // A full window is expensive to read and unlikely to fit a second later. Use the longest retry interval.
        catch is WindowTooLarge { startOver(); pause = (now, now + 30); throw WindowTooLarge() }
        catch { startOver(); pause = (now, now + min(30, Double(1 << min(failed, 5)))); failed += 1; throw error }
    }
    /// The next look reads the last minutes anew and answers with all of it. Also for whoever asked and did not get the answer in time.
    package func startOver() { from = 0; loadedAt = 0 }
    package struct NotYet: Error {}
    private struct WindowTooLarge: Error {}
    private var pause: (from: Double, until: Double)?, failed = 0
    private func read(_ new: (any PriceBook)?, _ now: Double) async throws -> Reading {
        if reader == nil { reader = try await db.reader() ?? db; isOpen = true }
        looks += 1; let r = reader!, mac = mac, rev = rev, taken = taken, me = me, book = book
        let head = try await r.reading { db -> (me: Int64?, book: String?, rev: Int64, taken: Int64) in
            let id = try me ?? db.run("SELECT id FROM usage_name WHERE text=?", [.text(mac)]).first?["id"]?.int
            let n = try db.run("SELECT (SELECT max(rev) FROM usage_copy WHERE rev>0) a,(SELECT max(rev) FROM usage_withdrawn) b,(SELECT v FROM kv WHERE k='usage_book') c").first
            return (id, n?["c"]?.string, n?["a"]?.int ?? 0, n?["b"]?.int ?? 0)
        }
        self.me = head.me
        guard let id = head.me else { // Nothing was ever counted here.
            guard loadedAt == 0 else { return .current(nil) }
            loadedAt = now
            return .current(Picture(at: now, bars: [], runs: [:]))
        }
        let isNew = head.rev != rev || head.taken != taken
        if self.from == 0 || head.book != book || head.rev < rev || now < loadedAt || now - loadedAt >= Self.everyLoad { return try await load(r, id, head.book, new, now) }
        guard isNew else { return .current(aged(now)) }
        guard now >= again else { return .pending }
        if head.taken != taken { return try await load(r, id, head.book, new, now) }         // rare: a count was corrected and requests went
        let start = from, changed = try await r.reading { db in try db.run("""
            SELECT \(Self.columns),r.mac mac,c.rev rev FROM usage_copy c CROSS JOIN usage_request r ON r.key=c.key \(Self.names) WHERE c.rev>0 AND c.rev>? AND c.mac=? ORDER BY c.rev LIMIT ?
            """, [.int(rev), .int(id), .int(Int64(Self.most + 1))]) }
        rows += changed.count
        guard changed.count <= Self.most else { again = now + 10; return try await load(r, id, head.book, new, now) }
        var touched: Set<String> = [], older: Set<String> = []
        for row in changed {
            guard let k = row["key"]?.int, let h = one(row) else { continue }
            if let was = held[k] { put(was, k, -1); touched.insert(was.run) }
            // A request from before the part that is kept here belongs to what was joined, and is added up there.
            guard h.at >= start, row["mac"]?.int == id else { if chats[h.chat]?[h.run] != nil { older.insert(h.chat) }; continue }
            put(h, k, 1); touched.insert(h.run)
        }
        self.rev = changed.last?["rev"]?.int ?? head.rev; self.taken = head.taken
        let missing = Set(touched.compactMap { keys[$0]?.first.flatMap { held[$0] } }.filter { chats[$0.chat]?[$0.run]?.base == nil || chats[$0.chat]?[$0.run]?.parent == nil && $0.run != $0.chat }.map(\.chat))
        try await about(missing.union(older), touched, r, now)
        return .current(picture(touched, now))
    }
    /// Nobody watches. The connection is closed, and what was read is let go.
    package func close() {
        partialChats = []
        reader = nil; isOpen = false; held = [:]; keys = [:]; all = [:]; chats = [:]; shown = [:]; stops = [:]; prices = nil; pause = nil; failed = 0; from = 0; loadedAt = 0; rev = 0; taken = 0; again = 0; me = nil; book = nil
    }

    // MARK: Reading
    private static let columns = "r.key key,r.at at,p.text provider,m.text model,j.text project,h.text chat,u.text run,a.text account,r.fast fast,r.band band,r.new_input i,r.cache_read cr,r.write_5m w5,r.write_1h w1,r.output o"
    private static let names = "JOIN usage_name p ON p.id=r.provider JOIN usage_name m ON m.id=r.model JOIN usage_name j ON j.id=r.project JOIN usage_name h ON h.id=r.chat JOIN usage_name u ON u.id=r.run JOIN usage_name a ON a.id=r.account"
    /// The last minutes, from the start of a quarter of an hour: everything before it is in the joined quarters.
    private func load(_ r: Database, _ id: Int64, _ book: String?, _ new: (any PriceBook)?, _ now: Double) async throws -> Reading {
        loads += 1; prices = new; let start = ((now - WatchPart.seconds - 60) / 900).rounded(.down) * 900
        let got = try await r.reading { db -> (rows: [[String: Database.Value]], rev: Int64, taken: Int64) in
            // What the owner cleared is not shown again.
            let since = try db.run("SELECT v FROM kv WHERE k='records.chats'").first?["v"]?.string.flatMap(Double.init) ?? 0
            let rows = try db.run("SELECT \(Self.columns) FROM usage_request r INDEXED BY usage_request_at \(Self.names) WHERE r.at>=? AND r.mac=? ORDER BY r.at DESC LIMIT ?", [.real(max(start, since)), .int(id), .int(Int64(Self.requestLimit + 1))])
            let n = try db.run("SELECT (SELECT max(rev) FROM usage_copy WHERE rev>0) a,(SELECT max(rev) FROM usage_withdrawn) b").first
            return (rows, n?["a"]?.int ?? 0, n?["b"]?.int ?? 0)
        }
        try Task.checkCancellation(); rows += got.rows.count
        // Even requests outside the bars contribute to whole runs. Never adopt a truncated baseline or its revisions.
        guard got.rows.count <= Self.requestLimit else { throw WindowTooLarge() }
        partialChats = []; held = [:]; keys = [:]; all = [:]; chats = [:]; shown = [:]; stops = [:]; from = start; loadedAt = now; rev = got.rev; taken = got.taken; self.book = book
        for row in got.rows { if let k = row["key"]?.int, let h = one(row) { put(h, k, 1) } }
        let recent = Set(held.values.filter { $0.at >= now - WatchPart.seconds }.map(\.run))
        try await about(Set(held.values.filter { recent.contains($0.run) }.map(\.chat)), recent, r, now)
        return .current(picture(recent, now))
    }
    private func one(_ row: [String: Database.Value]) -> Held? {
        func n(_ k: String) -> Int { Int(row[k]?.int ?? 0) }
        guard let at = row["at"]?.double, let run = row["run"]?.string, !run.isEmpty else { return nil }
        let t = UsageTokens(newInput: n("i"), cacheRead: n("cr"), cacheWrite5m: n("w5"), cacheWrite1h: n("w1"), output: n("o")), model = row["model"]?.string ?? "", who = row["provider"]?.string ?? ""
        let c = cost(t, model, who, at, n("band"), n("fast") != 0), chat = row["chat"]?.string ?? ""
        return Held(run: run, chat: chat.isEmpty ? run : chat, provider: who, model: model, project: row["project"]?.string ?? "", account: row["account"]?.string ?? "", at: at, tokens: t.total, output: t.output, usd: c.usd, isBare: c.bare, isPriced: c.priced)
    }
    /// The same prices as in the usage reports. A tool that does not say how long its cache lasts has no price for writing it.
    private func cost(_ t: UsageTokens, _ model: String, _ who: String, _ at: Double, _ band: Int, _ fast: Bool) -> (usd: Double, bare: Bool, priced: Bool) {
        guard t.total > 0 else { return (0, false, false) }
        guard let prices, let p = Provider(rawValue: who), !model.isEmpty else { return (0, true, false) }
        var rates = prices.rates(model: model, provider: p, at: Date(timeIntervalSince1970: at), inputTokens: band + 1); if p == .codex || p == .antigravity { rates[2] = nil }
        var usd = 0.0, bare = fast, priced = false
        for (k, rate) in zip(TokenKind.allCases, rates) where t[k] > 0 { if let rate { usd += Double(t[k]) * rate / 1e6; priced = true } else { bare = true } }
        return (usd, bare, priced)
    }
    private func put(_ h: Held, _ key: Int64, _ n: Int) {
        held[key] = n > 0 ? h : nil
        if n > 0 { keys[h.run, default: []].insert(key) } else { keys[h.run]?.remove(key); if keys[h.run]?.isEmpty == true { keys[h.run] = nil } }
        all[Self.bar(h.at), default: Use()].add(h, n); chats[h.chat, default: [:]][h.run, default: Node()].held.add(h, n)
    }
    private static func bar(_ at: Double) -> Double { (at / WatchPart.step).rounded(.down) * WatchPart.step }

    /// What these chats and their sub-agents used before the part that is kept here, from the joined quarters, and what their own records say of these runs.
    private func about(_ those: Set<String>, _ runs: Set<String>, _ r: Database, _ now: Double) async throws {
        guard !those.isEmpty || !runs.isEmpty else { return }
        let start = from, id = me ?? 0
        struct Part { var model, provider: String, q: Double, band: Int, fast: Bool, t: UsageTokens }
        let got = try await r.reading { db -> (parts: [String: [(run: String, parent: String, began: Double?, parts: [Part])]], stops: [String: (String, Double?)], older: Set<String>, partial: Set<String>) in
            var out: [String: [(run: String, parent: String, began: Double?, parts: [Part])]] = [:], stops: [String: (String, Double?)] = [:], older: Set<String> = []
            var partial: Set<String> = []
            func number(of text: String, _ db: isolated Database) throws -> Int64? { try db.run("SELECT id FROM usage_name WHERE text=?", [.text(text)]).first?["id"]?.int }
            for chat in those {
                guard let c = try number(of: chat, db) else { continue }
                let facts = try db.run("SELECT f.id id,f.first began,u.text run,p.text parent FROM run_fact f JOIN usage_name u ON u.id=f.run JOIN usage_name p ON p.id=f.parent WHERE f.chat=? AND f.mac=? LIMIT ?", [.int(c), .int(id), .int(Int64(Self.factLimit + 1))])
                let capped = facts.count > Self.factLimit
                if capped { partial.insert(chat) }
                out[chat] = try facts.prefix(Self.factLimit).compactMap { f in
                    guard let fact = f["id"], let run = f["run"]?.string else { return nil }
                    // Without a whole branch only the requested runs can use their older parts.
                    if capped && !runs.contains(run) { return nil }
                    let parts = try db.run("""
                        SELECT q.q q,m.text model,p.text provider,q.fast fast,q.band band,sum(q.new_input) i,sum(q.cache_read) cr,sum(q.write_5m) w5,sum(q.write_1h) w1,sum(q.output) o
                        FROM run_part q JOIN usage_name m ON m.id=q.model JOIN usage_name p ON p.id=q.provider WHERE q.fact=? AND q.q<? GROUP BY q.q,q.model,q.provider,q.fast,q.band
                        """, [fact, .real(start)]).map { x in
                        func n(_ k: String) -> Int { Int(x[k]?.int ?? 0) }
                        return Part(model: x["model"]?.string ?? "", provider: x["provider"]?.string ?? "", q: x["q"]?.double ?? 0, band: n("band"), fast: n("fast") != 0, t: UsageTokens(newInput: n("i"), cacheRead: n("cr"), cacheWrite5m: n("w5"), cacheWrite1h: n("w1"), output: n("o")))
                    }
                    return (run, f["parent"]?.string ?? "", f["began"]?.double, parts)
                }
            }
            let joined = Set(out.values.joined().map(\.run))
            for run in runs {
                guard let n = try number(of: run, db) else { continue }
                if !joined.contains(run), try !db.run("SELECT 1 FROM usage_request WHERE run=? AND at<? LIMIT 1", [.int(n), .real(start)]).isEmpty { older.insert(run) }
                if let s = try db.run("SELECT json_extract(body,'$.stop') stop,json_extract(body,'$.stopAt') at FROM run_tally WHERE run=? AND json_valid(body)", [.int(n)]).first, let word = s["stop"]?.string { stops[run] = (word, s["at"]?.double) }
            }
            return (out, stops, older, partial)
        }
        // A delta can discover the limit while the parent is already on screen.
        if !got.partial.isEmpty {
            partialChats.formUnion(got.partial)
            for run in shown.values.filter({ got.partial.contains($0.chat) }).map(\.run) {
                shown[run]?.branch = nil
                shown[run]?.children = nil
            }
        }
        for chat in those {
            for f in got.parts[chat] ?? [] {
                var base = Use(); for p in f.parts { let c = cost(p.t, p.model, p.provider, p.q, p.band, p.fast); base.tokens += p.t.total; base.output += p.t.output; base.usd += c.usd; if c.bare { base.bare += 1 }; if c.priced { base.priced += 1 } }
                var node = chats[chat]?[f.run] ?? Node(); node.base = base; node.began = f.began; node.parent = f.parent.isEmpty ? node.parent : f.parent; chats[chat, default: [:]][f.run] = node
            }
        }
        for run in runs { guard let chat = keys[run]?.first.flatMap({ held[$0]?.chat }) else { continue }
            if chats[chat]?[run]?.base == nil, !got.older.contains(run) { chats[chat]?[run]?.base = Use() }
            if let s = got.stops[run] { stops[run] = s } else { stops[run] = nil }
        }
        // A sub-agent is started by the chat it is in, unless it says that another one did.
        for chat in Set(runs.compactMap { keys[$0]?.first.flatMap { held[$0]?.chat } }) { for run in chats[chat]?.keys.map({ $0 }) ?? [] where run != chat && chats[chat]?[run]?.parent == nil { chats[chat]?[run]?.parent = chat } }
    }
    private var stops: [String: (String, Double?)] = [:]

    // MARK: Adding up
    private func picture(_ touched: Set<String>, _ now: Double) -> Picture {
        let edge = now - WatchPart.seconds
        var again = touched; for run in touched { if let chat = keys[run]?.first.flatMap({ held[$0]?.chat }), chat != run { again.formUnion(shown.keys.filter { shown[$0]?.chat == chat }); again.insert(chat) } }
        for run in again {
            let mine = (keys[run] ?? []).compactMap { held[$0] }
            guard let last = mine.max(by: { $0.at < $1.at }), let node = chats[last.chat]?[run] else { shown[run] = nil; continue }
            guard last.at >= edge || shown.values.contains(where: { $0.chat == run && $0.last >= edge }) else { shown[run] = nil; continue }
            var bars: [Double: Use] = [:]; for h in mine where h.at >= edge - WatchPart.step { bars[Self.bar(h.at), default: Use()].add(h) }
            let recent = Set(mine.filter { $0.at >= edge }.map(\.account)), family = chats[last.chat] ?? [:]
            let partial = partialChats.contains(last.chat), below = partial ? [] : Self.below(run, family)
            var branch: Use? = below.isEmpty ? nil : node.whole; for x in below { branch = branch.flatMap { b in family[x]?.whole.map { b + $0 } } }
            var x = Run(run: run, chat: last.chat, parent: run == last.chat ? nil : node.parent ?? last.chat, provider: last.provider, model: last.model.isEmpty ? shown[run]?.model : last.model, project: last.project.isEmpty ? nil : last.project,
                        account: recent.count == 1 ? recent.first.flatMap { $0.isEmpty ? nil : $0 } : nil, first: min(node.began ?? .infinity, mine.map(\.at).min() ?? last.at), last: last.at, own: node.whole?.shown, branch: branch?.shown, children: partial ? nil : below.count, bars: bars.map { $0.value.bar($0.key) }.sorted { $0.at < $1.at })
            if let s = stops[run] { x.stop = s.0; x.stopAt = s.1 }
            shown[run] = x
        }
        return aged(now, always: true)!
    }
    /// Everybody it started, and whom those started.
    private static func below(_ run: String, _ family: [String: Node]) -> Set<String> {
        guard family.count > 1 else { return [] }
        var out: Set<String> = [], next = [run]; let kids = Dictionary(grouping: family.keys.filter { family[$0]?.parent != nil && family[$0]?.parent != $0 }) { family[$0]!.parent! }
        while let x = next.popLast() { for k in kids[x] ?? [] where k != run && out.insert(k).inserted { next.append(k) } }
        return out
    }
    /// The same a moment later. nil when nothing went out of the last ten minutes.
    private func aged(_ now: Double, always: Bool = false) -> Picture? {
        let edge = now - WatchPart.seconds, old = shown.filter { $0.value.last < edge }.map(\.key), over = all.keys.filter { $0 < edge - WatchPart.step }
        guard always || !old.isEmpty || !over.isEmpty else { return nil }
        for run in old where !shown.values.contains(where: { $0.chat == run && $0.run != run && $0.last >= edge }) { shown[run] = nil }
        for b in over { all[b] = nil }
        return Picture(at: now, bars: all.filter { $0.value.tokens > 0 }.map { $0.value.bar($0.key) }.sorted { $0.at < $1.at }, runs: shown)
    }
}
