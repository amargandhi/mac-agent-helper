import Foundation
import Testing
import HelperCore
@testable import HelperServer

@Suite struct PeerDeliveryTests {
    private let uuid = "00000000-0000-4000-8000-000000000001"
    private let mini = MacSnapshot(id: "mini", title: "Mini")
    private let air = MacSnapshot(id: "air", title: "Air")

    private func pair() async throws -> Rig {
        let r = try await Rig(uuid: uuid)
        try await r.ctx.config.update { $0.peers.append(PeerSpec(id: "air", title: "Air", hosts: ["air"])) }
        await r.hub.refreshConfig()
        r.w.peers = [mini, air]
        return r
    }

    @Test func aGoodAnswerIsVisibleWhileAnotherMacIsStillBusy() async throws {
        let r = try await pair(); defer { r.done() }
        let hub = r.hub, calls = Counter()
        r.w.onRound = { excluded, early in
            #expect(excluded.isEmpty)
            await early(mini)
            let first = await hub.livePeers
            #expect(first.map(\.id) == ["mini"])
            #expect(await hub.fleet().macs.first(where: { $0.id == "mini" })?.state == .live)
            #expect(await hub.askNow(["mini"]).isEmpty)
            calls.add()
            // A departure that arrives before the slow reply must supersede the first reply.
            do { try await hub.heard(.init(n: 42, state: .asleep, uuid: uuid), via: "mini") }
            catch { Issue.record(error) }
            return [mini, air]
        }
        await hub.refreshPeers()
        #expect(calls.count == 1)
        #expect(!r.w.lifeCalls.contains(.snapshots))
        #expect(await hub.livePeers.map(\.id) == ["air"])
        #expect(await hub.fleet().macs.first(where: { $0.id == "mini" })?.life?.state == .asleep)
    }

    @Test func aTargetedReadCanReplaceOnlyOneScheduledReadAndKeepsItsAge() async throws {
        let r = try await pair(); defer { r.done() }
        let hub = r.hub, calls = Counter()
        #expect(await hub.askNow(["mini"]).isEmpty)
        let at = try #require(await hub.lastReply(mini))
        r.w.onRound = { excluded, _ in
            calls.add()
            if calls.count == 1 {
                #expect(excluded.map(\.id) == ["mini"])
                return [air]
            }
            #expect(excluded.isEmpty)
            return [mini, air]
        }
        await hub.refreshPeersIfDue()
        #expect(await hub.lastReply(mini) == at)
        #expect(await hub.livePeers.map(\.id) == ["mini", "air"])
        await hub.refreshPeersIfDue()
        #expect(calls.count == 2)
        #expect(await hub.lastReply(mini) != at)
    }

    @Test(arguments: ["expired", "manual", "act", "host", "clock"])
    func oldOrInvalidatedRepliesNeverSkipARead(_ why: String) async throws {
        let r = try await pair(); defer { r.done() }
        #expect(await r.hub.askNow(["mini"]).isEmpty)
        switch why {
        case "expired": await r.hub.agePeers(by: Hub.justHeard + 1)
        case "clock": await r.hub.agePeers(by: -30)
        case "act": await r.hub.changedAwake(on: "mini")
        case "host":
            try await r.ctx.config.update { $0.peers[0].hosts = ["changed"] }
            await r.hub.refreshConfig()
        default: break
        }
        let calls = Counter()
        r.w.onRound = { excluded, _ in
            calls.add()
            #expect(excluded.isEmpty)
            return [air]
        }
        await r.hub.refreshPeers(reusingRecent: why != "manual")
        #expect(calls.count == 1)
        #expect(await r.hub.lastReply(mini) == nil)
    }

    @Test func aChangedRouteRetiresEarlyAndInFlightReplies() async throws {
        let r = try await pair(); defer { r.done() }
        let hub = r.hub, store = r.ctx.config
        r.w.onRound = { _, early in
            await early(mini)
            #expect(await hub.lastReply(mini) != nil)
            do { try await store.update { $0.peers[0].hosts = ["other"] } }
            catch { Issue.record(error) }
            await hub.refreshConfig()
            return [mini, air]
        }
        await hub.refreshPeers()
        #expect(await hub.lastReply(mini) == nil)
        r.w.peersNow = {
            do { try await store.update { $0.peers[0].hosts = ["new"] } }
            catch { Issue.record(error) }
            await hub.refreshConfig()
            return [mini]
        }
        #expect(await hub.askNow(["mini"]) == ["mini"])
        #expect(await hub.lastReply(mini) == nil)
    }

    @Test func aReusedReturnStillRecordsRecoveryAndTheNextLoss() async throws {
        let r = try await pair(); defer { r.done() }
        let hub = r.hub
        await hub.refreshPeers()
        r.w.peers = [air]; await hub.refreshPeers()
        r.w.peers = [mini, air]
        #expect(await hub.askNow(["mini"]).isEmpty)
        r.w.onRound = { excluded, _ in
            #expect(excluded.map(\.id) == ["mini"])
            return [air]
        }
        await hub.refreshPeers(reusingRecent: true)
        r.w.onRound = nil
        r.w.peers = [air]; await hub.refreshPeers()
        let events = try await r.ctx.db.events(from: .distantPast).map(\.text).filter { $0.contains("repl") }
        #expect(events.count == 3)
        #expect(events.filter { $0.contains("again") }.count == 1)
    }

    @Test func theReturnOfASleepingMacIsNotDatedByTheSlowerMac() async throws {
        let r = try await pair(); defer { r.done() }
        let hub = r.hub
        try await hub.heard(.init(n: 1, state: .asleep, uuid: uuid), via: "mini")
        r.w.onRound = { _, early in
            await early(mini)
            let at = await hub.lastReply(mini)
            #expect(at != nil)
            await hub.agePeers(by: 12)
            return [mini, air]
        }
        await hub.refreshPeers()
        let at = try #require(await hub.lastReply(mini))
        #expect(Date().timeIntervalSince(at) >= 12)
    }

    @Test func aLimitCrossingIsSentOnceAndDoesNotSwallowTheNextAgentChange() async throws {
        let r = try await Rig(uuid: uuid); defer { r.done() }
        func read(_ value: Double) async {
            var account = PictureTests.account(value, Date())
            account.signedInOn = ["pro"]
            r.w.accounts = [account]
            await r.hub.refreshAccounts()
        }
        await r.hub.refreshHost(); await r.hub.refreshDrives(); await read(89)
        await r.hub.refreshAgents()
        let first = await r.hub.said
        await read(90)
        let crossing = await r.hub.said
        #expect(crossing > first)
        await r.hub.refreshAgents()
        #expect(await r.hub.said == crossing)
        await read(91)
        #expect(await r.hub.said == crossing)
        r.w.agents = [AgentRun(id: "a", pid: 4, tool: "codex", host: "T3", project: nil, startedAt: nil, cpuPercent: 1, busy: true)]
        await r.hub.refreshAgents()
        #expect(await r.hub.said > crossing)
        await read(2)
        let small = await r.hub.said
        await read(0)
        #expect(await r.hub.said > small)
    }
}
