import Foundation
import HelperCore
import Testing
@testable import SyncKit

/// What `SyncEngine` notes about another Mac's copied chats, so that they can be searched while it is away. Never a permission by itself.
@Suite struct AwayNoteTests {
    private func note(_ b: Bench) async throws -> SharedChatFolder? {
        try await b.context.db.get("sync.shared." + FakeLink.uuid(b.peerHome).uppercased()).flatMap { try Wire.decoder().decode(SharedChatFolder.self, from: Data($0.utf8)) }
    }
    private func ready() async throws -> Bench {
        let b = try await Bench(); try b.write("theirs\n", b.chat("a.jsonl", on: b.peerHome)); try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "mini", title: "Mini")))); try b.share(); return b
    }
    @Test func aWholeCopyIsNotedAndSilenceKeepsTheNote() async throws {
        let b = try await ready(); defer { b.done() }; #expect(try await note(b) == nil)
        let s = try await b.engine.sync(force: false) { _ in }, n = try #require(try await note(b), "\(s)")
        #expect(n.folder == "mini-copied-by-pro" && n.root == "r" && !n.library.isEmpty && n.at.timeIntervalSinceNow > -300, "\(n)")
        #expect(FileManager.default.fileExists(atPath: b.drive.appending(path: "chats/\(n.folder)").path))
        b.link.beforeRun = { _, _ in .init(status: 255, out: "", err: "", timedOut: true) }
        let again = try await b.engine.sync(force: false) { _ in }
        #expect(try await b.context.db.get("sync.agreed." + FakeLink.uuid(b.peerHome)) == nil, "\(again)"); #expect(try await note(b) == n, "it is away, and that is when its copy is wanted")
    }
    @Test func aBrokenCopyIsNotNoted() async throws {
        let b = try await ready(); defer { b.done() }; b.link.damage = true
        let s = try await b.engine.sync(force: false) { _ in }; #expect(s.perPeer.first { $0.id == "mini" }?.error != nil); #expect(try await note(b) == nil, "\(s)")
    }
    @Test(arguments: ["there", "here", "switch", "list"]) func aNoTakesTheNoteAway(_ who: String) async throws {
        let b = try await ready(); defer { b.done() }; _ = try await b.engine.sync(force: false) { _ in }; try #require(try await note(b) != nil)
        switch who {
        case "there": try b.share { $0.chats = "off"; $0.with = [] }; _ = try await b.engine.sync(force: false) { _ in }
        case "here": try await b.context.config.update { $0.peers[0].syncChats = false }; _ = await b.engine.status()
        case "switch": try await b.engine.setCopiesChats(false)
        default: _ = try await b.engine.removePeer("mini")
        }
        #expect(try await note(b) == nil)
    }
    /// Both Macs use one library, so each writes its own chats and says which folder that is.
    @Test(arguments: [true, false]) func aMacWithTheSameLibraryNamesItsOwnFolder(_ says: Bool) async throws {
        let b = try await ready(); defer { b.done() }; _ = try await b.engine.sync(force: false) { _ in }; let id = try #require(try await note(b)?.library)
        try await SharedChats(b.context.db).forget(FakeLink.uuid(b.peerHome)); let at = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 30).rounded())
        try b.share(library: id) { $0.copied = .init(library: id, at: at, folder: says ? "mini" : nil) }
        let s = try await b.engine.sync(force: false) { _ in }, n = try await note(b)
        #expect(says ? n?.folder == "mini" && n?.at == at : n == nil, "\(String(describing: n)) \(s)")
        let own = try Wire.decoder().decode(SharedFacts.self, from: Data(contentsOf: b.base.appending(path: SharedFacts.file))); #expect(own.copied?.folder == "pro")
    }
    @Test func aFolderNameThatLeadsElsewhereIsNotNoted() async throws {
        let b = try await ready(); defer { b.done() }; _ = try await b.engine.sync(force: false) { _ in }; let id = try #require(try await note(b)?.library)
        try await SharedChats(b.context.db).forget(FakeLink.uuid(b.peerHome))
        for bad in ["../../home", "a/b", ".incoming", "~"] {
            try b.share(library: id) { $0.copied = .init(library: id, at: Date().addingTimeInterval(-30), folder: bad) }; _ = try await b.engine.sync(force: false) { _ in }
            if bad != "~" { #expect(try await note(b) == nil, "\(bad)") }
        }
    }
}
