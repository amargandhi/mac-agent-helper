import Foundation
import Testing
import BackupKit
@testable import HelperServer
import HelperCore

/// Carrying saved chats home, as the helper sees it: who may switch it on, when it goes, and two helpers joined as over SSH. Made-up files in temporary homes.
@Suite struct CarryRouterTests {
    final class Fake: CarryService, @unchecked Sendable {
        private let l = NSLock(); private var _did: [String] = [], _s = CarryStatus(); var did: [String] { l.withLock { _did } }; var now: CarryStatus { get { l.withLock { _s } } set { l.withLock { _s = newValue } } }; private func note(_ s: String) { l.withLock { _did.append(s) } }
        func status() async -> CarryStatus { now }; func look() async -> CarryStatus { note("look"); return now }; func stop() async { note("stop") }; func deliver() async -> Bool { true }; func guests() async -> (macs: [String: CarryGuest], spool: CarryCount) { ([:], CarryCount()) }
        func take(_ args: [String: JSONValue], from mac: String, spool: Int64) async throws -> JSONValue { note("take \(mac) \(spool)"); return .object(["d": "x"]) }
        func send(to mac: String, limitMBps: Double?, slice: TimeInterval?, mayGo: @escaping @Sendable () async -> CarryWait?, progress: @escaping @Sendable (CarryProgress) -> Void, ask: @escaping Ask) async -> CarryStatus { note("send \(mac) \(limitMBps ?? 0)"); var s = now; s.wait = await mayGo(); if s.wait == nil { s.left = CarryCount(); s.placed.files += 1 }; now = s; return s }
    }
    final class Copies: CopyService, @unchecked Sendable {
        var here = false; func status() async -> CopiesStatus { var s = CopiesStatus(); s.place = CopyPlace(id: "nas", title: "NAS", kind: "network", path: "/x/nas/history/pro", connected: here, freeBytes: nil, keepFreeBytes: 0); s.lastStarted = Date(timeIntervalSinceNow: -100); return s }
        func accept(_ why: String) async throws -> CopyJob { CopyJob(id: "j", state: "accepted", why: why, startedAt: Date()) }; func run(_ why: String, progress: @escaping @Sendable (String) -> Void) async -> CopiesStatus { await status() }; func stop() async {}; func withdraw(_ why: String) async {}; func look() async -> Bool { here }; func check(_ p: StorageRoot) async throws {}
        func leave() async throws -> CopiesStatus { await status() }; func restore(_ v: String, to: URL) async throws -> URL { to }; func restore(_ v: String, to: URL, mac: String?) async throws -> URL { to }; func waits(for p: String) async -> Bool { false }; func lines(_ v: String, _ line: @escaping @Sendable (Data) -> Void) async throws {}
        func deleteExpired() async throws -> Int { 0 }; func expired() async throws -> CopyRemoval { CopyRemoval(count: 0, bytes: 0) }; func older(than d: Int) async throws -> CopyRemoval { CopyRemoval(count: 0, bytes: 0) }; func week(_ s: DateInterval) async throws -> HistoryWeek { HistoryWeek(from: s.start, to: s.end, chats: 0, waiting: 0, byProvider: [], gap: nil, changes: []) }
    }
    struct Desk {
        let w = World(), k = Fake(), c = Copies(), folder: URL, ctx: HelperContext, server: HelperServer; var hub: Hub { server.hub }; var router: Router { server.router }
        init(_ me: String = "pro", other: String = "mini", saving: Bool = true, level: AgentAccess = .manage) async throws {
            folder = URL(fileURLWithPath: "/tmp/ahc-" + UUID().uuidString.prefix(8)); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); let f = try ConfigStore(url: folder.appending(path: "config.json"))
            try await f.update { $0.startedNew = nil; $0.macID = me; $0.macTitle = me.capitalized; $0.peers = [PeerSpec(id: other, title: other.capitalized, hosts: [other])]; $0.roots = [StorageRoot(id: "nas", title: "NAS", kind: .network, driveID: nil, path: "/x/nas")] }
            ctx = HelperContext(config: f, db: try Database(path: folder.appending(path: "h.sqlite").path))
            server = try await HelperServer(ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: FakeHistory(w: w), proxy: FakeProxy(w: w), copies: c, carry: k), socket: folder.appending(path: "s").path, facts: folder.appending(path: "facts.json"), peers: FakePeers(info: Rig.agent))
            await hub.refreshHost(); #expect(await ask("setup-set", ["action": "set", "values": .object(["access.level": .string(level.rawValue)])], as: Rig.app).error == nil); if saving { try await save(true) }
        }
        func save(_ on: Bool) async throws { try await SetupStore(ctx.db).save(SetupChange(id: "c_" + UUID().uuidString, at: Date(), by: "Owner", person: true, run: nil, what: "test", fields: [.init("history.on", before: nil, after: .bool(on)), .init("history.place", before: nil, after: "nas")]), keep: ["history.on", "history.place"]) }
        func ask(_ verb: String, _ args: [String: JSONValue] = [:], as p: PeerInfo = Rig.agent, via: String? = nil, id: String = "r_" + UUID().uuidString.lowercased()) async -> Answer { await router.answer(Request(id: id, verb: verb, args: args, caller: Caller(agent: p.isApp ? "owner" : "claude", run: "s1", pid: 1, viaPeer: via)), peer: p) }
        func done() { server.stop(); try? FileManager.default.removeItem(at: folder) }
    }

    @Test func itIsOffAndSendsNothingUntilSomebodyChooses() async throws {
        let r = try await Desk(); defer { r.done() }; let v = try #require(await r.ask("carry").data); #expect(v["state"] == "off" && v["plan"]?["on"] == false && v["plan"]?["limitMBps"] == 5); #expect(v["choices"] == .array([.object(["id": "mini", "title": "Mini"])]))
        #expect(await r.router.carryIfDue(lastTry: nil, lastLook: nil) == (false, false)); #expect(r.k.did.isEmpty); #expect(await r.ask("carry-set", ["action": "send"]).error?.code == .notMet); #expect(r.k.did.isEmpty)
    }
    @Test func itCannotBeSwitchedOnBeforeSavingIs() async throws {
        let r = try await Desk(saving: false); defer { r.done() }; let a = await r.ask("carry-set", ["through": "mini", "on_carry": true]); #expect(a.error?.code == .notMet); #expect(a.error?.message == CarryWords.say("answer.need_saving")); #expect(await CarryPlan.read(r.ctx.db) == CarryPlan()); #expect(await r.ask("carry-set", ["on_carry": true]).error?.code == .notMet)
        // Saving switched off again later: nothing goes, and it says why.
        try await r.save(true); #expect(await r.ask("carry-set", ["through": "Mini"]).error == nil); try await r.save(false); #expect(await r.router.carryIfDue(lastTry: nil, lastLook: nil) == (false, false)); #expect(!r.k.did.contains { $0.hasPrefix("send") }); #expect(await r.ask("carry").data?["state"] == "not_saving")
    }
    @Test func onlyWhoMayChangesIt() async throws {
        let r = try await Desk(level: .tasks); defer { r.done() }; #expect(await r.ask("carry-set", ["through": "mini"]).error?.code == .ownerOnly); #expect(await r.ask("carry-set", ["action": "take", "mac": "mini"]).error?.code == .ownerOnly); #expect(await r.ask("carry-set", ["through": "mini"], as: Rig.app).error == nil); #expect(await r.ask("carry-set", ["action": "stop"]).error == nil); #expect(await r.ask("carry").error == nil)
    }
    @Test func aChoiceIsCheckedBeforeItIsKept() async throws {
        let r = try await Desk(); defer { r.done() }
        for a in [["through": "pro"], ["through": "nobody"], ["through": "mini", "limit_mbps": 0], ["through": "mini", "spool_gb": 5000], ["x": 1], ["action": "take", "mac": "pro"], ["action": "else"], ["action": "send", "through": "mini"]] as [[String: JSONValue]] { #expect(await r.ask("carry-set", a).error != nil, "\(a)") }
        #expect(await CarryPlan.read(r.ctx.db) == CarryPlan()); #expect(await r.ask("carry-set", ["through": "mini", "limit_mbps": .null, "spool_gb": 1]).error == nil); let p = await CarryPlan.read(r.ctx.db); #expect(p.on && p.through == "mini" && p.limitMBps == nil && p.spoolGB == 1)
        #expect(await r.ask("carry-set", ["limit_mbps": 2]).text == CarryWords.say("answer.saved")); #expect(await r.ask("carry-set", ["on_carry": false]).text == CarryWords.say("answer.off")); #expect(await CarryPlan.read(r.ctx.db).through == "mini")
    }
    @Test func itGoesByItselfAndWaitsWhereItShould() async throws {
        let r = try await Desk(); defer { r.done() }; r.k.now.left = CarryCount(files: 2, bytes: 2000); #expect(await r.ask("carry-set", ["through": "mini"]).error == nil); #expect(await r.ask("carry").data?["state"] == "left")
        r.w.way = Connection(.hotspot); await r.hub.refreshNetwork(); #expect(await r.router.carryIfDue(lastTry: nil, lastLook: nil).tried == false); let v = try #require(await r.ask("carry").data); #expect(v["state"] == "waiting" && v["waitingFor"]?["what"] == "hotspot"); #expect(v["text"]?.string == CarryWords.wait(.hotspot))
        // An agent needs a word about mobile data. The owner does not.
        let no = await r.ask("carry-set", ["action": "send"]); #expect(no.error?.code == .notMet && no.error?.message == CarryWords.say("answer.mobile")); #expect(!r.k.did.contains { $0.hasPrefix("send") })
        #expect(await r.ask("carry-set", ["action": "send"], as: Rig.app).error == nil); #expect(try await soon { r.k.did.contains("send mini 5.0") }); #expect(try await soon { await r.hub.running("backup") == false }); #expect(await r.ask("carry").data?["state"] == "done"); #expect(await r.router.carryIsAsked() == false)
        // Away from a phone it goes at the next round. With the drive here, or paused, it does not.
        r.k.now.left = CarryCount(files: 1, bytes: 1); r.w.way = Connection(.wifi); await r.hub.refreshNetwork(); r.c.here = true; #expect(await r.router.carryIfDue(lastTry: nil, lastLook: nil).tried == false); #expect(await r.ask("carry").data?["state"] == "home"); r.c.here = false
        try await r.ctx.db.set("history.paused", "1"); #expect(await r.router.carryIfDue(lastTry: nil, lastLook: nil).tried == false); #expect(await r.ask("carry").data?["waitingFor"]?["what"] == "paused"); try await r.ctx.db.set("history.paused", "0")
        #expect(await r.hub.begin("backup")); #expect(await r.router.carryIfDue(lastTry: nil, lastLook: nil).tried == false); await r.hub.note("backup", nil)       // never beside a save
        let n = r.k.did.count; #expect(await r.router.carryIfDue(lastTry: nil, lastLook: nil).tried); #expect(try await soon { r.k.did.dropFirst(n).contains("send mini 5.0") })
    }
    @Test func lowDataModeAndBatteryHoldItUnlessItWasAskedFor() async throws {
        let r = try await Desk(); defer { r.done() }; let low = Router(hub: r.hub, ctx: r.ctx, services: r.router.s, carryPath: { CarryPath(low: true) }), phone = Router(hub: r.hub, ctx: r.ctx, services: r.router.s, carryPath: { CarryPath(expensive: true) }), fine = Router(hub: r.hub, ctx: r.ctx, services: r.router.s, carryPath: { CarryPath() })
        r.w.way = Connection(.wifi); await r.hub.refreshNetwork(); #expect(await low.carryWait(asked: false) == .lowData); #expect(await phone.carryWait(asked: false) == .hotspot); #expect(await low.carryWait(asked: true) == nil); #expect(await fine.carryWait(asked: false) == nil)
    }
    @Test func onlyAMacItCarriesForMayHandAnythingIn() async throws {
        let r = try await Desk(); defer { r.done() }; let step: [String: JSONValue] = ["step": "hello", "d": "x"]
        for (p, via) in [(Rig.agent, nil), (Rig.app, nil), (Rig.agent, "mini"), (Rig.far, nil)] as [(PeerInfo, String?)] { #expect(await r.ask("carry-in", step, as: p, via: via).error?.code == .usage) }
        #expect(await r.ask("carry-in", step, as: Rig.far, via: "mini").data == .object(["why": "refused"])); #expect(await r.ask("carry-set", ["action": "take", "mac": "Mini"]).text == CarryWords.say("answer.take_on", "Mini")); #expect(await r.ask("carry-in", step, as: Rig.far, via: "mini").data == .object(["d": "x"])); #expect(r.k.did == ["take mini 2000000000"])
        #expect(await r.ask("carry-in", step, as: Rig.far, via: "stranger").data == .object(["why": "refused"])); #expect(await r.ask("carry-set", ["action": "take", "mac": "mini", "value": false]).error == nil); #expect(await r.ask("carry-in", step, as: Rig.far, via: "mini").data == .object(["why": "refused"]))
        // What is handed in is never kept in the list of requests.
        #expect(try await r.ctx.db.run("SELECT * FROM server_request").allSatisfy { !$0.values.compactMap(\.string).contains { $0.contains("carry-in") } })
    }
    /// One switch sets both ends, and the owner's yes is asked back on the Mac it was given on.
    @Test func choosingTheMacTellsIt() async throws {
        let a = try await Desk(), b = try await Desk("mini", other: "pro", level: .tasks); defer { a.done(); b.done() }
        a.w.link = { q in var q = q; q.caller.viaPeer = "pro"; if let id = q.args["request_id"]?.string { q.id = id }; return await b.router.answer(q, peer: Rig.far) }; b.w.link = { q in var q = q; q.caller.viaPeer = "mini"; return await a.router.answer(q, peer: Rig.far) }
        let x = await a.ask("carry-set", ["through": "mini"], as: Rig.app); #expect(x.error == nil); #expect(x.text == CarryWords.say("answer.on", "Mini")); #expect(await CarryPlan.read(b.ctx.db).takes == ["pro"]); let g = try #require(await b.ask("carry").data?["guests"]); #expect(g == .array([.object(["id": "pro", "title": "Pro", "on": true, "placed": .object(["files": 0, "bytes": 0]), "waiting": .object(["files": 0, "bytes": 0])])]))
        #expect(await a.ask("carry-set", ["on_carry": false], as: Rig.app).error == nil); #expect(await CarryPlan.read(b.ctx.db).takes.isEmpty)
        // An agent may do on the other Mac only what agents may do there. It is chosen all the same, and says what is missing.
        let y = await a.ask("carry-set", ["through": "mini", "on_carry": true]); #expect(y.error == nil); #expect(y.text.contains(CarryWords.wait(.refused, "Mini"))); #expect(await CarryPlan.read(b.ctx.db).takes.isEmpty)
    }
    @Test func theAnswerIsShortAndSaysWhatIsLeft() async throws {
        let r = try await Desk(); defer { r.done() }; _ = await r.ask("carry-set", ["through": "mini"]); r.k.now.left = CarryCount(files: 3, bytes: 5_000_000); r.k.now.placed = CarryCount(files: 12, bytes: 9_000_000); r.k.now.wait = .macAway
        let t = await r.ask("carry").text; #expect(t.hasPrefix(CarryWords.wait(.macAway, "Mini"))); #expect(t.contains("3 files") && t.contains("12 files") && t.contains("5 MB/s")); #expect(t.split(separator: "\n").count <= 6)
        for w in CarryWait.allCases { #expect(!CarryWords.wait(w, "Mini").contains("wait.")) }; for s in CarryState.allCases where s != .waiting { #expect(!CarryWords.say("state." + s.rawValue).hasPrefix("state.")) }
    }
}
