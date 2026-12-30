import Foundation
import Testing
import HelperCore
import HelperCollection
import HelperIntelligence
import HelperOperations
@testable import HelperServer

@Suite struct BoundaryTests {
    private func run(_ id: String) -> AgentRun {
        AgentRun(id: id, pid: 12, tool: "codex", host: "Terminal", project: nil,
                 startedAt: nil, cpuPercent: 0, busy: true)
    }

    @Test func partialScanCannotEndWorkOrRefreshAnOldReading() async throws {
        let r = try await Rig()
        defer { r.done() }
        r.w.scan = AgentScan(runs: [run("here")])
        await r.hub.refreshAgents()
        let before = await r.hub.agents
        r.w.scan = AgentScan(runs: [], complete: false)
        await r.hub.refreshAgents()
        let partial = await r.hub.agents
        #expect(partial.value == before.value && partial.at == before.at)
        #expect(partial.why != nil)
        #expect(await r.hub.workEnded == nil)
        r.w.scan = AgentScan(runs: [])
        await r.hub.refreshAgents()
        #expect(await r.hub.workEnded != nil)
    }

    @Test func incompleteScanPreservesMissingIdentitiesWithoutOldActivity() throws {
        var old = run("previous")
        old.load = AgentLoad(memoryBytes: 4096, waiting: true, quietSeconds: 900)
        let scan = AgentScan(runs: [run("here")], complete: false)
        let merged = try #require(MachineReadings.agents(scan, previous: [old, run("here")]))
        #expect(merged.map(\.id) == ["here", "previous"])
        #expect(merged[0].busy && !merged[1].busy && merged[1].load?.waiting == nil)
        #expect(merged[1].load == nil)
        #expect(MachineReadings.agents(.init(runs: []), previous: merged) == [])
    }

    @Test func mixedScanKeepsTheLastCompleteTimeAndCannotOfferRoom() async throws {
        let r = try await Rig()
        defer { r.done() }
        var b = run("b"); b.pid = 13
        r.w.reads = true
        r.w.scan = AgentScan(runs: [run("a")])
        await r.fill()
        let before = await r.hub.agents
        try #require(before.at != nil)
        let first = await r.hub.me()
        try #require(first.state == .live && MachineFit.verdict(first).answer == .yes)

        r.w.scan = AgentScan(runs: [b], complete: false)
        await r.hub.refreshAgents()
        let partial = await r.hub.agents, awake = await r.hub.awakeScan
        #expect(partial.at == before.at && partial.why != nil && !partial.fresh(75))
        #expect(awake.value?.complete == false && awake.value?.runs == [b])
        #expect(awake.fresh(75))
        let mixed = await r.hub.pictureOfBeat().macs[0]
        #expect(mixed.state == .lastKnown && mixed.why?.contains("agents") == true)
        #expect(mixed.agents.map(\.id) == ["b", "a"])
        #expect(mixed.agents.filter(\.isWorking).map(\.id) == ["b"])
        #expect(Say.fact(mixed, me: mixed.id).values["agents_working"] == nil)
        let gap = try #require(mixed.still?.first { $0.part == "agents" })
        #expect(gap.upTo == before.at && gap.since != nil)
        #expect(MachineFit.verdict(mixed).answer == .unknown)
        #expect(mixed.host?.readings?.room?.answer == .unknown)
        #expect(Say.fact(mixed, me: mixed.id).values["room"] == .string("unknown"))
        #expect(await !r.hub.isResting())
        await r.hub.refreshHost()
        await r.hub.refreshAgents()
        let repeated = await r.hub.me()
        #expect(repeated.still?.filter { $0.part == "agents" } == [gap])
        let can = await r.hub.canFromReadings()
        #expect(can.first { $0.id == "space/load" }?.answer == .unknown)
        #expect(await r.hub.workEnded == nil)
        #expect(await r.hub.fleet().events.filter { $0.kind == "agent" }.isEmpty)

        r.w.noList = true
        await r.hub.refreshAgents()
        let failed = await r.hub.me(), lastScan = await r.hub.awakeScan
        #expect(failed.still?.filter { $0.part == "agents" } == [gap])
        #expect(failed.state == .lastKnown && !lastScan.fresh(75) && lastScan.at != nil)
        #expect(await r.hub.workEnded == nil)
        r.w.noList = false
        r.w.scan = AgentScan(runs: [run("a")])
        await r.hub.refreshAgents()
        let restored = await r.hub.me()
        #expect(restored.state == .live && MachineFit.verdict(restored).answer == .yes)
        #expect(restored.still?.contains { $0.part == "agents" } != true)
        #expect(await r.hub.fleet().events.filter { $0.kind == "agent" }.isEmpty)
        r.w.scan = AgentScan(runs: [])
        await r.hub.refreshAgents()
        await r.hub.refreshAgents()
        let events = await r.hub.fleet().events.filter { $0.kind == "agent" }
        #expect(events.count == 1 && events.first?.text.hasSuffix("stopped.") == true)
        #expect(await r.hub.workEnded != nil)
    }

    @Test func firstPartialScanAndWaitingDoNotEstablishQuiet() async throws {
        let r = try await Rig()
        defer { r.done() }
        await r.hub.refreshHost()
        await r.hub.refreshDrives()
        r.w.scan = AgentScan(runs: [run("a")], complete: false)
        await r.hub.refreshAgents()
        let first = await r.hub.me()
        #expect(first.state == .unknown && first.agents.first?.isWorking == true)
        #expect(Say.fact(first, me: first.id).values["agents_working"] == nil)
        #expect(await r.hub.agents.at == nil)
        var waiting = run("b"); waiting.load = AgentLoad(waiting: true)
        r.w.scan = AgentScan(runs: [waiting], complete: false)
        await r.hub.refreshAgents()
        let next = await r.hub.me()
        #expect(next.agents.allSatisfy { !$0.needsTheMac })
        #expect(await r.hub.workEnded == nil)
        #expect(await !r.hub.isResting())
        r.w.scan = AgentScan(runs: [])
        await r.hub.refreshAgents()
        #expect(await r.hub.workEnded != nil)
    }

    @Test func driveUpdatesRespectUnknownSpaceAndTheLowSpaceThreshold() {
        var disk = DriveInfo(id: "d", name: "disk", kind: .internal, mountPath: "/", totalBytes: 50_000_000_000,
                             freeBytes: 10_000_000_000, keepFreeBytes: 8_000_000_000)
        #expect(MachineReadings.updatedDrives([disk], free: ["d": 9_900_000_000]) == nil)
        #expect(MachineReadings.updatedDrives([disk], free: ["d": 9_800_000_000])?.first?.freeBytes == 9_800_000_000)
        disk.spaceKnown = false
        #expect(MachineReadings.updatedDrives([disk], free: ["d": 5_000_000_000]) == nil)
    }

    // These inputs intentionally have no command methods. Widening either dependency breaks the build.
    private struct BackupSnapshot: BackupReading {
        func status() async -> BackupStatus {
            BackupStatus(running: false, destination: nil, lastFinished: nil, sources: [], health: .unknown, message: "fixture")
        }
    }

    private struct AccountSnapshot: UsageReading {
        func accounts(fresh: Bool) async -> [AccountUsage] { [] }
        func heard(_ macs: [MacSnapshot]) async {}
        func whenChecked(_ tell: @escaping @Sendable () async -> Void) async {}
    }

    @Test func statusInputsNeedNoAccountOrBackupCommands() async {
        let world = World()
        let collection = MachineReadings(mac: FakeMac(w: world), usage: AccountSnapshot())
        let operations = Maintenance(power: FakePower(w: world), storage: FakeStorage(w: world),
                                     backup: BackupSnapshot(), proxy: FakeProxy(w: world), copies: nil)
        #expect(await collection.accounts(fresh: false).isEmpty)
        #expect(await operations.backupStatus().message == "fixture")
        #expect(await operations.copiesStatus() == nil)
        #expect(world.acts.isEmpty)
    }

    @Test func analysisAndStatusReadsDoNotPerformMaintenance() async throws {
        let r = try await Rig()
        defer { r.done() }
        r.w.news = [EventItem(mac: "pro", kind: "storage", text: "pending")]
        await r.hub.refreshStorage()
        await r.hub.refreshHost()
        await r.hub.refreshDrives()
        let snapshot = await r.hub.me()
        _ = MachineFit.verdict(snapshot)
        let now = Date()
        let reader = try #require(try await r.ctx.db.reader())
        let facts = FactReadings(db: reader)
        _ = try await facts.macDuring(mac: "pro", from: now - 60, to: now)
        _ = try await facts.limitsAround(account: "codex/test", from: now - 60, to: now)
        _ = try await facts.specs(of: "pro")
        #expect(r.w.news.count == 1 && r.w.acts.isEmpty)
        await r.hub.refreshStorage(tick: true)
        #expect(r.w.news.isEmpty)
    }

    @Test func finishingWorkOnlyBringsForwardASyncWhenQuietAndPastBothDelays() {
        let now = Date(timeIntervalSince1970: 10000)
        func sync(_ ended: Double, tried: Double = 61, heavy: Bool = false) -> Bool {
            SyncSchedule.shouldRun(started: now - 120, tried: now - tried, workEnded: now - ended,
                                   every: 3600, heavy: heavy, since: nil, now: now)
        }
        #expect(!sync(15))
        #expect(!sync(16, tried: 60))
        #expect(!sync(16, heavy: true))
        #expect(!sync(70))
        #expect(sync(16))
        #expect(sync(16, tried: -5))
    }

    @Test func retryDependsOnWhetherTheFilesAreStillHereOrAlreadyHeld() {
        let now = Date(timeIntervalSince1970: 10000)
        var status = CarryStatus()
        func due(_ seconds: Double, asked: Bool = false) -> Bool {
            BackupSchedule.carryDue(status, asked: asked, lastTry: now - seconds, now: now)
        }
        #expect(!due(1000, asked: true))
        status.left = CarryCount(files: 1)
        status.wait = .macAway
        #expect(!due(300) && due(301))
        #expect(!due(60, asked: true) && due(61, asked: true))
        status.wait = .battery
        #expect(due(1))
        status.left = CarryCount()
        status.held = CarryCount(files: 1)
        #expect(!due(600, asked: true) && due(601))
        #expect(!BackupSchedule.checkCarry(status, saved: now - 60, lastLook: now - 10, now: now))
        #expect(BackupSchedule.checkCarry(status, saved: now - 5, lastLook: now - 10, now: now))
    }
}
