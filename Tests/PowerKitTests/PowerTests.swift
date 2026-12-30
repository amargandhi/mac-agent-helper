import Foundation
import IOKit.pwr_mgt
import Synchronization
import Testing
import HelperCore
@testable import PowerKit

/// Names of the holds this test program really has with macOS.
private func real() -> [String] {
    var raw: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess, let all = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
    return (all[NSNumber(value: getpid())] ?? []).filter { ($0[kIOPMAssertionLevelKey] as? Int ?? 0) > 0 && $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertPreventUserIdleSystemSleep }.compactMap { $0[kIOPMAssertionNameKey] as? String }
}

@Suite(.serialized) struct PowerTests {
    let context: HelperContext; let tag = "t" + UUID().uuidString.prefix(6)
    init() throws {
        let d = FileManager.default.temporaryDirectory.appending(path: "powerkit-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        context = HelperContext(config: try ConfigStore(url: d.appending(path: "config.json")), db: try Database(path: d.appending(path: "t.sqlite").path))
    }
    func held() -> Bool { real().contains("Mac Agent Helper: \(tag) h1") }
    func take(_ e: PowerEngine, id: String = "h1", pid: Int32? = nil, for s: TimeInterval = 60) async throws -> Hold { try await e.hold(id: id, reason: tag, by: "claude", who: "claude/s1", proof: "claimed", pid: pid, until: .now.addingTimeInterval(s)) }

    @Test func holdIsRealAndReleaseEndsIt() async throws {
        let e = PowerEngine(context, watch: FakeWatch(), label: tag + " "); _ = try await take(e)
        #expect(held()); #expect(await e.status().awake)
        _ = try await e.release("h1"); #expect(!held())
        await #expect(throws: Failure.self) { _ = try await e.release("h1") }
    }
    @Test func endsOnTimeAndIsReportedOnce() async throws {
        let e = PowerEngine(context, watch: FakeWatch(), label: tag + " "); _ = try await take(e, for: 1.1)
        try await Task.sleep(for: .seconds(1.5)); #expect(!held())
        #expect(await e.tick(agentsBusy: false).map(\.id) == ["h1"]); #expect(await e.tick(agentsBusy: false).isEmpty)
    }
    /// Every quarter of a minute the helper wants both: what ended, and how it stands. One look at the Mac answers both, and what changed before it is in it.
    @Test func aBeatLooksAtTheMacOnce() async throws {
        let w = FakeWatch(), looks = Mutex(0), e = PowerEngine(context, watch: w, label: tag + " "); w.onRead = { looks.withLock { $0 += 1 } }; #expect(await e.beat(agentsBusy: false).status.report?.mac == false)
        let before = looks.withLock { $0 }, b = await e.beat(agentsBusy: true); #expect(looks.withLock { $0 } == before + 1); #expect(b.status.awake && b.ended.isEmpty && b.status.report?.mac == true)
        _ = try await take(e, for: 1.1); #expect(await e.beat(agentsBusy: false).status.holds.map(\.id) == ["h1"]); try await Task.sleep(for: .seconds(1.5))
        let over = await e.beat(agentsBusy: false); #expect(over.ended.map(\.id) == ["h1"] && over.status.holds.isEmpty); #expect(await e.beat(agentsBusy: false).ended.isEmpty)
    }
    @Test func endsWithItsProcess() async throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["30"]; let end = ProgramEnd(p); try p.run()
        let e = PowerEngine(context, watch: FakeWatch(), label: tag + " "); _ = try await take(e, pid: p.processIdentifier); #expect(held())
        p.terminate(); #expect(end.code(within: 10) != nil)
        for _ in 0..<40 where held() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!held()); #expect(await e.tick(agentsBusy: false).count == 1)
        await #expect(throws: Failure.self) { _ = try await take(e, id: "h2", pid: p.processIdentifier) }
    }
    @Test func aRestartedHelperTakesItUpAgain() async throws {
        var e: PowerEngine? = PowerEngine(context, watch: FakeWatch(), label: tag + " "); _ = try await take(e!, pid: getpid()); #expect(held())
        withExtendedLifetime(e) {}; e = nil; for _ in 0..<40 where held() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!held())
        let again = PowerEngine(context, watch: FakeWatch(), label: tag + " "); _ = await again.tick(agentsBusy: false)
        #expect(held()); #expect(await again.status().holds.map(\.id) == ["h1"])
    }
    @Test func sameIdNeverMakesTwo() async throws {
        let e = PowerEngine(context, watch: FakeWatch(), label: tag + " "); _ = try await take(e); _ = try await take(e, for: 90)
        #expect(real().filter { $0 == "Mac Agent Helper: \(tag) h1" }.count == 1); #expect(await e.status().holds.count == 1)
    }
    @Test func modes() async throws {
        let e = PowerEngine(context, watch: FakeWatch(), label: tag + " "); let agents = "Mac Agent Helper: \(tag) Keep awake · Automatic"
        _ = await e.tick(agentsBusy: true); #expect(real().contains(agents))
        _ = try await take(e); try await e.setMode(.off, until: nil)
        #expect(!held()); #expect(!real().contains(agents)); let s = await e.status(); #expect(s.holds.count == 1); #expect(s.note?.contains("not in force") == true)
        try await e.setMode(.on, until: nil); #expect(held()); #expect(real().contains("Mac Agent Helper: \(tag) Keep awake · Always"))
        await #expect(throws: Failure.self) { try await e.setMode(.timed, until: .distantPast) }
        try await e.setMode(.timed, until: .now.addingTimeInterval(1)); #expect(real().contains("Mac Agent Helper: \(tag) Keep awake · Timer"))
        try await Task.sleep(for: .seconds(1.2)); #expect(await e.status().mode == .auto); #expect(!real().contains("Mac Agent Helper: \(tag) Keep awake · Timer"))
    }
    @Test func namesOtherHoldersAndIgnoresNoise() {
        let paths: [Int32: String] = [1: "/sbin/launchd", 5: "/usr/libexec/powerd", 6: "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT", 7: "/usr/bin/caffeinate", 8: "/Applications/T3 Code (Beta).app/Contents/MacOS/T3", 9: "/usr/sbin/coreaudiod", 10: "/usr/bin/backupd"]
        let idle = "PreventUserIdleSystemSleep"
        let c: [OtherHolders.Claim] = [.init(pid: 5, type: idle, level: 255), .init(pid: 6, type: "NoIdleSleepAssertion", level: 255), .init(pid: 7, type: idle, level: 255, behalf: 8), .init(pid: 9, type: idle, level: 255, behalf: 6), .init(pid: 10, type: "BackgroundTask", level: 255), .init(pid: 99, type: idle, level: 255)]
        #expect(OtherHolders.names(OtherHolders.others(c, me: 99, path: { paths[$0] }, parent: { _ in 1 })) == ["ChatGPT", "ChatGPT (sound)", "T3 Code (caffeinate)"])
        let both = OtherHolders.others([.init(pid: 6, type: "PreventUserIdleDisplaySleep", level: 255), .init(pid: 6, type: idle, level: 255), .init(pid: 77, type: idle, level: 255)], me: 99, path: { paths[$0] }, parent: { _ in 1 })
        #expect(both.map(\.name) == ["ChatGPT", "ChatGPT", "Process 77"]); #expect(both.filter(\.display).count == 1)
    }
    @Test func saysWhenItCannotPromise() {
        func n(_ p: MacPower) -> String? { PowerEngine.note(mode: .auto, holds: 1, ours: true, others: [], power: p, trouble: nil) }
        #expect(n(.init(lidClosed: true, lidSleeps: true, onBattery: false, percent: 90))?.contains("Lid closed") == true)
        #expect(n(.init(lidClosed: false, lidSleeps: false, onBattery: true, percent: 6))?.contains("6%") == true); #expect(n(.init(lidClosed: false, lidSleeps: false, onBattery: false, percent: 100)) == nil)
    }

    @Test func aShorterTimeTakesEffectAtOnce() async throws {
        let e = PowerEngine(context, watch: FakeWatch(), label: tag + " "), name = "Mac Agent Helper: \(tag) Keep awake · Timer"; try await e.setMode(.timed, until: .now.addingTimeInterval(3600)); #expect(real().contains(name))
        let end = Date.now.addingTimeInterval(3); try await e.setMode(.timed, until: end); let held = real().contains(name); #expect(held || Date.now >= end)
        for _ in 0..<1200 where real().contains(name) { try await Task.sleep(for: .milliseconds(50)) }; #expect(!real().contains(name))   // it let go by itself, with no tick
        #expect(Date.now >= end, "not before its time")
        #expect(await context.config.value.awakeMode == .auto)
    }
    @Test func modeOutlivesARestart() async throws {
        var e: PowerEngine? = PowerEngine(context, watch: FakeWatch(), label: tag + " "); try await e!.setMode(.on, until: nil); #expect(real().contains("Mac Agent Helper: \(tag) Keep awake · Always"))
        e = nil; for _ in 0..<40 where real().contains("Mac Agent Helper: \(tag) Keep awake · Always") { try await Task.sleep(for: .milliseconds(50)) }
        let again = PowerEngine(context, watch: FakeWatch(), label: tag + " "); _ = await again.tick(agentsBusy: false); #expect(real().contains("Mac Agent Helper: \(tag) Keep awake · Always"))
    }
}
