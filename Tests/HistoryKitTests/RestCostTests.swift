import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// What the helper asks its database every minute or every few minutes must not cost more with every chat there is.
@Suite struct RestCostTests {
    private static let modified = Date().timeIntervalSince1970 - 40 * 86400
    private func fill(_ db: Database) async throws {
        try await db.transaction { db in
            for i in 0..<60 {
                let size = i % 7 == 0 ? -1 : i % 11 == 0 ? -2 : 1000 + i
                try db.run("INSERT INTO usage_file VALUES(?,?,?,?)", [.text("/made-up/\(i).jsonl"), .int(Int64(size)), .real(Self.modified + Double(i)), .blob(Data(repeating: 32, count: 3000))])
                try db.run("INSERT INTO history_files VALUES(?,?,?,?,?)", [.text("/made-up/\(i).jsonl"), .int(Int64(size)), .real(Self.modified + Double(i)), .int(i % 5 == 0 ? 0 : 1), .blob(Data(repeating: 32, count: 3000))])
                if i % 4 == 0 { try db.run("INSERT INTO run_again VALUES(?,?)", [.text("/made-up/\(i).jsonl"), .real(Self.modified)]) }
            }
            try db.run("INSERT INTO run_again VALUES('/made-up/gone.jsonl',1)")
        }
    }
    @Test func theBacklogCountsWhatItCounted() async throws {
        let m = try await UsageMac(); _ = await m.engine.countedRoots(); let c = UsageCounter(db: m.context.db, me: m.id, title: m.id, home: m.home); try await c.prepare(); try await fill(m.context.db)
        let slow = try await m.context.db.run("""
            SELECT (SELECT count(*) FROM usage_file u WHERE size>=0 AND NOT EXISTS (SELECT 1 FROM run_again a WHERE a.path=u.path)) counted, (SELECT count(*) FROM history_files WHERE complete=1) searchable
            """)[0]
        var cover = UsageCoverage.Mac(id: m.id, title: m.id); cover.files = 60
        let b = try await m.context.db.reading { [cover] db in try HistoryEngine.backlog(cover, "[]", db, roots: [], failed: []) }
        #expect(Int64(b.counted) == slow["counted"]?.int); #expect(Int64(b.searchable) == slow["searchable"]?.int); #expect(b.counted > 0)
    }
    @Test(arguments: ["SELECT count(*) FROM usage_file", "SELECT count(*) FROM usage_file WHERE size<0", "SELECT count(*) FROM history_files", "SELECT count(*) FROM history_files WHERE complete IS NOT 1",
                      "SELECT path FROM usage_file WHERE path IN (SELECT path FROM usage_file WHERE path LIKE '%/x/%') AND size>=0"])
    func theseReadNoWholeTable(_ sql: String) async throws {
        let m = try await UsageMac(); let c = UsageCounter(db: m.context.db, me: m.id, title: m.id, home: m.home); try await c.prepare()
        let plan = try await m.context.db.run("EXPLAIN QUERY PLAN " + sql).compactMap { $0["detail"]?.string }
        #expect(!plan.isEmpty); #expect(!plan.contains { $0.hasPrefix("SCAN") && !$0.contains(" USING ") }, "\(plan)")
    }
    @Test func aChatJustWrittenToIsFoundFromWhatTheCounterKnows() async throws {
        let m = try await UsageMac(), day = 86400.0
        for (i, age) in [600, 3 * day].enumerated() { let t = Date(timeIntervalSinceNow: -age); try m.write([reply("k\(i)", t.ISO8601Format(), session: "k\(i)")], "k\(i).jsonl"); try m.date("k\(i).jsonl", t) }
        _ = await m.engine.countUsage(deadline: 20)
        let known = try #require(await m.engine.usageCounter().recent(since: Date().timeIntervalSince1970 - day)); #expect(known.contains("k0.jsonl")); #expect(!known.contains("k1.jsonl"))
        #expect(try await m.engine.notRead().map(\.url.lastPathComponent) == ["k0.jsonl"])
        // Something was cleared since: what the counter knew is not used, and the table says the same.
        try await m.context.db.set("records.change", "test"); #expect(await m.engine.usageCounter().recent(since: 0) == nil); #expect(try await m.engine.notRead().count == 1)
    }
    /// A crowded Mac may give background work no processor for many minutes. New lines that wait for the count must not wait with it.
    @Test func theCountIsRaisedWhenNewLinesWaitForIt() async throws {
        final class Gate: @unchecked Sendable {
            private let lock = NSLock(); private var ranks: [TaskPriority] = []; let go = DispatchSemaphore(value: 0), began = DispatchSemaphore(value: 0)
            func pass() { let first = lock.withLock { ranks.append(Task.currentPriority); return ranks.count == 1 }; if first { began.signal(); go.wait() } }
            var seen: [TaskPriority] { lock.withLock { ranks } }
        }
        let m = try await UsageMac(), gate = Gate(), steady = Steady { gate.pass() }
        for i in 1...3 { try m.write([reply("r\(i)", "2026-05-0\(i)T10:00:00Z", session: "s\(i)")], "\(i).jsonl"); try m.date("\(i).jsonl", at("2026-05-0\(i)T11:00:00Z")) }
        let c = UsageCounter(db: m.context.db, me: m.id, title: m.id, home: m.home, steady: steady, patience: 0.05), roots = await m.engine.countedRoots()
        let work = Task.detached(priority: .background) { try await c.count(roots, until: ProcessInfo.processInfo.systemUptime + 60, rest: 0) }; c.old.follow(work)
        await withCheckedContinuation { k in DispatchQueue.global().async { gate.began.wait(); k.resume() } }
        #expect(gate.seen == [.background])
        try m.write([reply("new", "2026-05-04T10:00:00Z", session: "s4")], "4.jsonl")
        let new = UsageFiles.list(roots[0]).files.filter { $0.file.url.lastPathComponent == "4.jsonl" }; #expect(new.count == 1)
        try await c.changed(new); try await Task.sleep(for: .milliseconds(400)); gate.go.signal()
        await withCheckedContinuation { k in DispatchQueue.global().async { Task { _ = await work.result; k.resume() } } }
        #expect(gate.seen.count > 2); #expect(gate.seen.dropFirst().allSatisfy { $0 >= .utility }, "\(gate.seen)"); #expect(try await m.report().total.requests == 4)
    }
}
