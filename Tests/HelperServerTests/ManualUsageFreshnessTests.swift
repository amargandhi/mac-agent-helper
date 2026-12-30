import Foundation
import HelperCore
import Testing
@testable import HelperServer

struct ManualUsageFreshnessTests {
    private actor ProviderReadings: UsageService {
        let cached: AccountUsage, reply: AccountUsage
        let wait: @Sendable () async -> Void
        private(set) var requests: [Bool] = []

        init(cached: AccountUsage, reply: AccountUsage, wait: @escaping @Sendable () async -> Void = {}) {
            self.cached = cached
            self.reply = reply
            self.wait = wait
        }

        func accounts(fresh: Bool) async -> [AccountUsage] {
            requests.append(fresh)
            guard fresh else { return [cached] }
            await wait()
            return [reply]
        }
        func rename(_ accountID: String, to name: String) async throws { Issue.record("Unexpected rename") }
    }

    private func account(_ percent: Double, on mac: String = "pro", age: TimeInterval = 0) -> AccountUsage {
        let window = LimitWindow(id: "5h", title: "5 hours", usedPercent: percent, resetsAt: Date() + 9000, durationSeconds: 18_000)
        return AccountUsage(id: "claude/" + mac, provider: .claude, displayName: mac, signedInOn: [mac],
                            limits: Reading([window], state: .live, at: Date() - age, source: "test"))
    }

    private func mini(_ percent: Double) -> MacSnapshot {
        var m = MacSnapshot(id: "mini", title: "Mini", takenAt: Date(), state: .live)
        m.accounts = [account(percent, on: "mini")]
        return m
    }

    private func fixture(_ rig: Rig, _ usage: ProviderReadings) async throws -> Router {
        var services = rig.services
        services.usage = usage
        let hub = try await Hub(ctx: rig.ctx, services: services)
        await hub.refreshHost()
        await hub.refreshAgents()
        await hub.refreshDrives()
        await hub.refreshAccounts()
        rig.w.peers = [mini(20)]
        await hub.refreshPeers()
        return Router(hub: hub, ctx: rig.ctx, services: services)
    }

    private func request(live: Bool = true, via: String? = nil) -> Request {
        Request(verb: "now", args: live ? ["require_live": true] : [:], caller: Caller(agent: "owner", pid: 60, viaPeer: via, isApp: true))
    }

    @Test func onlyALocalAppPressAsksForFreshLimits() async throws {
        let rig = try await Rig()
        defer { rig.done() }
        let usage = ProviderReadings(cached: account(10, age: 600), reply: account(45))
        let router = try await fixture(rig, usage)
        let before = rig.w.lifeCalls.filter { $0 == .snapshots }.count
        _ = await router.answer(request(live: false), peer: Rig.app)
        let background = Request(verb: "snapshot", args: ["scope": "fleet", "background": true], caller: Caller(agent: "owner", pid: 60))
        _ = await router.answer(background, peer: Rig.app)
        _ = await router.answer(request(via: "mini"), peer: Rig.far)
        #expect(await usage.requests == [false])
        #expect(rig.w.lifeCalls.filter { $0 == .snapshots }.count == before)

        // The previous background round must not hide a newer limit on the peer.
        rig.w.peers = [mini(75)]
        let answer = await router.answer(request(), peer: Rig.app)
        #expect(answer.error == nil)
        #expect(answer.outcome == .complete)
        #expect(await usage.requests == [false, true])
        let fleet = await router.hub.fleet()
        #expect(fleet.accounts.first { $0.id == "claude/pro" }?.limits.value?.first?.usedPercent == 45)
        #expect(fleet.accounts.first { $0.id == "claude/mini" }?.limits.value?.first?.usedPercent == 75)
        #expect(rig.w.lifeCalls.filter { $0 == .snapshots }.count == before + 1)
        #expect(rig.w.acts.contains { $0.hasPrefix("sync ") || $0.contains("usage-page") } == false)
        _ = await router.answer(request(), peer: Rig.agent)
        #expect(await usage.requests == [false, true], "A claimed app identity cannot trigger the local button path")
        #expect(rig.w.lifeCalls.filter { $0 == .snapshots }.count == before + 1)
    }

    @Test func providerRefusalKeepsTheOriginalReadingAndWait() async throws {
        let rig = try await Rig()
        defer { rig.done() }
        let cached = account(33, age: 600)
        var refused = cached
        refused.limits.state = .lastKnown
        refused.limits.why = "Next try in 20 min."
        let usage = ProviderReadings(cached: cached, reply: refused)
        let router = try await fixture(rig, usage)
        let answer = await router.answer(request(), peer: Rig.app)
        #expect(answer.outcome == .partial)
        let local = try #require(answer.facts.first { $0.what == "usage" && $0.id == cached.id })
        #expect(local.state == .lastKnown)
        #expect(local.why == refused.limits.why)
        #expect((local.ageSeconds ?? 0) >= 600)
        let fleet = await router.hub.fleet()
        #expect(fleet.accounts.first { $0.id == cached.id }?.limits.at == cached.limits.at)
        #expect(fleet.accounts.first { $0.id == "claude/mini" }?.limits.state == .live)
        #expect(await usage.requests == [false, true])
    }

    @Test func noProviderReadingStaysUnknown() async throws {
        let rig = try await Rig()
        defer { rig.done() }
        var missing = account(10)
        missing.limits = .unknown("No reading yet.", source: "test")
        let usage = ProviderReadings(cached: missing, reply: missing)
        let router = try await fixture(rig, usage)
        let answer = await router.answer(request(), peer: Rig.app)
        #expect(answer.outcome == .partial)
        let local = try #require(await router.hub.me().accounts.first)
        #expect(local.limits.state == .unknown)
        #expect(local.limits.at == nil)
        #expect(local.limits.value == nil)
    }

    @Test func aSilentPeerDoesNotHideTheLocalReply() async throws {
        let rig = try await Rig()
        defer { rig.done() }
        let usage = ProviderReadings(cached: account(10, age: 600), reply: account(0))
        let router = try await fixture(rig, usage)
        rig.w.peers = []
        let answer = await router.answer(request(), peer: Rig.app)
        #expect(answer.outcome == .partial)
        let fleet = await router.hub.fleet()
        let peer = try #require(fleet.accounts.first { $0.id == "claude/mini" })
        #expect(peer.limits.state == .lastKnown)
        #expect(peer.limits.value?.first?.usedPercent == 20)
        let local = try #require(fleet.accounts.first { $0.id == "claude/pro" })
        #expect(local.limits.state == .live)
        #expect(local.limits.value?.first?.usedPercent == 0)
    }

    @Test func concurrentPressesShareOneCheckAndTimeoutKeepsTheOldTime() async throws {
        let rig = try await Rig()
        defer { rig.done() }
        let gate = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish() }
        let cached = account(10, age: 600)
        let usage = ProviderReadings(cached: cached, reply: account(55)) {
            for await _ in gate.stream { break }
        }
        let router = try await fixture(rig, usage)
        let first = Task { await router.answer(request(), peer: Rig.app) }
        try #require(try await soon { await usage.requests == [false, true] })
        do {
            try await router.hub.refreshUsageNow(wait: 0.05)
            Issue.record("A pending check was reported as complete")
        } catch let error as Failure {
            #expect(error.code == .stale)
        }
        let old = try #require(await router.hub.me().accounts.first)
        #expect(old.limits.state == .lastKnown)
        #expect(old.limits.at == cached.limits.at)
        #expect(old.limits.value?.first?.usedPercent == 10)
        gate.continuation.finish()
        let answer = await first.value
        #expect(answer.outcome == .complete)
        #expect(await usage.requests == [false, true])
        let updated = try #require(await router.hub.me().accounts.first)
        #expect(updated.limits.state == .live)
        #expect(updated.limits.value?.first?.usedPercent == 55)
    }
}
