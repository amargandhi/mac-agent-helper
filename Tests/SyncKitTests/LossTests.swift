import Darwin
import Foundation
import Testing
import HelperCore
@testable import SyncKit

/// Each of these showed a way to lose, mix or hide a chat. All chats, Macs and drives here are made up.
@Suite struct LossTests {
    private let fm = FileManager.default
    /// Every file on the pretend drive, whatever it is called: its path below the drive and what it holds.
    private func kept(_ b: Bench) -> [String: String] {
        var o: [String: String] = [:]
        for case let r as String in fm.enumerator(atPath: b.drive.path) ?? .init() { if let t = b.read(b.drive.appending(path: r)) { o[r] = t } }
        return o
    }
    private func holds(_ b: Bench, _ text: String) -> Bool { kept(b).values.contains(text) }

    // MARK: rewritten files
    @Test func everyVersionOfARewrittenChatIsKept() async throws {
        let b = try await Bench(); defer { b.done() }; let chat = b.chat("p/a.pb", on: b.home)
        let all = ["first", String(repeating: "the long middle version ", count: 50), "short", "", "last one", "first"]
        for t in all { try b.write(t, chat); _ = try await b.engine.sync(force: true) { _ in } }
        for t in all where !t.isEmpty { #expect(holds(b, t), "lost: \(t.prefix(20))") }
        #expect(b.read(chat) == "first")
    }
    /// Same length, same second. Only the date the system itself keeps shows the change.
    @Test func aRewriteOfTheSameLengthInTheSameSecondIsNoticed() async throws {
        let b = try await Bench(); defer { b.done() }; let t = Date(timeIntervalSince1970: 1_700_000_000)
        for h in [b.home, b.peerHome] { try b.write("aaaa\n", b.chat("a.jsonl", on: h), at: t) }
        _ = try await b.engine.sync(force: false) { _ in }
        try b.write("bbbb\n", b.chat("a.jsonl", on: b.home), at: t); try b.write("cccc\n", b.chat("a.jsonl", on: b.peerHome), at: t)
        _ = try await b.engine.sync(force: true) { _ in }
        #expect(holds(b, "bbbb\n") && holds(b, "cccc\n") && holds(b, "aaaa\n"))
    }
    /// The whole file is written again and again while it is copied. A copy that is half one and half the other must never land.
    @Test func aChatRewrittenDuringTheCopyIsNeverMixed() async throws {
        let b = try await Bench(); defer { b.done() }; let n = 24 << 20, chat = b.chat("a.jsonl", on: b.home)
        try b.write(String(repeating: "A", count: n), chat)
        let w = Task.detached { let f = open(chat.path, O_WRONLY); defer { close(f) }; var i = 0
            while !Task.isCancelled { i += 1; let d = [UInt8](repeating: i % 2 == 0 ? 65 : 66, count: 1 << 20); for k in 0..<24 { pwrite(f, d, d.count, off_t(k << 20)) } } }
        for _ in 0..<6 { _ = try await b.engine.sync(force: true) { _ in } }
        w.cancel(); await w.value
        for (name, t) in kept(b) where name.contains("a.jsonl") { #expect(Set(t.utf8).count <= 1, "\(name) is mixed") }
    }
    @Test func aVeryLongNameIsStillKeptTwice() async throws {
        let b = try await Bench(); defer { b.done() }; let chat = b.chat(String(repeating: "n", count: 245) + ".jsonl", on: b.home)
        try b.write("one\n", chat); _ = try await b.engine.sync(force: true) { _ in }
        try b.write("two\n", chat); let s = try await b.engine.sync(force: true) { _ in }
        #expect(holds(b, "one\n") && holds(b, "two\n") && s.perPeer.first { $0.id == "pro" }?.error == nil, "\(s)")
    }

    // MARK: two Macs, two syncs
    /// A copied settings folder gives two Macs the same id. Their chats must not share a folder.
    @Test func twoMacsWithTheSameNameStayApart() async throws {
        let a = try await Bench(), b = try await Bench(); defer { a.done(); b.done() }
        let d = a.drive.path; try await b.context.config.update { $0.roots[0].path = d }
        try a.write("from a\n", a.chat("p/x.jsonl", on: a.home)); try b.write("from b\n", b.chat("p/x.jsonl", on: b.home))
        for _ in 0..<2 { _ = try await a.engine.sync(force: true) { _ in }; _ = try await b.engine.sync(force: true) { _ in } }
        let all = kept(a).filter { $0.key.contains("x.jsonl") }
        #expect(Set(all.values) == ["from a\n", "from b\n"] && all.count == 2 && all.keys.allSatisfy { $0.hasSuffix("/p/x.jsonl") }, "\(all)")
    }
    /// Copies that another Mac fetched are never put where that Mac writes its own.
    @Test func aFetchedCopyHasAFolderOfItsOwn() async throws {
        let b = try await Bench(); defer { b.done() }
        try b.write("far\n", b.chat("a.jsonl", on: b.peerHome)); _ = try await b.engine.sync(force: false) { _ in }
        let at = kept(b).first { $0.value == "far\n" }?.key ?? ""
        #expect(at.contains("a.jsonl") && !at.contains("/mini/") && at.contains("mini"), "\(at)")
    }
    @Test func twoHelpersOnOneMacTakeTurns() async throws {
        let b = try await Bench(); defer { b.done() }
        for i in 0..<300 { try b.write("\(i)\n", b.chat("\(i).jsonl", on: b.home)) }
        let other = SyncEngine(.init(config: b.context.config, db: try Database(path: b.root.appending(path: "db2").path)), transport: b.link, base: b.base, home: b.home.path, look: Bench.look, uuid: FakeLink.uuid(b.home)), one = b.engine; try await other.setCopiesChats(true)
        async let x = one.sync(force: true) { _ in }; async let y = other.sync(force: true) { _ in }
        for s in try await [x, y] { #expect(s.perPeer.first { $0.id == "pro" }.map { $0.error == nil || $0.error!.contains("Another sync") } == true, "\(s)") }
        let all = kept(b).filter { $0.key.hasSuffix(".jsonl") || $0.key.contains("jsonl.") }; #expect(all.count == 300 && Set(all.values).count == 300, "\(all.count)")
    }

    // MARK: names
    @Test func namesThatDifferOnlyInCaseAreBothCopied() async throws {
        let b = try await Bench(); defer { b.done() }
        b.link.odd = [("Chat.jsonl", "big\n"), ("chat.jsonl", "small\n"), ("caf\u{e9}.jsonl", "one\n"), ("cafe\u{301}.jsonl", "two\n")]
        for _ in 0..<3 { _ = try await b.engine.sync(force: true) { _ in } }
        let v = kept(b).filter { $0.key.contains(".jsonl") }
        #expect(Set(v.values) == ["big\n", "small\n", "one\n", "two\n"] && v.count == 4, "\(v)")
    }
    @Test func awkwardNamesDoNotHideOtherChats() async throws {
        let b = try await Bench(); defer { b.done() }
        for n in ["a\r", "b.jsonl", "c\r", "d.jsonl", "#e.jsonl", "p/;f.jsonl"] { try b.write(n, b.chat(n, on: b.peerHome)) }
        let s = try await b.engine.sync(force: true) { _ in }
        for n in ["b.jsonl", "d.jsonl", "#e.jsonl", "p/;f.jsonl"] { #expect(holds(b, n), "\(n)") }
        #expect(s.message.contains("left out"), "\(s.message)")
    }

    // MARK: honest about what was not copied
    @Test func aFolderThatCannotBeReadIsReported() async throws {
        let b = try await Bench(); defer { b.done() }
        let shut = [b.home, b.peerHome].map { b.chat("shut", on: $0) }
        for (h, u) in zip([b.home, b.peerHome], shut) { try b.write("x\n", u.appending(path: "x.jsonl")); try b.write("ok\n", b.chat("p/a.jsonl", on: h)); chmod(u.path, 0) }
        defer { for u in shut { chmod(u.path, 0o700) } }
        let s = try await b.engine.sync(force: true) { _ in }
        #expect(s.perPeer.first { $0.id == "pro" }?.error != nil && s.perPeer.first { $0.id == "mini" }?.error != nil, "\(s.perPeer)")
        #expect(kept(b).values.filter { $0 == "ok\n" }.count == 2)
    }
    @Test func databasesAreNeverCopiedLiveAndThatIsSaid() async throws {
        let b = try await Bench(); defer { b.done() }
        for h in [b.home, b.peerHome] {
            try b.write("SQLite format 3\0 pages", b.chat("p/chat.data", on: h)); try b.write("journal", b.chat("p/x.db-journal", on: h)); try b.write("db", b.chat("p/y.sqlite", on: h))
        }
        for force in [true, false] {
            let s = try await b.engine.sync(force: force) { _ in }
            #expect(kept(b).keys.allSatisfy { !$0.contains("/p/") }, "\(kept(b).keys)"); #expect(s.message.contains("6 live databases"), "\(s.message)")
        }
    }
    @Test func aStoreOnADriveThatIsAwayIsReported() async throws {
        let b = try await Bench(); defer { b.done() }
        let u = b.peerHome.appending(path: ".claude/projects"); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: u.path, withDestinationPath: "/Volumes/Gone-\(UUID().uuidString)/projects")
        #expect(try await b.engine.sync(force: true) { _ in }.perPeer.first { $0.id == "mini" }?.error?.contains("not connected") == true)
    }
    /// The newest chat cannot be read. The older ones are still copied.
    @Test func oneBadFileDoesNotHoldUpTheRest() async throws {
        let b = try await Bench(); defer { b.done() }; let bad = b.chat("new.jsonl", on: b.peerHome)
        try b.write("", bad); truncate(bad.path, off_t(Copier.batchBytes + 1)); chmod(bad.path, 0); defer { chmod(bad.path, 0o600) }
        try b.write("old\n", b.chat("old.jsonl", on: b.peerHome), at: Date().addingTimeInterval(-9000))
        let s = try await b.engine.sync(force: true) { _ in }
        #expect(holds(b, "old\n") && s.perPeer.first { $0.id == "mini" }?.error?.contains("1 files on mini could not be fetched") == true, "\(s)")
    }

    // MARK: reading back
    /// A copy still sitting in memory proves nothing about the drive, so none of it may be there once it was "read back".
    @Test func theCopyIsReadBackFromTheDriveNotFromMemory() async throws {
        let b = try await Bench(); defer { b.done() }
        try b.write(String(repeating: "0123456789\n", count: 300_000), b.chat("a.jsonl", on: b.home)); _ = try await b.engine.sync(force: false) { _ in }
        #expect(inMemory(b.copy("a.jsonl", of: "pro")) == 0)
    }
}

/// The parts below the whole sync, each tried on every kind of drive given in AGENTHELPER_TEST_DRIVES as well.
private let places = [FileManager.default.temporaryDirectory] + (ProcessInfo.processInfo.environment["AGENTHELPER_TEST_DRIVES"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) }
@Suite(.serialized) struct PutTests {
    private let fm = FileManager.default
    private func folder(_ on: URL = FileManager.default.temporaryDirectory) throws -> URL { let u = on.appending(path: ".agenthelper-test-" + UUID().uuidString); try fm.createDirectory(at: u, withIntermediateDirectories: false); return u }
    private func meta(_ u: URL) throws -> FileMeta { let s = try #require(try FileCopy.look(u)); return .init(rel: u.lastPathComponent, size: s.size, mtime: s.mtime, stamp: s.stamp, name: u.lastPathComponent) }
    private func texts(_ d: URL) throws -> Set<String> { Set(try fm.contentsOfDirectory(atPath: d.path).filter { !$0.hasPrefix("._") }.map { try String(contentsOf: d.appending(path: $0), encoding: .utf8) }) }

    @Test(arguments: places) func aDriveWithoutASafeRenameKeepsEverythingToo(_ drive: URL) throws {
        let d = try folder(drive); defer { try? fm.removeItem(at: d) }; let live = fm.temporaryDirectory.appending(path: UUID().uuidString + ".jsonl"), dest = d.appending(path: "a.jsonl"); defer { try? fm.removeItem(at: live) }
        var r: FileRecord?
        func go(_ t: String) throws { try Data(t.utf8).write(to: live); if case .copied(let x, _) = try FileCopy.put(live, meta(live), to: dest, record: r, mac: "m", exclusive: false) { r = x } else { Issue.record("\(t)") } }
        try go("1\n"); try go("1\n2\n"); #expect(try texts(d) == ["1\n2\n"]); try go("other\n"); #expect(try texts(d) == ["1\n2\n", "other\n"])
        #expect(try String(contentsOf: dest, encoding: .utf8) == "other\n")
        #expect(throws: SyncProblem.self) { try FileCopy.move(live, toNew: dest, false) }; #expect(throws: SyncProblem.self) { try FileCopy.move(live, toNew: dest) }
        #expect(try texts(d) == ["1\n2\n", "other\n"] && fm.fileExists(atPath: live.path))
    }
    /// A drive that cannot answer is not an empty drive.
    @Test func noAnswerIsNotAbsence() throws {
        let d = try folder(); defer { chmod(d.path, 0o700); try? fm.removeItem(at: d) }; let a = d.appending(path: "a"); try Data("x".utf8).write(to: a); chmod(d.path, 0)
        #expect(throws: SyncProblem.self) { _ = try FileCopy.look(a) }; #expect(try FileCopy.look(fm.temporaryDirectory.appending(path: "none-\(UUID())")) == nil)
    }
    /// Stopped after the library's version had stepped aside and before the new one arrived.
    @Test func aStopHalfwayLosesNothing() throws {
        let d = try folder(); defer { try? fm.removeItem(at: d) }; let live = d.appending(path: "live.jsonl"), lib = try { let l = d.appending(path: "lib"); try fm.createDirectory(at: l, withIntermediateDirectories: false); return l }()
        try Data("old\n".utf8).write(to: FileCopy.beside(lib.appending(path: "live.jsonl"), "conflict-m", Date()));
        try Data("new\n".utf8).write(to: live); _ = try FileCopy.put(live, meta(live), to: lib.appending(path: "live.jsonl"), record: nil, mac: "m"); #expect(try texts(lib) == ["old\n", "new\n"])
    }
    @Test func aFileWrittenAgainAtEveryStepIsTakenOnceAnHour() throws {
        let d = try folder(); defer { try? fm.removeItem(at: d) }; let live = fm.temporaryDirectory.appending(path: UUID().uuidString + ".pb"), dest = d.appending(path: "a.pb"); defer { try? fm.removeItem(at: live) }
        try Data("one".utf8).write(to: live); guard case .copied(let r, _) = try FileCopy.put(live, meta(live), to: dest, record: nil, mac: "m") else { Issue.record("not copied"); return }
        try Data("two".utf8).write(to: live); guard case .waits = try FileCopy.put(live, meta(live), to: dest, record: r, mac: "m") else { Issue.record("did not wait"); return }; #expect(try texts(d) == ["one"])
        guard case .copied = try FileCopy.put(live, meta(live), to: dest, record: r, mac: "m", now: Date().addingTimeInterval(3700)) else { Issue.record("waited too long"); return }; #expect(try texts(d) == ["one", "two"])
        // A clock that jumped back must not make it wait for ever.
        try Data("six".utf8).write(to: live); var ahead = try #require(try FileCopy.look(dest).map { FileRecord(stamp: $0.stamp, sha: "", at: Int64.max / 2) }); ahead.sha = try FileCopy.hash(dest, 3)
        guard case .copied = try FileCopy.put(live, meta(live), to: dest, record: ahead, mac: "m") else { Issue.record("waited for ever"); return }
    }
    @Test func aCopyThatHungKeepsTheNextSyncOut() async throws {
        let b = try await Bench(); defer { b.done() }; try b.write("a\n", b.chat("a.jsonl", on: b.home))
        var hung = SyncLock(b.base.appending(path: "sync.lock")); #expect(hung != nil)
        #expect(try await b.engine.sync(force: true) { _ in }.message.contains("Another sync is still running") && b.read(b.copy("a.jsonl", of: "pro")) == nil)
        hung = nil; _ = try await b.engine.sync(force: true) { _ in }; #expect(b.read(b.copy("a.jsonl", of: "pro")) == "a\n")
    }
    /// The library's copy was deleted. Once a day an ordinary sync looks for that as well.
    @Test func aLibraryCopyThatWentIsPutBack() async throws {
        let b = try await Bench(); defer { b.done() }; let kept = b.copy("a.jsonl", of: "pro"); try b.write("a\n", b.chat("a.jsonl", on: b.home))
        _ = try await b.engine.sync(force: false) { _ in }; try fm.removeItem(at: kept); try await b.context.db.run("UPDATE kv SET v='1000' WHERE k LIKE 'sync.looked.%'")
        _ = try await b.engine.sync(force: false) { _ in }; #expect(b.read(kept) == "a\n")
    }

    /// Two Macs whose chats grow, shrink, are written again and are deleted at random, with a connection that fails and copies that are damaged.
    /// Whatever a chat held at a sync that worked must still be the start of some file in the library.
    @Test(arguments: places, [1, 2, 3] as [UInt64]) func whateverHappensNothingThatWasCopiedIsLost(_ drive: URL, _ seed: UInt64) async throws {
        let b = try await Bench(); defer { b.done() }; let d = try folder(drive); defer { try? fm.removeItem(at: d) }; try await b.context.config.update { $0.roots[0].path = d.path; $0.roots[0].kind = .external }
        struct Dice: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s ^ (s >> 29) } }
        var dice = Dice(s: seed), was: [String: Data] = [:]; let names = ["a.jsonl", "p/b.jsonl", "p/s/subagents/c.jsonl", "p/note.md", "q/d.pb"]
        for step in 0..<40 {
            for h in [b.home, b.peerHome] { for n in names where Int.random(in: 0..<3, using: &dice) == 0 {
                let u = b.chat(n, on: h); var x = (try? Data(contentsOf: u)) ?? Data()
                switch Int.random(in: 0..<9, using: &dice) {
                case 0: x = x.prefix(Int.random(in: 0...max(0, x.count), using: &dice)) + Data()
                case 1: x = Data("again \(step) \(n)\n".utf8)
                case 2: try? fm.removeItem(at: u); continue
                case 3: x += Data("half a li".utf8)
                case 4 where !x.isEmpty: x[0] ^= 1
                default: x += Data("line \(step)\n".utf8)
                }
                try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !fm.fileExists(atPath: u.path) { fm.createFile(atPath: u.path, contents: nil) }; let f = try FileHandle(forWritingTo: u); try f.truncate(atOffset: 0); try f.write(contentsOf: x); try f.close()
            } }
            b.link.damage = Int.random(in: 0..<4, using: &dice) == 0; for h in ["mini-lan", "mini-vpn"] { if Int.random(in: 0..<4, using: &dice) == 0 { b.link.kill(h) } else { b.link.revive(h) } }
            await b.engine.dropRoutes(); let s = try await b.engine.sync(force: true) { _ in }
            let mine = s.perPeer.first { $0.id == "pro" }; let far = s.perPeer.first { $0.id == "mini" }; #expect((mine?.error == nil) == (far?.reachable == true), "step \(step): \(s)")      // a Mac that does not answer has not agreed
            let farOK = far?.reachable == true && !b.link.damage
            for (h, good) in [(b.home, mine?.error == nil), (b.peerHome, farOK)] where good { for n in names { if let x = try? Data(contentsOf: b.chat(n, on: h)) { was["\(step) \(h.lastPathComponent) \(n)"] = x } } }
        }
        var all: [Data] = []; for case let r as String in fm.enumerator(atPath: d.path) ?? .init() where !r.contains("/._") { if let x = try? Data(contentsOf: d.appending(path: r)) { all.append(x) } }
        #expect(was.count > 150); for (k, x) in was { #expect(all.contains { $0.starts(with: x) }, "lost: \(k)") }
    }
}

/// With AGENTHELPER_TEST_IMAGES set, these make small disk images of their own, pull them out during a copy, and fill them up.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["AGENTHELPER_TEST_IMAGES"] != nil)) struct ImageTests {
    private let fm = FileManager.default
    private struct Image { let file: URL, at: URL
        init(_ root: URL, _ kind: String, mb: Int) async throws {
            file = root.appending(path: "d.dmg"); at = root.appending(path: "mounted"); try FileManager.default.createDirectory(at: at, withIntermediateDirectories: true)
            let r = await Shell.run("/usr/bin/hdiutil", ["create", "-size", "\(mb)m", "-fs", kind, "-volname", "AHTEST", "-layout", "NONE", file.path], timeout: 60); try #require(r.ok, "\(r)"); try await attach()
        }
        func attach() async throws { let r = await Shell.run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-mountpoint", at.path, file.path], timeout: 60); try #require(r.ok, "\(r)") }
        func detach() async { _ = await Shell.run("/usr/bin/hdiutil", ["detach", "-force", at.path], timeout: 60) }
    }
    private func all(_ u: URL) -> [Data] { var o: [Data] = []; for case let r as String in fm.enumerator(atPath: u.path) ?? .init() where !r.contains("/._") { if let x = try? Data(contentsOf: u.appending(path: r)) { o.append(x) } }; return o }

    @Test(arguments: ["ExFAT", "APFS", "Case-sensitive APFS", "MS-DOS FAT32"]) func aDrivePulledOutMidCopyLosesNothing(_ kind: String) async throws {
        let b = try await Bench(); defer { b.done() }; let i = try await Image(b.root, kind, mb: 200)
        try await b.context.config.update { $0.roots[0].path = i.at.path; $0.roots[0].driveID = Library.driveID(i.at.path) }
        var was: [Data] = []; _ = try await b.engine.sync(force: true) { _ in }
        for round in 0..<8 {
            for n in 0..<24 { let u = b.chat("\(n).jsonl", on: b.home); var x = round % 3 == 2 && n % 5 == 0 ? Data() : (try? Data(contentsOf: u)) ?? Data(); x += Data(String(repeating: "round \(round) chat \(n)\n", count: 8000).utf8); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try x.write(to: u) }
            let e = b.engine; async let s = e.sync(force: true) { _ in }; try await Task.sleep(for: .milliseconds(30 + 60 * round)); await i.detach(); let r = try await s
            #expect(all(i.at).isEmpty, "wrote to the empty folder under a drive that had gone")
            if r.perPeer.first(where: { $0.id == "pro" })?.error == nil { for n in 0..<24 { was.append(try Data(contentsOf: b.chat("\(n).jsonl", on: b.home))) } }
            _ = try await b.engine.sync(force: true) { _ in }; #expect(all(i.at).isEmpty, "wrote to the empty folder under a drive that had gone")
            try await i.attach(); let there = all(i.at); for x in was { #expect(there.contains { $0.starts(with: x) }, "round \(round)") }
            let next = try await b.engine.sync(force: true) { _ in }; #expect(next.perPeer.first { $0.id == "pro" }?.error == nil, "\(next)")
            for n in 0..<24 { was.append(try Data(contentsOf: b.chat("\(n).jsonl", on: b.home))) }
        }
        let there = all(i.at); for x in was { #expect(there.contains { $0.starts(with: x) }) }; await i.detach()
    }
    /// A large chat of another Mac, broken off, gone on with and grown, on drives that cannot share bytes between two files.
    @Test(arguments: ["ExFAT", "MS-DOS FAT32"]) func aLargeChatGoesOnOnThisKindOfDrive(_ kind: String) async throws {
        let b = try await Bench(); defer { b.done() }; let i = try await Image(b.root, kind, mb: 100); try await b.context.config.update { $0.roots[0].path = i.at.path; $0.roots[0].driveID = Library.driveID(i.at.path) }
        try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "mini", title: "Mini")))); let chat = b.chat("big.jsonl", on: b.peerHome); try b.write((0..<400_000).map { "line \($0) of a chat\n" }.joined(), chat)
        b.link.most = 5_000_000; _ = try await b.engine.sync(force: false) { _ in }; b.link.most = nil; let copy = i.at.appending(path: "chats/mini-copied-by-pro/claude-projects/big.jsonl")
        #expect(b.link.tries.map(\.had).prefix(2) == [0, 5_000_000]); #expect(try Data(contentsOf: copy) == Data(contentsOf: chat)); let had = Int64(try Data(contentsOf: chat).count)
        try b.write((b.read(chat) ?? "") + String(repeating: "more\n", count: 20_000), chat); let s = try await b.engine.sync(force: false) { _ in }
        #expect(b.link.tries.last?.had == had && b.link.tries.last?.sent == 100_000 && s.perPeer.first { $0.id == "mini" }?.error == nil, "\(b.link.tries) \(s)"); #expect(try Data(contentsOf: copy) == Data(contentsOf: chat))
        #expect(all(i.at).filter { $0.count > 1_000_000 }.count == 1); await i.detach()
    }
    @Test(arguments: ["ExFAT", "APFS"]) func aFullDriveLosesNothing(_ kind: String) async throws {
        let b = try await Bench(); defer { b.done() }; let i = try await Image(b.root, kind, mb: 24); try await b.context.config.update { $0.roots[0].path = i.at.path }
        for n in 0..<6 { try b.write(String(repeating: "first \(n)\n", count: 60_000), b.chat("\(n).jsonl", on: b.home)) }; _ = try await b.engine.sync(force: true) { _ in }
        let was = (0..<6).map { Data(String(repeating: "first \($0)\n", count: 60_000).utf8) }; for x in was { #expect(all(i.at).contains(x)) }
        // Too much in all, though each file alone seems to fit when it is asked about.
        for n in 0..<6 { let u = b.chat("\(n).jsonl", on: b.home); try b.write((b.read(u) ?? "") + String(repeating: "more \(n)\n", count: 700_000), u) }
        let t = await Copier(library: Library(id: "x", folder: i.at.appending(path: "chats"), root: i.at, floor: 0, onInternalDisk: false, device: try #require(Library.device(i.at.path))), ledger: .init(db: b.context.db, library: "x"), mac: "pro", folder: "pro", force: true).copyOwn(ChatStore.usual[0], home: b.home.path) { _ in }
        #expect(t.failed > 0); for x in was { #expect(all(i.at).contains { $0.starts(with: x) }) }; await i.detach()
    }
    @Test func aDifferentDriveWithTheSameNameIsNotUsed() async throws {
        let b = try await Bench(); defer { b.done() }; let i = try await Image(b.root, "APFS", mb: 30); try await b.context.config.update { $0.roots[0].path = i.at.path; $0.roots[0].driveID = UUID().uuidString }
        try b.write("a\n", b.chat("a.jsonl", on: b.home)); #expect(try await b.engine.sync(force: true) { _ in }.message.contains("not connected")); #expect(!fm.fileExists(atPath: i.at.path + "/chats")); await i.detach()
    }
}

/// How many pages of a file the system holds in memory now.
func inMemory(_ u: URL) -> Int {
    let f = open(u.path, O_RDONLY); defer { close(f) }; var s = stat(); fstat(f, &s); let n = Int(s.st_size), page = Int(getpagesize())
    guard n > 0, let p = mmap(nil, n, PROT_READ, MAP_SHARED, f, 0), p != MAP_FAILED else { return -1 }; defer { munmap(p, n) }
    var v = [CChar](repeating: 0, count: (n + page - 1) / page); guard mincore(p, n, &v) == 0 else { return -1 }
    return v.filter { $0 & 1 != 0 }.count
}
