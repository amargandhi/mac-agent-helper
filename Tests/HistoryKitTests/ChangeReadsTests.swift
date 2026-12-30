import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct ChangeReadsTests {
    private let f: Fixture
    private var db: Database { f.context.db }
    private let model = "claude-opus-5-6"
    init() async throws {
        f = try Fixture(); try await f.engine.prepare()
        try await db.run("INSERT INTO usage_name VALUES(101,'claude'),(102,'claude-opus-5-6'),(103,'claude-opus-5-5'),(104,'codex'),(105,'claude-opus-4')")
    }
    private func date(_ day: Int) -> Date { f.date.addingTimeInterval(Double(day)*86400) }
    private func report(_ ask: ChangeAsk? = nil, limit: Double = 5) async throws -> ChangeReport {
        let result = try await f.engine.change(ask ?? ChangeAsk(model: model), now: f.date, limit: limit)
        return try #require(result)
    }
    private func history(output: Int = 160, prior: Int = 102, before: Int = 24, after: Int = 24) async throws {
        let t = f.date.timeIntervalSince1970
        try await db.atomically { db in
            for week in 0...8 {
                for i in 0..<(week == 0 ? after : before) {
                    let run = Int64(1000 + week*100 + i), at = t - Double(week*7 + i%7)*86400
                    try db.run("INSERT INTO usage_request VALUES(NULL,?1,101,?2,0,?3,?3,0,0,0,0,0,0,0,0,?4,0)",
                               [.real(at), .int(Int64(week == 0 ? 102 : prior)), .int(run), .int(Int64(week == 0 ? output : 100))])
                    try db.run("INSERT INTO usage_run(run,at,effort,version) VALUES(?,?,'high',?)",
                               [.int(run), .real(at), .text(week == 0 ? "2" : "1")])
                }
            }
        }
    }
    private func request(_ seconds: Double, _ input: Int64, run: Int64 = 1, chat: Int64 = 1, read: Int64 = 0) async throws {
        try await db.run("INSERT INTO usage_request VALUES(NULL,?,101,102,0,?,?,0,0,0,0,?,?,0,0,100,0)",
                         [.real(f.date.timeIntervalSince1970 + seconds), .int(chat), .int(run), .int(input), .int(read)])
    }

    @Test func rise() async throws {
        try await history()
        let r = try await report()
        #expect(r.after.chats == 24 && r.before.chats == 24)
        #expect(r.before.readWhole && r.after.readWhole && r.day == date(-6))
        for measure in [ChangeMeasure.output,.step] {
            let x = try #require(r.measures.first { $0.measure == measure })
            #expect(x.code == .more && x.driftSource == "history")
            #expect(abs((x.ratio ?? 0)-1.6) < 1e-9)
        }
        #expect(r.beside.contains { $0.kind == "version" && $0.value == "2" && $0.day == date(-6) })
    }

    @Test func quiet() async throws {
        try await history(output: 100)
        let r = try await report()
        #expect(r.measures.first { $0.measure == .step }?.code == .noChangeSeen)
        #expect(r.day == nil)
    }

    @Test(arguments: ["effort","speed"])
    func choiceMix(_ kind: String) async throws {
        try await history(output: 100, before: 80, after: 80)
        try await db.run("UPDATE usage_request SET chat=run+10000")
        let dear = "run%100 < CASE WHEN run<1100 THEN 60 ELSE 20 END"
        try await db.run("UPDATE usage_request SET output=300 WHERE \(dear)")
        if kind == "effort" { try await db.run("UPDATE usage_run SET effort='xhigh' WHERE \(dear)") }
        else { try await db.run("UPDATE usage_request SET fast=2 WHERE \(dear)") }
        let r = try await report(), p = try #require(r.parts)
        let step = try #require(r.measures.first { $0.measure == .step })
        #expect(step.code == .noChangeSeen && step.ratio == 1 && step.effort == "known")
        let task = try #require(r.measures.first { $0.measure == .task })
        #expect(task.code == .noChangeSeen && task.ratio == 1)
        #expect(p.sameCase == 1 && p.model == 1 && p.mix == 1)
        #expect((kind == "effort" ? p.effort : p.speed) > 1)
        #expect((kind == "effort" ? p.speed : p.effort) == 1)
        #expect(r.beside.contains { $0.kind == kind && $0.shareBefore == 0.25 && $0.shareAfter == 0.75 })
        #expect(r.choices.map(\.stepsBefore) == (kind == "effort" ? [60,20] : [20,60]))
    }

    @Test func otherFamily() async throws {
        try await history(output: 100)
        let base = try await report()
        try await db.run("INSERT INTO usage_name VALUES(106,'claude-sonnet-5')")
        try await db.run("""
            INSERT INTO usage_request SELECT NULL,at,101,106,0,run+j,run+j,0,0,1,0,0,0,0,0,500,0
            FROM usage_run CROSS JOIN (SELECT 2000 j UNION ALL SELECT 4000 UNION ALL SELECT 6000)
            WHERE run<1100 OR j=2000
            """)
        let r = try await report(), p = try #require(r.providerParts)
        #expect(r.measures == base.measures && r.parts == base.parts && r.beside == base.beside)
        #expect(r.before == base.before && r.after == base.after)
        #expect(p.model > 1 && p.sameCase == 1)
        let c = try #require(r.choices.first)
        #expect(c.model == "claude-sonnet-5" && c.effort == nil && c.speed == "fast")
        #expect(c.stepsBefore == 24 && c.stepsAfter == 72 && c.weightedAfter == 2500)
    }

    @Test func knownEffortFirst() async throws {
        try await history(output: 100, before: 50, after: 50)
        try await db.run("UPDATE usage_run SET effort=NULL WHERE run%100<30")
        try await db.run("UPDATE usage_request SET output=1000 WHERE run<1030")
        let r = try await report(), step = try #require(r.measures.first { $0.measure == .step })
        #expect(r.after.noEffort == 0.6 && r.choices.contains { $0.effort == nil })
        #expect(step.effort == "known" && step.chatsAfter == 20 && step.code == .noChangeSeen && step.ratio == 1)
    }

    @Test func fallbackKeepsEffortsApart() async throws {
        try await history(output: 100, before: 50, after: 50)
        try await db.run("UPDATE usage_run SET effort=NULL WHERE run%100 >= CASE WHEN run<1100 THEN 5 ELSE 30 END")
        try await db.run("UPDATE usage_request SET output=500 WHERE run IN (SELECT run FROM usage_run WHERE effort IS NULL)")
        let r = try await report(), step = try #require(r.measures.first { $0.measure == .step })
        #expect(step.effort == "with_unknown" && step.code == .noChangeSeen && step.ratio == 1)
        #expect(step.chatsBefore == 50 && step.chatsAfter == 50)
    }

    @Test func unknownEffort() async throws {
        try await history()
        try await db.run("UPDATE usage_run SET effort=NULL")
        let r = try await report(), step = try #require(r.measures.first { $0.measure == .step })
        #expect(step.effort == "with_unknown" && step.code == .more && step.driftSource == "history")
        #expect(r.choices.count == 1 && r.choices.first?.effort == nil)
    }

    @Test func speedKeepsLag() async throws {
        try await request(-20, 1000)
        try await request(-10, 2000)
        try await request(-5, 3000)
        try await db.run("UPDATE usage_request SET fast=new_input WHERE new_input>1000")
        let r = try await report()
        #expect(r.choices.map(\.stepsAfter) == [2,1])
        let rows = try await db.run("SELECT later,added FROM change_sum WHERE fast=1")
        #expect(rows.count == 1 && rows.first?["later"]?.int == 2 && rows.first?["added"]?.double == 2000)
    }

    @Test func familyAndRoute() async throws {
        try await history(prior: 103)
        try await db.run("CREATE TABLE IF NOT EXISTS run_route(run INTEGER,at REAL,app TEXT)")
        try await db.run("INSERT INTO run_route(run,at,app) SELECT run,at,'old' FROM usage_run")
        try await db.run("INSERT INTO run_route(run,at,app) SELECT run,at+1,'new' FROM usage_run WHERE run<1100")
        try await db.run("INSERT INTO usage_request SELECT NULL,at,104,105,0,run,run,0,0,0,0,0,0,0,0,10,0 FROM usage_run WHERE run>=1100")
        let r = try await report()
        #expect(r.before.model == "claude-opus-5-5" && r.before.chats == 24)
        #expect(r.beside.contains { $0.kind == "model" && $0.value == model && $0.day == date(-6) })
        #expect(r.beside.contains { $0.kind == "app" && $0.value == "new" && $0.shareAfter == 1 })
        let explicit = try await report(ChangeAsk(model: model, beforeModel: model))
        #expect(explicit.before.requests == 0 && explicit.before.noEffort == nil)
    }

    @Test func anotherAppIsMixNotACase() async throws {
        try await history(output: 100)
        try await db.run("CREATE TABLE IF NOT EXISTS run_route(run INTEGER,at REAL,app TEXT)")
        try await db.run("INSERT INTO run_route(run,at,app) SELECT run,at,CASE WHEN run<1100 THEN 'new' ELSE 'old' END FROM usage_run")
        let r = try await report(), step = try #require(r.measures.first { $0.measure == .step })
        #expect(step.code == .noChangeSeen && step.sameCases == 1 && step.driftSource == "history")
        #expect(r.beside.contains { $0.kind == "app" && $0.value == "new" && $0.shareAfter == 1 })
    }

    @Test func fewAndUnread() async throws {
        try await history(before: 9, after: 9)
        let pending = try await report(limit: 0)
        #expect(!pending.before.readWhole && !pending.after.readWhole)
        let r = try await report()
        #expect(r.measures.allSatisfy { $0.code == .notEnoughRead && $0.ratio == nil })
        let cached = try await report(limit: 0)
        #expect(cached == r)
        #expect(try await f.engine.change(ChangeAsk(model: "absent"), now: f.date, limit: 0) == nil)
    }

    @Test func lateAcrossMidnight() async throws {
        try await request(0, 32_000)
        let first = try await report()
        #expect(first.after.firstSize == 32_000 && first.after.noEffort == 1)
        try await request(-10, 30_000)
        let pending = try await report(limit: 0)
        #expect(!pending.after.readWhole)
        let again = try await report()
        #expect(again.after.requests == 2 && again.after.firstSize == 30_000)
        let rows = try await db.run("SELECT later,added,first FROM change_sum ORDER BY day DESC")
        let last = try #require(rows.first)
        #expect(last["later"]?.int == 1 && last["added"]?.double == 2000 && last["first"]?.int == nil)
        try await request(-5, 31_000)
        let updated = try await report()
        #expect(updated.after.requests == 3)
        let counts = try await db.run("SELECT n FROM change_day ORDER BY day DESC LIMIT 2")
        #expect(counts.compactMap { $0["n"]?.int } == [1,2])
    }

    @Test func warmLoss() async throws {
        try await request(-5000, 30_000)
        try await request(-500, 30_000)
        try await request(-400, 30_000)
        try await request(-300, 5000, read: 25_000)
        try await request(-200, 5000)
        let r = try await report()
        #expect(r.after.shortened == 200)
        #expect(r.after.lostCache == 1000.0/3)
    }

    @Test func notes() async throws {
        try await history()
        let notes = try await f.engine.noteChanges(now: f.date)
        #expect(notes.map(\.measure) == [.output,.step])
        #expect(try await f.engine.noteChanges(now: f.date).isEmpty)
        #expect(try await f.engine.noteChanges(now: date(1)).isEmpty)
        #expect(try await db.get("change_checked") == String(Int(date(1).timeIntervalSince1970/86400)))
        let r = try await report()
        #expect(Set(r.noted) == Set(notes))
    }

    @Test func offer() async throws {
        let offer = try #require(LimitOffer.known.first)
        try await db.run("INSERT INTO usage_request VALUES(NULL,?,101,102,0,1,1,0,0,0,0,0,0,0,0,10,0)", [.real(offer.from.timeIntervalSince1970)])
        let r = try await f.engine.change(ChangeAsk(model: model), now: offer.from, limit: 5)
        #expect(r?.beside.contains { $0.kind == "offer_start" && $0.value == offer.id } == true)
    }

    @Test func moreChats() async throws {
        try await history(output: 100, after: 48)
        let r = try await report(), parts = try #require(r.parts)
        #expect(parts.requests == 2 && parts.sameCase == 1)
    }

    @Test func tasksStartOnTheirSide() async throws {
        for i in Int64(1)...12 {
            try await request(-8*86400, 500, run: 100+i, chat: i)
            try await request(-86400, 100_000, run: 100+i, chat: i)
            try await request(-86400, 500, run: 200+i, chat: i)
            try await request(0, 500, run: 200+i, chat: i)
            try await request(0, 500, run: i, chat: i)
        }
        let r = try await report()
        #expect(r.after.chats == 12 && r.after.runs == 36)
        #expect(r.measures.first { $0.measure == .task }?.ratio == 2)
    }
}
