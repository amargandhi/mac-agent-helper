import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct UsageIncrementPerfTests {
    @Test func recentDesktopCheckSkipsOldUnassignedCopies() async throws {
        let m = try await UsageMac(), db = m.context.db
        try await m.engine.usageCounter().prepare()
        try await db.run("INSERT INTO usage_name(text) VALUES('here'),('thread')")
        try await db.run("""
            WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM c WHERE n<8192)
            INSERT INTO usage_request SELECT n,100,0,0,0,id,id,0,0,0,0,0,0,0,0,1,0 FROM c,usage_name WHERE text='thread'
            """)
        try await db.run("INSERT INTO usage_copy SELECT key,id,1,0,0,key,1 FROM usage_request,usage_name WHERE text='here'")
        #expect(try await UsageCounter.needsRecords(db, me: "here", since: 0))
        let visits = StatementVisits()
        await db.watch(visits)
        let needed = try await UsageCounter.needsRecords(db, me: "here", since: 101)
        await db.watch(nil)
        #expect(!needed)
        if visits.loops > 0 { #expect(visits.rows.values.reduce(0, +) < 128) }

        try await db.run("UPDATE usage_request SET at=101 WHERE key=8192")
        #expect(try await UsageCounter.needsRecords(db, me: "here", since: 101))
        #expect(try await !UsageCounter.needsRecords(db, me: "elsewhere", since: 101))
        try await db.run("INSERT INTO usage_told VALUES('thread',0,'who','org','record')")
        #expect(try await !UsageCounter.needsRecords(db, me: "here", since: 101))
    }

    @Test func manyRecentRequestsDoNotForceAScanForOneDesktopCopy() async throws {
        let m = try await UsageMac(), db = m.context.db
        try await m.engine.usageCounter().prepare()
        try await db.run("INSERT INTO usage_name(text) VALUES('here')")
        try await db.run("""
            WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM c WHERE n<1024)
            INSERT INTO usage_request SELECT n,100+n,0,0,0,id,id,0,0,0,0,0,0,0,0,1,0 FROM c,usage_name WHERE text='here'
            """)
        try await db.run("INSERT INTO usage_copy SELECT 1,id,1,0,0,1,1 FROM usage_name WHERE text='here'")
        let visits = StatementVisits()
        await db.watch(visits)
        let needed = try await UsageCounter.needsRecords(db, me: "here", since: 102)
        await db.watch(nil)
        #expect(!needed)
        if visits.loops > 0 { #expect(visits.rows.values.reduce(0, +) < 32) }
        #expect(try await UsageCounter.needsRecords(db, me: "here", since: 101))
    }

    @Test func replayLeavesTheRunAloneAndStillAcceptsEqualTimeCorrections() async throws {
        let m = try await UsageMac(), db = m.context.db
        try await m.engine.usageCounter().prepare()
        let store = await m.engine.usageCounter().store
        func save(_ model: String?, _ at: Double = 100) async throws {
            let item = UsageItem(key: 1, at: at, provider: .claude, model: model, project: nil, chat: "chat", run: "run", tokens: .init(output: 1))
            try await store.save([.init(items: [item], folder: "claude:default")], [], me: "one", signIns: .init())
        }
        try await save(nil)
        try await db.run("CREATE TEMP TABLE updates(model TEXT)")
        try await db.run("CREATE TEMP TRIGGER countUpdates AFTER UPDATE ON usage_run BEGIN INSERT INTO updates VALUES(new.model); END")
        try await save(nil)
        try await save("amber")
        try await save("amber")
        try await save("older", 99)
        let rows = try await db.run("SELECT model FROM updates")
        #expect(rows.count == 1 && rows.first?["model"]?.string == "amber")
        try await save(nil)
        #expect(try await db.run("SELECT 1 FROM usage_run WHERE model IS NULL").count == 1)
    }

    @Test func onePrunePerBatchAndFutureReadingsCannotMaskAValidReset() async throws {
        let m = try await UsageMac(), db = m.context.db
        try await m.engine.usageCounter().prepare()
        let store = await m.engine.usageCounter().store, now = Date().timeIntervalSince1970
        func read(_ time: Double, _ used: Double) -> UsageStore.Read {
            let limit = SeenLimit(primary: .init(usedPercent: used, windowDurationMins: 300, resetsAt: Int(now) + 600))
            return .init(items: [], folder: "codex:default", seen: ["codex": (time, limit)])
        }
        try await db.run("""
            WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM c WHERE n<64)
            INSERT INTO usage_seen_limit SELECT 'test','plan'||n,0,?,'{}' FROM c
            """, [.real(now)])
        try await db.run("INSERT INTO usage_seen_limit VALUES('test','expired',0,0,'{}')")
        let visits = StatementVisits(), batch = Array(repeating: read(now - 20, 20), count: 128)
        await db.watch(visits)
        try await store.save(batch, [], me: "one", signIns: .init())
        await db.watch(nil)
        if visits.loops > 0 { #expect(visits.rows["usage_seen_limit", default: 0] < 256) }
        #expect(try await db.run("SELECT 1 FROM usage_seen_limit WHERE name='expired'").isEmpty)
        try await store.save([read(now + UsageParser.slack + 3600, 80), read(now, 40)], [], me: "one", signIns: .init())
        let recent = try await db.run("SELECT at FROM usage_seen_limit WHERE name='codex'")
        #expect(recent.count == 1 && recent.first?["at"]?.double == now)
    }
}
