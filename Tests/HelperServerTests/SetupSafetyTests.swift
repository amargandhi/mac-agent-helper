import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// What a set-up change must never do by accident: the project’s own notes.
@Suite struct SetupSafetyTests {
    /// An agent is told a level the owner can choose. "Existing permissions" is only where an upgrade starts.
    @Test(arguments: ["read", "tasks"]) func aRefusalNamesALevelTheOwnerCanChoose(_ level: String) async throws {
        let r = try await Rig(); defer { r.done() }; #expect(await r.ask("setup-set", ["action": "set", "values": .object(["access.level": .string(level)])], as: Rig.app).error == nil)
        for (verb, args) in [("label", ["drive": "d1", "label": "Work"]), ("vpn", ["action": "off"]), ("sync", ["force": true])] as [(String, Args)] {
            let a = await r.ask(verb, args); #expect(a.error?.code == .ownerOnly && a.error?.message.hasPrefix("Manage access required.") == true, "\(verb): \(a.text)")
        }
    }
    @Test func aFirstConnectionIsSavedInOneGoWhileTheVPNIsOff() async throws {
        for (k, v) in [("vpn.server", "proxy.example:1080"), ("vpn.file", "x.conf")] as [(String, JSONValue)] {
            let r = try await SetupRig(.manage); defer { r.done() }; let a = await r.set(["vpn.kind": k == "vpn.file" ? "wireguard" : "socks5", k: v]); #expect(a.error == nil, "\(a.text)")
            let p = await r.config.proxy; #expect(!p.enabled && (p.endpoint ?? p.secretFile) == v.string)
        }
    }
    private func history(_ r: SetupRig) async throws -> [SetupChange] { try await r.server.hub.setupStore.history(limit: 100) }
    private func mac(_ title: String, _ hosts: [JSONValue], id: String? = nil) -> JSONValue { .object(["title": .string(title), "hosts": .array(hosts)].merging(id.map { ["id": .string($0)] } ?? [:]) { $1 }) }

    @Test func aPreviewOfEachGroupSavesNothing() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let n = try await history(r).count
        let a = await r.set(["prices.auto": false, "menubar.size": "compact"], ["each": true, "dry_run": true]); #expect(a.error == nil && a.text.contains("Nothing was changed"), "\(a.text)")
        #expect(try await r.auto()); #expect(try await history(r).count == n); #expect(try await r.report().progress == nil)
    }
    @Test(arguments: [.object(["title": "Air", "hosts": .array(["air.local"])]), false, 7, "", ",", .array([.object(["title": "Air", "hosts": .array(["air.local", 7])])]), .array([.object(["title": "Air", "hosts": .array(["air.local"]), "id": 7])]), .array([.object(["title": "Air", "hosts": .array(["air.local"]), "shareChats": "no"])]), "mini,", .array([.object(["title": "Mini", "hosts": .array(["mini.local"]), "id": .number(1e19)])]), .array([.object(["title": "Air", "hosts": .array(["air.local"]), "shareChats": 1])])] as [JSONValue])
    func aListThatIsNotAListRemovesNothing(_ v: JSONValue) async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; try await r.ctx.config.update { $0.extraClaudeConfigDirs = ["/a"] }
        for each in [false, true] {
            let a = await r.set(["macs.others": v, "prices.auto": false], ["each": .bool(each), "owner_said": "Add the Air"]); #expect(a.error?.code == .usage, "\(a.text)")
            if case .array = v {} else { #expect(await r.set(["accounts.folders": v, "prices.auto": false], ["each": .bool(each)]).error?.code == .usage) }
        }
        let c = await r.config, auto = try await r.auto(); #expect(c.peers.map(\.id) == ["mini"] && auto && c.extraClaudeConfigDirs == ["/a"])
    }
    @Test func aListIsStillClearedOnPurpose() async throws {
        for v in [.array([]), "none"] as [JSONValue] { let r = try await SetupRig(.manage); defer { r.done() }; #expect(await r.set(["macs.others": v], ["owner_said": "Take the Macs off"]).error == nil); #expect(await r.config.peers.isEmpty) }
    }
    @Test(arguments: ["", nil] as [JSONValue?]) func clearingADriveNameKeepsItsPurposeAndReserve(_ v: JSONValue?) async throws {
        let r = try await SetupRig(.manage); defer { r.done() }
        #expect(await r.ask("label", ["drive": "d1", "label": "Work", "purpose": "Video", "keep_free_gb": 80]).error == nil)
        let a = await r.set(["drives.names.d1": v ?? .null]); #expect(a.error == nil, "\(a.text)")
        var l = await r.config.driveLabels["d1"]; #expect(l?.label == "" && l?.purpose == "Video" && l?.keepFreeGB == 80); #expect(try await r.value("drives.names") == .object([:]))
        #expect(await r.ask("setup-set", ["action": "undo"]).error == nil); l = await r.config.driveLabels["d1"]; #expect(l?.label == "Work" && l?.purpose == "Video" && l?.keepFreeGB == 80)
        // A name and nothing else still goes.
        #expect(await r.set(["drives.names.int": "Home"]).error == nil); #expect(await r.set(["drives.names.int": .null]).error == nil); #expect(await r.config.driveLabels["int"] == nil)
    }
    @Test func anEmptyIdNeverMeansTheLatestChange() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; #expect(await r.set(["prices.auto": false]).error == nil); let n = try await history(r).count
        for v in ["", "  ", "\n", .null, 7, .string(String(repeating: "s", count: 41))] as [JSONValue] { let a = await r.ask("setup-set", ["action": "undo", "id": v]); #expect(a.error?.code == .usage, "\(v)") }
        #expect(try await !r.auto()); #expect(try await history(r).count == n); #expect(await r.ask("setup-set", ["action": "undo"]).error == nil); #expect(try await r.auto())
    }

    // MARK: The list of Macs
    @Test func undoPutsTheWholeMacBack() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let was = await r.config.peers
        let a = await r.set(["macs.others": .array([.object(["id": "mini", "title": "Studio", "hosts": .array(["new.local"]), "shareChats": false])])], ["owner_said": "It is called Studio now"]); #expect(a.error == nil, "\(a.text)")
        #expect(await r.config.peers == [PeerSpec(id: "mini", title: "Studio", hosts: ["new.local"], syncChats: false)])
        #expect(await r.ask("setup-set", ["action": "undo"]).error == nil); #expect(await r.config.peers == was)
        // One that was taken off comes back as it was, not as it is found now.
        try await r.ctx.config.update { $0.peers.append(PeerSpec(id: "air", title: "My Air", hosts: ["saved.local"], syncChats: false)) }; _ = await r.ask("peer-discover", as: Rig.app); let both = await r.config.peers
        #expect(await r.set(["macs.others": .array(["mini"])], ["owner_said": "Take the Air off"]).error == nil); #expect(await r.config.peers.count == 1)
        #expect(await r.ask("setup-set", ["action": "undo"]).error == nil); #expect(await r.config.peers == both)
    }
    @Test func aFailureElsewhereNeverTakesBackAnotherChange() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; r.b.held = ["search"]
        async let slow = r.set(["macs.others": .array(["mini", mac("Air", ["air.local"])])], ["owner_said": "Add the Air"])
        try await Task.sleep(for: .milliseconds(100)); let other = await r.ask("peer-remove", ["id": "mini"], as: Rig.app)
        r.b.all = ["search"]; r.b.held = []; #expect(await slow.error != nil)
        #expect(await r.config.peers.isEmpty == (other.error == nil), "\(other.text)")       // it said busy, or it stays removed
    }

    @Test func theFolderForHistoryNeverMovesSharedChats() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }
        try await r.ctx.config.update { $0.roots = [StorageRoot(id: "a", title: "A", kind: .external, driveID: nil, path: "/x/a"), StorageRoot(id: "b", title: "B", kind: .external, driveID: nil, path: "/x/b")]; $0.libraryRootID = "a" }; await r.server.hub.refreshConfig()
        func still(_ what: String) async { let c = await r.config; #expect(c.libraryRootID == "a" && c.syncEnabled, "\(what)") }
        for (v, undo) in [("b", true), ("b", false), (.null, true)] as [(JSONValue, Bool)] {
            #expect(await r.set(["history.place": v, "history.on": .bool(v != .null)], ["owner_said": "Keep history on B"]).error == nil); await still("chose \(v)")
            if undo { #expect(await r.ask("setup-set", ["action": "undo"]).error == nil); await still("undid \(v)") }
        }
        try await r.ctx.config.update { $0.libraryRootID = nil }; #expect(await r.set(["history.place": "b"], ["owner_said": "Keep history on B"]).error == nil); #expect(await r.config.libraryRootID == nil)
    }
    /// Nothing about chats is saved while something that can still fail is under way, and a sync does not read it before it is kept.
    /// `isYes`: sharing is really on, with the owner's yes. Otherwise an older version left `syncEnabled` on without one: that counts for nothing before, and nothing after.
    @Test(arguments: [true, false]) func sharingIsSavedLastAndTakenBackWhole(_ isYes: Bool) async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; if isYes { try await r.ctx.db.set(ChatConsent.switchKey, "1") }; let was = await r.config; #expect(was.peers[0].syncChats == false)
        let v: [String: JSONValue] = ["macs.others": .array([.object(["id": "mini", "title": "Mini", "hosts": .array(["mini"]), "shareChats": true])]), "awake.mode": "on", "macs.share_chats": false]
        r.b.held = ["awake"]; async let going = r.set(v, as: Rig.app); try await Task.sleep(for: .milliseconds(150))
        #expect(await r.config.peers == was.peers); #expect(await r.config.syncEnabled); #expect(!r.w.acts.contains("settling true"))
        r.b.all = ["awake"]; r.b.held = []; #expect(await going.error != nil); #expect(await r.config.peers == was.peers); #expect(!r.w.acts.contains("forget"))
        r.b.all = []; try await r.ctx.db.run("CREATE TRIGGER full BEFORE INSERT ON setup_history BEGIN SELECT RAISE(ABORT, 'full'); END")
        #expect(await r.set(v, as: Rig.app).error != nil); var c = await r.config
        // Which Mac answers is a fact, and stays known: the list is back in everything else, and a hardware id alone shares nothing.
        #expect(c.peers[0].uuid != nil); var back = c.peers; back[0].uuid = was.peers[0].uuid; #expect(back == was.peers)
        #expect(c.syncEnabled); #expect(c.awakeMode == was.awakeMode)
        #expect(try await ChatConsent(r.ctx.db).state() == .init(on: isYes))
        #expect(r.w.acts.filter { $0.hasPrefix("settling") }.last == "settling false" && !r.w.acts.contains("forget"))
        try await r.ctx.db.run("DROP TRIGGER full"); #expect(await r.set(v, as: Rig.app).error == nil); c = await r.config; #expect(c.peers[0].syncChats && !c.syncEnabled); #expect(try await !ChatConsent(r.ctx.db).state().on); #expect(r.w.acts.last { $0.hasPrefix("settling") } == "settling false")
    }
    @Test func aFailureAfterTheListOfMacsPutsItBackWhole() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let was = await r.config.peers; r.b.all = ["vpn"]
        #expect(await r.set(["macs.others": .array([]), "vpn.kind": "socks5", "vpn.server": "proxy.example:1080"], ["owner_said": "Only this Mac"]).error != nil)
        #expect(await r.config.peers == was); #expect(!r.w.acts.contains("forget"))
        r.b.all = []; #expect(await r.set(["macs.others": .array([])], ["owner_said": "Only this Mac"]).error == nil); #expect(r.w.acts.contains("forget"))
    }

    // MARK: Following an agent
    @Test func finishKeepsWhatDidNotWork() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; r.b.all = ["awake"]
        #expect(await r.set(["prices.auto": false, "awake.mode": "on"], ["each": true]).outcome == .partial)
        #expect(await r.ask("setup-set", ["action": "done"], as: Rig.app).error == nil)
        let p = try #require(try await r.report().progress); #expect(p.agent == "claude" && p.done == ["prices.auto"] && p.failed?.map(\.field) == ["awake.mode"] && p.finishedAt != nil)
        r.b.all = []; #expect(await r.ask("setup-set", ["action": "retry"], as: Rig.app).error == nil); #expect(await r.config.awakeMode == .on)
        let q = try #require(try await r.report().progress); #expect(q.agent == "claude" && q.failed == nil && q.done == ["prices.auto", "awake.mode"])
        #expect(try await history(r).first?.person == true)
    }
    @Test func stopIsNotLostWhileAGroupIsBeingSaved() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; _ = await r.ask("setup-set", ["action": "step", "text": "Starting"]); r.b.held = ["awake"]
        let apps = try await r.value("vpn.apps"); async let going = r.set(["awake.mode": "on", "vpn.apps": .array(["codex"])], ["each": true])       // the VPN comes after keep awake
        try await Task.sleep(for: .milliseconds(100)); #expect(await r.ask("setup-set", ["action": "stop"], as: Rig.app).error == nil); r.b.held = []; let a = await going
        #expect(await r.config.awakeMode == .on); #expect(try await r.value("vpn.apps") == apps, "\(a.text)")
        let p = try #require(try await r.report().progress); #expect(p.stoppedAt != nil && p.done == ["awake.mode"]); #expect(await r.set(["prices.auto": false]).error?.code == .ownerOnly)
        // Neither its own "done" nor another run's step lets it go on.
        #expect(await r.ask("setup-set", ["action": "done"]).error?.code == .ownerOnly); #expect(await r.ask("setup-set", ["action": "step", "text": "Another"], run: "s2").error == nil); #expect(await r.set(["prices.auto": false]).error?.code == .ownerOnly); #expect(await !r.config.setupDone)
    }
    @Test func aChoiceMadeSinceIsNotTriedAgain() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; r.b.all = ["awake"]; _ = await r.set(["prices.auto": false, "awake.mode": "on"], ["each": true]); r.b.all = []
        #expect(await r.set(["awake.mode": "off"], as: Rig.app).error == nil); _ = await r.ask("setup-set", ["action": "retry"]); #expect(await r.config.awakeMode == .off)
    }

    // MARK: The list of changes
    @Test func aKeepAwakeChangeIsNamedAndUndoneByPowerKit() async throws {
        let k = FakeAwake(), r = try await Rig(power: k); defer { r.done() }; await r.fill()
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["access.level": "manage"])], as: Rig.app).error == nil)
        try await r.ctx.config.update { c in var a = AwakeKept(); a.settings.display = false; c.awake = a }; await k.saving(r.ctx.config)
        #expect(await r.ask("awake-set", ["action": "set", "name": "display", "value": true]).error == nil)
        let c = try #require(try await r.hub.setupStore.history(limit: 5).first); #expect(c.fields == [.init("awake.display", before: false, after: true)]); #expect(try await r.hub.setupStore.marks()["awake.display"]?.name == "claude")
        let u = await r.ask("setup-set", ["action": "undo", "id": .string(c.id)]); #expect(u.error == nil, "\(u.text)")
        if case .undo(let id)? = await k.asked.last?.0 { #expect(id == "a_1") } else { Issue.record("PowerKit was not asked to undo it") }
        #expect(try await r.hub.setupStore.change(c.id)?.undone == true)
    }
    @Test func aCatalogueChangeIsUndoneByTheCatalogue() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }
        #expect(await r.ask("catalogue", ["action": "set", "entries": .object(["panel": .object(["size": "compact"])])]).error == nil); let c = try #require(try await history(r).first); #expect(c.fields.map(\.field) == ["menubar.size"])
        #expect(await r.ask("setup-set", ["action": "undo", "id": .string(c.id)]).error == nil); #expect(try await r.value("menubar.size") == "comfortable")
        let h = try await history(r); #expect(h.first?.undoes == c.id && h.first { $0.id == c.id }?.undone == true)
    }
    @Test func theFirstChoiceOfALevelSaysWhatItReallyWas() async throws {
        let r = try await SetupRig(new: true); defer { r.done() }; let a = await r.set(["access.level": "read"]); #expect(a.text.contains("was tasks"), "\(a.text)")
        #expect(try await history(r).first?.fields == [.init("access.level", before: "tasks", after: "read")])
    }
    @Test func aPlainOlderFileIsStillAnUpgrade() async throws {
        let f = FileManager.default.temporaryDirectory.appending(path: "ahs-" + UUID().uuidString); try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: f) }
        let u = f.appending(path: "config.json"); try Data(#"{"macID":"pro","macTitle":"Pro","notify":false}"#.utf8).write(to: u)
        #expect(try await level(u) == .today); try FileManager.default.removeItem(at: u); #expect(try await level(u) == .tasks)
        try FileManager.default.removeItem(at: u); #expect(try await level(u, samples: true) == .today); try FileManager.default.removeItem(at: u); #expect(try await level(u) == .tasks)        // the settings were moved away, and the readings are from before
        #expect(try await level(u) == .tasks)       // the file was made, and the helper stopped before it wrote the level down
    }
    private func level(_ u: URL, samples: Bool = false) async throws -> AgentAccess {
        let w = World(), c = try ConfigStore(url: u), db = try Database(path: u.deletingLastPathComponent().appending(path: UUID().uuidString).path); if samples { try await db.run("INSERT INTO sample(at,series,value) VALUES(1,'x',1)") }
        return try await Hub(ctx: HelperContext(config: c, db: db), services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: FakeHistory(w: w), proxy: FakeProxy(w: w))).setupStore.access()
    }

    // MARK: Another Mac
    private func two(_ here: AgentAccess, _ there: AgentAccess) async throws -> (SetupRig, SetupRig) { let a = try await SetupRig(here), b = try await SetupRig(there); a.w.link = { q in await b.server.router.answer(q, peer: Rig.far) }; return (a, b) }
    @Test func whatMayBeChangedThereNeedsBothMacs() async throws {
        for (x, y, may) in [(.tasks, .manage, false), (.manage, .tasks, false), (.manage, .manage, true)] as [(AgentAccess, AgentAccess, Bool)] {
            let (a, b) = try await two(x, y); defer { a.done(); b.done() }
            for (verb, args) in [("setup", ["on": "mini"]), ("show", ["topic": "setup", "mac": "mini"]), ("show", ["topic": "setup", "on": "mini"])] as [(String, [String: JSONValue])] {
                let r = try Wire.decode(SetupReport.self, from: #require(await a.ask(verb, args).data))
                #expect(r.access.level == y.rawValue && r.fields.first { $0.id == "prices.auto" }?.mayChange == may && r.fields.first { $0.id == "history.place" }?.mayChange == false, "\(x) \(y) \(verb)")
            }
            let one = try Wire.decode([SetupField].self, from: #require(await a.ask("setup", ["on": "mini", "field": "prices.auto"]).data)); #expect(one.first?.mayChange == may)
        }
    }
    @Test func whatHappenedThereCanBeReadAtReadOnly() async throws {
        let (a, b) = try await two(.read, .read); defer { a.done(); b.done() }
        #expect(await a.ask("setup-set", ["action": "history", "on": "mini"]).error == nil); for x in [["action": "step", "text": "x"], ["action": "done"]] as [[String: JSONValue]] { #expect(await a.ask("setup-set", x.merging(["on": "mini"]) { $1 }).error?.code == .ownerOnly) }
    }
    @Test func theNextStepNamesTheMacItIsFor() async throws {
        let (a, b) = try await two(.manage, .manage); defer { a.done(); b.done() }; b.b.all = ["awake"]
        let f = await a.ask("setup-set", ["action": "set", "values": .object(["prices.auto": false, "awake.mode": "on"]), "each": true, "on": "mini"]); #expect(f.next == ["MacAgentHelper setup retry --on mini"], "\(f.next)")
        let r = try Wire.decode(SetupReport.self, from: #require(await a.ask("setup", ["on": "mini"]).data)); #expect(r.next == "MacAgentHelper setup retry --on mini" && r.changes.first?.undo?.hasSuffix(" --on mini") == true, "\(r.next ?? "") \(r.changes.first?.undo ?? "")")
        #expect(await a.ask("setup").next.allSatisfy { !$0.contains("--on") }); #expect(await a.ask("setup", ["on": "mini"]).text.contains("MacAgentHelper setup --on mini"))
    }
}
