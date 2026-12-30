import Foundation
import Testing
import HelperCore
@testable import HelperServer

@Suite struct StandingTests {
    @Test func followersRetryOnlyWhenSupported() async throws {
        let calls = Counter(), unsupported = Counter()
        let t = follow("test", delay: 0.01) { calls.add() }
        defer { t?.cancel() }
        let absent = follow("absent", available: false, delay: 0.01) { unsupported.add() }
        #expect(absent == nil)
        #expect(try await soon { calls.count >= 2 })
        #expect(unsupported.count == 0)
    }

    @Test func openQuestionHasItsOwnAge() throws {
        let f = InFlight(), start = SuspendingClock.now, s = Standing(f, now: start)
        let ticket = try #require(f.begin("host", after: 1))
        s.asked("host", ticket, now: start)
        #expect(s.standing(start + .seconds(300)).isEmpty)
        #expect(s.standing(start + .seconds(301)) == [StandsStill(part: "host", since: f.since("host"))])
        #expect(!s.mustRestart(start + .seconds(3600)))
        f.end("host", ticket); s.answered("host", ticket)
        #expect(s.standing(start + .seconds(301)).isEmpty)
    }

    @Test func tokensSayHowFarTheCountGot() throws {
        let start = SuspendingClock.now, s = Standing(now: start), to = Date(timeIntervalSince1970: 12345)
        s.watch(nil, counts: true)
        #expect(s.standing(start + .seconds(1200)).isEmpty)
        #expect(s.standing(start + .seconds(1201)) == [StandsStill(part: "tokens")])
        s.counted(to: to)
        for i in 1...12 { s.ended("usage", .timeout, left: 0, now: start + .seconds(i * 300)) }
        let token = try #require(s.standing(start + .seconds(3600)).first)
        #expect(token.part == "tokens" && token.upTo == to)
        #expect(!s.mustRestart(start + .seconds(3599)))
        #expect(s.mustRestart(start + .seconds(3600)))
        s.ended("usage", .well, left: 0, now: start + .seconds(3601))
        #expect(s.standing(start + .seconds(3602)).isEmpty)
        #expect(!s.mustRestart(start + .seconds(7202)))
    }

    @Test func holdsAndPreviousRestartPreventStopping() async throws {
        let r = try await Rig(); defer { r.done() }
        let calls = Counter(), start = SuspendingClock.now, at = Date()
        let s = Scheduler(hub: r.hub, router: r.server.router, services: r.services, facts: r.folder, starts: nil) { _ in calls.add() }
        defer { s.stop() }
        r.hub.standing.ended("index", .timeout, left: 3, now: start)
        r.w.holds["a"] = Hold(id: "a", reason: "test", by: "owner", proof: "owner", pid: nil, startedAt: at, until: at + 600)
        await r.fill(); await r.hub.refreshSync(); await r.hub.refreshBackup()
        let now = start + .seconds(1800)
        await s.restartIfNeeded(now, at: at)
        #expect(calls.count == 0)
        #expect(try await r.ctx.db.get("server.restarted") == nil)
        r.w.holds = [:]; await r.hub.refreshAwake()
        await s.restartIfNeeded(now, at: at)
        #expect(calls.count == 1)
        #expect(try await r.ctx.db.get("server.restarted") != nil)
        await s.restartIfNeeded(now, at: at + 21599)
        #expect(calls.count == 1)
        await s.restartIfNeeded(now, at: at + 21601)
        #expect(calls.count == 2)
    }

    @Test func pulseAllowsASecondChance() async throws {
        let calls = Counter()
        // The grace is long beside the waits, so a busy Mac that sleeps too long changes nothing.
        let p = Pulse(round: 0.1, answer: 30, grace: 3) { if $0 == "round" { calls.add() } }
        defer { p.stop() }
        try await Task.sleep(for: .milliseconds(400))
        #expect(calls.count == 0)
        p.push()
        try await Task.sleep(for: .milliseconds(400))
        #expect(calls.count == 0)
        #expect(try await soon { calls.count == 1 })
    }

    @Test func stoppingDisarmsBothDeadlines() async throws {
        let calls = Counter()
        let p = Pulse(round: 0.05, answer: 0.05, grace: 0.05) { _ in calls.add() }
        p.stop(); p.push(); p.push(answered: true)
        try await Task.sleep(for: .milliseconds(200))
        #expect(calls.count == 0)
    }

    @Test func roundsCannotHideAStuckAnswer() async throws {
        let calls = Counter()
        let p = Pulse(round: 5, answer: 0.05, grace: 0.1) { if $0 == "answer" { calls.add() } }
        defer { p.stop() }
        p.push()
        #expect(try await soon { calls.count == 1 })
    }
}
