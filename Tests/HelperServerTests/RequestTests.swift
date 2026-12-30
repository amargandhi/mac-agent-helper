import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// One act for each id, and a result that is told as it was.
@Suite struct RequestTests {
    private func log() async throws -> (Database, RequestLog) { let d = try Database(path: ":memory:"), l = RequestLog(db: d); try await l.prepare(); return (d, l) }

    @Test func longIdsAreNeverShortenedIntoOne() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let long = String(repeating: "a", count: 64)
        for n in ["1", "2"] { #expect(await r.ask("vpn", ["action": "on"], id: long + n).error == nil) }
        #expect(r.w.acts == ["vpn true", "vpn true"]); #expect(await r.ask("vpn", ["action": "on"], id: long + "2").error == nil); #expect(r.w.acts.count == 2)
        #expect(await r.ask("show", ["topic": "request", "id": .string(long + "2")]).text.contains(long + "2"))
        for bad in [String(repeating: "a", count: 129), "a b", "", "é", "-x"] { #expect(await r.ask("vpn", ["action": "off"], id: bad).error?.code == .usage) }
        #expect(await r.ask("vpn", ["action": "off", "request_id": "a b"], as: Rig.far, via: "mini").error?.code == .usage); #expect(r.w.acts.count == 2)
    }
    /// Somebody else holds the file for longer than is waited for. Nothing has begun, so an agent may ask again, and is told so.
    @Test func whatCouldNotBeginMayBeAskedAgain() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "held-\(UUID().uuidString).sqlite").path; defer { for e in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file + e) } }
        let d = try Database(path: file), l = RequestLog(db: d), other = try Database(path: file); try await l.prepare(); try await d.run("PRAGMA busy_timeout=50"); try await other.run("BEGIN IMMEDIATE")
        do { _ = try await l.start("r_1", verb: "sync", args: [:], peer: nil); Issue.record("it began") } catch { let f = error as? Failure; #expect(f?.code == .failed && f?.retry == "safe" && f?.message.contains("nothing was done") == true, "\(error)") }
        try await other.run("ROLLBACK"); guard case .new = try await l.start("r_1", verb: "sync", args: [:], peer: nil) else { Issue.record("it did not begin"); return }
    }
    @Test func aResultThatCannotBeSavedIsStillTold() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        try await r.ctx.db.run("CREATE TRIGGER t BEFORE UPDATE OF answer ON server_request BEGIN SELECT RAISE(ABORT,'receipt'); END")
        r.w.kept = "/x.original"; let args: [String: JSONValue] = ["store": "claude-projects", "path": "/x.original"]
        let a = await r.ask("storage-delete-original", args, id: "r_d", as: Rig.app)
        #expect(a.error == nil && a.outcome == .complete && a.text.contains("Do not repeat")); #expect(r.w.acts == ["delete"])
        #expect(await r.ask("storage-delete-original", args, id: "r_d", as: Rig.app).outcome == .complete); #expect(await r.ask("storage-delete-original", ["store": "x"], id: "r_d", as: Rig.app).error?.code == .usage)
        #expect(await r.ask("show", ["topic": "request", "id": "r_d"]).outcome == .complete); #expect(r.w.acts == ["delete"])
        try await r.ctx.db.run("DROP TRIGGER t"); #expect(await r.ask("show", ["topic": "request", "id": "r_d"]).outcome == .complete)
        #expect(try await r.ctx.db.run("SELECT answer FROM server_request WHERE id='r_d'").first?["answer"]?.string?.contains("complete") == true)
    }
    @Test func aRefusalKeepsItsCodeAndFixWhenLookedUp() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let a = await r.ask("hold", ["for_s": 14401, "reason": "x"], id: "r_h"), b = await r.ask("show", ["topic": "request", "id": "r_h"])
        #expect(a.error?.code == .limit && b.error?.code == .limit && b.error?.fix == a.error?.fix && b.outcome == .notDone)
    }
    @Test func aRunningRequestIsNeverForgottenAndItsResultGoesToItself() async throws {
        let (_, l) = try await log()
        guard case .new(let first) = try await l.start("r", verb: "restore", args: ["id": "a"], peer: nil) else { Issue.record("not new"); return }
        try await l.prune(now: Date().addingTimeInterval(25 * 3600))
        guard case .different = try await l.start("r", verb: "restore", args: ["id": "b"], peer: nil) else { Issue.record("started twice"); return }
        guard case .running = try await l.start("r", verb: "restore", args: ["id": "a"], peer: nil) else { Issue.record("not running"); return }
        _ = await l.finish("r", attempt: first, verb: "restore", args: ["id": "a"], Answer(req: "r", text: "one"))
        try await l.prune(now: Date().addingTimeInterval(23 * 3600)); #expect(try await l.find("r")?.answer?.text == "one")
        // A late answer from another attempt never takes the place of this one.
        let late = await l.finish("r", attempt: "other", verb: "restore", args: ["id": "a"], Answer(req: "r", text: "two")); #expect(late.text == "two"); #expect(try await l.find("r")?.answer?.text == "one")
        try await l.prune(now: Date().addingTimeInterval(25 * 3600))
        guard case .new = try await l.start("r2", verb: "restore", args: [:], peer: nil) else { Issue.record("not new"); return }
    }
    @Test func afterARestartNothingIsStillRunning() async throws {
        let (d, l) = try await log(); _ = try await l.start("r", verb: "backup", args: [:], peer: nil)
        let again = RequestLog(db: d); try await again.prepare()
        #expect(try await again.find("r")?.answer?.error?.code == .unconfirmed)
        try await again.prune(now: Date().addingTimeInterval(2 * 86400)); #expect(try await again.find("r") != nil)       // not known, so kept longer
        try await again.prune(now: Date().addingTimeInterval(8 * 86400)); #expect(try await again.find("r") == nil)
    }
    @Test func aTableFromTheInstalledVersionIsTakenOver() async throws {
        let d = try Database(path: ":memory:"), l = RequestLog(db: d)
        try await d.run("CREATE TABLE server_request(id TEXT PRIMARY KEY, at REAL NOT NULL, verb TEXT NOT NULL, mark TEXT NOT NULL, peer TEXT, answer TEXT)")
        let done = String(decoding: try Wire.encoder().encode(Answer(req: "a", text: "Done.")), as: UTF8.self)
        try await d.run("INSERT INTO server_request VALUES('a',1,'backup','m',NULL,?)", [.text(done)]); try await d.run("INSERT INTO server_request VALUES('b',1,'backup','m',NULL,NULL)")
        try await l.prepare(); try await l.prepare(); try await l.prune()
        #expect(try await l.find("a")?.answer?.text == "Done."); #expect(try await l.find("b")?.answer?.outcome == .unconfirmed)
    }
}
