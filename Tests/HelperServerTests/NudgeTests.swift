import Foundation
import Testing
import HelperCore
@testable import HelperServer

struct NudgeTests {
    private let uuid = "00000000-0000-4000-8000-000000000001"
    private func run(_ id: String) -> AgentRun { AgentRun(id: id, pid: 4, tool: "codex", host: "T3", project: nil, startedAt: nil, cpuPercent: 1, busy: true) }
    private func ready() async throws -> Rig {
        let r = try await Rig(uuid: uuid)
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]
        await r.hub.refreshHost(); await r.hub.refreshDrives(); await r.hub.refreshAgents()
        return r
    }
    private func need(_ r: Rig) async throws {
        try await r.ctx.db.run("INSERT INTO server_need(id,text,by,run,there,created) VALUES('n_one','q','codex','a',0,?)", [.real(Date().timeIntervalSince1970)])
        await r.hub.reloadNeeds()
    }

    @Test func onlyTheFirstWorkerMatters() async throws {
        let r = try await ready(); defer { r.done() }
        #expect(await r.hub.said == 0)
        r.w.agents = [run("a")]; await r.hub.refreshAgents()
        let n = await r.hub.said
        try #require(try await soon { !r.w.lifeCalls.isEmpty })
        await r.hub.refreshAgents()
        r.w.agents.append(run("b")); await r.hub.refreshAgents()
        r.w.load = 3; await r.hub.refreshHost()
        r.w.agents.append(run("c")); await r.hub.refreshAgents()
        #expect(await r.hub.said == n)
        #expect(r.w.lifeCalls == [.tell(LifeWord(n: n, state: .here, uuid: ""))])
    }

    @Test func firstNeedSpeaksAtOnceUnlessAsleep() async throws {
        let r = try await ready(); defer { r.done() }
        try await need(r)
        try #require(try await soon { r.w.lifeCalls.count == 1 })
        let word = LifeWord(n: await r.hub.said, state: .here, uuid: "")
        #expect(r.w.lifeCalls == [.tell(word)])
        await r.hub.leaving(MacLife(state: .asleep, at: Date()))
        let n = await r.hub.said
        r.w.agents = [run("a")]; await r.hub.refreshAgents()
        #expect(await r.hub.said == n)
    }

    @Test func urgentWordPassesTheHourlyLimit() async throws {
        let r = try await ready(); defer { r.done() }
        for i in 0..<60 { r.w.agents = i.isMultiple(of: 2) ? [run("a")] : []; await r.hub.refreshAgents() }
        try #require(try await soon { r.w.lifeCalls.count == 60 })
        let n = await r.hub.said
        r.w.agents = [run("a")]; await r.hub.refreshAgents()
        #expect(await r.hub.said == n)
        #expect(await r.hub.picture?.working == 0)
        try await need(r)
        #expect(try await soon { r.w.lifeCalls.count == 61 })
    }

    @Test func hereAsksAgainDespiteARecentReply() async throws {
        let r = try await ready(); defer { r.done() }
        await r.hub.refreshPeers()
        r.w.peers[0].title = "M"
        try await r.hub.heard(LifeWord(n: 1, state: .here, uuid: uuid), via: "mini")
        #expect(try await soon { await r.hub.peers.value?.first?.title == "M" })
    }

    @Test func onlyQuietCompleteRoundsCanWait() async throws {
        let r = try await ready(); defer { r.done() }
        func rounds() -> Int { r.w.lifeCalls.filter { $0 == .snapshots }.count }
        func twice() async {
            let before = rounds()
            await r.hub.refreshPeersIfDue(); await r.hub.refreshPeersIfDue()
            #expect(rounds() == before + 2)
        }
        await twice() // Older helper.
        try await r.hub.heard(LifeWord(n: 1, state: .asleep, uuid: uuid), via: "mini")
        await r.hub.refreshPeers()
        let before = rounds()
        await r.hub.agePeers(by: 165); await r.hub.refreshPeersIfDue()
        #expect(rounds() == before)
        await r.hub.agePeers(by: 5); await r.hub.refreshPeersIfDue()
        #expect(rounds() == before + 1)
        r.w.peers[0].state = .lastKnown; await r.hub.refreshPeers(); await twice()
        r.w.peers[0].state = .live; r.w.peers[0].agents = [run("a")]; await r.hub.refreshPeers(); await twice()
        r.w.peers[0].agents = []; await r.hub.refreshPeers()
        r.w.agents = [run("a")]; await r.hub.refreshAgents(); await twice()
        r.w.agents = []; await r.hub.refreshAgents(); await r.hub.looked(); await twice()
    }

    @Test func shorterLimitChecksWakeTheScheduler() async throws {
        let r = try await ready(); defer { r.done() }
        let calls = Counter()
        await r.hub.onCadenceChange { calls.add() }
        try await r.ctx.config.update { $0.usageMinutes = 5 }
        await r.hub.refreshConfig()
        await r.hub.refreshConfig()
        #expect(calls.count == 1)
    }

    @Test func backgroundSnapshotsDoNotCountAsLooking() async throws {
        let r = try await ready(); defer { r.done() }
        try await r.hub.heard(LifeWord(n: 1, state: .asleep, uuid: uuid), via: "mini")
        await r.hub.refreshPeers()
        let before = r.w.lifeCalls.filter { $0 == .snapshots }.count
        var since = "none"
        for _ in 0..<3 {
            let a = await r.ask("snapshot", ["scope": "fleet", "background": true, "since": .string(since)], as: Rig.app)
            since = try #require(a.data?["revision"]?.string)
            #expect(await r.hub.lookedAt == nil)
            await r.hub.refreshPeersIfDue()
        }
        #expect(r.w.lifeCalls.filter { $0 == .snapshots }.count == before)
        _ = await r.ask("snapshot", ["scope": "fleet", "since": .string(since)], as: Rig.app)
        #expect(await r.hub.lookedAt != nil)
    }

    @Test func firstLookAfterQuietAsksOnce() async throws {
        let r = try await ready(); defer { r.done() }
        await r.hub.refreshPeers(); await r.hub.agePeers(by: 61)
        r.w.peers[0].title = "M"
        _ = await r.ask("snapshot", ["scope": "fleet"], as: Rig.app)
        try #require(try await soon { await r.hub.peers.value?.first?.title == "M" })
        await r.hub.agePeers(by: 61); await r.hub.looked()
        try await Task.sleep(for: .milliseconds(50))
        #expect(r.w.lifeCalls.filter { $0 == .snapshots }.count == 2)
    }

    @Test func nobodyLooksForHoursAfterTheClockWasPutBack() async throws {
        let r = try await ready(); defer { r.done() }
        await r.hub.refreshPeers(); await r.hub.looked()
        await r.hub.moveLook(by: 3600); await r.hub.agePeers(by: 61)
        let before = r.w.lifeCalls.filter { $0 == .snapshots }.count
        await r.hub.looked()
        #expect(try await soon { r.w.lifeCalls.filter { $0 == .snapshots }.count > before })
    }
}
private extension Hub { func moveLook(by s: Double) { lookedAt?.addTimeInterval(s) } }
