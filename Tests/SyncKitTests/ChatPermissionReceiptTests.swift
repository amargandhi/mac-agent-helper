import Foundation
import HelperCore
import Testing
@testable import SyncKit

/// Bench.share sets the simulated Mac's choices. A separate, identity-checked question can fail
/// even when the ordinary facts read works. The fake has no helper process or real hardware.
extension FakeLink: ChatPermissionLink {
    func confirmChats(_ host: String, _ request: Request, timeout: Double) async -> LinkReply {
        guard let source = request.args["source"]?.string, let recipient = request.args["recipient"]?.string else {
            return .init(status: 1, out: "", err: "", timedOut: false)
        }
        let script = MacProbe.onlyOn + "cat \(SharedFacts.folder)/\(SharedFacts.file)"
        let r = await run(host, ["/bin/sh", "-c", script, request.verb, source], input: nil, timeout: timeout)
        guard r.ok, let f = try? Wire.decoder().decode(SharedFacts.self, from: Data(r.out.utf8)) else { return r }
        let a: Answer
        if (f.chats == "on" || f.chats == "ask"), f.with?.contains(recipient) == true {
            let grant = ChatPermission(source: source, recipient: recipient, macID: f.macID, library: f.library,
                                       stores: f.chats == "ask" ? ChatStore.usual : f.stores)
            a = Answer(req: request.id, data: Wire.value(grant))
        } else {
            a = Answer(req: request.id, outcome: .notDone, error: Failure(.notYours, "Sharing is off."))
        }
        return .init(status: 0, out: String(decoding: Wire.bytes(a), as: UTF8.self), err: "", timedOut: false)
    }
}

extension Swapping: ChatPermissionLink {
    func confirmChats(_ host: String, _ request: Request, timeout: Double) async -> LinkReply {
        await link.confirmChats(host, request, timeout: timeout)
    }
}

@Suite struct ChatPermissionReceiptTests {
    @Test(arguments: [false, true])
    func savedYesCannotAuthoriseEitherWriterWhenTheHelperIsSilent(_ force: Bool) async throws {
        let b = try await Bench(); defer { b.done() }
        try b.share { $0.names = ["claude/1": .init(name: "Work", at: Date())] }
        for home in [b.home, b.peerHome] { try b.write("one\n", b.chat("a.jsonl", on: home)) }
        try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "mini", title: "Mini"))))
        b.link.beforeRun = { _, command in
            command.contains("sync-permission") ? .init(status: 255, out: "", err: "", timedOut: true) : nil
        }
        let asks = Asks(base: b.base), id = UUID().uuidString.lowercased()
        if force { try b.write("", asks.folder.appending(path: id + ".ask")) }
        let s = try await b.engine.sync(force: force) { _ in }
        if force {
            let result = try Wire.decoder().decode(Asks.Part.self, from: Data(contentsOf: asks.folder.appending(path: id + ".json")))
            #expect(result.error != nil && result.files == 0)
        }
        #expect(await b.context.config.value.accountNames["claude/1"] == "Work")
        #expect(s.perPeer.count == 2 && s.perPeer.allSatisfy { $0.error != nil && $0.lastSynced == nil })
        #expect(!b.link.commands.contains { $0.contains(Copier.listScript) })
        #expect(b.read(b.copy("a.jsonl", of: "pro")) == nil)
        #expect(try await b.context.db.get("sync.agreed." + FakeLink.uuid(b.peerHome)) == nil)
        #expect(try await b.context.db.get("sync.copied") == nil)
    }

    @Test func anAnswerForAnotherRequestCannotAuthoriseAForcedCopy() async throws {
        let b = try await Bench(); defer { b.done() }
        try b.share(chats: "ask", stores: [])
        try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "mini", title: "Mini"))))
        for home in [b.home, b.peerHome] { try b.write("one", b.chat("a.jsonl", on: home)) }
        let grant = ChatPermission(source: FakeLink.uuid(b.peerHome), recipient: FakeLink.uuid(b.home),
                                   macID: "mini", library: nil, stores: ChatStore.usual)
        let old = Answer(req: "r_previous", data: Wire.value(grant))
        let reply = String(decoding: try Wire.encoder().encode(old), as: UTF8.self)
        b.link.beforeRun = { _, command in
            command.contains("sync-permission") ? .init(status: 0, out: reply, err: "", timedOut: false) : nil
        }
        let s = try await b.engine.sync(force: true) { _ in }
        #expect(b.link.commands.contains { $0.contains("sync-permission") })
        #expect(s.perPeer.count == 2 && s.perPeer.allSatisfy { $0.lastSynced == nil && $0.error != nil })
        #expect(b.link.commands.contains { $0.contains(Copier.listScript) } == false)
        #expect(b.read(b.copy("a.jsonl", of: "pro")) == nil)
        #expect(b.read(b.copy("a.jsonl", of: "mini")) == nil)
    }

    @Test func aChangeOfLibraryBeforeTheLiveAnswerBlocksBothWriters() async throws {
        let b = try await Bench(); defer { b.done() }
        try b.write("mine", b.chat("a.jsonl", on: b.home))
        var changed = SharedFacts(macID: "mini", title: "Mini", names: [:], labels: [:], library: "elsewhere", stores: ChatStore.usual)
        changed.chats = "on"; changed.with = [FakeLink.uuid(b.home)]
        let reply = String(decoding: Wire.bytes(changed), as: UTF8.self)
        b.link.beforeRun = { _, command in
            command.contains("sync-permission") ? .init(status: 0, out: reply, err: "", timedOut: false) : nil
        }
        let s = try await b.engine.sync(force: true) { _ in }
        #expect(s.perPeer.allSatisfy { $0.lastSynced == nil && $0.error != nil })
        #expect(!b.link.commands.contains { $0.contains(Copier.listScript) })
        #expect(b.read(b.copy("a.jsonl", of: "pro")) == nil)
    }

    @Test func onlyTheLiveAnswerContainsExtraStoresAndItHonoursRevocation() async throws {
        let b = try await Bench(library: false); defer { b.done() }
        let extra = b.home.appending(path: "private-path-canary").path
        try await b.context.config.update { $0.extraClaudeConfigDirs = [extra] }
        let facts = FactStore(context: b.context, base: b.base)
        for mode in ["off", "on", "away"] {
            try await facts.publish(library: nil, chats: mode, with: [FakeLink.uuid(b.peerHome)])
            let saved = try #require(b.read(b.base.appending(path: SharedFacts.file)))
            #expect(!saved.contains("private-path-canary"))
            let f = try Wire.decoder().decode(SharedFacts.self, from: Data(saved.utf8))
            #expect(f.stores.isEmpty)
            #expect(f.chats == (mode == "on" ? "ask" : mode))
        }
        let args: [String: JSONValue] = ["source": .string(FakeLink.uuid(b.home)), "recipient": .string(FakeLink.uuid(b.peerHome))]
        // Exercise the same protocol dispatch as Router, including the engine's consent checks.
        let service: any SyncService = b.engine
        let data = try await service.chatPermission(args)
        let yes = try Wire.decode(ChatPermission.self, from: data)
        #expect(yes.stores.contains { $0.path == extra + "/projects" })
        #expect(yes.source == FakeLink.uuid(b.home) && yes.recipient == FakeLink.uuid(b.peerHome))
        for field in ["source", "recipient"] {
            var wrong = args
            wrong[field] = .string(UUID().uuidString)
            await #expect(throws: Failure.self) { try await service.chatPermission(wrong) }
        }
        try await b.context.config.update { $0.peers[0].syncChats = false }
        await #expect(throws: Failure.self) { try await service.chatPermission(args) }
        try await b.context.config.update { $0.peers[0].syncChats = true; $0.syncEnabled = false }
        await #expect(throws: Failure.self) { try await service.chatPermission(args) }
        try await b.context.config.update { $0.syncEnabled = true }
        try await b.engine.setCopiesChats(false)
        await #expect(throws: Failure.self) { try await service.chatPermission(args) }
    }

    /// What the peer gate on this Mac is told for each chat command: the folders, only while the owner shares with that Mac here.
    @Test func theGateGetsTheFoldersOnlyWhileThisMacSharesWithThatMac() async throws {
        let b = try await Bench(library: false); defer { b.done() }
        let peer = FakeLink.uuid(b.peerHome), service: any SyncService = b.engine
        try await ChatConsent(b.context.db).add(peer)
        let yes = try Wire.decode(GateShares.self, from: try await service.gateShares(["mac": .string(peer.lowercased())]))
        let c = await b.context.config.value
        #expect(!yes.stores.isEmpty && yes.stores.map(\.id) == ChatStore.all(c).map(\.id))
        for bad: JSONValue in [.string(UUID().uuidString), .string("x"), .null] { await #expect(throws: Failure.self) { try await service.gateShares(["mac": bad]) } }
        await #expect(throws: Failure.self) { try await service.gateShares([:]) }
        // The yes kept here goes: nothing, even with the Mac still ticked in the settings.
        try await ChatConsent(b.context.db).remove(peer)
        await #expect(throws: Failure.self) { try await service.gateShares(["mac": .string(peer)]) }
        try await ChatConsent(b.context.db).add(peer)
        try await b.context.config.update { $0.peers[0].syncChats = false }
        await #expect(throws: Failure.self) { try await service.gateShares(["mac": .string(peer)]) }
        try await b.context.config.update { $0.peers[0].syncChats = true }
        _ = try await service.gateShares(["mac": .string(peer)])
        try await b.engine.setCopiesChats(false)
        await #expect(throws: Failure.self) { try await service.gateShares(["mac": .string(peer)]) }
    }

    @Test func hourlyRewritesKeepTheLastVerifiedReceiptUntilAFullCopy() async throws {
        let b = try await Bench(); defer { b.done() }
        try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "mini", title: "Mini"))))
        for home in [b.home, b.peerHome] { try b.write("one", b.chat("state.pb", on: home)) }
        let first = try await b.engine.sync(force: false) { _ in }
        let saved = try #require(try await b.context.db.get("sync.copied"))
        #expect(first.perPeer.count == 2 && first.perPeer.allSatisfy { $0.lastSynced != nil && $0.error == nil })
        for home in [b.home, b.peerHome] { try b.write("replacement", b.chat("state.pb", on: home)) }
        let pending = try await b.engine.sync(force: false) { _ in }
        for row in pending.perPeer {
            #expect(row.lastSynced == first.perPeer.first { $0.id == row.id }?.lastSynced)
            #expect(row.error?.contains("hourly copy") == true)
            #expect(b.read(b.copy("state.pb", of: row.id)) == "one")
        }
        #expect(try await b.context.db.get("sync.copied") == saved)
        let facts = try Wire.decoder().decode(SharedFacts.self, from: Data(contentsOf: b.base.appending(path: SharedFacts.file)))
        #expect(try facts.copied == Wire.decoder().decode(SharedFacts.Copied.self, from: Data(saved.utf8)))
        #expect(!pending.message.contains("No new chat files"))
        let full = try await b.engine.sync(force: true) { _ in }
        for row in full.perPeer {
            #expect(row.error == nil && row.filesMoved == 1)
            #expect(b.read(b.copy("state.pb", of: row.id)) == "replacement")
        }
    }

    @Test(arguments: [".library-id", "pro/.written-by"])
    func replacedMarkerCannotConfirmAWriter(_ marker: String) async throws {
        let b = try await Bench(); defer { b.done() }
        let folder = b.drive.appending(path: "chats"), device = try #require(Library.device(b.drive.path))
        let lib = Library(id: "first", folder: folder, root: b.drive, floor: 0, onInternalDisk: false, device: device)
        try b.write("first", folder.appending(path: ".library-id"))
        let writer = try lib.claim("pro")
        try lib.verifyClaim(writer)
        try b.write("changed", folder.appending(path: marker))
        #expect(throws: Stopped.self) { try lib.verifyClaim(writer) }
    }

    @Test func exclusionsDoNotBlockCompletionButWaitingDoes() {
        var tally = Tally()
        tally.left.links = 1
        tally.left.logins = 1
        tally.left.databases = 1
        #expect(tally.incomplete == nil)
        tally.left.waiting = 1
        #expect(tally.incomplete != nil)
    }
}
