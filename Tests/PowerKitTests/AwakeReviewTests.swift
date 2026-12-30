import AppKit
import Foundation
import Testing
import HelperCore
@testable import PowerKit

/// Faults a review found in Keep awake, each as it could really happen.
@Suite(.serialized) struct AwakeReviewTests {
    let context: HelperContext, watch = FakeWatch(), e: PowerEngine
    let owner = AwakeWho(key: "owner", by: "owner", proof: "owner", person: true, manage: true), boss = AwakeWho(key: "claude/9", by: "claude", proof: "process", person: false, manage: true)
    let codex = AwakeWho(key: "codex/1", by: "codex", proof: "process", person: false, manage: false)
    init() throws {
        let d = FileManager.default.temporaryDirectory.appending(path: "awake-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        context = HelperContext(config: try ConfigStore(url: d.appending(path: "config.json")), db: try Database(path: d.appending(path: "t.sqlite").path)); e = PowerEngine(context, watch: watch)
    }
    private func again(_ w: FakeWatch = FakeWatch()) -> PowerEngine { PowerEngine(context, watch: w) }
    private func start(_ f: (inout AwakeStart) -> Void) -> AwakeAct { var s = AwakeStart(); f(&s); return .start(s) }
    private func code(_ f: () async throws -> Void) async -> ErrorCode? { do { try await f(); return nil } catch { return (error as? Failure)?.code } }
    private func hold(_ id: String, _ reason: String, pid: Int32? = nil, for s: Double = 600) async throws -> Hold { try await e.hold(id: id, reason: reason, by: "codex", who: "codex/1", proof: "process", pid: pid, until: .now + s) }
    private func rows(_ table: String) async throws -> Int { try await context.db.run("SELECT 1 FROM \(table)").count }
    private func left(_ id: String) async -> Double? { await e.report().reasons.first { $0.id == id }?.until?.timeIntervalSinceNow }

    // MARK: A request that ends while it is being saved
    @Test func aProcessThatEndsWhileItIsSavedStopsNothingElse() async throws {
        _ = try await hold("h_old", "kept"); let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["60"]; try p.run(); let pid = p.processIdentifier, n = Looks()
        watch.onRead = { if n.next() == 2 { kill(pid, SIGKILL); for _ in 0..<200 where kill(pid, 0) == 0 { usleep(10_000) } } }      // look 1 is before it is saved, look 2 after
        #expect(await code { _ = try await hold("h_new", "job", pid: pid) } == .notMet); watch.onRead = nil; #expect(n.count >= 2)
        let r = await e.report(); #expect(r.reasons.map(\.id) == ["h_old"]); #expect(r.reasons.first?.state == .active); #expect(r.mac); #expect(try await rows("power_hold") == 1); #expect(await e.tick(agentsBusy: false).isEmpty)
    }
    @Test func timeThatRunsOutWhileItIsSavedStopsNothingElse() async throws {
        _ = try await hold("h_old", "kept"); let n = Looks(); watch.onRead = { if n.next() == 2 { usleep(400_000) } }
        #expect(await code { _ = try await hold("h_new", "short", for: 0.3) } == .notMet); watch.onRead = nil; #expect(await e.report().reasons.map(\.id) == ["h_old"]); #expect(await e.report().mac)
        // The same for one that is renewed: this time its end is also told.
        let m = Looks(); watch.onRead = { if m.next() == 2 { usleep(400_000) } }; #expect(await code { _ = try await hold("h_old", "kept", for: 0.3) } == .notMet); watch.onRead = nil; #expect(await e.tick(agentsBusy: false).map(\.id) == ["h_old"])
    }

    // MARK: One click
    @Test func oneClickNeverRenewsSomebodyElsesTimer() async throws {
        _ = try await e.act(.set("duration", 28800), by: owner); let id = try #require(await e.act(start { $0.preset = true }, by: owner).id); #expect(try #require(await left(id)) > 28700); _ = try await e.act(.pause(id), by: owner); let was = await e.report().reasons[0]
        for a in [start { $0.preset = true }, .toggle("timer"), .toggle("display"), .end(id)] { #expect(await code { _ = try await e.act(a, by: codex) } == .notYours) }
        let now = await e.report().reasons; #expect(now.count == 1 && now[0].id == id && now[0].state == .paused && now[0].by == "owner"); #expect(abs(now[0].until!.timeIntervalSince(was.until!)) < 0.01)
        _ = try await e.act(.end(id), by: owner)
        for who in [codex, boss] {      // an agent gets four hours at most, the first time and every time after
            let one = try #require(await e.act(start { $0.preset = true }, by: who).id); #expect(abs(try #require(await left(one)) - 14400) < 5); #expect(try await e.act(start { $0.preset = true }, by: who).id == one); #expect(abs(try #require(await left(one)) - 14400) < 5); _ = try await e.act(.end(one), by: who)
        }
        for f: (inout AwakeStart) -> Void in [{ $0.seconds = 300 }, { $0.until = .now + 300 }, { $0.indefinite = true }, { $0.condition = "net:wifi" }] { var s = AwakeStart(); s.preset = true; f(&s); #expect(await code { _ = try await e.act(.start(s), by: owner) } == .usage) }
        #expect(await e.report().reasons.isEmpty)
    }
    @Test func fourHoursIsFourHours() async throws {
        #expect(await code { _ = try await e.act(start { $0.seconds = 14401 }, by: codex) } == .limit); let id = try #require(await e.act(start { $0.seconds = 14400 }, by: codex).id); #expect(await code { _ = try await e.act(.extend(id, seconds: 60), by: codex) } == .limit)
    }

    // MARK: What may be undone, and what is noted
    @Test func undoNeedsTheSameRightAsTheChange() async throws {
        let c = try #require(await e.act(.set("battery", 40), by: boss).change); var less = boss; less.manage = false
        #expect(await code { _ = try await e.act(.undo(c), by: less) } == .ownerOnly); #expect(await code { _ = try await e.act(.undo(nil), by: less) } == .notFound); #expect(await e.report().settings.battery == 40); _ = try await e.act(.undo(c), by: boss); #expect(await e.report().settings.battery == 20)
        #expect(await code { _ = try await e.act(.undo(c), by: boss) } == .usage)
    }
    @Test func aChangeThatCannotBeNotedIsTakenBackAlone() async throws {
        _ = await e.report(); try await context.db.run("CREATE TRIGGER stop BEFORE INSERT ON power_change BEGIN SELECT RAISE(ABORT,'full'); END")
        #expect(await code { _ = try await e.act(.set("battery", 40), by: owner) } == .failed); #expect(await e.report().settings.battery == 20); try await context.db.run("DROP TRIGGER stop"); #expect(try await e.act(.set("battery", 40), by: owner).change != nil)
    }
    @Test func aTimerFromAnEarlierVersionOutlivesOff() async throws {
        try await e.setMode(.timed, until: .now + 3600); let off = try await e.act(.mode(.off), by: owner); var r = await e.report(); #expect(r.state == .off); #expect(!r.mac); #expect(r.reasons.count == 1)
        _ = try await e.act(.undo(off.change), by: owner); r = await e.report(); #expect(r.reasons.map(\.id) == ["timer"]); #expect(r.mac)
        _ = try await e.act(.mode(.off), by: owner); _ = try await e.act(.mode(.auto), by: owner); r = await e.report(); #expect(r.mac); #expect(r.reasons.count == 1); #expect(abs(r.reasons[0].until!.timeIntervalSinceNow - 3600) < 5)
    }

    // MARK: The saved list
    @Test func anEndThatCannotBeSavedIsTriedAgain() async throws {
        _ = try await e.act(start { $0.seconds = 1.2 }, by: owner); try await context.db.run("CREATE TRIGGER stop BEFORE DELETE ON power_session BEGIN SELECT RAISE(ABORT,'full'); END"); try await Task.sleep(for: .seconds(1.6))
        let r = await e.report(); #expect(r.reasons.isEmpty && !r.mac); #expect(r.problem?.contains("saved list") == true); #expect(try await rows("power_session") == 1)
        try await context.db.run("DROP TRIGGER stop"); #expect(await e.report().problem == nil); #expect(try await rows("power_session") == 0)
    }
    @Test func oneDamagedRowHidesNothing() async throws {
        let id = try #require(await e.act(start { $0.seconds = 600 }, by: owner).id); _ = try await e.act(.set("battery", 40), by: owner)
        try await context.db.run("INSERT INTO power_session VALUES('s_bad',0,'{')"); try await context.db.run("INSERT INTO power_change VALUES('a_bad',9e9,'x','x',0,'x','{',0)")
        let r = await again().report(); #expect(r.reasons.map(\.id) == [id]); #expect(r.mac); #expect(r.note?.contains("set aside") == true); #expect(r.changes.map(\.what) == ["Changed a setting"]); #expect(try await rows("power_unread") == 1); #expect(try await rows("power_session") == 1)
    }
    @Test func aPausedRequestStaysPaused() async throws {
        _ = try await hold("h_1", "build"); _ = try await e.act(.pause("h_1"), by: codex); #expect(await again().report().reasons.map(\.state) == [.paused]); _ = try await hold("h_1", "build", for: 900); let r = await e.report(); #expect(r.reasons.map(\.state) == [.paused]); #expect(!r.mac)
    }

    // MARK: Limits and interruptions
    @Test func oneInterruptionIsOneNotification() async throws {
        _ = try await e.act(start { $0.seconds = 600 }, by: owner); watch.w.heat = .serious; let one = try #require(await e.report().interruption); watch.w.power = .init(battery: true, mains: false, charging: false, percent: 9)
        let two = try #require(await e.report().interruption); #expect(one.id == two.id); #expect(try #require(await again(watch).report().pause).why == "heat")      // a restarted helper is as careful as before
    }

    // MARK: What leaves this Mac
    @Test func whatMacOSShowsHasNoWords() async throws {
        _ = try await e.act(start { $0.seconds = 600; $0.reason = "Secret film" }, by: owner); _ = try await e.act(.ruleAdd(name: "Secret client", when: ["drive:D1"], display: nil), by: owner); _ = try await e.act(start { $0.condition = "drive:D1" }, by: owner)
        var raw: Unmanaged<CFDictionary>?; #expect(IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess); let all = String(describing: raw?.takeRetainedValue()); #expect(!all.contains("Secret")); #expect(all.contains("Mac Agent Helper: s_"))
        let t = String(decoding: try Wire.encoder().encode(await e.report().redacted), as: UTF8.self); for w in ["Secret", "SSD", "D1"] { #expect(!t.contains(w), "\(w)") }
    }

    // MARK: Drives that go and come back
    @Test func aDriveThatComesBackCounts() async throws {
        let w = AwakeWatch(), path = "/Volumes/Made-\(UUID().uuidString.prefix(6))", ws = NSWorkspace.shared.notificationCenter, c: Set<AwakeCondition> = [.drive("D1")], info = [NSWorkspace.volumeURLUserInfoKey: URL(fileURLWithPath: path, isDirectory: true)]
        let d = DriveInfo(id: "D1", name: "SSD", kind: .external, mountPath: path, totalBytes: 1, freeBytes: 1, keepFreeBytes: 0); w.start {}
        func here() -> Bool? { w.world(using: c).drives.map { $0.contains("D1") } }
        func soon(_ want: Bool?) async -> Bool { for _ in 0..<100 { if here() == want { return true }; try? await Task.sleep(for: .milliseconds(20)) }; return false }
        #expect(here() == nil); w.feed(AwakeFeed(working: nil, readAt: nil, drives: [d], drivesAt: .now, jobs: [])); #expect(here() == true)
        ws.post(name: NSWorkspace.didUnmountNotification, object: nil, userInfo: info); #expect(await soon(false)); w.feed(AwakeFeed(working: nil, readAt: nil, drives: [d], drivesAt: .now - 5, jobs: [])); #expect(here() == false)      // a list made before it went
        ws.post(name: NSWorkspace.didMountNotification, object: nil, userInfo: info); #expect(await soon(true))
        ws.post(name: NSWorkspace.didUnmountNotification, object: nil, userInfo: info); #expect(await soon(false)); w.feed(AwakeFeed(working: nil, readAt: nil, drives: [d], drivesAt: .now + 20, jobs: [])); #expect(here() == true)
        w.feed(AwakeFeed(working: nil, readAt: nil, drives: nil, jobs: [])); #expect(here() == nil)      // the last look failed
    }
    @Test func namesThatLookTheSame() throws {
        #expect(AwakeJobs.id(URL(fileURLWithPath: "/x/A.mov")) != AwakeJobs.id(URL(fileURLWithPath: "/x/a.mov")))
        #expect(try AwakeCondition("net:wifi") == .wifi); let n = try AwakeCondition("ssid:WiFi"); #expect(n == .wifiName("WiFi")); #expect(try AwakeCondition(n.id) == n)
    }
}
private final class Looks: @unchecked Sendable { private let l = NSLock(); private var n = 0; func next() -> Int { l.withLock { n += 1; return n } }; var count: Int { l.withLock { n } } }
