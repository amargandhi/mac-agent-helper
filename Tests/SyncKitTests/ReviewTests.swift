import Darwin
import Foundation
import Testing
import HelperCore
@testable import SyncKit

/// One test for each fault that the second review found. All chats, Macs and drives here are made up.
@Suite struct ReviewTests {
    private let fm = FileManager.default
    private func kept(_ b: Bench) -> [String: String] {
        var o: [String: String] = [:]; for case let r as String in fm.enumerator(atPath: b.drive.path) ?? .init() { if let t = b.read(b.drive.appending(path: r)) { o[r] = t } }; return o
    }
    private func chats(_ b: Bench) -> [String] { kept(b).filter { !$0.key.hasSuffix(".library-id") && !$0.key.hasSuffix(".written-by") }.map(\.value) }
    private func far(_ s: SyncStatus) -> SyncStatus.PeerSync? { s.perPeer.first { $0.id == "mini" } }
    private func own(_ s: SyncStatus) -> SyncStatus.PeerSync? { s.perPeer.first { $0.id == "pro" } }
    private func library(_ b: Bench) throws -> String { try #require(b.read(b.drive.appending(path: "chats/.library-id"))) }

    // MARK: nothing until it is chosen
    @Test func nothingIsCopiedOrListedUntilItIsTurnedOn() async throws {
        let b = try await Bench(on: false); defer { b.done() }; try b.share()
        for h in [b.home, b.peerHome] { try b.write("x\n", b.chat("a.jsonl", on: h)) }
        for force in [false, true] { _ = try await b.engine.sync(force: force) { _ in } }
        #expect(kept(b).isEmpty && !b.link.commands.contains { $0.contains(Copier.listScript) })
        #expect(try Wire.decoder().decode(SharedFacts.self, from: Data(contentsOf: b.base.appending(path: SharedFacts.file))).chats == "off")
    }
    @Test(arguments: ["off", "away", "none", "old", "broken"]) func anotherMacsChatsNeedItsOwnYes(_ says: String) async throws {
        let b = try await Bench(); defer { b.done() }; try b.write("x\n", b.chat("a.jsonl", on: b.peerHome)); let u = b.peerBase.appending(path: SharedFacts.file)
        switch says { case "none": try fm.removeItem(at: u); case "broken": try b.write("{", u); default: try b.share(chats: says == "old" ? nil : says) }
        for force in [false, true] { let s = try await b.engine.sync(force: force) { _ in }; #expect(far(s)?.error?.contains("copied") == true, "\(s)") }
        #expect(chats(b).isEmpty && !b.link.commands.contains { $0.contains(Copier.listScript) })
    }
    @Test(arguments: ["here", "that Mac", "removed"]) func turningItOffStopsACopyThatIsRunning(_ what: String) async throws {
        let b = try await Bench(); defer { b.done() }; for i in 0..<900 { try b.write("\(i)\n", b.chat("\(i).jsonl", on: b.peerHome)) }
        let e = b.engine, config = b.context.config, n = Counter()
        b.link.cut = { _, _ in
            if n.up() == 1 { let s = DispatchSemaphore(value: 0); Task { switch what { case "here": try await e.setCopiesChats(false); case "that Mac": try await config.update { $0.peers[0].syncChats = false }; default: try await config.update { $0.peers = [] } }; s.signal() }; s.wait() }
            return nil
        }
        _ = try await e.sync(force: false) { _ in }; #expect(n.value == 1 && chats(b).count < 400, "\(n.value) \(chats(b).count)")
    }

    // MARK: logins
    @Test func loginsAndSettingsNeverLeaveByAnyName() async throws {
        let b = try await Bench(); defer { b.done() }
        let bad = ["p/token.jsonl", "p/Secrets/s.jsonl", "p/secrets/deep/x.jsonl", "p/settings.json", "p/Settings.Local.json", "p/.mcp.json", "p/.claude.json", "p/AUTH.json", "p/.Credentials/x.jsonl", "p/my-credential.jsonl", "p/.env.local", "q/a.KEY", "p/secrets/\u{301}x.jsonl"]
        for h in [b.home, b.peerHome] {
            for n in bad { try b.write("bad", b.chat(n, on: h)) }; try b.write("good\n", b.chat("p/token-meter/a.jsonl", on: h))
            try fm.createSymbolicLink(at: b.chat("p/link.jsonl", on: h), withDestinationURL: b.chat("p/settings.json", on: h))
        }
        let s = try await b.engine.sync(force: true) { _ in }
        #expect(chats(b).sorted() == ["good\n", "good\n"], "\(kept(b).keys)"); #expect(s.message.contains("may hold logins"))
    }
    /// The chat was swapped for a link after it was listed.
    @Test func aChatSwappedForALinkIsNotFollowed() async throws {
        let b = try await Bench(); defer { b.done() }; let chat = b.chat("a.jsonl", on: b.peerHome), secret = b.peerHome.appending(path: "secret.txt"); try b.write("secret", secret); try b.write("chat..", chat)
        let n = Counter(), e = SyncEngine(b.context, transport: Swapping(b.link) { if n.up() == 1 { try? FileManager.default.removeItem(at: chat); try? FileManager.default.createSymbolicLink(at: chat, withDestinationURL: secret) } }, base: b.base, home: b.home.path, look: Bench.look, uuid: FakeLink.uuid(b.home))
        _ = try await e.sync(force: false) { _ in }; #expect(n.value > 0 && !kept(b).values.contains("secret"))
    }
    @Test func aChatFolderThatLeadsToLoginsIsRefused() async throws {
        let b = try await Bench(); defer { b.done() }
        for h in [b.home, b.peerHome] { try b.write("x", h.appending(path: "Secrets/projects/a.jsonl")); try fm.createDirectory(at: h.appending(path: ".claude"), withIntermediateDirectories: true); try fm.createSymbolicLink(at: h.appending(path: ".claude/projects"), withDestinationURL: h.appending(path: "Secrets/projects")) }
        let s = try await b.engine.sync(force: true) { _ in }; #expect(chats(b).isEmpty && own(s)?.error?.contains("logins") == true && far(s)?.error?.contains("logins") == true, "\(s)")
    }

    // MARK: letters that are more than one byte
    /// To Swift a slash and the accent after it are one letter. To the system they are a slash and a name.
    @Test func aPathIsJudgedByItsBytes() {
        for bad in ["../\u{301}x.jsonl", "a/../\u{301}x.jsonl", "/\u{301}etc/x.jsonl", "a\0b"] { var l = Left(); #expect(!Copier.usable(bad, &l) && l.names == 1, "\(bad.debugDescription)") }
        for n in [".audit-key", ".claude.json.backup.1790000000", "mcp-needs-auth-cache.json", "keys.enc"] { #expect(FileCopy.skip("a/" + n) == .login, "\(n)") }; #expect(FileCopy.skip("a/encoder.jsonl") == nil)
        #expect(FileCopy.skip("secrets/\u{301}x.jsonl") == .login && FileCopy.skip("Secrets/x") == .login && FileCopy.skip("caf\u{e9}/a.jsonl") == nil)
        #expect(Copier.fields("1\t\u{301}a\tb", 2) == ["1", "\u{301}a\tb"]); #expect(!"/x/yz".isBelow("/x/y") && "/x/\u{301}y".isBelow("/x"))
    }
    /// macOS spells é in two letters when it starts a program. The far shell must get the bytes as they were, and nothing in a name may run.
    @Test func accentsAndQuotesReachTheOtherShellAsTheyAre() async {
        let words = ["caf\u{e9}", "cafe\u{301}", "'\u{301}; touch /tmp/never", "\u{6771}\u{4eac} $(id)", "a'\u{e9}'b\\", "\u{1f600}\u{fe0f}"], line = Quote.ascii(Quote.command(["/usr/bin/printf", "%s\\n"] + words))
        #expect(line.utf8.allSatisfy { $0 < 128 })
        for shell in ["/bin/sh", "/bin/zsh", "/bin/bash"] { let r = await Shell.run(shell, ["-c", line]); #expect(Array(r.out.utf8) == Array((words.joined(separator: "\n") + "\n").utf8), "\(shell) \(r)") }
    }
    @Test(arguments: ["caf\u{e9}", "cafe\u{301}"]) func aChatFolderWithAnAccentIsCopiedFromBothMacs(_ n: String) async throws {
        let b = try await Bench(); defer { b.done() }; let dirs = [b.home, b.peerHome].map { $0.appending(path: ".claude-\(n) it's") }
        for d in dirs { try b.write("in \(n)\n", d.appending(path: "projects/\(n)/\(n).jsonl")) }
        try await b.context.config.update { $0.extraClaudeConfigDirs = [dirs[0].path] }; try b.share(stores: [.init(id: "claude-projects-x", path: "~/.claude-\(n) it's/projects")])
        for force in [false, true, true] { let s = try await b.engine.sync(force: force) { _ in }; #expect(own(s)?.error == nil && far(s)?.error?.contains("cop") != true && far(s)?.conflicts == 0, "\(s)") }
        #expect(chats(b) == ["in \(n)\n", "in \(n)\n"], "\(kept(b))")
    }

    // MARK: the right drive
    @Test func nothingIsMadeOnAnotherDrive() async throws {
        for (kind, id) in [(.external, UUID().uuidString), (.network, nil), (.network, "net:nas/share")] as [(StorageRoot.Kind, String?)] {
            let b = try await Bench(); defer { b.done() }; try b.write("x\n", b.chat("a.jsonl", on: b.home))
            try await b.context.config.update { $0.roots[0].kind = kind; $0.roots[0].driveID = id }
            let s = try await b.engine.sync(force: true) { _ in }; #expect(try own(s)?.error != nil && fm.contentsOfDirectory(atPath: b.drive.path).isEmpty, "\(s)")
        }
    }
    /// The same path, and no drive id to go by. The library's own id is what tells them apart.
    @Test func anotherLibraryInTheSamePlaceIsRefused() async throws {
        let b = try await Bench(); defer { b.done() }; try b.write("x\n", b.chat("a.jsonl", on: b.home)); _ = try await b.engine.sync(force: false) { _ in }
        let was = b.root.appending(path: "taken away"); try fm.moveItem(at: b.drive.appending(path: "chats"), to: was)
        try b.write("someone else", b.drive.appending(path: "chats/.library-id"))
        let s = try await b.engine.sync(force: true) { _ in }; #expect(own(s)?.error != nil && kept(b).count == 1, "\(s) \(kept(b))")
        try fm.removeItem(at: b.drive.appending(path: "chats")); try fm.moveItem(at: was, to: b.drive.appending(path: "chats"))
        #expect(own(try await b.engine.sync(force: true) { _ in })?.error == nil)
    }
    @Test func aLibraryInsideAChatFolderIsRefused() async throws {
        let b = try await Bench(); defer { b.done() }; let inside = b.chat("Archive", on: b.home); try fm.createDirectory(at: inside, withIntermediateDirectories: true)
        try await b.context.config.update { $0.roots[0].path = inside.path; $0.roots[0].kind = .local }; try b.write("x\n", b.chat("p/a.jsonl", on: b.home))
        for _ in 0..<3 { #expect(own(try await b.engine.sync(force: true) { _ in })?.error?.contains("inside a chat folder") == true) }
        #expect(!((fm.enumerator(atPath: inside.path)?.allObjects as? [String]) ?? []).contains { $0.hasSuffix("a.jsonl") })
    }
    @Test func aNoteThatWasThereIsKept() async throws {
        let b = try await Bench(); defer { b.done() }; let there = b.drive.appending(path: "moved/projects"); try b.write("x\n", there.appending(path: "a.jsonl"))
        try fm.createDirectory(at: b.home.appending(path: ".claude"), withIntermediateDirectories: true); try fm.createSymbolicLink(at: b.home.appending(path: ".claude/projects"), withDestinationURL: there)
        try b.write("something of the owner's", b.drive.appending(path: "chats/pro/claude-projects.location.json"))
        _ = try await b.engine.sync(force: false) { _ in }; let v = kept(b).values; #expect(v.contains("something of the owner's") && v.contains { $0.contains("moved") }, "\(kept(b))")
    }
    @Test func theRoomIsSharedByAllWhoWrite() throws {
        let s = Space(floor: 100, free: { 1100 }); try s.reserve(700, for: "a"); #expect(throws: Stopped.self) { try s.reserve(700, for: "b") }
        s.release(700, for: "a"); try s.reserve(700, for: "b"); #expect(throws: Stopped.self) { try Space(floor: 0, free: { nil }).reserve(1, for: "a") }
    }

    @Test func aDriveThatHangsIsLookedAtOnce() async throws {
        let b = try await Bench(); defer { b.done() }; let p = b.drive.path, id = try #require(Library.looks.begin(p, now: Date().addingTimeInterval(-2 * Bench.look))); #expect(Library.looks.begin(p) == nil)
        #expect(own(try await b.engine.sync(force: true) { _ in })?.error?.contains("not responding") == true)
        Library.looks.end(p, id); #expect(own(try await b.engine.sync(force: true) { _ in })?.error == nil)
    }

    // MARK: transfers that end early
    @Test(arguments: [0, 3, 5]) func aFileThatArrivedShortIsNotKept(_ n: Int) async throws {
        let b = try await Bench(); defer { b.done() }; try b.write("abcxyz", b.chat("a.jsonl", on: b.peerHome)); try b.write("whole\n", b.chat("b.jsonl", on: b.peerHome))
        let chat = b.chat("a.jsonl", on: b.peerHome)          // it shrank there too, so its hash agrees with what came
        b.link.cut = { into, files in guard files.contains("a.jsonl") else { return nil }; for u in [chat, into.appending(path: "a.jsonl")] { truncate(u.path, off_t(n)) }; return nil }
        let s = try await b.engine.sync(force: false) { _ in }; #expect(far(s)?.error != nil && far(s)?.filesMoved == 1 && chats(b) == ["whole\n"], "\(s) \(kept(b))")
        b.link.cut = nil; try b.write("abcxyz", chat); _ = try await b.engine.sync(force: false) { _ in }; #expect(chats(b).contains("abcxyz"))
    }
    @Test func hashesFromACommandThatFailedProveNothing() async throws {
        let b = try await Bench(); defer { b.done() }; try b.write("one\n", b.chat("a.jsonl", on: b.peerHome))
        b.link.beforeRun = { _, c in c.contains(Copier.hashScript) ? .init(status: 255, out: digestOf("one\n") + "\ta.jsonl\n", err: "Connection closed", timedOut: false) : nil }
        let s = try await b.engine.sync(force: false) { _ in }; #expect(far(s)?.error != nil && chats(b).isEmpty)
    }
    /// The bytes changed between the check and the moment they are put in place.
    @Test func onlyTheBytesThatWereCheckedArePutInPlace() throws {
        let d = fm.temporaryDirectory.appending(path: "synckit-" + UUID().uuidString); try fm.createDirectory(at: d, withIntermediateDirectories: false); defer { try? fm.removeItem(at: d) }
        let a = d.appending(path: "in"), to = d.appending(path: "a.jsonl")
        for old in [nil, "abc"] { try Data("abcXYZ".utf8).write(to: a); if let old { try Data(old.utf8).write(to: to) }
            #expect(throws: SyncProblem.self) { try FileCopy.put(a, .init(rel: "a.jsonl", size: 6, mtime: 0, stamp: ""), to: to, record: nil, mac: "m", staged: true, expect: digestOf("abcxyz")) }
            #expect((try? String(contentsOf: to, encoding: .utf8)) == old) }
    }
    @Test(arguments: ["ROOT\t/x\n6\tbad\nEND\n", "NONE\nmore\n", "ROOT\t/x\n-4\t1.0\t1.0\t1\t./a.jsonl\nEND\n", "ROOT\t/x\n4\t1.0\t1.0\t1\t./a.jsonl\n"]) func aListThatIsNotWholeIsNotSuccess(_ list: String) async throws {
        let b = try await Bench(); defer { b.done() }; b.link.beforeRun = { _, c in c.contains(Copier.listScript) ? .init(status: 0, out: list, err: "", timedOut: false) : nil }
        let e = far(try await b.engine.sync(force: false) { _ in })?.error; #expect(e?.contains(" list ") == true, "\(e ?? "no error")")
    }
    @Test func aFailedNoneAndAShutParentAreNotAbsence() async throws {
        let b = try await Bench(); defer { b.done() }; b.link.beforeRun = { _, c in c.contains(Copier.listScript) ? .init(status: 255, out: "NONE\n", err: "", timedOut: false) : nil }
        let e = far(try await b.engine.sync(force: false) { _ in })?.error; #expect(e?.contains(" list ") == true, "\(e ?? "no error")"); b.link.beforeRun = nil
        for h in [b.home, b.peerHome] { try b.write("x\n", b.chat("a.jsonl", on: h)); chmod(h.appending(path: ".claude").path, 0) }; defer { for h in [b.home, b.peerHome] { chmod(h.appending(path: ".claude").path, 0o700) } }
        let s = try await b.engine.sync(force: false) { _ in }; #expect(own(s)?.error != nil && far(s)?.error?.contains(" list ") == true, "\(s)")
    }

    // MARK: the full check
    /// The library copy went bad without any date moving, and so did this Mac's note of it. Only reading it shows that.
    @Test func aFullCheckReadsBothSides() async throws {
        let b = try await Bench(); defer { b.done() }; for h in [b.home, b.peerHome] { try b.write("abc\n", b.chat("a.jsonl", on: h)); try b.write("fine\n", b.chat("b.jsonl", on: h)) }
        _ = try await b.engine.sync(force: false) { _ in }
        for m in ["pro", "mini"] { let u = b.copy("a.jsonl", of: m); try b.write("abX\n", u); let now = try #require(try FileCopy.look(u)).stamp
            try await b.context.db.run("UPDATE sync_copy SET dest=? WHERE mac LIKE ? AND rel='a.jsonl'", [.text(now), .text(m + "%")]) }
        #expect(own(try await b.engine.sync(force: false) { _ in })?.filesMoved == 0)
        let s = try await b.engine.sync(force: true) { _ in }
        #expect(own(s)?.filesMoved == 1 && far(s)?.filesMoved == 1 && s.message.contains("4 files were read on both sides"), "\(s)")
        #expect(b.read(b.copy("a.jsonl", of: "pro")) == "abc\n" && b.read(b.copy("a.jsonl", of: "mini")) == "abc\n" && chats(b).filter { $0 == "abX\n" }.count == 2)
    }

    // MARK: late-settings.md 2 and 18
    /// Whoever asks and however: unless each Mac says now that it shares chats with the other, no chat is listed, read or copied, of either.
    @Test(arguments: ["my switch", "my flag", "my list", "their switch", "their list", "old version", "no facts", "broken", "asleep", "another Mac"]) func noChatIsTouchedUnlessBothMacsAgree(_ what: String) async throws {
        let b = try await Bench(); defer { b.done() }; try b.write("mine\n", b.chat("a.jsonl", on: b.home)); try b.write("theirs\n", b.chat("a.jsonl", on: b.peerHome)); let facts = b.peerBase.appending(path: SharedFacts.file), asks = Asks(base: b.base)
        switch what {
        case "my switch": try await b.context.config.update { $0.syncEnabled = false }
        case "my flag": try await b.engine.setCopiesChats(false)
        case "my list": try await b.context.config.update { $0.peers[0].syncChats = false }
        case "their switch": try b.share(chats: "off")
        case "their list": try b.share { $0.with = ["11111111-2222-3333-4444-555555555555"] }
        case "old version": try b.share { $0.with = nil }
        case "no facts": try fm.removeItem(at: facts)
        case "broken": try b.write("{", facts)
        case "asleep": b.link.kill("mini-lan"); b.link.kill("mini-vpn")
        default: try await b.context.config.update { $0.peers[0].uuid = "11111111-2222-3333-4444-555555555555" } }
        for (force, request) in [(false, false), (true, false), (false, true), (true, true)] {
            if request { try b.write("", asks.folder.appending(path: UUID().uuidString.lowercased() + ".ask")) }
            let s = try await b.engine.sync(force: force) { _ in }; #expect(chats(b).isEmpty && (own(s)?.filesMoved ?? 0) == 0 && (far(s)?.filesMoved ?? 0) == 0, "\(s)"); #expect(far(s)?.lastSynced == nil && own(s)?.lastSynced == nil, "\(s)")
        }
        #expect(!b.link.commands.contains { $0.contains(Copier.listScript) || $0.contains(Copier.hashScript) })
        for a in try fm.contentsOfDirectory(at: asks.folder, includingPropertiesForKeys: nil) where a.pathExtension == "json" { let p = try Wire.decoder().decode(Asks.Part.self, from: Data(contentsOf: a)); #expect(p.files == 0 && p.error != nil) }
    }
    /// The other Mac changes its mind while this one's chats are on their way.
    @Test func aNoFromTheOtherMacStopsACopyThatIsRunning() async throws {
        let b = try await Bench(); defer { b.done() }; for i in 0..<1500 { try b.write("\(i)\n", b.chat("\(i).jsonl", on: b.home)) }
        let s = try await b.engine.sync(force: false) { m in if m.contains("100 of") { try? b.share { $0.with = [] } } }
        #expect(chats(b).count < 1400 && own(s)?.error?.contains("does not share chats with this Mac") == true, "\(chats(b).count) \(s)")
    }
    /// Its answer got lost while chats were being copied. That is not a no, some were copied, and the next sync does the rest.
    @Test(arguments: ["empty", "cut off", "slow"]) func anAnswerThatGotLostIsNotCalledANo(_ how: String) async throws {
        let b = try await Bench(); defer { b.done() }; for i in 0..<1500 { try b.write("\(i)\n", b.chat("\(i).jsonl", on: b.home)) }
        let lost = Counter(); b.link.beforeRun = { _, c in
            guard lost.value > 0, c.contains(where: { $0.contains(SharedFacts.file) }) else { return nil }
            return .init(status: how == "cut off" ? 255 : how == "slow" ? 15 : 0, out: "", err: "", timedOut: how == "slow")
        }
        let s = try await b.engine.sync(force: false) { m in if m.contains("100 of") { _ = lost.up() } }, said = own(s)?.error ?? "", first = chats(b)
        #expect(said.contains("did not answer") && said.contains("the rest was not copied") && !said.contains("none were") && !said.contains("has not said"), "\(said)")
        #expect((100..<1500).contains(first.count) && own(s)?.filesMoved == first.count && own(s)?.lastSynced == nil, "\(first.count) \(s)")
        b.link.beforeRun = nil; let next = try await b.engine.sync(force: true) { _ in }, all = chats(b)
        #expect(own(next)?.error == nil && all.count == 1500 && Set(all) == Set((0..<1500).map { "\($0)\n" }), "\(all.count) \(next)")
        #expect((0..<1500).allSatisfy { b.read(b.chat("\($0).jsonl", on: b.home)) == "\($0)\n" })
    }
    /// Every shared thread waits for something, as when a drive hangs. A command that worked must not seem to have said nothing.
    @Test func whatAnotherMacSaidArrivesThoughEveryThreadIsBusy() async throws {
        let free = DispatchSemaphore(value: 0), n = 300; for _ in 0..<n { DispatchQueue.global(qos: .utility).async { free.wait() } }
        try await Task.sleep(for: .milliseconds(300)); let r = await Shell.run("/bin/echo", ["hello"], timeout: 60); for _ in 0..<n { free.signal() }
        #expect(r.ok && r.out == "hello\n", "\(r)")
    }
    @Test func aNoIsToldBeforeTheNextSync() async throws {
        let b = try await Bench(); defer { b.done() }; _ = try await b.engine.sync(force: false) { _ in }; func with() throws -> [String]? { try Wire.decoder().decode(SharedFacts.self, from: Data(contentsOf: b.base.appending(path: SharedFacts.file))).with }
        let key = "sync.agreed." + FakeLink.uuid(b.peerHome); #expect(try with() == [FakeLink.uuid(b.peerHome)]); #expect(try await b.context.db.get(key).flatMap(Double.init) ?? 0 > Date().timeIntervalSince1970 - 60)
        try await b.context.config.update { $0.peers[0].syncChats = false }; _ = await b.engine.status(); #expect(try with() == []); #expect(try await b.context.db.get(key) == nil)
        _ = try await b.engine.sync(force: false) { _ in }; #expect(try await b.context.db.get(key) == nil)
    }
    /// Names and state went over, but there is no folder for chats, or it is away. That is not a sync of chats, whatever the other Mac did by itself.
    @Test(arguments: ["none", "away"]) func aSyncWithoutAPlaceForChatsIsNotSuccess(_ what: String) async throws {
        let b = try await Bench(library: what == "away"); defer { b.done() }; if what == "away" { try fm.removeItem(at: b.drive) }; try b.write("theirs\n", b.chat("a.jsonl", on: b.peerHome)); try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "mini", title: "far"))))
        try b.share(library: "another", copied: Date().addingTimeInterval(60)); let s = try await b.engine.sync(force: false) { _ in }
        #expect(own(s)?.error != nil && far(s)?.error != nil && far(s)?.reachable == true && far(s)?.lastSynced == nil && own(s)?.lastSynced == nil && !s.message.contains("Synced with"), "\(s)")
    }

    // MARK: tonight-copies.md
    private func put(_ s: URL, _ size: Int64, _ d: URL, record: FileRecord? = nil, space: Space? = nil) throws -> FileCopy.Result { try FileCopy.put(s, .init(rel: s.lastPathComponent, size: size, mtime: 0, stamp: ""), to: d, record: record, mac: "m", space: space) }
    private func texts(_ d: URL) throws -> Set<String> { Set(try fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil).map { try String(contentsOf: $0, encoding: .utf8) }) }
    private func two() throws -> (live: URL, lib: URL, clean: () -> Void) {
        let d = fm.temporaryDirectory.appending(path: "synckit-" + UUID().uuidString), l = d.appending(path: "lib"); try fm.createDirectory(at: l, withIntermediateDirectories: true); return (d.appending(path: "a.jsonl"), l, { try? FileManager.default.removeItem(at: d) })
    }
    /// The library's copy is edited in place, same length and same second, after it was compared and before it makes way.
    @Test func anEditOfTheLibraryCopyDuringTheSwapStays() throws {
        let (live, lib, clean) = try two(); defer { clean() }; let at = lib.appending(path: "a.jsonl")
        try Data("a\n".utf8).write(to: live); guard case .copied(let r, _) = try put(live, 2, at) else { Issue.record("not copied"); return }
        try Data("a\nc\n".utf8).write(to: live)
        let space = Space(floor: 0) { let h = try? FileHandle(forWritingTo: at); try? h?.write(contentsOf: Data("b\n".utf8)); try? h?.close(); return .max }
        guard case .copied(_, conflict: true) = try put(live, 4, at, record: r, space: space) else { Issue.record("no conflict"); return }
        #expect(try texts(lib) == ["b\n", "a\nc\n"])
    }
    /// A program still has the library's copy open when it makes way, and writes to it afterwards.
    @Test func aCopySomebodyHasOpenStays() throws {
        let (live, lib, clean) = try two(); defer { clean() }; let at = lib.appending(path: "a.jsonl"); try Data("a\n".utf8).write(to: at); try Data("a\nc\n".utf8).write(to: live)
        let h = try FileHandle(forUpdating: at); _ = try put(live, 4, at); try h.seekToEnd(); try h.write(contentsOf: Data("mine\n".utf8)); try h.close()
        #expect(try texts(lib) == ["a\nmine\n", "a\nc\n"])
        try Data("a\nc\nd\n".utf8).write(to: live); _ = try put(live, 6, at); #expect(try texts(lib) == ["a\nmine\n", "a\nc\nd\n"])        // nobody has this one open
    }
    @Test func aFileWrittenAnewSinceItWasListedIsNotCut() throws {
        let (live, lib, clean) = try two(); defer { clean() }; try Data(#"{"x":1}"#.utf8).write(to: live); _ = try put(live, 3, lib.appending(path: "a.jsonl")); #expect(try texts(lib) == [#"{"x":1}"#])
    }
    /// A name like that of our unfinished copies does not make a file ours.
    @Test func aFileThatOnlyLooksLikeOursStays() async throws {
        let b = try await Bench(); defer { b.done() }; try b.write("a\n", b.chat("a.jsonl", on: b.home)); let note = b.copy(".sync-\(FileCopy.short("a.jsonl")).part", of: "pro"); try b.write("a note", note)
        _ = try await b.engine.sync(force: true) { _ in }; try b.write("a\nb\n", b.chat("a.jsonl", on: b.home)); _ = try await b.engine.sync(force: true) { _ in }; #expect(b.read(note) == "a note" && b.read(b.copy("a.jsonl", of: "pro")) == "a\nb\n")
    }
    @Test func aMadeUpNameIsNeverGivenTwice() {
        let all = ["A.jsonl", "a.jsonl", "a.jsonl.same-name-" + FileCopy.short("a.jsonl")].map { FileMeta(rel: $0, size: 1, mtime: 0, stamp: "") }
        let given = Copier.named(all, [:]); #expect(Set(given.map { Copier.fold($0.name) }).count == 3)
        // The same places again, whatever the order, and for one that comes later.
        let seen = Dictionary(uniqueKeysWithValues: given.map { (SyncLedger.key($0.rel), SyncLedger.Entry(source: "", name: $0.name, dest: .init(stamp: "", sha: "", at: 0))) })
        #expect(Copier.named(all.reversed(), seen).map(\.name) == given.map(\.name)); let late = Copier.named([.init(rel: "a.JSONL", size: 1, mtime: 0, stamp: "")], seen)[0].name; #expect(!given.map { Copier.fold($0.name) }.contains(Copier.fold(late)))
    }
    /// A library copy is gone and there is no room to put it back. The next ordinary sync tries again, not one a day later.
    @Test func aRepairThatFailedIsTriedAgainAtOnce() async throws {
        let b = try await Bench(); defer { b.done() }; try b.write("a\n", b.chat("a.jsonl", on: b.home)); _ = try await b.engine.sync(force: false) { _ in }; let kept = b.copy("a.jsonl", of: "pro")
        try fm.removeItem(at: kept); try await b.context.db.run("UPDATE kv SET v='1000' WHERE k LIKE 'sync.looked.%'"); try await b.context.config.update { $0.defaultKeepFreeGB = 100_000 }
        #expect(own(try await b.engine.sync(force: false) { _ in })?.error != nil); try await b.context.config.update { $0.defaultKeepFreeGB = 0 }
        _ = try await b.engine.sync(force: false) { _ in }; #expect(b.read(kept) == "a\n")
    }
    @Test func aLinkInThePlaceOfTheChatsFolderIsNotFollowed() async throws {
        let b = try await Bench(); defer { b.done() }; let theirs = b.root.appending(path: "theirs"); try fm.createDirectory(at: theirs, withIntermediateDirectories: false); try fm.createSymbolicLink(at: b.drive.appending(path: "chats"), withDestinationURL: theirs)
        try b.write("a\n", b.chat("a.jsonl", on: b.home)); #expect(own(try await b.engine.sync(force: true) { _ in })?.error != nil); #expect(try fm.contentsOfDirectory(atPath: theirs.path).isEmpty)
    }
    @Test func antigravityTranscriptsAreCopiedAndNothingBesideThem() async throws {
        let b = try await Bench(); defer { b.done() }; for h in [b.home, b.peerHome] { for v in ["antigravity", "antigravity-cli"] { let d = h.appending(path: ".gemini/\(v)/brain/one"); try b.write(h.lastPathComponent + v, d.appending(path: ".system_generated/logs/transcript.jsonl")); try b.write("page", d.appending(path: "page.html")) } }
        _ = try await b.engine.sync(force: false) { _ in }; #expect(Set(kept(b).values.filter { $0.contains("antigravity") }).count == 4 && !kept(b).values.contains("page"), "\(kept(b))")
    }
    /// Gemini CLI keeps logs, tool output, checkpoints and its programs beside its chats. Neither this Mac's own nor the other Mac's are copied.
    @Test func geminiChatsAreCopiedAndNothingBesideThem() async throws {
        let b = try await Bench(); defer { b.done() }
        let chats = ["p/chats/session-2026-12-30T10-00-a1b2c3d4.jsonl", "p/chats/session-2026-12-29T10-00-e5f6a7b8.json", "p/chats/session-p1/h1.jsonl", "p/.project_root"]
        let others = ["p/logs.json", "p/checkpoint-tag.json", "p/shell_history", "p/tool-outputs/session-p1/out.json", "p/plans/plan.md", "p/chats/notes.json", "p/chats/session-p1/deeper/h2.jsonl", "bin/rg", "bin/chats/session-x.jsonl"]
        var want = Set<String>()
        for h in [b.home, b.peerHome] { for t in [".gemini/tmp", ".cache/.gemini/tmp"] {
            for c in chats { let s = "\(h.lastPathComponent) \(t) \(c)\n"; try b.write(s, h.appending(path: t).appending(path: c)); want.insert(s) }
            for o in others { try b.write("LEFT \(o)\n", h.appending(path: t).appending(path: o)) }
        } }
        let s = try await b.engine.sync(force: false) { _ in }, k = kept(b)
        #expect(Set(k.values.filter { $0.contains(".gemini/tmp") }) == want, "\(s) \(k)")
        #expect(!k.values.contains { $0.hasPrefix("LEFT") } && !k.keys.contains { $0.hasSuffix("logs.json") || $0.contains("tool-outputs") || $0.contains("/bin/") }, "\(k.keys.sorted())")
    }

    // MARK: a full sync on the other Mac
    @Test func aFullSyncIsDoneThereAndSaid() async throws {
        let b = try await Bench(silence: 60), e = try await b.farEngine(silence: 60); defer { b.done() }
        _ = try await b.engine.sync(force: false) { _ in }; _ = try await e.sync(force: true) { _ in }
        try b.write("far\n", b.chat("a.jsonl", on: b.peerHome)); let s = try await b.engine.sync(force: true) { _ in }
        // That Mac may already have copied it by itself when the request came, so the count can be none. The file and its check cannot.
        #expect(b.read(b.drive.appending(path: "chats/mini/claude-projects/a.jsonl")) == "far\n" && s.message.contains("read on both sides") && !s.message.contains(" 0 files were read"), "\(s)")
        #expect(far(s)?.error?.contains("not confirmed") != true)
    }
    /// Real Macs wait 90 seconds for a sign of work. The 1.5 of the other tests is less than a busy Mac may need, so this one gets longer. If they waited for each other, they would do so until the time limit.
    @Test(.timeLimit(.minutes(5))) func twoMacsThatAskEachOtherAtOnceBothFinish() async throws {
        let b = try await Bench(silence: 60), e = try await b.farEngine(silence: 60); defer { b.done() }; let a = b.engine
        _ = try await a.sync(force: false) { _ in }; _ = try await e.sync(force: false) { _ in }
        try b.write("near\n", b.chat("n.jsonl", on: b.home)); try b.write("far\n", b.chat("f.jsonl", on: b.peerHome))
        async let x = a.sync(force: true) { _ in }; async let y = e.sync(force: true) { _ in }; let (p, q) = try await (x, y)
        #expect(far(p)?.error?.contains("not confirmed") != true && q.perPeer.first { $0.id == "pro" }?.error?.contains("not confirmed") != true, "\(p)\n\(q)"); #expect(Set(chats(b)) == ["near\n", "far\n"])
    }
    /// It says it heard, or that it is busy, and nothing more ever comes. That is not a sync.
    @Test func aReplyIsNotAResult() async throws {
        let b = try await Bench(); defer { b.done() }; _ = try await b.engine.sync(force: false) { _ in }; try b.share(library: try library(b), copied: Date())
        try b.installAgentbar(.init(req: "r", text: "A sync is already running.", data: Wire.value(MacSnapshot(id: "mini", title: "far"))))
        let s = try await b.engine.sync(force: true) { _ in }; #expect(far(s)?.error?.contains("not confirmed") == true && far(s)?.filesMoved == 0, "\(s)")
        // It gave up, so the request must not be carried out later for nobody.
        #expect(!((try? fm.contentsOfDirectory(atPath: b.peerBase.appending(path: Asks.name).path)) ?? []).contains { $0.hasSuffix(".ask") })
    }
    @Test func anOldVersionThereIsNotAskedForAFullSync() async throws {
        let b = try await Bench(); defer { b.done() }; _ = try await b.engine.sync(force: false) { _ in }; try b.share(library: try library(b), asks: nil, copied: Date())
        #expect(far(try await b.engine.sync(force: true) { _ in })?.error?.contains("did not start") == true)
    }
    @Test func aRequestIsAnsweredWithItsOwnResultOnly() async throws {
        let b = try await Bench(); defer { b.done() }; let id = UUID().uuidString.lowercased(), asks = Asks(base: b.base), old = UUID().uuidString.lowercased()
        try b.write("", asks.folder.appending(path: id + ".ask")); try b.write("", asks.folder.appending(path: old + ".ask"), at: Date().addingTimeInterval(-7200)); try b.write("x\n", b.chat("a.jsonl", on: b.home))
        _ = try await b.engine.sync(force: false) { _ in }
        func part(_ i: String) throws -> Asks.Part { try Wire.decoder().decode(Asks.Part.self, from: Data(contentsOf: asks.folder.appending(path: i + ".json"))) }
        #expect(try part(id).files == 1 && part(id).library == library(b) && part(id).error == nil); #expect(throws: (any Error).self) { try part(old) }
        // With sharing off here the other Mac hears that, and gets nothing, however it asks.
        let no = UUID().uuidString.lowercased(); try b.write("", asks.folder.appending(path: no + ".ask")); try b.write("y\n", b.chat("b.jsonl", on: b.home)); try await b.context.config.update { $0.syncEnabled = false }
        _ = try await b.engine.sync(force: false) { _ in }; #expect(try part(no).files == 0 && part(no).error?.contains("off") == true); #expect(chats(b) == ["x\n"])
        let json = String(decoding: try Wire.encoder().encode(try part(id)), as: UTF8.self); #expect(Asks.read(.init(status: 0, out: "b\n" + json, err: "", timedOut: false), old)?.part == nil)
    }
    @Test func aSyncThatCopiedNothingDoesNotRepeatOldCounts() async throws {
        let b = try await Bench(); defer { b.done() }; for i in 0..<7 { try b.write("\(i)", b.chat("\(i).jsonl", on: b.home)) }
        #expect(own(try await b.engine.sync(force: true) { _ in })?.filesMoved == 7); try fm.moveItem(at: b.drive, to: b.root.appending(path: "away"))
        let s = try await b.engine.sync(force: true) { _ in }; #expect(own(s)?.filesMoved == 0 && own(s)?.error != nil && far(s)?.error != nil, "\(s)")
    }

    // MARK: answers, names and settings
    @Test func anAnswerToSomethingElseIsNotTaken() async throws {
        let b = try await Bench(); defer { b.done() }; let me = Caller(agent: "t", pid: 1)
        func says(_ a: Answer) throws { let j = String(decoding: try Wire.encoder().encode(a), as: UTF8.self); b.link.beforeRun = { _, c in c.contains(SyncEngine.agentbarScript) ? .init(status: 0, out: j, err: "", timedOut: false) : nil } }
        try says(.init(req: "r_other", text: "Held.")); await #expect { _ = try await b.engine.call(peer: "mini", verb: "hold", args: ["request_id": "mine"], caller: me, timeout: 5) } throws: { ($0 as? Failure)?.code == .unconfirmed && ($0 as? Failure)?.fix?.contains("mine") == true }
        try says(.init(req: "mine", text: "Held.")); #expect(try await b.engine.call(peer: "mini", verb: "hold", args: ["request_id": "mine"], caller: me, timeout: 5).text == "Held.")
        try says(.init(req: "local", error: .init(.usage, "No."))); #expect(try await b.engine.call(peer: "mini", verb: "hold", args: [:], caller: me, timeout: 5).error?.code == .usage)
        try says(.init(req: "x")); await #expect { _ = try await b.engine.call(peer: "mini", verb: "changes", args: [:], caller: me, timeout: 5) } throws: { ($0 as? Failure)?.code == .peerDown }
    }
    @Test func twoFoldersWithOneNameStayApart() async throws {
        let b = try await Bench(); defer { b.done() }; let dirs = ["A/work", "B/work", "C/東京"].map { b.root.appending(path: $0) }
        for (i, d) in dirs.enumerated() { try b.write("\(i)\n", d.appending(path: "projects/p/a.jsonl"), at: Date(timeIntervalSince1970: 1_700_000_000)) }
        try await b.context.config.update { $0.extraClaudeConfigDirs = dirs.map(\.path) }; _ = try await b.engine.sync(force: false) { _ in }
        #expect(chats(b).sorted() == ["0\n", "1\n", "2\n"]); #expect(ChatStore.all(await b.context.config.value).allSatisfy(SyncEngine.isPlainStore))
    }
    @Test func aMinimumNoDriveCanHaveIsNotTakenOver() async throws {
        let b = try await Bench(); defer { b.done() }; let l = [-1, 0, 100_000, 1e10].enumerated().map { ("d\($0.offset)", Config.DriveLabel(label: "L\($0.offset)", purpose: nil, keepFreeGB: $0.element, by: "owner")) }
        try b.share { $0.labels = Dictionary(uniqueKeysWithValues: l) }; let s = try await b.engine.sync(force: false) { _ in }
        #expect(Set(await b.context.config.value.driveLabels.keys) == ["d1", "d2"] && far(s)?.error?.contains("100,000") == true, "\(s)")
    }
    @Test func twoMacsSettleTheSameLabelTheSameWay() async throws {
        let t = Date(timeIntervalSince1970: 1_700_000_000); var x = Config.DriveLabel(label: "Media", purpose: nil, keepFreeGB: 10, by: "owner"), y = x; y.keepFreeGB = 50; x.at = t; y.at = t.addingTimeInterval(0.4)
        let first = SharedFacts.newer(x, than: y); #expect(first != SharedFacts.newer(y, than: x))
        for (mine, theirs) in [(x, y), (y, x)] { let b = try await Bench(); defer { b.done() }; try await b.context.config.update { $0.driveLabels["d"] = mine }; try b.share { $0.labels = ["d": theirs] }
            _ = try await b.engine.sync(force: false) { _ in }; #expect(await b.context.config.value.driveLabels["d"]?.keepFreeGB == (first ? 10 : 50)) }
    }
    @Test func onePartThatCannotBeReadDoesNotHideTheRest() async throws {
        let b = try await Bench(); defer { b.done() }; try b.write(#"{"macID":"mini","title":"Mini","names":{"claude/1":{"name":"Work","at":"2026-01-01T00:00:00Z"}},"labels":7,"chats":"on","asks":true}"#, b.peerBase.appending(path: SharedFacts.file))
        let s = try await b.engine.sync(force: false) { _ in }; #expect(await b.context.config.value.accountNames["claude/1"] == "Work")
        #expect(far(s)?.error?.contains("drive labels") == true && far(s)?.error?.contains("chat folders") == true && far(s)?.lastSynced == nil, "\(s)")
    }
    @Test func aLateReadingDoesNotReplaceANewerOne() async throws {
        let b = try await Bench(); defer { b.done() }; let now = Date(timeIntervalSince1970: 1_790_000_000)          // gone by: a time to come is taken as now
        for (at, title) in [(now, "new"), (now.addingTimeInterval(-60), "late")] { var m = MacSnapshot(id: "mini", title: "x", takenAt: at); m.accounts = [.init(id: title, provider: .claude, displayName: title, signedInOn: [], limits: .unknown("", source: ""))]; try b.installAgentbar(.init(req: "r", data: Wire.value(m))); _ = await b.engine.snapshots(live: true, deadline: Bench.answer) }
        b.link.kill("mini-lan"); b.link.kill("mini-vpn"); #expect(await b.engine.snapshots(live: false, deadline: 1).first?.accounts.first?.id == "new")
    }
    @Test func aChangedKeyIsNamedAsThat() {
        #expect(Why.notReached(.init(status: 255, out: "", err: "WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!\nHost key verification failed.", timedOut: false), host: "mini").contains("changed"))
    }
}

final class Counter: @unchecked Sendable { private let l = NSLock(); private var n = 0; func up() -> Int { l.withLock { n += 1; return n } }; var value: Int { l.withLock { n } } }
/// Does something on the far Mac between the list and the fetch.
struct Swapping: PeerTransport {
    let link: FakeLink, first: @Sendable () -> Void; init(_ l: FakeLink, _ f: @escaping @Sendable () -> Void) { link = l; first = f }
    func open(_ host: String, timeout: TimeInterval) async -> LinkReply { await link.open(host, timeout: timeout) }
    func run(_ host: String, _ command: [String], input: String?, timeout: TimeInterval) async -> LinkReply { await link.run(host, command, input: input, timeout: timeout) }
    func fetch(_ host: String, folder: String, files: [String], into: URL, timeout: TimeInterval) async -> LinkReply { first(); return await link.fetch(host, folder: folder, files: files, into: into, timeout: timeout) }
}
