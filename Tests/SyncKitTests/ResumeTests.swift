import Foundation
import HelperCore
import Testing
@testable import SyncKit

/// Large chats over a connection that breaks, and a yes that is taken back while bytes are on their way. Every chat, Mac and drive is made up.
@Suite struct ResumeTests {
    private let fm = FileManager.default
    /// Lines that are all different, so that a piece in the wrong place never looks right.
    private func text(_ bytes: Int, _ seed: String = "a") -> Data {
        var d = Data(capacity: bytes + 64), n = 0; while d.count < bytes { d.append(Data("{\"\(seed)\":\(n),\"x\":\"\(n &* 2654435761)\"}\n".utf8)); n += 1 }; return d.prefix(bytes) + Data()
    }
    private func far(_ s: SyncStatus) -> SyncStatus.PeerSync? { s.perPeer.first { $0.id == "mini" } }
    private func bench() async throws -> Bench {
        let b = try await Bench(); try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "mini", title: "Mini")))); return b
    }
    private func put(_ d: Data, _ u: URL) throws { try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try d.write(to: u) }
    private func add(_ d: Data, _ u: URL) throws { let h = try FileHandle(forWritingTo: u); try h.seekToEnd(); try h.write(contentsOf: d); try h.close() }
    /// Everything below `chats` that is a chat, by its path.
    private func library(_ b: Bench) -> [String] { all(b).filter { !$0.hasPrefix(".") && !$0.hasSuffix(".written-by") } }
    private func parts(_ b: Bench) -> [String] { all(b).filter { $0.hasPrefix(".incoming/") } }
    private func all(_ b: Bench) -> [String] {
        let root = b.drive.appending(path: "chats"); var o: [String] = []
        for case let r as String in fm.enumerator(atPath: root.path) ?? .init() { if ((try? FileCopy.look(root.appending(path: r))) ?? nil)?.regular == true { o.append(r) } }
        return o
    }
    private func soon(_ what: () -> Bool) async -> Bool { for _ in 0..<400 { if what() { return true }; try? await Task.sleep(for: .milliseconds(25)) }; return what() }

    // MARK: going on
    @Test func aBrokenFetchGoesOnWhereItWas() async throws {
        let b = try await bench(); defer { b.done() }; let whole = text(10_000_000); try put(whole, b.chat("big.jsonl", on: b.peerHome)); try b.write("small\n", b.chat("small.jsonl", on: b.peerHome))
        b.link.most = 3_000_000
        let first = try await b.engine.sync(force: false) { _ in }
        // The small one is not held up. Nothing of the large one is in its place, and nobody is told that it is.
        #expect(b.read(b.copy("small.jsonl", of: "mini")) == "small\n" && !fm.fileExists(atPath: b.copy("big.jsonl", of: "mini").path))
        #expect(far(first)?.error != nil && far(first)?.lastSynced == nil && parts(b).count == 1, "\(first)")
        #expect(b.link.tries.map(\.had) == [0, 3_000_000, 6_000_000])
        let second = try await b.engine.sync(force: false) { _ in }
        #expect(b.link.tries.map(\.had) == [0, 3_000_000, 6_000_000, 9_000_000] && b.link.tries.last?.sent == 1_000_000, "\(b.link.tries)")
        #expect(try Data(contentsOf: b.copy("big.jsonl", of: "mini")) == whole)
        #expect(far(second)?.error == nil && far(second)?.lastSynced != nil && parts(b).isEmpty && library(b).count == 2, "\(second) \(all(b))")
        _ = try await b.engine.sync(force: false) { _ in }; #expect(b.link.tries.count == 4 && library(b).count == 2)
    }
    /// The connection breaks before anything came, and works again a moment later. That is no fault of the chat, so it does not have to wait.
    @Test func aConnectionThatBringsNothingIsNotHeldAgainstTheChat() async throws {
        let b = try await bench(); defer { b.done() }; let whole = text(9_000_000); try put(whole, b.chat("big.jsonl", on: b.peerHome)); b.link.most = 0
        let s = try await b.engine.sync(force: false) { _ in }; #expect(b.link.tries.count == 3 && far(s)?.error != nil && library(b).isEmpty, "\(b.link.tries) \(s)")
        b.link.most = nil; let next = try await b.engine.sync(force: false) { _ in }; #expect(b.link.tries.count == 4 && far(next)?.error == nil, "\(next)"); #expect(try Data(contentsOf: b.copy("big.jsonl", of: "mini")) == whole)
    }
    @Test func onlyTheEndOfAChatThatGrewIsSent() async throws {
        let b = try await bench(); defer { b.done() }; let chat = b.chat("p/big.jsonl", on: b.peerHome), start = text(9_000_000), end = text(500_000, "b"); try put(start, chat)
        _ = try await b.engine.sync(force: false) { _ in }; try add(end, chat)
        let s = try await b.engine.sync(force: false) { _ in }
        #expect(b.link.tries.count == 2 && b.link.tries.last?.had == 9_000_000 && b.link.tries.last?.sent == 500_000, "\(b.link.tries)")
        #expect(try Data(contentsOf: b.copy("p/big.jsonl", of: "mini")) == start + end); #expect(far(s)?.error == nil && far(s)?.conflicts == 0 && library(b).count == 1, "\(s) \(all(b))")
        // Only its dates move: nothing is fetched and nothing is written.
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-500)], ofItemAtPath: chat.path)
        let again = try await b.engine.sync(force: false) { _ in }; #expect(b.link.tries.count == 2 && far(again)?.filesMoved == 0 && far(again)?.error == nil, "\(again)")
    }
    @Test func aChatWrittenAnewSinceTheBreakIsNotMixed() async throws {
        let b = try await bench(); defer { b.done() }; let chat = b.chat("big.jsonl", on: b.peerHome); try put(text(10_000_000), chat)
        b.link.most = 3_000_000; _ = try await b.engine.sync(force: false) { _ in }; b.link.most = nil
        let new = text(11_000_000, "new"); try put(new, chat); let s = try await b.engine.sync(force: false) { _ in }
        #expect(b.link.tries.last?.had == 0 && far(s)?.error == nil && library(b).count == 1, "\(b.link.tries) \(s)"); #expect(try Data(contentsOf: b.copy("big.jsonl", of: "mini")) == new)
    }
    /// The library copy was damaged on the drive in a way that no date shows. It must not become the beginning of the next one, and it is not thrown away either.
    @Test(arguments: [false, true]) func aDamagedLibraryCopyIsNotBuiltOn(_ force: Bool) async throws {
        let b = try await bench(); defer { b.done() }; let chat = b.chat("big.jsonl", on: b.peerHome), copy = b.copy("big.jsonl", of: "mini"); try put(text(9_000_000), chat)
        _ = try await b.engine.sync(force: false) { _ in }
        let h = try FileHandle(forWritingTo: copy); try h.seek(toOffset: 4_000_000); try h.write(contentsOf: Data("BROKEN".utf8)); try h.close(); let broken = try Data(contentsOf: copy)
        let now = try #require(try FileCopy.look(copy)); try await b.context.db.run("UPDATE sync_copy SET dest=? WHERE rel='big.jsonl'", [.text(now.stamp)])
        try add(text(100_000, "b"), chat); let s = try await b.engine.sync(force: force) { _ in }
        #expect(try Data(contentsOf: copy) == Data(contentsOf: chat)); #expect(far(s)?.error == nil, "\(s)")
        let kept = library(b).filter { $0.contains("big.jsonl.") }; #expect(kept.count == 1); if let k = kept.first { #expect(try Data(contentsOf: b.drive.appending(path: "chats/" + k)) == broken) }
    }
    @Test func aLargeChatThatCannotBeReadWaitsLongerEachTimeAndAFullCheckDoesNot() async throws {
        let b = try await bench(); defer { b.done() }; let chat = b.chat("big.jsonl", on: b.peerHome); try put(text(9_000_000), chat); chmod(chat.path, 0); defer { chmod(chat.path, 0o600) }
        for (force, tries) in [(false, 1), (false, 1), (true, 2)] { let s = try await b.engine.sync(force: force) { _ in }; #expect(b.link.tries.count == tries && far(s)?.error != nil && far(s)?.lastSynced == nil, "\(b.link.tries.count) \(s)") }
        chmod(chat.path, 0o600); let s = try await b.engine.sync(force: true) { _ in }; #expect(far(s)?.error == nil && library(b).count == 1, "\(s)")
        #expect((1...4).map(Later.wait) == [.seconds(300), .seconds(600), .seconds(1200), .seconds(2400)] && Later.wait(1000) == .seconds(21600))
        let l = Later(), t = ContinuousClock.now; l.note("a", failed: true, now: t); l.note("a", failed: true, now: t); #expect(l.isTooSoon("a", now: t + .seconds(599)) && !l.isTooSoon("a", now: t + .seconds(601)) && !l.isTooSoon("b", now: t))
        l.note("a", failed: false); #expect(!l.isTooSoon("a", now: t))
    }

    // MARK: a yes that is taken back
    @Test(arguments: ["here", "that Mac", "there"], [6_000_000, 12_000_000]) func aNoEndsATransferThatIsUnderWay(_ who: String, _ bytes: Int) async throws {
        let b = try await bench(); defer { b.done() }; try put(text(bytes), b.chat("big.jsonl", on: b.peerHome)); b.link.speed = 400          // the whole would take 15 seconds or more
        let e = b.engine, config = b.context.config, said = Stamp()
        b.link.onTransfer = { said.now(); switch who { case "here": try? await e.setCopiesChats(false); case "that Mac": try? await config.update { $0.peers[0].syncChats = false }; default: try? b.share { $0.with = [] } } }
        let s = try await e.sync(force: false) { _ in }
        #expect(said.age.map { $0 < 8 } == true && library(b).isEmpty && far(s)?.lastSynced == nil && far(s)?.filesMoved == 0, "\(said.age ?? -1) \(s)")
        #expect(who == "that Mac" || far(s)?.error != nil)
        // What came of it goes from the drive too, once this Mac has said no.
        if who != "there" { _ = await e.status(); #expect(await soon { parts(b).isEmpty }, "\(all(b))") }
    }
    @Test func silenceDuringATransferEndsNothingAndPlacesNothing() async throws {
        let b = try await bench(); defer { b.done() }; let whole = text(9_000_000); try put(whole, b.chat("big.jsonl", on: b.peerHome)); b.link.speed = 6000
        let link = b.link; link.onTransfer = { link.beforeRun = { _, c in c.contains("sync-permission") ? .init(status: 255, out: "", err: "", timedOut: true) : nil } }
        let s = try await b.engine.sync(force: false) { _ in }
        #expect(link.tries.map(\.has) == [9_000_000] && library(b).isEmpty && parts(b).count == 1 && far(s)?.lastSynced == nil && far(s)?.error?.contains("did not answer") == true, "\(link.tries) \(s)")
        link.onTransfer = nil; link.beforeRun = nil; let next = try await b.engine.sync(force: false) { _ in }
        #expect(link.tries.count == 1 && far(next)?.error == nil && parts(b).isEmpty, "\(next)"); #expect(try Data(contentsOf: b.copy("big.jsonl", of: "mini")) == whole)
    }
    @Test(arguments: [false, true]) func aHaltedWriteTouchesNothingInTheLibrary(_ isThere: Bool) throws {
        let d = fm.temporaryDirectory.appending(path: "halt-\(UUID().uuidString)"); defer { try? fm.removeItem(at: d) }; let live = d.appending(path: "live.jsonl"), dest = d.appending(path: "lib/live.jsonl")
        try put(Data("one\ntwo\n".utf8), live); try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true); if isThere { try put(Data("one\n".utf8), dest) }
        let halt = Halt(); halt.set("off"); halt.set("later"); #expect(halt.why == "off")
        #expect(throws: Stopped.self) { try FileCopy.put(live, .init(rel: "live.jsonl", size: 8, mtime: 0, stamp: ""), to: dest, record: nil, mac: "m", halt: halt) }
        #expect(try fm.contentsOfDirectory(atPath: dest.deletingLastPathComponent().path) == (isThere ? ["live.jsonl"] : [])); if isThere { #expect(try Data(contentsOf: dest) == Data("one\n".utf8)) }
    }

    // MARK: whose yes counts
    /// The answer is to this very question, and still not a yes about these two Macs, this library and these folders.
    @Test(arguments: ["source", "recipient", "name", "library", "folders", "error", "waiting", "older helper", "no such word"]) func anAnswerThatIsNotAWholeYesIsANo(_ what: String) async throws {
        let b = try await bench(); defer { b.done() }; for h in [b.home, b.peerHome] { try b.write("x\n", b.chat("a.jsonl", on: h)) }
        let me = FakeLink.uuid(b.home), it = FakeLink.uuid(b.peerHome), other = "11111111-2222-3333-4444-555555555555"
        let e = SyncEngine(b.context, transport: Answering(link: b.link) { q in
            let yes = ChatPermission(source: what == "source" ? other : it, recipient: what == "recipient" ? other : me, macID: what == "name" ? "air" : "mini", library: what == "library" ? "elsewhere" : nil, stores: what == "folders" ? [] : ChatStore.usual)
            let d = Wire.value(yes)
            switch what {
            case "error": return Answer(req: q.id, data: d, error: Failure(.notYours, "No."))
            case "waiting": return Answer(req: q.id, outcome: .notDone, data: d)
            case "older helper": return Answer(req: "local", outcome: .notDone, error: Failure(.usage, "Unknown option --only-on."))
            case "no such word": return Answer(req: q.id, outcome: .notDone, error: Failure(.usage, "Unknown command."))
            default: return Answer(req: q.id, data: d)
            }
        }, base: b.base, home: b.home.path, pace: 0.05, silence: 1.5, look: Bench.look, quick: Bench.answer, uuid: me)
        for force in [false, true] { let s = try await e.sync(force: force) { _ in }; #expect(s.perPeer.count == 2 && s.perPeer.allSatisfy { $0.error != nil && $0.lastSynced == nil && $0.filesMoved == 0 }, "\(s)") }
        #expect(library(b).isEmpty && !b.link.commands.contains { $0.contains(Copier.listScript) || $0.contains(Copier.hashScript) }); #expect(try await b.context.db.get("sync.agreed." + it) == nil)
    }
    /// Two real engines, each with a drive of its own. Each answers the other's question from its own choices at that moment, and each keeps the other's chats.
    @Test func twoMacsCopyEachOthersChatsOnlyWhileBothSayYes() async throws {
        let b = try await bench(); defer { b.done() }; let me = FakeLink.uuid(b.home), it = FakeLink.uuid(b.peerHome), drive = b.root.appending(path: "their drive"); try fm.createDirectory(at: drive, withIntermediateDirectories: true); try fm.removeItem(at: b.peerBase.appending(path: SharedFacts.file))
        let config = try ConfigStore(url: b.root.appending(path: "far.json"))
        try await config.update { c in c.macID = "mini"; c.macTitle = "Mini"; c.defaultKeepFreeGB = 0; c.syncEnabled = true; c.peers = [.init(id: "pro", title: "Pro", hosts: ["pro-lan"], syncChats: true, uuid: me)]; c.roots = [.init(id: "f", title: "Their SSD", kind: .external, driveID: nil, path: drive.path)]; c.libraryRootID = "f" }
        let back = FakeLink(); back.add("pro-lan", b.home); let there = Other(), here = Other()
        let near = SyncEngine(b.context, transport: Linked(link: b.link, other: there), base: b.base, home: b.home.path, pace: 0.05, silence: 1.5, look: Bench.look, quick: Bench.answer, uuid: me)
        let far = SyncEngine(.init(config: config, db: try Database(path: b.root.appending(path: "far.db").path)), transport: Linked(link: back, other: here), base: b.peerBase, home: b.peerHome.path, pace: 0.05, silence: 1.5, look: Bench.look, quick: Bench.answer, uuid: it)
        there.engine = far; here.engine = near
        let mine = b.drive.appending(path: "chats/mini-copied-by-pro/claude-projects/a.jsonl"), theirs = drive.appending(path: "chats/pro-copied-by-mini/claude-projects/a.jsonl"), own = b.drive.appending(path: "chats/pro/claude-projects/a.jsonl")
        try b.write("pro 1\n", b.chat("a.jsonl", on: b.home)); try b.write("mini 1\n", b.chat("a.jsonl", on: b.peerHome)); func round() async throws -> SyncStatus { _ = try await far.sync(force: false) { _ in }; return try await near.sync(force: false) { _ in } }
        // Only this Mac has said yes.
        _ = try await round(); _ = try await round(); #expect(library(b).isEmpty && !fm.fileExists(atPath: theirs.path))
        try await far.setCopiesChats(true); _ = try await round(); let s = try await { _ = try await far.sync(force: false) { _ in }; return try await near.sync(force: false) { _ in } }()
        #expect(b.read(own) == "pro 1\n" && b.read(mine) == "mini 1\n" && b.read(theirs) == "pro 1\n"); #expect(s.perPeer.count == 2 && s.perPeer.allSatisfy { $0.error == nil && $0.lastSynced != nil && $0.conflicts == 0 }, "\(s)")
        try add(Data("pro 2\n".utf8), b.chat("a.jsonl", on: b.home)); try add(Data("mini 2\n".utf8), b.chat("a.jsonl", on: b.peerHome)); _ = try await round()
        #expect(b.read(own) == "pro 1\npro 2\n" && b.read(mine) == "mini 1\nmini 2\n" && b.read(theirs) == "pro 1\npro 2\n" && library(b).count == 2)
        // The far Mac takes its yes back for this Mac alone. The earlier copies stay, and nothing new goes either way.
        try await config.update { $0.peers[0].syncChats = false }
        try add(Data("pro 3\n".utf8), b.chat("a.jsonl", on: b.home)); try add(Data("mini 3\n".utf8), b.chat("a.jsonl", on: b.peerHome)); let no = try await near.sync(force: true) { _ in }; _ = try await far.sync(force: true) { _ in }
        #expect(b.read(own) == "pro 1\npro 2\n" && b.read(mine) == "mini 1\nmini 2\n" && b.read(theirs) == "pro 1\npro 2\n"); #expect(no.perPeer.allSatisfy { $0.error != nil && $0.filesMoved == 0 }, "\(no)")
        await #expect(throws: Failure.self) { try await far.chatPermission(["source": .string(it), "recipient": .string(me)]) }
    }
    /// The helper ended, and the choice was changed before it ran again. What it had told the others is taken back at the first look, without a sync.
    @Test func whatTheLastRunSaidIsTakenBackAfterARestart() async throws {
        let b = try await bench(); defer { b.done() }; _ = try await b.engine.sync(force: false) { _ in }; let u = b.base.appending(path: SharedFacts.file), key = "sync.agreed." + FakeLink.uuid(b.peerHome)
        func facts() throws -> SharedFacts { try Wire.decoder().decode(SharedFacts.self, from: Data(contentsOf: u)) }
        #expect(try facts().with == [FakeLink.uuid(b.peerHome)]); #expect(try await b.context.db.get(key) != nil)
        try await b.context.config.update { $0.peers[0].syncChats = false }
        let again = SyncEngine(b.context, transport: b.link, base: b.base, home: b.home.path, pace: 0.05, look: Bench.look, uuid: FakeLink.uuid(b.home)); _ = await again.status()
        #expect(try facts().with == [] && facts().chats == "off"); #expect(try await b.context.db.get(key) == nil)
    }

    // MARK: what is left on the drive
    /// Whoever has the replaced copy open only for a moment must not leave a second version behind for good. One that stays open keeps it.
    @Test(arguments: [true, false]) func aCopyThatIsOpenForAMomentStillGoes(_ isShort: Bool) async throws {
        let u = fm.temporaryDirectory.appending(path: "open-\(UUID().uuidString)"); try Data("old\n".utf8).write(to: u); defer { try? fm.removeItem(at: u) }
        let h = try FileHandle(forReadingFrom: u), leaving = Leaving(); leaving.add(u, try #require(try FileCopy.look(u)))
        if isShort { Task { try? await Task.sleep(for: .milliseconds(200)); try? h.close() } }
        let stay = await within(60) { leaving.clear() }; #expect(try stay?.get() == (isShort ? 0 : 1) && fm.fileExists(atPath: u.path) == !isShort); if !isShort { try h.close() }
    }
    @Test func onlyThisMacsOwnOldPartsAreTidiedAway() throws {
        let d = fm.temporaryDirectory.appending(path: "parts-\(UUID().uuidString)").resolvingSymlinksInPath(); defer { try? fm.removeItem(at: d) }; let folder = d.appending(path: "chats"), theirs = d.appending(path: "theirs/x.jsonl")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true); try put(Data("t".utf8), theirs); let device = try #require(Library.device(d.path))
        func lib(_ w: String) -> Library { .init(id: "x", folder: folder, root: d, floor: 0, onInternalDisk: false, device: device, writer: w) }
        func make(_ l: Library, _ peer: String, _ rel: String, daysAgo: Double = 0) throws -> URL {
            let dir = l.part(peer, "f", "s", "/r", rel), p = dir.appending(path: rel); try l.openPart(dir, for: p); try Data("p".utf8).write(to: p)
            if daysAgo > 0 { try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-daysAgo * 86400)], ofItemAtPath: dir.path) }; return p
        }
        let me = lib("me"), new = try make(me, "yes", "a/new.jsonl"), old = try make(me, "yes", "old.jsonl", daysAgo: 4), gone = try make(me, "no", "c.jsonl"), other = try make(lib("other"), "no", "d.jsonl", daysAgo: 40)
        me.tidyParts(keep: ["yes"]); func there(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }
        #expect(there(new) && !there(old) && !there(gone) && there(other))
        // A link in the place of the folder leads to somebody else's files.
        let linked = lib("linked"); try fm.createSymbolicLink(at: folder.appending(path: ".incoming/linked-parts"), withDestinationURL: d); linked.tidyParts(keep: []); #expect(there(theirs) && there(new))
    }
}

final class Stamp: @unchecked Sendable {
    private let l = NSLock(); private var at: Date?
    func now() { l.withLock { at = Date() } }
    var age: Double? { l.withLock { at.map { Date().timeIntervalSince($0) } } }
}
/// The far Mac's helper says whatever the test wants when it is asked whether its chats may be copied.
struct Answering: ChatPermissionLink {
    let link: FakeLink, says: @Sendable (Request) -> Answer
    func open(_ host: String, timeout: TimeInterval) async -> LinkReply { await link.open(host, timeout: timeout) }
    func run(_ host: String, _ command: [String], input: String?, timeout: TimeInterval) async -> LinkReply { await link.run(host, command, input: input, timeout: timeout) }
    func fetch(_ host: String, folder: String, files: [String], into: URL, timeout: TimeInterval) async -> LinkReply { await link.fetch(host, folder: folder, files: files, into: into, timeout: timeout) }
    func confirmChats(_ host: String, _ request: Request, timeout: Double) async -> LinkReply { .init(status: 0, out: String(decoding: Wire.bytes(says(request)), as: UTF8.self), err: "", timedOut: false) }
}

final class Other: @unchecked Sendable { private let l = NSLock(); private var e: SyncEngine?; var engine: SyncEngine? { get { l.withLock { e } } set { l.withLock { e = newValue } } } }
/// The question about sharing goes to the engine of the other Mac, as its helper would pass it on.
struct Linked: ChatPermissionLink {
    let link: FakeLink, other: Other
    func open(_ host: String, timeout: TimeInterval) async -> LinkReply { await link.open(host, timeout: timeout) }
    func run(_ host: String, _ command: [String], input: String?, timeout: TimeInterval) async -> LinkReply { await link.run(host, command, input: input, timeout: timeout) }
    func fetch(_ host: String, folder: String, files: [String], into: URL, timeout: TimeInterval) async -> LinkReply { await link.fetch(host, folder: folder, files: files, into: into, timeout: timeout) }
    func confirmChats(_ host: String, _ request: Request, timeout: Double) async -> LinkReply {
        guard let e = other.engine else { return .init(status: 255, out: "", err: "", timedOut: false) }
        let a: Answer; do { a = Answer(req: request.id, data: try await e.chatPermission(request.args)) } catch { a = Answer(req: request.id, outcome: .notDone, error: error as? Failure ?? Failure(.failed, "No.")) }
        return .init(status: 0, out: String(decoding: Wire.bytes(a), as: UTF8.self), err: "", timedOut: false)
    }
}
