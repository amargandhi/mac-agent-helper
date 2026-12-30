import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// A folder test that hangs until it is let go, and copies nothing.
private final class Stalled: CopyService, @unchecked Sendable {
    private let l = NSLock(); private var h = true, n = 0
    var holds: Bool { get { l.withLock { h } } set { l.withLock { h = newValue } } }; var checks: Int { l.withLock { n } }
    func status() async -> CopiesStatus { CopiesStatus() }; func accept(_ why: String) async throws -> CopyJob { throw Failure(.failed, "no") }
    func run(_ why: String, progress: @escaping @Sendable (String) -> Void) async -> CopiesStatus { CopiesStatus() }; func stop() async {}; func look() async -> Bool { false }
    func check(_ p: StorageRoot) async throws { l.withLock { n += 1 }; while holds { try await Task.sleep(for: .milliseconds(5)) } }
    func leave() async throws -> CopiesStatus { CopiesStatus() }; func restore(_ v: String, to: URL) async throws -> URL { to }; func deleteExpired() async throws -> Int { 0 }
    func lines(_ v: String, _ line: @escaping @Sendable (Data) -> Void) async throws {}
    func week(_ s: DateInterval) async throws -> HistoryWeek { HistoryWeek(from: s.start, to: s.end, chats: 0, waiting: 0, byProvider: [], gap: nil, changes: []) }
}

/// From the late reviews: order, half-finished changes, requests, and what another Mac or another agent must not get.
@Suite struct SetupLateTests {
    private func undo(_ r: SetupRig, _ id: String? = nil, as p: PeerInfo = Rig.agent) async -> Answer { await r.ask("setup-set", id.map { ["action": "undo", "id": .string($0)] } ?? ["action": "undo"], as: p) }

    /// A clock that is put back does not change what came last.
    @Test func theOrderIsTheOrderThingsHappened() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let s = r.server.hub.setupStore; func at(_ t: Double) -> Date { Date(timeIntervalSince1970: t) }
        for (id, t, u) in [("s_a", 300.0, nil), ("s_b", 240, "s_a"), ("s_c", 180, "s_b")] as [(String, Double, String?)] {
            try await s.save(SetupChange(id: id, at: at(t), by: "claude", person: false, run: nil, what: "setup", fields: [.init("accounts.check_every_min", before: 15, after: 20)], undoes: u), keep: [])
            #expect(try await s.history(limit: 1).first?.id == id)
        }
        let h = try await s.history(); #expect(h.filter(\.undone).map(\.id) == ["s_b"]); #expect(await r.set(["prices.auto": false], ["if_revision": "s_a"]).error?.code == .notMet); #expect(await r.set(["prices.auto": false], ["if_revision": "s_c"]).error == nil)
        // Requests too, and one that waits is never cleared away.
        let old = SetupRequest(by: "claude", run: "s1", fields: [.init("notify.on", before: false, after: true)], each: false, at: Date())
        for _ in 0..<55 { try await s.save(SetupRequest(by: "claude", run: "s1", fields: old.fields, each: false, at: Date()), who: "w", now: at(9e9)) }
        try await s.save(old, who: "w", now: at(100)); let last = try await s.asked()?.ask; #expect(last?.id == old.id && last?.state == .waiting)
    }
    /// The settings file was written, and then the helper stopped before the change was saved.
    @Test func aHalfFinishedChangeIsPutBackAtTheNextStart() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let s = r.server.hub.setupStore, was = await r.config
        let fields: Set = ["notify.on", "macs.others", "awake.mode", "awake.display", "drives.names", "history.place", "history.every_h"]
        try await s.begin("t1", fields, was)
        try await r.ctx.config.update { c in c.notify.toggle(); c.peers = []; c.awakeMode = .on; var k = AwakeKept(); k.settings.display = true; k.settings.shortcuts = ["timer": "x"]; c.awake = k; c.driveLabels["d1"] = .init(label: "X", purpose: nil, keepFreeGB: nil, by: "claude"); c.roots.append(StorageRoot(id: "new", title: "New", kind: .local, driveID: nil, path: "/x")); c.usageMinutes = 42 }
        #expect(try await Set(s.recover(r.ctx.config)) == fields); var c = await r.config
        // An incomplete setup must not turn notifications back on after permission was withdrawn.
        #expect(was.notify && !c.notify)
        #expect(c.peers == was.peers && c.awakeMode == was.awakeMode && c.awake?.settings.display == false && c.driveLabels == was.driveLabels && c.roots == was.roots)
        #expect(c.usageMinutes == 42 && c.awake?.settings.shortcuts == ["timer": "x"])        // what somebody else wrote stays
        #expect(try await s.recover(r.ctx.config).isEmpty)
        // A change that was saved, and one that failed, leave nothing to put back.
        #expect(await r.set(["accounts.check_every_min": 20, "history.every_h": 12]).error == nil); r.b.all = ["awake"]; #expect(await r.set(["accounts.check_every_min": 30, "awake.mode": "on"]).error != nil)
        #expect(try await s.recover(r.ctx.config).isEmpty); c = await r.config; #expect(c.usageMinutes == 20); #expect(try await r.value("history.every_h") == 12)
    }
    /// The id of a folder that was taken off the list never comes to mean another folder.
    @Test func anUndoneFolderIsTheSameFolder() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let said: [String: JSONValue] = ["owner_said": "Keep history there"]
        func id() async throws -> String { try #require(try await r.value("history.place")?.string) }
        #expect(await r.set(["history.place": "/Volumes/A/Copies"], said).error == nil); let first = try await id(); #expect(await r.set(["history.place": "/Volumes/B/Other"], said).error == nil); let change = try await r.report().changes[0].id
        #expect(await r.ask("storage-root-remove", ["id": .string(first)], as: Rig.app).error == nil)
        let a = await r.ask("storage-root-add", ["title": "Copies", "kind": "external", "path": "/Volumes/C/Copies"], as: Rig.app); #expect(a.error == nil && a.data?["id"]?.string != first, "\(a.data?["id"]?.string ?? "")")
        #expect(await undo(r, change).error?.code == .notFound); #expect(await r.config.roots.first { $0.id == first } == nil)
        // The same folder gets its own id back, and then it can be undone.
        #expect(await r.ask("storage-root-add", ["title": "Copies", "kind": "external", "path": "/Volumes/A/Copies"], as: Rig.app).data?["id"]?.string == first); #expect(await undo(r, change).error == nil); #expect(try await id() == first)
        // A space at the end is another folder.
        #expect(await r.set(["history.place": "/Volumes/A/Copies "], said).error == nil); let last = try await id(); #expect(await r.config.roots.first { $0.id == last }?.path == "/Volumes/A/Copies ")
    }
    @Test func aFolderThatDoesNotReplyHoldsUpNothingElse() async throws {
        let w = World(), c = Stalled(), folder = URL(fileURLWithPath: "/tmp/ahl-" + UUID().uuidString.prefix(8)); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }
        let k = try ConfigStore(url: folder.appending(path: "config.json")); try await k.update { $0.macID = "pro"; $0.roots = [StorageRoot(id: "nas", title: "NAS", kind: .network, driveID: nil, path: "/x/nas"), StorageRoot(id: "ssd", title: "SSD", kind: .external, driveID: nil, path: "/x/ssd")] }
        let ctx = HelperContext(config: k, db: try Database(path: folder.appending(path: "h.sqlite").path))
        let server = try await HelperServer(ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: FakeHistory(w: w), proxy: FakeProxy(w: w), copies: c), socket: folder.appending(path: "s").path, facts: folder.appending(path: "facts.json"), peers: FakePeers(info: Rig.app)); defer { server.stop() }
        func set(_ v: [String: JSONValue]) async -> Answer { await server.router.answer(Request(id: "r_" + UUID().uuidString.prefix(6), verb: "setup-set", args: ["action": "set", "values": .object(v)], caller: Caller(agent: "owner", pid: 1)), peer: Rig.app) }
        await server.hub.desk.folderPatience(0.2)
        let a = await set(["history.place": "nas"]); #expect(a.error?.message.contains("did not reply in time. Nothing was changed.") == true && a.error?.fix?.contains("choose Allow") == true, "\(a.error?.message ?? a.text)")
        #expect(await set(["notify.on": true]).error == nil); #expect(await set(["history.every_h": 12]).error == nil)
        #expect(await set(["history.place": "nas"]).error?.message.contains("still being tested") == true); #expect(try await soon { c.checks == 1 })
        c.holds = false; #expect(try await soon { server.hub.desk.folders.since("nas") == nil }); #expect(c.checks == 1)
        #expect(try await server.hub.setupStore.choices()["history.place"] == nil); await server.hub.desk.folderPatience(30)        // it answers now, but a busy Mac may take a moment
        let b = await set(["history.place": "nas"]); #expect(b.error == nil, "\(b.text)")
    }
    @Test func undoneMeansNobodyHasChosen() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let s = r.server.hub.setupStore
        for _ in 0..<2 {
            #expect(await r.set(["history.on": false]).error == nil); #expect(try await s.choices()["history.on"] == false)
            #expect(await undo(r).error == nil); #expect(try await s.choices()["history.on"] == nil); #expect(try await s.marks()["history.on"] == nil)
        }
        #expect(try await r.report().fields.first { $0.id == "history.on" }?.by == .default)
    }
    /// The yes was for copies to the SSD. The folder was so already, and that is part of what was asked.
    @Test(arguments: [false, true]) func aYesCoversWhatWasSoAlready(_ each: Bool) async throws {
        let r = try await SetupRig(.tasks); defer { r.done() }
        try await r.ctx.config.update { $0.roots = [StorageRoot(id: "ssd", title: "SSD", kind: .external, driveID: nil, path: "/x/ssd"), StorageRoot(id: "nas", title: "NAS", kind: .network, driveID: nil, path: "/x/nas")] }
        #expect(await r.set(["history.place": "ssd", "history.on": false], as: Rig.app).error == nil)
        let q = await r.ask("setup-set", ["action": "ask", "values": .object(["history.on": true, "history.place": "ssd"]), "each": .bool(each)]); #expect(q.error == nil); let id = try #require(q.data?["id"]?.string); #expect(try await r.report().asked?.fields.map(\.field) == ["history.on"])
        #expect(await r.set(["history.place": "nas"], as: Rig.app).error == nil)
        #expect(await r.ask("setup-set", ["action": "approve", "id": .string(id)], as: Rig.app).error?.code == .notMet); #expect(try await r.value("history.on") == false); #expect(try await r.value("history.place") == "nas")
        let two = try #require(try await r.report().asked); #expect(two.id != id && Set(two.fields.map(\.field)) == ["history.on", "history.place"])
        #expect(await r.ask("setup-set", ["action": "approve", "id": .string(two.id)], as: Rig.app).error == nil); #expect(try await r.value("history.place") == "ssd"); #expect(try await r.value("history.on") == true)
    }
    /// What a yes does to the list of Macs is said in words: chats, addresses and names.
    @Test func theListOfMacsIsShownByItsDifferences() async throws {
        let r = try await SetupRig(.tasks); defer { r.done() }; func ask(_ v: JSONValue) async -> Answer { await r.ask("setup-set", ["action": "ask", "values": .object(["macs.others": v])]) }
        let a = await ask(.array([.object(["id": "mini", "title": "Mini", "hosts": .array(["mini"]), "shareChats": true])])); #expect(a.text.contains("\"Mini\" chats shared, now chats not shared"), "\(a.text)"); print(a.text)
        #expect(await r.ask("setup", ["status": true]).text.contains("chats shared, now chats not shared"))
        let b = await ask(.array([.object(["title": "Air", "hosts": .array(["air.local"])])])); #expect(b.text.contains("adds \"Air\" (air.local)") && b.text.contains("takes off \"Mini\""), "\(b.text)"); print(b.text)
        #expect(await ask(.array(["mini"])).text.contains("Nothing was different"))
        // Another Mac with the same name is found before the yes. The one that was shown is added.
        let q = await ask(.array(["mini", .object(["id": "studio", "title": "East", "hosts": .array(["east.local"])])])); let id = try #require(q.data?["id"]?.string)
        await r.server.hub.desk.found([PeerSpec(id: "studio", title: "Studio", hosts: ["west.local"])]); #expect(await r.ask("setup-set", ["action": "approve", "id": .string(id)], as: Rig.app).error == nil)
        #expect(await r.config.peers.map(\.hosts) == [["mini"], ["east.local"]]); #expect(await r.config.peers.allSatisfy { !$0.syncChats })
        // And one that was only named by a search is asked for as it was found then.
        #expect(await r.set(["macs.others": .array(["mini"])], as: Rig.app).error == nil); let w = await ask(.array(["mini", "studio"])); #expect(w.text.contains("west.local")); await r.server.hub.desk.found([PeerSpec(id: "studio", title: "Studio", hosts: ["north.local"])])
        #expect(await r.ask("setup-set", ["action": "approve", "id": .string(try #require(w.data?["id"]?.string))], as: Rig.app).error == nil); #expect(await r.config.peers.last?.hosts == ["west.local"])
    }
    @Test func stopHoldsWhileAYesIsCarriedOut() async throws {
        let r = try await SetupRig(.tasks); defer { r.done() }; let apps = try await r.value("vpn.apps")
        let q = await r.ask("setup-set", ["action": "ask", "values": .object(["awake.mode": "on", "vpn.apps": .array(["codex"])]), "each": true]); let id = try #require(q.data?["id"]?.string)
        r.b.held = ["awake"]; async let going = r.ask("setup-set", ["action": "approve", "id": .string(id)], as: Rig.app); try await Task.sleep(for: .milliseconds(200))
        #expect(await r.ask("setup-set", ["action": "stop"], as: Rig.app).error == nil); r.b.held = []; let a = await going
        #expect(a.outcome == .partial && a.text.contains("Not tried: vpn.apps"), "\(a.text)"); let c = await r.config, now = try await r.value("vpn.apps"); #expect(c.awakeMode == .on && now == apps); #expect(try await r.report().asked?.state == .stopped)
        #expect(await r.ask("setup-set", ["action": "retry"]).error?.code == .ownerOnly)
    }
    /// The app shows A's set-up, and B's has begun by the time of the click. Only what was shown is stopped or tried again.
    @Test func aLateClickDoesNotReachTheNextSetup() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; r.b.all = ["awake"]
        func fails(_ run: String) async throws -> SetupProgress { #expect(await r.ask("setup-set", ["action": "set", "values": .object(["awake.mode": "on"]), "each": true], run: run).error != nil); return try #require(try await r.report().progress) }
        func click(_ action: String, _ p: SetupProgress) async -> Answer { await r.ask("setup-set", ["action": .string(action), "agent": .string(p.agent), "run": .string(p.run ?? ""), "started_at": Wire.value(p.startedAt)], as: Rig.app) }
        let a = try await fails("A"), b = try await fails("B"); r.b.all = []; #expect(a.run == "A" && b.run == "B" && b.failed?.count == 1)
        for action in ["stop", "retry"] { let late = await click(action, a); #expect(late.error?.code == .notMet && late.text.contains("That set-up has already ended. Nothing was changed."), "\(late.text)") }
        #expect(try await r.report().progress?.stoppedAt == nil); #expect(await r.config.awakeMode != .on)
        // The same agent and run, started again since.
        var old = b; old.startedAt -= 60; #expect(await click("stop", old).error?.code == .notMet)
        #expect(await click("retry", b).error == nil); #expect(await r.config.awakeMode == .on)
        #expect(await click("stop", b).error == nil); #expect(try await r.report().progress?.stoppedAt != nil); #expect(await click("stop", b).error?.code == .notMet)
    }
    /// Choices that wait for a yes: the set-up on the screen is stopped, not the one that took its place.
    @Test func aLateStopDoesNotReachTheNextRequest() async throws {
        let r = try await SetupRig(.tasks); defer { r.done() }
        func ask(_ mode: JSONValue, _ run: String?) async throws -> SetupRequest { #expect(await r.ask("setup-set", ["action": "ask", "values": .object(["awake.mode": mode])], run: run).error == nil); return try #require(try await r.report().asked) }
        func stop(_ q: SetupRequest) async -> Answer { var a: [String: JSONValue] = ["action": "stop", "agent": .string(q.by), "id": .string(q.id)]; a["run"] = q.run.map(JSONValue.string); return await r.ask("setup-set", a, as: Rig.app) }
        func state() async throws -> SetupRequest.State? { try await r.report().asked?.state }
        for (one, two) in [("A", "B"), (nil, nil)] as [(String?, String?)] {
            let old = try await ask("on", one); #expect(await r.ask("setup-set", ["action": "decline", "id": .string(old.id)], as: Rig.app).error == nil); await r.server.hub.desk.close()
            let new = try await ask("on", two); #expect(old.id != new.id && new.run == two); await r.server.hub.desk.close()
            #expect(await stop(old).error?.code == .notMet); #expect(try await state() == .waiting); #expect(await stop(new).error == nil); #expect(try await state() == .stopped)
        }
        // The same run changed what it asks for: it is still the set-up on the screen.
        let first = try await ask("on", "C"); _ = try await ask("off", "C"); #expect(await stop(first).error == nil); #expect(try await state() == .stopped)
    }
    /// One agent's failures are its own, and one that a person fixed another way is not tried again.
    @Test func failuresStayWithWhoAskedForThem() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; r.b.all = ["awake", "search"]        // both fail
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["awake.mode": "on"]), "each": true], run: "A").error != nil)
        let list: JSONValue = .array(["mini", .object(["title": "Air", "hosts": .array(["air.local"])])]); #expect(await r.ask("setup-set", ["action": "set", "values": .object(["macs.others": list]), "each": true, "owner_said": "Add the Air"], run: "B").error != nil)
        #expect(try await r.report().progress?.failed?.map(\.field) == ["macs.others"])
        r.b.all = []; #expect(await r.ask("peer-add", ["title": "Studio", "hosts": .array(["studio.local"])], as: Rig.app).error == nil); #expect(try await r.report().progress?.failed == nil)
        #expect(await r.ask("setup-set", ["action": "retry"], run: "B").text.contains("Nothing is waiting")); let c = await r.config; #expect(c.peers.map(\.id) == ["mini", "studio"] && c.awakeMode != .on)
    }
    /// A person said yes, one part failed. The agent's own retry is asked about again, and says so.
    @Test func aRetryBelowTheLevelIsAskedAgain() async throws {
        let r = try await SetupRig(.tasks); defer { r.done() }; let on = try await r.auto(); r.b.all = ["awake"]
        let q = await r.ask("setup-set", ["action": "ask", "values": .object(["awake.mode": "on", "prices.auto": .bool(!on)]), "each": true]); #expect(await r.ask("setup-set", ["action": "approve", "id": .string(try #require(q.data?["id"]?.string))], as: Rig.app).outcome == .partial)
        r.b.all = []; let a = await r.ask("setup-set", ["action": "retry"]); #expect(a.error == nil && a.text.contains("Waiting for the owner"), "\(a.error?.message ?? a.text)"); #expect(await r.config.awakeMode != .on)
        #expect(await r.ask("setup-set", ["action": "approve", "id": .string(try #require(a.data?["id"]?.string))], as: Rig.app).error == nil); #expect(await r.config.awakeMode == .on)
    }
    /// A Keep awake choice made elsewhere during a change that fails is not put back.
    @Test func aFailurePutsBackOnlyWhatItWrote() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let s = r.ctx.config
        try await r.ctx.db.run("CREATE TRIGGER full BEFORE INSERT ON setup_history BEGIN SELECT RAISE(ABORT, 'full'); END"); r.b.held = ["awake"]
        async let going = r.set(["awake.mode": "on", "awake.display": true]); try await Task.sleep(for: .milliseconds(150))
        try await s.update { c in var k = c.awake ?? AwakeKept(); k.settings.shortcuts = ["timer": "x"]; c.awake = k }; r.b.held = []; #expect(await going.error != nil)
        let c = await s.value; #expect(c.awakeMode != .on && c.awake?.settings.display == false && c.awake?.settings.shortcuts == ["timer": "x"])
    }
    /// This Mac by its title is this Mac: the change is written down, with a way back.
    @Test func thisMacByItsTitle() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let n = try await r.report().changes.count
        #expect(await r.ask("rename-account", ["id": "a1", "name": "Work", "on": "Pro"]).error == nil); #expect(try await r.report().changes.count == n + 1); #expect(await undo(r).error == nil); #expect(await r.config.accountNames["a1"] == nil)
    }
    /// A site somebody added by hand belongs to nobody's list.
    @Test func aProviderChosenLaterKeepsASiteAddedByHand() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let hand = ["files.example", "openai.com"]; try await r.ctx.config.update { $0.proxy.domains = hand; $0.proxy.kind = "socks5"; $0.proxy.endpoint = "vpn.example:1080" }
        #expect(await r.set(["vpn.vendors": .array(["anthropic"])]).error == nil); var d = await r.config.proxy.domains; #expect(d.contains("openai.com") && d.contains("files.example") && VPNVendor.chosen(in: d) == [.anthropic])
        let a = await undo(r); #expect(a.error == nil, "\(a.error?.message ?? "")"); d = await r.config.proxy.domains; #expect(d == hand)
    }
    @Test(arguments: [["vpn.server": "proxy.example:1080"], ["vpn.kind": "socks5", "vpn.server": "proxy.example"], ["vpn.kind": "http", "vpn.server": "a b:80"], ["vpn.kind": "socks5", "vpn.server": "h:0"], ["vpn.file": "x.conf"], ["vpn.kind": "wireguard", "vpn.server": "h:1"]] as [[String: JSONValue]])
    func aConnectionThatWouldNotBeKeptIsRefusedAtOnce(_ v: [String: JSONValue]) async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let was = await r.config, auto = try await r.auto(), all = v.merging(["prices.auto": .bool(!auto)]) { a, _ in a }
        for extra in [[:], ["dry_run": true], ["each": true], ["each": true, "dry_run": true]] as [[String: JSONValue]] { #expect(await r.set(all, extra).error?.code == .usage, "\(extra)") }
        let now = await r.config, still = try await r.auto() == auto; #expect(now.proxy == was.proxy && still); #expect(await r.set(["vpn.kind": "socks5", "vpn.server": "proxy.example:1080"]).error == nil); #expect(await r.config.proxy.endpoint == "proxy.example:1080")
    }
    /// The other Mac did the work and its reply was lost. What is read later still says which Mac it is about.
    @Test func aReplyLookedUpLaterNamesTheOtherMac() async throws {
        let a = try await SetupRig(.manage), b = try await SetupRig(.manage); defer { a.done(); b.done() }; b.b.all = ["awake"]
        a.w.link = { q in let r = await b.server.router.answer(q, peer: Rig.far); return q.verb == "setup-set" ? Router.failed(q.id, Failure(.unconfirmed, "Mini did not reply.", retry: "look_up_first")) : r }
        let id = "r_lost", q = Request(id: id, verb: "setup-set", args: ["action": "set", "values": .object(["prices.auto": false, "awake.mode": "on"]), "each": true, "on": "mini"], caller: Caller(agent: "claude", run: "s1", pid: 1)), lost = await a.server.router.answer(q, peer: Rig.agent); #expect(lost.outcome == .unconfirmed)
        let l = await a.ask("show", ["topic": "request", "id": .string(id)]); #expect(l.outcome == .partial && l.next == ["MacAgentHelper setup retry --on mini"], "\(l.outcome) \(l.next) \(l.text)")
    }
    /// Notifications are the owner's. An agent reads them and can suggest a change, at any level.
    @Test(arguments: [("notify.on", true, false), ("notify.target", "local", "mini"), ("notify.sound", true, false)] as [(String, JSONValue, JSONValue)])
    func anAgentOnlySuggestsNotifications(_ id: String, _ to: JSONValue, _ was: JSONValue) async throws {
        for level in [AgentAccess.manage, .tasks] {
            let r = try await SetupRig(level); defer { r.done() }; try await r.ctx.config.update { $0.notify = false; $0.notifyTarget = "mini"; $0.notifySound = false }; #expect(try await r.value(id) == was)
            for more in [[:], ["each": true], ["dry_run": true], ["owner_said": "Turn it on"]] as [[String: JSONValue]] {
                let a = await r.set([id: to], more); #expect(a.error?.code == .ownerOnly && a.error?.message.contains("Settings, General") == true && a.error?.fix == "To suggest it: MacAgentHelper setup set \(id)=VALUE --ask", "\(a.error?.message ?? a.text)") }
            let raw = try #require(await r.ask("setup", ["field": .string(id)]).data), f = try #require(try Wire.decode([SetupField].self, from: raw).first); #expect(!f.mayChange && f.level == "person"); #expect(try await r.value(id) == was)
            let words = await r.ask("setup", ["field": .string(id)]).text; #expect(words.contains("Only the owner changes it, in Settings, General"), "\(words)")
            let q = await r.ask("setup-set", ["action": "ask", "values": .object([id: to])]); #expect(q.text.hasPrefix("Waiting for the owner"), "\(q.error?.message ?? q.text)"); #expect(try await r.value(id) == was)
            #expect(await r.ask("setup-set", ["action": "approve", "id": .string(try #require(q.data?["id"]?.string))], as: Rig.app).error == nil); #expect(try await r.value(id) == to)
            #expect(await undo(r, try await r.report().changes[0].id).error?.code == .ownerOnly); #expect(try await r.value(id) == to); #expect(await r.set([id: was], as: Rig.app).error == nil || id == "notify.target")
        }
    }
    @Test func theOlderNotifySettingIsTheOwnersToo() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let was = await r.config.notify
        for args in [["notify": .bool(!was)], ["notify": .bool(!was), "usageMinutes": 20]] as [[String: JSONValue]] { #expect(await r.ask("set", args).error?.message.contains("Settings, General") == true) }
        var c = await r.config; #expect(c.notify == was && c.usageMinutes != 20); #expect(await r.ask("set", ["notify": .bool(!was)], as: Rig.app).error == nil); c = await r.config; #expect(c.notify == !was)
    }
}
