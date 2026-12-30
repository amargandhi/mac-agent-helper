import HelperCore
import Testing
@testable import HelperServer

@Suite struct WatchDeliveryTests {
    private func window(_ answer: Answer) throws -> LiveWindow {
        try Wire.decode(LiveWindow.self, from: #require(answer.data))
    }

    @Test func aSensorSampleAlsoUpdatesTheMacThatWatches() async throws {
        let r = try await Rig(); defer { r.done() }
        let peer = WatchAsk(mac: nil, viewer: "line-mini")
        r.w.agents = [agent(1)]
        await r.hub.refreshAgents()
        let first = try window(await r.ask("live", peer.args(nil, sensors: false), as: Rig.far, via: "mini"))
        let mark = try #require(first.watch?.mark)
        #expect(first.watch?.counts?.working == 1)

        // The first sample had no sensors, so asking for them now starts a shared sample immediately.
        r.w.agents.append(agent(2))
        await r.hub.refreshAgents()
        let local = try window(await r.ask("live", ["sensors": true], as: Rig.app))
        #expect(local.stats != nil && local.watch == nil)
        let next = try window(await r.ask("live", peer.args(first, sensors: false), as: Rig.far, via: "mini"))
        let change = try #require(next.watch)
        #expect(change.whole == nil && change.mark != mark && change.counts?.working == 2)
        #expect(change.agents.map(\.id) == [Text.shortHash("claude:2")])
        #expect(next.stats == nil && next.points.allSatisfy { $0.watts == nil })
        #expect(await r.hub.localLive.samples == 2)

        _ = await r.ask("live", peer.stop, as: Rig.far, via: "mini")
        let programs = try window(await r.ask("live", ["sensors": true, "programs": true], as: Rig.app))
        #expect(programs.stats?.programs != nil && programs.watch == nil)
        #expect(await !r.hub.localLive.isWatched)
    }

    @Test func onlyOneSamplePreparesWatchForSeveralPagesAndReaders() async throws {
        let r = try await Rig(); defer { r.done() }
        r.w.agents = (1...WatchPart.most).map { agent($0) }
        await r.hub.refreshAgents()
        let hub = r.hub, feed = await hub.localLive, prepared = Counter()
        func read(_ viewer: String, _ look: LiveLook, after first: LiveWindow? = nil) async throws -> LiveWindow {
            try window(await feed.read(after: first?.cursor, every: 2, ask: first == nil ? .kept : .next,
                                       look: look, who: viewer, mark: first?.watch?.mark) {
                try await hub.liveSample(2) {
                    prepared.add()
                    return WatchExtras(prices: { nil }, titles: nil, hurry: {}, limits: nil)
                }
            })
        }
        _ = try await read("plain", [])
        #expect(prepared.count == 0)
        let first = try await read("one", .watch)
        let remaining = try #require(first.watch?.more)
        let second = try await read("one", .watch, after: first)
        #expect(second.watch?.agents.count == remaining && second.watch?.more == nil)
        #expect(second.points.isEmpty)
        let other = try await read("two", .watch)
        #expect(other.watch == first.watch)
        #expect(prepared.count == 1)
        #expect(await feed.samples == 2)
        await feed.stop("one"); await feed.stop("two"); await feed.stop("plain")
    }
}
