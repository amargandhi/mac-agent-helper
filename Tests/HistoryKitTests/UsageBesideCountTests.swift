import Foundation
import Testing
import HelperCore
@testable import HistoryKit

/// `MacAgentHelper usage` answers while chats are being counted: from what is added up, and from the requests of the hours that are not.
@Suite struct UsageBesideCountTests {
    @Test func hoursNotAddedUpYetAreReadFromTheirRequests() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T09:10:00.000Z", new: 100), reply("2", "2026-05-01T11:10:00.000Z", new: 10)]); try await m.count()
        var q = UsageQuery(.custom, from: at("2026-05-01T09:00:00Z"), to: at("2026-05-01T12:00:00Z"), zone: "UTC"); q.by = .model
        let before = try await m.report(q)
        // Another thousand in an hour that was added up, and one in an hour that never was. Nobody has added them up yet.
        try await m.context.db.transaction { d in
            try d.run("UPDATE usage_request SET new_input=new_input+1000 WHERE new_input=100")
            try d.run("INSERT INTO usage_request SELECT key+1,at+3600,provider,model,project,chat,run,account,mac,fast,band,7,0,0,0,0,0 FROM usage_request WHERE new_input=1100")
        }
        let after = try await m.report(q)
        #expect(after.adding == nil && after.total.tokens.newInput == before.total.tokens.newInput + 1007 && after.rows.first?.figures.tokens == after.total.tokens && after.total.requests == 3)
        #expect(after.bars.map(\.figures.tokens.newInput).reduce(0, +) == after.total.tokens.newInput)
        #expect(try await m.context.db.run("SELECT 1 x FROM usage_dirty").count == 2, "an answer writes nothing")
        try await m.engine.usageCounter().store.sumHours(me: "one"); let summed = try await m.report(q); #expect(summed.total.tokens == after.total.tokens && summed.rows.map(\.figures.tokens) == after.rows.map(\.figures.tokens))
    }
    @Test func tooManyToReadIsSaidToBePartial() async throws {
        let m = try await UsageMac()
        let line = reply("1", "2026-05-01T09:10:00.000Z", new: 100, more: #","speed":"steady""#)
            .replacingOccurrences(of: #""requestId""#, with: #""effort":"low","requestId""#)
        try m.write([line]); try await m.count()
        try await m.context.db.transaction { d in
            try d.run("WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM c WHERE n<\(UsageStore.mostRead + 1)) INSERT INTO usage_request SELECT 1000+n,at+7200+n*0.01,provider,model,project,chat,run,account,mac,fast,band,1,0,0,0,0,0 FROM usage_request CROSS JOIN c")
            try d.run("INSERT INTO usage_request SELECT 999,at+10800,provider,model,project,chat,run,account,mac,fast,band,5,0,0,0,0,0 FROM usage_request WHERE new_input=100")
        }
        let q = UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), to: at("2026-05-02T00:00:00Z"), zone: "UTC"), r = try await m.report(q)
        #expect(r.adding == 1 && r.total.tokens.newInput == 105, "the newest hour is read, the big one is said to be missing: \(r.total.tokens.newInput)")
        var by = q; by.by = .model
        let report = try await m.report(by), rows = try #require(report.rows.first?.variants)
        #expect(report.total == r.total && rows.first?.effort == "low" && rows.first?.fast == false)
        #expect(try Wire.decoder().decode(UsageReport.self, from: Wire.bytes(report)).adding == 1)
        // If an earlier sum exists for the busy hour, only that part has no settings.
        try await m.context.db.run("INSERT INTO usage_hour SELECT hour+7200,provider,model,project,account,mac,fast,band,requests,new_input,cache_read,write_5m,write_1h,output,thinking FROM usage_hour")
        let partial = try await m.report(by)
        #expect(partial.total.tokens.newInput == 205 && partial.rows.first?.variantsIncomplete == true)
        #expect(partial.rows.first?.variants?.last?.figures.tokens.newInput == 105)
        // What came from T3 Code in that hour is not in the total yet, so it is not said to be.
        try await m.context.db.run("INSERT INTO usage_t3 SELECT key,at,NULL,new_input+output FROM usage_request WHERE key>=1000 AND key<=1000+\(UsageStore.mostRead + 1) OR new_input=100")
        #expect(try await m.report(q).t3?.tokens == 105)
        try await m.engine.usageCounter().store.sumHours(me: "one"); let all = try await m.report(q); #expect(all.t3?.tokens == 105 + UsageStore.mostRead + 1); #expect(all.adding == nil && all.total.tokens.newInput == 105 + UsageStore.mostRead + 1)
    }
    @Test func nobodyWaitsForAWriter() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T09:10:00.000Z", new: 100)]); try await m.count(); _ = try await m.report()
        let db = m.context.db, busy = Task.detached { try await db.transaction { d in try d.run("UPDATE usage_request SET new_input=1"); Thread.sleep(forTimeInterval: 3) } }
        try await Task.sleep(for: .milliseconds(200)); let t = Date(), r = try await m.report()
        #expect(Date().timeIntervalSince(t) < 2 && r.total.tokens.newInput == 100, "what was there before it began"); try await busy.value; #expect(try await m.report().total.tokens.newInput == 1)
    }
    @Test func manyHoursAreAddedUpADayAtATime() async throws {
        let m = try await UsageMac(); try m.write((0..<30).map { reply("\($0)", "2026-05-\(String(format: "%02d", 1 + $0 / 24))T\(String(format: "%02d", $0 % 24)):10:00.000Z", new: 1) }); try await m.count()
        #expect(try await m.context.db.run("SELECT hour FROM usage_hour").count == 30); #expect(try await m.context.db.run("SELECT 1 x FROM usage_dirty").isEmpty)
        #expect(try await m.context.db.points("tokens/claude", from: .distantPast).count == 30)
    }
}
/// A line a second is read at once, and added up once a minute. An answer has it all the same.
@Suite struct LiveLinesTests {
    @Test func newLinesAreInTheAnswerBeforeTheyAreAddedUp() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T09:10:00.000Z", new: 100)]); try await m.count()
        let c = await m.engine.usageCounter(), roots = await m.engine.countedRoots(), path = m.chats.appending(path: "a.jsonl").path; let before = try await m.report().total.tokens.newInput
        for i in 0..<3 { try m.append(reply("n\(i)", "2026-05-01T10:1\(i):00.000Z", new: 10) + "\n"); try await c.changed([#require(UsageFiles.one(path, roots))]) }
        #expect(try await m.report().total.tokens.newInput == before + 30)
        #expect(try await m.context.db.run("SELECT 1 x FROM usage_dirty").count == 1, "the hour that goes on waits for the next minute"); try await m.count(); #expect(try await m.context.db.run("SELECT 1 x FROM usage_dirty").isEmpty)
        #expect(try await m.report().total.tokens.newInput == before + 30)
    }
}
