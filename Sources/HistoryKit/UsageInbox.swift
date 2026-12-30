import Foundation
import HelperCore

/// The first time two Macs meet, hundreds of thousands of requests come over. Their keys are in no order, so each page of them touches
/// nearly every part of the database, and saved page by page 175,000 requests wrote gigabytes. So full pages are kept as they came, and
/// go in together when the last one is here, in the order of their keys.
extension UsageStore {
    /// From this many lines a page is a full one.
    static let full = 1000
    /// Room for the parts of the indexes that change, while the pages go in. Given back afterwards.
    static let room = 32_000

    func keepsPages(of mac: String) async throws -> Bool { try await !db.run("SELECT 1 x FROM usage_inbox WHERE mac=? LIMIT 1", [.text(mac)]).isEmpty }
    /// Packed. A restart goes on after the last page that is here, and none is asked for twice.
    func keep(_ page: UsagePage, from mac: String) async throws {
        let p = page.cleaned()
        let body = try (try Wire.encoder().encode(p) as NSData).compressed(using: .lzfse) as Data
        try await db.run("INSERT INTO usage_inbox(mac,book,next,body) VALUES(?,?,?,?)", [.text(mac), .text(p.book), .int(Int64(p.next)), .blob(body)])
    }

    /// Counts every page that is kept of that Mac. Stopped at any point, it starts again with the same pages and ends the same.
    func settle(from mac: String, now: Date) async throws {
        let parts = try await db.run("SELECT n FROM usage_inbox WHERE mac=? ORDER BY n", [.text(mac)]).compactMap { $0["n"]?.int }; guard let last = parts.last else { return }
        let table = "usage_in_" + UUID().uuidString.prefix(8)
        try await db.run("ATTACH ':memory:' AS \(table)")
        do { try await settle(parts, last, table + ".r", mac, now); try await db.run("DETACH \(table)") } catch { _ = try? await db.run("DETACH \(table)"); throw error }
    }
    private func settle(_ parts: [Int64], _ last: Int64, _ r: String, _ mac: String, _ now: Date) async throws {
        let words = words, macName = mac
        func page(_ n: Int64) async throws -> UsagePage {
            guard case .blob(let d)? = try await db.run("SELECT body FROM usage_inbox WHERE n=?", [.int(n)]).first?["body"], let raw = try? (d as NSData).decompressed(using: .lzfse) as Data, let p = try? Wire.decoder().decode(UsagePage.self, from: raw) else {
                // It is asked for again, from where the last count ended.
                try await db.run("DELETE FROM usage_inbox WHERE mac=?", [.text(mac)]); throw Failure(.failed, "Kept token counts of another Mac could not be read.")
            }
            return p
        }
        var names: Set<String> = [mac]; for n in parts { names.formUnion(try await page(n).names); try Task.checkCancellation() }
        let all = names.sorted(); try await change { db in for n in all { _ = try words.id(n, db) } }
        // All of them side by side in memory, as numbers. Nothing in the file is touched yet, and others get the database between two pages.
        try await db.run("CREATE TABLE \(r)(key INTEGER,n INTEGER,at REAL,provider INTEGER,model INTEGER,project INTEGER,chat INTEGER,run INTEGER,account INTEGER,ran INTEGER,fast INTEGER,new_input INTEGER,cache_read INTEGER,write_5m INTEGER,write_1h INTEGER,output INTEGER,thinking INTEGER,seen INTEGER,bits INTEGER,fresh INTEGER,PRIMARY KEY(key,n)) WITHOUT ROWID")
        var count = 0, newest: UsagePage?
        var totals: [ToolTotal] = [], cursor: (book: String, next: Int)?
        for part in parts {
            try Task.checkCancellation(); let p = try await page(part), items = p.items(now).items, from = count
            try await change { db in
                for (k, (i, account)) in items.enumerated() {
                    let key = try words.gravityKey(i, db)
                    let t = i.tokens, s = try SavedRequest(i, words, db), ids = [s.provider, s.model, s.project, s.chat, s.run, try words.id(account, db), Int64(i.ran), i.fast ? 1 : 0]
                    try db.run("INSERT INTO \(r) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,0)", [.int(key), .int(Int64(from + k)), .real(i.at)] + (ids + [t.newInput, t.cacheRead, t.cacheWrite5m, t.cacheWrite1h, t.output, t.thinking].map(Int64.init) + [s.seen, s.bits]).map { .int($0) })
                }
            }
            if let part = p.totals {
                totals += part
                if let next = p.totalsNext, next >= 0 { cursor = (p.book, next) }
            }
            count += items.count; newest = p
        }
        guard let place = try newest?.place(of: mac, now) else { return }
        // What nobody has yet goes in at once, table by table, in the order of the keys. For it, this is what `put` does.
        try await db.run("PRAGMA cache_size=-\(Self.room)")
        do {
            try await change { db in
                let me = Database.Value.int(try words.id(mac, db)), figures = "new_input,cache_read,write_5m,write_1h,output,thinking"
                try db.run("UPDATE \(r) AS r SET fresh=1 WHERE NOT EXISTS (SELECT 1 FROM usage_t3 t WHERE t.origin IS NOT NULL AND t.stamp BETWEEN r.at-0.0005 AND r.at+0.0005) AND NOT EXISTS (SELECT 1 FROM usage_request q WHERE q.key=r.key) AND NOT EXISTS (SELECT 1 FROM usage_copy c WHERE c.key=r.key) AND NOT EXISTS (SELECT 1 FROM \(r) e WHERE e.key=r.key AND e.n<r.n)")
                try db.run("INSERT INTO usage_request(key,at,provider,model,project,chat,run,account,mac,fast,band,\(figures)) SELECT key,at,provider,model,project,chat,run,account,iif(ran>0,?,0),fast,\(Self.band(words.steps)),\(figures) FROM \(r) WHERE fresh ORDER BY key", [me])
                try db.run("INSERT OR REPLACE INTO usage_proof SELECT key,seen,bits FROM \(r) WHERE fresh ORDER BY key")
                try db.run("INSERT INTO usage_copy(key,mac,ran,folder,account,rev,own) SELECT key,?,ran,0,account,0,0 FROM \(r) WHERE fresh ORDER BY key", [me])
            }
        } catch { try await calm(); throw error }
        try await calm()
        // The rest is known already, from this Mac or another: each is weighed against what is there.
        var after = (Int64.min, Int64(-1)), more = true
        while more {
            try Task.checkCancellation(); let from = after
            (after, more) = try await change { [totals, cursor] db in
                let mac = try words.id(mac, db), rows = try db.run("SELECT * FROM \(r) WHERE (key,n)>(?,?) AND fresh=0 ORDER BY key,n LIMIT 2000", [.int(from.0), .int(from.1)])
                for x in rows { guard let key = x["key"]?.int, let ran = x["ran"]?.int, let account = x["account"]?.int else { continue }; try words.put(SavedRequest(x), key: key, ran: Int(ran), ownSignIn: false, mac: mac, own: false, folder: 0, account: account, db) }
                let end = rows.count < 2000
                if end {
                    for t in totals { try words.put(t, mac: mac, own: false, db) }
                    if let cursor { try db.set("usage_totals/\(macName)", "\(cursor.next) \(cursor.book)") }
                    try db.run("INSERT OR REPLACE INTO usage_peer VALUES(?,?,?,?)", place)
                    try db.run("DELETE FROM usage_inbox WHERE mac=? AND n<=?", [place[0], .int(last)])
                }
                return ((rows.last?["key"]?.int ?? from.0, rows.last?["n"]?.int ?? from.1), !end)
            }
        }
    }
    /// Requests of a tool this version does not know were passed over: which tools, and where to ask that Mac from once it does.
    struct Later: Codable { var at: Int, tools: Set<String> }
    static func later(of mac: String, _ db: isolated Database) throws -> Later? { try db.get("usage_later.\(mac)").flatMap { try? JSONDecoder().decode(Later.self, from: Data($0.utf8)) } }
    func passedOver(_ tools: Set<String>, from mac: String, at cursor: Int) async throws {
        try await db.transaction { db in
            let was = try Self.later(of: mac, db), new = Later(at: min(was?.at ?? cursor, cursor), tools: tools.union(was?.tools ?? []).filter { $0.utf8.count <= 40 }.sorted().prefix(20).reduce(into: []) { $0.insert($1) })
            if was?.at != new.at || was?.tools != new.tools { try db.set("usage_later.\(mac)", String(decoding: try JSONEncoder().encode(new), as: UTF8.self)) }
        }
    }
    /// After an update that knows one of them, that Mac is asked again from there. What is here already keeps its keys and is counted once.
    func askAgain(_ mac: String) async throws {
        guard let l = try await db.reading({ try Self.later(of: mac, $0) }), l.tools.contains(where: { Provider(rawValue: $0) != nil }) else { return }
        try await db.transaction { db in
            try db.run("DELETE FROM usage_inbox WHERE mac=?", [.text(mac)])
            try db.run("UPDATE usage_peer SET cursor=min(cursor,?) WHERE mac=?", [.int(Int64(l.at)), .text(mac)])
            try db.run("DELETE FROM kv WHERE k=?", [.text("usage_later.\(mac)")])
        }
    }
    private func calm() async throws { try await db.run("PRAGMA cache_size=-2000"); try await db.run("PRAGMA shrink_memory") }
}

extension UsagePage {
    /// Names that are not allowed here are left out. A chat with one keeps its tokens, under a name made from it.
    func cleaned() -> UsagePage {
        var p = self, chats: Set<Int>?
        p.names = names.enumerated().map { i, name in
            if let good = Clean.label(name, limit: 160) { return good }
            let of = chats ?? Set(rows.split(separator: "\n").compactMap { let f = $0.split(separator: " "); return f.count > 5 ? Int(f[5]) : nil }); chats = of
            return of.contains(i) ? "chat-" + Text.shortHash(name) : ""
        }
        return p
    }
    /// From another Mac, so every figure is checked before it can reach a total. `bad` lines could not be read.
    /// Two kinds are whole and still of no use here, and are passed over: one dated by a clock that was wrong, which no answer would show, and one of a tool
    /// that only a newer version knows. `later` names those tools. Asked for again and again they would hold up everything that comes after them.
    /// While the two clocks are more than a day apart, nobody knows which one is wrong. If it is this one, the dates are good, so they are asked for again.
    func items(_ now: Date) -> (items: [(item: UsageItem, account: String)], bad: Int, later: Set<String>) {
        var later: Set<String> = [], passed = 0
        let names = names.map { Clean.label($0, limit: 160) }
        let lines = rows.split(separator: "\n"), proof = proof?.split(separator: "\n").map { $0.split(separator: " ").map { Int64($0) ?? -1 } }, tomorrow = now.timeIntervalSince1970 + 86400, apart = (coverage.to?.timeIntervalSince1970 ?? 0) >= tomorrow
        let items = lines.indices.compactMap { n -> (item: UsageItem, account: String)? in
            let line = lines[n], how = proof.map { $0.indices.contains(n) ? $0[n] : [] } ?? [0, 0]
            guard how.count == 2, (0...15).contains(how[1]), how[1] & 3 < 3, how[0] >= 0 else { return nil }
            // From another Mac, so every figure is checked before it can reach a total. One field more or less, and the others may mean something else.
            let words = line.split(separator: " ", omittingEmptySubsequences: false), f = words.compactMap { Int64($0) }
            guard words.count == 16, f.count == 16, (0...1).contains(f[9]), f[2...7].allSatisfy({ $0 == -1 || names.indices.contains(Int(clamping: $0)) }), f[10...15].allSatisfy({ (0...1_000_000_000_000).contains($0) }), (0...2).contains(f[8]) else { return nil }
            guard f[1] > 0, Double(max(f[1], how[0])) / 1000 < tomorrow else { if f[1] <= 0 || !apart { passed += 1 }; return nil }
            func word(_ i: Int) -> String? { names.indices.contains(Int(f[i])) ? names[Int(f[i])] : nil }
            guard let tool = word(2) else { return nil }
            guard let p = Provider(rawValue: tool) else { later.insert(tool); passed += 1; return nil }
            let origin = t3.flatMap { $0.count == lines.count ? $0[n] : nil } ?? 0
            guard (0...2).contains(origin), let chat = word(5) ?? (origin > 0 && f[5] == -1 ? "" : nil) else { return nil }
            let t = UsageTokens(newInput: Int(f[10]), cacheRead: Int(f[11]), cacheWrite5m: Int(f[12]), cacheWrite1h: Int(f[13]), output: Int(f[14]), thinking: Int(min(f[14], f[15])))
            return (UsageItem(key: f[0], at: Double(f[1] / 1000) + Double(f[1] % 1000) / 1000, provider: p, model: word(3), project: word(4), chat: chat, run: word(6) ?? chat, fast: f[9] == 1, ran: Int(f[8]), told: how[1] & 4 != 0, isAdvice: how[1] & 8 != 0, grade: Int(how[1] & 3), written: how[0] > 0 ? Double(how[0]) / 1000 : nil, tokens: t, t3: origin > 0, t3File: origin == 2 ? 0 : nil), word(7) ?? "")
        }
        return (items, lines.count - items.count - passed, later)
    }
    /// How far that Mac has been read, as a row of `usage_peer`.
    func place(of mac: String, _ now: Date) throws -> [Database.Value] {
        var c = coverage; c.id = mac; c.state = .live
        // Until the last page is in, what that Mac has read is not yet what this Mac knows.
        if more { c.complete = false; c.from = nil; c.to = nil } else { c.to = c.to.map { min($0, now) } }
        return [.text(mac), .text(book), .int(Int64(next)), .text(String(decoding: try Wire.encoder().encode(c), as: UTF8.self))]
    }
}
