import Foundation
import Testing
import HelperCore
@testable import StorageKit

/// Real trouble, not a pretend stop: the program is killed with SIGKILL, and a disk image is torn off with a move half done. Temp folders and small images only.
@Suite(.serialized, .timeLimit(.minutes(4))) struct RealTroubleTests {
    static let env = ProcessInfo.processInfo.environment, local = env["AH_TEST_DRIVE"] == nil && env["AH_CHILD"] == nil
    func until(_ s: Double = 30, _ f: () -> Bool) async -> Bool { let t = Date(); while Date().timeIntervalSince(t) < s { if f() { return true }; try? await Task.sleep(for: .milliseconds(2)) }; return f() }
    func size(_ p: String) -> Int64 { ((try? FS.walk(p)) ?? []).reduce(0) { $0 + ($1.e.kind == .file ? $1.e.size : 0) } }
    func settle(_ b: Bench) async { for _ in 0..<3 { _ = await b.engine.tick() } }

    /// Runs only when the test below starts it as a program of its own.
    @Test(.enabled(if: env["AH_CHILD"] != nil)) func theOneThatIsKilled() async throws {
        let base = Self.env["AH_CHILD"]!, at = Self.env["AH_AT"]!, context = HelperContext(config: try ConfigStore(url: URL(fileURLWithPath: base + "/config.json")), db: try Database(path: base + "/db.sqlite")), e = StorageEngine(context, home: base + "/home")
        await e.testing(during: { s in if s == at { try? Data().write(to: URL(fileURLWithPath: base + "/there")); try? await Task.sleep(for: .seconds(60)) } })
        if at.hasPrefix("delete") { _ = try await e.deleteKeptOriginal(store: store) } else { _ = try await e.move(store: store, to: Self.env["AH_TO"]!) { _ in } }
    }
    private func child(_ b: Bench, _ at: String, to: String) throws -> Process {
        var a = Array(CommandLine.arguments.dropFirst()); while let i = a.firstIndex(of: "--filter") { a.removeSubrange(i...min(i + 1, a.count - 1)) }
        let p = Process(); p.executableURL = Bundle.main.executableURL; p.arguments = a + ["--filter", "theOneThatIsKilled"]; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.environment = Self.env.merging(["AH_CHILD": b.base, "AH_AT": at, "AH_TO": to]) { $1 }; unlink(b.base + "/there"); try p.run(); return p
    }
    @Test(.enabled(if: local), arguments: ["copying", "copied", "verified", "placed", "ready", "swapped", "switched"]) func killedDuringAMove(at step: String) async throws {
        let b = try await Bench(files: 40), nas = try await b.root(), part = b.drive + "/nas/test-mac/claude-projects.partial"
        if step == "copying" { let piece = Data((0..<1 << 20).map { UInt8(truncatingIfNeeded: $0 &* 13 >> 3) }); for i in 0..<300 { var d = piece; d[0] = UInt8(i % 251); try d.write(to: URL(fileURLWithPath: b.projects + "/one/m\(i).bin")) } }
        let before = try b.contents(b.projects), p = try child(b, step, to: nas); defer { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        #expect(await until { step == "copying" ? size(part) > 20 << 20 : FS.lstat(b.base + "/there") != nil }); #expect(p.isRunning)
        kill(p.processIdentifier, SIGKILL); p.waitUntilExit(); #expect(p.terminationReason == .uncaughtSignal && p.terminationStatus == SIGKILL)
        if step == "copying" { let got = size(part), all = size(b.projects); print("KILLED with \(got >> 20) of \(all >> 20) MB copied"); #expect(got < all) }
        #expect(try b.contents(b.projects + "/") == before)            // the tool sees everything, straight after
        b.append(b.projects + "/one/after.jsonl", "{\"after\":1}\n"); b.restart(); await settle(b); #expect(b.read(b.projects + "/one/after.jsonl") == "{\"after\":1}\n")
        if await b.engine.status().stores[0].rootID != nas { #expect(try await b.engine.move(store: store, to: nas) { _ in }.phase == .switched) }
        #expect(await b.engine.status().stores[0].phase == .switched); #expect(b.read(b.projects + "/one/after.jsonl") == "{\"after\":1}\n"); #expect(try b.contents(b.projects + "/").filter { $0.key != "one/after.jsonl" } == before)
        let kept = try #require(await b.engine.status().stores[0].keptOriginal); #expect(try b.contents(kept).filter { $0.key != "one/after.jsonl" } == before)
    }
    @Test(.enabled(if: local)) func killedDuringADeletion() async throws {
        let b = try await Bench(files: 1), nas = try await b.root(); for i in 0..<4000 { try Data("{\"i\":\(i)}\n".utf8).write(to: URL(fileURLWithPath: b.projects + "/one/s\(i).jsonl")) }
        let kept = try await b.engine.move(store: store, to: nas) { _ in }.keptOriginal!, before = try b.contents(b.projects + "/"), all = try FS.list("one", in: Folder(kept)).count
        let p = try child(b, "delete", to: nas); defer { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        #expect(await until { FS.lstat(kept + "/one/s9.jsonl") == nil }); kill(p.processIdentifier, SIGKILL); p.waitUntilExit(); #expect(p.terminationReason == .uncaughtSignal)
        let left = (try? FS.list("one", in: Folder(kept)).count) ?? 0; print("KILLED with \(left) of \(all) names left"); #expect(left > 2)
        b.restart(); await settle(b); #expect(try b.contents(b.projects + "/") == before); #expect(await b.engine.status().stores[0].keptOriginal == kept)
        _ = try await b.engine.deleteKeptOriginal(store: store); #expect(FS.lstat(kept) == nil); #expect(try b.contents(b.projects + "/") == before)
    }

    private func hdiutil(_ a: [String]) throws -> Int32 { let t = Process(); t.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); t.arguments = a + ["-quiet"]; try t.run(); t.waitUntilExit(); return t.terminationStatus }
    @Test(.enabled(if: local), arguments: ["copying", "verifying", "ready", "back"]) func aDriveTornOffDuringAMove(at step: String) async throws {
        // macOS takes a while to tear a disk off, and a fast Mac can be done with the move by then. That is another case, so it is made again.
        for _ in 0..<5 { if try await isTornOff(at: step) { return } }
        Issue.record("The move was always done before the disk was gone.")
    }
    /// False when the move ended before the disk had gone. Then all of it has to be there when the disk is back.
    private func isTornOff(at step: String) async throws -> Bool {
        let b = try await Bench(files: 20), image = b.base + "/d.dmg", name = "ahtest-" + UUID().uuidString.prefix(8), at = "/Volumes/" + name, part = at + "/chats/test-mac/claude-projects.partial"
        let piece = Data((0..<1 << 20).map { UInt8(truncatingIfNeeded: $0 &* 13 >> 3) })          // made once. Making it for every file took most of this test's time
        for i in 0..<250 { var d = piece; d[0] = UInt8(i % 251); try d.write(to: URL(fileURLWithPath: b.projects + "/one/m\(i).bin")) }
        func attach() throws { try #require(try hdiutil(["attach", image, "-nobrowse"]) == 0) }
        #expect(try hdiutil(["create", "-size", "600m", "-fs", "APFS", "-volname", name, image]) == 0); try attach(); defer { _ = try? hdiutil(["detach", at, "-force"]) }
        let disk = try await b.engine.addRoot(.init(id: "disk", title: "disk", kind: .external, driveID: nil, path: at + "/chats")).id, before = try b.contents(b.projects), all = size(b.projects)
        let off: @Sendable () -> Void = { let t = Process(); t.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); t.arguments = ["detach", at, "-force", "-quiet"]; try? t.run(); t.waitUntilExit() }
        if step == "back" {     // on the disk already, and torn off while it is being copied home
            _ = try await b.engine.move(store: store, to: disk) { _ in }; await b.engine.testing(during: { s in if s == "verified" { off() } })
            await #expect(throws: Failure.self) { try await b.engine.move(store: store, to: nil) { _ in } }; await b.engine.testing(); await settle(b); #expect(await b.engine.status().stores[0].phase == .away)
            mkdir(b.projects + "/one", 0o700); b.append(b.projects + "/one/away.jsonl", "{\"away\":1}\n"); try attach(); await settle(b); #expect(await b.engine.status().stores[0].phase == .switched)
            #expect(b.read(b.projects + "/one/away.jsonl") == "{\"away\":1}\n"); #expect(try b.contents(b.projects + "/").filter { $0.key != "one/away.jsonl" } == before)
            #expect(try await b.engine.move(store: store, to: nil) { _ in }.phase == .original); #expect(try b.contents(b.projects).filter { $0.key != "one/away.jsonl" } == before); return true
        }
        let e = b.engine
        if step != "copying" { await e.testing(during: { s in if s == (step == "ready" ? "ready" : "copied") { off() } }) }
        let m = Task { try await e.move(store: store, to: disk) { _ in } }
        if step == "copying" { #expect(await until { size(part) > 5 << 20 }); let got = size(part); off(); print("TORN OFF with about \(got >> 20) of \(all >> 20) MB copied"); #expect(got < all) }
        if step == "copying", case .success(let s) = await m.result {
            #expect(s.phase == .switched); try attach(); await settle(b); #expect(await b.engine.status().stores[0].phase == .switched); #expect(try b.contents(b.projects + "/") == before); return false
        }
        await #expect(throws: Failure.self) { try await m.value }; await e.testing()
        #expect(FS.lstat(b.projects)?.kind == .dir); #expect(try b.contents(b.projects) == before); #expect(FS.lstat(at) == nil)     // nothing was written where the disk used to be
        await settle(b); #expect(FS.lstat(b.projects)?.kind == .dir); try attach(); await settle(b)
        if await b.engine.status().stores[0].phase != .switched { #expect(try await b.engine.move(store: store, to: disk) { _ in }.phase == .switched) }
        #expect(try b.contents(b.projects + "/") == before)
        return true
    }
    /// The same disk comes back while another one has its name, so macOS calls it something else.
    @Test(.enabled(if: local)) func aDriveThatComesBackUnderAnotherName() async throws {
        let b = try await Bench(files: 20), image = b.base + "/d.dmg", other = b.base + "/o.dmg", name = "ahtest-" + UUID().uuidString.prefix(8), at = "/Volumes/" + name
        for i in [image, other] { #expect(try hdiutil(["create", "-size", "60m", "-fs", "APFS", "-volname", name, i]) == 0) }; try #require(try hdiutil(["attach", image, "-nobrowse"]) == 0)
        defer { for p in [at + " 1", at] { _ = try? hdiutil(["detach", p, "-force"]) } }
        let disk = try await b.engine.addRoot(.init(id: "disk", title: "disk", kind: .external, driveID: nil, path: at + "/chats")).id, before = try b.contents(b.projects); _ = try await b.engine.move(store: store, to: disk) { _ in }
        #expect(try hdiutil(["detach", at, "-force"]) == 0); await settle(b); #expect(await b.engine.status().stores[0].phase == .away); mkdir(b.projects + "/one", 0o700); b.append(b.projects + "/one/away.jsonl", "{\"away\":1}\n")
        try #require(try hdiutil(["attach", other, "-nobrowse"]) == 0); await settle(b); #expect(await b.engine.status().stores[0].phase == .away); #expect(FS.lstat(at + "/chats") == nil)
        try #require(try hdiutil(["attach", image, "-nobrowse"]) == 0); await settle(b); #expect(await b.engine.status().stores[0].phase == .switched); #expect(FS.readlink(b.projects)?.hasPrefix(at + " 1/") == true)
        #expect(try b.contents(b.projects + "/").filter { $0.key != "one/away.jsonl" } == before); #expect(b.read(b.projects + "/one/away.jsonl") == "{\"away\":1}\n")
    }
}
