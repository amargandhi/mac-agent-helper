import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// The figures against a count of its own on made-up chats, and the quick ways to an answer against the slow ones.
@Suite struct AccountsTruthTests {
    // MARK: What another Mac sends
    @Test(arguments: [false, true]) func anUnknownMacCanHaveAKnownAccount(_ kept: Bool) async throws {
        let m = try await UsageMac(), counter = await m.engine.usageCounter(), now = at("2026-12-01T00:00:00Z")
        try await counter.prepare()
        for (mac, account, expected) in [("mini", "claude/a", "claude/a"), ("pro", "claude/b", "")] {
            let page = UsagePage(book: "b", names: ["claude", "amber", "s", account], rows: "1 1777629600000 0 1 -1 2 2 3 0 0 5 0 0 0 5 0", next: 1, more: false, coverage: .init(id: mac, title: mac, complete: true, to: now))
            if kept { try await counter.store.keep(page, from: mac); try await counter.store.settle(from: mac, now: now) }
            else { try await m.engine.addUsage(page, from: mac, now: now) }
            #expect(try await m.context.db.run("SELECT text FROM usage_request JOIN usage_name ON id=account WHERE mac=0").compactMap { $0["text"]?.string } == [expected])
        }
    }
    @Test func aWrongClockOnAnotherMacDoesNotHoldUpItsTokens() async throws {
        let mini = try await UsageMac("mini"), pro = try await UsageMac("pro")
        try mini.write([reply("1", "2026-05-01T10:00:00.000Z")], "a.jsonl"); try await mini.count()
        try mini.write([reply("2", "2031-05-01T10:00:00.000Z", session: "s2"), reply("0", "1970-01-01T00:00:00.000Z", session: "s2")], "b.jsonl"); try await mini.count()
        try mini.write([reply("3", "2026-05-02T10:00:00.000Z", session: "s3")], "c.jsonl"); try await mini.count()
        try await mini.send(to: pro, limit: 1, now: Date())
        let r = try await pro.report(macs: ["mini": "Mini"])
        #expect(r.total.requests == 2 && r.coverage.macs.last?.complete == true && r.coverage.macs.last?.failed ?? 0 == 0)
        let first = try await pro.engine.usageCursor(of: "mini"), last = try await mini.context.db.run("SELECT max(rev) n FROM usage_copy").first?["n"]?.int
        #expect(first.cursor == last.map { Int($0) }, "it is never asked for the same again")
    }
    @Test func aWrongClockOnThisMacLosesNothingOfAnother() async throws {
        let m = try await UsageMac(), good = at("2026-05-01T10:00:00Z"), wrong = at("2026-01-01T00:00:00Z")
        let page = UsagePage(book: "b", names: ["claude", "amber", "s"], rows: "1 1777629600000 0 1 -1 2 2 -1 1 0 5 0 0 0 5 0", next: 7, more: false, coverage: .init(id: "x", title: "X", complete: true, to: good))
        await #expect(throws: Failure.self) { try await m.engine.addUsage(page, from: "x", now: wrong) }
        #expect(try await m.engine.usageCursor(of: "x").cursor == 0, "it is asked for again")
        try await m.engine.addUsage(page, from: "x", now: good); #expect(try await m.report(macs: ["x": "X"]).total.requests == 1); #expect(try await m.engine.usageCursor(of: "x").cursor == 7)
    }
    @Test func aToolThatOnlyANewerVersionKnowsIsPassedOverAndAskedForAfterTheUpdate() async throws {
        let m = try await UsageMac(), db = m.context.db; try await m.engine.usageCounter().prepare(); let now = at("2026-12-01T00:00:00Z")
        func row(_ i: Int, tool: Int = 0) -> String { "\(i) 1777629600000 \(tool) 1 -1 2 2 -1 1 0 5 0 0 0 5 0" }
        func page(_ rows: [String], _ next: Int, tool: String) -> UsagePage { UsagePage(book: "b", names: ["claude", "amber", "s", tool], rows: rows.joined(separator: "\n"), next: next, more: false, coverage: .init(id: "x", title: "X", complete: true, to: now)) }
        try await m.engine.addUsage(page([row(1)], 1, tool: "robin"), from: "x", now: now)
        try await m.engine.addUsage(page([row(2), row(3, tool: 3)], 3, tool: "robin"), from: "x", now: now)
        try await m.engine.addUsage(page([row(4)], 4, tool: "robin"), from: "x", now: now)
        #expect(try await m.engine.usageCursor(of: "x").cursor == 4)
        let r = try await m.report(macs: ["x": "X"]); #expect(r.total.requests == 3 && r.coverage.macs.last?.failed == 1, "what is missing is said")
        let peer = try #require(r.coverage.macs.last)
        #expect(!peer.covers(r.from) && !peer.covers(r.from, r.to, now: now))
        // The update: now the tool has a name this version knows.
        try await db.run("UPDATE kv SET v=replace(v,'robin','codex') WHERE k='usage_later.x'")
        let c = try await m.engine.usageCursor(of: "x"); #expect(c.cursor == 1 && c.book == "b")
        try await m.engine.addUsage(page([row(2), row(3, tool: 3), row(4)], 4, tool: "codex"), from: "x", now: now)
        let s = try await m.report(macs: ["x": "X"]); #expect(s.total.requests == 4 && s.coverage.macs.last?.failed ?? 0 == 0); #expect(try await m.engine.usageCursor(of: "x").cursor == 4)
    }

    @Test func aChatNameThatIsNotAllowedHereKeepsItsTokens() async throws {
        let m = try await UsageMac(), now = at("2026-12-01T00:00:00Z"), name = "-----BEGIN PRIVATE " + "KEY-----"; try #require(Clean.label(name, limit: 160) == nil)
        try await m.engine.addUsage(UsagePage(book: "b", names: ["claude", "amber", name], rows: "1 1777629600000 0 1 -1 2 2 -1 1 0 5 0 0 0 5 0", next: 7, more: false, coverage: .init(id: "x", title: "X", complete: true, to: now)), from: "x", now: now)
        let r = try await m.report(macs: ["x": "X"]); #expect(r.total.requests == 1 && r.total.chats == 1); #expect(try await m.engine.usageCursor(of: "x").cursor == 7)
        #expect(try await m.context.db.run("SELECT 1 x FROM usage_name WHERE text LIKE '%PRIVATE%'").isEmpty)
    }

    // MARK: The answer itself
    @Test func whatHadNoPriceBeforeIsNotSaidOfNow() async throws {
        let m = try await UsageMac(), prices = FakePrices(models: ["amber": [(from: at("2026-01-01T00:00:00Z"), rates: [1, 1, 1, 1, 1])]], step: nil)
        try m.write([reply("0", "2026-04-20T10:00:00.000Z"), reply("1", "2026-05-03T10:00:00.000Z", model: "cobalt"), reply("2", "2026-05-10T10:00:00.000Z")]); try await m.count()
        let r = try await m.report(UsageQuery(.custom, from: at("2026-05-08T00:00:00Z"), to: at("2026-05-15T00:00:00Z"), zone: "UTC"), prices: prices, now: at("2026-05-15T00:00:00Z"))
        #expect(r.previous?.figures.cost.unpriced == 15, "the time before does have it"); #expect(r.unpricedModels == [] && r.unpricedUse ?? [] == [] && r.total.cost.unpriced == 0)
    }
    @Test func aTimeThatIsNotAddedUpIsNotComparedWith() async throws {
        let m = try await UsageMac(), now = at("2026-05-15T00:00:00Z"), q = UsageQuery(.custom, from: at("2026-05-08T00:00:00Z"), to: now, zone: "UTC")
        try m.write([reply("0", "2026-04-20T10:00:00.000Z"), reply("1", "2026-05-03T10:00:00.000Z"), reply("2", "2026-05-10T10:00:00.000Z")]); try await m.count()
        let store = await m.engine.usageCounter().store; try await store.sumHours(me: m.id); #expect(try await m.report(q, now: now).previous?.figures.requests == 1)
        try await m.context.db.run("WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM c WHERE n<\(UsageStore.mostRead + 1)) INSERT INTO usage_request(key,at,provider,model,project,chat,run,account,mac,fast,band,new_input,cache_read,write_5m,write_1h,output,thinking) SELECT n,?,provider,model,project,chat,run,account,mac,0,0,1,0,0,0,1,0 FROM c,(SELECT * FROM usage_request LIMIT 1)", [.real(at("2026-05-04T10:30:00Z").timeIntervalSince1970)])
        let r = try await store.report(q, me: m.id, prices: nil, now: now) { _ in UsageCoverage([.init(id: m.id, title: "Pro", complete: true, from: at("2026-04-01T00:00:00Z"), to: now)]) }
        #expect(r.adding == 1 && r.previous == nil)
    }
    @Test func aLateRequestChangesTheFirstGapOfTheNextHour() async throws {
        let m = try await UsageMac(), store = await m.engine.usageCounter().store
        try m.write([reply("1", "2026-05-01T11:02:00.000Z")]); try await m.count(); try await store.sumHours(me: m.id)
        #expect(try await store.db.run("SELECT secs FROM usage_work").first?["secs"]?.double == 0)
        try m.append(reply("2", "2026-05-01T10:55:00.000Z") + "\n"); try await m.count(); try await store.sumHours(me: m.id)
        #expect(try await store.db.run("SELECT 1 FROM usage_dirty").isEmpty)
        #expect(try await store.db.run("SELECT sum(secs) seconds FROM usage_work").first?["seconds"]?.double == 420)
    }
    @Test func twoAtTheSameMomentAreOneStretchOfWork() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00.000Z"), reply("2", "2026-05-01T10:05:00.000Z"), reply("3", "2026-05-01T10:05:00.000Z")]); try await m.count()
        var q = UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), to: at("2026-05-02T00:00:00Z"), zone: "UTC"); q.by = .chat; let store = await m.engine.usageCounter().store
        for change in ["DELETE FROM usage_dirty", "INSERT INTO usage_dirty SELECT DISTINCT hour FROM usage_work"] {
            if change.hasPrefix("DELETE") { try await store.sumHours(me: m.id) }; try await m.context.db.run(change)
            #expect(try await store.report(q, me: m.id, prices: nil, now: at("2026-06-01T00:00:00Z")) { _ in UsageCoverage([]) }.rows.first?.figures.seconds == 300, "\(change)")
        }
    }

    // MARK: Two Macs, sub-agents, chats that were resumed and copied, replies written over several lines
    private struct Random: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s } }
    private struct Made { var at: Double, tokens: UsageTokens, chat: String, mac: String, fast: Bool }
    /// Writes the chats and says what is in them. The sum is made here, line by line, with nothing of the counter.
    private func make(_ macs: [UsageMac], seed: UInt64) throws -> [Made] {
        var g = Random(s: seed), all: [Made] = []
        for c in 0..<48 {
            let m = macs[c % 2], other = macs[1 - c % 2], home = c % 3 != 0, chat = "chat-\(c)", cwd = home ? "/Users/made-up-\(m.id)/Park\(c % 4)" : "/work/Brook"
            var lines: [String] = [], inside: [String] = [], t = at("2026-05-01T00:00:00Z").timeIntervalSince1970 + Double.random(in: 0..<500_000, using: &g)
            for i in 0..<Int.random(in: 1...14, using: &g) {
                t += Double(Int.random(in: 1...4000, using: &g)); let agent = i % 4 == 3, fast = c % 5 == 0, id = "\(c)-\(i)", w1 = Int.random(in: 0...50, using: &g)
                let k = UsageTokens(newInput: .random(in: 0...90, using: &g), cacheRead: .random(in: 0...300_000, using: &g), cacheWrite5m: .random(in: 0...900, using: &g), cacheWrite1h: w1, output: .random(in: 1...800, using: &g), thinking: 1)
                func line(_ out: Int, _ late: Double) -> String { reply(id, Date(timeIntervalSince1970: t + late).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)), new: k.newInput, read: k.cacheRead, w5: k.cacheWrite5m, w1: k.cacheWrite1h, out: out, think: 1, session: chat, agent: agent ? "agent-\(c)" : nil, cwd: cwd, more: fast ? #","speed":"fast""# : "") }
                let said = [line(1, 0), line(k.output, 1.5), line(k.output, 2)]; if agent { inside += said } else { lines += said }
                all.append(Made(at: t, tokens: k, chat: chat, mac: home || agent ? m.id : "", fast: fast))
            }
            if !lines.isEmpty { try m.write(lines, "p/\(chat).jsonl") }; if !inside.isEmpty { try m.write(inside, "p/\(chat)/subagents/agent-\(c).jsonl") }
            if c % 6 == 0 { try m.write(lines + [reply("r\(c)", "2026-05-09T10:00:00.000Z", session: "resumed-\(c)", cwd: cwd)], "p/resumed-\(c).jsonl"); all.append(Made(at: at("2026-05-09T10:00:00Z").timeIntervalSince1970, tokens: .init(newInput: 10, output: 5), chat: "resumed-\(c)", mac: m.id, fast: false)) }
            // A chat with nobody's home in its folder is only this Mac's as long as no other has it. Its sub-agents were not copied.
            if c % 4 == 0 { try other.write(lines, "copied/\(chat).jsonl") } else if !home { for i in all.indices where all[i].chat == chat { all[i].mac = m.id } }
        }
        return all
    }
    @Test(arguments: [7, 1234, 99991] as [UInt64]) func everyFigureIsWhatWasWritten(_ seed: UInt64) async throws {
        let pro = try await UsageMac("pro"), mini = try await UsageMac("mini"), made = try make([pro, mini], seed: seed), now = at("2026-12-01T00:00:00Z")
        try await pro.count(); try await mini.count()
        for _ in 0..<2 { try await mini.send(to: pro, limit: 50, now: now); try await pro.send(to: mini, limit: 1000, now: now) }
        try await pro.engine.usageCounter().store.sumHours(me: "pro"); while await pro.engine.joinRuns(nil, deadline: 60) {}
        try await pro.context.db.run("UPDATE run_fact SET app=(SELECT min(id) FROM usage_name WHERE text IN ('pro','mini','claude') AND id<>0)+run%2")
        // Some lines have come since: their hours are not added up and their runs are not joined.
        let new = Made(at: at("2026-05-03T11:20:00Z").timeIntervalSince1970, tokens: .init(newInput: 10, output: 5), chat: "chat-2", mac: "pro", fast: false)
        try pro.append(reply("late", "2026-05-03T11:20:00.000Z", session: "chat-2", cwd: "/Users/made-up-pro/Park2") + "\n", "p/chat-2.jsonl")
        let path = pro.chats.appending(path: "p/chat-2.jsonl").path, counter = await pro.engine.usageCounter(), store = await counter.store
        try await store.db.run("DELETE FROM usage_dirty")
        try await counter.changed([try #require(UsageFiles.one(path, await pro.engine.countedRoots()))])
        // As in the minute in which new lines wait to be added up.
        try await store.db.run("INSERT INTO usage_dirty SELECT CAST(at/3600 AS INTEGER)*3600 FROM usage_request WHERE key=(SELECT max(key) FROM usage_request) OR run=(SELECT id FROM usage_name WHERE text='chat-2') ON CONFLICT DO NOTHING")
        #expect(try await !store.db.run("SELECT 1 x FROM run_dirty").isEmpty); let all = made + [new]
        for (from, to) in [("2026-05-01T00:00:00Z", "2026-06-01T00:00:00Z"), ("2026-05-02T09:17:30Z", "2026-05-04T16:41:00Z"), ("2026-05-03T11:05:00Z", "2026-05-03T11:45:00Z")] {
            let a = at(from), b = at(to), mine = all.filter { $0.at >= a.timeIntervalSince1970 && $0.at < b.timeIntervalSince1970 }
            var q = UsageQuery(.custom, from: a, to: b, compare: false, zone: "UTC")
            let r = try await pro.report(q, now: now), sum = mine.reduce(into: UsageTokens()) { $0 += $1.tokens }
            #expect(r.total.tokens == sum && r.total.requests == mine.count && r.total.chats == Set(mine.map(\.chat)).count, "\(from)")
            for (by, key) in [(UsageGroup.mac, \Made.mac), (.chat, \.chat)] {
                q.by = by; let rows = try await pro.report(q, now: now).rows, want = Dictionary(grouping: mine, by: { $0[keyPath: key] })
                #expect(Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.figures.tokens) }) == want.mapValues { $0.reduce(into: UsageTokens()) { $0 += $1.tokens } }, "\(by) \(from)")
            }
            for m in ["pro", "mini", ""] { q.by = nil; q.mac = m; let part = mine.filter { $0.mac == m }; let x = try await pro.report(q, now: now); #expect(x.total.requests == part.count && x.total.chats == Set(part.map(\.chat)).count, "\(m) \(from)") }
        }
        // The quick ways and the slow ones say the same.
        func answers(_ from: Date) async throws -> [String] {
            var out: [String] = []
            for (by, mac) in [(UsageGroup?.none, String?.none), (.app, nil), (.app, "pro"), (.project, nil), (.model, "mini")] {
                var q = UsageQuery(.custom, from: from, by: by, mac: mac, zone: "UTC"); q.compare = false
                let r = try await store.report(q, me: "pro", prices: nil, now: now) { _ in UsageCoverage([]) }
                out.append("\(r.total) " + r.rows.map { "\($0.id) \($0.figures.tokens) \($0.figures.requests)" }.sorted().joined(separator: "\n"))
            }
            let p = try await pro.engine.runPage(from: from, after: nil, limit: 20); out.append("\(p.total) \(p.inputTokens) \(p.outputTokens) \(p.copied ?? -1) \(p.next ?? "-") " + p.runs.map { "\($0.id) \($0.inputTokens) \($0.outputTokens) \($0.counted ?? true)" }.joined(separator: "\n"))
            return out
        }
        _ = await pro.engine.index(deadline: 30)
        for from in [at("2026-05-01T00:00:00Z"), at("2026-05-02T09:17:30Z"), at("2026-05-08T00:00:00Z")] {
            let quick = try await answers(from), work = try await store.db.get("usage_work")
            try await store.db.set("records.separate", "1"); try await store.db.set("usage_work", "0"); let slow = try await answers(from)
            try await store.db.run("DELETE FROM kv WHERE k='records.separate'"); try await store.db.set("usage_work", work ?? "done")
            for (a, b) in zip(quick, slow) { #expect(a == b) }
        }
    }
}
