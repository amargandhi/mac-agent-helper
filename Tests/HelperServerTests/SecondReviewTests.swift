import Foundation
import Testing
import HelperCore
@testable import HelperServer

/// Answers that were right a moment ago, and what must not hold up the rest.
@Suite struct SecondReviewTests {
    private let uuid = "00000000-0000-4000-8000-000000000001"
    private func mini(_ holds: [Hold]) -> MacSnapshot {
        var m = MacSnapshot(id: "mini", title: "Mini"); var a = AwakeStatus(mode: .auto, modeUntil: nil, holds: holds, otherHolders: [], awake: !holds.isEmpty, note: nil)
        a.report = AwakeReport(at: .now, state: holds.isEmpty ? .idle : .active, word: "", until: nil, mac: !holds.isEmpty, display: false, mode: .auto, pause: nil, rulesPaused: false,
                               reasons: holds.map { AwakeReason(id: $0.id, kind: "request", title: $0.reason, quoted: true, by: $0.by, proof: $0.proof, until: $0.until, display: false, state: .active) }, others: [], rules: [], settings: .init(), preset: nil, hasBattery: false)
        m.awake = a; return m
    }
    private func hold(_ id: String) -> Hold { Hold(id: id, reason: "build", by: "claude", proof: "process", pid: nil, startedAt: Date(), until: Date(timeIntervalSinceNow: 3600)) }

    @Test func aHoldThatWasGivenBackIsNotInForce() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.peers = [mini([hold("h_1")])]; await r.fill()
        func show(_ id: String, live: Bool = true) async -> Answer { await r.ask("show", ["topic": "holds", "id": .string(id), "mac": "mini", "require_live": .bool(live)]) }
        #expect(await show("h_1").text.contains("in force"))
        // The answer to a question from before the release comes after it.
        r.w.link = { Answer(req: $0.id, text: "Released.", data: ["id": "h_1"]) }
        let begun = Count(), go = Count(); r.w.onSnapshots = { begun.add(); while go.n == 0 { try? await Task.sleep(for: .milliseconds(20)) } }
        let old = Task { await r.hub.refreshPeers() }; #expect(try await soon { begun.n == 1 })
        #expect(await r.ask("release", ["id": "h_1", "on": "mini"]).error == nil)
        #expect(await !show("h_1", live: false).text.contains("in force")); r.w.onSnapshots = nil; go.add(); await old.value
        #expect(await !show("h_1", live: false).text.contains("in force")); r.w.peers = [mini([])]
        #expect(await show("h_1").error?.code == .notFound)
        // One that was just taken there is not said to be missing.
        r.w.peers = [mini([hold("h_2")])]; r.w.link = { Answer(req: $0.id, text: "Held.", data: ["id": "h_2"]) }
        #expect(await r.ask("hold", ["for_s": 60, "reason": "build", "on": "mini"]).error == nil); #expect(await show("h_2").text.contains("in force"))
    }

    @Test func aMacThatSaysItSleepsIsNotShownAsLive() async throws {
        let r = try await Rig(uuid: uuid); defer { r.done() }; r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; await r.hub.refreshPeers()
        let hub = r.hub, word = LifeWord(n: 10, state: .asleep, because: .lid, uuid: uuid)
        func window() -> Answer { var w = LiveWindow(mac: "x"); w.add(LivePoint(at: Date(), cpu: 5, memory: nil, gpu: nil, working: 0)); return Answer(req: "r", data: Wire.value(w)) }
        r.w.link = { _ in try? await hub.heard(word, via: "mini"); return window() }
        let a = await r.ask("live", ["on": "mini"]); #expect(a.error?.code == .peerDown && a.data == nil, "\(a)")
    }
    @Test func aMacThatWasTakenOffTheListIsNotShownAsLive() async throws {
        let r = try await Rig(uuid: uuid); defer { r.done() }; r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; await r.hub.refreshPeers(); let config = r.ctx.config
        r.w.link = { _ in _ = try? await config.update { $0.peers = [] }; var w = LiveWindow(mac: "x"); w.add(LivePoint(at: Date(), cpu: 5, memory: nil, gpu: nil, working: 0)); return Answer(req: "r", data: Wire.value(w)) }
        #expect(await r.ask("live", ["on": "mini"]).error?.code == .peerDown)
    }

    @Test func anOrdinaryReadingTakesTheOldNamesAway() async throws {
        let feed = LiveFeed("pro"), run = AgentRun(id: "a", pid: 4, tool: "codex", host: "T3", project: nil, startedAt: nil, cpuPercent: 1, busy: true)
        let first = try await feed.read(after: nil, every: 2) {
            var w = LiveWindow(mac: "pro"); w.add(LivePoint(at: Date(), cpu: 5, memory: nil, gpu: nil, working: 1), detail: LiveDetail([run], connection: nil)); return w
        }
        var client = try Wire.decode(LiveWindow.self, from: #require(first.data)); #expect(client.detail?.work?.count == 1)
        try await Task.sleep(for: .seconds(4.3)); await feed.record(LivePoint(at: Date(), cpu: 5, memory: nil, gpu: nil, working: 0))
        let next = try await feed.read(after: client.cursor, every: 2) { throw Failure(.failed, "Away") }
        client.merge(try Wire.decode(LiveWindow.self, from: #require(next.data)))
        #expect(client.points.last?.working == 0 && client.detail?.work == nil, "\(client)")
    }

    @Test func aSyncThatIsOffDoesNotSayThatItStarted() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let a = await r.ask("sync"); #expect(a.error?.code == .notMet && a.text.contains("turned off")); #expect(r.w.acts.isEmpty)
        #expect(await r.ask("sync", ["force": true]).error == nil); #expect(try await soon { r.w.acts == ["sync true"] })
        try await r.ctx.config.update { $0.syncEnabled = true }; #expect(try await soon { await r.ask("sync").text.contains("started") })
    }

    /// The drive with the app on it hangs. A change of the settings and every round need the scheduler, and both go on.
    @Test func aDriveThatHangsWithTheAppOnItHoldsUpNothing() async throws {
        let r = try await Rig(); defer { r.done() }; let asked = Count(), go = DispatchSemaphore(value: 0); defer { go.signal() }
        let place = OwnPlace(path: "/made-up/helper") { _ in asked.add(); if asked.n > 1 { go.wait() }; return ([1, 1], false) }
        let s = Scheduler(hub: r.hub, router: r.server.router, services: r.services, facts: r.folder, starts: nil, place: place); defer { s.stop() }
        let stuck = Task(executorPreference: Lanes.work) { await s.lookAtPlace() }; #expect(try await soon { asked.n == 2 })
        let free = Count(); Thread.detachNewThread { s.hurry(); free.add() }; #expect(try await soon { free.n == 1 }); go.signal(); await stuck.value
    }
}

/// The other Mac's live line: what `link` answers comes over it, and then it stays open.
extension FakeSync: LiveFollowing {
    func follow(peer: String, after: Double?, take: @escaping @Sendable (LiveWindow) async -> Void) async throws {
        let a = try await call(peer: peer, verb: "live", args: [:], caller: Caller(agent: "helper", pid: 1), timeout: 5)
        await take(try Wire.decode(LiveWindow.self, from: a.data ?? .null)); try await Task.sleep(for: .seconds(60))
    }
}
