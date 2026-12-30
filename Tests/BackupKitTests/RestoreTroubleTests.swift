import Darwin
import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// Restoring one chat where writing is denied, where pieces cannot be read, and when the helper is killed on the way. Made-up homes only.
@Suite(.serialized) struct RestoreTroubleTests {
    static let name = "RESTORE_TROUBLE_TOP"
    let k = KeptTests()
    private func big(_ level: String) async throws -> (CopyRig, String, Data) {
        let r = try await k.rig(level); try r.write(r.chat, (0..<6000).map { CopyRig.said("row \($0) " + String(repeating: "x", count: 900)) }.joined())
        #expect(quiet(await r.engine().run("asked"))); let id = try #require(try await r.copies().last { $0.name.hasSuffix("s1.jsonl") }?.id)
        return (r, id, try #require(k.bytes(r.home.appending(path: r.chat))))
    }
    @Test(arguments: ["light", "core", "all"]) func aDeniedDestinationLeavesNothingAndCanBeTriedAgain(_ level: String) async throws {
        let (r, id, original) = try await big(level), shut = r.top.appending(path: "shut"), to = shut.appending(path: "back"), fm = FileManager.default
        try fm.createDirectory(at: shut, withIntermediateDirectories: true); let was = k.tree(r.place)
        chmod(shut.path, 0o500); defer { chmod(shut.path, 0o700) }
        await #expect(throws: Failure.self) { try await r.engine().restore(id, to: to) }
        #expect(try fm.contentsOfDirectory(atPath: shut.path).isEmpty); #expect(k.tree(r.place) == was)
        chmod(shut.path, 0o700); let u = try await r.engine().restore(id, to: to)
        #expect(k.bytes(u.appending(path: "s1.jsonl")) == original); #expect(k.tree(r.place) == was); #expect(k.bytes(r.home.appending(path: r.chat)) == original)
    }
    @Test func savedPiecesThatCannotBeReadAreSaidAndNothingIsHalfRestored() async throws {
        let (r, id, original) = try await big("light"), parts = r.archive.appending(path: "parts"), to = r.top.appending(path: "back")
        chmod(parts.path, 0); defer { chmod(parts.path, 0o700) }
        await #expect(throws: (any Error).self) { try await r.engine().restore(id, to: to) }
        #expect(!FileManager.default.fileExists(atPath: to.path)); chmod(parts.path, 0o700)
        #expect(k.bytes(try await r.engine().restore(id, to: to).appending(path: "s1.jsonl")) == original)
    }
    @Test func aKilledRestoreHarmsNothingAndASecondOneIsWhole() async throws {
        let (r, id, original) = try await big("light"), was = k.tree(r.place); var whole = 0, none = 0, cutShort = 0
        for ms in [1, 3, 6, 10, 15, 25, 40, 60, 90, 140, 220] {
            r.clock += 60; setenv(Self.name, "\(r.top.path)|\(r.clock.timeIntervalSince1970)|\(ms)|\(id)", 1)
            await #expect(processExitsWith: .signal(SIGKILL)) {
                let v = ProcessInfo.processInfo.environment[RestoreTroubleTests.name]!.split(separator: "|").map(String.init), r = try CopyRig(at: URL(fileURLWithPath: v[0])); r.clock = Date(timeIntervalSince1970: Double(v[1])!)
                let e = r.engine(), n = UInt32(v[2])!; Thread.detachNewThread { usleep(n * 1000); kill(getpid(), SIGKILL) }
                _ = try? await e.restore(v[3], to: r.top.appending(path: "cut\(n)")); kill(getpid(), SIGKILL); while true { pause() }
            }
            let cut = r.top.appending(path: "cut\(ms)"), found = k.bytes(cut.appending(path: "s1.jsonl"))
            // Under its own name it is whole or not there at all. What a kill leaves is in a folder that says it is a part.
            if FileManager.default.fileExists(atPath: cut.path) { whole += 1; #expect(found == original && k.bytes(cut.appending(path: "Chat.md")) != nil) } else { none += 1 }
            if FileManager.default.fileExists(atPath: cut.path + ".part") { cutShort += 1; #expect(k.bytes(try await r.engine().restore(id, to: cut).appending(path: "s1.jsonl")) == original, "the same name again") }
            #expect(k.tree(r.place) == was && k.bytes(r.home.appending(path: r.chat)) == original)
            #expect(k.bytes(try await r.engine().restore(id, to: r.top.appending(path: "again\(ms)")).appending(path: "s1.jsonl")) == original)
        }
        #expect(none + whole == 11 && cutShort > 0, "\(none) not there, \(cutShort) cut short, \(whole) whole: no kill came in time")
    }
    /// Something that takes the name while the chat is being written stays as it is.
    @Test func aNameTakenMeanwhileIsNotReplaced() async throws {
        let (r, id, original) = try await big("light"), to = r.top.appending(path: "back"), fm = FileManager.default, e = r.engine()
        let restoring = Task { try await e.restore(id, to: to) }
        while !fm.fileExists(atPath: to.path + ".part") { try await Task.sleep(for: .microseconds(200)); if fm.fileExists(atPath: to.path) { break } }
        let mine = (try? fm.createDirectory(at: to, withIntermediateDirectories: false)) != nil
        if mine { await #expect(throws: Failure.self) { try await restoring.value }; #expect(try fm.contentsOfDirectory(atPath: to.path).isEmpty && !fm.fileExists(atPath: to.path + ".part")) }
        else { #expect(k.bytes(try await restoring.value.appending(path: "s1.jsonl")) == original) }
    }
}
