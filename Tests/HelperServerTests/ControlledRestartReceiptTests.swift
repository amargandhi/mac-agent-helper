import Foundation
import Testing
import HelperCore
@testable import HelperServer

@Suite struct ControlledRestartReceiptTests {
    private let start = SuspendingClock.now
    private var due: SuspendingClock.Instant { start + .seconds(1800) }

    private func stalled() -> Standing {
        let s = Standing(now: start)
        s.ended("index", .timeout, left: 3, now: start)
        return s
    }

    private struct CopyReadiness: CopyService {
        let failOn: Int
        let reads = Counter()
        func status() async -> CopiesStatus {
            reads.add()
            var state = CopiesStatus()
            if reads.count == failOn { state.problems = [CopyProblem("counts", "Could not read copy status.")] }
            return state
        }
        func accept(_ why: String) async throws -> CopyJob { throw Router.noCopies }
        func run(_ why: String, progress: @escaping @Sendable (String) -> Void) async -> CopiesStatus { await status() }
        func stop() async {}
        func look() async -> Bool { false }
        func check(_ place: StorageRoot) async throws { throw Router.noCopies }
        func leave() async throws -> CopiesStatus { throw Router.noCopies }
        func restore(_ version: String, to folder: URL) async throws -> URL { throw Router.noCopies }
        func lines(_ version: String, _ line: @escaping @Sendable (Data) -> Void) async throws { throw Router.noCopies }
        func deleteExpired() async throws -> Int { throw Router.noCopies }
        func week(_ span: DateInterval) async throws -> HistoryWeek { throw Router.noCopies }
    }

    @Test(arguments: [1, 2])
    func schedulerNeedsCopyReadinessOnBothSidesOfCommit(_ failOn: Int) async throws {
        let r = try await Rig(); defer { r.done() }
        let copies = CopyReadiness(failOn: failOn), calls = Counter(), date = Date()
        var services = r.services
        services.copies = copies
        let file = r.folder.appending(path: "starts"), log = StartLog.open(file)
        let scheduler = Scheduler(hub: r.hub, router: r.server.router, services: services,
                                  facts: r.folder.appending(path: "facts.json"), starts: log) { _ in calls.add() }
        defer { scheduler.stop() }
        await r.hub.refreshStorage(); await r.hub.refreshAwake(); await r.hub.refreshProxy()
        await r.hub.refreshSync(); await r.hub.refreshBackup()
        r.hub.standing.ended("index", .timeout, left: 3, now: start)

        await scheduler.restartIfNeeded(due, at: date)
        #expect(copies.reads.count == failOn && calls.count == 0)
        #expect(try await r.ctx.db.get("server.restarted") == nil)
        #expect(try await r.ctx.db.get("server.restart.request") == nil)

        // A veto leaves the allowance intact. A request alone does not prove a restart.
        await scheduler.restartIfNeeded(due, at: date)
        #expect(copies.reads.count == failOn + 2 && calls.count == 1)
        #expect(try await r.ctx.db.get("server.restart.request") != nil)
        let before = try await r.ctx.db.events(from: .distantPast)
        #expect(!before.contains { $0.text.contains("started again on its own") })
        log.ended(.failed, restarted: true)
        await r.server.acknowledgeRestart(StartLog.open(file))
        let after = try await r.ctx.db.events(from: .distantPast)
        #expect(after.filter { $0.text.contains("started again on its own") }.count == 1)
    }

    @Test func lateVetoRestoresAllowanceAndExcludesAnotherBeat() async throws {
        let db = try Database(path: ":memory:"), s = stalled(), calls = Counter(), checks = Counter()
        let date = Date(), previous = String(date.timeIntervalSince1970 - 22000)
        try await db.set("server.restarted", previous)
        await s.restartIfNeeded(due, at: date, db: db, safe: {
            checks.add()
            if checks.count == 1 {
                await s.restartIfNeeded(due, at: date, db: db, safe: { true }) { _ in calls.add() }
                return true
            }
            return false // A move or hold began after the request was committed.
        }) { _ in calls.add() }
        #expect(checks.count == 2)
        #expect(calls.count == 0)
        #expect(try await db.get("server.restarted") == previous)
        #expect(try await db.get("server.restart.request") == nil)
        await s.restartIfNeeded(due, at: date, db: db, safe: { true }) { _ in calls.add() }
        #expect(calls.count == 1)
    }

    @Test func cancellationAndRecoveryAfterCommitLeaveNoRequest() async throws {
        for cancel in [true, false] {
            let db = try Database(path: ":memory:"), s = stalled(), calls = Counter(), checks = Counter()
            let attempt = Task {
                await s.restartIfNeeded(due, at: Date(), db: db, safe: {
                    checks.add()
                    if checks.count == 2 {
                        if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                        else { s.ended("index", .well, left: 0, now: due) }
                    }
                    return true
                }) { _ in calls.add() }
            }
            await attempt.value
            #expect(checks.count == 2)
            #expect(calls.count == 0)
            #expect(try await db.get("server.restarted") == nil)
            #expect(try await db.get("server.restart.request") == nil)
        }
    }

    @Test func oldVetoCannotRemoveANewerRequest() async throws {
        let db = try Database(path: ":memory:"), checks = Counter(), calls = Counter(), date = Date()
        await stalled().restartIfNeeded(due, at: date, db: db, safe: {
            checks.add()
            if checks.count == 1 { return true }
            await stalled().restartIfNeeded(due, at: date + 21600, db: db, safe: { true }) { _ in calls.add() }
            return false
        }) { _ in calls.add() }
        #expect(calls.count == 1)
        #expect(try await db.get("server.restarted") == String((date + 21600).timeIntervalSince1970))
        #expect(try await db.get("server.restart.request") != nil)
    }

    @Test func failedCommitNeverIssuesTheStop() async throws {
        let db = try Database(path: ":memory:"), s = stalled(), calls = Counter()
        try await db.run("""
            CREATE TRIGGER refuse_request BEFORE INSERT ON kv WHEN NEW.k='server.restart.request'
            BEGIN SELECT RAISE(ABORT, 'synthetic write failure'); END
            """)
        await s.restartIfNeeded(due, at: Date(), db: db, safe: { true }) { _ in calls.add() }
        #expect(calls.count == 0)
        #expect(try await db.get("server.restarted") == nil)
        #expect(try await db.get("server.restart.request") == nil)
    }

    @Test func interruptedExitStillGuardsAcrossStarts() async throws {
        let db = try Database(path: ":memory:"), calls = Counter(), date = Date()
        for offset in [0.0, 21599, 21600] {
            await stalled().restartIfNeeded(due, at: date + offset, db: db, safe: { true }) { _ in calls.add() }
            #expect(calls.count == (offset < 21600 ? 1 : 2))
        }
    }

    @Test func crashAndIncompleteCleanupLeaveNoReceipt() async throws {
        let r = try await Rig(); defer { r.done() }
        let file = r.folder.appending(path: "starts")
        for cleanupFailed in [false, true] {
            let log = StartLog.open(file)
            log.requestedRestart(UUID())
            if cleanupFailed { log.ended(.failed) }
            let next = StartLog.open(file)
            #expect(next.previousRestart == nil)
            #expect(next.unclean == !cleanupFailed)
            next.ended(.well)
        }
    }

    @Test func onlyTheMatchingCleanExitIsAcknowledgedOnce() async throws {
        let r = try await Rig(); defer { r.done() }
        let file = r.folder.appending(path: "starts"), db = r.ctx.db, date = Date()
        let s = stalled(), first = StartLog.open(file)
        s.watch(first, counts: false)
        await s.restartIfNeeded(due, at: date, db: db, safe: { true }) { _ in }
        first.ended(.failed, restarted: true)
        let next = StartLog.open(file)
        let saved = try #require(try await db.get("server.restart.request"))
        #expect(next.previousRestart != nil)
        #expect(!next.unclean && next.givenUp == 0 && next.off.isEmpty)
        let later = stalled()
        later.watch(next, counts: false)
        await later.restartIfNeeded(due, at: date + 21600, db: db, safe: { true }) { _ in }
        let newer = try #require(try await db.get("server.restart.request"))
        #expect(saved != newer)
        await r.server.acknowledgeRestart(next)
        #expect(try await db.get("server.restart.request") == newer)
        next.ended(.failed, restarted: true)
        let last = StartLog.open(file)
        await r.server.acknowledgeRestart(last)
        await r.server.acknowledgeRestart(last)
        #expect(try await db.get("server.restart.request") == nil)
        #expect(try await db.get("server.restarted") != nil)
        let events = try await db.events(from: .distantPast)
        #expect(events.filter { $0.text.contains("started again on its own") }.count == 1)
        #expect(StartLog.open(file).previousRestart == nil)
    }

    @Test func cancelledBackoffStopsWithoutPollingAgain() async {
        let checks = Counter(), file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await StartWait.hold(60, watching: file) {
                checks.add()
                return checks.count > 1 ? .tryNow : nil
            }
        }
        #expect(await !task.value)
        #expect(checks.count == 1)
    }
}
