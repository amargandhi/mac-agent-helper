import Foundation
import Synchronization
import Testing
@testable import HelperServer
import HelperCore

/// Adding, testing and removing a Mac by its verbs.
@Suite struct PeerVerbTests {
    @Test func aMacIsRemovedAtOnceAndNeverFromUnderTheVPN() async throws {
        let r = try await Rig(); defer { r.done() }
        try await r.ctx.config.update { $0.peers = [PeerSpec(id: "air", title: "Air", hosts: ["air"]), PeerSpec(id: "mini", title: "Mini", hosts: ["mini"])]; $0.proxy.kind = "ssh"; $0.proxy.endpoint = "air" }
        r.w.peers = [OtherMacTests.third("h", "n")]; await r.fill()
        #expect(await r.ask("peer-remove", ["id": "air"], as: Rig.app).error?.code == .notMet); #expect(!r.w.acts.contains("remove air"))
        #expect(await r.ask("setup-set", ["action": "set", "values": .object(["macs.others": "mini"])], as: Rig.app).error?.code == .notMet)
        try await r.ctx.config.update { $0.proxy.endpoint = "mini" }; r.w.snapshotDelay = 5; let t = Date()
        #expect(await r.ask("peer-remove", ["id": "air"], as: Rig.app).error == nil); #expect(Date().timeIntervalSince(t) < 2 && r.w.acts.contains("remove air")); #expect(await r.hub.peers.value?.isEmpty == true)
    }
    @Test func testingAMacSavesNothing() async throws {
        let r = try await Rig(); defer { r.done() }
        try await r.ctx.config.update { $0.peers = [PeerSpec(id: "mini", title: "Mini", hosts: ["mini.local", "mini-vpn"])] }
        let t = await r.ask("peer-add", ["id": "mini", "test_only": true], as: Rig.app); #expect(t.error == nil && t.text.contains("Nothing was changed")); #expect(r.w.acts.last == "add mini.local,mini-vpn mini false"); #expect(try Wire.decode(PeerCheck.self, from: #require(t.data)).peer.id == "mini")
        _ = await r.ask("peer-add", ["title": "Air", "hosts": .array(["air"])], as: Rig.app); #expect(r.w.acts.contains("add air new true"))
    }
    @Test func aQuestionFromAnotherMacIsAnsweredFromThisOne() async throws {
        let (a, b) = try await TwoMacTests.pair(); defer { a.w.link = nil; b.w.link = nil; a.done(); b.done() }
        let sent = Mutex([String]()); b.w.link = { r in sent.withLock { $0.append(r.verb) }; return Answer(req: r.id, data: .array([])) }
        for v in ["changes", "switch"] { _ = await a.ask(v, ["on": "mini"]) }; #expect(sent.withLock { $0 }.isEmpty)
        _ = await b.ask("changes"); #expect(sent.withLock { $0 } == ["changes"])
    }

    /// The sync tells the other Macs when it is asked how it is, so that is done after every change to who shares.
    @Test func aChangeToSharingIsToldAtOnce() async throws {
        let r = try await Rig(); defer { r.done() }; try await r.ctx.config.update { $0.peers = [PeerSpec(id: "mini", title: "Mini", hosts: ["mini"])] }
        func told(_ verb: String, _ args: [String: JSONValue]) async throws -> Bool {
            let n = r.w.syncReads; #expect(await r.ask(verb, args, as: Rig.app).error == nil); for _ in 0..<100 where r.w.syncReads == n { try await Task.sleep(for: .milliseconds(20)) }; return r.w.syncReads > n
        }
        #expect(try await told("peer-add", ["id": "mini", "sync_chats": false])); #expect(try await told("set", ["syncEnabled": false])); #expect(try await told("peer-remove", ["id": "mini"]))
    }
    /// What is kept of a sync is what the sync itself said, not a count of files.
    @Test func aSyncThatLeftSomethingOutSaysSo() async throws {
        let r = try await Rig(); defer { r.done() }
        func one(_ e: String?) -> SyncStatus.PeerSync { .init(id: "mini", reachable: true, route: "mini", lastSynced: nil, filesMoved: 2, bytesMoved: 1, conflicts: 0, error: e) }
        for (e, m, want) in [("full", "Synced fully with 0 of 1 Macs. The drive is full.", "Sync ended incomplete. Synced fully with 0 of 1 Macs. The drive is full."), (nil, "Synced with 1 Mac. 2 chat files copied.", "Sync ended. Synced with 1 Mac. 2 chat files copied.")] as [(String?, String, String)] {
            r.w.syncState = SyncStatus(running: false, lastStarted: nil, lastFinished: nil, lastForced: nil, perPeer: [one(e)], message: m); await r.server.router.runSync(force: true)
            #expect(try await r.ctx.db.events(from: .distantPast).contains { $0.text == want })
        }
    }
    // access 1
    @Test func oneYesDeletesOneOriginal() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.kept = "/x/new.original"
        func delete(_ path: JSONValue?) async -> Answer { var a: [String: JSONValue] = ["store": "claude-projects"]; a["path"] = path; return await r.ask("storage-delete-original", a, as: Rig.app) }
        let which = await delete(nil); #expect(which.error?.code == .usage && which.text.contains("/x/new.original"))
        for p in ["", .null, 3] as [JSONValue] { let a = await delete(p); #expect(a.error?.code == .usage && a.text.contains("Nothing was deleted")) }
        #expect(await delete("/x/old.original").error?.code == .notMet); #expect(!r.w.acts.contains("delete"))     // a yes for the one before
        // The list is out of date or cannot say: still nothing.
        r.w.kept = nil; #expect(await delete(nil).error?.code == .usage); r.w.kept = "/x/new.original"
        #expect(await delete("/x/new.original").error == nil); #expect(r.w.acts.filter { $0 == "delete" } == ["delete"])
    }
}
