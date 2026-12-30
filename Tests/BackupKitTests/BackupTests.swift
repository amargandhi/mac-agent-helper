import Foundation
import HelperCore
import Testing
@testable import BackupKit

struct Fixture {
    let base: URL
    var source: URL { base.appending(path: "source") }
    var destination: URL { base.appending(path: "backup") }
    var chat: URL { source.appending(path: "one.jsonl") }
    var engine: BackupEngine { BackupEngine(source: source, destination: destination) }

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    }

    func clean() { try? FileManager.default.removeItem(at: base) }

    func entries(_ name: String = "chats") throws -> [Entry] {
        let dir = destination.appending(path: name)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        return try files.filter { $0.pathExtension == "manifest" }.sorted { $0.path < $1.path }.flatMap {
            try JSONDecoder().decode([Entry].self, from: Data(contentsOf: $0))
        }
    }

    func write(_ string: String, to url: URL? = nil) throws {
        try string.write(to: url ?? chat, atomically: true, encoding: .utf8)
    }

    func restore(_ engine: BackupEngine, id: String = "one") async throws -> String {
        let url = try await engine.restore(id, to: base.appending(path: UUID().uuidString))
        return try String(contentsOf: url, encoding: .utf8)
    }
}

struct BackupTests {
    @Test func appendAndRestart() async throws {
        let f = try Fixture()
        defer { f.clean() }
        let original = String(repeating: "initial message\n", count: 265_000)
        try f.write(original)
        let first = try await f.engine.backup()
        #expect(first.health == .ok)
        #expect(first.message.contains("one fault can take both"))
        let engine = f.engine
        #expect(await engine.status().sources.first?.saved == 1)
        _ = try await engine.backup()
        #expect(try f.entries().count == 1)
        try f.write(original + "tail")
        _ = try await engine.backup()
        let entries = try f.entries()
        #expect(entries.count == 2)
        #expect(entries.first?.parts.count == 2)
        #expect(entries.first?.parts.first?.name.hasSuffix(".lzfse") == true)
        #expect(entries.first?.parts.first?.name == entries.last?.parts.first?.name)
        #expect(entries.last?.parts.last?.bytes == 4)
        #expect(try await f.restore(engine) == original + "tail")
        #expect(try await f.restore(engine, id: entries[0].version.uuidString) == original)
    }

    @Test func rewriteShrinkAndVanish() async throws {
        let f = try Fixture()
        defer { f.clean() }
        let engine = f.engine
        try f.write("abcdef")
        _ = try await engine.backup()
        try f.write("different and longer")
        _ = try await engine.backup()
        #expect(try f.entries().last?.parts.count == 1)
        #expect(try await f.restore(engine) == "different and longer")
        try f.write("new")
        let shrunk = try await engine.backup()
        #expect(shrunk.sources.first?.error?.contains("shortened") == true)
        try FileManager.default.removeItem(at: f.chat)
        let missing = try await engine.backup()
        #expect(missing.health != .ok)
        #expect(missing.sources.first?.error?.contains("vanished") == true)
        #expect(try await f.restore(engine) == "new")
        #expect(try await f.restore(engine, id: f.entries()[0].version.uuidString) == "abcdef")
    }

    @Test func refusesExistingFolderAndCorruption() async throws {
        let f = try Fixture()
        defer { f.clean() }
        try f.write("saved")
        let engine = f.engine
        _ = try await engine.backup()
        await #expect(throws: Failure.self) { try await engine.restore("one", to: f.source) }
        let part = try #require(f.entries().first?.parts.first?.name)
        try f.write("bad", to: f.destination.appending(path: "chats/" + part))
        let output = f.base.appending(path: "restored")
        await #expect(throws: Failure.self) { try await engine.restore("one", to: output) }
        #expect(!FileManager.default.fileExists(atPath: output.appending(path: "one.jsonl").path))
        #expect(try String(contentsOf: f.chat, encoding: .utf8) == "saved")
    }

    @Test func missingRootWritesNothing() async throws {
        let f = try Fixture()
        defer { f.clean() }
        let config = try ConfigStore(url: f.base.appending(path: "config.json"))
        let engine = BackupEngine(HelperContext(config: config, db: try Database(path: ":memory:")))
        let initial = try await engine.backup()
        #expect(initial.health == .problem)
        #expect(initial.message.contains("No folder for saved chats"))
        let gone = f.base.appending(path: "absent")
        try await config.update {
            $0.libraryRootID = "away"
            $0.roots = [StorageRoot(id: "away", title: "Away", kind: .external, driveID: nil, path: gone.path)]
        }
        #expect(try await engine.backup().health == .problem)
        #expect(!FileManager.default.fileExists(atPath: gone.path))

        var local = Config(macID: "mini", macTitle: "Mini")
        local.libraryRootID = "library"
        local.defaultKeepFreeGB = 0
        local.roots = [StorageRoot(id: "library", title: "Test", kind: .local, driveID: nil, path: f.base.path)]
        let plan = try BackupPlan(config: local, db: Database(path: ":memory:"), sourceHome: f.source)
        let fm = FileManager.default
        for dir in [".claude/projects", ".codex/sessions", ".codex/archived_sessions",
                    ".gemini/antigravity/conversations", ".t3/userdata"] {
            try fm.createDirectory(at: f.source.appending(path: dir), withIntermediateDirectories: true)
        }
        let t3 = try Database(path: f.source.appending(path: ".t3/userdata/statev2.sqlite").path)
        try await t3.run("CREATE TABLE projection_thread_messages(text TEXT)")
        try f.write("chat", to: f.source.appending(path: ".claude/projects/one.jsonl"))
        let result = try await plan.run { _ in }
        #expect(result.health == .ok)
        #expect(result.destination == f.destination.appending(path: "mini").path)
        #expect(try f.entries("mini/claude-projects").count == 1)
    }

    @Test func followsStoreLinkButNeverChildLinks() async throws {
        let f = try Fixture()
        defer { f.clean() }
        let link = f.base.appending(path: "moved")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.source)
        try f.write("chat")
        try FileManager.default.createSymbolicLink(at: f.source.appending(path: "other.jsonl"), withDestinationURL: f.chat)
        let engine = BackupEngine(source: link, destination: f.destination)
        #expect(try await engine.backup().sources.first?.found == 1)
        #expect(try await f.restore(engine) == "chat")
    }

    @Test func refusesDestinationLinks() async throws {
        let f = try Fixture()
        defer { f.clean() }
        try f.write("chat")
        let other = f.base.appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: f.destination, withDestinationURL: other)
        #expect(try await f.engine.backup().health == .problem)
        #expect(try FileManager.default.contentsOfDirectory(atPath: other.path).isEmpty)
    }

    @Test func setupAllowList() async throws {
        let f = try Fixture()
        defer { f.clean() }
        let json = #"{"env":{"test":"marker"},"model":"sonnet","oauthAccount":"marker","mcpServers":{"name":"marker"},"permissions":{"defaultMode":"plan","api_key":"marker"},"hooks":["marker"]}"#
        try f.write(json, to: f.source.appending(path: "settings.json"))
        try f.write("marker", to: f.source.appending(path: "auth.json"))
        try f.write("instructions", to: f.source.appending(path: "AGENTS.md"))
        try f.write("model = \"example\"\n[env]\nmodel = \"marker\"", to: f.source.appending(path: "config.toml"))
        let skills = f.source.appending(path: "skills/demo")
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        try f.write("guide", to: skills.appending(path: "SKILL.md"))
        try f.write("marker", to: skills.appending(path: "access-token.md"))
        let engine = BackupEngine(sources: ["setup": f.source], destination: f.destination)
        #expect(try await engine.backup().sources.first?.saved == 2)
        #expect(try f.entries("setup").map(\.path).sorted() == ["AGENTS.md", "skills/demo/SKILL.md"])
        #expect(try await f.restore(engine, id: "skills/demo/SKILL.md") == "guide")
    }

    @Test func codexArchiveAndCompression() async throws {
        let f = try Fixture()
        defer { f.clean() }
        let archive = f.base.appending(path: "archive")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false)
        let id = UUID().uuidString.lowercased(), name = "rollout-2026-01-01T00-00-00-\(id).jsonl", live = f.source.appending(path: name)      // as Codex names them
        try f.write("hello", to: live)
        let engine = BackupEngine(sources: ["codex-sessions": f.source, "codex-archive": archive],
                                  destination: f.destination)
        _ = try await engine.backup()
        // Single-segment zstd frame containing one raw block.
        let frame = Data([0x28,0xb5,0x2f,0xfd,0x20,5,0x29,0,0]) + Data("hello".utf8)
        try frame.write(to: archive.appending(path: name + ".zst"))
        try FileManager.default.removeItem(at: live)
        let result = try await engine.backup()
        #expect(result.health == .ok)
        let entries = try f.entries("codex-sessions")
        #expect(entries.first?.parts.first?.name == entries.last?.parts.first?.name)
        #expect(try await f.restore(engine, id: id) == "hello")
    }

    @Test func rehydratesFromDrive() async throws {
        let f = try Fixture()
        defer { f.clean() }
        try f.write("hello")
        for n in 1...34 {
            try f.write("another message", to: f.source.appending(path: "chat-\(n).jsonl"))
        }
        _ = try await f.engine.backup()
        let other = BackupEngine(sources: ["chats": f.source], destination: f.destination,
                                 manifest: f.base.appending(path: "other.sqlite"))
        #expect(try await f.restore(other) == "hello")
        #expect(try await other.backup().health == .ok)
        #expect(try f.entries().count == 35)
        #expect(try await f.restore(other, id: "chat-34") == "another message")
    }
}

extension BackupTests {
    @Test func statusTracksTheOldestChange() async throws {
        let f = try Fixture()
        defer { f.clean() }
        let engine = f.engine
        try f.write("first")
        let before = await engine.status()
        #expect(before.sources.first?.found == 1 && before.sources.first?.saved == 0)
        #expect(!FileManager.default.fileExists(atPath: f.destination.path))
        _ = try await engine.backup()
        try f.write("second")
        try f.write("new", to: f.source.appending(path: "two.jsonl"))
        let date = Date().addingTimeInterval(-13 * 3600)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: f.chat.path)
        let pending = await engine.status()
        #expect(pending.health == .problem)
        let report = try #require(pending.sources.first)
        #expect(report.found == 2 && report.skipped == 2 && report.saved == 0)
        let oldest = try #require(report.oldestUnprotected)
        #expect(abs(oldest.timeIntervalSince(date)) < 1)
        #expect(try await engine.backup().health == .ok)
        #expect(await engine.status().sources.first?.oldestUnprotected == nil)
        try FileManager.default.removeItem(at: f.source)
        #expect(await engine.status().health != .ok)
    }
}

extension BackupTests {
    @Test func setupRejectsEmbeddedCredentials() async throws {
        let f = try Fixture()
        defer { f.clean() }
        let engine = BackupEngine(sources: ["setup": f.source], destination: f.destination)
        try f.write("export API_KEY=marker", to: f.source.appending(path: "CLAUDE.md"))
        let status = try await engine.backup()
        #expect(status.health != .ok)
        #expect(status.sources.first?.skipped == 1)
        #expect(try f.entries("setup").isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.destination.appending(path: "setup").path).isEmpty)
    }
}
