import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// Real disk images of our own, because what is tested here is what macOS says of a drive.
@Suite(.serialized) struct FollowTests {
    private func tool(_ p: String, _ a: [String]) throws -> Int32 { let t = Process(); t.executableURL = URL(fileURLWithPath: p); t.arguments = a; t.standardOutput = FileHandle.nullDevice; t.standardError = FileHandle.nullDevice; try t.run(); t.waitUntilExit(); return t.terminationStatus }
    /// Runs with a drive of this kind, and takes it away again whatever happens.
    private func drive(_ kind: String, _ f: (URL, String) async throws -> Void) async throws {
        let name = "AHF" + UUID().uuidString.prefix(6), file = FileManager.default.temporaryDirectory.appending(path: name + ".sparseimage"); defer { try? FileManager.default.removeItem(at: file) }
        guard try tool("/usr/bin/hdiutil", ["create", "-quiet", "-type", "SPARSE", "-size", "200m", "-fs", kind, "-volname", name, "-layout", "GPTSPUD", file.path]) == 0, try tool("/usr/bin/hdiutil", ["attach", file.path, "-quiet", "-nobrowse", "-noautoopen"]) == 0 else { Issue.record("no disk image could be made here"); return }
        defer { for n in [name, name + "-B"] where FileManager.default.fileExists(atPath: "/Volumes/" + n) { _ = try? tool("/usr/bin/hdiutil", ["detach", "/Volumes/" + n, "-force", "-quiet"]) } }
        try await f(URL(fileURLWithPath: "/Volumes/" + name), name)
    }
    private func rig(_ top: URL, _ level: String) async throws -> (CopyRig, URL) {
        let r = try await CopyRig(), u = top.appending(path: "saved here"); try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); r.place = u; let id = try #require(CopyDrive.volume(u.path))
        try await r.config.update { $0.roots = [StorageRoot(id: "ssd", title: "SSD", kind: .external, driveID: id, path: u.path)] }; try await r.on(["history.level": .string(level)]); return (r, u)
    }

    /// Most sticks and many drives come as exFAT. There an empty file has no number of its own, and saving took every list for somebody else's.
    @Test(arguments: ["ExFAT", "MS-DOS FAT32", "HFS+"], ["light", "core", "all"]) func savingWorksOnEveryKindOfDrive(_ kind: String, _ level: String) async throws {
        try await drive(kind) { top, _ in
            let (r, u) = try await rig(top, level), odd = ".claude/projects/-work-film/s1/tool-results/caf\u{E9} \u{304C}.txt"; try r.write(r.chat, CopyRig.said("one")); try r.write(odd, "tool words")
            for n in 0..<3 { r.clock += 700; if n > 0 { try r.append(r.chat, CopyRig.said("more \(n)")) }; let s = await r.engine().run("asked"); #expect(s.problems.isEmpty && s.waitingFor == nil && s.lastChecked == r.clock, "\(kind) \(level) \(n): \(s.waitingFor?.text ?? "") \(s.problems.map(\.text)) \(s.originals?.waitingFor ?? "")"); #expect(s.originals?.tools.allSatisfy { $0.waiting == 0 } != false) }
            let to = r.top.appending(path: "back"); _ = try await r.engine().restore("s1", to: to); #expect(FileManager.default.fileExists(atPath: to.path))
            if level != "light" { let p = u.appending(path: level == "all" ? "originals/pro/claude/projects/-work-film/s1.jsonl" : "core/pro/claude/projects/-work-film/s1.jsonl"); #expect(try String(contentsOf: p, encoding: .utf8).contains("more 2")) }
        }
    }
    @Test func aDriveWithAnotherNameIsStillTheSameOne() async throws {
        try await drive("APFS") { top, name in
            let (r, _) = try await rig(top, "core"), e = r.engine(); try r.write(r.chat, CopyRig.said("one")); #expect(await e.run("asked").problems.isEmpty)
            try #require(try tool("/usr/sbin/diskutil", ["rename", top.path, name + "-B"]) == 0); let now = "/Volumes/\(name)-B/saved here"
            r.clock += 700; try r.append(r.chat, CopyRig.said("two")); #expect(await e.look()); #expect(await r.config.value.roots.first?.path == now)
            let s = await e.run("asked"); #expect(s.waitingFor == nil && s.problems.isEmpty && s.counts.waiting == 0); #expect(try String(contentsOfFile: now + "/core/pro/claude/projects/-work-film/s1.jsonl", encoding: .utf8).contains("two"))
            #expect(!FileManager.default.fileExists(atPath: top.path)); let to = r.top.appending(path: "back"); _ = try await e.restore("s1", to: to)
            // A tool's own chats are on that drive too: then the setting is changed by the part that knows all their paths, and saving follows it.
            try await r.db.set("storage/claude", #"{"rootID":"ssd"}"#); try #require(try tool("/usr/sbin/diskutil", ["rename", "/Volumes/\(name)-B", name]) == 0)
            #expect(await !e.look()); #expect(await r.config.value.roots.first?.path == now); try await r.config.update { $0.roots[0].path = top.path + "/saved here" }; #expect(await e.look()); r.clock += 700; #expect(await e.run("asked").waitingFor == nil)
        }
    }
    /// Another drive that took the name gets nothing, and the right one is found beside it.
    @Test func anotherDriveWithTheNameIsNotFollowed() async throws {
        try await drive("APFS") { top, name in
            let (r, _) = try await rig(top, "light"), e = r.engine(); try r.write(r.chat, CopyRig.said("one")); _ = await e.run("asked"); let path = await r.config.value.roots[0].path
            try await r.config.update { $0.roots[0].driveID = UUID().uuidString }; #expect(await !e.look()); #expect(await r.config.value.roots[0].path == path); _ = name
        }
    }
}
