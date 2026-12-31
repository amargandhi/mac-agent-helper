import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// The copier, without any copying: what it was told, and what it says it knows.
private final class FakeCopies: CopyService, @unchecked Sendable {
    private let l = NSLock(); private var _s = CopiesStatus(), _did: [String] = [], job: CopyJob?; var refuses = false, slow = 0.0, here = false
    var now: CopiesStatus { get { l.withLock { _s } } set { l.withLock { _s = newValue } } }
    var did: [String] { l.withLock { _did } }; func note(_ x: String) { l.withLock { _did.append(x) } }
    func status() async -> CopiesStatus { var s = now; s.job = l.withLock { job } ?? s.job; return s }
    func accept(_ why: String) async throws -> CopyJob { l.withLock { if job == nil { job = CopyJob(id: "j_1", state: "accepted", why: why, startedAt: Date()) }; return job! } }
    func run(_ why: String, progress: @escaping @Sendable (String) -> Void) async -> CopiesStatus { note("run " + why); try? await Task.sleep(for: .seconds(slow)); var s = now; s.lastStarted = Date(); s.lastChecked = Date(); s.failed = false; now = s; l.withLock { job = nil }; return s }
    func stop() async { note("stop") }; func withdraw(_ why: String) async { note("withdraw " + why); l.withLock { job = nil } }; func look() async -> Bool { note("look"); return here }
    func check(_ p: StorageRoot) async throws { note("check " + p.path); if refuses { throw Failure(.notMet, "Folder check failed. Choose another folder.") } }
    func leave() async throws -> CopiesStatus { note("leave"); return now }; func restore(_ v: String, to: URL) async throws -> URL { note("restore \(v)"); return to }
    func restore(_ v: String, to: URL, mac: String?) async throws -> URL { note("restore \(v)" + (mac.map { " " + $0 } ?? "")); return to }; var waiting = Set<String>(); func waits(for p: String) async -> Bool { waiting.contains(p) }
    func lines(_ v: String, _ line: @escaping @Sendable (Data) -> Void) async throws {}; func deleteExpired() async throws -> Int { note("delete"); return 2 }; func expired() async throws -> CopyRemoval { CopyRemoval(count: 2, bytes: 4_000_000) }; func older(than d: Int) async throws -> CopyRemoval { CopyRemoval(count: 5, bytes: 9_000_000) }
    func week(_ s: DateInterval) async throws -> HistoryWeek { HistoryWeek(from: s.start, to: s.end, chats: 42, waiting: 1, byProvider: [], gap: nil, changes: []) }
}
extension FakeCopies: KeptHistoryService {
    private func held(_ state: String) -> ClearedHistory { ClearedHistory(id: "c_1", place: "ssd", title: "SSD", at: Date(), until: Date().addingTimeInterval(30 * 86400), state: state, chats: 3, files: 4, bytes: 9_000_000) }
    func movePlan(to place: String) async throws -> KeptMovePlan { note("plan move \(place)"); var p = KeptMovePlan(from: "/x/ssd", to: "/x/nas", fromTitle: "SSD", toTitle: "NAS"); p.files = 4; p.bytes = 9_000_000; p.seconds = 70; p.free = 5_000_000_000; return p }
    func clearPlan(_ c: ClearChoice) async throws -> ClearPlan { note("plan clear"); var p = ClearPlan(place: c.place ?? "ssd", title: "SSD", choice: c); p.goes.chats = 3; p.goes.files = 4; p.goes.bytes = 9_000_000; p.last.chats = 2; p.last.files = 2; p.last.bytes = 2_000_000; p.named = [.init(title: "Fix the kite", tool: "claude", at: nil, bytes: 2_000_000)]; p.mark = "m1"; return p }
    func clear(_ c: ClearChoice, mark: String, now: Bool) async throws -> ClearedHistory { note("clear \(mark) \(now) \(c.days ?? 0)"); return held(now ? "deleted" : "held") }
    func cleared() async -> [ClearedHistory] { [held("held")] }
    func putBack(_ id: String) async throws -> ClearedHistory { note("back \(id)"); return held("restored") }
    func deleteNow(_ id: String) async throws -> ClearedHistory { note("gone \(id)"); return held("deleted") }
    func wantsMove(to place: String?) async throws { note("wants \(place ?? "nothing")") }
    func tidyCleared() async {}
}
private struct HistoryRig {
    let c = FakeCopies(), w = World(), folder: URL, ctx: HelperContext, server: HelperServer; var router: Router { server.router }
    init(_ level: AgentAccess = .manage) async throws {
        folder = URL(fileURLWithPath: "/tmp/ahh-" + UUID().uuidString.prefix(8)); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); let k = try ConfigStore(url: folder.appending(path: "config.json"))
        try await k.update { $0.macID = "pro"; $0.macTitle = "Pro"; $0.roots = [StorageRoot(id: "ssd", title: "SSD", kind: .external, driveID: nil, path: "/x/ssd"), StorageRoot(id: "nas", title: "NAS", kind: .network, driveID: nil, path: "/x/nas")] }
        ctx = HelperContext(config: k, db: try Database(path: folder.appending(path: "h.sqlite").path))
        server = try await HelperServer(ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: FakeHistory(w: w), proxy: FakeProxy(w: w), copies: c), socket: folder.appending(path: "s").path, facts: folder.appending(path: "facts.json"), peers: FakePeers(info: Rig.agent))
        await server.hub.refreshHost(); let a = await ask("setup-set", ["action": "set", "values": .object(["access.level": .string(level.rawValue)])], as: Rig.app); #expect(a.error == nil, "\(a.error?.message ?? "")")
    }
    func ask(_ verb: String, _ args: [String: JSONValue] = [:], as p: PeerInfo = Rig.agent) async -> Answer { await router.answer(Request(id: "r_" + UUID().uuidString.prefix(8), verb: verb, args: args, caller: Caller(agent: "claude", run: "s1", pid: 1)), peer: p) }
    func set(_ v: [String: JSONValue], as p: PeerInfo = Rig.agent, said: String? = "keep my chats") async -> Answer { await ask("history-set", ["action": "set", "values": .object(v)].merging(said.map { ["owner_said": .string($0)] } ?? [:]) { $1 }, as: p) }
    func report() async throws -> JSONValue { try #require(await ask("history").data) }
    func field(_ id: String) async throws -> JSONValue? { guard case .array(let a)? = try await report()["fields"] else { return nil }; return a.first { $0["id"]?.string == id }?["value"] }
    func waitFor(_ x: String) async -> Bool { for _ in 0..<400 { if c.did.contains(x) { return true }; try? await Task.sleep(for: .milliseconds(10)) }; return false }
    func done() { server.stop(); try? FileManager.default.removeItem(at: folder) }
}

@Suite struct AgentHistoryTests {
    @Test func startsOffAndCopiesNothing() async throws {
        let r = try await HistoryRig(); defer { r.done() }; let v = try await r.report(); #expect(v["state"] == "off" && v["on"] == false && v["message"] == "Chats aren’t being saved. Nothing is saved until you choose.")
        let b = await r.ask("backup"); #expect(b.error?.code == .notMet); _ = await r.router.copyIfDue(lastTry: nil, lastLook: nil); #expect(r.c.did.isEmpty && !r.w.acts.contains { $0.contains("backup") })
        #expect(await r.set(["enabled": true]).error == nil); #expect(try await r.report()["state"] == "no_place"); #expect(await r.ask("backup").error?.message.contains("Choose a folder") == true)
    }
    /// A Mac from before there was a choice. Its older backup copied whole chats by itself, so it never starts again: not by the clock, not when asked, not after an undo.
    @Test(arguments: [nil, true, false] as [Bool?]) func nothingIsCopiedBeforeSomebodyChooses(older: Bool?) async throws {
        let r = try await HistoryRig(); defer { r.done() }; try await r.ctx.config.update { if let older { $0.backupEnabled = older }; $0.libraryRootID = "ssd"; $0.backupHours = 1 }; await r.server.hub.refreshBackup()
        func still(_ why: String) async throws {
            let v = try await r.report(); #expect(v["state"] == "off" && v["message"] == "Chats aren’t being saved. Nothing is saved until you choose.", "\(why)"); #expect(await r.ask("backup").error?.code == .notMet, "\(why)"); #expect(await r.ask("backup", ["action": "pause"]).error?.code == .notMet)
            #expect(await r.router.copyIfDue(lastTry: nil, lastLook: nil) == (false, false)); try await Task.sleep(for: .milliseconds(50)); #expect(!r.w.acts.contains { $0.contains("backup") } && !r.c.did.contains { $0.hasPrefix("run") }, "\(why): \(r.c.did)")
        }
        try await still("at first"); #expect(await r.set(["enabled": true]).error == nil); #expect(await r.ask("history-set", ["action": "undo"]).error == nil); try await still("undone")
        #expect(await r.set(["enabled": false]).error == nil); try await still("off"); #expect(await r.ctx.config.value.libraryRootID == "ssd")
    }
    /// A Mac that was saving before the first list grew is asked once, and the answer is the owner's, whichever it is.
    @Test(arguments: [true, false]) func theLongerListIsOneQuestion(yes: Bool) async throws {
        let r = try await HistoryRig(); defer { r.done() }; try await r.ctx.db.set("history.first", "older"); #expect(try await r.report()["offer"] == nil, "not while it is off"); #expect(await r.set(["enabled": true, "to": "ssd"]).error == nil)
        let was = JSONValue.array(["chats", "subagents"]), v = try await r.report(), all = try #require(v["offer"]?["data"]); #expect(try await r.field("history.data") == was); #expect(try await r.field("history.away") == "wait")
        let t = await r.ask("history").text; #expect(t.contains("Claude also deletes plans and file history. Save them too?") && t.contains("--owner-said"), "\(t)")
        if yes { let from = try #require(t.range(of: "MacAgentHelper history set '")), to = try #require(t.range(of: "' --owner-said")); guard case .object(let o) = try Wire.decoder().decode(JSONValue.self, from: Data(t[from.upperBound..<to.lowerBound].utf8)) else { Issue.record("not an object"); return }; #expect(await r.set(o).error == nil) }
        else { #expect(await r.ask("setup-set", ["action": "set", "values": .object(["history.data": was])], as: Rig.app).error == nil) }
        #expect(try await r.report()["offer"] == nil); #expect(try await r.field("history.data") == (yes ? all : was)); #expect(try await r.field("history.away") == "wait")
    }
    /// A look at a change saves nothing, one group at a time or all at once.
    @Test func aPreviewDoesNotSwitchBackupsOn() async throws {
        let r = try await HistoryRig(); defer { r.done() }; let was = Wire.value(try await r.router.hub.setupStore.choices())
        for each in [true, false] { #expect(await r.ask("setup-set", ["action": "set", "values": .object(["history.on": true, "history.place": "ssd"]), "dry_run": true, "each": .bool(each)], as: Rig.app).error?.message == nil) }
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["history.on": true]), "dry_run": "maybe", "each": true], as: Rig.app).error?.code == .usage); #expect(Wire.value(try await r.router.hub.setupStore.choices()) == was); #expect(await r.router.copyIfDue(lastTry: nil, lastLook: nil).tried == false); #expect(!r.c.did.contains { $0.hasPrefix("run") })
    }
    /// The new folder is used from now on. Whether a copy may start is another question.
    @Test func leavingKeepsToTheRules() async throws {
        let r = try await HistoryRig(); defer { r.done() }; #expect(await r.set(["enabled": true, "to": "ssd"]).error == nil); #expect(await r.ask("history-set", ["action": "leave"]).error?.code == .usage)
        r.c.now.move = CopyMove(id: "m_1", from: "nas", to: "ssd", done: 0, of: 1, message: ""); #expect(await r.ask("history-set", ["action": "leave", "id": "m_2"]).error?.code == .usage); #expect(!r.c.did.contains("leave")); #expect(await r.ask("backup", ["action": "pause"]).error == nil)
        #expect(await r.ask("history-set", ["action": "leave", "id": "m_1"]).error == nil); #expect(r.c.did.contains("leave")); try await Task.sleep(for: .milliseconds(80)); #expect(!r.c.did.contains { $0.hasPrefix("run") }, "paused")
    }
    /// The backup pause holds a change of folder too. The move says so, and says it no more once saving resumes.
    @Test func aPausedMoveSaysItIsPaused() async throws {
        let r = try await HistoryRig(); defer { r.done() }; #expect(await r.set(["enabled": true, "to": "ssd"]).error == nil)
        r.c.now.move = CopyMove(id: "m_1", from: "nas", to: "ssd", done: 3, of: 20, message: "")
        #expect(await r.ask("history").data?["move"]?["paused"] == nil)
        #expect(await r.ask("backup", ["action": "pause"]).error == nil)
        let held = await r.ask("history").data; #expect(held?["state"] == "paused" && held?["move"]?["paused"] == true && held?["move"]?["id"] == "m_1", "\(String(describing: held))")
        #expect(await r.ask("backup", ["action": "resume"]).error == nil)
        #expect(await r.ask("history").data?["move"]?["paused"] == nil)
    }
    /// A wrong ID used to be answered with "No folder for saved chats is set", although there is one.
    @Test func aWrongChatIDIsNotBlamedOnTheFolder() {
        let none = Failure(.notFound, "No saved chat has that ID."), folder = Failure(.notMet, "No folder")
        func why(_ id: String, _ has: Bool) -> ErrorCode? { (Router.notRestored(id, none, older: folder, has: has) as? Failure)?.code }
        #expect(why("nope", false) == .notFound && why("nope", true) == .notMet && why("v_1", true) == .notFound)
    }
    /// What another Mac saved is its own. Only a person can name it, for a Mac that is gone.
    @Test func anotherMacsCopiesNeedAPerson() async throws {
        let r = try await HistoryRig(); defer { r.done() }; #expect(await r.ask("restore", ["id": "v_1", "folder": "/tmp/new", "mac": "mini"]).error?.code == .ownerOnly); #expect(!r.c.did.contains { $0.hasPrefix("restore") })
        #expect(await r.ask("restore", ["id": "v_1", "folder": "/tmp/new", "mac": "mini"], as: Rig.app).error == nil); #expect(r.c.did.last == "restore v_1 mini")
        r.c.waiting = ["nas"]; #expect(await r.ask("storage-root-remove", ["id": "nas"], as: Rig.app).error?.message.contains("still wait") == true)
    }
    /// What is not a list, or not a name, changes nothing: it must not come out as "keep nothing" or "any network".
    @Test func wrongKindsAndNetworksChangeNothing() async throws {
        let r = try await HistoryRig(); defer { r.done() }; #expect(await r.set(["keep": .object(["codex": .array(["chats"])]), "wifi": "Studio "]).error == nil); #expect(try await r.field("history.wifi") == "Studio ")
        let was = Wire.value(try await r.router.hub.setupStore.choices())
        for bad in [false, 7, "", "chats,", .object(["chats": true])] as [JSONValue] { #expect(await r.set(["keep": .object(["codex": bad]), "hours": 3]).error?.code == .usage, "\(bad)") }
        for bad in ["", "  ", 5, false, "a\nb", .string(String(repeating: "é", count: 17))] as [JSONValue] { #expect(await r.set(["wifi": bad]).error?.code == .usage, "\(bad)"); #expect(await r.ask("setup-set", ["action": "set", "values": .object(["history.wifi": bad])]).error?.code == .usage) }
        #expect(Wire.value(try await r.router.hub.setupStore.choices()) == was)
        #expect(await r.set(["wifi": "none"]).error == nil); #expect(try await r.router.historyPlan().wifi == "none"); #expect(await r.set(["wifi": .null]).error == nil); #expect(try await r.router.historyPlan().wifi == nil)
        for (v, want) in [(.array([]), "none"), ("none", "none"), (.null, "same"), ("chats, subagents", .array(["chats", "subagents"]))] as [(JSONValue, JSONValue)] { #expect(await r.set(["keep": .object(["codex": v])]).error == nil, "\(v)"); let f = try await r.field("history.data_codex"); #expect(f == want || want == "none" && f == .array([]), "\(v)") }
    }
    /// Everything the owner asked for, by an agent, for one provider or for all, and back again.
    @Test func anAgentCanChooseAllOfItAndUndoIt() async throws {
        let r = try await HistoryRig(); defer { r.done() }
        let a = await r.set(["enabled": true, "to": "ssd", "keep": .object(["all": .array(["chats", "children", "skills"]), "codex": .array([]), "claude": .null]), "hours": 3, "from": "02:00", "afterEnd": true, "mains": true, "wifi": "Studio", "maxGB": 50, "away": "stage"]); #expect(a.error == nil, "\(a.error?.message ?? "")")
        let p = try await r.router.historyPlan(); #expect(p.on && p.place == "ssd" && p.hours == 3 && p.from == 120 && p.afterChat && p.power && !p.quiet && p.wifi == "Studio" && p.maxBytes == 50_000_000_000 && p.stages && p.days == nil)
        #expect(p.keep[.claude] == [.chats, .subagents, .skills] && p.keep[.codex] == [] && p.keep[.antigravity] == [.chats, .subagents, .skills]); #expect(r.c.did.contains("check /x/ssd")); #expect(await r.ctx.config.value.libraryRootID == nil)
        #expect(await r.set(["mains": false]).error == nil); #expect(try await r.router.historyPlan().power == false)
        #expect(await r.ask("history-set", ["action": "undo"]).error == nil); #expect(try await r.router.historyPlan().power); #expect(await r.ask("history-set", ["action": "undo"]).error == nil)
        let q = try await r.router.historyPlan(); #expect(!q.on && !q.chosen && q.place == nil && q == HistoryPlan(), "back to before anybody chose")
    }
    @Test func whatIsRefused() async throws {
        let r = try await HistoryRig(); defer { r.done() }
        #expect(await r.set(["days": 30]).error?.code == .ownerOnly); #expect(await r.set(["to": "ssd"], said: nil).error?.code == .ownerOnly); #expect(await r.ask("history-set", ["action": "delete-expired"]).error?.code == .ownerOnly); #expect(!r.c.did.contains("delete"))
        for bad: [String: JSONValue] in [["hours": 900], ["from": "25:00"], ["keep": .object(["all": .array(["logins"])])], ["keep": .object(["gemini": .array(["chats"])])], ["nothing": 1], ["to": "zz"], ["enabled": "maybe"]] { #expect(await r.set(bad).error != nil, "\(bad)") }
        r.c.refuses = true; let x = await r.set(["enabled": true, "to": "nas"]); #expect(x.error?.message == "Folder check failed. Choose another folder. Nothing was changed."); #expect(try await r.router.historyPlan() == HistoryPlan(), "all or nothing")
        // Said first, and only the number that was said is deleted.
        let ask = await r.ask("history-set", ["action": "delete-expired"], as: Rig.app); #expect(ask.outcome == .notDone && ask.text.contains("2 older versions") && !r.c.did.contains("delete")); #expect(await r.ask("history-set", ["action": "delete-expired", "count": 3], as: Rig.app).outcome == .notDone); #expect(!r.c.did.contains("delete"))
        #expect(await r.ask("history-set", ["action": "delete-expired", "count": 2], as: Rig.app).text.contains("Deleted 2 older versions")); #expect(r.c.did.contains("delete"))
        for dry in [true, false] { let a = await r.ask("history-set", ["action": "set", "values": .object(["days": 30]), "dry_run": .bool(dry)], as: Rig.app); #expect(a.error == nil && a.text.contains("5 older versions") && a.text.contains("Nothing is deleted now") && a.text.contains("newest version of each chat always stays"), "\(a.text)") }; #expect(await r.set(["days": .null]).error == nil); #expect(try await r.router.historyPlan().days == nil)
        let low = try await HistoryRig(.tasks); defer { low.done() }; #expect(await low.set(["hours": 3]).error?.code == .ownerOnly); #expect(await low.ask("restore", ["id": "v_1", "folder": "/tmp/new"]).error == nil); #expect(await low.ask("backup", ["action": "pause"]).error?.code == .ownerOnly)
        let read = try await HistoryRig(.read); defer { read.done() }; #expect(await read.ask("history").error == nil); #expect(await read.ask("chat-ended", ["tool": "claude"]).error == nil); #expect(await read.ask("restore", ["id": "v_1", "folder": "/tmp/new"]).error?.code == .ownerOnly); #expect(read.c.did.isEmpty)
    }
    @Test func aPlaceInUseStaysOnTheList() async throws {
        let r = try await HistoryRig(); defer { r.done() }; _ = await r.set(["enabled": true, "to": "ssd"]); #expect(await r.ask("storage-root-remove", ["id": "ssd"], as: Rig.app).error?.code == .notMet)
    }
    @Test func oneJobIDPauseAndResume() async throws {
        let r = try await HistoryRig(); defer { r.done() }; _ = await r.set(["enabled": true, "to": "ssd"]); r.c.slow = 0.6
        let a = await r.ask("backup"); #expect(await r.waitFor("run asked")); let b = await r.ask("backup"); #expect(a.data?["jobID"] == "j_1" && b.data?["jobID"] == "j_1" && b.text.contains("already being saved")); #expect(r.c.did.filter { $0.hasPrefix("run") }.count == 1)
        #expect(await r.ask("backup", ["action": "pause"]).error == nil); #expect(r.c.did.last == "stop"); #expect(try await r.report()["state"] == "paused"); #expect(try await r.field("history.on") == true, "paused is not switched off"); #expect(await r.ask("backup").error?.message.contains("paused") == true)
        for _ in 0..<200 { if await !r.server.hub.running("backup") { break }; try await Task.sleep(for: .milliseconds(20)) }; #expect(await r.router.copyIfDue(lastTry: nil, lastLook: Date()).tried == false)
        #expect(await r.ask("backup", ["action": "resume"]).error == nil); #expect(await r.waitFor("run schedule")); #expect(try await r.report()["paused"] == false)
    }
    /// Accepted, and then paused, or off the chosen network or power: it does not start, whoever asked.
    @Test func whatIsInTheWayIsLookedAtWhenItStarts() async throws {
        let r = try await HistoryRig(); defer { r.done() }; _ = await r.set(["enabled": true, "to": "ssd"])
        for why in ["asked", "schedule", "drive", "retry", "chat"] { _ = try await r.c.accept(why); try await r.ctx.db.set("history.paused", "1"); await r.router.runCopies(why); #expect(r.c.did.last == "withdraw Saving is paused.", "\(why) \(r.c.did)"); try await r.ctx.db.set("history.paused", "0") }
        #expect(await r.set(["wifi": "Nowhere-dummy"]).error == nil); _ = try await r.c.accept("asked"); await r.router.runCopies("asked"); #expect(r.c.did.last?.hasPrefix("withdraw W") == true, "\(r.c.did)"); #expect(!r.c.did.contains { $0.hasPrefix("run") }); #expect(await !r.server.hub.running("backup"))
        #expect(await r.set(["wifi": .null]).error == nil); await r.router.runCopies("asked"); #expect(r.c.did.last == "run asked")
    }
    /// Using the new folder now is not a request to copy, when copies are only made on request.
    @Test func leavingInManualModeCopiesNothingNew() async throws {
        let r = try await HistoryRig(); defer { r.done() }; _ = await r.set(["enabled": true, "to": "ssd", "hours": 0]); var s = CopiesStatus(); s.move = CopyMove(id: "c_1", from: "nas", to: "ssd", done: 0, of: 2, message: ""); r.c.now = s
        let a = await r.ask("history-set", ["action": "leave", "id": "c_1"]); #expect(a.error == nil && a.text.contains("until you ask"), "\(a.error?.message ?? a.text)"); #expect(await r.waitFor("run retry")); #expect(!r.c.did.contains("run asked"))
    }
    /// Many ask in the same moment: one starts it, all get its ID.
    @Test func manyAskAtOnceAndOneStarts() async throws {
        func together(_ r: HistoryRig) async -> [Answer] { await withTaskGroup(of: Answer.self) { g in for _ in 0..<12 { g.addTask { await r.ask("backup") } }; var a: [Answer] = []; for await x in g { a.append(x) }; return a } }
        let r = try await HistoryRig(); defer { r.done() }; _ = await r.set(["enabled": true, "to": "ssd"]); r.c.slow = 1
        let a = await together(r); #expect(a.filter { $0.text.contains("Saving started") }.count == 1 && a.filter { $0.text.contains("already being saved") }.count == 11, "\(a.map(\.text))"); #expect(a.allSatisfy { $0.data?["jobID"] == "j_1" }); #expect(await r.waitFor("run asked")); #expect(r.c.did.filter { $0.hasPrefix("run") }.count == 1)
    }
    /// Turning it off stops what is going and keeps every copy.
    @Test func offStopsTheCopying() async throws {
        let r = try await HistoryRig(); defer { r.done() }; _ = await r.set(["enabled": true, "to": "ssd"]); #expect(await r.set(["enabled": false]).error == nil); #expect(r.c.did.contains("stop") && !r.c.did.contains("delete")); var s = CopiesStatus(); s.counts.versions = 3; r.c.now = s; #expect(try await r.report()["message"] == "Chats aren’t being saved now. What is saved stays.")
    }
    /// The Mac slept through several times: one copy. A chat that ended: one copy, however many ended.
    @Test func dueOnceHoweverLongItSlept() async throws {
        let r = try await HistoryRig(); defer { r.done() }; _ = await r.set(["enabled": true, "to": "ssd", "hours": 1, "afterEnd": true]); var s = CopiesStatus(); s.lastStarted = Date().addingTimeInterval(-9 * 3600); r.c.now = s
        #expect(await r.router.copyIfDue(lastTry: nil, lastLook: Date()).tried); #expect(await r.waitFor("run schedule")); for _ in 0..<200 { if await !r.server.hub.running("backup") { break }; try await Task.sleep(for: .milliseconds(10)) }
        #expect(await r.router.copyIfDue(lastTry: nil, lastLook: Date()).tried == false)
        _ = await r.ask("chat-ended", ["tool": "claude"]); _ = await r.ask("chat-ended", ["tool": "codex"]); #expect(await r.router.copyIfDue(lastTry: nil, lastLook: Date()).tried == false, "not before the chat has settled")
        try await r.ctx.db.set("history.ended.claude", "\(Date().timeIntervalSince1970 - 20)"); s = r.c.now; s.lastStarted = Date().addingTimeInterval(-40); if HistoryPlan(["history.on": true, "history.every_h": 1]).slot(before: Date())! < s.lastStarted! { r.c.now = s; #expect(await r.router.copyIfDue(lastTry: nil, lastLook: Date()).tried == false, "the other one ended just now") }
    }
    /// The helper was ended in the middle of a save, and starts again. The rest is not left until the next time that is due, or until somebody asks once more.
    @Test func aSaveThatWasCutOffGoesOnByItself() async throws {
        let r = try await HistoryRig(); defer { r.done() }; _ = await r.set(["enabled": true, "to": "ssd", "hours": 0]); var s = CopiesStatus(); s.lastStarted = Date().addingTimeInterval(-1900); s.job = CopyJob(id: "j_9", state: "checked", why: "asked", startedAt: s.lastStarted!); r.c.now = s
        #expect(await r.router.copyIfDue(lastTry: nil, lastLook: Date()).tried == false); s.job!.state = "interrupted"; r.c.now = s; #expect(await r.router.copyIfDue(lastTry: nil, lastLook: Date()).tried); #expect(await r.waitFor("run retry"))
        // Never finished, but not empty: it does not say that nothing is saved.
        for (n, state, text) in [(128, "incomplete", "Some chats weren’t saved. It carries on next time."), (0, "waiting", "Nothing saved yet.")] {
            s.lastChecked = nil; s.job = nil; s.counts.items = n; s.counts.versions = n; r.c.now = s; let a = await r.ask("history"); #expect(a.data?["state"]?.string == state && a.data?["message"]?.string == text, "\(a.text)")
        }
    }
    /// A name that cannot be read is not the right network, for the schedule and for a person's own request alike.
    @Test func waitsForItsNetworkAndPower() {
        var p = HistoryPlan(["history.on": true, "history.place": "ssd", "history.wifi": "Studio", "history.when": .array(["power"])]); p.chosen = true
        #expect(p.waits(HistoryMoment(onPower: nil, wifi: .name("Studio")))?.what == "power_unknown"); #expect(p.waits(HistoryMoment(onPower: false, wifi: .name("Studio")))?.what == "power"); #expect(p.waits(HistoryMoment(onPower: true, wifi: .unknown))?.text == "Wi-Fi name unavailable. Check Location Services.")
        #expect(p.waits(HistoryMoment(onPower: true, wifi: .none))?.text == "Waiting for “Studio”."); #expect(p.waits(HistoryMoment(onPower: true, wifi: .name("Studio"))) == nil)
    }
    @Test func theWeekCarriesTheCopies() async throws {
        let r = try await HistoryRig(); defer { r.done() }; #expect(await r.ask("week").data?["history"] == nil); _ = await r.set(["enabled": true, "to": "ssd", "hours": 1])
        let a = await r.ask("week"); #expect(a.data?["history"]?["chats"] == 42 && a.text.contains("42 chats checked, 1 waiting")); guard case .array(let c)? = a.data?["history"]?["changes"] else { Issue.record("no changes"); return }; #expect(c.first?["text"]?.string?.contains("save every to 1") == true, "\(c)")
    }
    /// An agent may ask what would happen. The rest is a person's own, also with the owner's words passed on.
    @Test func clearingIsAPersonsOwn() async throws {
        let r = try await HistoryRig(); defer { r.done() }; let c: JSONValue = .object(["days": 90]); let p = await r.ask("history", ["what": "clear", "choice": c]); #expect(p.error == nil && p.data?["mark"] == "m1", "\(p.error?.message ?? "")"); #expect(p.text.contains("Fix the kite")); #expect(p.next.first?.contains("--older-than 90") == true && p.next.first?.contains("--mark m1 --owner") == true)
        #expect(await r.ask("history", ["what": "cleared"]).text.contains("c_1"))
        for a: [String: JSONValue] in [["action": "clear", "choice": c, "mark": "m1"], ["action": "put-back", "id": "c_1"], ["action": "delete-now", "id": "c_1"], ["action": "clear-records", "group": "tokens", "mark": "x"]] {
            #expect(await r.ask("history-set", a).error?.code == .ownerOnly); #expect(await r.ask("history-set", a.merging(["owner_said": "delete my old chats"]) { $1 }).error != nil)
        }
        #expect(r.c.did.allSatisfy { !$0.hasPrefix("clear") && !$0.hasPrefix("back") && !$0.hasPrefix("gone") })
        #expect(await r.ask("history-set", ["action": "clear", "choice": c], as: Rig.app).error?.code == .usage); let k = await r.ask("history-set", ["action": "clear", "choice": c, "mark": "m1"], as: Rig.app); #expect(k.error == nil && r.c.did.contains("clear m1 false 90"), "\(k.error?.message ?? "")"); #expect(k.next.first?.contains("put-back c_1") == true)
        #expect(await r.ask("history-set", ["action": "put-back", "id": "c_1"], as: Rig.app).error == nil); #expect(await r.ask("history-set", ["action": "delete-now", "id": "c_1"], as: Rig.app).error == nil); #expect(r.c.did.contains("back c_1") && r.c.did.contains("gone c_1"))
        #expect(await r.ask("history", ["what": "clear", "choice": .object(["days": -4])]).error?.code == .usage)
        // One chat by its ID. What could be read as more than was named is refused.
        let one = await r.ask("history", ["what": "clear", "choice": .object(["chats": .array(["s'1"])])]); #expect(one.error == nil && one.next.first?.contains("--chat 's'\\''1' --mark m1 --owner") == true, "\(one.next)")
        for bad: JSONValue in [.object(["chats": .array([])]), .object(["chats": .array([""])]), .object(["chat": "s1"]), .object(["chats": .array(["s1"]), "everything": true])] { #expect(await r.ask("history", ["what": "clear", "choice": bad]).error?.code == .usage, "\(bad)"); #expect(await r.ask("history-set", ["action": "clear", "choice": bad, "mark": "m1"], as: Rig.app).error?.code == .usage) }
    }
    /// Moving takes nothing away. With the owner's words an agent may start it, and only while saving is on.
    @Test func movingBringsWhatIsThere() async throws {
        let r = try await HistoryRig(); defer { r.done() }; let p = await r.ask("history", ["what": "move", "to": "NAS"]); #expect(p.error == nil && r.c.did.contains("plan move nas"), "\(p.error?.message ?? "")"); #expect(p.text.contains("NAS") && p.text.contains("2 min")); #expect(await r.ask("history", ["what": "move", "to": "nowhere"]).error?.code == .notFound)
        #expect(await r.ask("history-set", ["action": "move", "to": "nas", "owner_said": "move it"]).error?.code == .notMet); _ = await r.set(["enabled": true, "to": "ssd"]); #expect(await r.ask("history-set", ["action": "move", "to": "nas"]).error?.code == .ownerOnly)
        let a = await r.ask("history-set", ["action": "move", "to": "nas", "owner_said": "move it"]); #expect(a.error == nil, "\(a.error?.message ?? "")"); #expect(try await r.router.historyPlan().place == "nas"); #expect(r.c.did.contains("wants nas"))
    }
    /// Chats kept here, and the back-up's drive comes back: it goes on by itself.
    @Test func theBackupGoesOnWhenItsDriveIsBack() async throws {
        let r = try await HistoryRig(); defer { r.done() }; _ = await r.set(["here": true, "enabled": true, "to": "ssd"]); var s = CopiesStatus(); s.lastStarted = Date(); var b = BackupState(); b.behind = 2; b.waitingFor = HistoryWait("drive", "Waiting"); s.backup = b; r.c.now = s
        #expect(await r.router.copyIfDue(lastTry: nil, lastLook: Date()).tried == false); r.c.here = true; #expect(await r.router.copyIfDue(lastTry: nil, lastLook: Date()).tried); #expect(await r.waitFor("run drive"))
    }
}
