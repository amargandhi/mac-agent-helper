import Foundation
import HelperCore
import Testing
@testable import PowerKit

/// What the owner used Amphetamine for, one after another, seen from outside by macOS's own `pmset`.
/// Not here, because no app may do it without changing the whole Mac: staying awake with the lid closed and no display. `theLidIsSaidHonestly` holds us to saying so.
@Suite(.serialized) struct InsteadOfAmphetamineTests {
    let context: HelperContext, watch = FakeWatch(), e: PowerEngine, tag = "amph" + UUID().uuidString.prefix(6)
    let owner = AwakeWho(key: "owner", by: "owner", proof: "owner", person: true, manage: true)
    init() throws {
        let d = FileManager.default.temporaryDirectory.appending(path: "amph-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        context = HelperContext(config: try ConfigStore(url: d.appending(path: "config.json")), db: try Database(path: d.appending(path: "t.sqlite").path)); e = PowerEngine(context, watch: watch, label: String(tag))
    }
    /// Another program's view: is this Mac kept from sleeping by us?
    private func macOSSaysAwake() throws -> Bool {
        let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); p.arguments = ["-g", "assertions"]; p.standardOutput = o; try p.run()
        let s = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit(); return s.split(separator: "\n").contains { $0.contains(tag) && $0.contains("PreventUserIdleSystemSleep") }
    }
    private func until(_ s: Double = 5, _ f: () async throws -> Bool) async rethrows -> Bool { let end = Date() + s; while Date() < end { if try await f() { return true }; try? await Task.sleep(for: .milliseconds(100)) }; return try await f() }

    /// A long export to an SSD: awake for as long as it runs, the drive too, and everything ends by itself with it.
    @Test func aLongJobWithItsDriveEndsByItself() async throws {
        _ = try await e.act(.set("drives", .array(["SSD"])), by: owner); #expect(try !macOSSaysAwake() && watch.alive.isEmpty)
        let job = Process(); job.executableURL = URL(fileURLWithPath: "/bin/sleep"); job.arguments = ["60"]; try job.run()
        var s = AwakeStart(); s.reason = String(tag); s.condition = "pid:\(job.processIdentifier)"; _ = try await e.act(.start(s), by: owner)
        #expect(try macOSSaysAwake() && watch.alive == ["D1"]); _ = await e.tick(agentsBusy: false); #expect(try macOSSaysAwake())
        job.terminate(); #expect(try await until { try !macOSSaysAwake() && watch.alive.isEmpty }); #expect(await e.report().rules.isEmpty)
    }
    /// While agents work, with nobody asking for it, and no longer.
    @Test func agentsAtWork() async throws {
        _ = await e.tick(agentsBusy: true); #expect(try macOSSaysAwake()); try await e.setMode(.off, until: nil); #expect(try !macOSSaysAwake()); try await e.setMode(.auto, until: nil)
    }
    /// For as long as a drive is there. When it goes, so does the reason.
    @Test func whileADriveIsMounted() async throws {
        _ = try await e.act(.ruleAdd(name: String(tag), when: ["drive:SSD"], display: nil), by: owner); #expect(try macOSSaysAwake())
        watch.change { $0.drives = [] }; #expect(try await until { try !macOSSaysAwake() }); watch.change { $0.drives = ["D1"] }; #expect(try await until { try macOSSaysAwake() })
    }
    @Test func aTimerEndsOnTime() async throws { var s = AwakeStart(); s.reason = String(tag); s.seconds = 1.5; _ = try await e.act(.start(s), by: owner); #expect(try macOSSaysAwake()); #expect(try await until { try !macOSSaysAwake() }) }
    /// Closed with power and a display, macOS stays awake and nothing is said. Without them it sleeps whatever an app asks, so that is said.
    @Test func theLidIsSaidHonestly() {
        func n(_ sleeps: Bool, closed: Bool = true) -> String? { PowerEngine.note(mode: .auto, holds: 1, ours: true, others: [], power: .init(lidClosed: closed, lidSleeps: sleeps, onBattery: false, percent: 90), trouble: nil) }
        #expect(n(false) == nil && n(true) != nil)
    }
}
