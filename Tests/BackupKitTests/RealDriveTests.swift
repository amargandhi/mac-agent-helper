import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// Set AGENTHELPER_TEST_DRIVES to folders on real drives (split by ":") to run the same checks there.
private let drives = [FileManager.default.temporaryDirectory] +
    (ProcessInfo.processInfo.environment["AGENTHELPER_TEST_DRIVES"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) }

@Suite struct RealDriveTests {
    @Test(arguments: drives) func backsUpAndRestoresOnThisKindOfDrive(_ drive: URL) async throws {
        let f = try Fixture(); defer { f.clean() }
        let there = drive.appending(path: ".agenthelper-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: there, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: there) }
        let project = f.source.appending(path: "-Users-me-author-token-site")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let chat = project.appending(path: "one.jsonl"), text = String(repeating: "a line of chat\n", count: 400_000)
        try f.write(text, to: chat)
        let engine = BackupEngine(sources: ["claude-projects": f.source], destination: there.appending(path: "backup"),
                                  manifest: f.base.appending(path: "m.sqlite"))
        let first = try await engine.backup()
        #expect(first.health == .ok && first.sources.first?.saved == 1, "\(first)")
        // What macOS leaves beside files on drives without extended attributes.
        let folder = there.appending(path: "backup/claude-projects")
        let manifest = try #require(FileManager.default.contentsOfDirectory(atPath: folder.path).first { $0.hasSuffix(".manifest") && !$0.hasPrefix(".") })
        try Data("x".utf8).write(to: folder.appending(path: "._" + manifest))
        let h = try FileHandle(forWritingTo: chat); try h.seekToEnd(); try h.write(contentsOf: Data("tail\n".utf8)); try h.close()
        let second = try await engine.backup()
        #expect(second.health == .ok, "\(second)")
        #expect(try await f.restore(engine) == text + "tail\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasSuffix(".partial") || $0.hasPrefix("._") })
    }

    @Test func toolsNeverUsedAreNotAFaultAndTheSpareRoomIsKept() async throws {
        let f = try Fixture(); defer { f.clean() }
        var c = Config(macID: "mini", macTitle: "Mini"); c.libraryRootID = "l"; c.defaultKeepFreeGB = 0
        c.roots = [StorageRoot(id: "l", title: "T", kind: .local, driveID: nil, path: f.base.path)]
        let sessions = f.source.appending(path: ".codex/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try f.write("chat\n", to: sessions.appending(path: "a.jsonl"))
        let db = try Database(path: ":memory:")
        for _ in 0..<2 {
            let r = try await BackupPlan(config: c, db: db, sourceHome: f.source).run { _ in }
            #expect(r.health == .ok, "\(r)")
        }
        try f.write("more\n", to: sessions.appending(path: "b.jsonl")); c.defaultKeepFreeGB = 100_000
        let full = try await BackupPlan(config: c, db: db, sourceHome: f.source).run { _ in }
        #expect(full.health == .problem && full.sources.first?.error?.contains("keep free") == true)
        #expect(try f.entries("mini/codex-sessions").count == 1)
        try FileManager.default.removeItem(at: sessions); c.defaultKeepFreeGB = 0
        #expect(try await BackupPlan(config: c, db: db, sourceHome: f.source).run { _ in }.health == .problem)
    }

    /// A chat that an agent keeps writing to during the backup: what is saved is always a true start of it.
    @Test func aChatBeingWrittenIsSavedWhole() async throws {
        let f = try Fixture(); defer { f.clean() }
        try f.write(String(repeating: "0123456789\n", count: 1_500_000))
        let chat = f.chat
        let writer = Task.detached {
            let h = try FileHandle(forWritingTo: chat); defer { try? h.close() }; try h.seekToEnd()
            while !Task.isCancelled { try h.write(contentsOf: Data("0123456789\n".utf8)); usleep(500) }
        }
        let engine = f.engine
        for _ in 0..<4 { let r = try await engine.backup(); #expect(r.sources.first?.error == nil && r.sources.first?.saved == 1, "\(r)") }
        writer.cancel(); _ = try? await writer.value
        let saved = try await f.restore(engine), live = try String(contentsOf: chat, encoding: .utf8)
        #expect(live.utf8.starts(with: saved.utf8) && saved.utf8.count >= 16_500_000)
    }
}
