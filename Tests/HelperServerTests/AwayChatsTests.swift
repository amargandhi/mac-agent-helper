import Foundation
import Testing
@testable import HelperCore
@testable import HelperServer

/// `history before` while another Mac is away: what that Mac shared is looked through instead, and the answer says so.
struct AwayChatsTests {
    final class Shared: SharedChatSearching, @unchecked Sendable {
        var found: SharedFound?, asked: [String] = [], looks = 0, settled = 0; private let lock = NSLock()
        init(_ f: SharedFound?) { found = f }
        func index(deadline: TimeInterval) async -> Bool { lock.withLock { looks += 1 }; return true }
        func past(_ words: String, of peer: String, project: String?, skip: String?, limit: Int) async throws -> SharedFound? { lock.withLock { asked.append(peer) }; return found }
        func settle() async { lock.withLock { settled += 1 } }
    }
    static let day = Date(timeIntervalSince1970: 1_790_000_000)
    static func copy(_ chats: [PastChat], all: Bool = true) -> SharedFound { SharedFound(chats: chats, at: day, root: "Studio SSD", isComplete: all) }
    static func rig(_ here: [PastChat], _ shared: Shared, _ far: @escaping @Sendable (Request) async -> Answer) async throws -> Rig {
        let r = try await Rig(history: PastWorkTests.Index("pro", here), shared: shared); r.w.link = far; await r.fill()
        r.server.router.factPlace.source = MadeUp([]); return r
    }
    static let away: @Sendable (Request) async -> Answer = { Answer(req: $0.id, outcome: .notDone, error: Failure(.peerDown, "no")) }

    @Test func whatAnAwayMacSharedIsFoundWithItsAge() async throws {
        let shared = Shared(Self.copy([PastWorkTests.chat("mini", "far", 3), PastWorkTests.chat("mini", "both", 2)]))
        let r = try await Self.rig([PastWorkTests.chat("pro", "both", 2)], shared, Self.away); defer { r.done() }
        let a = await r.ask("before", ["q": "signing fails over ssh"]), v = try Wire.decode(PastAnswer.self, from: #require(a.data))
        #expect(a.outcome == .partial && v.chats.map(\.id) == ["mini/far", "pro/both"], "\(a)")
        #expect(v.chats[0].sharedAt == Self.day && v.chats[1].sharedAt == nil && v.notSearched.map(\.id) == ["mini"])
        #expect(v.copies == [.init(id: "mini", title: "Mini", at: Self.day, isComplete: true)])
        #expect(a.text.contains("Mini did not answer. Its shared chats, copied \(Say.clock(Self.day)), were searched instead.") && a.text.contains("from its shared copy of") && !a.text.contains("so its chats are not in this"), "\(a.text)")
    }
    @Test func aMacThatAnswersIsNotLookedForInItsCopy() async throws {
        let shared = Shared(Self.copy([PastWorkTests.chat("mini", "old", 3)]))
        let r = try await Self.rig([], shared) { q in var c = PastWorkTests.chat("mini", "new", 3); c.sharedAt = Self.day; return Answer(req: q.id, text: "", data: Wire.value(PastAnswer(chats: [c]))) }; defer { r.done() }
        let a = await r.ask("before", ["q": "signing"]), v = try Wire.decode(PastAnswer.self, from: #require(a.data))
        #expect(shared.asked.isEmpty && v.chats.map(\.run) == ["new"] && v.copies == nil && a.outcome == .complete)
        #expect(v.chats[0].sharedAt == nil, "only this Mac says that something came from a copy")
    }
    @Test func anotherMacsQuestionIsAnsweredFromThisMacAlone() async throws {
        let shared = Shared(Self.copy([PastWorkTests.chat("mini", "far", 3)])), r = try await Self.rig([], shared, Self.away); defer { r.done() }
        let a = await r.ask("before", ["q": "signing"], as: Rig.far, via: "air")
        #expect(shared.asked.isEmpty && !a.text.contains("Fix signing"), "\(a.text)")
    }
    @Test func withoutASharedCopyNothingChanges() async throws {
        let shared = Shared(nil), r = try await Self.rig([], shared, Self.away); defer { r.done() }
        let a = await r.ask("before", ["q": "signing"]), v = try Wire.decode(PastAnswer.self, from: #require(a.data))
        #expect(shared.asked == ["mini"] && v.copies == nil && a.text.contains("Mini did not answer, so its chats are not in this."), "\(a.text)")
    }
    @Test func aCopyThatIsNotReadToTheEndSaysSo() async throws {
        let r = try await Self.rig([], Shared(Self.copy([], all: false)), Self.away); defer { r.done() }
        let a = await r.ask("before", ["q": "signing"]); #expect(a.outcome == .partial && a.text.contains("Not all of them are ready to search yet, and anything newer is not included.") && a.text.contains("on the Macs that were searched"), "\(a.text)")
    }
    /// Whatever stands in a shared copy, it cannot name a command, another Mac or a login.
    @Test func wordsFromACopyAreCleaned() async throws {
        var evil = PastWorkTests.chat("pro", "far\u{1b}[2J", 3, "Write to person@example.com"); evil.id = "x; rm"; evil.saved = "v; rm"; evil.gone = true
        let r = try await Self.rig([], Shared(Self.copy([evil])), Self.away); defer { r.done() }
        let v = try Wire.decode(PastAnswer.self, from: #require(await r.ask("before", ["q": "signing"]).data)), c = try #require(v.chats.first)
        #expect(c.mac == "mini" && c.id.hasPrefix("mini/far") && !c.id.contains("\u{1b}") && c.title == "Untitled" && c.saved == nil, "\(c)")
    }
    /// A no is acted on at every beat. Reading waits while the Mac is overloaded.
    @Test func readsInTheBackgroundAndMakesWay() async throws {
        let shared = Shared(nil), r = try await Self.rig([], shared, Self.away); defer { r.done() }
        let s = Scheduler(hub: r.hub, router: r.server.router, services: r.services, facts: r.folder.appending(path: "f.json"))
        #expect(await s.readShared() == .well && shared.looks == 1)
        r.w.load = 100; await r.hub.refreshHost(); try #require(await Scheduler.isHeavy(r.hub)); #expect(await s.readShared() == .skipped && shared.looks == 1 && shared.settled == 1)
    }
    @Test func olderAndNewerAnswersReadEachOther() throws {
        var a = PastAnswer(chats: [PastWorkTests.chat("mini", "far", 1)], notSearched: [.init(id: "mini", title: "Mini", why: "did not answer")]); a.copies = [.init(id: "mini", title: "Mini", at: Self.day, isComplete: false)]
        var o = try #require(JSONSerialization.jsonObject(with: Wire.encoder().encode(a)) as? [String: Any]); #expect(o["copies"] != nil); o["copies"] = nil
        let old = try Wire.decoder().decode(PastAnswer.self, from: JSONSerialization.data(withJSONObject: o)); #expect(old.copies == nil && old.notSearched.count == 1)
    }
    /// Taking the app away takes the search files along, and leaves a file that is not one of them.
    @Test func removingTheAppFindsTheSearchFiles() throws {
        let base = URL(fileURLWithPath: "/private/tmp/ahrm-" + UUID().uuidString.prefix(8)), dir = base.appending(path: "shared-search"), id = UUID().uuidString; defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); for e in ["sqlite", "sqlite-wal", "sqlite-shm"] { try Data("x".utf8).write(to: dir.appending(path: "\(id).\(e)")) }
        #expect(LocalRemoval.going(base) { _ in false } == ["shared-search"])
        try Data("mine".utf8).write(to: dir.appending(path: "notes.sqlite")); #expect(Set(LocalRemoval.going(base) { _ in false }) == Set(["sqlite", "sqlite-wal", "sqlite-shm"].map { "shared-search/\(id).\($0)" }))
    }
}
