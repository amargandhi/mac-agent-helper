import Foundation
import Testing
import HelperCore
@testable import HelperServer

@Suite struct ChangesTests {
    @Test func aChangeBeforeTheWaitIsNotMissed() async throws {
        let c = Changes(), s = c.stamp(.drives); c.bump(.drives); let t = Date()
        try await c.next(.drives, after: s, within: 20); #expect(Date().timeIntervalSince(t) < 5)
        let other = c.stamp(.drives); c.bump([.peers, .needs]); #expect(c.stamp(.drives) == other && c.stamp(.all) > other)
        try await c.next([.drives, .needs], after: c.stamp([.drives, .needs]), within: 0.05); #expect(c.waiters == 0)      // time ran out
    }
    @Test func manyWaitersAreAllToldAndNoneIsLeftBehind() async throws {
        let c = Changes(), n = Told()
        let all = (0..<200).map { i in Task { for _ in 0..<20 { try await c.next(i % 2 == 0 ? .drives : .peers, after: c.stamp(i % 2 == 0 ? .drives : .peers), within: 0.3) }; n.add() } }
        let noise = Task { while !Task.isCancelled { c.bump(.drives); c.bump(.peers); await Task.yield() } }
        for t in all { try await t.value }; noise.cancel(); #expect(n.count == 200 && c.waiters == 0)
    }
    @Test func cancellingEndsAWaitAtOnce() async throws {
        let c = Changes(); let t = Task { try await c.next(.sync, after: c.stamp(.sync), within: 60) }
        while c.waiters == 0 { try await Task.sleep(for: .milliseconds(2)) }
        t.cancel(); await #expect(throws: CancellationError.self) { try await t.value }; #expect(c.waiters == 0)
        let gone = Task { withUnsafeCurrentTask { $0?.cancel() }; try await c.next(.sync, after: c.stamp(.sync), within: 60) }
        await #expect(throws: CancellationError.self) { try await gone.value }; #expect(c.waiters == 0)
    }
    final class Told: @unchecked Sendable { private let l = NSLock(); private(set) var count = 0; func add() { l.lock(); count += 1; l.unlock() } }

    @Test func aWaitIsToldWhenTheDriveComesAndStillHasADeadline() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let w = Task { let a = await r.ask("wait", ["what": "drive", "id": "ssd", "up_to_s": 30]); return (a, Date()) }
        while r.hub.changes.waiters == 0 { try await Task.sleep(for: .milliseconds(2)) }
        r.w.drives += [World.drive("ssd", "SSD", .external, free: 100)]; let t = Date(); await r.hub.refreshDrives()
        let (a, at) = await w.value; #expect(a.error == nil && a.data?["met"]?.bool == true && at.timeIntervalSince(t) < 0.9)
        let late = await r.ask("wait", ["what": "drive", "id": "never", "up_to_s": 1]); #expect(late.error?.code == .notMet && late.data?["met"]?.bool == false)
    }
    @Test func theMarkIsForgottenWhenAnythingIsWrittenOrAReadingGrowsOld() async throws {
        let r = try await Rig(peer: Rig.app); defer { r.done() }; await r.fill(); let h = r.hub
        let rev = try #require(await r.ask("snapshot", ["scope": "fleet", "since": "none"]).data?["revision"]?.string)
        #expect(await h.isStill("fleet", rev)); #expect(await !h.isStill("me", rev)); #expect(await !h.isStill("fleet", "none"))
        await h.log("drive", "x"); #expect(await !h.isStill("fleet", rev))
        for f in [{ await h.refreshHost() }, { await h.refreshAgents() }, { await h.refreshDrives() }, { await h.refreshNetwork() }, { await h.refreshAwake() }, { await h.refreshStorage() }, { await h.refreshBackup() }, { await h.refreshProxy() }, { await h.refreshSync() }, { await h.refreshAccounts() }, { await h.refreshPeers() }, { await h.refreshConfig() }, { await h.reloadNeeds() }, { await h.set(can: []) }, { await h.note("sync", "Half way.") }] as [@Sendable () async -> Void] {
            // Something the last one set going may still be written in between. That only costs a picture.
            for _ in 0..<50 { let (_, stamp, until) = await h.stamped(); await h.keep("fleet", "a", stamp: stamp, until: until); #expect(until.timeIntervalSinceNow <= 15); if await h.isStill("fleet", "a") { break }; try await Task.sleep(for: .milliseconds(10)) }
            #expect(await h.isStill("fleet", "a"))
            await f(); #expect(await !h.isStill("fleet", "a"))
        }
        let (_, stamp, _) = await h.stamped(); await h.keep("fleet", "a", stamp: stamp, until: Date().addingTimeInterval(-1)); #expect(await !h.isStill("fleet", "a"))
    }
    @Test func theIconSignalIsWrittenOnlyWhenTheIconChanges() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let h = r.hub, file = Paths.iconSignal(in: r.folder), w = IconSignalWriter(hub: h, file: file); w.start()
        func read() -> IconSignal? { (try? Data(contentsOf: file)).flatMap { try? Wire.decoder().decode(IconSignal.self, from: $0) } }
        func node() -> UInt64 { var s = stat(); return stat(file.path, &s) == 0 ? s.st_ino : 0 }
        func until(_ f: (IconSignal) -> Bool) async throws { for _ in 0..<300 { if let s = read(), f(s) { return }; try await Task.sleep(for: .milliseconds(10)) }; Issue.record("The signal did not change: \(String(describing: read()))") }
        try await until { $0.macs.map(\.id) == ["pro", "mini"] && $0.macs[0].state == .live && !$0.macs[0].busy && $0.needs.isEmpty && !$0.storage }
        let first = node(); for _ in 0..<3 { await h.refreshHost(); await h.refreshDrives(); await h.record(); await h.log("drive", "x") }
        try await Task.sleep(for: .milliseconds(700)); #expect(node() == first)      // a heartbeat is not news
        var a = AgentRun(id: "a", pid: 1, tool: "claude", host: "Terminal", project: "secret-project", startedAt: nil, cpuPercent: 1, busy: true); a.product = "x"
        r.w.agents = [a]; await h.refreshAgents(); try await until { $0.macs[0].busy }; #expect(node() != first)
        let n = try await h.needs.raise(.init(text: "secret words", asker: .init(key: "s", isCertain: true, by: "claude", via: nil, claimed: false))).item; await h.reloadNeeds(); try await until { $0.needs == [n.id] }
        #expect(!(try String(contentsOf: file, encoding: .utf8)).contains("secret"))
        try await h.needs.snooze(n.id, until: Date().addingTimeInterval(1.6)); await h.reloadNeeds(); try await until { $0.needs.isEmpty }; try await until { $0.needs == [n.id] }   // it comes back by itself
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        w.stop(); #expect(!FileManager.default.fileExists(atPath: file.path)); #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path).isEmpty)
    }
    @Test func aLongSilenceIsOneWriteWithEveryGap() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let db = r.ctx.db, old = Date().timeIntervalSince1970 - 900
        try await db.run("INSERT INTO sample VALUES(?,'state/pro',1,'macos')", [.real(old)])
        try await db.run("CREATE TABLE seen(n INTEGER)"); try await db.run("CREATE TRIGGER t AFTER INSERT ON sample WHEN new.series='disk/pro/int' AND new.src='macos' BEGIN SELECT RAISE(ABORT,'full'); END")
        await r.hub.record(); #expect(try await db.run("SELECT COUNT(*) AS n FROM sample").first?["n"]?.int == 1)       // all or nothing
        try await db.run("DROP TRIGGER t"); await r.hub.record()                                                      // the same helper, on its next beat
        #expect(try await db.run("SELECT COUNT(*) AS n FROM sample WHERE src='gap' AND series='state/pro' AND abs(at-?)<0.01", [.real(old + 60)]).first?["n"]?.int == 1); #expect(try await db.points("cpu/pro", from: Date().addingTimeInterval(-60)).last?.value == 10)
        let again = try await Rig(); defer { again.done() }; await again.fill()
        try await again.ctx.db.run("INSERT INTO sample VALUES(?,'state/pro',1,'macos')", [.real(old)]); await again.hub.record()
        let gaps = try await again.ctx.db.run("SELECT series, at, value FROM sample WHERE src='gap' ORDER BY series"); #expect(gaps.compactMap { $0["series"]?.string } == ["agents/mini", "agents/pro", "awake/mini", "awake/pro", "cpu/mini", "cpu/pro", "disk/pro/int", "state/mini", "state/pro"])
        #expect(gaps.allSatisfy { $0["value"]?.double == nil && abs(($0["at"]?.double ?? 0) - old - 60) < 0.01 }); #expect(try await again.ctx.db.points("cpu/pro", from: Date().addingTimeInterval(-60)).last?.value == 10)
    }
    @Test func factsThatCouldNotBeWrittenAreWrittenOnTheNextBeat() async throws {
        let r = try await Rig(); defer { r.done() }; await r.hub.refreshHost(); let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "facts-\(UUID().uuidString)"), url = folder.appending(path: "facts.json"); try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path); try? fm.removeItem(at: folder) }
        try Data("old".utf8).write(to: url); let f = await r.hub.facts()
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path); await Scheduler.writeFacts(f, to: url); #expect(try Data(contentsOf: url) == Data("old".utf8))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path); await Scheduler.writeFacts(f, to: url)
        #expect(try Wire.decoder().decode(FleetSnapshot.self, from: Data(contentsOf: url)).me == f.me && fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        try Data("same".utf8).write(to: url); await Scheduler.writeFacts(f, to: url); #expect(try Data(contentsOf: url) == Data("same".utf8))      // nothing new, so not written again
    }
    static func account(_ used: Double, at: Date = Date()) -> AccountUsage {
        var a = AccountUsage(id: "claude/a", provider: .claude, email: "bill@example.invalid", organisation: "bill@example.invalid", plan: "Max", displayName: "bill@example.invalid", signedInOn: ["pro"], limits: Reading([LimitWindow(id: "week", title: "Week", usedPercent: used, resetsAt: Date().addingTimeInterval(86400), durationSeconds: 604800)], state: .live, at: at, source: "test"))
        a.ordinaryUsageAllowed = true; return a
    }
    @Test func aCheckThatEndsLaterEndsAWaitForALimit() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); r.w.accounts = [Self.account(99)]; await r.hub.refreshAccounts()
        await r.hub.followAccounts()
        async let a = r.ask("wait", ["what": "limit", "id": "claude/a", "up_to_s": 8]); try await Task.sleep(for: .milliseconds(300))
        r.w.accounts = [Self.account(10)]; let t = Date(); await r.w.checked?()
        #expect(await a.error == nil && Date().timeIntervalSince(t) < 2)
    }
    @Test func aMacThatIsNotAnsweringAuthorisesNothing() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); r.w.accounts = []; await r.hub.refreshAccounts()
        var m = RoomWordsTests.mac(.yes); m.accounts = [Self.account(10)]; r.w.peers = [m]; await r.hub.refreshPeers()
        #expect(await r.hub.isMet(.init(kind: .account, id: "claude/a", place: nil), since: .distantPast))
        m.state = .lastKnown; r.w.peers = [m]; await r.hub.refreshPeers(); let f = await r.hub.fleet()
        #expect(f.macs[1].accounts[0].limits.state == .lastKnown && f.accounts[0].limits.state == .lastKnown); #expect(await !r.hub.isMet(.init(kind: .account, id: "claude/a", place: nil), since: .distantPast))
    }
    @Test func noAddressIsInTheFactsWhicheverNameItCameIn() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); r.w.accounts = [Self.account(10)]; await r.hub.refreshAccounts(); await r.hub.log("limit", "Claude bill@example.invalid passed 80 %.")
        let t = String(decoding: try Wire.encoder().encode(await r.hub.facts()), as: UTF8.self); #expect(!t.contains("bill") && !t.contains("example") && t.contains("passed 80 %") && t.contains("Max"))
        #expect(await r.hub.fleet().accounts[0].email == "bill@example.invalid")
    }
    @Test func aPeersReadingShownHereStillGetsOnePoint() async throws {
        let r = try await Rig(); defer { r.done() }
        let at = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) - 30)
        var a = Self.account(97, at: at); a.limits.source = "peer"
        r.w.accounts = [a]
        await r.fill(); await r.hub.record(); await r.hub.record()
        let points = try await r.ctx.db.points("usage/claude/a/week", from: .distantPast)
        #expect(points.map(\.value) == [97] && points.first?.at == at)
    }
    @Test func heatIsRecordedWhenItChangesAndAPeersPointOnce() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); var m = RoomWordsTests.mac(.yes), at = Date().addingTimeInterval(-300); at = Date(timeIntervalSince1970: at.timeIntervalSince1970.rounded()); m.accounts = [Self.account(40, at: at)]
        for heat in ["normal", "critical", nil, "normal", "normal"] { m.host?.readings = MacReadings(); m.host?.readings?.heat = heat; r.w.peers = [m]; await r.hub.refreshPeers(); await r.hub.record() }
        #expect(try await r.ctx.db.points("heat/\(m.id)", from: .distantPast).map(\.value) == [0, 3, nil, 0])
        let again = try await HelperServer(r.ctx, services: r.services, socket: r.socket + "2", facts: r.folder.appending(path: "facts2.json"), peers: FakePeers(info: Rig.agent)).hub; await again.refreshPeers(); await again.record()
        #expect(try await r.ctx.db.points("usage/claude/a/week", from: .distantPast).count == 1)
    }
}
