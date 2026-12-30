import Foundation
import Testing
@testable import HelperServer
@testable import SyncKit
import HelperCore

/// Turning on chat sharing through set-up, as the app and an agent do it. Made-up Macs, temporary folders and no chats.
@Suite struct ChatSharingTests {
    private static let said: [String: JSONValue] = ["owner_said": "Share chats with the mini"]
    private static let id = "11111111-1111-4111-8111-111111111111", other = "22222222-2222-4222-8222-222222222222"

    private func rig(_ level: AgentAccess = .manage) async throws -> SetupRig {
        let r = try await SetupRig(level)
        try await r.ctx.config.update { $0.peers[0].uuid = Self.id }
        return r
    }
    private func mini(_ on: Bool?, title: String = "Mini", host: String = "mini") -> JSONValue {
        var o: [String: JSONValue] = ["id": "mini", "title": .string(title), "hosts": .array([.string(host)])]
        o["shareChats"] = on.map(JSONValue.bool)
        return .array([.object(o)])
    }
    private func shares(_ r: SetupRig) async throws -> (on: Bool, macs: Set<String>) {
        let state = try await r.server.router.sharing(), c = await r.config
        #expect(try await r.value("macs.share_chats") == .bool(state.on))
        #expect(c.peers.allSatisfy { $0.syncChats == state.allows($0) }, "the list never says more than was chosen")
        return (state.on, state.with)
    }

    @Test func onlyWhatThePersonChoosesNowCounts() async throws {
        let r = try await rig(); defer { r.done() }
        // Both were saved by an older version, which could not copy chats.
        try await r.ctx.config.update { $0.syncEnabled = true; $0.peers[0].syncChats = true }
        #expect(try await r.value("macs.share_chats") == false)
        guard case .array(let list)? = try await r.value("macs.others") else { Issue.record("no list"); return }
        #expect(list[0]["shareChats"] == false)

        #expect(await r.set(["macs.share_chats": true], as: Rig.app).error == nil)
        var now = try await shares(r); #expect(now.on && now.macs.isEmpty)
        #expect(await r.set(["macs.others": mini(true)], as: Rig.app).error == nil)
        now = try await shares(r); #expect(now.on && now.macs == [Self.id])

        // Off is off at once. Which Macs were chosen is kept for the next time.
        #expect(await r.set(["macs.share_chats": false], as: Rig.app).error == nil)
        now = try await shares(r); #expect(!now.on && now.macs == [Self.id])
        #expect(try await r.ctx.db.get(ChatConsent.switchKey) == "0"); #expect(await !r.config.syncEnabled)
        #expect(await r.set(["macs.share_chats": true, "macs.others": mini(false)], as: Rig.app).error == nil)
        now = try await shares(r); #expect(now.on && now.macs.isEmpty)
    }
    /// The same list as the one an older version saved is still a new yes.
    @Test func sayingYesToAnOldChoiceCounts() async throws {
        let r = try await rig(); defer { r.done() }
        try await r.ctx.config.update { $0.peers[0].syncChats = true }
        #expect(await r.set(["macs.others": mini(true), "macs.share_chats": true], as: Rig.app).error == nil)
        let now = try await shares(r); #expect(now.on && now.macs == [Self.id])
    }

    @Test(arguments: [AgentAccess.tasks, .today, .manage]) func noAgentTurnsItOn(_ level: AgentAccess) async throws {
        let r = try await rig(level); defer { r.done() }
        let ssh = PeerInfo(pid: 51, agent: "claude", agentPid: 41, overSSH: true)
        for who in [Rig.agent, ssh, Rig.far] {
            for more in [[:], Self.said, ["owner": true]] as [[String: JSONValue]] {
                #expect(await r.set(["macs.share_chats": true], more, as: who).error != nil)
                #expect(await r.set(["macs.others": mini(true)], more, as: who).error != nil)
                #expect(await r.ask("set", ["syncEnabled": true].merging(more) { $1 }, as: who).error != nil)
                #expect(await r.ask("peer-add", ["id": "mini", "hosts": .array(["id.mini"]), "sync_chats": true].merging(more) { $1 }, as: who).error != nil)
            }
        }
        let now = try await shares(r); #expect(!now.on && now.macs.isEmpty)
        let f = try #require(try await r.report().fields.first { $0.id == "macs.share_chats" })
        #expect(!f.mayChange && f.level == "person")
        #expect(await r.set(["macs.share_chats": true], Self.said).error?.code == .ownerOnly)
    }
    @Test func anAgentSuggestsItAndMayTurnItOffButNotOnAgain() async throws {
        let r = try await rig(); defer { r.done() }
        let q = await r.ask("setup-set", ["action": "ask", "values": .object(["macs.share_chats": true, "macs.others": mini(true)])].merging(Self.said) { $1 })
        #expect(q.outcome == .partial, "\(q.text)")
        var now = try await shares(r); #expect(!now.on && now.macs.isEmpty)
        #expect(await r.ask("setup-set", ["action": "approve", "id": q.data?["id"] ?? .null]).error?.code == .ownerOnly)
        let yes = await r.ask("setup-set", ["action": "approve", "id": q.data?["id"] ?? .null], as: Rig.app)
        #expect(yes.error == nil, "\(yes.text)")
        now = try await shares(r); #expect(now.on && now.macs == [Self.id])

        // What is on already is no new yes, so an agent may still rename that Mac.
        #expect(await r.set(["macs.others": mini(nil, title: "Studio")], Self.said).error == nil)
        now = try await shares(r); #expect(now.macs == [Self.id])

        #expect(await r.set(["macs.share_chats": false]).error == nil)
        #expect(await r.ask("setup-set", ["action": "undo"]).error?.code == .ownerOnly)
        #expect(await r.set(["macs.others": mini(false, title: "Studio")], Self.said).error == nil)
        #expect(await r.ask("setup-set", ["action": "undo"]).error?.code == .ownerOnly)
        now = try await shares(r); #expect(!now.on && now.macs.isEmpty)
        // The owner may take both back.
        #expect(await r.ask("setup-set", ["action": "undo"], as: Rig.app).error == nil)
        now = try await shares(r); #expect(now.macs == [Self.id])
    }

    /// The change itself cannot be written down, so all of it goes back, whichever way it went.
    @Test func aFailurePutsTheYesAndTheNoBack() async throws {
        let r = try await rig(); defer { r.done() }
        let full = "CREATE TRIGGER full BEFORE INSERT ON setup_history BEGIN SELECT RAISE(ABORT, 'full'); END"
        let was = await r.config
        try await r.ctx.db.run(full)
        #expect(await r.set(["macs.share_chats": true, "macs.others": mini(true)], as: Rig.app).error?.message.contains("Nothing was changed") == true)
        #expect(await r.config.peers == was.peers); #expect(await r.config.syncEnabled == was.syncEnabled)
        #expect(try await r.ctx.db.get(ChatConsent.switchKey) == "0"); #expect(try await ChatConsent(r.ctx.db).macs().isEmpty)
        #expect(r.w.acts.last { $0.hasPrefix("settling") } == "settling false")

        try await r.ctx.db.run("DROP TRIGGER full")
        #expect(await r.set(["macs.share_chats": true, "macs.others": mini(true)], as: Rig.app).error == nil)
        try await r.ctx.db.run(full)
        #expect(await r.set(["macs.share_chats": false, "macs.others": mini(false)], as: Rig.app).error != nil)
        let now = try await shares(r); #expect(now.on && now.macs == [Self.id])
    }
    /// The word for the others is a file. When it cannot be written, turning on fails and turning off does not.
    @Test func offWorksWhenTheOthersCannotBeTold() async throws {
        let r = try await rig(); defer { r.done() }
        r.b.all = ["sharing"]
        #expect(await r.set(["macs.share_chats": true], as: Rig.app).error != nil)
        #expect(try await !shares(r).on)
        r.b.all = []
        #expect(await r.set(["macs.share_chats": true], as: Rig.app).error == nil); #expect(try await shares(r).on)
        r.b.all = ["sharing"]
        let off = await r.set(["macs.share_chats": false], as: Rig.app)
        #expect(off.error == nil && off.outcome == .partial, "\(off.text)"); #expect(try await !shares(r).on)
    }
    @Test func theOlderCommandsCanOnlyTurnItOff() async throws {
        let r = try await rig(); defer { r.done() }
        #expect(await r.set(["macs.share_chats": true, "macs.others": mini(true)], as: Rig.app).error == nil)
        #expect(await r.ask("set", ["syncEnabled": false], as: Rig.app).error == nil)
        #expect(try await !shares(r).on); #expect(try await r.ctx.db.get(ChatConsent.switchKey) == "0")
        let on = await r.ask("set", ["syncEnabled": true, "syncMinutes": 9], as: Rig.app)
        #expect(on.error?.fix?.contains("macs.share_chats") == true); #expect(await r.config.syncMinutes != 9)
    }

    @Test func aMacThatWasRemovedIsAskedForAgain() async throws {
        let r = try await rig(); defer { r.done() }
        let both: [String: JSONValue] = ["macs.share_chats": true, "macs.others": mini(true)]
        #expect(await r.set(both, as: Rig.app).error == nil)
        #expect(await r.ask("peer-remove", ["id": "mini"], as: Rig.app).error == nil)
        #expect(try await shares(r).macs.isEmpty)
        try await r.ctx.config.update { $0.peers = [PeerSpec(id: "mini", title: "Mini", hosts: ["mini"], uuid: Self.id)] }
        #expect(try await shares(r).macs.isEmpty)

        #expect(await r.set(["macs.others": mini(true)], as: Rig.app).error == nil); #expect(try await shares(r).macs == [Self.id])
        #expect(await r.set(["macs.others": .array([])], as: Rig.app).error == nil); #expect(try await shares(r).macs.isEmpty)
        // Another Mac under the same name has no yes, whatever the list says.
        try await ChatConsent(r.ctx.db).add(Self.id)
        try await r.ctx.config.update { $0.peers = [PeerSpec(id: "mini", title: "Mini", hosts: ["mini"], syncChats: true, uuid: Self.other)] }
        guard case .array(let l)? = try await r.value("macs.others") else { Issue.record("no list"); return }
        #expect(l[0]["shareChats"] == false)
    }
    @Test func aMacWithoutAHardwareIDIsAskedFirst() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let was = await r.config
        r.b.all = ["id"]
        #expect(await r.set(["macs.others": mini(true)], as: Rig.app).error?.message.contains("Nothing was changed") == true)
        r.b.all = ["search"]
        #expect(await r.set(["macs.others": mini(true)], as: Rig.app).error != nil); #expect(await r.config.peers == was.peers)
        r.b.all = []
        #expect(await r.set(["macs.others": mini(true)], as: Rig.app).error == nil)
        let id = try #require(await r.config.peers[0].uuid); #expect(try await shares(r).macs == [id])
    }
    @Test func addingAMacSharesOnlyWhenThePersonSaysSo() async throws {
        let r = try await rig(); defer { r.done() }
        #expect(await r.ask("peer-add", ["title": "Air", "hosts": .array(["id.air"])], as: Rig.app).error == nil)
        #expect(try await shares(r).macs.isEmpty)
        #expect(await r.ask("peer-add", ["title": "Pad", "hosts": .array(["id.pad"]), "sync_chats": true], as: Rig.app).error == nil)
        let pad = try #require(await r.config.peers.first { $0.title == "Pad" }); #expect(pad.syncChats)
        #expect(try await shares(r).macs == [try #require(pad.uuid)])
        #expect(await r.ask("peer-add", ["title": "Test", "hosts": .array(["id.test"]), "sync_chats": true, "test_only": true], as: Rig.app).error == nil)
        #expect(try await shares(r).macs.count == 1)
    }
    @Test func theScheduleIsItsOwnChoice() async throws {
        let r = try await rig(); defer { r.done() }
        #expect(await r.set(["macs.share_every_min": 20]).error == nil); #expect(await r.config.syncMinutes == 20)
        #expect(await r.set(["macs.share_every_min": 0]).error != nil); #expect(await r.config.syncMinutes == 20)
        #expect(try await !shares(r).on)
    }

    // MARK: With the real engine
    /// Nothing answers here, so a permission can come only from what is asked of the engine itself.
    private struct NoLink: PeerTransport {
        private var none: LinkReply { .init(status: 255, out: "", err: "", timedOut: false) }
        func open(_ host: String, timeout: TimeInterval) async -> LinkReply { none }
        func run(_ host: String, _ command: [String], input: String?, timeout: TimeInterval) async -> LinkReply { none }
        func fetch(_ host: String, folder: String, files: [String], into: URL, timeout: TimeInterval) async -> LinkReply { none }
    }
    private struct Mac {
        let folder: URL, ctx: HelperContext, server: HelperServer, me: String
        init(_ name: String, _ me: String, other: String, _ uuid: String) async throws {
            self.me = me
            folder = URL(fileURLWithPath: "/tmp/ahc-" + UUID().uuidString.prefix(8))
            let home = folder.appending(path: "home")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            let c = try ConfigStore(url: folder.appending(path: "config.json"))
            // As an older version may have left it.
            try await c.update { $0.macID = name; $0.macTitle = name; $0.startedNew = nil; $0.syncEnabled = true; $0.peers = [PeerSpec(id: other, title: other, hosts: [other], syncChats: true, uuid: uuid)] }
            ctx = HelperContext(config: c, db: try Database(path: folder.appending(path: "h.sqlite").path))
            _ = try await SetupStore(ctx.db).recover(c)
            let engine = SyncEngine(ctx, transport: NoLink(), base: folder.appending(path: "base"), home: home.path, uuid: me), w = World()
            server = try await HelperServer(ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: engine, backup: FakeBackup(w: w), history: FakeHistory(w: w), proxy: FakeProxy(w: w)),
                                            socket: folder.appending(path: "s").path, facts: folder.appending(path: "facts.json"), peers: FakePeers(info: Rig.app))
        }
        func done() { server.stop(); try? FileManager.default.removeItem(at: folder) }
        func choose(_ v: [String: JSONValue]) async -> Answer {
            await server.router.answer(Request(id: "r_" + UUID().uuidString, verb: "setup-set", args: ["action": "set", "values": .object(v)], caller: Caller(agent: "owner", pid: 1)), peer: Rig.app)
        }
        /// The question another Mac asks over SSH before it lists or reads anything.
        func allows(_ recipient: String) async -> Bool {
            let a = await server.router.answer(Request(id: "r_" + UUID().uuidString, verb: "sync-permission", args: ["source": .string(me), "recipient": .string(recipient)], caller: Caller(agent: "agent-helper", pid: 70, viaPeer: "x")), peer: Rig.far)
            return a.error == nil && a.data != nil
        }
        func entry(_ on: Bool) async -> JSONValue {
            let p = await ctx.config.value.peers[0]
            return .array([.object(["id": .string(p.id), "title": .string(p.title), "hosts": .array(p.hosts.map(JSONValue.string)), "shareChats": .bool(on)])])
        }
    }
    @Test func eachMacAnswersOnlyForItsOwnYes() async throws {
        let a = try await Mac("desk", Self.id, other: "lap", Self.other); defer { a.done() }
        let b = try await Mac("lap", Self.other, other: "desk", Self.id); defer { b.done() }
        let third = "33333333-3333-4333-8333-333333333333"
        #expect(await !a.allows(Self.other)); #expect(await !b.allows(Self.id))      // old settings on both

        #expect(await a.choose(["macs.share_chats": true]).error == nil); #expect(await !a.allows(Self.other))      // on, with no Mac chosen
        #expect(await a.choose(["macs.others": await a.entry(true)]).error == nil)
        #expect(await a.allows(Self.other)); #expect(await !a.allows(third)); #expect(await !b.allows(Self.id))      // one yes of two

        #expect(await b.choose(["macs.others": await b.entry(true)]).error == nil); #expect(await !b.allows(Self.id))      // chosen, and still off
        #expect(await b.choose(["macs.share_chats": true]).error == nil); #expect(await b.allows(Self.id))

        // Taken back, for one Mac or for all. The very next question is refused.
        #expect(await a.choose(["macs.others": await a.entry(false)]).error == nil); #expect(await !a.allows(Self.other)); #expect(await b.allows(Self.id))
        #expect(await b.choose(["macs.share_chats": false]).error == nil); #expect(await !b.allows(Self.id))
        let facts = try Wire.decoder().decode(SharedFacts.self, from: Data(contentsOf: b.folder.appending(path: "base").appending(path: SharedFacts.file)))
        #expect(facts.chats == "off" && facts.with?.isEmpty != false)

        // Still off after a restart, with the choice of the Mac kept.
        _ = try await SetupStore(b.ctx.db).recover(b.ctx.config)
        #expect(await !b.allows(Self.id)); #expect(await b.ctx.config.value.peers[0].syncChats)
    }
}
