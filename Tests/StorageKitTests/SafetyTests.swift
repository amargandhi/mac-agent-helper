import Foundation
import Testing
import HelperCore
@testable import StorageKit

/// Each way of losing or damaging work that a review found, and the writers that Claude and Codex really are.
@Suite(.serialized, .timeLimit(.minutes(3))) struct SafetyTests {
    let A = "{\"r\":\"A\"}\n", B = "{\"r\":\"B\"}\n", C = "{\"r\":\"C\"}\n"
    func moved(_ files: Int = 5) async throws -> (Bench, String, String) {
        let b = try await Bench(files: files), nas = try await b.root(); b.append(b.projects + "/one/x.jsonl", A)
        let r = try await b.engine.move(store: store, to: nas) { _ in }; #expect(r.phase == .switched); return (b, r.keptOriginal!, nas)
    }
    func inode(_ p: String) -> UInt64 { var s = stat(); return stat(p, &s) == 0 ? UInt64(s.st_ino) : 0 }
    func phase(_ b: Bench) async -> StorePhase? { await b.engine.status().stores.first { $0.id == store }?.phase }

    @Test func filesWithKeysAreNeverMoved() {
        let e = Entry(kind: .file, size: 1, mtime: 0, mode: 0o600, dev: 0)
        for n in [".audit-key", ".claude.json.backup.1790000000", "mcp-needs-auth-cache.json", "keys.enc"] { #expect(StoreCatalog.isPrivate("a/" + n, e), "\(n)") }; #expect(!StoreCatalog.isPrivate("a/encoder.jsonl", e))
    }
    @Test func unrepresentableFileDatesStopTheScan() throws {
        var s = stat()
        s.st_mtimespec = timespec(tv_sec: 9_223_372_036, tv_nsec: 854_775_807)
        s.st_ctimespec = timespec(tv_sec: -9_223_372_037, tv_nsec: 145_224_192)
        let edge = try FS.entry(s, path: "example")
        #expect(edge.mtime == Int64.max && edge.ctime == Int64.min)
        for field in ["st_mtimespec", "st_ctimespec", "st_birthtimespec"] {
            var bad = s
            switch field {
            case "st_mtimespec": bad.st_mtimespec.tv_nsec += 1
            case "st_ctimespec": bad.st_ctimespec.tv_nsec -= 1
            default: bad.st_birthtimespec.tv_sec = 10_000_000_000
            }
            do { _ = try FS.entry(bad, path: "example"); Issue.record("Accepted \(field)") }
            catch let e as PosixError { #expect(e.no == EOVERFLOW && e.op.contains(field) && e.path == "example") }
        }
    }

    @Test func dateComparisonsKeepTheirToleranceAtBothExtremes() {
        #expect(!FS.datesMatch(.min, 0, within: 1000))
        #expect(!FS.datesMatch(.min, 1_700_000_001_000_000_000, within: 2_000_000_000))
        #expect(!FS.datesMatch(.max, .min, within: 1000))
        #expect(FS.datesMatch(.max, .min, within: 1000, mayBeNewer: true))
        #expect(!FS.datesMatch(.min, .max, within: 1000, mayBeNewer: true))
        #expect(FS.datesMatch(.min, .min + 1000, within: 1000, mayBeNewer: true))
        #expect(!FS.datesMatch(.min, .min + 1001, within: 1000, mayBeNewer: true))
        #expect(FS.datesMatch(.max, .max - 1000, within: 1000))
    }

    @Test func aHalfWrittenRecordHoldsTheSwitch() async throws {
        let b = try await Bench(files: 3), nas = try await b.root(), x = b.projects + "/one/x.jsonl"; b.append(x, A + "{\"r\":")
        #expect(try await b.engine.move(store: store, to: nas) { _ in }.phase == .verifying); #expect(FS.lstat(b.projects)?.kind == .dir)
        b.append(x, "\"B\"}\n"); _ = await b.engine.tick(); #expect(await phase(b) == .switched); #expect(b.read(x) == A + B)
    }

    @Test(arguments: ["late-copied", ""]) func aLateChatIsCopiedWholeOnceAndSaid(crashAt step: String) async throws {
        let (b, kept, _) = try await moved(), live = b.projects + "/one/x.jsonl"
        b.append(live, C); b.append(kept + "/one/x.jsonl", B); if step != "" { await b.engine.testing(crashAt: step); _ = await b.engine.tick(); b.restart() }
        for _ in 0..<3 { _ = await b.engine.tick() }
        #expect(b.read(live) == A + C); #expect(b.beside("x", "late") == [A + B]); #expect(b.read(kept + "/one/x.jsonl") == A + B)
        let s = try #require(await b.engine.status().stores.first { $0.id == store }); #expect(s.health == .warning && s.message.contains("x.late-test-mac-"))
        await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store) }
    }

    @Test func standInWaitsForItsProgram() async throws {
        let (b, _, _) = try await moved(), one = b.projects + "/one"
        rename(b.drive + "/nas", b.drive + "/off"); _ = await b.engine.tick(); mkdir(one, 0o700); b.append(one + "/x.jsonl", B); let fd = open(one + "/new.jsonl", O_WRONLY | O_APPEND | O_CREAT, 0o600)
        rename(b.drive + "/off", b.drive + "/nas"); _ = await b.engine.tick(); #expect(await phase(b) == .away); #expect(b.beside("x", "from").isEmpty)
        _ = C.withCString { write(fd, $0, strlen($0)) }; close(fd); _ = await b.engine.tick(); #expect(await phase(b) == .switched)
        #expect(b.read(one + "/x.jsonl") == A); #expect(b.beside("x", "from") == [B]); #expect(b.read(one + "/new.jsonl") == C); #expect(b.beside("new", "from").isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: one); #expect(!names.contains { $0.hasPrefix(".agenthelper") })
    }

    @Test func aSwitchThatDoesNotOpenIsUndone() async throws {
        let b = try await Bench(files: 5), nas = try await b.root(), before = try b.contents(b.projects), d = b.drive
        await b.engine.testing(afterSwap: { rename(d + "/nas/test-mac/claude-projects", d + "/nas/test-mac/lost") })
        await #expect(throws: Failure.self) { try await b.engine.move(store: store, to: nas) { _ in } }
        #expect(FS.lstat(b.projects)?.kind == .dir); #expect(try b.contents(b.projects) == before)
        await b.engine.testing(); #expect(try await b.engine.move(store: store, to: nas) { _ in }.phase == .switched)
    }

    @Test func aDamagedCopyIsNoticedOnResume() async throws {
        let b = try await Bench(files: 40), nas = try await b.root(), before = try b.contents(b.projects)
        await b.engine.testing(crashAt: "verified"); await #expect(throws: StorageEngine.Crash.self) { try await b.engine.move(store: store, to: nas) { _ in } }
        let part = b.drive + "/nas/test-mac/claude-projects.partial/one"; truncate(part + "/chat9.jsonl", 5); unlink(part + "/chat8.jsonl")
        try Data(b.read(part + "/chat7.jsonl").replacingOccurrences(of: "7", with: "8").utf8).write(to: URL(fileURLWithPath: part + "/chat7.jsonl"))
        b.restart(); #expect(try await b.engine.move(store: store, to: nas) { _ in }.phase == .switched); #expect(try b.contents(b.projects + "/") == before)
    }

    @Test func onlyTheRightDriveWithRoom() async throws {
        let b = try await Bench(files: 1), here = b.drive
        #expect(throws: Failure.self) { try Bound(nil, dir: here, floor: .max).check() }
        try Bound(nil, dir: here, floor: 0).check()
        if b.real != nil, let m = Mounts.holding(here), let id = Mounts.identity(m) {
            #expect(id.hasPrefix("net:") && !id.contains("@"))
            #expect(Mounts.attached(.init(id: "a", title: "a", kind: .network, driveID: id, path: here))); #expect(!Mounts.attached(.init(id: "a", title: "a", kind: .network, driveID: "net:other/Share", path: here)))
        }
        #expect(!Mounts.attached(.init(id: "a", title: "a", kind: .network, driveID: nil, path: b.home)))
    }

    @Test func aHungDriveIsGivenUpOnAndNotAskedAgain() async throws {
        let (b, _, _) = try await moved(1), t = Date(); await b.engine.set(stall: 0.3)
        await #expect(throws: Failure.self) { try await b.engine.work(store) { sleep(2) } }
        #expect(Date().timeIntervalSince(t) < 1.8); await #expect(throws: Failure.self) { try await b.engine.work(store) { } }
        try await Task.sleep(for: .seconds(2.2)); try await b.engine.work(store) { }
    }

    @Test func twoStoresFollowTheDriveTogetherAndMovesQueue() async throws {
        let b = try await Bench(files: 5); mkdir(b.home + "/.codex", 0o700); mkdir(b.home + "/.codex/sessions", 0o700); b.append(b.home + "/.codex/sessions/s.jsonl", A)
        let nas = try await b.root(), e = b.engine
        async let one = e.move(store: store, to: nas) { _ in }; async let two = e.move(store: "codex-sessions", to: nas) { _ in }
        #expect(try await [one.phase, two.phase] == [.switched, .switched])
        let r = await b.context.config.value.roots[0]; rename(r.path, r.path + "-1"); _ = await e.tick(); #expect(await phase(b) == .away)
        try await e.rebase(r, to: r.path + "-1"); _ = await e.tick()
        for p in [b.projects, b.home + "/.codex/sessions"] { #expect(FS.readlink(p)?.hasPrefix(r.path + "-1/") == true) }
    }

    @Test func deletingNeedsPermissionsAndDatesToMatch() async throws {
        let (b, kept, _) = try await moved(); guard b.real == nil else { return }; let live = b.projects + "/one/chat2.jsonl", was = try #require(FS.lstat(kept + "/one/chat2.jsonl"))
        chmod(live, 0o600); await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store) }; chmod(live, mode_t(was.mode))
        FS.setDates(live, mtime: was.mtime + 5_000_000_000); await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store) }; FS.setDates(live, mtime: was.mtime)
        let fd = open(kept + "/one/chat1.jsonl", O_RDONLY); await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store) }; close(fd)
        #expect(try await b.engine.deleteKeptOriginal(store: store) > 0)
    }

    @Test func longPathsTagsAndUnreadableFiles() async throws {
        let b = try await Bench(files: 2); guard b.real == nil else { return }
        let nas = try await b.root(); var deep = b.projects; for _ in 0..<7 { deep += "/" + String(repeating: "d", count: 200); try FS.mkdir(deep) }
        do { let f = try File(deep + "/chat.jsonl", O_WRONLY | O_CREAT); try Data(A.utf8).withUnsafeBytes { try f.write($0, at: 0) }; #expect(fsetxattr(f.fd, "org.test.tag", "yes", 3, 0, 0) == 0) }
        chmod(b.projects + "/one/chat1.jsonl", 0); let e = await #expect(throws: Failure.self) { try await b.engine.move(store: store, to: nas) { _ in } }; #expect(e?.message.contains("chat1.jsonl") == true)
        chmod(b.projects + "/one/chat1.jsonl", 0o600); let r = try await b.engine.move(store: store, to: nas) { _ in }; #expect(r.phase == .switched)
        let f = try File(r.resolvedPath + deep.dropFirst(b.projects.count) + "/chat.jsonl", O_RDONLY); #expect(try f.bytes(from: 0, to: 99) == Data(A.utf8)); #expect(try Attrs.read(f)["org.test.tag"] == Data("yes".utf8))
    }

    /// Codex keeps its file open all session: the switch waits, says for whom, and happens by itself afterwards.
    @Test func codexLikeWriterHoldsTheSwitch() async throws {
        let b = try await Bench(), nas = try await b.root(), p = b.projects + "/one/held.jsonl"; b.append(p, "{\"h\":-1}\n"); let fd = open(p, O_WRONLY | O_APPEND), go = Flag()
        let w = Task.detached { () -> Int in var n = 0; while !go.stop { let t = "{\"h\":\(n)}\n"; _ = t.withCString { write(fd, $0, strlen($0)) }; n += 1; usleep(2000) }; return n }
        let r = try await b.engine.move(store: store, to: nas) { _ in }; #expect(r.phase == .verifying && r.message.contains("Waiting for")); _ = await b.engine.tick()
        #expect(FS.lstat(b.projects)?.kind == .dir); go.stop = true; let n = await w.value; close(fd); _ = await b.engine.tick()
        #expect(await phase(b) == .switched); #expect(b.read(p) == (-1..<n).map { "{\"h\":\($0)}\n" }.joined())
    }
    /// Opens, appends and closes 50 times a second, in bursts, through a move, a switch, a drive loss and a return.
    @Test func everyRecordExistsExactlyOnce() async throws {
        let b = try await Bench(), nas = try await b.root(), one = b.projects + "/one", go = Flag(), rest = Flag(), wrote = Wrote()
        let w = Task.detached { () -> Int in
            var n = 0
            while !go.stop {
                mkdir(one, 0o700); let fd = open(one + "/c.jsonl", O_WRONLY | O_APPEND | O_CREAT, 0o600); if fd < 0 { usleep(5000); continue }
                let t = "{\"c\":\(n)}\n"; guard t.withCString({ write(fd, $0, strlen($0)) }) == t.utf8.count else { fatalError() }; close(fd); n += 1; wrote.n = n
                usleep(20000); if n % 100 == 0 || rest.stop { usleep(700_000) }
            }
            return n
        }
        func settle(_ want: StorePhase) async throws { rest.stop = want == .switched; for _ in 0..<100 where await phase(b) != want { _ = await b.engine.tick(); try await Task.sleep(for: .milliseconds(110)) }; #expect(await phase(b) == want); rest.stop = false
            // Four seconds in each place, and 60 records at least, however long a busy Mac takes over them.
            let from = wrote.n; try await Task.sleep(for: .seconds(4)); for _ in 0..<400 where wrote.n < from + 60 { try await Task.sleep(for: .milliseconds(100)) }; #expect(wrote.n >= from + 60, "while \(want)")
        }
        _ = try await b.engine.move(store: store, to: nas) { _ in }; try await settle(.switched)
        rename(b.drive + "/nas", b.drive + "/off"); try await settle(.away); rename(b.drive + "/off", b.drive + "/nas"); try await settle(.switched)
        go.stop = true; let n = await w.value; for _ in 0..<2 { _ = await b.engine.tick() }
        let names = try FileManager.default.contentsOfDirectory(atPath: one).filter { $0.hasPrefix("c.") }.sorted(), files = names.map { b.read(one + "/" + $0) }
        let own = try Self.own(files); print("WRITER \(n) records, \(zip(names, own).map { "\($0) \($1.count)" }.joined(separator: ", "))")
        #expect(n > 150 && files.count >= 2); #expect(own.flatMap { $0 }.sorted() == Array(0..<n))
    }
    /// The records of each file, without the beginning it shares with one before it. A program that had the file open when the folders changed places wrote its line to the
    /// original, and went on in the new place. Then the app keeps both files whole, so they begin alike and neither is all of the other. A record that is in two files in any other way is counted twice.
    static func own(_ files: [String]) throws -> [[Int]] {
        let all = try files.map { f in try #require(f.isEmpty || f.hasSuffix("\n")); return try f.split(separator: "\n").map { try #require((JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Int])?["c"]) } }
        return all.enumerated().map { i, x in Array(x.dropFirst(all[..<i].map { zip(x, $0).prefix { $0 == $1 }.count }.max() ?? 0)) }
    }
    @Test func aRecordIsCountedOnceUnlessItIsReallyTwice() throws {
        func lines(_ a: [Int]) -> String { a.map { "{\"c\":\($0)}\n" }.joined() }; func count(_ f: [Int]...) throws -> [Int] { try Self.own(f.map(lines)).flatMap { $0 }.sorted() }
        #expect(try count([0, 1, 3, 4], [0, 1, 2]) == [0, 1, 2, 3, 4]); #expect(try count([0, 1], [0, 1, 2]) == [0, 1, 2]); #expect(try count([0, 1], [2]) == [0, 1, 2])
        #expect(try count([0, 1, 2], [2, 3]) == [0, 1, 2, 2, 3]); #expect(try count([0, 1, 1]) == [0, 1, 1]); #expect(try count([0, 1, 3], [0, 1]) == [0, 1, 3])
    }
    /// The same moment on purpose, by a real file opened before the switch.
    @Test func aLineWrittenAcrossTheSwitchIsKeptOnce() async throws {
        let b = try await Bench(files: 2), nas = try await b.root(), one = b.projects + "/one", p = one + "/c.jsonl"; for i in 0..<5 { b.append(p, "{\"c\":\(i)}\n") }
        await b.engine.testing(afterSwap: { [up = b.home + "/.claude"] in
            let kept = (try? FileManager.default.contentsOfDirectory(atPath: up))?.first { $0.contains(".agenthelper-original-") } ?? "none"; b.append(up + "/" + kept + "/one/c.jsonl", "{\"c\":5}\n"); b.append(p, "{\"c\":6}\n") })
        _ = try await b.engine.move(store: store, to: nas) { _ in }; await b.engine.testing(); _ = await b.engine.tick()
        let files = try FileManager.default.contentsOfDirectory(atPath: one).filter { $0.hasPrefix("c.") }.sorted().map { b.read(one + "/" + $0) }
        #expect(files.count == 2); #expect(try Self.own(files).flatMap { $0 }.sorted() == Array(0..<7))
    }
}

/// A real drive that cannot hold permissions: a small exFAT disk image.
@Suite(.timeLimit(.minutes(1))) struct ForeignDriveTests {
    @Test func whatTheDriveCannotHoldIsNamed() async throws {
        let b = try await Bench(files: 5); guard b.real == nil else { return }; let image = b.base + "/d.dmg", at = b.drive + "/x", p = b.projects + "/one/chat1.jsonl"
        func run(_ a: [String]) throws -> Int32 { let t = Process(); t.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); t.arguments = a + ["-quiet"]; try t.run(); t.waitUntilExit(); return t.terminationStatus }
        #expect(try run(["create", "-size", "40m", "-fs", "ExFAT", "-volname", "ahtest", image]) == 0); mkdir(at, 0o700); try #require(try run(["attach", image, "-nobrowse", "-mountpoint", at]) == 0); defer { _ = try? run(["detach", at, "-force"]) }
        chmod(p, 0o640)
        // exFAT cannot promise a rename that never replaces: a place for copies, never for chats in use.
        let before = try b.contents(b.projects), place = try await b.engine.addRoot(.init(id: "x", title: "x", kind: .local, driveID: nil, path: at + "/chats"))
        let refusal = await #expect(throws: Failure.self) { try await b.engine.move(store: store, to: place.id) { _ in } }
        #expect(refusal?.message.contains(Probe.noSafeRename) == true)
        let after = try b.contents(b.projects); #expect(FS.lstat(b.projects)?.kind == .dir && after == before)
        try FileManager.default.copyItem(atPath: b.projects, toPath: at + "/copy"); for f in try FS.walk(b.projects) where f.e.kind == .file { FS.setDates(at + "/copy/" + f.rel, mtime: f.e.mtime) }
        let r = try Compare.check(aside: b.projects, live: at + "/copy", job: Job()); #expect(r.different.isEmpty && r.lost.contains("one/chat1.jsonl"))
        b.append(p, "{\"more\":1}\n"); #expect(try Compare.check(aside: b.projects, live: at + "/copy", job: Job()).different == ["one/chat1.jsonl"])
    }
}

/// Speed on a real drive. Runs only with AH_TEST_DRIVE and AH_SPEED set.
@Suite struct SpeedTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AH_SPEED"] != nil)) func smallFiles() async throws {
        let b = try await Bench(files: 0), n = 300, body = Data(repeating: 65, count: 12_000) + Data("\n".utf8); for i in 0..<n { try body.write(to: URL(fileURLWithPath: b.projects + "/one/s\(i).jsonl")) }
        for width in [16, 32, 64] {
            let dst = b.drive + "/w\(width)"; mkdir(dst, 0o700); let t = try TreeCopy(src: Folder(b.projects), dst: Folder(dst), manifest: Manifest(set: "s"), job: Job()); var t2 = t; t2.targetIsNetwork = true
            let d = try t2.delta(), a = Date(); try t2.copy(d, width: width); let c = Date(); #expect(try t2.verify(width: width).isEmpty); let v = Date(); _ = try t2.checkDestination(); let w = Date()
            print("SPEED width \(width): copy \(Int(Double(n) / c.timeIntervalSince(a)))/s, read back \(Int(Double(n) / v.timeIntervalSince(c)))/s, list \(Int(Double(n) / w.timeIntervalSince(v)))/s")
        }
    }
}
