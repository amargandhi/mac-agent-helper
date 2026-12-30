import Foundation
import HelperCore

extension HistoryEngine: RunPaging {}
extension HistoryEngine: ModelUses {
    /// Oldest first, one for each tool, model and version. Copies of chats that ran on another Mac are left out.
    public func firstUses() async throws -> [FirstUse] {
        let c = await usageCounter(); try await c.prepare()
        // SQLite gives `bits` from the row that has the lowest time.
        return try await c.store.db.run("""
            SELECT p.text tool,m.text model,u.version,min(r.at) at,x.bits FROM usage_request r LEFT JOIN usage_proof x ON x.key=r.key JOIN usage_name p ON p.id=r.provider JOIN usage_name m ON m.id=r.model LEFT JOIN usage_run u ON u.run=r.run
            WHERE r.model<>0 AND r.mac=(SELECT id FROM usage_name WHERE text=?) AND coalesce(x.bits,0)&8=0 GROUP BY r.provider,r.model,u.version ORDER BY at,tool,model
            """, [.text(c.me)]).compactMap { r in
            guard let tool = r["tool"]?.string.flatMap(Provider.init(rawValue:)), let model = r["model"]?.string, let at = r["at"]?.double else { return nil }
            return FirstUse(tool: tool, model: model, version: r["version"]?.string, at: Date(timeIntervalSince1970: at), reported: r["bits"]?.int.flatMap { $0 & 3 == 0 && $0 & 4 == 0 ? nil : $0 & 4 != 0 })
        }
    }
}
extension HistoryEngine: UsageCounting {
    @discardableResult public func countUsage(deadline: TimeInterval) async -> Bool { await countUsage(deadline: deadline, rest: nil, past: false) }
    @discardableResult func countUsage(deadline: TimeInterval, rest pause: Double?, past: Bool = true) async -> Bool {
        let rest = pause ?? self.rest
        guard deadline.isFinite, deadline > 0, !Task.isCancelled else { return false }
        let end = ProcessInfo.processInfo.systemUptime + deadline, counter = await usageCounter(), roots = await countedRoots()
        if let watch, watch.roots != roots { watch.finish() }        // it starts again with these
        // While macOS tells of every change, what it has told up to now is read first, and then not every chat has to be asked for.
        var news: ChatNews?; if !past, let w = watch, w.roots == roots { await readNames(w, now: true); if watch === w { news = w.news } }
        let work = Task.detached(priority: .background) { [rest, folders, news] in try await counter.count(roots, until: end, rest: rest, folders: folders, past: past, news: news) }
        counter.old.follow(work)
        do { let more = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }; if let watch { watch.follow(await counter.newest) }; return more }
        catch { FileHandle.standardError.write(Data("Tokens could not be counted: \(error)\n".utf8)); if !(error is CancellationError) { countAgain() }; return false }      // lines that came meanwhile are asked for again
    }
    public func usage(_ q: UsageQuery, prices: PriceBook?, macs others: [String: String], now: Date) async throws -> UsageReport {
        // Not through the counter itself: it may be waiting for a drive, and what is counted can be shown all the same.
        try await prepare(); let counter = await usageCounter()
        if q.by == .app || q.app != nil { _ = try? await join(counter, until: ProcessInfo.processInfo.systemUptime + 0.5, rest: 0) }
        return try await counter.store.report(q, me: counter.me, prices: prices, now: now, coverage: usageCoverage(q, macs: others, now: now))
    }
    /// How far every Mac has been read, for an answer to this question.
    func usageCoverage(_ q: UsageQuery, macs others: [String: String], now: Date) async -> @Sendable (isolated Database) throws -> UsageCoverage {
        let counter = await usageCounter(), title = counter.title, me = counter.me, recent = recentlyJoined(), roots = await counter.pastRoots, failed = await counter.failedEnds, isBehind = await counter.isBehind
        return { db in
            // Each Mac counts every few minutes, so an old time means it has not been counted or reached since. One far ahead is from before a clock was put back.
            func age(_ m: inout UsageCoverage.Mac) { m.state = m.to.map { abs(now.timeIntervalSince($0)) < UsageCoverage.Mac.delay ? .live : .lastKnown } ?? .unknown }
            var macs = [try UsageCounter.saved(db, me, title)]; age(&macs[0]); if isBehind, macs[0].state == .live { macs[0].state = .lastKnown }; macs[0].reading = try Self.backlog(macs[0], recent, db, roots: roots, failed: failed); if macs[0].reading?.isLeft == false { macs[0].reading = nil }
            for r in try db.run("SELECT mac,coverage FROM usage_peer ORDER BY mac") {
                guard let id = r["mac"]?.string, let s = r["coverage"]?.string, var m = try? Wire.decoder().decode(UsageCoverage.Mac.self, from: Data(s.utf8)) else { continue }
                m.id = id; m.title = others[id] ?? m.title; age(&m); if try UsageStore.later(of: id, db) != nil { m.failed = (m.failed ?? 0) + 1; m.notRead += 1; m.complete = false; m.from = nil }; if others[id] == nil { m.removed = true }; macs.append(m)
            }
            for (id, title) in others.sorted(by: { $0.key < $1.key }) where !macs.contains(where: { $0.id == id }) { macs.append(.init(id: id, title: title)) }
            if let one = q.mac, !one.isEmpty { macs = macs.filter { $0.id == one } }
            return UsageCoverage(macs)
        }
    }

    public func noteSession(_ id: String, account: String, entry: String?, at: Date) async throws {
        try await prepare(); let counter = await usageCounter()
        // Every word is kept, also the same one again: one that arrives late may belong between two that agree.
        try await counter.store.change { db in
            guard try !db.run("INSERT INTO usage_session VALUES(?,?,?,?) ON CONFLICT DO NOTHING RETURNING 1 x", [.text(id), .real(at.timeIntervalSince1970), .text(account), .optional(entry)]).isEmpty else { return }
            try db.run("INSERT INTO usage_heard VALUES(?) ON CONFLICT DO NOTHING", [.text(id)])
        }
    }

    // MARK: Between Macs
    public func usagePage(after cursor: Int, book: String?, limit: Int, moved: Int? = nil, totals: Int? = nil) async throws -> UsagePage {
        try await prepare(); let counter = await usageCounter(), store = counter.store, id = try await store.db.get("usage_book") ?? ""
        // What could not be counted or saved here is missing there too: the other Mac hears that something is left to read.
        var own = try await counter.coverage(); if await counter.isBehind { own.filesLeft = max(1, own.filesLeft) }; let mine = own
        let after = book == id ? max(0, cursor) : 0, limit = min(5000, max(1, limit))
        var changes: UsageStore.Moves?
        // Whose old requests are is said with the last page of requests, so the other Mac has them all by then.
        // Nor while they are still being worked out here, or it would have to write them again and again.
        if let moved, try await store.db.get("usage_whole") == nil, try await store.db.run("SELECT 1 x FROM usage_copy WHERE rev>? AND rev>0 ORDER BY rev LIMIT 1 OFFSET ?", [.int(Int64(after)), .int(Int64(limit))]).isEmpty { changes = try await store.moves(after: book == id ? max(0, moved) : 0) }
        let (found, removed) = try await store.db.reading { db in
            let found = try db.run("SELECT c.rev,c.ran,c.account mine,r.*,p.seen,p.bits,CASE WHEN t.k IS NULL THEN 0 WHEN t.origin IS NULL THEN 1 ELSE 2 END t3 FROM usage_copy c JOIN usage_request r ON r.key=c.key LEFT JOIN usage_proof p ON p.key=c.key LEFT JOIN usage_t3 t ON t.k=c.key WHERE c.rev>? AND c.rev>0 ORDER BY c.rev LIMIT ?", [.int(Int64(after)), .int(Int64(moved == nil ? limit : limit + 1))])
            let removed = try db.run("SELECT key,rev FROM usage_withdrawn WHERE rev>? ORDER BY rev LIMIT ?", [.int(Int64(after)), .int(Int64(limit + 1))])
            return (found, removed)
        }
        // Withdrawals share the cursor with requests. A replacement must wait
        // until its earlier withdrawal fits in the page.
        let stop = removed.dropFirst(limit).first?["rev"]?.int ?? Int64.max
        let rows = found.prefix(limit).prefix { ($0["rev"]?.int ?? 0) < stop }
        let moreRows = found.count > rows.count || (moved == nil && rows.count == limit)
        let edge = moreRows ? (rows.last?["rev"]?.int ?? stop) : Int64.max
        let corrections = removed.prefix(limit).prefix { ($0["rev"]?.int ?? 0) <= edge }
        let more = moreRows || removed.count > corrections.count
        if more { changes = nil }
        let next = max(rows.last?["rev"]?.int ?? Int64(after), corrections.last?["rev"]?.int ?? Int64(after))
        // A name takes its place when it is first seen, and the words are read together afterwards.
        var ids: [Int64] = [], place: [Int64: Int] = [0: -1], lines = ""; lines.reserveCapacity(rows.count * 64)
        func index(_ i: Int64) -> Int {
            if let p = place[i] { return p }
            place[i] = ids.count; ids.append(i); return ids.count - 1
        }
        for r in rows {
            func n(_ k: String) -> Int64 { r[k]?.int ?? 0 }
            if !lines.isEmpty { lines += "\n" }
            lines += "\(n("key")) \(Int64(((r["at"]?.double ?? 0) * 1000).rounded()))"
            for k in ["provider", "model", "project", "chat", "run", "mine"] {
                lines += " \(index(n(k)))"
            }
            for k in ["ran", "fast", "new_input", "cache_read", "write_5m", "write_1h", "output", "thinking"] { lines += " \(n(k))" }
        }
        let movedLines = changes?.lines.map { run, accounts in
            var line = "\(index(run))"
            for (i, account) in accounts.enumerated() {
                if i > 0 { line += " \(account.at)" }
                line += " \(index(account.id))"
            }
            return line
        }.joined(separator: "\n")
        var names = [String](repeating: "", count: ids.count)
        for start in stride(from: 0, to: ids.count, by: 400) {
            let part = ids[start..<min(start + 400, ids.count)], marks = repeatElement("?", count: part.count).joined(separator: ",")
            for r in try await store.db.run("SELECT id,text FROM usage_name WHERE id IN (\(marks))", part.map { .int($0) }) { if let i = r["id"]?.int, let p = place[i], names.indices.contains(p) { names[p] = r["text"]?.string ?? "" } }
        }
        var page = UsagePage(book: id, names: names, rows: lines, next: Int(next), more: more || changes?.more == true, coverage: mine)
        if rows.contains(where: { ($0["t3"]?.int ?? 0) != 0 }) { page.t3 = rows.map { Int($0["t3"]?.int ?? 0) } }
        if !corrections.isEmpty { page.withdrawn = corrections.compactMap { $0["key"]?.int.map(String.init) } }
        page.moved = movedLines; page.movedNext = changes?.next
        if let totals {
            let start = book == id ? max(0, totals) : 0
            let part = try await store.totalPage(after: start, limit: limit)
            page.totals = part.chats; page.totalsNext = part.next; page.more = page.more || part.more
        }
        page.proof = rows.map { "\($0["seen"]?.int ?? 0) \($0["bits"]?.int ?? 0)" }.joined(separator: "\n"); return page
    }
    public func usageCursor(of mac: String) async throws -> (book: String?, cursor: Int, totals: Int) {
        let store = await usageCounter().store; try await usageCounter().prepare(); try await store.askAgain(mac)
        return try await store.db.reading { db in
            let r = try db.run("SELECT book,next cursor,1 kept,n FROM usage_inbox WHERE mac=?1 UNION ALL SELECT book,cursor,0,0 FROM usage_peer WHERE mac=?1 ORDER BY kept DESC,n DESC LIMIT 1", [.text(mac)]).first
            let book = r?["book"]?.string, saved = try db.get("usage_totals/\(mac)")?.split(separator: " ", maxSplits: 1)
            let totals = saved.flatMap { $0.count == 2 && String($0[1]) == book ? Int($0[0]) : nil }
            return (book, Int(r?["cursor"]?.int ?? 0), totals ?? 0)
        }
    }
    public func usageMoved(of mac: String, book: String?) async throws -> Int {
        guard let book else { return 0 }
        let counter = await usageCounter(); try await counter.prepare()
        guard let value = try await counter.store.db.get("usage_moved.\(mac)"), let space = value.lastIndex(of: " "), value[..<space] == book else { return 0 }
        return Int(value[value.index(after: space)...]) ?? 0
    }
    public func addUsage(_ incoming: UsagePage, from mac: String, now: Date) async throws {
        let counter = await usageCounter(), store = counter.store; try await counter.prepare()
        let (sound, badTotals) = incoming.checkedTotals(now), page = sound.cleaned(), (items, badRows, later) = page.items(now)
        // Told before the page goes in: stopped in between, it is only asked for once more.
        if !later.isEmpty { try await store.passedOver(later, from: mac, at: try await usageCursor(of: mac).cursor) }
        // Lines that cannot be read are asked for again next time, so what was right in the page is kept and nothing is passed over.
        let totals = page.totals ?? []
        let corrections = page.withdrawn ?? []
        let withdrawn = corrections.prefix(5000).compactMap { Int64($0) }
        let bad = badRows + badTotals + (corrections.count - withdrawn.count)
        if bad > 0 {
            var c = page.coverage; c.id = mac; c.state = .live; c.complete = false; c.from = nil; c.failed = min(c.failed ?? 0, Int.max - bad) + bad; let text = String(decoding: try Wire.encoder().encode(c), as: UTF8.self)
            try await store.add(items, from: mac, totals: totals) { db in try db.run("INSERT INTO usage_peer VALUES(?,'',0,?) ON CONFLICT(mac) DO UPDATE SET coverage=excluded.coverage", [.text(mac), .text(text)]) }
            throw Failure(.failed, "Some token counts from another Mac could not be read.", fix: "Check that both Macs have the same version. They are asked for again at the next count.")
        }
        // A full page with more to come waits for the others. A small one goes in at once, and so does one that says whose old requests are.
        if !withdrawn.isEmpty || page.t3 != nil, try await store.keepsPages(of: mac) { try await store.settle(from: mac, now: now) }
        if withdrawn.isEmpty, page.t3 == nil, page.more, page.moved == nil, items.count >= UsageStore.full { return try await store.keep(page, from: mac) }
        // Whose old requests are waits for the last page too, and only then goes in.
        let next = page.moved == nil ? nil : page.movedNext.flatMap { $0 >= 0 ? $0 : nil }
        let said = UsageMovePage(names: page.names.map { Clean.label($0, limit: 160) }, moved: next == nil ? "" : page.moved ?? "", keys: items.map(\.item.key))
        let wait: @Sendable (isolated Database) throws -> Void = { db in try UsageStore.wait(said, from: mac, db); if let next { try db.set("usage_moved.\(mac)", "\(page.book) \(next)") } }
        if try await store.keepsPages(of: mac) {
            // The requests first, all of them. Stopped before the accounts are in, they are asked for again.
            try await store.keep(page, from: mac); try await store.settle(from: mac, now: now)
            try await store.change(wait)
        } else {
            let place = try page.place(of: mac, now)
            try await store.add(items, from: mac, totals: totals, withdrawn: withdrawn) { db in
                try db.run("INSERT OR REPLACE INTO usage_peer VALUES(?,?,?,?)", place); try wait(db)
                if page.totals != nil, let next = page.totalsNext, next >= 0 { try db.set("usage_totals/\(mac)", "\(next) \(page.book)") }
            }
        }
        if !page.more { try await store.applyMoves(from: mac, now: now) }
    }
    public func settleUsage(from mac: String, now: Date) async throws { let counter = await usageCounter(); try await counter.prepare(); try await counter.store.settle(from: mac, now: now) }
}

private extension UsagePage {
    /// The same rule as for requests: one dated by a clock that was wrong is passed over, or that Mac would be asked for it, and for all that follows, for ever.
    /// While the two clocks are more than a day apart nobody knows which one is wrong, so it is asked for again.
    func checkedTotals(_ now: Date) -> (page: Self, bad: Int) {
        var page = self, bad = 0
        let tomorrow = now.timeIntervalSince1970 + 86400, apart = (coverage.to?.timeIntervalSince1970 ?? 0) >= tomorrow
        page.totals = totals?.compactMap { t in
            guard t.until.timeIntervalSince1970 < tomorrow else { if apart { bad += 1 }; return nil }
            guard let good = t.checked() else { bad += 1; return nil }; return good
        }
        return (page, bad)
    }
}
