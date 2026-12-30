import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct ToolTotalsTests {
    private let first = "2026-05-01T10:00:00Z", later = "2026-05-01T11:00:00Z"
    private func cost(_ output: Int = 5, input: Int = 10, chat: String = "s1", start: String = "2026-05-01T09:00:00Z", more: String = "", models: String = "") -> String {
        #"{"type":"cost-state","sessionId":"\#(chat)","startTime":\#(Int(at(start).timeIntervalSince1970 * 1000)),"modelUsage":{"amber":{"inputTokens":\#(input),"outputTokens":\#(output),"costUSD":1.25\#(more)}\#(models)}}"#
    }
    private func beforeTotals(_ m: UsageMac) async throws {
        try await m.context.db.transaction { db in
            try db.run("DROP TABLE usage_total")
            try db.run("DELETE FROM kv WHERE k IN ('usage_ends_pass','usage_total_rev')")
            try db.run("""
                UPDATE usage_file SET mark=CAST(json_remove(CAST(mark AS TEXT),'$.state.latest','$.state.totalsFromStart') AS BLOB)
                """)
        }
    }

    @Test func finishedAccountsGetBothEndsAcrossARestart() async throws {
        let m = try await UsageMac(), db = m.context.db, roots = await m.engine.countedRoots()
        let padding = String(repeating: " ", count: 600_000)
        for i in 1...2 {
            let chat = "s\(i)"
            let message = reply(chat, first, session: chat)
            let lines = i == 1 ? [reply("early", first), padding, message] : [message, padding]
            try m.write(lines + [cost(8, chat: chat)], "\(chat).jsonl")
        }
        try m.write([reply("sub", first, agent: "helper")], "s1/subagents/agent-helper.jsonl")
        try m.write([meta("c1", first)], "codex.jsonl")
        try await m.count()
        let before = try await m.report()
        try await beforeTotals(m)
        #expect(try await db.get("usage_owners") == "3")
        #expect(try await db.run("SELECT 1 FROM past_end").isEmpty)
        let c = UsageCounter(db: db, me: m.id, title: m.id, home: m.home)
        _ = try await c.count(roots, until: .infinity, rest: 0, past: false)
        #expect(await c.bytesRead == 0)
        #expect(try await db.run("SELECT 1 FROM usage_total").isEmpty)
        try await db.set(HistoryStore.readOnce, "1")
        #expect(await m.engine.backlog()?.isLeft == true)
        #expect(try await c.count(roots, until: .infinity, rest: 0, atMost: 1))
        #expect(await c.bytesRead == Int64(512 << 10))
        #expect(try await db.run("SELECT 1 FROM usage_total WHERE rev=1").count == 1)
        #expect(try await db.run("SELECT 1 FROM past_end").count == 1)
        #expect(try await db.get("usage_past") == nil)
        let next = UsageCounter(db: db, me: m.id, title: m.id, home: m.home)
        _ = try await next.count(roots, until: .infinity, rest: 0)
        #expect(await next.bytesRead == Int64(512 << 10))
        #expect(try await db.run("SELECT 1 FROM past_end UNION ALL SELECT 1 FROM run_again").isEmpty)
        #expect(try await db.get("usage_total_rev") == "2")
        let after = try await m.report()
        #expect(after.total == before.total && after.bars == before.bars)
        #expect(after.outside == before.outside && after.outside?.chats == 2)
        try await db.run("DELETE FROM usage_total WHERE rev=1")
        let last = UsageCounter(db: db, me: m.id, title: m.id, home: m.home)
        _ = try await last.count(roots, until: .infinity, rest: 0)
        #expect(await last.bytesRead == 0)
    }

    @Test(arguments: ["first", "half", "done"])
    func oneVisitToOldFiles(pass: String) async throws {
        let m = try await UsageMac(), db = m.context.db, roots = await m.engine.countedRoots()
        let owner = #"{"type":"session-owner","sessionId":"s1","accountUuid":"11111111-aaaa-4aaa-8aaa-111111111111","organizationUuid":"22222222-bbbb-4bbb-8bbb-222222222222"}"#
        let context = #"{"type":"attachment","sessionId":"s1","attachment":{"type":"session_context","context":{"userEmail":"test@example.com"}}}"#
        let cloud = #"{"type":"api-request-route","provider":"bedrock","sessionId":"s1"}"#
        let pad = String(repeating: " ", count: 700_000)
        func line(_ id: String, _ time: String, _ effort: String, agent: String? = nil) -> String {
            reply(id, time, agent: agent, more: #","speed":"steady","service_tier":"scale_2""#).from("cli")
                .replacingOccurrences(of: #""requestId""#, with: #""requestedModel":"amber-2","effort":"\#(effort)","promptCacheRequested":"1h","requestId""#)
                .replacingOccurrences(of: #""message":{"#, with: #""message":{"diagnostics":{"cache_miss_reason":{"type":"system_changed"}},"#)
        }
        let middle = "2026-05-01T10:30:00Z", sub = line("sub", first, "medium", agent: "helper")
        let api = #"{"type":"api-request","sessionId":"s1","timestamp":"2026-05-01T11:00:00Z"}"#
        try m.write([owner, context, cloud, line("a", first, "low"), pad, line("b", middle, "high"), pad, api, line("c", later, "max"), cost(30)], "s1.jsonl")
        try m.write([sub], "s1/subagents/agent-helper.jsonl")
        func codex(_ id: String) -> [String] {
            let header = meta(id, first).replacingOccurrences(of: #""cwd":"#, with: #""creator_account_id":"11111111-aaaa-4aaa-8aaa-111111111111","account_scoped":true,"originator":"cli","cli_version":"0.9","model_provider":"openai","cwd":"#)
            let settings = #"{"type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"service_tier":"priority"}}}"#
            return [header, settings, #"{"type":"turn_context","payload":{"model":"mint","effort":"high"}}"#,
                    record(id, first, [10,0,0,5,0], thread: id, session: id), pad, turn(later, model: "other"),
                    record(id + "2", later, [20,0,0,5,0], thread: id, session: id)]
        }
        try m.write(codex("c1"), "plain.jsonl")
        let packed = TranscriptReader.decoder
        if let packed {
            let path = m.chats.appending(path: "packed.jsonl.zst").path
            try #require(await Shell.run(packed, ["-q", "-o", path], input: codex("c2").joined(separator: "\n") + "\n").ok)
        }
        try await m.count()
        let before = try await m.report()
        func accounts() async throws -> [Int64] {
            try await db.run("SELECT account FROM usage_request ORDER BY key").compactMap { $0["account"]?.int }
        }
        let known = try await accounts()
        #expect(known.contains { $0 != 0 })
        try await beforeTotals(m)
        for table in ["run_route", "run_route_local", "usage_miss"] { try await db.run("DELETE FROM \(table)") }
        try await db.run("""
            UPDATE usage_file SET mark=CAST(json_remove(CAST(mark AS TEXT),'$.state.routes','$.state.route',
              '$.state.plan','$.state.tier','$.state.turnEffort') AS BLOB)
            """)
        #expect(try await db.get("usage_owners") == "3")
        #expect(try await db.run("SELECT path FROM past_end").isEmpty)
        if pass == "first" {
            try await db.run("DELETE FROM kv WHERE k='usage_owners'")
            try await db.run("DELETE FROM usage_told")
            try await db.run("DELETE FROM usage_link")
            try await db.run("UPDATE usage_file SET mark=CAST(json_remove(CAST(mark AS TEXT),'$.state.ownersFromStart','$.state.who','$.state.org') AS BLOB)")
        } else {
            try await db.set("usage_total_pass", pass == "half" ? "100" : "done")
            try await db.run("UPDATE usage_file SET mark=CAST(json_set(CAST(mark AS TEXT),'$.state.who','known','$.state.lastTime',123) AS BLOB)")
            try await db.run("CREATE TRIGGER no_links BEFORE INSERT ON usage_link BEGIN SELECT RAISE(ABORT,'usage_link'); END")
            if pass == "half" {
                try await db.run("INSERT INTO past_end SELECT path,modified FROM usage_file WHERE path LIKE '%/s1.jsonl'")
                try await db.run("INSERT INTO past_total SELECT path FROM past_end")
            }
        }

        func counter() -> UsageCounter { UsageCounter(db: db, me: m.id, title: m.id, home: m.home) }
        let start = counter(), restart = counter()
        _ = try await start.count(roots, until: .infinity, rest: 0, past: false)
        #expect(await start.bytesRead == 0)
        #expect(try await start.count(roots, until: .infinity, rest: 0, atMost: 1))
        _ = try await restart.count(roots, until: .infinity, rest: 0)
        let read = await start.bytesRead + restart.bytesRead
        let codexCount = packed == nil ? 1 : 2
        let expected = (512 + 256 * codexCount + (pass == "first" ? 64 : 0)) << 10
        #expect(read == Int64(expected + sub.utf8.count + 1))
        #expect(try await db.run("SELECT 1 FROM past_end UNION ALL SELECT 1 FROM past_total UNION ALL SELECT 1 FROM run_again").isEmpty)
        #expect(try await db.run("SELECT 1 FROM usage_total WHERE output=30").count == 1)
        #expect(try await db.run("SELECT 1 FROM usage_told").count == 1 + codexCount)
        #expect(try await accounts() == known)
        if pass != "first" {
            #expect(try await db.run("SELECT 1 FROM usage_file WHERE json_extract(CAST(mark AS TEXT),'$.state.who')='known' AND json_extract(CAST(mark AS TEXT),'$.state.lastTime')=123").count == 2 + codexCount)
            try await db.run("DROP TRIGGER no_links")
        }
        let after = try await m.report()
        #expect(after.total == before.total && after.bars == before.bars)
        let misses = try await db.run("SELECT key FROM usage_miss WHERE reason='system_changed'").compactMap { $0["key"]?.int }
        #expect(Set(misses) == Set(["a","c","sub"].map { UsageItem.key("claude|m\($0)|r\($0)") }))
        let store = UsageStore(db: db)
        func spans(_ name: String) async throws -> [RunRoute] {
            try await store.change { db in try store.routes(store.words.id(name, db), db) }
        }
        let main = try await spans("s1")
        #expect(main.map(\.effort) == ["low", "max"])
        #expect(main.allSatisfy { $0.ends == true && $0.route == "cloud" && $0.app == "Claude Code" && $0.engineVersion == "2.0.1" })
        #expect(main.allSatisfy { $0.asked == "amber-2" && $0.speed == "steady" && $0.tier == "scale_2" && $0.cacheAsked == "1h" })
        #expect(try await spans("helper").map(\.effort) == ["medium"])
        for id in ["c1","c2"].prefix(codexCount) {
            let routes = try await spans(id)
            #expect(routes.count == 1 && routes.first?.ends == true && routes.first?.asked == "mint")
            #expect(routes.first?.tier == "priority" && routes.first?.effort == "high")
        }
        let third = counter()
        _ = try await third.count(roots, until: .infinity, rest: 0)
        #expect(await third.bytesRead == 0)
        let facts = try await m.facts { $0.uses = true }
        let uses = try #require(facts.runs.first { $0.run == "s1" }?.uses)
        #expect(uses.map(\.effort) == ["low", nil, "max"])
        let gap = try #require(uses.first { $0.effort == nil })
        #expect(gap.requests == 1 && gap.speed == nil && gap.tier == nil && gap.cacheMisses == nil)
        let next = "2026-05-01T12:00:00Z"
        try m.append(line("d", next, "max") + "\n", "s1.jsonl")
        try m.append(record("next", next, [10,0,0,5,0]) + "\n", "plain.jsonl")
        _ = try await third.count(roots, until: .infinity, rest: 0, past: false)
        let resumed = try await spans("s1"), plain = try await spans("c1")
        #expect(resumed.map(\.ends) == [true, true, nil] && resumed.last?.route == "cloud")
        #expect(plain.map(\.ends) == [true, nil] && plain.last?.asked == "other" && plain.last?.tier == "priority")
        try await db.run("INSERT INTO run_again SELECT path,modified FROM usage_file WHERE path LIKE '%/s1.jsonl'")
        _ = try await third.count(roots, until: .infinity, rest: 0)
        let whole = try await spans("s1")
        #expect(whole.map(\.effort) == ["low","high","max"] && whole.allSatisfy { $0.ends == nil })
        #expect(try await db.run("SELECT 1 FROM usage_miss").count == 5)
    }

    @Test func whatStartAndEndAgreeOnHoldsBetweenThem() async throws {
        let m = try await UsageMac(), db = m.context.db, pad = String(repeating: " ", count: 300_000)
        func line(_ id: String, _ time: String, _ effort: String) -> String { reply(id, time).replacingOccurrences(of: #""parentUuid":null"#, with: "\"parentUuid\":null,\"effort\":\"\(effort)\"") }
        try m.write([line("a", first, "high"), pad, line("b", "2026-05-01T10:30:00Z", "high"), pad, line("c", later, "high")], "s1.jsonl")
        try await m.count(); let before = try await m.report()
        try await db.run("DELETE FROM run_route"); try await db.run("DELETE FROM run_route_local"); try await db.run("DELETE FROM kv WHERE k='usage_ends_pass'")
        try await db.run("UPDATE usage_file SET mark=CAST(json_remove(CAST(mark AS TEXT),'$.state.routes') AS BLOB)")
        _ = try await m.count()
        func uses() async throws -> [RunUse] { try await m.facts { $0.uses = true }.runs.first { $0.run == "s1" }?.uses ?? [] }
        var u = try await uses()
        #expect(u.count == 1 && u.first?.requests == 3 && u.first?.effort == "high")
        #expect(u.first?.effortHow == "ends" && u.first?.cacheMisses == nil)
        try m.append(line("d", "2026-05-01T12:00:00Z", "low") + "\n", "s1.jsonl"); _ = try await m.count(); u = try await uses()
        #expect(u.map(\.requests) == [3, 1]); #expect(u.last?.effort == "low" && u.last?.effortHow == "said")
        let after = try await m.report(); #expect(after.total.requests == before.total.requests + 1)
    }

    @Test func queuedAccountReadAlsoSavesTotals() async throws {
        let m = try await UsageMac(), db = m.context.db
        try m.write([reply("a", first), cost(8)])
        try await m.count()
        try await beforeTotals(m)
        try await db.run("DELETE FROM kv WHERE k='usage_owners'")
        try await db.run("UPDATE usage_file SET mark=CAST(json_remove(CAST(mark AS TEXT),'$.state.ownersFromStart') AS BLOB)")
        let size = try await db.run("SELECT size FROM usage_file").first?["size"]?.int
        let c = UsageCounter(db: db, me: m.id, title: m.id, home: m.home)
        _ = try await c.count(m.engine.countedRoots(), until: .infinity, rest: 0)
        #expect(await c.bytesRead == size)
        #expect(try await db.run("SELECT 1 FROM usage_total WHERE output=8 AND rev=1").count == 1)
        #expect(try await db.run("SELECT 1 FROM past_end UNION ALL SELECT 1 FROM past_total").isEmpty)
        #expect(try await db.run("SELECT 1 FROM usage_file WHERE json_extract(CAST(mark AS TEXT),'$.state.ownersFromStart')=1").count == 1)
    }

    @Test func alreadySavedAndMissingExits() async throws {
        let m = try await UsageMac(), db = m.context.db
        try m.write([reply("a", first), cost()], "different-name.jsonl")
        try m.write([reply("b", later, session: "s2")], "other.jsonl")
        try await m.count()
        try await db.run("DELETE FROM kv WHERE k='usage_ends_pass'")
        try await db.run("CREATE TRIGGER unchanged BEFORE UPDATE OF mark ON usage_file BEGIN SELECT RAISE(ABORT,'mark'); END")
        let c = UsageCounter(db: db, me: m.id, title: m.id, home: m.home)
        let size = try await db.run("SELECT size FROM usage_file WHERE path LIKE '%/other.jsonl'").first?["size"]?.int
        for _ in 0..<2 { _ = try await c.count(m.engine.countedRoots(), until: .infinity, rest: 0) }
        #expect(await c.bytesRead == size)
        #expect(try await db.get("usage_total_rev") == "1")
    }

    @Test func copiedRequestsReturnToTheirChatOnReread() async throws {
        let m = try await UsageMac(), db = m.context.db, roots = await m.engine.countedRoots()
        let copy = reply("old", first, session: "child").replacingOccurrences(of: #""parentUuid":null"#, with: #""forkedFrom":{"sessionId":"parent"}"#)
        try m.write([copy, reply("own", later, session: "child"), cost(9, chat: "child")], "child.jsonl")
        try await m.count()
        try await beforeTotals(m)
        try await db.run("UPDATE usage_file SET mark=CAST(json_set(CAST(mark AS TEXT),'$.state.who','known') AS BLOB)")
        try await db.run("UPDATE usage_request SET chat=(SELECT id FROM usage_name WHERE text='child'),run=(SELECT id FROM usage_name WHERE text='child')")
        let c = UsageCounter(db: db, me: m.id, title: m.id, home: m.home)
        try await c.prepare()
        let f = try #require(UsageFiles.list(roots[0]).files.first?.file)
        let ends = try PastEnds(f, codex: false, skipOwners: true, places: UsagePlaces(home: m.home), until: .infinity)
        #expect(ends.wantsWhole)
        let store = UsageStore(db: db)
        _ = try await store.queueEnds()
        try await store.saveEnds([ends], gone: [], me: m.id)
        #expect(try await db.run("SELECT 1 FROM run_again").count == 1)
        #expect(try await db.run("SELECT 1 FROM usage_total WHERE output=9 AND rev=1").count == 1)
        try await db.run("DELETE FROM usage_total")
        let restarted = UsageCounter(db: db, me: m.id, title: m.id, home: m.home)
        _ = try await restarted.count(roots, until: .infinity, rest: 0)
        #expect(try await db.run("SELECT 1 FROM run_again").isEmpty)
        #expect(try await db.run("SELECT 1 FROM past_total").isEmpty)
        #expect(try await db.run("SELECT 1 FROM usage_file WHERE json_extract(CAST(mark AS TEXT),'$.state.who')='known'").count == 1)
        let chats = try await db.run("""
            SELECT n.text chat FROM usage_request r JOIN usage_name n ON n.id=r.chat WHERE r.chat=r.run ORDER BY r.at
            """).compactMap { $0["chat"]?.string }
        #expect(chats == ["parent", "child"])
        let report = try await m.report()
        #expect(report.total.requests == 2 && report.total.tokens.output == 14)
        #expect(report.outside?.figures.tokens.output == 4)
    }

    @Test func copiedReplyWithoutIDsUsesTheFormerChatKey() throws {
        let line = reply("old", first, session: "child")
            .replacingOccurrences(of: #""id":"mold","#, with: "")
            .replacingOccurrences(of: #""requestId":"rold","#, with: "")
        func parse(_ text: String) -> UsageParser {
            var p = UsageParser(state: .init(), path: "child.jsonl", places: .init(home: "/made-up"))
            Array(text.utf8).withUnsafeBufferPointer { p.line(.init(p: $0.baseAddress!, end: $0.count)) }
            return p
        }
        let key = try #require(parse(line).items.keys.first)
        var parser = parse(line.replacingOccurrences(of: #""parentUuid":null"#, with: #""forkedFrom":{"sessionId":"parent"}"#))
        var found = UsageStore.Reread()
        found.take(&parser)
        #expect(found.copies[key]?.from == "child" && found.copies[key]?.to == "parent")
    }

    @Test func exitAliasesAreCombinedBeforeSubtractingRequests() async throws {
        let m = try await UsageMac(), base = "claude-fable-5-2"
        let exit = cost(3, input: 6, models: #","claude-fable-5-2-fast":{"inputTokens":4,"outputTokens":2,"costUSD":0.5}"#).replacingOccurrences(of: "amber", with: base)
        try m.write([reply("1", first, model: base + "-fast"), exit]); try await m.count()
        for spelling in [base, base + "-fast", base.uppercased() + "[1M]"] {
            let r = try await m.report(.init(.custom, from: at(first) - 7200, to: at(later), by: .model, model: spelling))
            let outside = try #require(r.outside)
            #expect(r.total.tokens.total == 15 && outside.total.total == 15 && outside.figures.tokens.total == 0)
            #expect(outside.models.map(\.id) == [base] && outside.chats == 1 && outside.toolUSD == 1.75)
        }
    }

    @Test func missingAndPresent() async throws {
        let m = try await UsageMac(), q = UsageQuery(.custom, from: at(first).addingTimeInterval(-7200), to: at(later), by: .model)
        let prices = FakePrices(models: ["amber": [(at(first), [1, 1, 1, 1, 1])]], step: nil)
        try m.write([reply("1", first)]); try await m.count()
        let before = try await m.report(q, prices: prices); #expect(before.outside == nil)
        try m.append(cost(12, input: 30, more: #","thinkingTokens":3,"webSearchRequests":2"#) + "\n")
        try await m.count(); let after = try await m.report(q, prices: prices), o = try #require(after.outside)
        #expect(after.total.tokens == o.total && after.total.requests == before.total.requests)
        #expect(before.outsideIncluded == nil && after.outsideIncluded == true)
        #expect(after.total.seconds == nil, "An exit summary supplies no working time")
        #expect(after.rows.first?.figures.tokens == o.total)
        #expect(after.bars.reduce(0) { $0 + $1.figures.tokens.total } == o.total.total)
        #expect(before.previous == after.previous)
        #expect(o.chats == 1); #expect(o.searches == 2); #expect(o.figures.requests == 0); #expect(o.toolUSD == 1.25)
        #expect(o.total == UsageTokens(newInput: 30, output: 12, thinking: 3))
        #expect(o.figures.tokens == UsageTokens(newInput: 20, output: 7, thinking: 3))
        #expect(o.figures.cost.priced == 27)
        #expect(o.models.first?.figures == o.figures); #expect(o.apps.first?.figures == o.figures)
        try m.write([reply("2", "2026-05-01T10:01:59Z", new: 20, out: 7, think: 3, agent: "a")], "s1/subagents/agent-a.jsonl")
        try await m.count(); #expect(try await m.report(q).outside?.figures.tokens == UsageTokens())
        var filter = q; filter.account = "one"; #expect(try await m.report(filter).outside == nil)
        filter = q; filter.provider = .codex; #expect(try await m.report(filter).outside == nil)
    }
    @Test func twoChatsWithOneExitPerChat() async throws {
        let m = try await UsageMac()
        try m.write([reply("a", first), reply("b", later, model: "opal"),
                     cost(8, input: 20, models: #","opal":{"inputTokens":13,"outputTokens":7}"#)], "s1.jsonl")
        try m.write([reply("c", later, session: "s2"), cost(9, input: 14, chat: "s2")], "s2.jsonl")
        try await m.count()
        let r = try await m.report(), o = try #require(r.outside)
        #expect(o.chats == 2 && o.figures.requests == 0)
        #expect(o.figures.tokens == UsageTokens(newInput: 17, output: 9))
        #expect(o.models.map(\.id) == ["amber", "opal"])
        #expect(o.models.map(\.figures.tokens) == [UsageTokens(newInput: 14, output: 7), UsageTokens(newInput: 3, output: 2)])
        #expect(r.total.requests == 3 && r.total.tokens == UsageTokens(newInput: 47, output: 24))
    }
    @Test func subagentOneMinuteAfterMainIsHeld() async throws {
        let m = try await UsageMac()
        try m.write([reply("1", first), cost(10, input: 20)])
        try m.write([reply("2", "2026-05-01T10:01:00Z", agent: "a")], "s1/subagents/agent-a.jsonl")
        try await m.count()
        let r = try await m.report()
        #expect(r.total.requests == 2 && r.outside?.figures.tokens == UsageTokens())
    }
    @Test func outsideUsesCleanHoursOnlyForWholeChats() async throws {
        let m = try await UsageMac(), db = m.context.db
        try m.write([reply("1", first), cost(8)], "s1.jsonl")
        try await m.count()
        try #require(try await db.get("usage_work") == "done")
        try #require(try await db.run("SELECT hour FROM usage_dirty").isEmpty)
        let report = try await m.report(), outside = try #require(report.outside)
        #expect(outside.figures.tokens.output == 3)
        try await db.run("UPDATE usage_work SET output=output+1")
        #expect(try await m.report().outside?.figures.tokens.output == outside.figures.tokens.output - 1)
        try await db.run("INSERT INTO usage_dirty SELECT hour FROM usage_work")
        #expect(try await m.report().outside == outside)

        try m.write([reply("2", first, session: "s2"), cost(10, input: 20, chat: "s2")], "s2.jsonl")
        try await m.count()
        try m.append(reply("3", later, session: "s2") + "\n", "s2.jsonl")
        try await m.count()
        try #require(try await db.run("SELECT hour FROM usage_dirty").isEmpty)
        let resumed = try await m.report()
        #expect(resumed.total.requests == 3)
        #expect(resumed.outside?.figures.tokens == UsageTokens(newInput: 10, output: 8))
    }

    @Test func resumedWithoutAnotherExit() async throws {
        let m = try await UsageMac()
        try m.write([reply("1", first), cost(10, input: 20)]); try await m.count()
        try m.append(reply("2", later) + "\n"); try await m.count()
        let r = try await m.report()
        #expect(r.total.requests == 2 && r.outside?.figures.tokens == UsageTokens(newInput: 10, output: 5))
    }
    @Test func movingInputIntoCacheDoesNotCreateExtraUse() async throws {
        let m = try await UsageMac()
        try m.write([reply("1", first), cost(5, input: 2, more: #","cacheReadInputTokens":8"#)])
        let tokens = try await m.total()
        #expect(tokens == UsageTokens(newInput: 10, output: 5))
        #expect(try await m.report().outside?.figures.tokens.total == 0)
    }
    @Test func lowerTotal() async throws {
        let m = try await UsageMac()
        try m.write([reply("1", first, read: 2, w5: 3, w1: 4, think: 2), cost(3, input: 4)]); try await m.count()
        let o = try await m.report().outside
        #expect(o?.total == UsageTokens(newInput: 4, output: 3) && o?.figures.tokens == UsageTokens())
    }
    @Test func lastExitAndResume() async throws {
        let m = try await UsageMac()
        try m.write([reply("1", first), cost(), cost(6)]); try await m.count()
        #expect(try await m.report().outside?.figures.tokens.output == 1)
        try m.append(cost(7) + "\n"); try await m.count()
        #expect(try await m.report().outside?.figures.tokens.output == 2)
        try m.append(reply("2", later) + "\n" + cost(14, input: 20) + "\n"); try await m.count()
        let o = try await m.report().outside
        #expect(o?.chats == 1 && o?.figures.tokens == UsageTokens(output: 4))
        #expect(try await m.report(.init(.custom, from: at(first).addingTimeInterval(-7200), to: at(later))).outside == nil)
        let edge = try await m.report(.init(.custom, from: at(first))).outside
        #expect(edge?.total == UsageTokens() && edge?.chats == 0 && edge?.edge == 1 && edge?.edgeFigures.tokens.output == 4 && edge?.figures.tokens.total == 0)
        try await m.context.db.run("INSERT INTO usage_file VALUES('s10.jsonl.zst',-1,0,NULL)")
        #expect(try await m.report().outside?.chats == 1)
        try await m.context.db.run("INSERT INTO usage_file VALUES('s1/subagents/agent-x.jsonl',-1,0,NULL)")
        let wait = try await m.report().outside
        #expect(wait?.total == UsageTokens() && wait?.unread == 1 && wait?.chats == 0 && wait?.figures.tokens.total == 0)
    }
    @Test(arguments: [false, true]) func fork(marked: Bool) async throws {
        let m = try await UsageMac(), parent = reply("1", first), child = reply("2", later, session: "s2", cwd: "/work/Hill")
        let copy = reply("1", first, session: "s2"), mark = #""forkedFrom":{"sessionId":"s1","messageUuid":"a"},"#
        if marked { try m.write([copy, child], "s2.jsonl"); try await m.count() }
        let old = marked ? "{" + mark + String(copy.dropFirst()) : parent
        try m.write([old, child, cost(8, chat: "s2", start: "2026-05-01T10:45:00Z")], "s2.jsonl")
        try await m.count(); try m.write([parent, cost()], "s1.jsonl"); try await m.count()
        let r = try await m.report(), p = try await m.report(.init(.custom, from: at(first).addingTimeInterval(-7200), chat: "s1"))
        #expect(r.total.tokens == UsageTokens(newInput: 20, output: 13) && r.total.requests == 2)
        #expect(r.outside?.chats == 2 && r.outside?.figures.tokens == UsageTokens(output: 3))
        #expect(p.outside?.figures.tokens.total == 0 && p.total.requests == 1)
        let projects = try await m.report(.init(.custom, from: at(first), by: .project, chat: "s2"))
        #expect(projects.rows.map(\.id) == ["Hill", ""], "what only its exit told has no project")
    }
    @Test func forkMetadata() async throws {
        let m = try await UsageMac(), mark = #""forkedFrom":{"sessionId":"s1"},"#
        func line(_ s: String, _ fields: String) -> String { "{" + fields + String(s.dropFirst()) }
        let old = line(reply("1", first, session: "s2"), mark + #""entrypoint":"cli","version":"1.0","#)
        let own = line(reply("2", later, session: "s2", cwd: "/work/Hill"), #""entrypoint":"desktop","version":"2.0","#)
        let prompt = line(said("hill", later).replacingOccurrences(of: "s1", with: "s2"), #""entrypoint":"cli","#)
        let lines = [line(said("park", first).replacingOccurrences(of: "s1", with: "s2"), mark + #""entrypoint":"cli","#), old, prompt, own, cost(chat: "s2", start: later)]
        try m.write(lines, "s2.jsonl"); try await m.count()
        let f = TranscriptFile(url: m.chats.appending(path: "s2.jsonl"), size: 0, modified: 0)
        var parser = TranscriptParser(state: Checkpoint(), file: f, places: UsagePlaces(home: m.home))
        for l in lines { _ = parser.consume(Data(l.utf8)) }
        #expect(parser.state.title == "hill" && parser.state.project == "Hill" && parser.state.started == at(later).timeIntervalSince1970)
        let uses = try await m.engine.firstUses()
        #expect(uses.map(\.version) == ["1.0", "2.0"])
        let db = m.context.db, run = try await db.run("SELECT id FROM usage_name WHERE text='s2'").first?["id"]?.int
        let id = try #require(run), store = await m.engine.usageCounter().store
        let note = try await store.pending([(id, 0)], me: m.id).first?.note
        #expect(note?.word == "desktop" && note?.version == "2.0" && note?.parent == nil)
        let tallied: [Int64] = try await db.run("SELECT run FROM run_tally").compactMap { $0["run"]?.int }
        #expect(tallied == [id])
    }
    @Test func unchangedSplitOnlyExitIsRecountedOnUpgrade() async throws {
        let m = try await UsageMac()
        try m.write([reply("one", first), cost(more: #","cacheCreationEphemeral5mInputTokens":2,"cacheCreationEphemeral1hInputTokens":7"#)])
        try await m.count()
        try await m.context.db.run("UPDATE usage_total SET write_5m=0,write_1h=0")
        try await m.context.db.set("usage_version", "3")
        let counter = UsageCounter(db: m.context.db, me: m.id, title: m.id, home: m.home)
        _ = try await counter.count(m.engine.countedRoots(), until: .infinity, rest: 0)
        let r = try await m.report()
        #expect(r.total.tokens.cacheWrite5m == 2 && r.total.tokens.cacheWrite1h == 7)
        #expect(r.total.requests == 1)
    }
    @Test func mixedFastAliasesQualifyTheExitEstimate() async throws {
        let m = try await UsageMac(), time = "2026-11-20T10:00:00Z"
        let exit = cost(1, input: 2, start: "2026-11-20T09:00:00Z",
                        models: #","claude-fable-5-2-fast":{"inputTokens":4,"outputTokens":3}"#)
            .replacingOccurrences(of: "amber", with: "claude-fable-5-2[1m]")
        try m.write([reply("one", time, new: 2, out: 1, model: "claude-fable-5-2"), exit])
        try await m.count()
        let r = try await m.report(.init(.days30, by: .model), prices: CataloguePrices(.builtIn))
        #expect(r.rows.count == 1 && r.total.tokens.total == 10)
        #expect(r.total.cost.fast == 7 && r.outside?.figures.cost.fast == 7)
    }
    @Test func suffixAndWrites() async throws {
        let m = try await UsageMac()
        try m.write([reply("1", first, w1: 4), cost(more: #","cacheCreationInputTokens":7"#, models: #","amber[1m]":{"inputTokens":3,"outputTokens":2,"cacheCreationInputTokens":4,"cacheCreationEphemeral5mInputTokens":1,"cacheCreationEphemeral1hInputTokens":2,"costUSD":0.5}"#)])
        try await m.count(); let o = try await m.report().outside
        #expect(o?.models.count == 1); #expect(o?.models.first?.id == "amber"); #expect(o?.toolUSD == 1.75)
        #expect(o?.figures.tokens == UsageTokens(newInput: 3, cacheWrite5m: 7, output: 2))
    }
    @Test func damaged() {
        for bad in [#""thinkingTokens":6"#, #""cacheReadInputTokens":-1"#, #""webSearchRequests":1.5"#, #""cacheCreationInputTokens":1000000000000001"#, #""costUSD":1e999"#, #""costUSD":-1"#] {
            var p = UsageParser(state: .init(), path: "s1.jsonl", places: UsagePlaces(home: "/made-up"))
            for line in [cost(), said("x"), cost(models: #","other":{"inputTokens":1,"outputTokens":5,\#(bad)}"#)] {
                Array(line.utf8).withUnsafeBufferPointer { p.line(.init(p: $0.baseAddress!, end: $0.count)) }
            }
            #expect(p.totals.isEmpty && p.unread == 0 && p.items.isEmpty)
        }
    }
    @Test func pauseBetweenLines() async throws {
        let m = try await UsageMac()
        try m.write([reply("1", first), said("x", "2026-05-01T11:00:00.345Z"), reply("1", first)])
        let root = UsageRoot(url: m.chats, folder: "claude:default"), path = m.chats.appending(path: "a.jsonl").path
        func reader(_ mark: UsageMark?) throws -> UsageFileReader {
            let f = try #require(UsageFiles.one(path, [root])?.file)
            return try UsageFileReader(f, last: mark, buffer: UsageBuffer(), places: UsagePlaces(home: m.home), until: .infinity)
        }
        let r = try reader(nil); _ = try r.step()
        let mark = try JSONDecoder().decode(UsageMark.self, from: JSONEncoder().encode(r.position()))
        try m.append(cost() + "\n"); let next = try reader(mark); _ = try next.step()
        #expect(next.parser.items.isEmpty && next.parser.totals["s1"]?.until == Date(timeIntervalSince1970: at(later).timeIntervalSince1970 + 0.345))
    }
    /// The first and the last part of a file through one parser, as for chats that were counted before totals were read.
    @Test func partsOfAFile() throws {
        func parse(_ lines: [String]) -> UsageParser {
            var p = UsageParser(state: .init(), path: "/x/a.jsonl", places: .init(home: "/Users/x"))
            for l in lines { Array((l + "\n").utf8).withUnsafeBufferPointer { b in p.line(.init(p: b.baseAddress!, end: b.count - 1)) } }
            return p
        }
        let p = parse([cost(3), said("hill", first), reply("1", first), cost(3), reply("2", later), cost(9), cost(12)])
        #expect(p.totals.count == 1 && p.totals["s1"]?.models.first?.tokens.output == 12 && p.totals["s1"]?.until == at(later) && !p.copied)
        #expect(parse([cost(3)]).totals.isEmpty)       // no time is known yet
        #expect(parse([reply("a", first, session: "s2").replacingOccurrences(of: #""parentUuid":null"#, with: #""forkedFrom":{"sessionId":"s1"}"#)]).copied)
    }
    @Test func sameExit() async throws {
        let m = try await UsageMac(), cheaper = cost(4).replacingOccurrences(of: "1.25", with: "0.75")
        try m.write([reply("1", first), cost(8)]); try await m.count()
        for (line, rev, usd) in [(cost(4), 2, 1.25), (cheaper, 3, 0.75), (cheaper, 3, 0.75)] {
            try m.append(line + "\n"); try await m.count()
            let page = try await m.engine.usagePage(after: 0, book: nil, limit: 1, totals: 0)
            let model = try #require(page.totals?.first?.models.first)
            #expect(page.totalsNext == rev && model.tokens.output == 4 && model.usd == usd)
        }
    }
    @Test func upgrade() async throws {
        let a = try await UsageMac(), b = try await UsageMac("two"), now = at("2026-12-01T00:00:00Z")
        try a.write([reply("1", first)]); try await a.count()
        try a.append(cost(8) + "\n"); try await a.count()
        try a.write([reply("2", later, session: "s2"), cost(9, chat: "s2")], "s2.jsonl"); try await a.count()
        let old = try await a.engine.usagePage(after: 0, book: nil, limit: 3)
        #expect(old.next == 2 && !old.more && old.totals == nil && old.totalsNext == nil)
        #expect(old.rows.split(separator: "\n").count == 2)
        try await b.engine.addUsage(old, from: a.id, now: now)
        let start = try await b.engine.usageCursor(of: a.id)
        #expect(start.cursor == 2 && start.totals == 0)
        try await a.send(to: b, limit: 1)
        let report = try await b.report(macs: [a.id: a.id])
        #expect(report.total.requests == 2 && report.outside?.chats == 2 && report.outside?.total.output == 17)
        try await b.engine.addUsage(old, from: a.id, now: now)
        #expect(try await b.engine.usageCursor(of: a.id).totals == 2)
        var fresh = old; fresh.book = "another"
        try await b.engine.addUsage(fresh, from: a.id, now: now)
        #expect(try await b.engine.usageCursor(of: a.id).totals == 0)
    }
    @Test func damagedRow() async throws {
        let a = try await UsageMac(), b = try await UsageMac("two")
        try a.write([said("x", first), cost(8)]); try await a.count()
        try a.write([said("y", later).replacingOccurrences(of: "s1", with: "s2"), cost(9, chat: "s2")], "s2.jsonl"); try await a.count()
        try await a.context.db.run("UPDATE usage_total SET began='bad' WHERE rev=1")
        #expect(try await a.report().outside?.total.output == 9)
        let p = try await a.engine.usagePage(after: 0, book: nil, limit: 1, totals: 0)
        #expect(p.totals == [] && p.totalsNext == 1 && p.more)
        try await a.send(to: b, limit: 1)
        #expect(try await b.report(macs: [a.id: a.id]).outside?.total.output == 9)
    }
    @Test func peerReplacement() async throws {
        let a = try await UsageMac(), b = try await UsageMac("two")
        try a.write([said("x", first), cost()]); try await a.count()
        let old = try await a.engine.usagePage(after: 0, book: nil, limit: 5, totals: 0)
        try b.write([said("x", later), cost(8)]); try await b.count(); try await b.send(to: a)
        let store = UsageStore(db: a.context.db); try await store.prepare()
        let i = UsageItem(key: 1, at: at(later).timeIntervalSince1970, provider: .claude, model: "amber", project: nil, chat: "other", run: "other", tokens: .init(output: 1))
        try await store.save([.init(items: [i], folder: "claude:default")], [], me: a.id, signIns: .init())
        let new = try await a.engine.usagePage(after: old.next, book: old.book, limit: 1)
        #expect(old.next == 0 && new.next == 1 && new.totals == nil && !new.rows.isEmpty)
        var bad = old; bad.coverage.failed = Int.max; bad.totals?[0].models[0].tokens.output = -1
        let c = try await UsageMac("three")
        do { try await c.engine.addUsage(bad, from: a.id, now: at(later)); Issue.record() } catch is Failure {}
        let cursor = try await c.engine.usageCursor(of: a.id)
        #expect(cursor.cursor == 0 && cursor.totals == 0)
        #expect(try await c.report().coverage.macs.last?.failed == Int.max)
    }
    /// That Mac's clock was days ahead once, and one chat kept a total of that time.
    @Test func aTotalOfAWrongClockHoldsNothingUp() async throws {
        let a = try await UsageMac(), b = try await UsageMac("two"), now = at("2026-12-01T00:00:00Z")
        try a.write([reply("1", first), cost(8)]); try await a.count(); try a.write([reply("2", later, session: "s2"), cost(9, chat: "s2")], "s2.jsonl"); try await a.count()
        var page = try await a.engine.usagePage(after: 0, book: nil, limit: 100, totals: 0); let i = try #require(page.totals?.indices.first); #expect(page.totals?.count == 2)
        page.totals?[i].until = at("2026-12-09T00:00:00Z"); page.coverage.to = now
        try await b.engine.addUsage(page, from: a.id, now: now); let c = try await b.engine.usageCursor(of: a.id)
        #expect(c.cursor == page.next && c.totals == page.totalsNext); let r = try await b.report(macs: [a.id: a.id]); #expect(r.total.requests == 2 && r.outside?.chats == 1 && r.coverage.macs.last?.failed ?? 0 == 0)
        // Here the clock of this Mac may be the wrong one.
        let d = try await UsageMac("three"); page.coverage.to = at("2026-12-09T00:00:00Z")
        await #expect(throws: Failure.self) { try await d.engine.addUsage(page, from: a.id, now: now) }; #expect(try await d.engine.usageCursor(of: a.id).totals == 0)
    }
    @Test func pages() async throws {
        let a = try await UsageMac(), b = try await UsageMac("two")
        try a.write([reply("1", first), cost(8, models: #","opal":{"inputTokens":1,"outputTokens":2}"#)])
        try await a.count(); try a.append(reply("2", later, session: "other") + "\n"); try await a.count()
        try await a.send(to: b, limit: 1)
        let r = try await b.report(macs: [a.id: a.id])
        #expect(r.total.requests == 2 && r.outside?.figures.tokens == UsageTokens(newInput: 1, output: 5))
        #expect(r.outside?.total == UsageTokens(newInput: 11, output: 10))
        let back = try await b.engine.usagePage(after: 0, book: nil, limit: 1, totals: 0)
        #expect(back.totals == [] && back.totalsNext == 0 && back.rows.isEmpty)
        try await b.send(to: a, limit: 1); #expect(try await a.report().outside?.chats == 1)
        let old = try await a.engine.usagePage(after: 0, book: nil, limit: 10)
        let c = try await UsageMac("three"); try await c.engine.addUsage(old, from: a.id, now: at("2026-12-01T00:00:00Z"))
        let earlier = try await c.report(); #expect(earlier.total.tokens.total + 6 == r.total.tokens.total && earlier.outside == nil)
    }
}
