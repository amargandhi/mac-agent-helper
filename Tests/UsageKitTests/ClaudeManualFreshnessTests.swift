import Foundation
import Testing
import HelperCore
@testable import UsageKit

struct ClaudeManualFreshnessTests {
    private let rig = EngineTests()

    private func history(_ db: Database) async throws {
        try await db.run("CREATE TABLE usage_name(id INTEGER PRIMARY KEY,text TEXT UNIQUE)")
        try await db.run("INSERT INTO usage_name VALUES(0,''),(1,'claude'),(2,?)", [.text(rig.who.id)])
        try await db.run("CREATE TABLE usage_request(at REAL,chat INTEGER,provider INTEGER,account INTEGER)")
        try await db.run("CREATE INDEX usage_request_at ON usage_request(at,chat)")
    }

    private func attempts(_ db: Database, count: Int) async throws {
        try await db.run("""
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<?)
            INSERT INTO sample(at,series,value,src) SELECT ?-i*60,?,NULL,'failed' FROM n
            """, [.int(Int64(count)), .real(rig.clock.now.timeIntervalSince1970), .text(UsageStore.series(rig.who.id, "5h"))])
    }

    @Test func aFullDayExpiresWithoutNewChatActivity() async throws {
        let p = FakeProbe(rig.who, rig.read(73)), (engine, context) = try rig.engine([p])
        try await history(context.db)
        try await attempts(context.db, count: 95)
        let first = try #require(await engine.accounts(fresh: true).first)
        rig.clock.pass(61)
        _ = await engine.accounts(fresh: true)
        #expect(p.asked == 1)
        rig.clock.pass(46 * 3600 - 61)
        p.set(rig.read(8))
        let answer = try #require(await engine.accounts(fresh: true).first)
        #expect(first.limits.at == rig.clock.now - 46 * 3600)
        #expect(answer.limits.at == rig.clock.now && answer.limits.state == .live)
        #expect(answer.limits.value?.first?.usedPercent == 8)
        _ = await engine.accounts(fresh: true)
        #expect(p.asked == 2)
    }

    @Test func aLiveReadAfterTheResetAlsoRechecksTheAllowance() async throws {
        let p = FakeProbe(rig.who, rig.read(73, resetIn: 600)), (engine, context) = try rig.engine([p])
        try await history(context.db)
        try await attempts(context.db, count: 95)
        _ = await engine.accounts(fresh: true)
        rig.clock.pass(700)
        #expect(await engine.askUsed() == false)
        rig.clock.pass(46 * 3600 - 700)
        p.set(rig.read(3))
        #expect(await engine.askUsed())
        let latest = try #require(try await UsageStore(db: context.db).all().first)
        #expect(p.asked == 2 && latest.readAt == rig.clock.now && latest.windows.first?.usedPercent == 3)
    }

    @Test func samplesAloneCanFillTheDayAndTheOldestExpiresExactlyOnTime() async throws {
        let p = FakeProbe(rig.who, rig.read(33, resetIn: 200_000)), (engine, context) = try rig.engine([p])
        try await history(context.db)
        _ = await engine.accounts(fresh: true)
        try await attempts(context.db, count: 95)
        let series = UsageStore.series(rig.who.id, "5h")
        try await context.db.record(series, 5, at: rig.clock.now - 10, src: SeenLimits.source)
        try await context.db.record(series, 5, at: rig.clock.now + 90_000, src: "test")
        rig.clock.pass(86_400 - 95 * 60 - 1)
        let blocked = try #require(await engine.accounts(fresh: true).first)
        #expect(p.asked == 1 && blocked.limits.state == .lastKnown)
        rig.clock.pass(1)
        p.set(.refused(Refusal.claude, after: 3600))
        _ = await engine.accounts(fresh: true)
        #expect(p.asked == 2)
        rig.clock.pass(3599)
        p.set(rig.read(4))
        let held = try #require(await engine.accounts(fresh: true).first)
        #expect(p.asked == 2 && held.limits.at == blocked.limits.at)
        #expect(held.limits.why?.contains(Refusal.claude) == true)
        rig.clock.pass(1)
        let recovered = try #require(await engine.accounts(fresh: true).first)
        #expect(p.asked == 3 && recovered.limits.value?.first?.usedPercent == 4)
    }

    @Test func refreshingAfterWorkOnlyCountsRequestsAroundTheNewReading() async throws {
        let p = FakeProbe(rig.who, rig.read(75)), (engine, context) = try rig.engine([p])
        try await history(context.db)
        _ = await engine.accounts(fresh: true)
        rig.clock.pass(46 * 3600)
        try await context.db.run("""
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<12000)
            INSERT INTO usage_request SELECT ?-i*10,1,1,2 FROM n
            """, [.real(rig.clock.now.timeIntervalSince1970)])
        p.set(rig.read(7))
        let visits = StatementVisits()
        await context.db.watch(visits)
        let accounts = await engine.accounts(fresh: true)
        await context.db.watch(nil)
        #expect(accounts.first?.limits.value?.first?.usedPercent == 7 && p.asked == 2)
        let rows = try #require(visits.rows["usage_request_at"])
        #expect(rows < 100, "The last ten minutes and index lookups took \(rows) visits")
    }

    @Test func sharedPlaceholdersDoNotMaskFiguresInTheSameAnswer() throws {
        let text = #"""
        {"response":{"response":{"rate_limits_available":true,"rate_limits":{
            "limits":[{"kind":"session","percent":null},{"kind":"weekly_all","percent":null}],
            "five_hour":{"utilization":9,"utilization_precise":8.7,"resets_at":"2027-01-02T07:00:00Z"},
            "seven_day":{"utilization":0}
        }}}}
        """#
        let reply = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        guard case .read(let windows, _, _) = ClaudeProbe.limits(fromControl: reply) else {
            Issue.record("Claude supplied both shared figures")
            return
        }
        #expect(windows.map(\.id) == ["5h", "week"])
        #expect(windows.map(\.usedPercent) == [8.7, 0])
        #expect(windows.first?.resetsAt != nil)
    }

    @Test func neverBorrowADifferentPeriodOrReplaceAReportedFigure() {
        let windows = ClaudeLimits.windows([
            "limits": [["kind": "session", "resets_at": "2027-01-02T07:00:00Z"], ["kind": "weekly_all", "percent": 30]],
            "five_hour": ["utilization": 12, "resets_at": "2027-01-01T07:00:00Z"],
            "seven_day": ["utilization": 0]
        ])
        #expect(windows.map(\.usedPercent) == [nil, 30])
        let invalid = ClaudeLimits.windows(["limits": [["kind": "session"]], "five_hour": ["utilization": false]])
        #expect(invalid.first?.usedPercent == nil)
        let scoped = ClaudeLimits.windows(["limits": [["kind": "session", "scope": ["surface": "Web"]]], "five_hour": ["utilization": 32]])
        #expect(scoped.first?.usedPercent == nil)
    }
}
