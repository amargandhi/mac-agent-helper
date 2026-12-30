#if !DEBUG
import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// The questions the app and agents ask most, on made-up figures of the size of a real Mac: 840,000 requests in 120 days, 20,000 runs, three Macs.
/// Measurements, not checks: swift test -c release -Xswiftc -enable-testing --filter AccountsSpeedTests
@Suite(.serialized) struct AccountsSpeedTests {
    @Test func theQuestionsAskedMost() async throws {
        let m = try await UsageMac("pro"), db = m.context.db; try await m.count(); let now = Date(), start = now.timeIntervalSince1970 - 120 * 86400
        try await db.transaction { d in
            try d.run("WITH RECURSIVE c(n) AS (SELECT 10 UNION ALL SELECT n+1 FROM c WHERE n<20999) INSERT INTO usage_name SELECT n,CASE n WHEN 10 THEN 'claude' WHEN 11 THEN 'codex' WHEN 12 THEN 'pro' WHEN 13 THEN 'air' WHEN 14 THEN 'mini' ELSE 'name'||n END FROM c")
            // A run is 42 requests a minute apart. One in thirty chats is here as a copy of another Mac's.
            try d.run("""
                WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM c WHERE n<840000) INSERT INTO usage_request(key,at,provider,model,project,chat,run,account,mac,fast,band,new_input,cache_read,write_5m,write_1h,output,thinking)
                SELECT (n*2654435761)%4611686018427387903,?1+(n/42)*518.4+(n%42)*60,10+(n/42)%2,20+(n/42)%9,40+(n/42)%60,1000+(n/42)%7000,1000+n/42,30+(n/42)%5,12+iif((n/42)%10<7,0,1+(n/42)%2),0,0,40,190000,2000,0,900,100 FROM c
                """, [.real(start)])
            try d.run("INSERT INTO usage_copy SELECT key,mac,1,0,account,iif(mac=12,rowid,0),0 FROM usage_request")
            try d.run("INSERT INTO usage_copy SELECT key,12,1,0,account,key,0 FROM usage_request WHERE mac<>12 AND run%30=0")
            try d.run("INSERT INTO history_runs(id,tool,project,title,started,ended,last_seen,path) SELECT n.text,'claude','Park','Title',min(r.at),max(r.at),max(r.at),'/made/up/'||r.run FROM usage_request r JOIN usage_name n ON n.id=r.run WHERE r.mac=12 GROUP BY r.run")
        }
        let store = await m.engine.usageCounter().store; try await store.sumHours(me: "pro")
        while await m.engine.joinRuns(nil, deadline: 240) {}
        // Forty agents have just written.
        try await db.run("INSERT INTO usage_request(key,at,provider,model,project,chat,run,account,mac,fast,band,new_input,cache_read,write_5m,write_1h,output,thinking) SELECT key+1,?-key%100,provider,model,project,chat,run,account,12,0,0,40,190000,2000,0,900,100 FROM usage_request WHERE run>20900 GROUP BY run", [.real(now.timeIntervalSince1970 - 5)])
        print("SPEED runs to join again: \(try await db.run("SELECT count(*) n FROM run_dirty").first?["n"]?.int ?? 0), requests \(try await db.run("SELECT count(*) n FROM usage_request").first?["n"]?.int ?? 0)")
        for (name, range, by) in [("30 days", UsageRange.days30, UsageGroup?.none), ("90 days", .days90, nil), ("30 days by account", .days30, .account), ("30 days by project", .days30, .project), ("30 days by chat", .days30, .chat)] {
            var q = UsageQuery(range, zone: "UTC"); q.by = by; var words = ""
            try await HistorySpeedTests.time("usage \(name)", 7) { let r = try await m.report(q, now: now); words = "\(r.total.tokens.total) \(r.total.chats ?? 0) \(r.previous?.figures.chats ?? 0) " + r.rows.map { "\($0.id)|\($0.figures.tokens.total)|\($0.figures.requests)" }.joined(separator: "\n") }
            print("SPEED   says \(Text.shortHash(words))")
        }
        var page = RunPage(runs: [], total: 0, inputTokens: 0, outputTokens: 0, next: nil), words = ""
        try await HistorySpeedTests.time("runs of 30 days", 7) { page = try await m.engine.runPage(from: now.addingTimeInterval(-30 * 86400), after: nil, limit: 500) }
        words = page.runs.map { "\($0.id) \($0.inputTokens) \($0.outputTokens)" }.joined(separator: "\n"); print("SPEED   says \(page.total) \(page.inputTokens) \(page.outputTokens) \(page.copied ?? 0) \(Text.shortHash(words))")
        // The engine joins what is new first, so the store is asked by itself, with the forty still waiting.
        let q = UsageQuery(.days30, by: .app, zone: "UTC"); var r: UsageReport?
        try await HistorySpeedTests.time("usage 30 days by app, forty runs waiting", 3) { r = try await store.report(q, me: "pro", prices: nil, now: now) { _ in UsageCoverage([]) } }
        print("SPEED   says \(r!.total.tokens.total) \(r!.rows.count)")
    }
}
#endif
