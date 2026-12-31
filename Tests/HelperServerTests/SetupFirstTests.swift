import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// The first set-up of a new Mac, made by an agent from start to end, and the question it can read off the screen.
@Suite struct SetupFirstTests {
    private let said: [String: JSONValue] = ["owner_said": "Set this Mac up for me"]
    private func shows(_ r: SetupRig, _ w: JSONValue, as p: PeerInfo = Rig.app) async -> Answer { await r.ask("setup", ["window": w], as: p) }

    @Test func anAgentCanFinishIt() async throws {
        let r = try await SetupRig(new: true); defer { r.done() }; let first = try await r.report()
        #expect(first.access.level == "tasks" && first.fields.first { $0.id == "awake.mode" }?.mayChange == true && first.fields.first { $0.id == "awake.mode" }?.needsWords == true)
        #expect(await r.ask("setup").text.contains("MacAgentHelper setup guide"))
        #expect(await r.set(["awake.mode": "on"]).error?.fix?.contains("--owner-said") == true); #expect(await r.config.awakeMode != .on)       // not without the owner's words
        let a = await r.set(["awake.mode": "on", "prices.auto": false, "history.every_h": 12], said); #expect(a.error == nil, "\(a.error?.message ?? "")"); #expect(await r.config.awakeMode == .on)
        #expect(await r.ask("setup-set", ["action": "undo"]).error == nil); #expect(await r.config.awakeMode != .on)       // its own change, back again
        #expect(await r.set(["awake.mode": "on"], said).error == nil)
        let done = await r.ask("setup-set", ["action": "done"]); #expect(done.error == nil, "\(done.error?.message ?? "")"); #expect(await r.config.setupDone)
        // Finished: from here on only the level counts, whatever the agent says.
        #expect(await r.set(["awake.mode": "off"], said).error?.code == .ownerOnly); #expect(await r.config.awakeMode == .on); #expect(try await r.report().access.level == "tasks")
    }
    /// What only a person can do stays theirs, and so does this Mac once a person has chosen anything.
    @Test func itGoesNoFurther() async throws {
        let r = try await SetupRig(new: true); defer { r.done() }; let was = Wire.value(await r.config)
        for v: [String: JSONValue] in [["access.level": "manage"], ["notify.on": true], ["history.keep_days": 30], ["vpn.if_down": "direct"]] { #expect(await r.set(v, said).error?.code == .ownerOnly, "\(v)") }
        #expect(await r.set(["awake.mode": "on"], said, as: Rig.far, via: "mini").error != nil); #expect(await r.ask("setup-set", ["action": "done"]).error == nil)
        #expect(Wire.value(await r.config) == was)       // done without a choice of its own finishes nothing
        #expect(await r.set(["prices.auto": false], as: Rig.app).error == nil); #expect(await r.set(["awake.mode": "on"], said).error?.code == .ownerOnly)
        let old = try await SetupRig(); defer { old.done() }; #expect(await old.set(["awake.mode": "on"], said).error?.code == .ownerOnly)       // in use before there was a set-up
    }
    /// Someone who came in over SSH is not at this Mac, also when the request does not say so. The kernel does.
    @Test func overSSHNobodyPassesOnWords() async throws {
        let ssh: [PeerInfo] = [PeerInfo(pid: 51, agent: "claude", agentPid: 41, overSSH: true), Rig.far]
        let r = try await SetupRig(new: true); defer { r.done() }; let was = Wire.value(await r.config)
        for p in ssh {
            #expect(await r.set(["awake.mode": "on"], said, as: p).error?.code == .ownerOnly); #expect(await r.ask("peer-discover", said, as: p).error?.code == .ownerOnly)
            let f = try Wire.decode(SetupReport.self, from: #require(await r.ask("setup", as: p).data)).fields; #expect(f.first { $0.id == "awake.mode" }?.mayChange == false)
            #expect(await !r.ask("setup", as: p).text.contains("This Mac is new"))
        }
        #expect(Wire.value(await r.config) == was)
        // What was chosen at the Mac is not undone or ended from afar, by the same agent and run.
        #expect(await r.set(["awake.mode": "on"], said).error == nil); #expect(await r.ask("setup-set", ["action": "undo"], as: ssh[0]).error != nil); #expect(await r.config.awakeMode == .on)
        _ = await r.ask("setup-set", ["action": "done"], as: ssh[0]); #expect(await !r.config.setupDone); _ = await r.ask("setup-set", ["action": "done"]); #expect(await r.config.setupDone)
        // The same on a Mac in use, at the level that takes words. What needs none still works.
        let old = try await SetupRig(.manage); defer { old.done() }; let mini: JSONValue = .array(["mini"])
        for p in ssh {
            #expect(await old.set(["macs.others": mini], said, as: p).error?.code == .ownerOnly); #expect(await old.ask("peer-discover", said, as: p).error?.code == .ownerOnly)
            #expect(await old.ask("install", said.merging(["on": "mini"]) { $1 }, as: p).error?.code == .ownerOnly); #expect(await old.set(["prices.auto": false], as: p).error == nil)
        }
        #expect(await old.set(["macs.others": mini], said).error == nil)
    }
    /// Shared chats cannot be called back, so on a new Mac a person clicks for it. An agent can suggest it, and turn it off.
    @Test func sharingChatsNeedsAClick() async throws {
        let r = try await SetupRig(new: true); defer { r.done() }; let was = Wire.value(await r.config)
        let air: JSONValue = .array([.object(["title": "Air", "hosts": .array(["air"]), "shareChats": true])])
        for v: [String: JSONValue] in [["macs.share_chats": true], ["macs.share_chats": "on"], ["macs.others": air]] {
            let a = await r.set(v, said); #expect(a.error?.code == .ownerOnly && a.error?.fix?.contains("--ask") == true, "\(v) \(a.text)")
        }
        #expect(Wire.value(await r.config) == was); let f = try #require(try await r.report().fields.first { $0.id == "macs.share_chats" }); #expect(!f.mayChange && f.level == "person")
        #expect(await r.ask("setup").text.contains("sharing chats between Macs")); #expect(await r.ask("setup", ["field": "macs.share_chats"]).text.contains("Only the owner turns it on"))
        #expect(await r.set(["macs.others": .array([.object(["title": "Air", "hosts": .array(["air"])])])], said).error == nil); #expect(await r.config.peers.map(\.syncChats) == [false])
        let q = await r.ask("setup-set", ["action": "ask", "values": .object(["macs.share_chats": true])].merging(said) { $1 }); #expect(q.outcome == .partial); #expect(await !r.config.syncEnabled)
        #expect(await r.ask("setup-set", ["action": "approve", "id": q.data?["id"] ?? .null], as: Rig.app).error == nil); #expect(await r.config.syncEnabled)
    }
    /// How many chats there are, and from when, on this Mac and on the others that say so. Nothing is said before any were read.
    @Test func whatWasFoundIsCounted() async throws {
        let r = try await SetupRig(new: true); defer { r.done() }; #expect(try await r.report().chats == nil)
        try await r.ctx.db.run("CREATE TABLE IF NOT EXISTS history_runs(id TEXT PRIMARY KEY, started REAL)"); for (i, t) in [1_790_000_000.0, 1_780_000_000].enumerated() { try await r.ctx.db.run("INSERT INTO history_runs(id,started) VALUES(?,?)", [.text("c\(i)"), .real(t)]) }
        #expect(try await r.report().chats == nil)       // not counted at every reading
        let d = SetupDesk(), c = await d.chats(r.ctx.db); #expect(c == ChatsFound(count: 2, oldest: Date(timeIntervalSince1970: 1_780_000_000)))
        await r.server.hub.desk.shows(SetupWindow(.start)); _ = await r.server.hub.desk.chats(r.ctx.db, now: Date().addingTimeInterval(11))
        #expect(try await r.report().chats?["pro"]?.count == 2); #expect(await r.ask("setup").text.contains("Read on \"Pro\": 2 chats, the oldest from 2026-")); await r.server.router.refreshSetup(); #expect(await r.server.hub.fleet().macs[0].setup?.chats?.count == 2)
    }
    /// Found in review: set-up finished another way (an agent's `setup.done`) is said in the glance, so the panel and the saving lines stop saying it was left.
    @Test func finishedAnotherWayIsInTheGlance() async throws {
        let r = try await SetupRig(new: true); defer { r.done() }
        await r.server.router.refreshSetup(); #expect(await r.server.hub.fleet().macs[0].setup?.done == false)
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["setup.done": true])], as: Rig.app).error == nil)
        await r.server.router.refreshSetup(); #expect(await r.server.hub.fleet().macs[0].setup?.done == true)
    }
    @Test func theQuestionOnTheScreenCanBeRead() async throws {
        let r = try await SetupRig(new: true); defer { r.done() }; let w = SetupWindow(.ask, group: "history", number: 2, count: 4)
        #expect(await !r.ask("setup", ["status": true]).text.contains("On the screen")); #expect(await shows(r, Wire.value(w), as: Rig.agent).error?.code == .ownerOnly)
        #expect(await shows(r, Wire.value(w)).error == nil); #expect(try await r.report().window == w)
        let s = await r.ask("setup", ["status": true]); #expect(s.text.contains("question 2 of 4, Agent history") && s.text.contains("history.place") && s.data?["window"]?["group"] == "history", "\(s.text)")
        // It is answered with the same fields, and the window reads them back.
        #expect(await r.set(["history.every_h": 12], said).error == nil); let f = try await r.report().fields.first { $0.id == "history.every_h" }; #expect(f?.value == 12 && f?.by == .agent && f?.byName == "claude")
        #expect(await shows(r, .null).error == nil); #expect(try await r.report().window == nil)
        #expect(await shows(r, Wire.value(SetupWindow(.start, pid: 99_999_999))).error == nil); #expect(try await r.report().window == nil)       // the app that said so has gone
    }
}
