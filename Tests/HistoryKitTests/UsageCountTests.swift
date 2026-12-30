import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct UsageCountTests {
    // MARK: Claude
    @Test func claudeKindsStayApart() async throws {
        let m = try await UsageMac()
        try m.write([said("hello"), reply("1", "2026-05-01T10:00:00.250Z", new: 3, read: 1000, w5: 40, w1: 200, out: 70, think: 30)])
        #expect(try await m.total() == UsageTokens(newInput: 3, cacheRead: 1000, cacheWrite5m: 40, cacheWrite1h: 200, output: 70, thinking: 30))
        let t = try await m.report().total; #expect(t.tokens.total == 1313 && t.requests == 1 && t.chats == 1, "thinking is inside output")
    }
    @Test func repeatedLinesCopiesAndSubagentsCountOnce() async throws {
        let m = try await UsageMac(), one = reply("1", "2026-05-01T10:00:00Z", read: 100, out: 1), done = reply("1", "2026-05-01T10:00:02Z", read: 100, out: 50)
        try m.write([one, done, done, one])
        // Resumed into another file, which keeps the old replies and adds its own.
        try m.write([one, done, reply("2", "2026-05-01T11:00:00Z", out: 7, session: "s2")], "resumed.jsonl")
        try m.write([reply("3", "2026-05-01T11:05:00Z", out: 9, agent: "a7")], "s1/subagents/agent-a7.jsonl")
        _ = await m.engine.index(deadline: 20); let t = try await m.report().total
        #expect(t.requests == 3 && t.tokens.output == 66 && t.tokens.cacheRead == 100)
        #expect(t.chats == 2, "a subagent belongs to its parent's chat")
        #expect(try await m.engine.runs(from: .distantPast, limit: 9).first { $0.id == "a7" }?.outputTokens == 9)
    }
    @Test func linesThatAreNotUseAreLeftOut() async throws {
        let m = try await UsageMac()
        try m.write([reply("1", "2026-05-01T10:00:00Z", model: "<synthetic>"), said(#"pasted: \"usage\":{\"input_tokens\":999,\"output_tokens\":999}"#),
                     reply("2", "2026-05-01T10:00:00Z").replacingOccurrences(of: #""type":"assistant""#, with: #""type":"attachment""#),
                     reply("3", "2026-05-01T10:00:00Z").replacingOccurrences(of: #""output_tokens":5,"#, with: ""), "not json \"usage\":{", reply("4", "2026-05-01T10:00:00Z")])
        try await m.count(); #expect(try await m.report().total.requests == 1)
    }
    @Test func adviceFromASecondModelIsAddedUnderItsOwnName() async throws {
        let m = try await UsageMac()
        try m.write([reply("1", "2026-05-01T10:00:00Z", more: #","iterations":[{"type":"message","input_tokens":10,"output_tokens":5},{"type":"advisor_message","model":"opal","input_tokens":400,"output_tokens":60}]"#)])
        try await m.count(); let r = try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), by: .model, zone: "UTC"))
        #expect(r.rows.map(\.id) == ["opal", "amber"] && r.total.tokens == UsageTokens(newInput: 410, output: 65))
    }

    @Test func cloudAndDatedFableUseTheCatalogueAndFastIsStillAFloor() async throws {
        let m = try await UsageMac(), time = "2026-11-20T10:00:00Z"
        let models = ["claude-fable-5-2[1m]", "bedrock/us.anthropic.claude-fable-5-2-20261109-v1:0",
                      "vertex_ai/claude-fable-5-2@20261109", "claude-fable-5.2-fast"]
        try m.write(models.enumerated().map { reply(String($0.offset), time, new: 1_000_000, out: 0, model: $0.element) })
        try await m.count()
        let r = try await m.report(.init(.days30, by: .model), prices: CataloguePrices(.builtIn))
        #expect(r.rows.map(\.id) == ["claude-fable-5-2"])
        #expect(r.total.tokens.total == 4_000_000 && r.total.cost.usd == 32)
        #expect(r.total.cost.fast == 1_000_000 && r.total.cost.isFloor)
        #expect(ClaudeModel.resolve("claude-fable-5-3") == nil)
        #expect(ClaudeModel.resolve("anthropic.claude-mythos-5-1-20260901-v1:0")?.name == "claude-mythos-5-1")
    }
    @Test(arguments: ["us.anthropic.claude-mythos-5-2-v9:0", "claude-fable-5-2-20271109", "vertex_ai/claude-fable-5-1@20261109"])
    func aReleaseNobodyLookedUpHasNoPrice(_ model: String) async throws {
        #expect(ClaudeModel.resolve(model) == nil)
        let m = try await UsageMac(), time = "2026-12-26T10:00:00Z"
        try m.write([reply("1", time, new: 0, out: 1_000_000, model: model)]); try await m.count()
        let r = try await m.report(.init(.days30, by: .model), prices: CataloguePrices(.builtIn), now: at("2026-12-27T00:00:00Z"))
        #expect(r.rows.map(\.id) == [model] && r.total.cost.usd == nil && r.total.cost.unpriced == 1_000_000)
    }
    @Test func aDeploymentKeepsThePriceOfItsOwn() async throws {
        let m = try await UsageMac(), time = "2026-12-26T10:00:00Z", id = "us.anthropic.claude-fable-5-2-v1:0", day = Day("2026-12-26")!
        try m.write([reply("1", time, new: 0, out: 1_000_000, model: id), reply("2", time, new: 0, out: 1_000_000, model: "claude-fable-5-2")]); try await m.count()
        var c = Catalogue.builtIn
        c.models.append(.init(id: id, provider: .claude, name: "Deployment", prices: [.init(from: day, rates: .init(6, 31), source: "https://example.com", checked: day)]))
        for (book, usd) in [(c, 71.0), (.builtIn, 80)] {
            let r = try await m.report(.init(.days30, by: .model), prices: CataloguePrices(book), now: at("2026-12-27T00:00:00Z"))
            #expect(r.rows.map(\.id) == ["claude-fable-5-2"] && r.total.cost.usd == usd)
            #expect(r.rows.first?.variants?.flatMap(\.ids).sorted() == ["claude-fable-5-2", id])
        }
    }
    @Test func unchangedVersionThreeSnapshotIsCorrectedOnce() async throws {
        let m = try await UsageMac(folderName: "codex:default"), time = "2026-05-01T10:00:00Z"
        try m.write([meta("c1", time), turn(time), total(time, [100, 0, 0, 10, 0], last: [20, 0, 0, 2, 0])])
        try await m.count()
        let db = m.context.db
        try await db.run("UPDATE usage_request SET new_input=100,output=10")
        try await db.set("usage_version", "3")
        #expect(try await m.report().total.tokens.total == 110)
        let roots = await m.engine.countedRoots()
        let counter = UsageCounter(db: db, me: m.id, title: m.id, home: m.home)
        _ = try await counter.count(roots, until: .infinity, rest: 0)
        #expect(try await m.report().total.tokens == UsageTokens(newInput: 20, output: 2))
        let next = UsageCounter(db: db, me: m.id, title: m.id, home: m.home)
        _ = try await next.count(roots, until: .infinity, rest: 0)
        #expect(await next.bytesRead == 0)
    }
    @Test func aCorrectionThatTwoMacsSendReplacesWhatBothSaidBefore() async throws {
        let here = try await UsageMac("here"), time = "2026-05-01T10:00:00Z"
        var others: [UsageMac] = []
        for id in ["two", "three"] {
            let m = try await UsageMac(id, folderName: "codex:default")
            try m.write([meta("c1", time), turn(time), total(time, [100, 0, 0, 10, 0], last: [20, 0, 0, 2, 0])])
            try await m.count()
            try await m.context.db.run("UPDATE usage_request SET new_input=100,output=10")
            try await m.context.db.set("usage_version", "3")
            try await m.send(to: here); others.append(m)
        }
        #expect(try await here.report().total.tokens.total == 110)
        for m in others {
            _ = try await UsageCounter(db: m.context.db, me: m.id, title: m.id, home: m.home).count(m.engine.countedRoots(), until: .infinity, rest: 0)
            try await m.send(to: here)
        }
        let r = try await here.report()
        #expect(r.total.tokens == UsageTokens(newInput: 20, output: 2) && r.total.requests == 1)
    }
    @Test func aCorrectionLeavesTheLaterFiguresThisMacCountedItself() async throws {
        let m = try await UsageMac("here"); try await m.count(); let store = await m.engine.usageCounter().store, words = store.words, t = at("2026-05-01T10:00:00Z").timeIntervalSince1970
        func item(_ key: Int64, _ out: Int, _ written: Double) -> UsageItem { UsageItem(key: key, at: t, provider: .claude, model: "amber", project: nil, chat: "c1", run: "c1", written: written, tokens: UsageTokens(newInput: 20, output: out)) }
        let mine = [item(7, 90, t + 9), item(8, 5, t)], half = item(7, 5, t + 1), wrong = item(8, 100, t), right = item(8, 5, t)
        try await store.change { db in for i in mine { try words.put(i, mac: try words.id("here", db), own: true, folder: 0, account: 0, db) } }
        try await store.add([(half, ""), (wrong, "")], from: "two") { _ in }
        func outputs() async throws -> [Int64?] { try await m.context.db.run("SELECT output FROM usage_request ORDER BY key").map { $0["output"]?.int } }
        #expect(try await outputs() == [90, 100])
        try await store.add([(half, ""), (right, "")], from: "two", withdrawn: [7, 8]) { _ in }
        #expect(try await outputs() == [90, 5])
    }
    @Test(arguments: [true, false]) func laterProofLeavesTheRunAndHourAlone(own: Bool) async throws {
        let m = try await UsageMac("here"); try await m.count(); let store = await m.engine.usageCounter().store, words = store.words, t = at("2026-05-01T10:00:00Z").timeIntervalSince1970
        func item(_ key: Int64, _ out: Int, _ written: Double) -> UsageItem { UsageItem(key: key, at: t, provider: .claude, model: "amber", project: nil, chat: "c1", run: "c1", written: written, tokens: UsageTokens(newInput: 20, output: out)) }
        func put(_ i: UsageItem) async throws {
            if own { try await store.change { db in try words.put(i, mac: try words.id("here", db), own: true, folder: 0, account: 0, db) } }
            else { try await store.add([(i, "")], from: "two") { _ in } }
        }
        let db = m.context.db, seen = Int64(((t + 9) * 1000).rounded())
        try await put(item(7, 5, t))
        let first = try await m.engine.usagePage(after: 0, book: nil, limit: 9)
        try await db.run("DELETE FROM run_dirty"); try await db.run("DELETE FROM usage_dirty")
        let rev = try #require(try await db.run("SELECT rev FROM usage_copy WHERE key=7").first?["rev"]?.int)
        try await put(item(7, 5, t + 9))
        #expect(try await db.run("SELECT * FROM run_dirty").isEmpty)
        #expect(try await db.run("SELECT * FROM usage_dirty").isEmpty)
        #expect(try await db.run("SELECT seen FROM usage_proof WHERE key=7").first?["seen"]?.int == seen)
        if own {
            let next = try #require(try await db.run("SELECT rev FROM usage_copy WHERE key=7").first?["rev"]?.int)
            #expect(next > rev)
            let page = try await m.engine.usagePage(after: Int(rev), book: first.book, limit: 9)
            #expect(page.rows.split(separator: "\n").count == 1)
            #expect(page.rows.hasPrefix("7 "))
            #expect(page.proof?.hasPrefix("\(seen) ") == true)
        }
    }
    @Test func correctedFiguresLeaveTheIndexedColumnsAlone() async throws {
        let m = try await UsageMac("here"); try await m.count(); let store = await m.engine.usageCounter().store, words = store.words, t = at("2026-05-01T10:00:00Z").timeIntervalSince1970
        func item(_ key: Int64, _ out: Int, _ written: Double) -> UsageItem { UsageItem(key: key, at: t, provider: .claude, model: "amber", project: nil, chat: "c1", run: "c1", written: written, tokens: UsageTokens(newInput: 20, output: out)) }
        func put(_ i: UsageItem) async throws {
            try await store.change { db in try words.put(i, mac: try words.id("here", db), own: true, folder: 0, account: 0, db) }
        }
        let db = m.context.db
        try await put(item(7, 5, t))
        try await db.run("DELETE FROM run_dirty"); try await db.run("DELETE FROM usage_dirty")
        try await db.run("CREATE TABLE marker(key INTEGER)")
        try await db.run("CREATE TRIGGER mark_update AFTER UPDATE OF at,chat,run,project ON usage_request BEGIN INSERT INTO marker VALUES(new.key); END")
        try await put(item(7, 90, t + 9))
        #expect(try await db.run("SELECT * FROM marker").isEmpty)
        #expect(try await db.run("SELECT output FROM usage_request WHERE key=7").first?["output"]?.int == 90)
        #expect(try await db.run("SELECT run FROM run_dirty JOIN usage_request USING(run) WHERE key=7").count == 1)
        #expect(try await db.run("SELECT hour FROM usage_dirty").first?["hour"]?.int == Int64(t))
        var earlier = item(7, 90, t + 9); earlier.at = t - 1
        try await put(earlier)
        #expect(try await db.run("SELECT * FROM marker").count == 1)
        #expect(try await db.run("SELECT at FROM usage_request WHERE key=7").first?["at"]?.double == t - 1)
    }
    @Test func anonymousHistoryInACodexForkIsOnlyABaseline() async throws {
        let m = try await UsageMac(), n = [100, 10, 0, 5, 1], time = "2026-05-01T10:00:00Z"
        try m.write([meta("c2", time, fork: "c1"), record("", time, n), turn("2026-05-01T10:00:30Z"),
                     total("2026-05-01T10:01:00Z", [120, 20, 0, 7, 1], last: [20, 10, 0, 2, 0])])
        #expect(try await m.total() == UsageTokens(newInput: 10, cacheRead: 10, output: 2))
    }

    // MARK: Codex
    @Test(arguments: [16, 20]) func sampleReceiptsNeedAGrantAndShareTheRolloutResponse(length: Int) async throws {
        let m = try await UsageMac(folderName: "codex:default"), time = "2026-05-01T10:00:00Z"
        let engine = HistoryEngine(m.context, home: m.folder, rest: 0)
        let hex = String(repeating: "63", count: length)
        let folder = m.folder.appending(path: ".t3/userdata/usage/codex-samples/" + hex)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let lines = [#"{"type":"session_meta","payload":{"id":"c1"}}"#,
                     #"{"type":"turn_context","payload":{"model":"codex-auto-review"}}"#,
                     record("r1", time, [10, 2, 0, 4, 0])]
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: folder.appending(path: "c1.jsonl"))
        let before = await engine.countedRoots()
        #expect(!before.contains { $0.folder == UsageRoot.sampleFolder })
        try await m.context.db.set("usage_sample_grants", Text.shortHash(hex))
        let roots = await engine.countedRoots().filter { $0.folder == UsageRoot.sampleFolder }
        #expect(roots.count == 1)
        _ = try await m.engine.usageCounter().count(roots, until: .infinity, rest: 0)
        #expect(try await m.report().total.tokens.total == 14)
        // The chat itself says the same figures, and whose they are.
        try await m.context.db.run("CREATE TABLE usage_signin(folder TEXT,account TEXT,since REAL,until REAL)")
        try await m.context.db.run("INSERT INTO usage_signin VALUES('codex:default','codex/me',0,NULL)")
        try m.write(lines)
        #expect(try await m.total().total == 14)
        let copy = try #require(try await m.context.db.run("SELECT f.text folder,a.text account FROM usage_copy c JOIN usage_name f ON f.id=c.folder JOIN usage_name a ON a.id=c.account").first)
        #expect(copy["folder"]?.string == "codex:default" && copy["account"]?.string == "codex/me")
        #expect(try await m.report(.init(.custom, from: at(time) - 60, by: .account, zone: "UTC")).rows.map(\.id) == ["codex/me"])
        // Read once more, the sample takes nothing back.
        try await m.context.db.run("UPDATE usage_file SET size=-1,mark=NULL")
        _ = try await m.engine.usageCounter().count(roots, until: .infinity, rest: 0)
        #expect(try await m.report(.init(.custom, from: at(time) - 60, by: .account, zone: "UTC")).rows.map(\.id) == ["codex/me"])
    }

    @Test func codexInputLosesItsCacheAndRepeatsCountOnce() async throws {
        let m = try await UsageMac(folderName: "codex:default")
        try m.write([meta("c1", "2026-05-01T10:00:00Z"), turn("2026-05-01T10:00:01Z"), total("2026-05-01T10:00:05Z", [100, 60, 0, 10, 4], last: [100, 60, 0, 10, 4]), total("2026-05-01T10:00:06Z", [100, 60, 0, 10, 4], last: [100, 60, 0, 10, 4]),
                     total("2026-05-01T10:00:09Z", [250, 160, 0, 15, 5], last: [150, 100, 0, 5, 1])])
        #expect(try await m.total() == UsageTokens(newInput: 90, cacheRead: 160, output: 15, thinking: 5)); #expect(try await m.report().total.requests == 2)
    }
    @Test func aCounterThatStartsAgainIsAddedNotLost() async throws {
        let m = try await UsageMac()
        try m.write([meta("c1", "2026-05-01T10:00:00Z"), turn("2026-05-01T10:00:01Z"), total("2026-05-01T10:00:05Z", [100, 0, 0, 10, 0]), total("2026-05-01T10:01:00Z", [30, 0, 0, 3, 0], last: [30, 0, 0, 3, 0]), total("2026-05-01T10:02:00Z", [50, 0, 0, 5, 0], last: [20, 0, 0, 2, 0])])
        #expect(try await m.total() == UsageTokens(newInput: 150, output: 15))
    }
    @Test func recordsAndTheRunningTotalAreNotAddedTogether() async throws {
        let m = try await UsageMac()
        try m.write([meta("c1", "2026-05-01T10:00:00Z"), turn("2026-05-01T10:00:01Z"), record("resp_1", "2026-05-01T10:00:05Z", [100, 60, 0, 10, 4]), total("2026-05-01T10:00:05Z", [100, 60, 0, 10, 4]),
                     record("resp_2", "2026-05-01T10:00:09Z", [50, 0, 0, 5, 0]), total("2026-05-01T10:00:09Z", [150, 60, 0, 15, 4]),
                     // A later turn from an older version writes only the total, and starts from where the records left it.
                     turn("2026-05-01T11:00:00Z"), total("2026-05-01T11:00:09Z", [180, 60, 0, 18, 4])])
        #expect(try await m.total() == UsageTokens(newInput: 120, cacheRead: 60, output: 18, thinking: 4)); #expect(try await m.report().total.requests == 3)
    }
    @Test func aForkDoesNotCountItsParentsHistory() async throws {
        let m = try await UsageMac()
        try m.write([meta("c1", "2026-05-01T10:00:00Z"), turn("2026-05-01T10:00:01Z"), total("2026-05-01T10:00:05Z", [100, 0, 0, 10, 0], last: [100, 0, 0, 10, 0]), record("resp_1", "2026-05-01T10:01:00Z", [40, 0, 0, 4, 0])])
        // The copy has new times, all in one burst, and then goes on by itself.
        try m.write([meta("c2", "2026-05-02T10:00:00.000Z", fork: "c1"), meta("c1", "2026-05-02T10:00:00.001Z"), turn("2026-05-02T10:00:00.002Z"), total("2026-05-02T10:00:00.003Z", [100, 0, 0, 10, 0], last: [100, 0, 0, 10, 0]), record("resp_1", "2026-05-02T10:00:00.004Z", [40, 0, 0, 4, 0]),
                     turn("2026-05-02T10:05:00Z"), total("2026-05-02T10:05:09Z", [160, 0, 0, 16, 0], last: [20, 0, 0, 2, 0])], "fork.jsonl")
        #expect(try await m.total() == UsageTokens(newInput: 160, output: 16)); #expect(try await m.report().total.chats == 2)
    }
    @Test func codexSubagentsBelongToTheChatTheOwnerStarted() async throws {
        let m = try await UsageMac()
        try m.write([meta("c1", "2026-05-01T10:00:00Z"), record("resp_1", "2026-05-01T10:00:05Z", [100, 0, 0, 10, 0])])
        try m.write([meta("c9", "2026-05-01T10:01:00Z", session: "c1", parent: "c1"), record("resp_9", "2026-05-01T10:02:00Z", [30, 0, 0, 3, 0], thread: "c9")], "sub.jsonl")
        try await m.count(); let t = try await m.report().total; #expect(t.chats == 1 && t.requests == 2 && t.tokens.output == 13)
    }
    @Test func antigravityLeavesTheCacheOutOfItsInput() async throws {
        let m = try await UsageMac(folderName: "antigravity:default"), row = #"{"type":"PLANNER_RESPONSE","step_index":4,"created_at":"2026-05-01T10:00:00Z","model":"sky","input_tokens":8,"cache_read_tokens":900,"output_tokens":3}"#
        try m.write([row], "x/.system_generated/logs/transcript.jsonl"); try m.write([row, row], "x/.system_generated/logs/transcript_full.jsonl")
        #expect(try await m.total() == UsageTokens(newInput: 8, cacheRead: 900, output: 3)); #expect(try await m.report().total.requests == 1)
    }

    // MARK: Files
    @Test func aRewrittenOrShortenedFileIsNeverCountedTwice() async throws {
        let m = try await UsageMac(), a = reply("1", "2026-05-01T10:00:00Z", out: 5), b = reply("2", "2026-05-01T10:01:00Z", out: 6), c = reply("3", "2026-05-01T10:02:00Z", out: 7)
        try m.write([a, b]); #expect(try await m.total().output == 11)
        try m.write([a]); #expect(try await m.total().output == 11, "the tokens were used, even if the line has gone")
        try m.write([c, a, b, said("and a longer file than before")]); #expect(try await m.total().output == 18)
        try FileManager.default.removeItem(at: m.chats.appending(path: "a.jsonl")); #expect(try await m.total().output == 18)
    }
    @Test func aHalfWrittenLastLineWaitsUntilItIsWhole() async throws {
        let m = try await UsageMac(), a = reply("1", "2026-05-01T10:00:00Z", out: 5), b = reply("2", "2026-05-01T10:01:00Z", out: 6), cut = b.index(b.endIndex, offsetBy: -30)
        try m.write([a, String(b[..<cut])], end: ""); #expect(try await m.total().output == 5)
        try m.append(String(b[cut...])); #expect(try await m.total().output == 11, "whole, though its line break is not there yet")
        try m.append("\n" + reply("3", "2026-05-01T10:02:00Z", out: 7) + "\n"); #expect(try await m.total().output == 18)
    }
    @Test func aCopyThatSyncReplacesIsReadOnlyFromWhereItStopped() async throws {
        let m = try await UsageMac(), old = (0..<400).map { reply("\($0)", "2026-05-01T10:00:00Z", out: 1) }
        try m.write(old); try await m.count(); let c = await m.engine.usageCounter(), first = await c.bytesRead
        let f = m.chats.appending(path: "a.jsonl"), t = m.folder.appending(path: "new"); try Data((old + [reply("new", "2026-05-01T10:01:00Z", out: 1)]).joined(separator: "\n").utf8).write(to: t)
        _ = try FileManager.default.replaceItemAt(f, withItemAt: t)
        #expect(try await m.total().output == 401); #expect(await c.bytesRead - first < 2000)
        let before = await c.bytesRead; try await m.count(); #expect(await c.bytesRead == before, "nothing new, nothing read")
    }
    @Test func veryLongLinesAreSteppedOver() async throws {
        let m = try await UsageMac(), long = said(String(repeating: "x", count: 9 << 20))
        try m.write([reply("1", "2026-05-01T10:00:00Z"), long, reply("2", "2026-05-01T10:01:00Z"), said(String(repeating: "y", count: 2 << 20)), reply("3", "2026-05-01T10:02:00Z")])
        #expect(try await m.total().output == 15); #expect(try await m.report().coverage.macs.first?.notRead == 0)
    }
    @Test func foldersThatMayHoldLoginsAreNeverOpened() async throws {
        let m = try await UsageMac(); let line = reply("1", "2026-05-01T10:00:00Z")
        for n in ["secrets/a.jsonl", "my-tokens/a.jsonl", ".credentials-old/a.jsonl", "token.jsonl"] { try m.write([line], n) }
        let real = m.folder.appending(path: "elsewhere/secrets"); try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true); try Data((line + "\n").utf8).write(to: real.appending(path: "b.jsonl"))
        try FileManager.default.createSymbolicLink(at: m.chats.appending(path: "plain"), withDestinationURL: real)
        #expect(try await m.total().total == 0); #expect(try await m.report().coverage.macs.first?.notRead == 5)
    }
    @Test func theNewestIsReadFirstAndTheRestIsSaidToBeMissing() async throws {
        let m = try await UsageMac()
        for i in 1...5 { try m.write([reply("\(i)", "2026-05-0\(i)T10:00:00Z")] + Array(repeating: said(String(repeating: "z", count: 1000)), count: 1500), "\(i).jsonl"); try m.date("\(i).jsonl", at("2026-05-0\(i)T12:00:00Z")) }
        let c = await m.engine.usageCounter(), roots = await m.engine.countedRoots()
        #expect(try await c.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0, atMost: 2))
        let r = try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), to: at("2026-05-06T00:00:00Z"), by: .day, zone: "UTC")), mac = try #require(r.coverage.macs.first)
        #expect(!mac.complete && mac.filesLeft > 0 && r.previous == nil && r.bars.first?.counted == false)
        #expect(mac.from == at("2026-05-03T12:00:00Z") && r.total.requests == 2 && r.bars.last?.counted == true)
        try await m.count(); let done = try await m.report(); #expect(done.coverage.macs.first?.complete == true && done.total.requests == 5)
    }
    @Test func aRunSaysWhichModelAnsweredWhichWasChosenAndByWhatVersion() async throws {
        let m = try await UsageMac()
        func told(_ l: String, _ asked: String, _ effort: String, _ v: String) -> String { l.replacingOccurrences(of: "\"requestId\"", with: "\"requestedModel\":\"\(asked)\",\"effort\":\"\(effort)\",\"version\":\"\(v)\",\"entrypoint\":\"\(v == "2.1.0" ? "claude-desktop" : "cli")\",\"requestId\"") }
        let note = reply("n", "2026-05-01T12:00:00Z", model: "<synthetic>")
        try m.write([said("hello"), told(reply("1", "2026-05-01T10:00:00Z", model: "amber"), "amber", "low", "2.1.0"), told(reply("2", "2026-05-01T11:00:00Z", model: "opal"), "amber", "high", "2.2.0"), told(note, "amber", "high", "2.2.0")])
        try m.write([reply("7", "2026-05-01T09:00:00Z", session: "s7")], "old.jsonl"); try m.write([note.replacingOccurrences(of: "\"s1\"", with: "\"s8\"")], "note.jsonl")
        try m.write([meta("c1", "2026-05-01T08:00:00Z").replacingOccurrences(of: "\"cwd\"", with: "\"cli_version\":\"0.9\",\"originator\":\"t3code_desktop\",\"source\":\"cli\",\"cwd\""), turn("2026-05-01T08:00:00Z").replacingOccurrences(of: "\"mint\"", with: "\"mint\",\"effort\":\"xhigh\""), record("resp_1", "2026-05-01T08:00:05Z", [9, 0, 0, 1, 0]).replacingOccurrences(of: "\"model\":null", with: "\"model\":\"sage\"")], "c.jsonl")
        _ = await m.engine.index(deadline: 20)
        let r = Dictionary(uniqueKeysWithValues: try await m.engine.runs(from: .distantPast, limit: 9).map { ($0.id, [$0.model, $0.chosenModel, $0.effort, $0.toolVersion, $0.startedFrom]) })
        #expect(r["s1"] == ["opal", "amber", "high", "2.2.0", "claude-desktop"]); #expect(r["c1"] == ["sage", "mint", "xhigh", "0.9", "t3code_desktop"])
        #expect(r["s7"] == ["amber", nil, nil, nil, nil], "what the file does not say stays unknown"); #expect(r["s8"] == [nil, nil, nil, nil, nil], "a placeholder is not a model")
        #expect(try await m.engine.week(ending: at("2026-05-02T00:00:00Z")).byModel.keys.sorted() == ["amber", "opal", "sage"])
        #expect(try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), by: .model, zone: "UTC")).rows.map(\.id).sorted() == ["amber", "opal", "sage"])
    }
    @Test func pagesOfRunsCoverThePeriodAndTheTotalsAllOfIt() async throws {
        let m = try await UsageMac(); for i in 0..<7 { try m.write([reply("\(i)", "2026-05-01T10:0\(i / 2):00Z", new: 1, out: 10, session: "s\(i)")], "\(i).jsonl") }     // some at the same moment
        _ = await m.engine.index(deadline: 20); var seen: [String] = [], after: String?, pages = 0
        repeat { let p = try await m.engine.runPage(from: at("2026-05-01T00:00:00Z"), after: after, limit: 3); #expect(p.total == 7 && p.outputTokens == 70 && p.inputTokens == 7); seen += p.runs.map(\.id); after = p.next; pages += 1 } while after != nil && pages < 9
        #expect(pages == 3 && seen.count == 7 && Set(seen).count == 7); await #expect(throws: Failure.self) { try await m.engine.runPage(from: .distantPast, after: "nonsense", limit: 3) }
    }
    @Test func aDatabaseFromTheInstalledVersionKeepsItsFigures() async throws {
        let m = try await UsageMac(), db = m.context.db
        // As the installed version left it: one chat that is still there, and one whose file has gone.
        for s in ["CREATE TABLE history_files(path TEXT PRIMARY KEY,size INTEGER,modified REAL,complete INTEGER,state BLOB)", "CREATE TABLE history_runs(id TEXT PRIMARY KEY,path TEXT UNIQUE,tool TEXT,started REAL,last_seen REAL,ended REAL,project TEXT,model TEXT,effort TEXT,title TEXT,author TEXT)",
                  "CREATE TABLE history_usage(run TEXT,mid TEXT,tool TEXT,at REAL,hour INTEGER,model TEXT,input INTEGER,output INTEGER,PRIMARY KEY(run,mid))", "CREATE TABLE history_dirty(tool TEXT,hour INTEGER,PRIMARY KEY(tool,hour))",
                  "CREATE TRIGGER history_delete_usage AFTER DELETE ON history_usage BEGIN INSERT INTO history_dirty VALUES(old.tool,old.hour) ON CONFLICT DO NOTHING; END"] { try await db.run(s) }
        let t = at("2026-05-01T10:00:00Z").timeIntervalSince1970, here = m.chats.appending(path: "a.jsonl").path
        for (id, path) in [("s1", here), ("gone", "/work/gone.jsonl")] {
            try await db.run("INSERT INTO history_runs(id,tool,path,title,started,last_seen,author) VALUES(?,'claude',?,'Made up',?,?,'owner')", [.text(id), .text(path), .real(t), .real(t)])
            try await db.run("INSERT INTO history_usage VALUES(?,'m','claude',?,?,'amber',10,40)", [.text(id), .real(t + 60), .real(t)])
        }
        try await db.record("tokens/claude", 80, at: at("2026-05-01T10:00:00Z"), src: "history")
        func runs() async throws -> [String: Int] { Dictionary(uniqueKeysWithValues: try await m.engine.runs(from: .distantPast, limit: 9).map { ($0.id, $0.outputTokens) }) }
        #expect(try await runs() == ["s1": 40, "gone": 40], "before anything is counted again")
        try m.write([reply("1", "2026-05-01T10:01:00Z", read: 500, out: 41)]); _ = await m.engine.index(deadline: 20)
        #expect(try await runs() == ["s1": 41, "gone": 40])
        #expect(try await db.points("tokens/claude", from: at("2026-05-01T10:00:00Z"), to: at("2026-05-01T10:30:00Z")).map(\.value) == [81], "the graph counts neither twice nor loses the one that has gone")
        #expect(try await m.engine.week(ending: at("2026-05-02T00:00:00Z")).tokensOut == 81)
        let r = try await m.report(); #expect(r.older == 40 && r.total.tokens.output == 41, "said beside the figures, as its price and Mac are not known")
        #expect(try await db.run("SELECT count(*) n FROM history_usage").first?["n"]?.int == 2)
    }
}
