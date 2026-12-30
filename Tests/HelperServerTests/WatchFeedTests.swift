import Foundation
import HelperCore
import Testing
@testable import HelperServer
@testable import HistoryKit

/// The feed behind Watch as a whole: who looks at what, on this Mac and on several others, and that nothing goes on when nobody does.
@Suite struct WatchFeedTests {
    /// Another Mac: its own feed and desk, and its MacAgentHelper that writes a line for each reading. A test sets its clock, how slow its line is, and how old its version.
    private actor Far {
        let id: String, feed: LiveFeed
        var ahead = 0.0, late = 0.0, isOld = false, isAway = false, agents: [AgentRun] = []
        private(set) var looks = 0, sensors = 0, open = 0, opened = 0, cut = 0
        init(_ id: String, agents: [AgentRun] = [], late: Double = 0, isOld: Bool = false) { self.id = id; self.agents = agents; self.late = late; self.isOld = isOld; feed = LiveFeed(id, patience: 60) }
        func set(agents: [AgentRun]) { self.agents = agents }
        func set(ahead: Double) { self.ahead = ahead }
        func set(away: Bool) { isAway = away; if away { cut = opened } }
        func breaks() { cut = opened }
        func sample() async -> LiveWindow {
            looks += 1; var w = LiveWindow(mac: id); w.add(LivePoint(at: Date(), cpu: Double(looks), memory: nil, gpu: nil, working: nil)); w.every = 2
            if await feed.look.contains(.sensors) { sensors += 1 }
            let id = id; if let d = await feed.watchDesk({ WatchDesk(db: nil, mac: id) }) { var s = WatchDesk.Sources(); s.runs = agents; s.needs = { [] }; w.watch = await d.look(s) }
            return w
        }
        func follow(_ after: Double?, _ look: @escaping @Sendable () async -> LiveLook, _ take: @escaping @Sendable (LiveWindow) async -> Void) async throws {
            guard !isAway else { throw Failure(.peerDown, "Away", retry: "safe") }
            opened += 1; open += 1; let mine = opened, viewer = "line-\(mine)"; defer { open -= 1 }
            var cursor = after.map { $0 - ahead }, mark: String?, was = ahead, isFirst = true, why: Error = Failure(.peerDown, "Ended", retry: "safe")
            do {
                while mine > cut {
                    try Task.checkCancellation()
                    let l = isOld ? [] : await look(); if was != ahead { was = ahead; mark = nil }
                    var w = try WatchFeedTests.part(await feed.read(after: cursor, every: 2, ask: isFirst ? .now : .next, look: l, who: l.contains(.watch) ? viewer : "", mark: mark) { await self.sample() })
                    isFirst = false; cursor = w.cursor ?? cursor; mark = w.watch?.mark ?? mark
                    let watch = w.watch?.moved(by: ahead), t = LiveWindow.clocks(); w = w.moved(by: ahead); w.watch = watch; w.sentAt = t.wall + ahead; w.sentUp = t.steady + 5000
                    if late > 0 { try await Task.sleep(for: .seconds(late)) }
                    guard mine > cut else { break }; await take(w)
                }
            } catch { why = error }
            await feed.stop(viewer); throw why
        }
    }
    /// One screen that watches one Mac, as the app does it.
    private actor Screen {
        let name: String, feed: RemoteLive, far: Far; private(set) var have: LiveWindow?, got: [LiveWindow] = [], errors = 0, firstAt: ContinuousClock.Instant?
        init(_ name: String, _ feed: RemoteLive, _ far: Far) { self.name = name; self.feed = feed; self.far = far }
        @discardableResult func look() async throws -> LiveWindow {
            let far = far, a = try await feed.read(after: have?.cursor, ask: have?.cursor == nil ? .now : .next, look: .watch, who: name, mark: have?.watch?.mark) { [weak feed] after, take in try await far.follow(after, { [weak feed] in await feed?.look ?? [] }, take) }
            let w = try WatchFeedTests.part(a); if have == nil { have = LiveWindow(mac: w.mac) }; have!.merge(w); got.append(w); if w.watch != nil, firstAt == nil { firstAt = .now }; return w
        }
        func look(for seconds: Double) async { let end = ContinuousClock.now + .seconds(seconds); while ContinuousClock.now < end { do { try await look() } catch { errors += 1; try? await Task.sleep(for: .milliseconds(500)) } } }
        func look(until: (LiveWindow) -> Bool) async { for _ in 0..<60 { _ = try? await look(); if let have, until(have) { return } }; Issue.record("It never came") }
    }
    fileprivate static func part(_ a: Answer) throws -> LiveWindow { try Wire.decode(LiveWindow.self, from: #require(a.data)) }
    private static func until(_ seconds: Double = 60, _ what: () async -> Bool) async -> Double {
        let began = ContinuousClock.now; while ContinuousClock.now - began < .seconds(seconds) { if await what() { return (ContinuousClock.now - began) / .seconds(1) }; try? await Task.sleep(for: .milliseconds(20)) }; Issue.record("It did not happen"); return seconds
    }

    // MARK: This Mac
    /// Counts what is done before, during and after somebody watches.
    @Test func afterTheLastStopNothingIsReadAnyMore() async throws {
        actor Mac {
            let feed = LiveFeed("pro", patience: 60), db: Database; var sensors = 0, programs = 0, desk: WatchDesk?
            init(_ db: Database) { self.db = db }
            func sample() async -> LiveWindow {
                var w = LiveWindow(mac: "pro"); w.add(LivePoint(at: Date(), cpu: 5, memory: 5, gpu: nil, working: nil)); let l = await feed.look; if l.contains(.sensors) { sensors += 1 }; if l.contains(.programs) { programs += 1 }
                let db = db; if let d = await feed.watchDesk({ WatchDesk(db: db, mac: "pro") }) { desk = d; var s = WatchDesk.Sources(); s.runs = [agent(1)]; w.watch = await d.look(s) }; return w
            }
            func looks(_ who: String, _ look: LiveLook, times: Int) async throws -> LiveWindow {
                var have: LiveWindow?; for _ in 0..<times { let w = try WatchFeedTests.part(await feed.read(after: have?.cursor, every: 2, ask: have == nil ? .now : .next, look: look, who: who, mark: have?.watch?.mark) { await self.sample() }); if have == nil { have = LiveWindow(mac: "pro") }; have!.merge(w) }; return have!
            }
            var counts: [Int] { get async { [await feed.samples, sensors, programs, await desk?.reads.looks ?? 0, await desk?.isOpen == true ? 1 : 0, await feed.isWatched ? 1 : 0] } }
        }
        let m = try await WatchMac(), mac = Mac(m.context.db); try await m.add([WatchMac.reply("1", Date().timeIntervalSince1970, ago: 5, out: 10)])
        #expect(await mac.counts == [0, 0, 0, 0, 0, 0])
        // Two screens of the same Mac are one look every two seconds. Only one of them shows the sensors.
        async let one = mac.looks("one", [.watch, .sensors, .programs], times: 3); async let two = mac.looks("two", .watch, times: 3); let (a, b) = try await (one, two)
        #expect(a.watch?.agents.count == 1 && b.watch?.agents == a.watch?.agents && b.watch?.burn?.bars.tokens == 10 && b.stats == nil)
        let during = await mac.counts; #expect((3...4).contains(during[0]) && during[1] >= during[0] - 1 && during[2] == during[1] && during[3] == during[0] && during[4] == 1 && during[5] == 1, "\(during)")
        // One stops. The other goes on, and the sensors do not.
        await mac.feed.stop("one"); let c = try await mac.looks("two", .watch, times: 2); #expect(c.watch != nil)
        let alone = await mac.counts; #expect(alone[0] > during[0] && alone[1] == during[1] && alone[4] == 1 && alone[5] == 1, "\(alone)")
        await mac.feed.stop("two"); let after = await mac.counts; #expect(after[4] == 0 && after[5] == 0 && after[0] == alone[0], "\(after)")
        try await Task.sleep(for: .seconds(5)); let later = await mac.counts; #expect(later == after, "\(later)")
        #expect(await mac.feed.look.isEmpty)
    }
    @Test func aScreenThatDiesIsFoundOutByItself() async throws {
        let far = Far("pro", agents: [agent(1)]), feed = far.feed; _ = try await feed.read(after: nil, every: 2, look: [.watch, .sensors], who: "dead") { await far.sample() }
        #expect(await feed.isWatched); let took = await Self.until(20) { await !feed.isWatched }; #expect(took < 12.5, "\(took)"); #expect(await far.looks == 1)
    }
    @Test func aScreenThatStopsWhileItsQuestionWaitsGetsNothingMore() async throws {
        let far = Far("pro"), feed = far.feed, first = try Self.part(await feed.read(after: nil, every: 4, look: .watch, who: "a") { await far.sample() })
        let waits = Task { try await feed.read(after: first.cursor, every: 4, ask: .next, look: .watch, who: "a", mark: first.watch?.mark) { await far.sample() } }
        try await Task.sleep(for: .milliseconds(300)); await feed.stop("a"); await #expect(throws: CancellationError.self) { _ = try await waits.value }; #expect(await far.looks == 1); #expect(await !feed.isWatched)
    }
    /// Through the door that every screen uses.
    @Test func theOrdinaryQuestionCarriesIt() async throws {
        let r = try await Rig(); defer { r.done() }
        r.w.agents = [agent(1), agent(2, false)]; await r.fill()
        let ask = WatchAsk(mac: nil), a = await r.ask("live", ask.args(nil), as: Rig.app), w = try Self.part(a)
        #expect(w.watch?.whole == true && w.watch?.agents.map(\.id) == [Text.shortHash("claude:1")] && w.watch?.counts?.working == 1 && w.stats != nil)
        var have = LiveWindow(mac: w.mac); have.merge(w); let next = try Self.part(await r.ask("live", ask.args(have), as: Rig.app)); #expect(next.watch?.whole == nil && next.watch?.agents.isEmpty == true && next.points.count == 1)
        #expect(await r.hub.localLive.isWatched); #expect(await r.ask("live", ask.stop, as: Rig.app).error == nil); #expect(await !r.hub.localLive.isWatched)
        // Who does not ask for it gets none, and nothing is put together for it.
        #expect(try Self.part(await r.ask("live", as: Rig.app)).watch == nil); #expect(await !r.hub.localLive.isWatched)
        #expect(await r.ask("live", ["stop": true], as: Rig.app).error?.code == .usage); #expect(await r.ask("live", ["watch": true, "viewer": "a b"], as: Rig.app).error?.code == .usage)
    }

    /// The limits are looked at more often while somebody watches, and only then.
    @Test func theLimitsAreWatchedAsLongAsSomebodyLooks() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let said = { r.w.acts.filter { $0.hasPrefix("limits ") } }
        _ = await r.ask("live", as: Rig.app); _ = await r.ask("live", ["sensors": true], as: Rig.app); #expect(said().isEmpty, "who does not watch asks for nothing more")
        let ask = WatchAsk(mac: nil); _ = await r.ask("live", ask.args(nil), as: Rig.app); #expect(try await soon { said() == ["limits watched"] })
        _ = await r.ask("live", ask.stop, as: Rig.app); #expect(try await soon { said() == ["limits watched", "limits left"] })
        // One that dies is found out by the lease.
        _ = await r.ask("live", WatchAsk(mac: nil).args(nil), as: Rig.app); #expect(try await soon { said() == ["limits watched", "limits left", "limits watched", "limits left"] })
    }

    // MARK: Other Macs
    @Test func severalMacsAreIndependentOfEachOther() async throws {
        let quick = Far("quick", agents: (1...25).map { agent($0) }), slow = Far("slow", agents: [agent(1)], late: 1.6), old = Far("old", agents: [agent(1)], isOld: true), away = Far("away"); await away.set(away: true)
        let feeds = [quick, slow, old, away].map { (RemoteLive($0.id), $0) }, screens = feeds.map { Screen("s", $0.0, $0.1) }, began = ContinuousClock.now
        await withTaskGroup(of: Void.self) { g in for s in screens { g.addTask { await s.look(for: 11) } } }
        let q = await screens[0].have; #expect(q?.watch?.agents.count == 25 && q?.watch?.counts?.listed == 25 && q?.watch?.more == nil && (q?.points.count ?? 0) >= 4)
        let first = await screens[0].firstAt; #expect(first.map { $0 - began < .seconds(4) } == true)
        let s = await screens[1].have; #expect(s?.watch?.agents.count == 1 && (s?.points.count ?? 0) >= 2)
        let o = await screens[2].have; #expect(o?.watch == nil && o?.noWatch == true && (o?.points.count ?? 0) >= 4, "an older one still gives its readings")
        #expect(await screens[3].have == nil); #expect(await screens[3].errors > 0); #expect(await quick.opened == 1); for f in feeds { await f.0.end() }
        for f in [quick, slow, old] { _ = await Self.until { await f.open == 0 } }; #expect(await !quick.feed.isWatched)
    }
    @Test func stopReachesTheOtherMacAndCutsOffNobodyElse() async throws {
        let far = Far("mini", agents: [agent(1)]), feed = RemoteLive("mini"), a = Screen("a", feed, far), b = Screen("b", feed, far)
        await a.look { $0.watch != nil }; await b.look { $0.watch != nil }; #expect(await far.opened == 1)
        await feed.stop("a"); let had = await b.got.count; await b.look(for: 4.5); #expect(await b.got.count >= had + 2); #expect(await far.open == 1); #expect(await b.have?.stale == false)
        await feed.stop("b"); let took = await Self.until { let there = await far.open == 0; return await !far.feed.isWatched && there }; #expect(took < 1, "\(took)")
        let looks = await far.looks; try await Task.sleep(for: .seconds(5)); #expect(await far.looks == looks); #expect(await far.opened == 1); #expect(await !feed.isOpen)
    }
    @Test func aScreenOfAnotherMacThatDiesLetsBothEndsGo() async throws {
        let far = Far("mini", agents: [agent(1)]), feed = RemoteLive("mini"), a = Screen("a", feed, far); await a.look { $0.watch != nil }
        let took = await Self.until(30) { let there = await far.open == 0, here = await feed.isOpen; return await !far.feed.isWatched && there && !here }; #expect(took < 16, "\(took)")
        #expect(await far.sensors == 0)
    }
    @Test func aLineThatBreaksIsTakenUpAgainAndTheGapStaysOne() async throws {
        let far = Far("mini", agents: [agent(1), agent(2)]), feed = RemoteLive("mini"), a = Screen("a", feed, far); await a.look { $0.watch?.agents.count == 2 }
        let before = await a.have; await far.set(away: true); await far.set(agents: [agent(2), agent(3)])
        await a.look { $0.stale }; let lost = await a.have; #expect(lost?.watch?.agents.count == 2 && lost?.watch?.at == before?.watch?.at, "what was known stays, as old as it is")
        try await Task.sleep(for: .seconds(6)); await far.set(away: false); await feed.again()
        await a.look { $0.watch?.agents.contains { $0.id == Text.shortHash("claude:3") } == true }
        let now = await a.have; #expect(now?.watch?.agents.map(\.id).sorted() == [2, 3].map { Text.shortHash("claude:\($0)") }.sorted() && now?.stale == false)
        let times = now?.points.map(\.at) ?? []; #expect(zip(times, times.dropFirst()).contains { $1 - $0 > 5 }, "no reading is made up for the time between"); #expect((2...3).contains(await far.opened)); await feed.end()
    }
    @Test(arguments: [600.0, -600]) func aClockThatIsSetThereMovesNothingHere(by: Double) async throws {
        let far = Far("mini", agents: [agent(1)]), feed = RemoteLive("mini"), a = Screen("a", feed, far); await a.look { $0.watch != nil }; let was = try #require(await a.have?.watch?.agents.first?.began)
        await far.set(ahead: by); await a.look(for: 5); let now = try #require(await a.have); #expect(abs((now.watch?.agents.first?.began ?? 0) - was) < 1 && now.watch?.agents.count == 1 && abs((now.watch?.at ?? 0) - Date().timeIntervalSince1970) < 4); await feed.end()
    }
    @Test func aClockThatIsSetHereMovesAllOfIt() async throws {
        final class Clock: @unchecked Sendable { private let lock = NSLock(); private var n = 0.0; var set: Double { get { lock.withLock { n } } set { lock.withLock { n = newValue } } } }
        let c = Clock(), far = Far("mini", agents: [agent(1), agent(2)]), feed = RemoteLive("mini", clock: { let t = LiveWindow.clocks(); return (t.wall + c.set, t.steady) }), a = Screen("a", feed, far)
        await a.look { $0.watch != nil }; let was = try #require(await a.have?.watch?.agents.first?.began), n = await a.got.count
        c.set = -300; await a.look { ($0.watch?.agents.first?.began ?? was) < was - 200 }; let now = try #require(await a.have?.watch); #expect(abs(now.agents[0].began! - was + 300) < 1 && now.agents.count == 2)
        #expect(await a.got.dropFirst(n).contains { $0.watch?.whole == true }); await feed.end()
    }
    /// This Mac or that one slept: the steady clock went on and nothing came.
    @Test func afterASleepTheLineIsOpenedAnewFromWhereItWas() async throws {
        let far = Far("mini", agents: [agent(1)]), feed = RemoteLive("mini"), a = Screen("a", feed, far); await a.look { $0.watch != nil }; let id = await a.have?.watch?.agents.first?.id
        await far.breaks(); await feed.end(); #expect(await !feed.isOpen); _ = await Self.until { await far.open == 0 }; #expect(await !far.feed.isWatched)
        await a.look { !$0.stale && $0.watch?.agents.count == 1 }; #expect(await a.have?.watch?.agents.first?.id == id); #expect(await far.opened == 2); await feed.end()
    }
}
extension FakeUsage: LimitWatching { func watch(until: Date) async { w.did(until > Date() ? "limits watched" : "limits left") } }
