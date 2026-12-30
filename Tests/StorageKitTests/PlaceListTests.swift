import Foundation
import Testing
@testable import StorageKit
import HelperCore

@Suite(.serialized, .timeLimit(.minutes(3))) struct PlaceListTests {
    @Test func twoFoldersAddedAtOnceNeverShareAnID() async throws {
        let b = try await Bench(); let e = b.engine
        async let one = try? e.addRoot(.init(id: "ssd", title: "SSD", kind: .local, driveID: nil, path: b.drive + "/first")); async let two = try? e.addRoot(.init(id: "ssd", title: "SSD", kind: .local, driveID: nil, path: b.drive + "/second"))
        _ = await (one, two); let all = await b.context.config.value.roots; #expect(!all.isEmpty && Set(all.map(\.id)).count == all.count)
        async let x = try? e.addRoot(.init(id: "same", title: "Same", kind: .local, driveID: nil, path: b.drive + "/same")); async let y = try? e.addRoot(.init(id: "same", title: "Same", kind: .local, driveID: nil, path: b.drive + "/same"))
        let (p, q) = await (x, y); #expect(p?.id == "same" || q?.id == "same"); #expect(await b.context.config.value.roots.filter { $0.path == b.drive + "/same" }.count == 1)
    }
    /// `show storage claude` works, so somebody types the same word here. The refusal says which words there are.
    @Test func anUnknownStoreIsAnsweredWithTheKnownOnes() async throws {
        let b = try await Bench(files: 1)
        let e = await #expect(throws: Failure.self) { try await b.engine.plan(store: "claude", to: nil) }
        #expect(e?.code == .notFound && e?.fix?.contains("claude-projects") == true, "\(e?.fix ?? "")")
    }
    /// Copies kept inside a chat folder would be copied again at every pass, also when the tool makes that folder later.
    @Test func aPlaceInsideAChatFolderThatIsNotThereYetIsRefused() async throws {
        let b = try await Bench(files: 1), fm = FileManager.default; try await b.context.config.update { $0.extraClaudeConfigDirs = [b.base + "/work"] }
        try fm.createDirectory(atPath: b.home + "/.codex", withIntermediateDirectories: true); try fm.createSymbolicLink(atPath: b.base + "/short", withDestinationPath: b.home + "/.codex")
        func add(_ p: String) async throws { _ = try await b.engine.addRoot(.init(id: "", title: "Archive", kind: .local, driveID: nil, path: p)) }
        for p in [b.home + "/.codex/sessions/Archive", b.home + "/.codex/sessions", b.home + "/.gemini/antigravity/brain/a/b", b.base + "/work/projects/Archive", b.base + "/short/Sessions/Archive"] {
            let e = await #expect(throws: Failure.self) { try await add(p) }; #expect(e?.message.contains("That folder is inside") == true, "\(p)")
        }
        #expect(try fm.contentsOfDirectory(atPath: b.home + "/.codex").isEmpty && !fm.fileExists(atPath: b.base + "/work")); #expect(await b.context.config.value.roots.isEmpty)
        for p in ["/.codex/sessions-old", "/.claude/projects-old", "/.codex/Archive"] { try await add(b.home + p) }; #expect(await b.context.config.value.roots.count == 3)
    }
    /// Another drive with the same name, at the very same path. Choosing the folder again names the drive that is there now, and the first one keeps its own line.
    @Test func anotherDriveUnderTheSameNameGetsALineOfItsOwn() async throws {
        let b = try await Bench(), name = "ahtest-" + UUID().uuidString.prefix(8), at = "/Volumes/" + name; func image(_ n: Int) -> String { b.base + "/d\(n).dmg" }
        func disk(_ a: [String]) throws { let t = Process(); t.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); t.arguments = a + ["-quiet"]; try t.run(); t.waitUntilExit(); try #require(t.terminationStatus == 0) }
        for n in 1...2 { try disk(["create", "-size", "24m", "-fs", "APFS", "-volname", name, image(n)]) }; defer { try? disk(["detach", at, "-force"]) }
        func add() async throws -> StorageRoot { try await b.engine.addRoot(.init(id: "ssd", title: "SSD", kind: .external, driveID: nil, path: at + "/AgentHelper")) }
        try disk(["attach", image(1), "-nobrowse"]); let one = try await add(); #expect(try await add().id == one.id); try disk(["detach", at, "-force"]); #expect(try await add().id == one.id, "nothing is there: the one that is known")
        try disk(["attach", image(2), "-nobrowse"]); let two = try await add(); #expect(two.id != one.id && two.driveID != one.driveID && two.path == one.path); #expect(try await add().id == two.id); try disk(["detach", at, "-force"])
        try disk(["attach", image(1), "-nobrowse"]); #expect(try await add().id == one.id); #expect(await b.context.config.value.roots.count == 2)
    }
}
