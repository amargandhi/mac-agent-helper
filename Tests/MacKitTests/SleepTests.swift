import Foundation
import Synchronization
import Testing
import HelperCore
@testable import MacKit

struct SleepTests {
    private final class Record: Sendable {
        struct Events: Sendable {
            var allowed: [Duration] = [], words: [MacLife] = [], back: [BackAgain] = []
            var backAt: ContinuousClock.Instant?
            var ended = false, cancelled = false, bits: Int? = 15, place = "a"
        }
        let start = ContinuousClock.now
        let events = Mutex(Events())
        var seen: Events { events.withLock { $0 } }
        func allow() { events.withLock { $0.allowed.append(start.duration(to: .now)) } }
        func watch(lid: Bool? = nil) -> SleepWatch {
            let w = SleepWatch(limit: 0.15, capabilities: { self.seen.bits }, lidClosed: { lid }, place: { self.seen.place })
            w.follow(leaving: { l in self.events.withLock { $0.words.append(l) } }, back: { b in self.events.withLock { $0.back.append(b); $0.backAt = .now } })
            return w
        }
    }

    @Test func earlyFinishReleasesOnce() async throws {
        let gate = SleepGate(limit: 0.4), r = Record()
        gate.hold({ r.events.withLock { $0.ended = true } }, allow: {
            #expect(r.seen.ended); r.allow()
        })
        try await Task.sleep(for: .milliseconds(500))
        #expect(r.seen.allowed.count == 1)
        let elapsed = try #require(r.seen.allowed.first)
        #expect(elapsed < .milliseconds(300))
    }

    @Test func limitReleasesOnceAndCancelsWork() async throws {
        let gate = SleepGate(), r = Record()
        gate.hold({
            do { try await Task.sleep(for: .seconds(60)) }
            catch { r.events.withLock { $0.cancelled = Task.isCancelled } }
        }, allow: { r.allow() })
        try await Task.sleep(for: .milliseconds(2100))
        #expect(r.seen.cancelled)
        #expect(r.seen.allowed.count == 1)
        let elapsed = try #require(r.seen.allowed.first)
        #expect(elapsed >= .milliseconds(1800))
        #expect(elapsed < .seconds(2))
    }

    @Test(arguments: [true, false])
    func asksOnceBeforeIdleSleep(_ no: Bool) async throws {
        let r = Record(), w = r.watch(), replies = Mutex<[Bool]>([])
        w.askBeforeSleep { no }
        w.power(0xe000_0270, allow: { replies.withLock { $0.append(false) } }, refuse: { replies.withLock { $0.append(true) } })
        for _ in 0..<100 where replies.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(replies.withLock { $0 } == [no])
        w.power(0xe000_0280) { r.allow() }
        for _ in 0..<100 where r.seen.allowed.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(r.seen.words.first?.asked == true); #expect(r.seen.allowed.count == 1)
    }
    @Test func threeTimeoutsThenAllowUntilAnAnswerComes() async throws {
        let w = SleepWatch(askLimit: 0.05, capabilities: { nil }, lidClosed: { nil }, place: { "" })
        let replies = Mutex<[Bool]>([])
        func send() async throws {
            let count = replies.withLock { $0.count }
            w.power(0xe000_0270, allow: { replies.withLock { $0.append(false) } }, refuse: { replies.withLock { $0.append(true) } })
            for _ in 0..<200 where replies.withLock({ $0.count == count }) { try await Task.sleep(for: .milliseconds(5)) }
        }
        let late: @Sendable () async -> Bool = { try? await Task.sleep(for: .seconds(60)); return false }
        w.askBeforeSleep(late)
        for _ in 0..<5 { try await send() }
        w.askBeforeSleep { false }; try await send()
        w.askBeforeSleep(late); try await send()
        w.stop(); try await send()
        try await Task.sleep(for: .milliseconds(100))
        #expect(replies.withLock { $0 } == [true, true, true, false, false, false, true, false])
    }
    @Test func maySleep() async throws {
        let r = Record(), w = r.watch()
        w.power(0xe000_0270) { r.allow() }
        #expect(r.seen.allowed.count == 1)
        try await Task.sleep(for: .milliseconds(250))
        #expect(r.seen.words.isEmpty)
        #expect(r.seen.allowed.count == 1)
    }

    @Test(arguments: [true, false, nil] as [Bool?])
    func willSleepTwice(lid: Bool?) async throws {
        let r = Record(), w = r.watch(lid: lid), second = Record(), before = Date()
        w.power(0xe000_0280) { r.allow() }
        w.power(0xe000_0280) { second.allow() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(r.seen.allowed.count == 1)
        #expect(second.seen.allowed.count == 1)
        #expect(r.seen.words.count == 1)
        let word = try #require(r.seen.words.first)
        #expect(word.state == .asleep); #expect(word.asked == false)
        #expect(word.because == (lid == true ? .lid : nil))
        #expect((before...Date()).contains(word.at))
    }

    /// A job from another Mac can come while only the network is up. Then macOS gives a few seconds.
    @Test func aDarkWakeLooksAtOnceAndIsNoReturn() async throws {
        let r = Record(), w = r.watch(), looks = Mutex(0)
        w.askBeforeSleep { looks.withLock { $0 += 1 }; return true }
        w.power(0xe000_0300) {}; try await Task.sleep(for: .milliseconds(100)); #expect(looks.withLock { $0 } == 0)
        r.events.withLock { $0.bits = 1 }
        w.power(0xe000_0280) { r.allow() }; try await Task.sleep(for: .milliseconds(250))
        w.power(0xe000_0300) {}; try await Task.sleep(for: .milliseconds(150))
        #expect(looks.withLock { $0 } == 1); #expect(r.seen.back.isEmpty)
    }

    @Test(arguments: [1, nil] as [Int?])
    func wake(bits: Int?) async throws {
        let r = Record(), w = r.watch()
        r.events.withLock { $0.bits = bits }
        w.power(0xe000_0280) { r.allow() }
        try await Task.sleep(for: .milliseconds(250))
        w.power(0xe000_0300) {}
        try await Task.sleep(for: .milliseconds(150))
        if bits == 1 {
            #expect(r.seen.back.isEmpty)
            r.events.withLock { $0.bits = 15 }
        } else { #expect(r.seen.back == [.woke]) }
        w.look(); w.look()
        try await Task.sleep(for: .milliseconds(150))
        #expect(r.seen.back == [.woke])
    }

    @Test func pathsDuringSleep() async throws {
        let r = Record(), w = r.watch()
        w.path(online: true)
        w.power(0xe000_0280) { r.allow() }
        w.path(online: false); w.path(online: true)
        try await Task.sleep(for: .milliseconds(2300))
        #expect(r.seen.words.count == 1)
        #expect(r.seen.back.isEmpty)
        withExtendedLifetime(w) {}
    }

    @Test func movesInTenMinutes() {
        var judge = MoveJudge()
        let rows: [(Double, Bool, String, Double?)] = [
            (0,true,"a",nil), (1,true,"a",nil), (2,true,"b",2), (3,false,"",nil), (4,true,"b",2),
            (5,true,"c",30), (6,true,"d",60), (7,true,"e",120), (8,true,"f",120), (609,true,"g",2)
        ]
        for (time, online, place, wait) in rows {
            let delay = judge.path(online: online, place: place, now: time)
            #expect(delay == wait)
        }
    }

    @Test func laterMoveRestartsTheWait() async throws {
        let r = Record(), w = r.watch()
        w.path(online: true)
        r.events.withLock { $0.place = "b" }; w.path(online: true)
        try await Task.sleep(for: .milliseconds(800))
        r.events.withLock { $0.place = "c" }; w.path(online: true)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(r.seen.back.isEmpty)
        try await Task.sleep(for: .milliseconds(900))
        #expect(r.seen.back == [.moved])
        withExtendedLifetime(w) {}
    }

    @Test(arguments: [true, false])
    func samePlaceKeepsTheWait(online: Bool) async throws {
        // Beside one whose wait does begin again. The first has to be over earlier, however busy this Mac is.
        let r = Record(), w = r.watch(), again = Record(), other = again.watch()
        for (r, w) in [(r, w), (again, other)] { w.path(online: true); r.events.withLock { $0.place = "b" }; w.path(online: true) }
        try await Task.sleep(for: .milliseconds(800))
        w.path(online: online); again.events.withLock { $0.place = "c" }; other.path(online: true)
        for _ in 0..<400 where again.seen.back.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(again.seen.back == [.moved] && r.seen.back == (online ? [.moved] : []))
        if online { #expect(try #require(r.seen.backAt) < #require(again.seen.backAt)) }
        withExtendedLifetime((w, other)) {}
    }

    @Test func wakeKnowsTheNewPlace() async throws {
        let r = Record(), w = r.watch()
        w.path(online: true)
        w.power(0xe000_0280) { r.allow() }
        r.events.withLock { $0.place = "b" }
        w.look(); w.path(online: true)
        try await Task.sleep(for: .milliseconds(2300))
        #expect(r.seen.back == [.woke])
        withExtendedLifetime(w) {}
    }

    @Test func endings() {
        let cases: [(SleepWatch.Asked, MacLife.State, MacLife.Because)] = [(.restart,.off,.restart), (.shutdown,.off,.shutdown), (.logout,.signedOut,.logout)]
        for (asked, state, because) in cases {
            let w = Record().watch()
            #expect(w.ending() == nil)
            w.asked(asked)
            #expect(w.ending()?.state == state)
            #expect(w.ending()?.because == because)
            w.asked(.logout)
            #expect(w.ending()?.because == because)
            #expect(w.ending(now: Date().addingTimeInterval(601)) == nil)
            w.asked(asked); w.asked(.cancelled)
            #expect(w.ending() == nil)
        }
    }
}

struct SleepWindowTests {
    /// The ordinary look falls between the last word and the sleep itself: the Mac is still fully on, and yet it is not back.
    @Test func anOrdinaryLookBeforeTheSleepIsNoWake() async throws {
        let backs = AsyncStream<BackAgain>.makeStream(), n = Mutex(0), w = SleepWatch(limit: 0.2, capabilities: { 15 }, lidClosed: { true }, place: { "a" })
        w.follow(leaving: { _ in }, back: { b in n.withLock { $0 += 1 }; backs.continuation.yield(b) })
        let now = ProcessInfo.processInfo.systemUptime; w.power(0xe000_0280) {}
        w.lookNow(now: now + 5); try await Task.sleep(for: .milliseconds(100)); #expect(n.withLock { $0 } == 0)
        w.lookNow(now: now + 30); for await b in backs.stream { #expect(b == .woke); break }
        w.lookNow(now: now + 60); try await Task.sleep(for: .milliseconds(50)); #expect(n.withLock { $0 } == 1)
    }
}
