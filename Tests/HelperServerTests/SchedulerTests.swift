import HelperOperations
import Foundation
import Synchronization
import Testing
import HelperCore
@testable import HelperServer

@Suite struct SchedulerTests {
    /// Work of the clock ranks below what a person does on this Mac. What a person asked for keeps the person's rank, on the same queue.
    @Test func onlyWorkOfTheClockHasALowRank() async throws {
        func rank(_ p: TaskPriority, on lane: LaneExecutor) async throws -> TaskPriority {
            try await withCheckedThrowingContinuation { c in Task(executorPreference: Lanes.work, priority: p) { do { c.resume(returning: try await within(20, on: lane) { await Task.yield(); return Task.currentPriority }) } catch { c.resume(throwing: error) } } }
        }
        #expect(try await rank(.utility, on: Lanes.work) == .utility); #expect(try await rank(.userInitiated, on: Lanes.work) == .userInitiated); #expect(try await rank(.utility, on: Lanes.look) == .medium)
    }
    @Test func catchUpShare() {
        #expect(Scheduler.share(battery: false, thermal: .nominal, lowPower: false) == 0.25)
        #expect(Scheduler.share(battery: false, thermal: .fair, lowPower: false) == 0.125)
        #expect(Scheduler.share(battery: true, thermal: .nominal, lowPower: false, percent: 30) == 0.1)
        #expect(Scheduler.share(battery: true, thermal: .fair, lowPower: false, percent: 80) == 0.05)
        #expect(Scheduler.share(battery: true, thermal: .nominal, lowPower: false, percent: 29) == 0)
        #expect(Scheduler.share(battery: false, thermal: .nominal, lowPower: false, percent: 10) == 0.25)
        for battery in [true, false] {
            #expect(Scheduler.share(battery: battery, thermal: .nominal, lowPower: true, percent: 80) == 0)
            #expect(Scheduler.share(battery: battery, thermal: .serious, lowPower: false, percent: 80) == 0)
            #expect(Scheduler.share(battery: battery, thermal: .critical, lowPower: false, percent: 80) == 0)
        }
    }
    /// An app that was dragged to the Trash, or a new one put over it in the Finder. One look can fall between two steps of a copy.
    @Test func anAppThatWasTakenAwayOrReplacedIsNoticed() throws {
        let fm = FileManager.default, folder = fm.temporaryDirectory.appending(path: UUID().uuidString), app = folder.appending(path: "One.app"), program = app.appending(path: "helper")
        try fm.createDirectory(at: app, withIntermediateDirectories: true); defer { try? fm.removeItem(at: folder) }; try Data("a".utf8).write(to: program)
        var place = OwnPlace(path: program.path); #expect(place.look() == .same && place.look() == .same)
        try fm.moveItem(at: app, to: folder.appending(path: "Trash")); #expect(place.look() == .same); #expect(place.look() == .gone)
        try fm.createDirectory(at: app, withIntermediateDirectories: true); try Data("b".utf8).write(to: program); #expect(place.look() == .same); #expect(place.look() == .replaced)
        try fm.removeItem(at: app); try fm.moveItem(at: folder.appending(path: "Trash"), to: app); #expect(place.look() == .same && place.look() == .same, "it is back")
    }
    @Test func indexingWhileCatchUpIsPaused() {
        #expect(!Scheduler.waitToIndex(catchingUp: false, backlog: true, share: 0))
        #expect(Scheduler.waitToIndex(catchingUp: false, backlog: true, share: 0.05))
        #expect(Scheduler.waitToIndex(catchingUp: true, backlog: false, share: 0))
    }
    private let now = Date(timeIntervalSince1970: 1_800_000_000), hour = 3600.0
    @Test func heavyLoadPutsTheFirstOneOffButNotForEver() {
        func first(_ h: Double, heavy: Bool = true) -> Bool { SyncSchedule.due(last: nil, every: 6 * hour, heavy: heavy, since: now - h * hour, now: now) }
        #expect(first(0, heavy: false)); #expect(!first(17.9)); #expect(first(18)); #expect(!SyncSchedule.due(last: nil, every: hour, heavy: true, now: now))
        #expect(!SyncSchedule.due(last: now - 17 * hour, every: 6 * hour, heavy: true, now: now) && SyncSchedule.due(last: now - 18 * hour, every: 6 * hour, heavy: true, now: now) && SyncSchedule.due(last: now - 6 * hour, every: 6 * hour, heavy: false, now: now))
    }
    /// The clock was put back: a date still to come must not hold a job up until that day.
    @Test func aDateStillToComeSaysNothing() {
        #expect(SyncSchedule.due(last: now + 9 * hour, every: hour, heavy: false, now: now))
    }
    @Test func anOldLoadReadingIsNotHeavy() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.load = 100; await r.fill(); #expect(await Scheduler.isHeavy(r.hub))
        r.w.hostDelay = 8; await r.hub.refreshHost(); #expect(await r.hub.host.value?.busyWord == "overloaded"); #expect(await !Scheduler.isHeavy(r.hub))       // the last try gave no answer
    }

    /// Every thread that macOS shares among the queues of a program is stuck, and every one for background work. Deadlines still pass and answers still come.
    /// In a program of its own: it would hold up every other test, and what limits the time of a test needs such a thread as well.
    @Test func aDeadlinePassesWhileEveryThreadIsStuck() async {
        await #expect(processExitsWith: .success) {
            StuckPool.endBy(60); #expect(await StuckPool.fill() >= 64)
            for _ in 0..<200 { Task(executorPreference: Lanes.work) { StuckPool.hang() } }; await StuckPool.pause(1)
            let t = ContinuousClock.now; await #expect(throws: DeadlinePassed.self) { try await within(0.3, on: Lanes.work) { 1 } }; #expect(ContinuousClock.now - t < .seconds(10))
            let a = try await within(10) { 2 }, b = try await within(10, on: Lanes.look) { 3 }; #expect(a == 2 && b == 3)
        }
    }
    /// One service that hangs, asked again and again, leaves the lane to the others, also when they were waiting already.
    @Test func aServiceThatHangsLeavesTheLaneToTheOthers() async {
        await #expect(processExitsWith: .success) {
            StuckPool.endBy(60)
            await withTaskGroup(of: Bool.self) { g in
                for _ in 0..<100 { g.addTask { do { _ = try await within(0.5, on: Lanes.look) { StuckPool.hang() }; return false } catch { return error is DeadlinePassed } } }
                for await passed in g { #expect(passed) }
            }
            for n in 0..<20 { let a = try await within(10, on: Lanes.look) { n }; #expect(a == n) }
        }
    }
    /// Many questions about one drive that hangs hold one thread, and get its answer when it comes.
    @Test func theSameLookIsTakenOnce() async throws {
        let look = SameLook(), go = DispatchSemaphore(value: 0), taken = Atomic(0)
        await withTaskGroup(of: Bool?.self) { g in
            for _ in 0..<100 { g.addTask { await look.ask("/Volumes/away", 0.3) { taken.add(1, ordering: .relaxed); go.wait(); return true } } }
            for await a in g { #expect(a == nil) }
        }
        #expect(await look.ask("/", 60) { true } == true, "another drive is not held up")
        async let late = look.ask("/Volumes/away", 60) { false }; try await Task.sleep(for: .milliseconds(200)); go.signal(); #expect(await late == true && taken.load(ordering: .relaxed) == 1)
        for _ in 0..<600 { if await look.ask("/Volumes/away", 60, { false }) == false { return }; try await Task.sleep(for: .milliseconds(20)) }; Issue.record("it was never looked at again")
    }
    @TaskLocal private static var caller: Count?
    @Test func aHungLookReleasesTimedOutCallers() async throws {
        let look = SameLook(), go = DispatchSemaphore(value: 0)
        defer { go.signal() }
        #expect(await look.ask("away", 0.05) { go.wait(); return true } == nil)
        // A task waiting on the original lookup would still hold the caller's task-local value.
        weak var retained: Count?
        do {
            let caller = Count(); retained = caller
            let result = await Self.$caller.withValue(caller) { await look.ask("away", 0.05) { false } }
            #expect(result == nil)
        }
        #expect(retained == nil)
    }
    /// More jobs than threads: all are done, and what matters more is done first.
    @Test func moreJobsThanThreadsAreAllDone() async {
        await withTaskGroup(of: Int.self) { g in for n in 0..<2000 { g.addTask(executorPreference: Lanes.work) { usleep(100); return n } }; var sum = 0; for await n in g { sum += n }; #expect(sum == 1_999_000) }
    }
    @Test func anAnswerAfterTheDeadlineIsNotUsed() async throws { await #expect(throws: DeadlinePassed.self) { try await within(0.05) { () -> Int in usleep(400_000); return 1 } } }

    /// A tick tells each thing once. When it takes longer than the helper waits, it is still told.
    @Test func whatALateTickSaysIsStillTold() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); r.w.tickDelay = 9; let t = Date()
        r.w.ended = [Hold(id: "h9", reason: "build", by: "claude", proof: "claimed", pid: nil, startedAt: t, until: t)]; await r.hub.refreshAwake(tick: true)
        for _ in 0..<600 { if await r.hub.fleet().events.contains(where: { $0.text.hasPrefix("Hold h9") }) { break }; try await Task.sleep(for: .milliseconds(50)) }
        #expect(await r.hub.fleet().events.filter { $0.text.hasPrefix("Hold h9") }.count == 1)
    }

    @Test func aShortHotSpellIsRecorded() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.reads = true; await r.fill()
        for h in ["normal", "critical", nil, "normal"] as [String?] { r.w.heat = h; await r.hub.refreshHost(); await r.hub.record() }
        let p = try await r.ctx.db.points("heat/pro", from: .distantPast); #expect(p.map(\.value) == [0, 3, nil, 0])
    }
    /// A save that failed is made up for, and does not count as made.
    @Test func whatCouldNotBeSavedIsRecordedNextTime() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        try await r.ctx.db.run("CREATE TRIGGER no BEFORE INSERT ON sample BEGIN SELECT RAISE(ABORT,'full'); END"); await r.hub.record(); try await r.ctx.db.run("DROP TRIGGER no")
        await r.hub.record(); let p = try await r.ctx.db.points("state/pro", from: .distantPast); #expect(p.count == 1); #expect(try await r.ctx.db.points("cpu/pro", from: .distantPast).count == 1)
    }
    /// Asleep from one minute past one until two. Two weeks later nobody is told what happened at half past one.
    @Test func aGapStaysAGapWhenOldReadingsAreThinned() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let one = Date(timeIntervalSince1970: floor((Date().timeIntervalSince1970 - 20 * 86400) / 3600) * 3600), db = r.ctx.db
        for (m, v) in [(0, 2), (1, nil), (60, 1), (61, 1), (100, nil), (102, 2), (110, 2)] as [(Double, Double?)] { try await db.record("state/pro", v, at: one + m * 60) }
        func state(_ m: Double) async throws -> Freshness { try await Past.fleet(one + m * 60, now: r.hub.fleet(), db: db).macs[0].state }
        for _ in 0..<2 {
            #expect(try await state(30) == .unknown); #expect(try await state(61) == .lastKnown); #expect(try await state(101) == .unknown); #expect(try await state(103) == .lastKnown)
            try await r.hub.thin()
        }
        #expect(try await db.points("state/pro", from: .distantPast, to: one + 7200).map(\.value) == [2, nil, 1, nil, 2, 2])
    }
}
