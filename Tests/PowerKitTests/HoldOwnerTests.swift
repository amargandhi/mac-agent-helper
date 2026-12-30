import Foundation
import Testing
import HelperCore
@testable import PowerKit

/// A hold and whose it is are one thing: saved together, and gone together.
@Suite(.serialized) struct HoldOwnerTests {
    let context: HelperContext
    init() throws {
        let d = FileManager.default.temporaryDirectory.appending(path: "holdowner-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        context = HelperContext(config: try ConfigStore(url: d.appending(path: "config.json")), db: try Database(path: d.appending(path: "t.sqlite").path))
    }
    private func take(_ e: PowerEngine, _ id: String, _ who: String = "claude/s1", pid: Int32? = nil, for s: TimeInterval = 60) async throws { _ = try await e.hold(id: id, reason: "build", by: "claude", who: who, proof: "process", pid: pid, until: .now.addingTimeInterval(s)) }
    private func run(_ key: String) -> AwakeWho { AwakeWho(key: key, by: "claude", proof: "process", person: false, manage: false) }

    @Test func oneTakenAgainStaysItsRunsOwn() async throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["30"]; try p.run(); let e = PowerEngine(context, watch: FakeWatch())
        try await take(e, "h_1", pid: p.processIdentifier); async let one = e.hold(id: "h_9", reason: "build", by: "claude", who: "claude/s1", proof: "process", pid: p.processIdentifier, until: .now + 60), two = e.hold(id: "h_8", reason: "build", by: "claude", who: "claude/s2", proof: "process", pid: nil, until: .now + 60)
        let ids = try await [one.id, two.id]; #expect(ids == ["h_1", "h_8"]); _ = try await e.release("h_8")
        p.terminate(); try await Task.sleep(for: .milliseconds(600)); #expect(await e.holdOwner("h_1") == nil)     // it ended with its process
        try await take(e, "h_1", for: 120); #expect(await e.tick(agentsBusy: false).isEmpty)       // it goes on, so its old end is not told
        #expect(await e.holdOwner("h_1") == "claude/s1"); let later = PowerEngine(context, watch: FakeWatch()); #expect(await later.holdOwner("h_1") == "claude/s1")
        await #expect(throws: Failure.self) { _ = try await e.act(.end("h_1"), by: run("claude/s2")) }; _ = try await e.act(.end("h_1"), by: run("claude/s1")); #expect(await e.holdOwner("h_1") == nil)
    }
    /// A pause and the choice for the display last as long as the request: over a restart, and when its run takes it again.
    @Test func aPauseAndTheDisplayChoiceSurviveARestart() async throws {
        let e = PowerEngine(context, watch: FakeWatch()), me = run("claude/s1"); try await take(e, "h_1", for: 3600)
        var s = AwakeStart(); s.display = .on; _ = try await e.act(.edit("h_1", s), by: me); _ = try await e.act(.pause("h_1"), by: me)
        func item(_ e: PowerEngine) async -> AwakeLogic.Item? { _ = await e.status(); return await e.items["h_1"] }
        for _ in 0..<2 { let i = try #require(await item(PowerEngine(context, watch: FakeWatch()))); #expect(i.paused && i.display == true) }
        let later = PowerEngine(context, watch: FakeWatch()); try await take(later, "h_1", for: 7200); #expect(await item(later)?.paused == true)
        _ = try await later.act(.resume("h_1"), by: me); let i = try #require(await item(PowerEngine(context, watch: FakeWatch()))); #expect(!i.paused && i.display == true)
        // The installed version writes the row again without either, so nothing of the old choice is claimed.
        try await context.db.run("INSERT OR REPLACE INTO power_hold(id,reason,by,proof,pid,pid_started,started,until,boot) SELECT id,reason,by,proof,pid,pid_started,started,until,boot FROM power_hold")
        let back = try #require(await item(PowerEngine(context, watch: FakeWatch()))); #expect(!back.paused && back.display == nil)
    }
    @Test func oneThatCannotBeSavedIsNotTaken() async throws {
        let e = PowerEngine(context, watch: FakeWatch()); _ = await e.status()
        try await context.db.run("CREATE TRIGGER stop BEFORE INSERT ON power_hold BEGIN SELECT RAISE(ABORT,'full'); END")
        await #expect(throws: (any Error).self) { try await take(e, "h_2") }; #expect(await e.holdOwner("h_2") == nil); #expect(await e.status().holds.isEmpty); #expect(try await context.db.run("SELECT * FROM power_hold").isEmpty)
    }
    @Test func ownersFromAnEarlierVersionAreKept() async throws {
        try await context.db.run("CREATE TABLE power_hold(id TEXT PRIMARY KEY, reason TEXT NOT NULL, by TEXT NOT NULL, proof TEXT NOT NULL, pid INTEGER, pid_started REAL, started REAL NOT NULL, until REAL NOT NULL, boot TEXT NOT NULL)")
        try await context.db.run("CREATE TABLE server_hold(id TEXT PRIMARY KEY, who TEXT NOT NULL, reason TEXT NOT NULL, until REAL NOT NULL)")
        for id in ["h_a", "h_b"] { try await context.db.run("INSERT INTO power_hold VALUES(?,'build','claude','process',NULL,NULL,?,?,?)", [.text(id), .real(Date().timeIntervalSince1970), .real(Date().timeIntervalSince1970 + 600), .text(ProcessLook.bootID())]) }
        try await context.db.run("INSERT INTO server_hold VALUES('h_a','codex/s7','build',0)")
        let e = PowerEngine(context, watch: FakeWatch()); #expect(await e.holdOwner("h_a") == "codex/s7"); #expect(await e.holdOwner("h_b") == ""); #expect(await e.status().holds.count == 2)
    }
}
/// For tests that do not care who asks.
extension PowerEngine {
    func hold(id: String, reason: String, by: String, who: String, proof: String, pid: Int32?, until: Date) async throws -> Hold { try await hold(id: id, reason: reason, by: by, who: who, proof: proof, pid: pid, until: until, agent: nil) }
}
