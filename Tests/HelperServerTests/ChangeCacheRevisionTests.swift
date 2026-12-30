import Foundation
import HelperCore
import Testing
@testable import HelperServer

/// Read one synthetic output count and optionally pause after taking the snapshot.
private actor RevisionHistory: HistoryService, ChangeReading {
    private var db: Database?
    private var pause: AsyncStream<Void>?
    private(set) var reads = 0

    func prepare(_ database: Database, pause: AsyncStream<Void>? = nil) async throws {
        db = database; self.pause = pause
        try await database.run("CREATE TABLE usage_request(key INTEGER PRIMARY KEY, at REAL, output INTEGER)")
        try await database.run("INSERT INTO usage_request VALUES(1,1000,100)")
    }

    func change(_ ask: ChangeAsk, now: Date, limit: Double) async throws -> ChangeReport? {
        guard let db else { throw Failure(.failed, "Missing test database.") }
        let output = try await db.run("SELECT output FROM usage_request WHERE key=1").first?["output"]?.double
        reads += 1
        if let gate = pause {
            pause = nil
            for await _ in gate { break }
        }
        guard let output else { return nil }
        let start = now.addingTimeInterval(-ask.since)
        let before = ChangeSide(model: ask.model, from: start.addingTimeInterval(-ask.against), to: start)
        let after = ChangeSide(model: ask.model, from: start, to: now)
        return ChangeReport(at: now, provider: "test", before: before, after: after,
                            measures: [.init(measure: .output, code: .more, ratio: output / 10)])
    }

    func noteChanges(now: Date) async throws -> [ChangeNote] { [] }
    func index(deadline: TimeInterval) async -> Int { 0 }
    func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }
    func runs(from: Date, limit: Int) async throws -> [RunRecord] { [] }
    func claim(run: String, outcome: String, text: String) async throws {}
    func week(ending: Date) async throws -> WeekReview { throw Failure(.failed, "Unused in this test.") }
}

@Suite struct ChangeCacheRevisionTests {
    private let args: Args = ["topic": "change", "model": "synthetic"]

    private func ratio(_ answer: Answer) throws -> Double? {
        let data = try #require(answer.data)
        return try Wire.decode(ChangeReport.self, from: data).measures.first?.ratio
    }

    @Test func correctionsAndWithdrawalsBypassTheWarmAnswer() async throws {
        let history = RevisionHistory(), rig = try await Rig(history: history)
        defer { rig.done() }
        let db = rig.ctx.db
        try await history.prepare(db)
        let first = await rig.ask("show", args)
        #expect(try ratio(first) == 10)
        try await db.set("unrelated", "1")
        let warm = await rig.ask("show", args)
        #expect(warm.data == first.data)
        #expect(await history.reads == 1)
        try await db.run("UPDATE usage_request SET output=40 WHERE key=1")
        let corrected = await rig.ask("show", args)
        #expect(try ratio(corrected) == 4)
        #expect(await history.reads == 2)
        try await db.run("DELETE FROM usage_request")
        let missing = await rig.ask("show", args)
        #expect(missing.error?.code == .notFound)
        try await db.run("INSERT INTO usage_request VALUES(1,1000,60)")
        let returned = await rig.ask("show", args)
        #expect(try ratio(returned) == 6)
        #expect(await history.reads == 4)
    }

    @Test(arguments: [false, true])
    func aChangedRevisionCannotJoinAnOlderComparison(clear: Bool) async throws {
        let history = RevisionHistory(), rig = try await Rig(history: history)
        defer { rig.done() }
        let gate = AsyncStream<Void>.makeStream(), db = rig.ctx.db
        defer { gate.continuation.finish() }
        try await history.prepare(db, pause: gate.stream)
        let first = Task { await rig.ask("show", args) }
        let started = try await soon { await history.reads == 1 }
        try #require(started)
        try await db.run("UPDATE usage_request SET output=40 WHERE key=1")
        if clear { try await db.set("records.change", "test-clear") }
        let concurrent = await rig.ask("show", args)
        #expect(concurrent.error?.code == .limit && concurrent.error?.retry == "safe")
        gate.continuation.finish()
        let old = await first.value
        if clear { #expect(old.error?.code == .stale && old.data == nil) }
        let fresh = await rig.ask("show", args)
        #expect(try ratio(fresh) == 4)
        #expect(await history.reads == 2)
    }

    /// A missing original makes repair reconstruct every table from the synthetic backup.
    @Test(arguments: ["usage_request", "usage_name", "change_sum", "unrelated"])
    func repairWithdrawsOnlyDependentCompletionMarks(_ table: String) async throws {
        let rig = try await Rig()
        defer { rig.done() }
        let source = rig.folder.appending(path: "source.sqlite"), target = rig.folder.appending(path: "repaired.sqlite")
        let db = try Database(path: source.path)
        try await db.run("CREATE TABLE \(table)(id INTEGER PRIMARY KEY)")
        try await db.run("INSERT INTO \(table) VALUES(1)")
        try await db.run("CREATE TABLE change_day(day INTEGER PRIMARY KEY, n INTEGER NOT NULL)")
        try await db.run("INSERT INTO change_day VALUES(10,1)")
        try #require(try DatabaseCare.backUp(source, settings: nil))
        try FileManager.default.copyItem(atPath: source.path + ".backup", toPath: target.path + ".backup")
        let repair = try #require(try DatabaseCare.healIfNeeded(target))
        #expect(repair.cut.contains(table))
        let restored = try Database(path: target.path)
        let marks = try await restored.run("SELECT day FROM change_day")
        #expect(marks.count == (table == "unrelated" ? 1 : 0))
        let rows = try await restored.run("SELECT id FROM \(table)")
        #expect(rows.first?["id"]?.int == 1)
    }
}
