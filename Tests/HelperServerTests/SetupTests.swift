import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// Services that keep what they are told in the configuration, as the real ones do. `breaks` names the one that fails.
final class Breaks: @unchecked Sendable { private let l = NSLock(); private var v: Set<String> = []
    var all: Set<String> { get { l.withLock { v } } set { l.withLock { v = newValue } } }
    private var h: Set<String> = []; var held: Set<String> { get { l.withLock { h } } set { l.withLock { h = newValue } } }        // waits here until it is let go
    func pass(_ s: String) async throws { while held.contains(s) { try await Task.sleep(for: .milliseconds(5)) }; try check(s) }
    func check(_ s: String) throws { if all.contains(s) { throw Failure(.failed, "The \(s) did not work. Nothing was changed.") } } }
struct Sync2: SyncService { let c: ConfigStore, b: Breaks, base: FakeSync, db: Database
    static func uuid(_ host: String) -> String { "00000000-0000-4000-8000-" + String(repeating: "0", count: 12 - min(12, host.utf8.count)) + host.utf8.prefix(12).map { String($0 % 10) }.joined() }
    func copiesChats() async -> Bool { guard await c.value.syncEnabled else { return false }; return (try? await db.get(ChatConsent.switchKey)) == "1" }
    func setCopiesChats(_ on: Bool) async throws { base.w.did("sharing \(on)"); try await db.set(ChatConsent.switchKey, on ? "1" : "0"); try b.check("sharing") }
    func status() async -> SyncStatus { await base.status() }
    func addPeer(_ p: PeerSpec, _ how: PeerAdd) async throws -> PeerCheck {
        // A new Mac says its own id and name, as the real one does.
        var p = p; if p.id.isEmpty { p.id = Text.slug(p.title.isEmpty ? p.hosts.first ?? "" : p.title); if p.title.isEmpty { p.title = p.id.capitalized } }; p.syncChats = how.chats ?? false; if how.chats == true || p.hosts.first?.hasPrefix("id.") == true, p.uuid == nil { p.uuid = b.all.contains("id") ? nil : Self.uuid(p.hosts.first ?? "") }        // the id it answers with, where a test shares chats
        let q = p; try await b.pass("search"); if how.saves { try await c.update { c in if let i = c.peers.firstIndex(where: { $0.id == how.replacing }) { c.peers[i] = q } else { c.peers.append(q) } } }; return PeerCheck(peer: q, isNew: how.replacing == nil) }
    func removePeer(_ id: String) async throws { try await c.update { $0.peers.removeAll { $0.id == id } } }
    func replacePeers(_ list: [PeerSpec]) async throws { try await c.update { c in let old = c.peers; c.peers = list.map { p in var p = p; p.uuid = p.uuid ?? old.first { $0.id == p.id }?.uuid; return p } } }; func forgetRemoved() async throws { base.w.did("forget") }; func settling(_ change: String, _ on: Bool) async { base.w.did("settling \(on)") }
    func snapshots(live: Bool, deadline: TimeInterval) async -> [MacSnapshot] { [] }
    func call(peer: String, verb: String, args: [String: JSONValue], caller: Caller, timeout: TimeInterval) async throws -> Answer { try await base.call(peer: peer, verb: verb, args: args, caller: caller, timeout: timeout) }
    func sync(force: Bool, progress: @escaping @Sendable (String) -> Void) async throws -> SyncStatus { await status() }
    func discover() async -> [PeerSpec] { [PeerSpec(id: "air", title: "Air", hosts: ["air.local"])] } }
private struct Storage2: StorageService { let c: ConfigStore, b: Breaks, base: FakeStorage
    func status() async -> StorageStatus { await base.status() }
    func addRoot(_ r: StorageRoot) async throws -> StorageRoot { try b.check("folder"); try await c.update { $0.roots.append(r) }; return r }
    func removeRoot(_ id: String) async throws { try await c.update { $0.roots.removeAll { $0.id == id } } }
    func plan(store: String, to rootID: String?) async throws -> StorePlan { try await base.plan(store: store, to: rootID) }
    func move(store: String, to rootID: String?, progress: @escaping @Sendable (StoreStatus) -> Void) async throws -> StoreStatus { try await base.move(store: store, to: rootID, progress: progress) }
    func deleteKeptOriginal(store: String, path: String) async throws -> Int64 { 1 }; func tick() async -> [EventItem] { [] } }
private struct Proxy2: ProxyService { let c: ConfigStore, b: Breaks, base: FakeProxy
    func status(check: Bool) async -> ProxyStatus { await base.status(check: check) }
    func configure(_ change: @escaping @Sendable (inout ProxyConfig) throws -> Void) async throws -> ProxyStatus { try b.check("vpn"); var p = await c.value.proxy; let on = p.enabled; try change(&p); p.enabled = on; let new = p; try await c.update { $0.proxy = new }; return await status(check: false) }
    func importSecret(from f: URL) async throws -> String { "x.conf" }
    func set(on: Bool) async throws -> ProxyStatus { try b.check("vpn switch"); try await c.update { $0.proxy.enabled = on }; return await status(check: false) } }
private struct Power2: PowerService { let c: ConfigStore, b: Breaks, base: FakePower
    func status() async -> AwakeStatus { await base.status() }
    func setMode(_ m: AwakeMode, until: Date?) async throws { try await b.pass("awake"); try await c.update { $0.awakeMode = m; $0.awakeUntil = until } }
    func hold(id: String, reason: String, by: String, who: String, proof: String, pid: Int32?, until: Date, agent: Int32?) async throws -> Hold { try await base.hold(id: id, reason: reason, by: by, who: who, proof: proof, pid: pid, until: until, agent: agent) }; func holdOwner(_ id: String) async -> String? { await base.holdOwner(id) }
    func release(_ id: String) async throws -> Hold { try await base.release(id) }; func tick(agentsBusy: Bool) async -> [Hold] { [] } }
private struct Usage2: UsageService { let c: ConfigStore, base: FakeUsage; func accounts(fresh: Bool) async -> [AccountUsage] { await base.accounts(fresh: fresh) }
    func rename(_ a: String, to n: String) async throws { try await c.update { $0.accountNames[a] = n.isEmpty ? nil : n } } }

struct SetupRig {
    let w = World(), b = Breaks(), folder: URL, ctx: HelperContext, server: HelperServer
    init(new: Bool = false, _ level: AgentAccess? = nil) async throws {
        folder = URL(fileURLWithPath: "/tmp/ahs-" + UUID().uuidString.prefix(8)); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let c = try ConfigStore(url: folder.appending(path: "config.json"))
        try await c.update { $0.macID = "pro"; $0.macTitle = "Pro"; if !new { $0.startedNew = nil; $0.peers = [PeerSpec(id: "mini", title: "Mini", hosts: ["mini"])]; $0.syncEnabled = true; $0.backupEnabled = true; $0.notify = true } }     // one from before set-up existed had these on
        ctx = HelperContext(config: c, db: try Database(path: folder.appending(path: "h.sqlite").path))
        w.drives += [World.drive("d1", "SSD", .external, free: 800)]
        let s = Services(usage: Usage2(c: c, base: FakeUsage(w: w)), mac: FakeMac(w: w), power: Power2(c: c, b: b, base: FakePower(w: w)), storage: Storage2(c: c, b: b, base: FakeStorage(w: w)), sync: Sync2(c: c, b: b, base: FakeSync(w: w), db: ctx.db), backup: FakeBackup(w: w), history: FakeHistory(w: w), proxy: Proxy2(c: c, b: b, base: FakeProxy(w: w)))
        server = try await HelperServer(ctx, services: s, socket: folder.appending(path: "s").path, facts: folder.appending(path: "facts.json"), peers: FakePeers(info: Rig.agent))
        await server.hub.refreshDrives()
        if let level { let a = await set(["access.level": .string(level.rawValue)], as: Rig.app); #expect(a.error == nil, "\(a.error?.message ?? "")") }
    }
    func ask(_ verb: String, _ args: [String: JSONValue] = [:], as p: PeerInfo = Rig.agent, run: String? = "s1", via: String? = nil) async -> Answer {
        await server.router.answer(Request(id: "r_" + UUID().uuidString.prefix(6), verb: verb, args: args, caller: Caller(agent: "claude", run: run, pid: 1, viaPeer: via)), peer: p)
    }
    func set(_ v: [String: JSONValue], _ more: [String: JSONValue] = [:], as p: PeerInfo = Rig.agent, via: String? = nil) async -> Answer { await ask("setup-set", ["action": "set", "values": .object(v)].merging(more) { $1 }, as: p, via: via) }
    var config: Config { get async { await ctx.config.value } }
    /// The switch these tests turn: any agent at Manage may.
    func auto() async throws -> Bool { try await value("prices.auto") == true }
    func report() async throws -> SetupReport { try Wire.decode(SetupReport.self, from: #require(await ask("setup").data)) }
    func value(_ id: String) async throws -> JSONValue? { try await report().fields.first { $0.id == id }?.value }
    func done() { server.stop(); try? FileManager.default.removeItem(at: folder) }
}
private let words: [String: JSONValue] = ["owner_said": "Set this Mac up for me"]

@Suite struct SetupTests {
    @Test func severalChangeAtOnceWithOneWayBack() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }
        let before = Wire.value(await r.config)
        let a = await r.set(["prices.auto": "off", "history.every_h": "12", "drives.names.d1": "Work", "awake.mode": "on", "vpn.apps": "codex,claude"])
        #expect(a.error == nil && a.text.contains("Changed 6 fields"), "\(a.text)")        // choosing apps clears the providers
        var c = await r.config; let auto = try await r.auto(); #expect(!auto && c.driveLabels["d1"]?.label == "Work" && c.awakeMode == .on)
        let f = try #require(try await r.report().fields.first { $0.id == "history.every_h" }); #expect(f.by == .agent && f.byName == "claude" && f.value == 12)
        #expect(try await r.value("vpn.apps") == .array(["codex", "claude"])); #expect(try await r.value("vpn.vendors") == .array([]))
        let u = await r.ask("setup-set", ["action": "undo"]); #expect(u.error == nil, "\(u.error?.message ?? "")")
        c = await r.config; #expect(Wire.value(c) == before)
        #expect(try await r.value("vpn.apps") == nil)
        let h = try Wire.decode([SetupChange].self, from: #require(await r.ask("setup-set", ["action": "history"]).data))
        #expect(h.count == 3 && h[0].undoes == h[1].id && h[1].undone && h[2].person)
    }
    @Test func oneWrongValueChangesNothing() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let before = Wire.value(await r.config)
        for bad: [String: JSONValue] in [["prices.auto": "off", "history.every_h": 900], ["prices.auto": "off", "nothing.here": 1], ["prices.auto": "off", "drives.names.zz": "Name"], ["prices.auto": "off", "vpn.on": true], ["awake.mode": "sometimes", "prices.auto": false]] {
            let a = await r.set(bad); #expect(a.error?.code == .usage && a.error?.message.contains("Nothing was changed") == true || a.error?.message.contains("nothing was changed") == true, "\(bad) \(a.error?.message ?? "none")")
        }
        #expect(Wire.value(await r.config) == before); #expect(try await r.report().changes.count == 1)
        let dry = await r.set(["prices.auto": "off"], ["dry_run": true]); #expect(dry.error == nil && dry.text.contains("Nothing was changed")); #expect(Wire.value(await r.config) == before)
    }
    @Test func aFailurePutsEverythingBack() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let before = Wire.value(await r.config)
        r.b.all = ["awake"]     // the last service asked, after the Mac, the folder and the VPN
        let a = await r.set(["macs.others": .array(["mini", .object(["title": "Air", "hosts": .array(["air"])])]), "history.place": "/x/AgentHelper", "vpn.kind": "socks5", "vpn.server": "vpn.example:1080", "vpn.vendors": "openai", "vpn.on": true, "accounts.names": .object([:]), "awake.mode": "on"].filter { $0.key != "accounts.names" }, words)
        #expect(a.error?.message == "The awake did not work. Nothing was changed.", "\(a.error?.message ?? "")")
        #expect(Wire.value(await r.config) == before); #expect(try await r.report().changes.count == 1)
    }
    @Test func eachGroupAloneAndOnlyTheFailedOnesAgain() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; r.b.all = ["awake"]
        let a = await r.set(["prices.auto": false, "awake.mode": "on"], ["each": true]); #expect(a.outcome == .partial && a.next == ["MacAgentHelper setup retry"], "\(a)")
        #expect(try await !r.auto()); var p = try #require(try await r.report().progress); #expect(p.failed?.map(\.field) == ["awake.mode"] && p.done == ["prices.auto"])
        r.b.all = []; let again = await r.ask("setup-set", ["action": "retry"]); #expect(again.error == nil)
        p = try #require(try await r.report().progress); #expect(p.failed == nil && p.done == ["prices.auto", "awake.mode"]); #expect(await r.config.awakeMode == .on)
    }

    // MARK: Who may
    @Test func anUpgradeAllowsWhatAgentsCouldDoBeforeAndNoMore() async throws {
        let r = try await SetupRig(); defer { r.done() }
        #expect(try await r.report().access.level == "today")
        // The two lists the router had before there were levels. `newer` are verbs that did not exist then: add one only if it changes nothing for good.
        let newer: Set = ["limit-import-old", "here", "setup-set", "awake-set", "history-set", "chat-ended", "restore", "review-save", "export-file", "speed-test", "organise", "mailbox", "update"]     // update: a person clicks, or turned it on for agents, and the version of before is kept. mailbox: on needs the owner's words. restore: only to a new folder. organise: only where chats are shown, and undone in one step. speed-test: its one file goes again
        #expect(AccessTable.verbs.subtracting(AccessTable.ownerVerbs).subtracting(newer) == ["hold", "release", "report", "label", "backup", "sync", "storage-plan", "vpn", "catalogue", "blocked"])
        #expect(AccessTable.ownerVerbs.isSuperset(of: ["storage-root-add", "storage-root-remove", "storage-move", "storage-delete-original", "peer-add", "peer-remove", "peer-discover", "awake-mode", "clear-need", "snooze-need", "rename-account", "set", "vpn-import", "catalogue-accept"]))
        #expect(!AccessTable.verbs.contains("verdict"))
        for v in AccessTable.ownerVerbs { #expect(await r.ask(v).error?.code == .ownerOnly, "\(v)") }
        #expect(await r.ask("set", ["usageMinutes": 20].merging(words) { $1 }).error?.code == .ownerOnly)
        for s in SetupFields.all where s.level > .today { let a = await r.set([s.id: "x"], s.words ? [:] : words); #expect(a.error?.code == .ownerOnly, "\(s.id) \(a.error?.message ?? "")") }
        #expect(await r.set(["vpn.if_down": "direct"]).error?.code == .ownerOnly); #expect(await r.ask("vpn", ["action": "configure", "block_if_down": false]).error?.code == .ownerOnly)
        #expect(await r.set(["drives.names.d1": "Work", "menubar.size": "compact"]).error == nil)
    }
    @Test func aNewMacStartsAtRunTasks() async throws {
        let r = try await SetupRig(new: true); defer { r.done() }
        #expect(try await r.report().access.level == "tasks"); #expect(try await !r.report().access.levels.map(\.id).contains("today"))
        #expect(await r.ask("hold", ["for_s": 60, "reason": "build"]).error == nil); #expect(await r.ask("vpn", ["action": "on"]).error?.code == .ownerOnly); #expect(await r.ask("vpn").error == nil)
        #expect(await r.ask("peer-discover").error?.code == .ownerOnly); #expect(await r.ask("peer-discover", words).error == nil)       // part of the first set-up, with the owner's words
        #expect(await r.set(["access.level": "read"]).error == nil); #expect(await r.ask("peer-discover", words).error?.code == .ownerOnly); #expect(await r.ask("hold", ["for_s": 60, "reason": "build"]).error?.code == .ownerOnly); #expect(await r.ask("backup").error?.code == .ownerOnly)
    }
    @Test func onlyAPersonInTheAppRaisesTheLevel() async throws {
        let r = try await SetupRig(.tasks); defer { r.done() }; let terminal = PeerInfo(pid: 80, hasTerminal: true)
        for up: JSONValue in ["manage", "Manage", "today"] {
            #expect(await r.set(["access.level": up], words).error?.code != nil, "agent"); #expect(await r.set(["access.level": up], ["owner": true], as: terminal).error?.code != nil, "terminal"); #expect(await r.set(["access.level": up], as: Rig.far, via: "mini").error?.code != nil, "another Mac")
        }
        #expect(await r.set(["access.level": "manage"], ["owner": true]).error?.code == .ownerOnly)
        #expect(try await r.report().access.level == "tasks")
        #expect(await r.set(["access.level": "read"]).error == nil)
        // An agent cannot undo its way back up either.
        #expect(await r.ask("setup-set", ["action": "undo"]).error?.code == .ownerOnly); #expect(try await r.report().access.level == "read")
        #expect(await r.set(["access.level": "manage"], as: Rig.app).error == nil); #expect(try await r.report().access.by == .person)
        // A level this version does not know allows the least.
        try await r.ctx.db.run("UPDATE setup_choice SET value='\"everything\"' WHERE field='access.level'"); #expect(try await r.report().access.level == "read")
    }
    @Test func manageStillLeavesWhatNeedsThePerson() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }
        #expect(await r.ask("verdict", ["run": "x", "value": "good"].merging(words) { $1 }).error != nil)
        for v in ["vpn-import", "storage-delete-original", "catalogue-accept"] { #expect(await r.ask(v, ["path": "/x", "store": "claude-projects", "id": "x", "run": "x", "value": "good"].merging(words) { $1 }).error?.code == .ownerOnly, "\(v)") }
        #expect(await r.set(["history.keep_days": 30]).error?.code == .ownerOnly); #expect(await r.set(["vpn.if_down": "Go direct"]).error?.code == .ownerOnly)
        #expect(await r.set(["vpn.kind": "wireguard", "vpn.on": true]).error?.message.contains(VPNFileKind.why ?? "only a person can add it") == true)
        #expect(await r.ask("awake-mode", ["mode": "on"]).error == nil); #expect(await r.ask("set", ["usageMinutes": 20]).error == nil); #expect(await r.ask("restore", ["id": "x", "folder": "/tmp/x"]).error == nil)
        // These still need the owner's words, whichever way they are asked for.
        #expect(await r.ask("storage-move", ["store": "claude-projects", "root": "original"]).error?.code == .ownerOnly); #expect(await r.set(["macs.others": "none"]).error?.code == .ownerOnly); #expect(await r.set(["history.place": "/x/AgentHelper"]).error?.code == .ownerOnly)
        #expect(await r.set(["history.place": "/x/AgentHelper"], words).error == nil); #expect(try await r.value("history.place")?.string == r.config.roots.first?.id); #expect(await r.config.libraryRootID == nil, "the folder for copies is not the folder for sharing")
        #expect(await r.set(["macs.others": "none"], words, as: Rig.far, via: "mini").error?.code == .ownerOnly)
    }
    @Test func theOwnersChoicesAreTheOwnersToUndo() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }
        #expect(await r.set(["prices.auto": false], as: Rig.app).error == nil)
        let id = try #require(try await r.report().changes.first?.id); #expect(await r.ask("setup-set", ["action": "undo", "id": .string(id)]).error?.code == .ownerOnly)
        #expect(await r.ask("setup-set", ["action": "undo"]).error?.code == .notFound)
        #expect(await r.ask("setup-set", ["action": "undo", "id": .string(id)], as: Rig.app).error == nil); #expect(try await r.auto())
    }
    @Test func whatWasReadIsWhatIsChanged() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let seen = try #require(try await r.report().revision)
        func set(_ n: JSONValue, _ rev: String?) async -> Answer { var a: [String: JSONValue] = ["action": "set", "values": .object(["accounts.check_every_min": n])]; a["if_revision"] = rev.map(JSONValue.string); return await r.ask("setup-set", a) }
        #expect(await set(20, seen).error == nil); #expect(await set(30, seen).error?.code == .notMet); #expect(try await r.value("accounts.check_every_min") == 20)
        #expect(await set(30, try r.report().revision).error == nil); #expect(await set(40, nil).error == nil)
        // The names in the notes mean the same as the ones kept.
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["access.level": "look"])]).error == nil); #expect(try await r.report().access.level == "read")
    }
    @Test func aFolderRemovedAtTheSameMomentIsNeverChosen() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let c = r.ctx.config
        for i in 0..<150 {
            try await c.update { $0.roots = [StorageRoot(id: "ssd", title: "SSD", kind: .external, driveID: nil, path: "/x/a")]; $0.libraryRootID = nil }
            async let gone: Void = { for _ in 0..<(i % 12) { await Task.yield() }; _ = try? await c.update { c in guard c.libraryRootID != "ssd" else { throw Failure(.notMet, "in use") }; c.roots = [] } }()
            async let old = r.ask("set", ["libraryRootID": "ssd"].merging(words) { $1 })
            _ = await (gone, old); let v = await c.value; #expect(v.libraryRootID == nil || v.roots.contains { $0.id == v.libraryRootID }); if v.libraryRootID != nil, v.roots.isEmpty { break }
        }
        #expect(await r.ask("setup-set", ["action": "undo", "id": ""]).error?.code == .usage)
    }
    @Test func aChangeMadeLaterIsNotUndoneByAccident() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }
        _ = await r.set(["history.every_h": 12]); let id = try #require(try await r.report().changes.first?.id); _ = await r.set(["history.every_h": 24])
        #expect(await r.ask("setup-set", ["action": "undo", "id": .string(id)]).error?.message.contains("changed again later") == true); #expect(try await r.value("history.every_h") == 24)
    }
    @Test func anotherMacNeedsBothLevels() async throws {
        let r = try await SetupRig(.tasks); defer { r.done() }
        #expect(await r.set(["prices.auto": false], ["on": "mini"]).error?.message.contains("on this Mac too") == true); #expect(r.w.acts.isEmpty)
        #expect(await r.set(["access.level": "manage"], as: Rig.app).error == nil); #expect(await r.set(["prices.auto": false], ["on": "mini"]).error == nil); #expect(r.w.acts.count == 1)
    }

    // MARK: Seeing it
    @Test func theAppCanFollowAnAgentAndStopIt() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }
        #expect(await r.ask("setup-set", ["action": "step", "text": "Choosing drives"]).error == nil); _ = await r.set(["drives.watch": "none"])
        let g = try #require(await r.server.hub.me().setup); #expect(g.progress?.agent == "claude" && g.progress?.step == "Choosing drives" && g.progress?.done == ["drives.watch"] && g.agentChanges.count == 1 && g.access == "manage")
        #expect(await r.server.hub.me().drives.map(\.id) == ["int"]); #expect(try await r.report().fields.first { $0.id == "drives.watch" }?.choices?.contains { $0.value == "d1" } == true)
        #expect(await r.server.hub.facts().macs.allSatisfy { $0.setup == nil })
        #expect(await r.ask("setup-set", ["action": "stop"]).error?.code == .ownerOnly); #expect(await r.ask("setup-set", ["action": "stop"], as: Rig.app).error == nil)
        #expect(await r.set(["prices.auto": false]).error?.message.contains("owner stopped") == true)
        #expect(await r.ask("setup-set", ["action": "undo", "id": "zz"], as: Rig.app).error?.code == .notFound)
        #expect(await r.ask("setup-set", ["action": "step", "text": "token=sk-ant-abcdefghijklmnopqrstuvwxyz0123456789"]).error != nil)
    }
    @Test func olderCommandsJoinTheSameList() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }
        #expect(await r.ask("label", ["drive": "d1", "label": "Work"]).error == nil); #expect(await r.ask("awake-mode", ["mode": "on"]).error == nil)
        let c = try await r.report().changes; #expect(c.count == 3 && c[0].what == "awake-mode" && c[1].fields.first?.field == "drives.names" && c[1].by == "claude")
        #expect(await r.ask("setup-set", ["action": "undo", "id": .string(c[1].id)]).error == nil); #expect(await r.config.driveLabels["d1"] == nil)
    }
    @Test func theShortListSaysWhatIsNotChosenAndTheNextStep() async throws {
        let r = try await SetupRig(new: true); defer { r.done() }; let a = await r.ask("setup")
        #expect(a.text.contains("0 of 9 main choices made") && a.text.contains("macs.others not chosen") && a.text.contains("Agents may: run tasks"), "\(a.text)")
        #expect(a.text.count < 3000)
        let one = await r.ask("setup", ["field": "drives.watch"]); #expect(one.text.contains("\"SSD\""), "\(one.text)")
        #expect(await r.ask("setup", ["field": "nope"]).error?.code == .usage)
    }

    /// The built MacAgentHelper, over the real socket, as an agent would type it.
    @Test func theWholeSetUpFromTheCommandLine() async throws {
        let tool = Bundle(for: World.self).bundleURL.deletingLastPathComponent().appending(path: "agentbar")
        try #require(FileManager.default.isExecutableFile(atPath: tool.path), "MacAgentHelper is not beside the tests: \(tool.path)")
        let r = try await SetupRig(.manage); defer { r.done() }; try r.server.start()
        func run(_ a: String..., input: String? = nil) async throws -> (Int32, String) {
            let p = Process(), out = Pipe(), i = Pipe(); p.executableURL = tool; p.arguments = a; p.environment = ["AGENTHELPER_HOME": r.folder.path, "CLAUDE_CODE_SESSION_ID": "s1"]; p.standardOutput = out; p.standardError = out; p.standardInput = i
            // waitUntilExit can miss the end when it is called on a task's thread, and then waits for ever.
            let (ends, ended) = AsyncStream.makeStream(of: Void.self); p.terminationHandler = { _ in ended.finish() }
            try p.run(); if let input { i.fileHandleForWriting.write(Data(input.utf8)) }; try i.fileHandleForWriting.close()
            let h = out.fileHandleForReading, d = await withCheckedContinuation { c in DispatchQueue.global().async { c.resume(returning: h.readDataToEndOfFile()) } }; for await _ in ends {}
            let t = String(decoding: d, as: UTF8.self); print("$ MacAgentHelper \(a.joined(separator: " "))\n\(t)"); return (p.terminationStatus, t)
        }
        #expect(try await run("show", "setup").1.contains("macs.others = mini"))
        #expect(try await run("setup", "step", "Choosing drives").0 == 0); #expect(try await run("setup", "drives.watch").1.contains("\"SSD\""))
        #expect(try await run("setup", "set", "drives.watch=d1", "history.every_h=900").0 == 2)
        let set = try await run("setup", "set", "drives.watch=SSD", "history.every_h=12", "drives.names.d1=Work"); #expect(set.0 == 0 && set.1.contains("history.every_h = 12, was 6"))
        #expect(try await run("setup", "set", "history.place=/x/AgentHelper").0 == 3)
        #expect(try await run("setup", "apply", "-", "--owner-said", "Set this Mac up for me", input: #"{"history.place": "/x/AgentHelper", "menubar.size": "compact"}"#).0 == 0)
        #expect(try await run("access", "manage").0 == 0); #expect(try await run("setup", "undo").0 == 0); #expect(try await run("activity").1.contains("(undone)")); let now = try await run("setup", "status").1; #expect(now.contains("Choosing drives") && now.contains("history.every_h") && !now.contains("menubar.size"), "\(now)")
        #expect(try await run("access", "tasks").0 == 0); #expect(try await run("access", "manage").0 == 3); #expect(try await run("setup", "set", "prices.auto=off").0 == 3)
        #expect(try await r.value("history.every_h") == 12); #expect(await r.config.libraryRootID == nil)
    }
}
