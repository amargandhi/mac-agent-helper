import Foundation
import Testing
import HelperCore
@testable import HelperServer

@Suite struct LiveTests {
    @Test func renewalsShareOneLeaseAndItExpiresWithoutAStop() {
        let start = ContinuousClock.now
        var lease = LiveLease()
        #expect(!lease.active(start))
        let first = lease.renew(start, every: 2)
        let second = lease.renew(start + .seconds(1), every: 2)
        let due = lease.renew(start + .seconds(2), every: 2)
        #expect(first && !second && due)
        #expect(lease.active(start + .seconds(5)))
        #expect(!lease.active(start + .seconds(6)))
        let slower = lease.renew(start + .seconds(7), every: 8)
        let early = lease.renew(start + .seconds(11), every: 8)
        #expect(slower && !early)
    }

    private static func window(_ at: Date = Date(), cpu: Double = 25, sent: Date? = nil, mac: String = "far") -> LiveWindow {
        var w = LiveWindow(mac: mac)
        w.add(LivePoint(at: at, cpu: cpu, memory: nil, gpu: 5, working: nil))
        w.sentAt = sent?.timeIntervalSince1970; return w
    }
    private static func part(_ a: Answer) throws -> LiveWindow { try Wire.decode(LiveWindow.self, from: #require(a.data)) }

    private actor Counter {
        var samples = 0
        func sample(after seconds: Double = 0) async throws -> LiveWindow {
            samples += 1; if seconds > 0 { try await Task.sleep(for: .seconds(seconds)) }
            return LiveTests.window(mac: "mini")
        }
    }
    @Test func readersOfThisMacShareOneLook() async throws {
        let feed = LiveFeed("mini", patience: 60), counter = Counter()
        async let a = feed.read(after: nil, every: 4) { try await counter.sample() }
        async let b = feed.read(after: nil, every: 4) { try await counter.sample() }
        let (one, two) = try await (a, b)
        #expect(one.data == two.data)
        #expect(await counter.samples == 1)
    }
    @Test func aReaderThatWaitsIsWokenByTheNextReading() async throws {
        let feed = LiveFeed("mini", patience: 60), counter = Counter()
        let first = try Self.part(await feed.read(after: nil, every: 2) { try await counter.sample() })
        // Three at once are one more look, and none of them comes back with nothing.
        try await withThrowingTaskGroup(of: LiveWindow.self) { g in
            for _ in 0..<3 { g.addTask { try Self.part(await feed.read(after: first.cursor, every: 2, ask: .next) { try await counter.sample() }) } }
            for try await w in g { #expect(w.points.count == 1 && w.cursor! > first.cursor!) }
        }
        #expect(await counter.samples == 2)
    }
    @Test func aLookThatIsSlowIsFinishedAndKept() async throws {
        let feed = LiveFeed("mini", patience: 0.05), counter = Counter()
        await feed.record(LivePoint(at: Date(timeIntervalSinceNow: -30), cpu: 1, memory: nil, gpu: nil, working: nil))
        let early = try Self.part(await feed.read(after: nil, every: 2) { try await counter.sample(after: 0.4) })
        #expect(early.stale && early.points.map(\.cpu) == [1])
        for _ in 0..<600 {
            let w = try Self.part(await feed.read(after: nil, every: 2, ask: .kept) { throw Failure(.failed, "Not asked") })
            if w.points.last?.cpu == 25 { #expect(await counter.samples == 1); return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("The look was thrown away")
    }

    /// A stand-in for the connection to another Mac. A test says when a line comes and when it ends.
    private actor Wires {
        var opened = 0, open = 0, cursors: [Double?] = [], line: (@Sendable (LiveWindow) async -> Void)?, first: LiveWindow?, isAway = false, end: AsyncStream<Void>.Continuation?
        func set(first: LiveWindow?) { self.first = first }
        func set(away: Bool) { isAway = away }
        func follow(_ after: Double?, _ take: @escaping @Sendable (LiveWindow) async -> Void) async throws {
            opened += 1; cursors.append(after)
            if isAway { throw Failure(.peerDown, "Away", retry: "safe") }
            // Delivering the first reading can resume the reader, which may immediately disconnect.
            // Make the end visible before yielding, even if nobody has started waiting yet.
            let (closed, handle) = AsyncStream<Void>.makeStream()
            end = handle
            open += 1; line = take; if let first { await take(first) }
            for await _ in closed {}
            open -= 1; throw Failure(.peerDown, "Ended", retry: "safe")
        }
        func send(_ w: LiveWindow) async { await line?(w) }
        func cut() { end?.finish(); end = nil }
    }
    private static func remote(_ w: Wires, clock: (@Sendable () -> (wall: Double, steady: Double))? = nil) -> (feed: RemoteLive, read: @Sendable (Double?, LiveAsk) async throws -> LiveWindow) {
        let feed = clock.map { RemoteLive("mini", clock: $0) } ?? RemoteLive("mini")
        return (feed, { after, ask in try Self.part(await feed.read(after: after, ask: ask) { try await w.follow($0, $1) }) })
    }
    private static func until(_ what: () async -> Bool) async { for _ in 0..<1200 { if await what() { return }; try? await Task.sleep(for: .milliseconds(25)) }; Issue.record("It did not happen") }

    @Test func oneConnectionServesEverybodyAndEachReadingComesAtOnce() async throws {
        let w = Wires(); await w.set(first: Self.window(sent: Date()))
        let (_, read) = Self.remote(w)
        let first = try await read(nil, .now)
        #expect(!first.stale && first.points.count == 1 && first.mac == "mini" && first.sentAt == nil)
        async let a = read(first.cursor, .next); async let b = read(first.cursor, .next); async let c = read(first.cursor, .next)
        try await Task.sleep(for: .milliseconds(100))
        await w.send(Self.window(cpu: 80, sent: Date()))
        for x in try await [a, b, c] { #expect(x.points.map(\.cpu) == [80]) }
        #expect(await w.opened == 1)
    }
    @Test func clocksThatDifferDoNotMakeAReadingOld() async throws {
        let far = Date(timeIntervalSinceNow: 10), before = Date(timeIntervalSinceNow: -120)
        var whole = LiveWindow(mac: "far")
        whole.add(LivePoint(at: far.addingTimeInterval(-60), cpu: 7, memory: nil, gpu: nil, working: nil))
        whole.add(LivePoint(at: far, cpu: 8, memory: nil, gpu: nil, working: nil)); whole.sentAt = far.timeIntervalSince1970
        for ahead in [10.0, 0, -3600] {
            var sent = whole.moved(by: ahead - 10); sent.sentAt = whole.sentAt! + ahead - 10
            let w = Wires(); await w.set(first: sent)
            let got = try await Self.remote(w).read(nil, .now)
            #expect(!got.stale && got.points.count == 2)
            #expect(abs(got.cursor! - Date().timeIntervalSince1970) < 5 && got.points[0].at > before.timeIntervalSince1970)
        }
    }
    @Test func whatThatMacItselfCallsOldStaysOld() async throws {
        let w = Wires(); var x = Self.window(Date(timeIntervalSinceNow: -50), sent: Date(timeIntervalSinceNow: 10)); x.stale = true; await w.set(first: x)
        let a = try await RemoteLive("mini").read(after: nil) { try await w.follow($0, $1) }
        #expect(a.facts.first?.state == .lastKnown && (55...70).contains(a.facts.first?.ageSeconds ?? 0))
    }
    @Test func aClockThatIsSetHereMovesWhatIsKept() async throws {
        // LiveWindow rounds to milliseconds. Give the readings distinct times even on a fast Mac.
        let clocks = Clocks(), w = Wires(), far = Date(timeIntervalSince1970: 1_800_000_000)
        await w.set(first: Self.window(far, sent: far))
        let (_, read) = Self.remote(w, clock: {
            let elapsed = clocks.time
            return (far.timeIntervalSince1970 + elapsed - (elapsed > 0 ? 300 : 0), 90_000 + elapsed)
        })
        let cursor = try #require(try await read(nil, .now).cursor)
        clocks.time = 2
        await w.send(Self.window(far + 2, cpu: 80, sent: far + 2))
        let after = try await read(cursor, .kept)
        #expect(after.reset == true)
        #expect(after.points.map(\.at) == [cursor - 300, cursor - 298])
        #expect(after.points.map(\.cpu) == [25, 80])
    }
    /// Both Macs' clocks in a test's hand. `set`: how far that Mac's time of day has been put forward. It was started 5,000 s ago, this one 90,000.
    private final class Clocks: @unchecked Sendable {
        private let lock = NSLock(), began = Date().timeIntervalSince1970 - 100; private var t = 0.0; var set = 0.0, up = 5000.0
        var time: Double { get { lock.withLock { t } } set { lock.withLock { t = newValue } } }
        var here: (wall: Double, steady: Double) { (began + time, 90_000 + time) }
        /// A reading taken and sent at `at`, by that Mac's own clocks.
        func line(_ at: Double, cpu: Double) -> LiveWindow {
            var w = LiveWindow(mac: "far"); w.add(LivePoint(at: Date(timeIntervalSince1970: began + at + set), cpu: cpu, memory: nil, gpu: nil, working: nil))
            w.sentAt = began + at + set; w.sentUp = up + at; return w
        }
        func places(_ w: LiveWindow) -> [Double] { w.points.map { (($0.at - began) * 10).rounded() / 10 } }
    }
    /// On a weak line some readings come seconds late and then all at once. They are as old as they are, and nothing before them is lost.
    @Test(arguments: [0.0, 10, -3600]) func aLineThatWasHeldUpIsNotAClockThatWasSet(ahead: Double) async throws {
        let c = Clocks(), w = Wires(); c.set = ahead; await w.set(first: c.line(0, cpu: 1))
        let (_, read) = Self.remote(w, clock: { c.here }); _ = try await read(nil, .now)
        for (at, came) in [(2.0, 2.0), (4, 9), (6, 9), (8, 9), (10, 10)] { c.time = came; await w.send(c.line(at, cpu: at)) }
        #expect(c.places(try await read(nil, .kept)) == [0, 2, 4, 6, 8, 10])
    }
    @Test func aFirstLineThatWasHeldUpIsPutRightByTheNext() async throws {
        let c = Clocks(), w = Wires(); c.time = 4; await w.set(first: c.line(0, cpu: 1))
        let (_, read) = Self.remote(w, clock: { c.here }), first = try await read(nil, .now)
        #expect(c.places(first) == [4])
        c.time = 5; await w.send(c.line(5, cpu: 5))
        let next = try await read(first.cursor, .next)
        #expect(next.reset == true && c.places(next) == [0, 5])
    }
    @Test func aClockThatIsSetThereLeavesWhatIsKeptWhereItIs() async throws {
        for by in [600.0, -600] {
            let c = Clocks(), w = Wires(); await w.set(first: c.line(0, cpu: 1))
            let (_, read) = Self.remote(w, clock: { c.here }); _ = try await read(nil, .now)
            c.time = 2; await w.send(c.line(2, cpu: 2)); c.set = by; c.time = 4
            var x = c.line(4, cpu: 4); if by < 0 { x.reset = true }; await w.send(x)
            #expect(c.places(try await read(nil, .kept)) == [0, 2, 4])
        }
    }
    @Test func aMacThatWasStartedAnewKeepsItsPlace() async throws {
        for (at, up) in [(60.0, -50.0), (20_000, -10_000)] {          // on for a shorter time than before, and for longer
            let c = Clocks(), w = Wires(); await w.set(first: c.line(0, cpu: 1))
            let (_, read) = Self.remote(w, clock: { c.here }); _ = try await read(nil, .now)
            c.time = at; c.up = up; await w.send(c.line(at, cpu: 2)); c.time = at + 2; await w.send(c.line(at + 2, cpu: 3))
            let kept = try await read(nil, .kept); #expect(c.places(kept) == (at < 600 ? [0] : []) + [at, at + 2])
        }
    }
    /// One that answers once and falls over each time is not opened several times a second.
    @Test func aConnectionThatAlwaysEndsAtOnceIsOpenedLessAndLess() async throws {
        let w = Wires(); await w.set(first: Self.window(sent: Date()))
        let (feed, read) = Self.remote(w), end = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < end { _ = try? await read(nil, .now); await w.cut(); try await Task.sleep(for: .milliseconds(50)) }
        #expect((2...4).contains(await w.opened)); await feed.end()
    }
    @Test(.timeLimit(.minutes(1))) func disconnectDuringFirstDeliveryEndsTheSimulatedLink() async {
        let w = Wires()
        await w.set(first: Self.window(sent: Date()))
        await #expect(throws: Failure.self) {
            try await w.follow(nil) { _ in await w.cut() }
        }
        #expect(await w.open == 0)
    }

    @Test(.timeLimit(.minutes(1))) func aConnectionThatEndsIsOpenedAgainFromWhereItWas() async throws {
        // The cursor is rounded to milliseconds. Even an immediate disconnect must be
        // followed by a distinct sample, as it is on the two-second live stream.
        let w = Wires(), at = Date(timeIntervalSinceNow: -2)
        await w.set(first: Self.window(at, sent: Date()))
        let (feed, read) = Self.remote(w)
        let first = try await read(nil, .now)
        await w.cut()
        let lost = try await read(first.cursor, .next)
        #expect(lost.stale && lost.points.isEmpty)
        await w.set(first: Self.window(cpu: 80, sent: Date()))
        let deadline = ContinuousClock.now + .seconds(15)
        var latest: LiveWindow?
        repeat {
            latest = try await read(first.cursor, .next)
        } while latest?.points.isEmpty == true && ContinuousClock.now < deadline
        #expect(latest?.points.last?.cpu == 80)
        #expect(await w.cursors.count == 2)
        #expect(await w.cursors.last == at.timeIntervalSince1970.rounded3)
        await feed.end()
        await Self.until { await w.open == 0 }
    }
    @Test func aMacThatIsAwayIsTriedWithGrowingPausesAndAtOnceWhenItIsBack() async throws {
        // The first pause is one second. Where this Mac was so busy that both questions together took longer, the second one was right to try again: such a round shows nothing.
        for _ in 0..<20 {
            let w = Wires(); await w.set(away: true)
            let (feed, read) = Self.remote(w), begin = ContinuousClock.now
            await #expect(throws: Failure.self) { _ = try await read(nil, .now) }
            do { _ = try await read(nil, .now); Issue.record("There is nothing to show") } catch let f as Failure { #expect((1...3).contains(f.retryAfter ?? 0) && f.code == .peerDown) }
            let opened = await w.opened; guard ContinuousClock.now - begin < .milliseconds(900) else { #expect(opened <= 3); await feed.end(); continue }
            #expect(opened == 1)
            await w.set(away: false); await w.set(first: Self.window(sent: Date()))
            await feed.again()
            #expect(try await !read(nil, .now).stale)
            #expect(await w.opened == 2)
            return
        }
        Issue.record("This Mac was too busy in every round")
    }
    @Test func nobodyLookingClosesTheConnection() async throws {
        let w = Wires(); await w.set(first: Self.window(sent: Date()))
        let (feed, read) = Self.remote(w); _ = try await read(nil, .now)
        #expect(await feed.isOpen)
        try await Task.sleep(for: RemoteLive.lease + .milliseconds(200))
        await w.send(Self.window(sent: Date()))
        await Self.until { await w.open == 0 }
        #expect(await !feed.isOpen)
        #expect(await w.opened == 1)
    }

    @Test func ringLimitsAgeAndSizeAndOnlySendsChanges() throws {
        var w = LiveWindow(mac: "mini")
        func point(_ n: Int) -> LivePoint {
            LivePoint(at: Date(timeIntervalSince1970: Double(n)), cpu: 18, memory: 52, gpu: nil, working: 1)
        }
        let detail = LiveDetail(nil, connection: nil)
        for n in 0...800 { w.add(point(n), detail: detail) }
        #expect(w.points.count == LiveWindow.capacity)
        #expect(try Wire.encoder().encode(w).count <= LiveWindow.maxBytes)
        let next = w.since(798, now: 800)
        #expect(next.points.map(\.at) == [799, 800])
        #expect(next.spacing == [1, 1] && next.detail == nil)
        var fresh = LiveWindow(mac: "mini")
        fresh.add(point(801), detail: detail)
        var merged = w
        merged.merge(fresh)
        #expect(merged.since(800, now: 801).detail == nil)
        w.add(point(1400)); w.add(point(1400))
        #expect(w.points.map(\.at) == [800, 1400])
        #expect(w.since(nil, now: 1401).points == [point(1400)])
    }

    @Test func movingTheClockBackReplacesTheWindowAtBothEnds() {
        var source = LiveWindow(mac: "mini")
        func point(_ at: Double) -> LivePoint {
            LivePoint(at: Date(timeIntervalSince1970: at), cpu: 3, memory: 4, gpu: nil, working: nil)
        }
        source.add(point(900))
        var peer = source, client = source
        source.add(point(800)); source.add(point(804))
        peer.merge(source.since(peer.cursor, now: 804))
        let answer = peer.since(client.cursor, now: 804)
        #expect(answer.reset == true)
        client.merge(answer)
        #expect(client.points == [point(800), point(804)])
        source.add(point(808))
        #expect(source.since(client.cursor, now: 808).points == [point(808)])
    }

    @Test func expiredHistoryStillReportsAge() async throws {
        let feed = LiveFeed("mini")
        let p = LivePoint(at: Date(timeIntervalSinceNow: -610), cpu: 10, memory: nil, gpu: nil, working: nil)
        await feed.record(p)
        let a = try await feed.read(after: nil, every: 4) { throw Failure(.failed, "Busy") }
        let window = try Self.part(a)
        #expect(window.stale && window.points.isEmpty && window.lastKnownAt == p.at)
        #expect((a.facts.first?.ageSeconds ?? 0) > 600)
    }

    @Test func aHostThatFinishesFirstGetsThisRoundsAgentCount() async throws {
        let r = try await Rig(); defer { r.done() }
        await r.hub.refreshAgents()
        let began = Date()
        await r.hub.refreshHost()
        r.w.agents = [AgentRun(id: "a", pid: 4, tool: "codex", host: "T3", project: nil, startedAt: nil, cpuPercent: 1, busy: true)]
        await r.hub.refreshAgents()
        await r.hub.recordLook(since: began)
        let a = try await r.hub.localLive.read(after: nil, every: 2) { throw Failure(.failed, "Away") }
        let window = try Wire.decode(LiveWindow.self, from: #require(a.data))
        #expect(window.points.last?.working == 1)
    }

    @Test func aMacThatIsOnlyWarmFromItsWorkKeepsThePace() {
        #expect(Hub.liveStep(heat: .nominal, lowPower: false, battery: false) == 2)
        #expect(Hub.liveStep(heat: .fair, lowPower: false, battery: false) == 2)
        #expect(Hub.liveStep(heat: .serious, lowPower: false, battery: false) == 4)
        #expect(Hub.liveStep(heat: .nominal, lowPower: true, battery: false) == 4)
        #expect(Hub.liveStep(heat: .nominal, lowPower: false, battery: true) == 4)
    }

    @Test func freeSpaceFromALiveLookShowsEverywhereButNotEachSmallStep() async throws {
        let r = try await Rig(); defer { r.done() }
        await r.hub.refreshDrives(); let id = r.w.drives[0].id, before = r.hub.changes.stamp(.drives)
        await r.hub.freeNow(r.hub.macID, [.init(id: id, free: 40_300_000_000)])
        #expect(r.hub.changes.stamp(.drives) == before)
        await r.hub.freeNow(r.hub.macID, [.init(id: id, free: 31_050_000_000), .init(id: "gone", free: 1)])
        #expect(await r.hub.drives.value?.map(\.freeBytes) == [31_000_000_000])
        await r.hub.freeNow(r.hub.macID, [.init(id: id, free: 20_000_000_000)])          // a moment later: not again yet
        #expect(await r.hub.drives.value?.map(\.freeBytes) == [31_000_000_000])
    }

    @Test func threeMinutePeersRunOnEveryThirdRestingBeat() {
        var beat = Beat()
        let i = beat.add(180, first: 0)
        var time = 0.0, starts: [Double] = []
        for _ in 0...9 {
            if beat.due(time, heavy: false, resting: true).contains(i) { starts.append(time); beat.ended(i) }
            let pause = beat.pause(time, resting: true)
            time += pause.seconds + pause.slack
        }
        #expect(starts == [0, 171, 342, 513])
    }

    @Test func olderSettingsAndShorterIntervals() throws {
        let before = Config(macID: "mini", macTitle: "Mini")
        let bytes = try Wire.encoder().encode(before)
        #expect(!String(decoding: bytes, as: UTF8.self).contains("refreshSeconds"))
        var c = try Wire.decoder().decode(Config.self, from: bytes)
        for kind in RefreshKind.allCases {
            #expect(c.interval(kind) == kind.automatic)
            c.refreshSeconds = [kind.rawValue: 1]
            #expect(c.interval(kind) == kind.automatic)
        }
        var beat = Beat()
        let i = beat.add(300, first: 0)
        #expect(beat.due(0, heavy: false) == [i]); beat.ended(i)
        c.choose(.chats, "120")
        let seconds = try #require(Scheduler.cadence("usage", c, slow: false))
        #expect(seconds == 120 && Scheduler.cadence("usage", c, slow: true) == 360)
        beat.interval(i, seconds)
        #expect(beat.due(120, heavy: false) == [i])
    }

    @Test func catalogueChecksTheFloorAndUndoRestoresAutomatic() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }
        #expect(await r.set(["refresh.local": 1]).error?.code == .usage)
        #expect(await r.set(["accounts.check_every_min": 4]).error?.code == .usage)
        let report = await r.ask("setup", ["field": "refresh"])
        let fields = try Wire.decode([SetupField].self, from: #require(report.data))
        #expect(fields.count == 6 && fields.contains { $0.id == "accounts.check_every_min" })
        let saved = await r.set(["refresh.local": "30", "refresh.peers": 120, "refresh.prices": "172800"])
        #expect(saved.error == nil)
        let c = await r.server.hub.currentConfig()
        #expect(c.interval(.local) == 30 && c.interval(.peers) == 120 && c.interval(.prices) == 172800)
        #expect(await r.ask("setup-set", ["action": "undo"]).error == nil)
        #expect(await r.config.refreshSeconds == nil)
    }
}
private extension Double { var rounded3: Double { (self * 1000).rounded() / 1000 } }
