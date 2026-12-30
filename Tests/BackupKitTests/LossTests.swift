import Darwin
import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// Each of these showed a way for a backup to miss, cut short or hide a chat. Everything here is made up.
@Suite struct LossTests {
    private let fm = FileManager.default
    private func t3(_ f: Fixture) async throws -> (Database, BackupEngine) {
        let u = f.source.appending(path: "statev2.sqlite"), db = try Database(path: u.path)
        try await db.run("CREATE TABLE projection_thread_messages(message_id TEXT, thread_id TEXT, text TEXT, updated_at TEXT)")
        return (db, BackupEngine(sources: ["t3": u], destination: f.destination))
    }
    private func parts(_ f: Fixture, _ s: String = "chats") throws -> [URL] {
        try fm.contentsOfDirectory(at: f.destination.appending(path: s), includingPropertiesForKeys: nil).filter { ["raw", "lzfse"].contains($0.pathExtension) }
    }

    /// T3 adds a message when it starts and fills it in as the words arrive.
    @Test func aMessageThatGrewAfterItWasSavedIsSavedAgain() async throws {
        let f = try Fixture(); defer { f.clean() }; let (db, engine) = try await t3(f)
        try await db.run("INSERT INTO projection_thread_messages VALUES('1','a','The ans','1')"); _ = try await engine.backup()
        try await db.run("UPDATE projection_thread_messages SET text='The answer is forty-two.', updated_at='2'")
        let r = try await engine.backup()
        #expect(r.health == .ok && r.sources.first?.saved == 1, "\(r)"); #expect(try await f.restore(engine, id: "t3").contains("forty-two"))
        let n = try f.entries("t3").count; _ = try await engine.backup(); #expect(try f.entries("t3").count == n)
    }
    /// SQLite gives a new row the number of a deleted last one.
    @Test func aNewMessageInAnOldPlaceIsSaved() async throws {
        let f = try Fixture(); defer { f.clean() }; let (db, engine) = try await t3(f)
        for i in 1...3 { try await db.run("INSERT INTO projection_thread_messages VALUES('\(i)','a','text \(i)','1')") }
        _ = try await engine.backup()
        try await db.run("DELETE FROM projection_thread_messages WHERE message_id='3'"); try await db.run("INSERT INTO projection_thread_messages VALUES('4','a','text 4','1')")
        _ = try await engine.backup(); let all = try await f.restore(engine, id: "t3")
        #expect(all.contains("text 4") && all.contains("text 3"))
    }
    /// Someone tidied the drive, or it lost a file. The next backup must put things right and say so.
    @Test func aMissingPieceIsSavedAgain() async throws {
        let f = try Fixture(); defer { f.clean() }; let engine = f.engine
        try f.write("one\n"); try f.write("two\n", to: f.source.appending(path: "two.jsonl")); _ = try await engine.backup()
        for p in try parts(f) { try fm.removeItem(at: p) }
        let r = try await engine.backup(); #expect(r.sources.first?.error?.contains("missing") == true, "\(r)")
        #expect(try await f.restore(engine) == "one\n"); #expect(try await f.restore(engine, id: "two") == "two\n")
        #expect(try await engine.backup().health == .ok)
    }
    @Test func aDamagedPieceIsFoundWithoutRestoring() async throws {
        let f = try Fixture(); defer { f.clean() }; let engine = f.engine
        try f.write("one\n"); _ = try await engine.backup(); try Data("rot!".utf8).write(to: #require(try parts(f).first))
        let r = try await engine.backup(); #expect(r.sources.first?.error?.contains("damaged") == true, "\(r)")
        #expect(try await f.restore(engine) == "one\n")
    }
    /// The live chat has gone as well, so the damage cannot be put right. That must be said each time, not once.
    @Test func damageThatCannotBeRepairedStaysReported() async throws {
        let f = try Fixture(); defer { f.clean() }; let engine = f.engine
        try f.write("one\n"); try f.write("two\n", to: f.source.appending(path: "two.jsonl")); _ = try await engine.backup()
        for p in try parts(f) { try Data("rot!".utf8).write(to: p) }; try fm.removeItem(at: f.chat)
        for _ in 0..<3 { #expect(try await engine.backup().sources.first?.error?.contains("damaged") == true) }
        #expect(try await f.restore(engine, id: "two") == "two\n")
    }
    @Test func oneDamagedListDoesNotLockAwayTheOtherChats() async throws {
        let f = try Fixture(); defer { f.clean() }
        try f.write("one\n"); _ = try await f.engine.backup(); try f.write("two\n", to: f.source.appending(path: "two.jsonl")); _ = try await f.engine.backup()
        let lists = try fm.contentsOfDirectory(at: f.destination.appending(path: "chats"), includingPropertiesForKeys: nil).filter { $0.pathExtension == "manifest" }.sorted { $0.path < $1.path }
        let one = try #require(try f.entries().first).version.uuidString; try Data("rot".utf8).write(to: lists[1])
        let fresh = BackupEngine(sources: ["chats": f.source], destination: f.destination, manifest: f.base.appending(path: "new.sqlite"))
        #expect(try await f.restore(fresh, id: one) == "one\n")       // by name is refused: the lost list may have held a newer one
        #expect(try await fresh.backup().sources.first?.error?.contains("damaged") == true); #expect(try await f.restore(fresh, id: "two") == "two\n"); #expect(try await f.restore(fresh) == "one\n")
    }
    @Test func twoBackupsAtOnceDoNotSpoilEachOther() async throws {
        let f = try Fixture(); defer { f.clean() }
        for i in 0..<120 { try f.write("chat \(i)\n", to: f.source.appending(path: "c\(i).jsonl")) }
        let a = f.engine, b = BackupEngine(sources: ["chats": f.source], destination: f.destination, manifest: f.base.appending(path: "b.sqlite"))
        async let x = a.backup(); async let y = b.backup(); _ = try await (x, y)
        let last = BackupEngine(sources: ["chats": f.source], destination: f.destination, manifest: f.base.appending(path: "c.sqlite"))
        #expect(try await last.backup().health == .ok); #expect(try await f.restore(last, id: "c119") == "chat 119\n")
    }
    @Test func aFolderThatCannotBeReadDoesNotStopTheRest() async throws {
        let f = try Fixture(); defer { f.clean() }; let shut = f.source.appending(path: "shut")
        for d in ["a", "shut", "z"] { try fm.createDirectory(at: f.source.appending(path: d), withIntermediateDirectories: true); try f.write(d, to: f.source.appending(path: d + "/\(d).jsonl")) }
        chmod(shut.path, 0); defer { chmod(shut.path, 0o700) }
        let r = try await f.engine.backup(); #expect(r.health == .problem && r.sources.first?.saved == 2, "\(r)")
    }
    /// Claude keeps long tool results and its memory beside the chats, and the chats point to them.
    @Test func whatClaudeKeepsBesideItsChatsIsSavedOrNamed() async throws {
        let f = try Fixture(); defer { f.clean() }; let d = f.source.appending(path: "p/s/tool-results"); try fm.createDirectory(at: d, withIntermediateDirectories: true)
        try f.write("long result", to: d.appending(path: "t1.txt")); try f.write("SQLite format 3\0", to: d.appending(path: "odd.bin")); try f.write("x", to: d.appending(path: "access-token.txt")); try f.write("chat\n", to: f.source.appending(path: "p/s.jsonl"))
        let engine = BackupEngine(sources: ["claude-projects": f.source], destination: f.destination), r = try await engine.backup()
        #expect(r.health == .ok && r.message.contains("2 other files"), "\(r)"); #expect(try await f.restore(engine, id: "p/s/tool-results/t1.txt") == "long result")
    }
    /// The Mac that made the backup is gone. Its chats must come back on another one.
    @Test func anotherMacsBackupCanBeRestored() async throws {
        let f = try Fixture(); defer { f.clean() }
        func plan(_ mac: String, _ home: URL) throws -> BackupPlan {
            var c = Config(macID: mac, macTitle: mac); c.libraryRootID = "l"; c.defaultKeepFreeGB = 0; c.roots = [.init(id: "l", title: "T", kind: .local, driveID: nil, path: f.base.path)]
            return try BackupPlan(config: c, db: Database(path: ":memory:"), sourceHome: home)
        }
        let dir = f.source.appending(path: ".claude/projects"); try fm.createDirectory(at: dir, withIntermediateDirectories: true); try f.write("old mac\n", to: dir.appending(path: "gone.jsonl"))
        _ = try await plan("old", f.source).run { _ in }
        let home = f.base.appending(path: "new home"); try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let u = try await plan("new", home).restore("gone", to: f.base.appending(path: "out"), mac: "old"); #expect(try String(contentsOf: u, encoding: .utf8) == "old mac\n")
    }
    @Test func twoMacsWithTheSameNameBackUpApart() async throws {
        let f = try Fixture(); defer { f.clean() }
        func mac(_ writer: String) throws -> (URL, BackupPlan) {
            var c = Config(macID: "pro", macTitle: "Pro"); c.libraryRootID = "l"; c.defaultKeepFreeGB = 0; c.roots = [.init(id: "l", title: "T", kind: .local, driveID: nil, path: f.base.path)]
            let home = f.base.appending(path: "home " + writer), dir = home.appending(path: ".claude/projects"); try fm.createDirectory(at: dir, withIntermediateDirectories: true); try f.write("from \(writer)\n", to: dir.appending(path: "x.jsonl"))
            return (home, try BackupPlan(config: c, db: Database(path: ":memory:"), sourceHome: home, writer: writer))
        }
        let a = try mac("aaaa").1; #expect(try await a.run { _ in }.health == .ok); let b = try mac("bbbb").1; #expect(try await b.run { _ in }.health == .ok); #expect(try await mac("aaaa").1.run { _ in }.health == .ok)
        #expect(a.destination != b.destination)
        for (p, t) in [(a, "aaaa"), (b, "bbbb")] { #expect(try String(contentsOf: await p.restore("x", to: f.base.appending(path: "out " + t)), encoding: .utf8) == "from \(t)\n") }
        await #expect(throws: ArchiveError.taken) { _ = try await BackupPlan(sources: b.sources, destination: a.destination, local: f.base.appending(path: "z.sqlite")).run { _ in } }
    }
    /// Chats grow, shrink, are written again and go at random, and pieces on the drive are lost now and then. What a backup said it
    /// saved must come back in full, unless its own piece was lost since.
    @Test(arguments: [FileManager.default.temporaryDirectory] + (ProcessInfo.processInfo.environment["AGENTHELPER_TEST_DRIVES"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) }, [1, 2, 3] as [UInt64])
    func whateverHappensWhatWasSavedComesBack(_ drive: URL, _ seed: UInt64) async throws {
        let f = try Fixture(); defer { f.clean() }; let there = drive.appending(path: ".agenthelper-test-" + UUID().uuidString); try fm.createDirectory(at: there, withIntermediateDirectories: false); defer { try? fm.removeItem(at: there) }
        struct Dice: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s ^ (s >> 29) } }
        var dice = Dice(s: seed), was: [(String, Data)] = []; let names = ["a.jsonl", "p/b.jsonl", "p/s/subagents/c.jsonl", "p/note.md"], to = there.appending(path: "backup")
        let engine = BackupEngine(sources: ["claude-projects": f.source], destination: to, manifest: f.base.appending(path: "m.sqlite"))
        for step in 0..<40 {
            for n in names where Bool.random(using: &dice) {
                let u = f.source.appending(path: n); var x = (try? Data(contentsOf: u)) ?? Data()
                switch Int.random(in: 0..<8, using: &dice) {
                case 0: x = Data(x.prefix(Int.random(in: 0...x.count, using: &dice)))
                case 1: x = Data("again \(step) \(n)\n".utf8)
                case 2: try? fm.removeItem(at: u); continue
                default: x += Data("line \(step)\n".utf8)
                }
                try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try x.write(to: u)
            }
            let folder = to.appending(path: "claude-projects")
            if step == 20 { for p in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where p.pathExtension == "raw" || p.pathExtension == "lzfse" { try fm.removeItem(at: p) }; was = [] }
            let r = try await engine.backup(), s = try #require(r.sources.first); #expect(s.saved == s.found, "step \(step): \(r)")
            for n in names { if let x = try? Data(contentsOf: f.source.appending(path: n)) { was.append((n, x)) } }
        }
        // As another Mac would read it: from the drive alone.
        let m = try await Manifest(folder: to.appending(path: "claude-projects"), db: Database(path: ":memory:"), create: false); var held: [String: [Data]] = [:]
        for e in m.entries where m.whole(e) { var d = Data(); for p in e.parts { d += try p.load(from: m.folder) }; #expect(digest(d) == e.hash); held[e.path, default: []].append(d) }
        #expect(was.count > 50); for (n, x) in was { #expect(held[n]?.contains(x) == true, "\(n)") }
        #expect(try fm.contentsOfDirectory(atPath: m.folder.url.path).allSatisfy { !$0.hasSuffix(".partial") || $0.hasPrefix("._") })
    }
    /// A copy still sitting in memory proves nothing about the drive.
    @Test func thePiecesAreReadBackFromTheDriveNotFromMemory() async throws {
        let f = try Fixture(); defer { f.clean() }
        var g = SystemRandomNumberGenerator(); try Data((0..<3_000_000).map { _ in UInt8.random(in: 0...255, using: &g) }).write(to: f.chat); _ = try await f.engine.backup()
        for p in try parts(f) { #expect(inMemory(p) == 0) }
    }
    private func inMemory(_ u: URL) -> Int {
        let f = open(u.path, O_RDONLY); defer { close(f) }; var s = stat(); fstat(f, &s); let n = Int(s.st_size), page = Int(getpagesize())
        guard n > 0, let p = mmap(nil, n, PROT_READ, MAP_SHARED, f, 0), p != MAP_FAILED else { return -1 }; defer { munmap(p, n) }
        var v = [CChar](repeating: 0, count: (n + page - 1) / page); guard mincore(p, n, &v) == 0 else { return -1 }
        return v.filter { $0 & 1 != 0 }.count
    }
}
