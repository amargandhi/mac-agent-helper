import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct T3UsageTests {
    private let time = "2026-05-01T10:00:00Z"
    private var ms: Int { Int(at(time).timeIntervalSince1970 * 1000) }
    private func cache(_ m: UsageMac, _ version: Int = 23) -> URL {
        m.folder.appending(path: "usage-scan-cache-v\(version).json")
    }
    private func scan(_ m: UsageMac) async throws {
        let c = UsageCounter(db: m.context.db, me: m.id, title: m.id, home: m.home, t3Folder: m.folder)
        _ = try await c.count(m.engine.countedRoots(), until: .infinity, rest: 0, past: false)
    }
    private func document(_ files: String, version: Int = 23, extra: String = "") -> Data {
        Data(#"{"files":{\#(files)},"baseId":"base","version":\#(version),"models":["amber"],"sessions":["s1"]\#(extra)}"#.utf8)
    }
    private func file(_ path: String, _ rows: String, tool: String = "claude", tail: String = "") -> String {
        #""\#(path)":{"s":50,"m":\#(ms).25,"p":"\#(tool)","r":[\#(rows)],"t":[\#(tail)],"cs":{"ignored":[true,null]}}"#
    }
    private func row(_ id: String, _ input: Int = 10) -> String {
        let key = id.isEmpty ? "null" : "\"m\(id):r\(id)\""
        return "[\(ms),0,0,\(input),0,0,5,0,\(key),null,0,null]"
    }

    @Test func recoveredRequestDisplacesExitThenYieldsToTheReturningChat() async throws {
        let a = try await UsageMac(), b = try await UsageMac("two")
        let exit = #"{"type":"cost-state","sessionId":"s1","startTime":\#(ms - 1000),"modelUsage":{"amber":{"inputTokens":30,"outputTokens":15,"costUSD":1}}}"#
        try a.write([reply("live", time), exit], "s1.jsonl")
        try await a.count()
        #expect(try await a.report().outside?.figures.tokens.total == 30)
        let kept = file(a.chats.appending(path: "s1.jsonl").path, row("live", 99))
        let gone = file("absent", row("lost"), tail: row("lost"))
        try document(kept + "," + gone).write(to: cache(a))
        try await scan(a)
        let r = try await a.report()
        #expect(r.total.tokens.total == 45 && r.total.requests == 2)
        #expect(r.t3?.tokens == 15 && r.t3?.from == at(time))
        #expect(r.outside?.figures.tokens.total == 15)
        try await a.send(to: b, limit: 1)
        #expect(try await b.report().t3?.tokens == 15)
        try document(gone).write(to: cache(b))
        try await scan(b)
        #expect(try await b.report().total.requests == 2)
        try a.write([reply("lost", time, agent: "worker")], "s1/subagents/agent-worker.jsonl")
        try await scan(a)
        try await a.send(to: b, limit: 1)
        for m in [a, b] {
            let result = try await m.report()
            #expect(result.t3 == nil)
            #expect(result.total.requests == 2 && result.total.tokens.total == 45)
        }
    }

    @Test func aRequestLearntHalfWrittenGrowsWithTheCache() async throws {
        let m = try await UsageMac(), b = try await UsageMac("two")
        try document(file("absent", row("1"))).write(to: cache(m)); try await scan(m); try await m.send(to: b)
        #expect(try await b.report().total.tokens.total == 15)
        let whole = row("1").replacingOccurrences(of: ",0,0,5,0,", with: ",0,0,25,0,")
        try document(file("absent", whole)).write(to: cache(m).appendingPathExtension("changes")); try await scan(m); try await m.send(to: b)
        for x in [m, b] { let r = try await x.report(); #expect(r.total.tokens.total == 35 && r.total.requests == 1 && r.t3?.tokens == 35) }
        // The chat itself is still worth more than the cache.
        try m.write([reply("1", time, new: 10, out: 7)], "s1.jsonl"); try await scan(m)
        try document(file("absent", whole), extra: #","more":0"#).write(to: cache(m).appendingPathExtension("changes")); try await scan(m)
        #expect(try await m.report().total.tokens.total == 17)
    }

    @Test func overlayOrderKeylessGuardAndCodexReturn() async throws {
        let m = try await UsageMac()
        let old = m.chats.appending(path: "old.jsonl"), lost = m.chats.appending(path: "lost.jsonl")
        try m.write([reply("old", time)], "old.jsonl")
        try await m.count()
        try FileManager.default.removeItem(at: old)
        let base = [file("omit", row("omit")), file(old.path, row("", 55)), file("changed", row("wrong"))]
        try document(base.joined(separator: ","), version: 20).write(to: cache(m, 20))
        let response = #"[\#(ms),0,0,4,6,3,2,1,"[\"codex\",\"s1\",\"resp\"]",null,1,null,null,2]"#
        let changed = file("changed", response, tool: "codex")
        let missing = file(lost.path, row("", 20))
        let patch = document(changed + "," + missing, version: 20, extra: #","order":[[1,3]]"#)
        try patch.write(to: cache(m, 20).appendingPathExtension("changes"))
        try await scan(m)
        let r = try await m.report()
        #expect(r.t3?.skipped == 1 && r.t3?.tokens == 40)
        #expect(r.total.tokens.cacheWrite1h == 2 && r.total.tokens.cacheWrite5m == 1 && r.total.tokens.thinking == 1)
        #expect(r.total.requests == 3)
        try m.write([reply("back", time, new: 20)], "lost.jsonl")
        try m.write([meta("c1", time), turn(time), record("resp", time, [13, 6, 3, 2, 1])], "c1.jsonl")
        try await scan(m)
        let after = try await m.report()
        #expect(after.total.requests == 3 && after.t3?.tokens == 0)
        #expect(after.t3?.skipped == 1)
    }

    @Test func aNewChangesFileUsesTheSavedSlotsAfterRestart() async throws {
        let m = try await UsageMac(), db = m.context.db
        let base = file("original", row("a"))
        let fork = #""copy":{"p":"claude","session":0,"r":[["original",0,1]],"t":[]}"#
        try document(base + "," + fork).write(to: cache(m))
        try await scan(m)
        let slots = try #require(try await db.get("usage_t3_slots"))
        #expect(!slots.contains("original"))
        let additions = file("copy", row("a"), tail: row("b")) + "," + file("unused", row("c"))
        let patch = document(additions, extra: #","order":[[0,2]]"#)
        try patch.write(to: cache(m).appendingPathExtension("changes"))
        try await scan(m)
        let report = try await m.report()
        #expect(report.total.requests == 2 && report.t3?.tokens == 30)
        var q = report.query; q.provider = .codex
        #expect(try await m.report(q).t3 == nil)
        let fromDisk = try #require(try T3Source.find(m.folder))
        try FileManager.default.removeItem(at: cache(m))
        // With a saved index, replaying the changes never opens the base.
        let reader = try T3Cache(fromDisk, nil, index: slots)
        var keys: [Int64] = []
        while true {
            let page = try reader.step { _ in false }
            keys += page.items.map(\.key)
            if page.finished { break }
        }
        #expect(keys == [UsageItem.key("claude|ma|ra"), UsageItem.key("claude|mb|rb")])
    }

    @Test func brokenCacheNeverPublishesItsPrefixAndAnUnknownVersionIsIgnored() async throws {
        let m = try await UsageMac()
        let many = file("gone", Array(repeating: row("a"), count: 4200).joined(separator: ","))
        let good = document(many)
        try document(file("unknown", row("unknown")), version: 24).write(to: cache(m, 24))
        try await scan(m)
        #expect(try await m.report().t3 == nil)
        try good.dropLast().write(to: cache(m))
        try await scan(m)
        let broken = try await m.report()
        #expect(broken.total.requests == 0 && broken.t3?.failed == true && broken.total.cost.incomplete)
        try good.write(to: cache(m))
        try await scan(m)
        let fixed = try await m.report()
        #expect(fixed.total.requests == 1 && fixed.t3?.failed == false)
        try Data("bad".utf8).write(to: cache(m).appendingPathExtension("changes"))
        try await scan(m)
        #expect(try await m.report().t3?.failed == true)
    }
}
