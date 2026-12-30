import Foundation
import Testing
import HelperCore
@testable import HelperServer

@Suite struct HangTests {
    private final class Time: @unchecked Sendable {
        private let lock = NSLock(); private var t = ContinuousClock.now
        var now: ContinuousClock.Instant { lock.withLock { t } }
        func pass(_ seconds: Double) { lock.withLock { t = t + .seconds(seconds) } }
    }

    /// Like a service that cannot hear cancellation. Let it go again at the end of the test.
    private actor Gate {
        var calls = 0, cancelled = 0
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func run(_ block: Int) async {
            calls += 1
            if calls <= block { await withCheckedContinuation { waiting.append($0) } }
            if Task.isCancelled { cancelled += 1 }
        }
        func release() { if !waiting.isEmpty { waiting.removeFirst().resume() } }
        func releaseAll() { while !waiting.isEmpty { release() } }
    }

    @Test func hostIsLiveAgainWhileTheFirstQuestionIsStillOpen() async throws {
        let r = try await Rig(); defer { r.done() }
        let time = Time(), gate = Gate(), f = InFlight(minimum: 1) { time.now }
        let hub = try await Hub(ctx: r.ctx, services: r.services, inflight: f)
        let answer = await hub.ask("host", 0.05) { await gate.run(1); return 1 }
        #expect(answer == nil); #expect(try await soon { await gate.calls == 1 })
        await hub.refreshHost(); #expect(await !hub.host.fresh(75))
        time.pass(2); await hub.refreshHost()
        let fresh = await hub.host
        #expect(fresh.fresh(75)); #expect(f.lost == ["host": 1])
        let next = f.begin("host", after: 6)
        #expect(next != nil)
        await gate.release()
        #expect(try await soon { f.lost.isEmpty })
        #expect(f.begin("host", after: 6) == nil)
        #expect(await hub.host.at == fresh.at)
        if let next { f.end("host", next) }
        #expect(f.since("host") == nil)
    }

    @Test func aLostAnswerCannotReplaceTheNewOne() async throws {
        let r = try await Rig(); defer { r.done() }
        let time = Time(), gate = Gate(), f = InFlight { time.now }
        let hub = try await Hub(ctx: r.ctx, services: r.services, inflight: f)
        let old = Task { await hub.ask("reading", 10) { await gate.run(1); return 1 } }
        #expect(try await soon { await gate.calls == 1 })
        time.pass(121)
        var reading = await hub.ask("reading", 10) { 2 }
        await gate.release()
        if let late = await old.value { reading = late }
        #expect(reading == 2); #expect(f.since("reading") == nil)
    }

    @Test func onlyThreeQuestionsCanHoldThreads() throws {
        let time = Time(), f = InFlight { time.now }
        let first = try #require(f.begin("a", after: 1)), oldest = f.since("a")
        time.pass(120); #expect(f.begin("a", after: 1) == nil)
        time.pass(1); let second = try #require(f.begin("a", after: 30))
        time.pass(179); #expect(f.begin("a", after: 1) == nil)
        time.pass(2); #expect(f.begin("a", after: 1) != nil)
        time.pass(121); #expect(f.begin("a", after: 1) == nil)
        #expect(f.lost == ["a": 3]); #expect(f.since("a") == oldest)
        #expect(f.begin("b")); #expect(!f.begin("b")); f.end("b")
        f.end("a", second); #expect(f.since("a") == oldest)
        #expect(f.begin("a", after: 1) != nil); #expect(f.lost == ["a": 2])
        f.end("a", first); #expect(f.lost == ["a": 1])
    }

    @Test func threeLostQuestionsNeedHalfAnHourAwake() throws {
        let time = Time(), f = InFlight { time.now }, start = SuspendingClock.now
        let s = Standing(f, now: start)
        for i in 0..<3 {
            let ticket = try #require(f.begin("host", after: 1))
            s.asked("host", ticket, now: start + .seconds(121 * i))
            time.pass(121)
        }
        #expect(!s.mustRestart(start + .seconds(1799)))
        #expect(s.mustRestart(start + .seconds(1800)))
    }

    @Test func lateEndBelongsOnlyToItsRun() async throws {
        let r = try await Rig(); defer { r.done() }
        let s = Scheduler(hub: r.hub, router: r.server.router, services: r.services, facts: r.folder, starts: nil)
        defer { s.stop() }
        let gate = Gate(), other = Counter(), start = SuspendingClock.now
        s.every("condition", 1, most: 5) { await gate.run(2); return .well }
        s.every("small", 1, isLook: true) { other.add(); return .well }
        await s.round(start)
        #expect(try await soon { await gate.calls == 1 })
        await s.round(start + .seconds(6))
        #expect(try await soon { await gate.calls == 2 })
        #expect(other.count == 2)
        #expect(await r.hub.me().still?.first?.part == "condition")
        await gate.release()
        #expect(try await soon { r.hub.standing.standing().isEmpty })
        #expect(await gate.cancelled == 1)
        await s.round(start + .seconds(7))
        #expect(await gate.calls == 2)
        await gate.releaseAll()
    }

    @Test func threeLostRunsWaitForOneToEnd() async throws {
        let r = try await Rig(); defer { r.done() }
        let s = Scheduler(hub: r.hub, router: r.server.router, services: r.services, facts: r.folder, starts: nil)
        defer { s.stop() }
        // Ahead of the real clock, so a busy Mac that needs seconds for one step does not make the next round too early.
        let gate = Gate(), start = SuspendingClock.now + .seconds(600)
        s.every("storage", 1, most: 1) { await gate.run(3); return .well }
        for i in 0..<3 {
            await s.round(start + .seconds(i * 2))
            #expect(try await soon { await gate.calls == i + 1 })
        }
        await s.round(start + .seconds(6))
        await s.round(start + .seconds(8))
        #expect(await gate.calls == 3)
        #expect(r.hub.standing.mustRestart(start + .seconds(1802)))
        await gate.release()
        #expect(try await soon { !r.hub.standing.mustRestart(start + .seconds(1802)) })
        await s.round(start + .seconds(10))
        #expect(try await soon { await gate.calls == 4 })
        #expect(try await soon { r.hub.standing.standing().isEmpty })
        await gate.releaseAll()
        #expect(try await soon { await gate.cancelled == 3 })
    }

    @Test func offUntilTurnedOn() async throws {
        let r = try await Rig(); defer { r.done() }
        let file = r.folder.appending(path: "start"), calls = Counter()
        for _ in 0..<3 { StartLog.open(file).begin(.readings) }
        let starts = StartLog.open(file)
        let s = Scheduler(hub: r.hub, router: r.server.router, services: r.services, facts: r.folder, starts: starts)
        defer { s.stop() }
        s.every("condition", 1, isLook: true) { calls.add(); return .well }
        await s.round()
        #expect(calls.count == 0)
        #expect(await r.hub.me().still == [StandsStill(part: "readings", off: true)])
        starts.turnOn(); await s.round()
        #expect(calls.count == 1)
        #expect(await r.hub.me().still == [])
    }
}
