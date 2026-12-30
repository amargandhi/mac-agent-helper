import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct ChangeCorrectionCacheTests {
    private let f: Fixture
    private var db: Database { f.context.db }
    private var today: Int64 { Int64(f.date.timeIntervalSince1970 / 86400) }

    init() async throws {
        f = try Fixture()
        try await f.engine.prepare()
        try await db.run("INSERT INTO usage_name VALUES(101,'claude'),(102,'claude-opus-5-6'),(103,'claude-opus-5-5')")
    }

    private func insert(_ key: Int64, seconds: Double, input: Int64) async throws {
        try await db.run("INSERT INTO usage_request VALUES(?,?,101,102,0,1,1,0,0,0,0,?,0,0,0,100,0)",
                         [.int(key), .real(f.date.timeIntervalSince1970 + seconds), .int(input)])
    }

    private func report(limit: Double = 5) async throws -> ChangeReport {
        let result = try await f.engine.change(ChangeAsk(model: "claude-opus-5-6"), now: f.date, limit: limit)
        return try #require(result)
    }

    @Test func equalCountCorrectionAndNextDaysLag() async throws {
        try await insert(1, seconds: -10, input: 30_000)
        try await insert(2, seconds: 0, input: 32_000)
        let original = try await report()
        #expect(original.after.readWhole)
        try await db.run("UPDATE usage_request SET output=40,new_input=31000 WHERE key=1")
        let revision = try await db.get("change.revision")
        #expect(revision == "2")
        try await db.run("UPDATE usage_request SET output=40 WHERE key=1")
        #expect(try await db.get("change.revision") == revision)
        let pending = try await report(limit: 0)
        #expect(!pending.after.readWhole && pending.before.readWhole)
        #expect(pending.choices.isEmpty && pending.after.firstSize == nil)
        let corrected = try await report()
        #expect(corrected.after.readWhole && corrected.after.firstSize == 31_000)
        #expect(corrected.choices.first?.weightedAfter == 31_850)
        let rows = try await db.run("SELECT output,added FROM change_sum ORDER BY day")
        #expect(rows.first?["output"]?.double == 40)
        #expect(rows.last?["added"]?.double == 1000)
        #expect(try await report(limit: 0) == corrected)
    }

    @Test func moveInvalidatesOnlyBothDaysAndTheirSuccessors() async throws {
        try await insert(1, seconds: -4 * 86400, input: 30)
        _ = try await report()
        try await db.run("UPDATE usage_request SET at=at+2*86400 WHERE key=1")
        let rows = try await db.run("SELECT day FROM change_day WHERE day>=?-5 ORDER BY day", [.int(today)])
        #expect(rows.compactMap { $0["day"]?.int } == [today - 5, today])
        let result = try await report()
        #expect(result.after.requests == 1 && result.after.readWhole)
        #expect(try await db.run("SELECT day FROM change_sum").first?["day"]?.int == today - 2)
    }

    @Test(arguments: [false, true]) func withdrawalAndReplacementInOneTransaction(knownProvider: Bool) async throws {
        // Keep the original model’s provider known outside the comparison period in one case.
        // When the last evidence disappears, a similarly named model cannot establish ownership.
        if knownProvider { try await insert(3, seconds: -365 * 86400, input: 20) }
        try await insert(1, seconds: -100, input: 900)
        _ = try await report()
        let at = f.date.timeIntervalSince1970 - 10
        try await db.transaction { d in
            try d.run("DELETE FROM usage_request WHERE key=1")
            try d.run("INSERT INTO usage_request VALUES(2,?,101,103,0,1,1,0,0,0,0,30,0,0,0,40,0)", [.real(at)])
        }
        let result = try await report()
        #expect(result.after.requests == 0 && result.after.firstSize == nil)
        if knownProvider {
            #expect(result.choices.map(\.model) == ["claude-opus-5-5"])
        } else {
            #expect(result.provider.isEmpty && result.choices.isEmpty)
        }
        let replacement = try await f.engine.change(ChangeAsk(model: "claude-opus-5-5"), now: f.date, limit: 5)
        #expect(replacement?.choices.map(\.model) == ["claude-opus-5-5"])
        #expect(replacement?.after.requests == 1)
        try await db.run("DELETE FROM usage_request")
        #expect(try await report(limit: 0).after.readWhole == false)
        #expect(try await report().choices.isEmpty)
    }

    @Test func earlierRequestAfterAGapChangesWhichStepWasFirst() async throws {
        try await insert(1, seconds: 0, input: 500)
        #expect(try await report().after.firstSize == 500)
        try await insert(2, seconds: -3 * 86400, input: 100)
        #expect(try await report().after.firstSize == 100)
        try await db.run("DELETE FROM usage_request WHERE key=2")
        #expect(try await report().after.firstSize == 500)
    }

    @Test func warmComparisonDoesNotRecountTheRequests() async throws {
        try await db.run("""
            WITH RECURSIVE steps(k) AS (VALUES(1) UNION ALL SELECT k+1 FROM steps WHERE k<1000)
            INSERT INTO usage_request SELECT k,?-k,101,102,0,1,1,0,0,0,0,k,0,0,0,100,0 FROM steps
            """, [.real(f.date.timeIntervalSince1970)])
        let first = try await report()
        #expect(first.after.requests == 1000)
        let reader = try await f.engine.usageCounter().store.side.open(db)
        let writes = StatementVisits(), reads = StatementVisits()
        await db.watch(writes)
        await reader.watch(reads)
        let warm = try await report()
        await db.watch(nil)
        await reader.watch(nil)
        #expect(warm == first)
        try #require(writes.loops > 0 && reads.loops > 0)
        let visited = [writes, reads].flatMap { $0.rows }.filter { $0.key.hasPrefix("usage_request") }
        #expect(visited.reduce(0) { $0 + $1.value } < 20)
    }

    @Test func upgradeDoesNotTrustOldCounts() async throws {
        try await insert(1, seconds: 0, input: 10)
        try await db.run("CREATE TABLE change_day(day INTEGER PRIMARY KEY, n INTEGER NOT NULL)")
        try await db.run("INSERT INTO change_day VALUES(?,1)", [.int(today)])
        #expect(try await report(limit: 0).after.readWhole == false)
        #expect(try await report().after.requests == 1)
    }
}
