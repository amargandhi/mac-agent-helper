import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct JobLooksTests {
    static let head = String(repeating: "a", count: 40), other = String(repeating: "b", count: 40)
    actor Git: CheckoutLooking {
        var calls: [String?] = [], active = 0, peak = 0
        var answer: CheckoutLook? = CheckoutLook(head: JobLooksTests.head, branch: "main", uncommitted: 0)
        var during: (@Sendable () async -> Void)?
        func give(_ next: CheckoutLook?, during: (@Sendable () async -> Void)? = nil) { answer = next; self.during = during }
        func look(checkout folder: String, since: String?) async -> CheckoutLook? {
            active += 1; peak = max(peak, active); calls.append(since)
            let work = during; during = nil; await work?()
            await Task.yield(); active -= 1; return answer
        }
        func files(of commits: [String], in folder: String) async -> [JobCard.Commit] { [] }
    }
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds = 1_780_000_000.0
        var now: Double { get { lock.withLock { seconds } } set { lock.withLock { seconds = newValue } } }
    }
    struct Place: Sendable {
        let home = "/private/tmp/joblooks-" + UUID().uuidString
        var main: String { home + "/main" }
        let book = JobBook(), git = Git(), db: Database, clock = Clock()
        var now: Double { clock.now }
        init(trees: Int = 0) async throws {
            db = try Database(path: ":memory:")
            try await JobTables.prepare(db)
            // WorkFolder needs distinct checkout roots. Git itself is the double above.
            for path in [main] + (0..<trees).map({ home + "/w\($0)" }) {
                try FileManager.default.createDirectory(atPath: path + "/.git", withIntermediateDirectories: true)
            }
            book.clock = { [clock] in clock.now }; book.use(git, db)
        }
        func cards() async throws -> HistoryEngine {
            let config = try ConfigStore(url: URL(filePath: home + "/config.json"))
            try await config.update { $0.macID = "here" }
            let engine = HistoryEngine(HelperContext(config: config, db: db), roots: [])
            try await engine.prepare()
            try await db.run("INSERT INTO usage_name VALUES(1,'here'),(2,'r2'),(3,'r3')")
            try await db.run("INSERT INTO history_runs(id,path) VALUES('r2','two'),('r3','three')")
            return engine
        }
        func advance(_ seconds: Double) async { clock.now += seconds; await book.beat() }
        func done() { try? FileManager.default.removeItem(atPath: home) }
        func start(_ id: Int64, folder: String? = nil, parent: String? = nil, ago: Double = 0, told: String? = nil, stop: RunStop = .finished, mac: Int64 = 1) {
            let e = JobEvidence(run: "r\(id)", parent: parent, folder: folder ?? main, start: .init(at: now - ago, head: told, branch: "old"))
            book.saw(e, run: id, mac: mac, last: now, stop: stop)
        }
        func row(_ id: Int64) async throws -> [String: Database.Value] {
            let rows = try await db.run("SELECT *,lower(hex(head)) sha,lower(hex(end_head)) last_sha FROM job_start WHERE run=? AND mac=1 AND segment=0", [.int(id)])
            return try #require(rows.first)
        }
        func flags(_ id: Int64) async throws -> JobFlags { JobFlags(rawValue: try await row(id)["flags"]?.int ?? 0) }
    }

    @Test func cleanStartAndAResumptionDuringTheLook() async throws {
        let p = try await Place(); defer { p.done() }
        p.start(1); await p.book.beat(); await p.advance(119)
        #expect(await p.git.calls == [nil])
        let first = try await p.row(1)
        #expect(first["sha"]?.string == Self.head && first["branch"]?.string == "main" && first["dirty"]?.int == 0)
        let next = JobEvidence(run: "r1")
        await p.git.give(.init(head: Self.other, uncommitted: 1, files: 2, added: 3, removed: 1)) {
            p.book.saw(next, run: 1, mac: 1, last: p.now + 1, stop: .finished)
        }
        await p.advance(1)
        let end = try await p.row(1)
        #expect(end["last_sha"]?.string == Self.other && end["end_dirty"]?.int == 1)
        #expect(end["files"]?.int == 2 && end["added"]?.int == 3 && end["removed"]?.int == 1)
        await p.advance(1799)
        #expect(await p.git.calls == [nil, Self.head])
        await p.git.give(.init(head: Self.head, uncommitted: 0))
        await p.advance(1); await p.advance(3080)
        #expect(await p.git.calls == [nil, Self.head, Self.head])
        let later = try await p.row(1)
        #expect(later["last_sha"]?.string == "" && later["files"]?.int == nil)
        #expect(try await p.flags(1).contains(.failed))
    }
    @Test func dirtyAndLateStarts() async throws {
        let p = try await Place(trees: 1); defer { p.done() }
        await p.git.give(.init(head: Self.head, branch: "main", uncommitted: 2))
        p.start(1, told: Self.other); p.start(2, folder: p.home + "/w0", ago: 40, told: Self.other)
        await p.book.beat(); await p.advance(120)
        let first = try await p.row(1), second = try await p.row(2)
        #expect(first["sha"]?.string == Self.head && first["dirty"]?.int == 2)
        #expect(second["sha"]?.string == Self.other && second["dirty"]?.int == nil && second["branch"]?.string == "old")
        #expect(try await p.flags(2).contains(.told))
        #expect(await p.git.calls == [nil, nil, nil, nil])
    }
    @Test func sharedAndSeparateCheckouts() async throws {
        let p = try await Place(trees: 1); defer { p.done() }
        p.start(1); p.start(2, parent: "r1"); p.start(3, folder: p.home + "/w0", parent: "r1")
        await p.book.beat()
        #expect(await p.git.calls.count == 2)
        #expect(try await p.flags(2).contains(.parent))
        #expect(try await p.flags(1).isDisjoint(with: [.shared, .parent]))
        p.start(4, ago: 10); await p.book.beat()
        #expect(await p.git.calls.count == 2)
        #expect(try await p.flags(1).contains(.shared))
        #expect(try await p.flags(4).contains(.shared))
        #expect(try await p.flags(3).isDisjoint(with: [.shared, .parent]))
        await p.advance(120)
        let calls = await p.git.calls
        #expect(calls.count == 5 && calls.compactMap { $0 } == [Self.head])
    }
    @Test func aRestartKnowsOnlyHowItEnded() async throws {
        let p = try await Place(); defer { p.done() }
        p.start(1, stop: .open); await p.book.beat(); await p.advance(200)
        let next = JobBook(); next.clock = p.book.clock; next.use(p.git, p.db)
        next.saw(JobEvidence(run: "r1", folder: p.main), run: 1, mac: 1, last: p.now + 10, stop: .finished)
        await next.beat(); p.clock.now += 130; await next.beat()
        #expect(await p.git.calls == [nil, nil])
        #expect(try await p.flags(1).contains([.broken, .looked]))
        let row = try await p.row(1)
        #expect(row["files"]?.int == nil && row["end_dirty"]?.int == 0)
    }
    @Test func aReturnCanMakeBothChatsShared() async throws {
        let p = try await Place(); defer { p.done() }
        let first = JobEvidence(run: "r1", folder: p.main, start: .init(at: p.now - 45))
        p.book.saw(first, run: 1, mac: 1, last: p.now - 40, stop: .finished)
        p.start(2); await p.book.beat()
        #expect(try await p.flags(1).isDisjoint(with: .shared))
        #expect(try await p.flags(2).isDisjoint(with: .shared))
        // Chat two's opening look closes chat one before their work overlaps.
        #expect(await p.git.calls == [nil, Self.head])
        #expect(try await p.row(1)["end_at"]?.double == p.now)
        p.book.saw(JobEvidence(run: "r1"), run: 1, mac: 1, last: p.now + 1, stop: .finished)
        await p.advance(121)
        #expect(try await p.flags(1).contains(.shared))
        #expect(try await p.flags(2).contains(.shared))
        // Only chat two is due. The return cannot trigger a second comparison for chat one.
        #expect(await p.git.calls == [nil, Self.head, nil])
        #expect(try await p.row(2)["files"]?.int == nil)
        await p.advance(1679)
        #expect(await p.git.calls == [nil, Self.head, nil, nil])
        #expect(try await p.row(1)["files"]?.int == nil)
    }
    @Test func oldUnknownAndMissing() async throws {
        let p = try await Place(); defer { p.done() }
        p.start(1, ago: 100, stop: .open); p.start(2, folder: p.home); p.start(3, ago: -100, stop: .unknown)
        await p.book.beat(); await p.advance(500)
        #expect(await p.git.calls.isEmpty)
        #expect(try await p.flags(2).contains(.noFolder))
    }
    @Test func thirtyFinishTogether() async throws {
        let p = try await Place(trees: 29); defer { p.done() }
        for i in 0..<30 { p.start(Int64(i + 1), folder: i == 29 ? p.main : p.home + "/w\(i)") }
        await p.book.beat()
        #expect(await p.git.calls.count == 30)
        await p.advance(120)
        #expect(await p.git.calls.count == 50)
        await p.advance(1); await p.advance(1)
        #expect(await p.git.calls.count == 60)
        #expect(await p.git.peak == 1)
    }
    @Test func onlyTheFirstTurnSharesTheLook() async throws {
        let p = try await Place(); defer { p.done() }
        await p.git.give(.init(head: Self.head, branch: "main", uncommitted: 3))
        p.start(1, stop: .open); await p.book.beat()
        await p.advance(30)
        p.start(2, parent: "r1", told: Self.other); await p.book.beat()
        let child = try await p.row(2), chat = try await p.row(1)
        #expect(try await p.flags(2) == [.parent, .looked])
        #expect(child["at"]?.double == chat["at"]?.double && child["sha"]?.string == Self.head && child["dirty"]?.int == 3)
        p.book.saw(JobEvidence(run: "r1"), run: 1, mac: 1, last: p.now, stop: .finished)
        await p.book.beat(); await p.advance(1)
        p.book.saw(JobEvidence(run: "r1"), run: 1, mac: 1, last: p.now, stop: .open)
        p.start(3, parent: "r1"); await p.book.beat(); await p.advance(120)
        let later = try await p.row(3)
        #expect(try await p.flags(3) == .parent)
        #expect(later["sha"]?.string == "" && later["dirty"]?.int == nil && later["end_at"]?.double == nil)
        #expect(await p.git.calls == [nil])
    }

    @Test func aChatGoesFirstEvenWhenItsChildWasQueuedFirst() async throws {
        let p = try await Place(trees: 1); defer { p.done() }
        // Queue both while the one worker is busy in a different checkout.
        await p.git.give(.init(head: Self.head, uncommitted: 2)) {
            p.start(2, parent: "r1"); p.start(1, ago: 35)
        }
        p.start(9, folder: p.home + "/w0"); await p.book.beat()
        #expect(try await p.flags(1) == .looked)
        #expect(try await p.flags(2) == [.parent, .looked])
        #expect(try await p.row(2)["dirty"]?.int == 2)
        #expect(await p.git.calls == [nil, nil])
    }

    @Test func aChildWithoutItsChatNeedsItsOwnLook() async throws {
        let p = try await Place(); defer { p.done() }
        p.start(2, parent: "r1"); await p.book.beat(); await p.advance(120)
        #expect(try await p.flags(2).contains(.looked))
        #expect(try await p.flags(2).isDisjoint(with: [.parent, .shared]))
        #expect(await p.git.calls == [nil, Self.head])
    }

    @Test func anotherCheckoutBreaksTheComparison() async throws {
        let p = try await Place(trees: 1); defer { p.done() }
        p.start(1, stop: .open); await p.book.beat(); await p.advance(1)
        p.book.saw(JobEvidence(run: "r1", folder: p.home + "/w0"), run: 1, mac: 1, last: p.now, stop: .finished)
        await p.book.beat(); await p.advance(120)
        #expect(try await p.flags(1) == [.looked, .broken])
        #expect(await p.git.calls == [nil, nil])
    }

    @Test func clearingForgetsEvenTheChatThatGoesOn() async throws {
        let p = try await Place(); defer { p.done() }
        p.start(1); p.start(2, stop: .open); await p.book.beat()
        #expect(try await p.db.run("SELECT * FROM job_start").count == 2)
        try await p.db.transaction { d in
            try d.set("records.change", "cleared"); try d.run("DELETE FROM job_start")
        }
        await p.advance(120)
        #expect(try await p.db.run("SELECT * FROM job_start").isEmpty)
        #expect(await p.git.calls == [nil])
        p.book.saw(JobEvidence(run: "r2", folder: p.main), run: 2, mac: 1, last: p.now, stop: .finished)
        await p.book.beat()
        let row = try await p.row(2)
        #expect(row["at"]?.double == 1e11 && row["sha"]?.string == "" && row["dirty"]?.int == nil)
        #expect(try await p.flags(2) == .broken)
        #expect(try await p.db.run("SELECT run FROM job_start").count == 1)
    }

    @Test func clearingWhileGitIsAnsweringDiscardsItsAnswer() async throws {
        let p = try await Place(); defer { p.done() }
        await p.git.give(.init(head: Self.head, uncommitted: 0)) {
            do {
                try await p.db.transaction { d in
                    try d.set("records.change", "cleared"); try d.run("DELETE FROM job_start")
                }
            } catch { Issue.record(error) }
        }
        p.start(1); await p.book.beat()
        #expect(await p.git.calls == [nil])
        #expect(try await p.db.run("SELECT * FROM job_start").isEmpty)
    }

    @Test func anOldChatAndAVisitTooLateForAnEnd() async throws {
        let p = try await Place(); defer { p.done() }
        #expect(JobBook.fresh == 7200)
        let old = JobEvidence(run: "r1", folder: p.main, start: .init(at: p.now - 8000))
        p.book.saw(old, run: 1, mac: 1, last: p.now - 7201, stop: .finished)
        await p.book.beat()
        #expect(try await p.db.run("SELECT * FROM job_start").isEmpty)
        #expect(await p.git.calls.isEmpty)
        p.start(2); await p.book.beat(); await p.advance(7201)
        #expect(await p.git.calls == [nil])
        #expect(try await p.row(2)["end_at"]?.double == nil)
        p.start(3); await p.book.beat(); await p.advance(7200)
        #expect(try await p.row(3)["end_at"]?.double == p.now)
    }

    @Test func onlyTheNewestTwoHundredChatsAreFollowed() async throws {
        let p = try await Place(); defer { p.done() }
        p.start(1); await p.book.beat(); await p.advance(1)
        for id in 2...201 { p.start(Int64(id)) }
        await p.book.beat()
        for _ in 0..<11 { await p.advance(120) }
        let ended = try await p.db.run("SELECT run FROM job_start WHERE end_at IS NOT NULL ORDER BY run")
        #expect(ended.compactMap { $0["run"]?.int } == (2...201).map { Int64($0) })
    }

    @Test func theSameChatAndFolderOnTwoMacsAreSeparate() async throws {
        let p = try await Place(); defer { p.done() }
        p.start(1); await p.book.beat()
        await p.git.give(.init(head: Self.other, uncommitted: 0))
        p.start(1, mac: 2); await p.book.beat()
        let rows = try await p.db.run("SELECT flags,lower(hex(head)) sha FROM job_start ORDER BY mac")
        #expect(rows.compactMap { $0["sha"]?.string } == [Self.head, Self.other])
        #expect(rows.compactMap { $0["flags"]?.int } == [JobFlags.looked.rawValue, JobFlags.looked.rawValue])
        #expect(await p.git.calls == [nil, nil])
    }

    @Test func gitCanFailAtEitherEnd() async throws {
        let p = try await Place(trees: 1); defer { p.done() }
        let engine = try await p.cards()
        await p.git.give(nil); p.start(2); await p.book.beat()
        #expect(try await p.flags(2).isDisjoint(with: .looked))
        let first = try #require(try await engine.jobCard("r2"))
        #expect(first.gaps.contains(.start) && first.start?.uncommitted == nil)
        await p.git.give(.init(head: Self.head, uncommitted: 0))
        p.start(3, folder: p.home + "/w0"); await p.book.beat()
        await p.git.give(nil); await p.advance(120)
        #expect(try await p.row(3)["end_at"]?.double == nil)
        let last = try #require(try await engine.jobCard("r3"))
        #expect(last.changes == nil && last.gaps.contains(.end))
        #expect(await p.git.calls.count == 4)
    }

    @Test func checkoutWorkHasNoTimerOfItsOwn() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appending(path: "Sources/HistoryKit/JobLooks.swift"), encoding: .utf8)
        #expect(source.contains("com.agenthelper.usageCounted"))
        for timer in ["Timer(", ".scheduledTimer", "makeTimerSource", "Task.sleep", ".asyncAfter", "Deadlines.shared.after", ".scheduleRepeating"] {
            #expect(source.contains(timer) == false, "\(timer)")
        }
    }
}
