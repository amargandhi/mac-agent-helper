import Foundation
import Testing
import HelperCore
@testable import PowerKit

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func look(_ id: String, _ f: (inout AwakeWorld) -> Void = { _ in }) -> AwakeMatch.Answer { var w = AwakeWorld(); f(&w); return AwakeLogic().match(id, w, now: t0, started: { _ in .gone }).match }

@Suite struct AwakeSourcesTests {
    @Test func aStuckVPNReadCannotStopRenewals() {
        let gate = DispatchSemaphore(value: 0), news = DispatchSemaphore(value: 0)
        let vpn = AwakeVPN(most: 0.05) {
            gate.wait()
            return ["one": .init(title: "Office", connected: true)]
        }
        vpn.changed = { news.signal() }
        defer { gate.signal() }
        let before = Date()
        #expect(vpn.read().isEmpty)
        #expect(vpn.read().isEmpty)
        #expect(Date().timeIntervalSince(before) < 1)
        gate.signal()
        #expect(news.wait(timeout: .now() + 2) == .success)
        gate.signal()
        #expect(vpn.read()["one"]?.connected == true)
    }

    // MARK: What is written
    @Test func everyNewConditionReadsBackAsItWasWritten() throws {
        for (a, b) in [("audio:playing", "audio:playing"), ("sound:External", "audio:external"), ("audio:BuiltIn:x", "audio:BuiltIn:x"), ("usb:05AC-8262", "usb:05ac-8262"), ("bt:AA:BB:CC:DD:EE:FF", "bt:aa-bb-cc-dd-ee-ff"), ("cpu:60", "cpu:60@5"), ("cpu:60%@10m", "cpu:60@10"), ("idle:10m", "idle:10"), ("used:5", "used:5"), ("ip:10.0.0.0/8", "ip:10.0.0.0/8"), ("ip:FD00::1", "ip:fd00::1"), ("dns:Corp.Example", "dns:corp.example")] { let c = try AwakeCondition(a); #expect(c.id == b); #expect(try AwakeCondition(c.id) == c) }
        for bad in ["cpu:99", "cpu:4", "cpu:50@0", "cpu:50@61", "cpu:50@", "cpu:x", "idle:0", "idle:721", "used:x", "ip:10.0.0", "ip:10.0.0.1/33", "ip:10.0.0.1/", "ip:fd00::/129", "usb:", "dns:"] { #expect(throws: Failure.self, "\(bad)") { try AwakeCondition(bad) } }
    }
    @Test func addressesMatchByRange() throws {
        let r = try #require(AwakeAddress("192.168.4.0/22")); #expect(r.contains("192.168.7.255")); #expect(!r.contains("192.168.8.0")); #expect(!r.contains("fd00::1")); #expect(!r.contains("nonsense"))
        let six = try #require(AwakeAddress("fd12:3456::/32")); #expect(six.contains("fd12:3456:1::9%en0")); #expect(!six.contains("fd12:3457::1")); #expect(AwakeAddress("10.0.0.1")!.contains("10.0.0.1")); #expect(!AwakeAddress("10.0.0.1")!.contains("10.0.0.2"))
    }

    // MARK: What matches. Not known is never a match
    @Test func nothingReadIsUnknown() { for id in ["audio:playing", "audio:external", "audio:X", "usb:05ac-8262", "bt:aa-bb-cc-dd-ee-ff", "cpu:50@5", "idle:10", "used:10", "ip:10.0.0.1", "dns:x"] { #expect(look(id) == .unknown, "\(id)") } }
    @Test func sound() {
        func a(_ o: String?, _ e: Bool, _ p: Bool?) -> (inout AwakeWorld) -> Void { { $0.audio = .init(external: e, output: o, playing: p) } }
        #expect(look("audio:playing", a("X", false, true)) == .yes); #expect(look("audio:playing", a("X", false, false)) == .no); #expect(look("audio:playing", a("X", false, nil)) == .unknown); #expect(look("audio:playing", a(nil, false, nil)) == .no)
        #expect(look("audio:X", a("X", false, nil)) == .yes); #expect(look("audio:X", a("Y", true, nil)) == .no); #expect(look("audio:external", a("Y", true, nil)) == .yes); #expect(look("audio:external", a(nil, false, nil)) == .no)
    }
    @Test func devicesAndNames() {
        #expect(look("usb:05ac-8262") { $0.usb = ["05ac-8262"] } == .yes); #expect(look("usb:05ac-8262") { $0.usb = [] } == .no); #expect(look("bt:aa-bb-cc-dd-ee-ff") { $0.bluetooth = [] } == .no)
        #expect(look("ip:10.0.0.0/8") { $0.addresses = ["fe80::1", "10.4.0.2"] } == .yes); #expect(look("ip:10.0.0.0/8") { $0.addresses = [] } == .no); #expect(look("dns:1.1.1.1") { $0.dns = ["1.1.1.1"] } == .yes); #expect(look("dns:1.1.1.1") { $0.dns = ["9.9.9.9"] } == .no)
    }
    @Test func beingUsedAndNotBeingUsed() {
        var m = Made(); m.world.idle = 240; m.rule("used:5", name: "Here"); m.rule("idle:10", name: "Away"); var o = m.step(); #expect(o.wants.map(\.name) == ["Here"]); #expect(o.next == m.now + 60)      // looked at again exactly when it changes
        m.pass(60); m.world.idle = 300; o = m.step(); #expect(o.wants.isEmpty); #expect(o.next == m.now + 300); m.pass(300); m.world.idle = 600; #expect(m.step().wants.map(\.name) == ["Away"]); m.world.idle = 1; #expect(m.step().wants.map(\.name) == ["Here"])
    }
    @Test func processorUseIsOverTheWholeTime() {
        var p = AwakeMeter(); #expect(p.isEmpty && p.use(minutes: 1) == nil); var busy: UInt32 = .max - 500, all: UInt32 = .max - 900, at = 100.0      // both run over on the way
        func step(_ percent: UInt32) { busy = busy &+ percent * 15; all = all &+ 1500; at += 15; p.add(at: at, busy: busy, all: all) }
        for _ in 0..<4 { step(80) }; #expect(p.use(minutes: 1) == nil); step(80); #expect(p.use(minutes: 1).map { abs($0 - 80) < 0.01 } == true); #expect(p.use(minutes: 5) == nil)
        for _ in 0..<20 { step(80) }; #expect(p.use(minutes: 5).map { abs($0 - 80) < 0.01 } == true); step(0); #expect(p.use(minutes: 5).map { $0 > 75 } == true); #expect(p.use(minutes: 1).map { abs($0 - 60) < 0.01 } == true)
        at += 300; step(80); #expect(p.use(minutes: 1) == nil)      // nobody looked for five minutes
        #expect(look("cpu:50@5") { $0.busy = [5: 50] } == .yes); #expect(look("cpu:50@5") { $0.busy = [5: 49.9] } == .no); #expect(look("cpu:50@10") { $0.busy = [5: 90] } == .unknown)
    }

    // MARK: Listening only when somebody waits
    @Test func nothingListensUntilItIsNeededAndNothingAfter() throws {
        let w = AwakeWatch(); w.start {}; _ = w.world(using: [.mains, .wifi]); _ = w.choices(); #expect(w.listening.isEmpty)
        let c = try Set(["audio:playing", "usb:05ac-8262", "ip:10.0.0.0/8", "cpu:50@5"].map(AwakeCondition.init)); let r = w.world(using: c); #expect(w.listening == ["audio", "usb", "net", "processor"]); #expect(r.usb != nil && r.addresses != nil && r.busy.isEmpty)
        _ = w.world(using: []); #expect(w.listening.isEmpty); #expect(w.world(using: []).usb == nil)
        #expect(!AwakeBluetooth.canAsk); #expect(!w.choices().contains { $0.kind == "bluetooth" }); w.askForBluetooth(); _ = w.world(using: [.bluetooth("aa-bb-cc-dd-ee-ff")]); #expect(w.listening.isEmpty)      // a build with no text to show never asks: macOS would stop it
    }

    // MARK: A drive that goes and comes back
    @Test func aDrivePluggedInAgainAtOnceCountsAtOnce() {
        let w = AwakeWatch(), ssd = DriveInfo(id: "D1", name: "SSD", kind: .external, mountPath: "/Volumes/SSD", totalBytes: 9, freeBytes: 5, keepFreeBytes: 0)
        func scan(_ d: [DriveInfo], _ after: Double = 0) { w.feed(.init(working: nil, readAt: nil, drives: d, drivesAt: Date() + after, jobs: [])) }; var here: Bool? { w.world(using: [.drive("D1")]).drives?.contains("D1") }
        #expect(here == nil); scan([ssd]); #expect(here == true); w.lost("/Volumes/SSD"); #expect(here == false)
        scan([ssd], 1); #expect(here == false)      // a scan that began before it went
        scan([], 2); w.back("/Volumes/Other"); scan([ssd], 3); #expect(here == false); w.back("/Volumes/SSD"); #expect(here == true)
    }

    @Test func displaysAreCountedOnlyWhileSomebodyWaits() async throws {
        let n = Count(), news = Count(), s = AwakeScreens(every: 0.02, read: { n.add(); return .init(count: n.c > 0 ? 2 : 1, external: n.c > 0, mirrored: false) }); s.changed = { news.add() }
        try await Task.sleep(for: .milliseconds(80)); #expect(n.n == 0 && !s.isListening); s.use(true); s.use(true); #expect(s.isListening); #expect(await until { n.n > 4 }); #expect(news.n == 0)
        n.cleared(); #expect(await until { news.n == 1 }); try await Task.sleep(for: .milliseconds(80)); #expect(news.n == 1); s.use(false); #expect(!s.isListening)      // told once
        let w = AwakeWatch(); w.start {}; _ = w.world(using: [.external]); #expect(w.listening == ["screens"]); _ = w.world(using: []); #expect(w.listening.isEmpty)
    }

    @Test func aWiFiServiceThatDoesNotAnswerHoldsNothingUp() async throws {
        let gate = DispatchSemaphore(value: 0), n = Count(), news = Count(), w = AwakeWiFi(most: 0.1, keeps: 0.5, read: { n.add(); if n.n > 1 { gate.wait() }; return n.n > 2 ? "Second" : "First" }); w.changed = { _ in news.add() }
        #expect(w.now() == "First"); let at = Date(); #expect(w.now() == "First")      // the last answer, for a while
        #expect(w.now() == "First"); #expect(Date().timeIntervalSince(at) < 0.4); #expect(n.n == 2); try await Task.sleep(for: .milliseconds(600)); #expect(w.now() == nil); #expect(n.n == 2)      // nobody knows now, and it is not asked again on top
        #expect(news.n == 0); gate.signal(); #expect(await until { news.n == 1 })      // the same answer as before, but somebody had gone on with none
        gate.signal(); #expect(w.now() == "Second"); #expect(news.n == 1); #expect(w.now() == "Second"); gate.signal(); gate.signal(); try await Task.sleep(for: .milliseconds(100)); #expect(news.n == 1)      // late, and nothing new
    }
    @Test func theMacsConditionHearsOfDisplaysToo() async throws {
        let n = Count(), w = ConditionWatch(screens: AwakeScreens(every: 0.02, read: { .init(count: n.c > 0 ? 2 : 1, external: n.c > 0, mirrored: false) })), news = Count()
        let t = Task { for await _ in w.follow() { news.add() } }; try await Task.sleep(for: .milliseconds(100)); let before = news.n; n.cleared(); #expect(await until { news.n > before }); t.cancel()
    }

    // MARK: Drives that must not go to sleep
    private func folder() throws -> URL { let d = FileManager.default.temporaryDirectory.appending(path: "alive-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); return d }
    private func until(_ s: Double = 3, _ f: () -> Bool) async -> Bool { let end = Date() + s; while Date() < end { if f() { return true }; try? await Task.sleep(for: .milliseconds(10)) }; return f() }
    @Test func aDriveIsTouchedAgainAndAgainAndLeftClean() async throws {
        let d = try folder(), f = d.appending(path: AwakeDrives.file); defer { try? FileManager.default.removeItem(at: d) }; let a = AwakeDrives(every: 0.05); #expect(!a.isRunning)
        a.keep(["D1": d.path]); #expect(await until { a.state("D1")?.state == .on }); let first = try Data(contentsOf: f); #expect(first.count < 80); try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: f.path)
        #expect(await until { (try? FileManager.default.attributesOfItem(atPath: f.path)[.modificationDate] as? Date).map { $0.timeIntervalSince1970 > 1000 } == true }); a.keep([:]); #expect(!a.isRunning); #expect(a.state("D1") == nil); #expect(await until { !FileManager.default.fileExists(atPath: f.path) })
    }
    /// Only with a volume made for it: AWAKE_TEST_VOLUME=/Volumes/Name. How long one touch takes, and that the volume can still be ejected.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AWAKE_TEST_VOLUME"] != nil)) func aRealVolume() async throws {
        let v = try #require(ProcessInfo.processInfo.environment["AWAKE_TEST_VOLUME"]), a = AwakeDrives(every: 1), at = Date(); a.keep(["D": v]); #expect(await until { a.state("D")?.state == .on }); print("REAL VOLUME first touch \(Int(Date().timeIntervalSince(at) * 1000)) ms", (try? FileManager.default.contentsOfDirectory(atPath: v)) ?? [])
        try await Task.sleep(for: .seconds(3)); a.keep([:]); #expect(await until { !FileManager.default.fileExists(atPath: v + "/" + AwakeDrives.file) }); print("REAL VOLUME left with", (try? FileManager.default.contentsOfDirectory(atPath: v)) ?? [])
    }
    @Test func somebodysOwnFileIsNeverTouched() throws {
        let d = try folder(), f = d.appending(path: AwakeDrives.file); defer { try? FileManager.default.removeItem(at: d) }
        try Data("mine".utf8).write(to: f); #expect(AwakeDrives.touch(d.path)?.contains("not ours") == true); AwakeDrives.clear(d.path); #expect(try Data(contentsOf: f) == Data("mine".utf8)); try FileManager.default.removeItem(at: f)
        let other = d.appending(path: "other"); try Data("mine".utf8).write(to: other); try FileManager.default.createSymbolicLink(at: f, withDestinationURL: other); #expect(AwakeDrives.touch(d.path)?.contains("not ours") == true); AwakeDrives.clear(d.path); #expect(try Data(contentsOf: other) == Data("mine".utf8)); #expect(AwakeDrives.touch("/no/such/drive") == "Couldn’t reach this drive.")
    }
    @Test func aDriveThatStopsAnsweringIsLeftAlone() async throws {
        let gate = DispatchSemaphore(value: 0), count = Count(), a = AwakeDrives(every: 0.02, slow: 0.1, touch: { _ in count.add(); gate.wait(); return nil }, clear: { _ in count.cleared() })
        a.keep(["D1": "/x"]); try await Task.sleep(for: .milliseconds(400)); #expect(count.n == 1); #expect(a.state("D1")?.state == .unavailable)      // twenty rounds, one touch
        a.keep([:]); #expect(count.c == 0); gate.signal(); #expect(await until { count.c == 1 }); #expect(count.n == 1)      // it came back after we had stopped: tidied up, and nothing more
    }
}
private final class Count: @unchecked Sendable { private let l = NSLock(); private var a = 0, b = 0; func add() { l.withLock { a += 1 } }; func cleared() { l.withLock { b += 1 } }; var n: Int { l.withLock { a } }; var c: Int { l.withLock { b } } }
