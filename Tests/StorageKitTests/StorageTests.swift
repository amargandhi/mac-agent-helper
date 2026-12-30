import Foundation
import Testing
import HelperCore
@testable import StorageKit

/// Set AH_TEST_DRIVE to a folder on a mounted network drive to run the same tests against it.
/// A small home folder with Claude chats in it, a drive folder, and an engine. All in a temp folder.
final class Bench: @unchecked Sendable {
    let base: String, home: String, drive: String, projects: String; let real: String?; let context: HelperContext; var engine: StorageEngine
    init(files: Int = 30) async throws {
        base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path + "/ah-" + UUID().uuidString.prefix(8)
        home = base + "/home"; real = ProcessInfo.processInfo.environment["AH_TEST_DRIVE"].map { $0 + "/ah-test-" + UUID().uuidString.prefix(8) }; drive = real ?? base + "/drive"; projects = home + "/.claude/projects"
        let fm = FileManager.default; try fm.createDirectory(atPath: projects + "/one/memory", withIntermediateDirectories: true); try fm.createDirectory(atPath: projects + "/empty", withIntermediateDirectories: true); try fm.createDirectory(atPath: drive, withIntermediateDirectories: true)
        for i in 0..<files { try Data((0..<(i * 3 + 1)).map { "{\"n\":\($0),\"f\":\(i)}\n" }.joined().utf8).write(to: URL(fileURLWithPath: projects + "/one/chat\(i).jsonl")) }
        try Data("notes".utf8).write(to: URL(fileURLWithPath: projects + "/one/memory/note.md")); try Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7) }).write(to: URL(fileURLWithPath: projects + "/one/big.bin"))
        let config = try ConfigStore(url: URL(fileURLWithPath: base + "/config.json"))
        try await config.update { $0.macID = "test-mac"; $0.defaultKeepFreeGB = 0 }
        context = HelperContext(config: config, db: try Database(path: base + "/db.sqlite")); engine = StorageEngine(context, home: home)
    }
    deinit { if let real { try? FileManager.default.removeItem(atPath: real) }; try? FileManager.default.removeItem(atPath: base) }
    func root(_ name: String = "nas") async throws -> String { try await engine.addRoot(.init(id: name, title: name, kind: real == nil ? .local : .network, driveID: nil, path: drive + "/" + name)).id }
    func restart() { engine = StorageEngine(context, home: home) }
    func read(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "" }
    func append(_ p: String, _ t: String) { let f = open(p, O_WRONLY | O_APPEND | O_CREAT, 0o600); _ = t.withCString { write(f, $0, strlen($0)) }; close(f) }
    /// What the files named `<name>.<word>-…` hold.
    func beside(_ name: String, _ word: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: projects + "/one")) ?? []).filter { $0.hasPrefix("\(name).\(word)-test-mac-") }.sorted().map { read(projects + "/one/" + $0) } }
    func contents(_ root: String) throws -> [String: String] { Dictionary(uniqueKeysWithValues: try FS.walk(root).filter { $0.e.kind == .file }.map { ($0.rel, try Hash.file(root + "/" + $0.rel).sha) }) }
}
let store = "claude-projects"

@Suite(.serialized, .timeLimit(.minutes(3))) struct StorageTests {
    @Test func movesKeepsDatesAndComesBack() async throws {
        let b = try await Bench(), before = try b.contents(b.projects), one = b.projects + "/one/chat5.jsonl"
        FS.setDates(one, mtime: 1_700_000_000_123_456_789); chmod(one, 0o640)
        let nas = try await b.root(), ssd = try await b.root("ssd")
        let r = try await b.engine.move(store: store, to: nas) { _ in }
        #expect(r.phase == .switched && r.rootID == nas && r.keptOriginal != nil)
        #expect(FS.readlink(b.projects) == b.drive + "/nas/test-mac/claude-projects")
        #expect(try b.contents(b.projects + "/") == before)
        let e = try #require(FS.lstat(r.resolvedPath + "/one/chat5.jsonl")); #expect(abs(e.mtime - 1_700_000_000_123_456_789) < 1000 && (b.real != nil || e.mode == 0o640))
        #expect(FS.lstat(r.resolvedPath + "/empty")?.kind == .dir)
        #expect(await b.context.config.value.storeRoots[store] == nas)
        // To a third place, then home again.
        #expect(try await b.engine.move(store: store, to: ssd) { _ in }.rootID == ssd)
        #expect(try b.contents(FS.readlink(b.projects)!) == before)
        let back = try await b.engine.move(store: store, to: nil) { _ in }
        #expect(back.phase == .original && FS.lstat(b.projects)?.kind == .dir); #expect(try b.contents(b.projects) == before)
        #expect(FS.lstat(one)?.mode == 0o640)      // the permissions come back even from a drive that cannot hold them
        for _ in 0..<3 { #expect(try await b.engine.deleteKeptOriginal(store: store) > 0) }       // one at a time
        #expect(try b.contents(b.projects) == before); #expect(await b.engine.status().stores.first { $0.id == store }?.keptOriginal == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.home + "/.claude") == ["projects"])
    }

    /// One program opens the file each time, another keeps it open from before the move until after it.
    @Test func writersLoseNoLine() async throws {
        let b = try await Bench(), nas = try await b.root(), path = b.projects + "/one/live.jsonl", held = b.projects + "/one/held.jsonl"
        b.append(held, "{\"h\":-1}\n"); let fd = open(held, O_WRONLY | O_APPEND); let go = Flag()
        let writer = Task.detached { () -> Int in var n = 0; while !go.stop { b.append(path, "{\"n\":\(n)}\n"); let t = "{\"h\":\(n)}\n"; _ = t.withCString { write(fd, $0, strlen($0)) }; n += 1; usleep(300) }; return n }
        _ = try await b.engine.move(store: store, to: nas) { _ in }
        try await Task.sleep(for: .milliseconds(200)); go.stop = true; let n = await writer.value; close(fd)
        b.append(held, "{\"h\":\"new\"}\n"); _ = await b.engine.tick(); _ = await b.engine.tick()
        let live = Set(b.read(path).split(separator: "\n")), h = Set(b.read(held).split(separator: "\n"))
        #expect(n > 50); #expect((0..<n).allSatisfy { live.contains("{\"n\":\($0)}") }); #expect((-1..<n).allSatisfy { h.contains("{\"h\":\($0)}") }); #expect(h.contains("{\"h\":\"new\"}"))
        #expect(b.read(path).split(separator: "\n").count == n); #expect(try await b.engine.deleteKeptOriginal(store: store) > 0)
    }

    @Test(arguments: ["copied", "verified", "placed", "ready", "swapped", "switched"], [true, false])
    func crashAnywhereResumesOrRollsBack(at step: String, outward: Bool) async throws {
        let b = try await Bench(), nas = try await b.root()
        if !outward { _ = try await b.engine.move(store: store, to: nas) { _ in } }
        let before = try b.contents(b.projects + "/"), target = outward ? nas : nil
        await b.engine.testing(crashAt: step)
        await #expect(throws: StorageEngine.Crash.self) { try await b.engine.move(store: store, to: target) { _ in } }
        #expect(try b.contents(b.projects + "/") == before)      // works even before the restart
        b.restart(); b.append(b.projects + "/one/chat1.jsonl", "{\"after\":1}\n"); _ = await b.engine.tick()
        let s = try #require(await b.engine.status().stores.first { $0.id == store }), done = ["ready", "swapped", "switched"].contains(step)     // a checked copy that was waiting switches by itself
        #expect(s.rootID == (done ? target : (outward ? nil : nas)))
        if !done { _ = try await b.engine.move(store: store, to: target) { _ in } }
        _ = await b.engine.tick(); let after = try b.contents(b.projects + "/")
        #expect(b.read(b.projects + "/one/chat1.jsonl").hasSuffix("{\"after\":1}\n"))
        #expect(before.allSatisfy { $0.key == "one/chat1.jsonl" || after[$0.key] == $0.value } && after.count == before.count)
        #expect(try await b.engine.deleteKeptOriginal(store: store) > 0)
    }

    @Test func targetVanishingHalfwayLeavesTheOriginal() async throws {
        let b = try await Bench(files: 200), nas = try await b.root(), before = try b.contents(b.projects)
        for step in ["copied", "verified", "placed", "ready"] {
            await b.engine.testing(during: { [drive = b.drive] in if $0 == step { rename(drive + "/nas", drive + "/gone") } })
            let failed = await #expect(throws: Failure.self) { try await b.engine.move(store: store, to: nas) { _ in } }
            if failed == nil { break }
            #expect(FS.lstat(b.projects)?.kind == .dir); #expect(try b.contents(b.projects) == before); rename(b.drive + "/gone", b.drive + "/nas")
        }
        await b.engine.testing(); #expect(try await b.engine.move(store: store, to: nas) { _ in }.phase == .switched)
    }

    @Test func awayThenBackKeepsBothSides() async throws {
        let b = try await Bench(), nas = try await b.root(), chat = b.projects + "/one/chat3.jsonl"
        _ = try await b.engine.move(store: store, to: nas) { _ in }; let old = b.read(chat)
        rename(b.drive + "/nas", b.drive + "/off"); #expect(await b.engine.tick().contains { $0.kind == "storage-away" })
        #expect(await b.engine.status().stores.first { $0.id == store }?.phase == .away)
        try FileManager.default.createDirectory(atPath: b.projects + "/one/memory", withIntermediateDirectories: true); try FileManager.default.createDirectory(atPath: b.projects + "/two", withIntermediateDirectories: true)
        b.append(chat, "{\"away\":1}\n"); b.append(b.projects + "/two/new.jsonl", "{\"new\":1}\n"); try Data("local".utf8).write(to: URL(fileURLWithPath: b.projects + "/one/memory/note.md"))
        let there = b.drive + "/off/test-mac/claude-projects/one/"; try Data("drive".utf8).write(to: URL(fileURLWithPath: there + "memory/note.md"))
        b.restart(); rename(b.drive + "/off", b.drive + "/nas"); let events = await b.engine.tick(); #expect(events.contains { $0.kind == "storage-back" } && events.contains { $0.kind == "storage-kept" })
        #expect(b.read(chat) == old); #expect(b.beside("chat3", "from") == ["{\"away\":1}\n"]); #expect(b.read(b.projects + "/two/new.jsonl") == "{\"new\":1}\n")
        #expect(b.read(b.projects + "/one/memory/note.md") == "drive")
        let kept = try FileManager.default.contentsOfDirectory(atPath: b.projects + "/one/memory").first { $0.hasPrefix("note.from-test-mac-") }; #expect(b.read(b.projects + "/one/memory/" + (kept ?? "none")) == "local")
        #expect(FS.readlink(b.projects)?.hasPrefix(b.drive + "/nas") == true); _ = await b.engine.tick(); #expect(b.read(chat) == old && b.beside("chat3", "from").count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.home + "/.claude").contains { $0.contains(".agenthelper-away-") })      // kept
    }

    @Test(arguments: ["away-noted", "away-linked", "back-copied", "back-linked", "back-placed"]) func crashWhileAway(at step: String) async throws {
        let b = try await Bench(), nas = try await b.root(), chat = b.projects + "/one/chat3.jsonl"
        _ = try await b.engine.move(store: store, to: nas) { _ in }; let old = b.read(chat)
        rename(b.drive + "/nas", b.drive + "/off"); if step.hasPrefix("away") { await b.engine.testing(crashAt: step) }; _ = await b.engine.tick()
        b.restart(); _ = await b.engine.tick(); mkdir(b.projects + "/one", 0o700); b.append(chat, "{\"away\":1}\n")
        rename(b.drive + "/off", b.drive + "/nas"); if step.hasPrefix("back") { await b.engine.testing(crashAt: step) }; _ = await b.engine.tick()
        b.restart(); _ = await b.engine.tick(); _ = await b.engine.tick()
        #expect(b.read(chat) == old); #expect(b.beside("chat3", "from") == ["{\"away\":1}\n"]); #expect(FS.readlink(b.projects)?.hasPrefix(b.drive + "/nas") == true)
        #expect(await b.engine.status().stores.first { $0.id == store }?.phase == .switched)
    }

    @Test func deleteRefusedOnAnyMismatch() async throws {
        let b = try await Bench(), nas = try await b.root(), r = try await b.engine.move(store: store, to: nas) { _ in }, kept = try #require(r.keptOriginal), before = try b.contents(kept)
        let f = r.resolvedPath + "/one/chat9.jsonl", good = try Data(contentsOf: URL(fileURLWithPath: f)); var bad = good; bad[3] ^= 1; try bad.write(to: URL(fileURLWithPath: f))
        await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store) }
        try good.write(to: URL(fileURLWithPath: f)); unlink(r.resolvedPath + "/one/big.bin")
        await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store) }
        #expect(try b.contents(kept) == before)
        rename(b.drive + "/nas", b.drive + "/off"); await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store) }; #expect(try b.contents(kept) == before)
    }

    @Test func refusesWhatIsNotSafe() async throws {
        let b = try await Bench(files: 2), nas = try await b.root()
        FileManager.default.createFile(atPath: b.projects + "/one/state.sqlite", contents: Data("x".utf8))
        #expect(try await b.engine.plan(store: store, to: nas).blockers.count == 1); await #expect(throws: Failure.self) { try await b.engine.move(store: store, to: nas) { _ in } }; unlink(b.projects + "/one/state.sqlite")
        for (kind, path) in [(StorageRoot.Kind.network, "/Volumes/ah-not-here/x"), (.network, b.home + "/plain"), (.external, "/Volumes/ah-not-here"), (.local, b.projects + "/inside")] {
            await #expect(throws: Failure.self) { try await b.engine.addRoot(.init(id: "x", title: "x", kind: kind, driveID: nil, path: path)) } }
        #expect(FS.lstat("/Volumes/ah-not-here") == nil && FS.lstat(b.home + "/plain") == nil)
        #expect(try await b.engine.plan(store: store, to: nas).blockers.isEmpty)
        #expect(Set(await b.engine.status().stores.map(\.id)) == [store])
        await #expect(throws: Failure.self) { try await b.engine.move(store: "nope", to: nas) { _ in } }
    }

    @Test func oddNamesAndCapitalsAreSpotted() {
        let e = Entry(kind: .file, size: 1, mtime: 0, mode: 0, dev: 0)
        #expect(Probe.caseClash([("a/B", e), ("a/b", e), ("c", e)]) == ["a/b"]); #expect(Probe.oddNames([("a/x:y", e), ("ok.txt", e), ("dot.", e)]) == ["dot.", "x:y"])
    }
}
final class Wrote: @unchecked Sendable { private let l = NSLock(); private var v = 0; var n: Int { get { l.withLock { v } } set { l.withLock { v = newValue } } } }
final class Flag: @unchecked Sendable { private let l = NSLock(); private var v = false; var stop: Bool { get { l.withLock { v } } set { l.withLock { v = newValue } } } }
