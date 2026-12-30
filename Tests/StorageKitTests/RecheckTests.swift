import Foundation
import Testing
import HelperCore
@testable import StorageKit

/// One test for each finding in the project’s own notes that could be shown to be real, by its number there.
@Suite(.serialized, .timeLimit(.minutes(3))) struct RecheckTests {
    let A = "{\"r\":\"A\"}\n", B = "{\"r\":\"B\"}\n"
    func moved(_ files: Int = 4) async throws -> (b: Bench, kept: String, live: String) {
        let b = try await Bench(files: files), nas = try await b.root(); b.append(b.projects + "/one/x.jsonl", A)
        let r = try await b.engine.move(store: store, to: nas) { _ in }; #expect(r.phase == .switched); return (b, r.keptOriginal!, b.projects + "/one/x.jsonl")
    }
    func phase(_ b: Bench) async -> StorePhase? { await b.engine.status().stores.first { $0.id == store }?.phase }
    func once(_ b: Bench, at step: String, _ f: @escaping @Sendable () async -> Void) async {
        let done = Flag(); await b.engine.testing(during: { s in guard s == step, !done.stop else { return }; done.stop = true; await f() })
    }
    func put(_ t: String, _ p: String) { try? Data(t.utf8).write(to: URL(fileURLWithPath: p)) }

    @Test func f01_aLinkNeverLeadsOutOfTheCopy() async throws {
        let b = try await Bench(files: 2), nas = try await b.root(), out = b.base + "/outside", sub = b.projects + "/sub"; mkdir(out, 0o700); put("theirs", out + "/note")
        symlink(out, sub); await once(b, at: "verified") { unlink(sub); mkdir(sub, 0o700); b.append(sub + "/note", "mine") }
        _ = try? await b.engine.move(store: store, to: nas) { _ in }; for _ in 0..<2 { _ = await b.engine.tick() }
        #expect(b.read(out + "/note") == "theirs"); #expect(b.read(sub + "/note") == "mine"); #expect(await phase(b) == .switched); #expect(FS.lstat(sub)?.kind == .dir)
    }
    @Test(arguments: ["verified", "placed"]) func f02_somebodyElsesFolderIsNeverTakenForOurs(at step: String) async throws {
        let b = try await Bench(files: 2), nas = try await b.root(); await b.engine.testing(crashAt: step)
        await #expect(throws: StorageEngine.Crash.self) { try await b.engine.move(store: store, to: nas) { _ in } }
        let d = b.drive + "/nas/test-mac/claude-projects" + (step == "placed" ? "" : ".partial"); rename(d, d + "-mine"); try FileManager.default.createDirectory(atPath: d + "/one", withIntermediateDirectories: true)
        try Data(repeating: 9, count: 3_000_000).write(to: URL(fileURLWithPath: d + "/one/big.bin")); let theirs = try b.contents(d), before = try b.contents(b.projects)
        b.restart(); _ = await b.engine.tick(); #expect(try await b.engine.move(store: store, to: nas) { _ in }.phase == .switched)
        #expect(try b.contents(d) == theirs); #expect(try b.contents(b.projects + "/") == before)
    }
    @Test func f03_deletionStopsIfTheLiveCopyIsDamagedMeanwhile() async throws {
        let (b, kept, _) = try await moved(), note = b.projects + "/one/memory/note.md"; await once(b, at: "delete-checked") { truncate(note, 0) }
        await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store) }; #expect(b.read(kept + "/one/memory/note.md") == "notes"); #expect(await b.engine.status().stores[0].keptOriginal == kept)
    }
    @Test func f04_aFileThatWasNeverComparedIsNeverDeleted() async throws {
        let (b, kept, _) = try await moved(); await once(b, at: "delete-last") { for d in [kept, kept + ".deleting"] where FS.lstat(d) != nil { b.append(d + "/one/late.jsonl", "late") } }
        await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store) }; #expect(b.read(kept + "/one/late.jsonl") == "late")
    }
    @Test func f05_oneConfirmationDeletesOneOriginal() async throws {
        let (b, kept, _) = try await moved(), ssd = try await b.root("ssd"), onA = FS.readlink(b.projects)!; _ = try await b.engine.move(store: store, to: ssd) { _ in }
        #expect(try await b.engine.deleteKeptOriginal(store: store) > 0); #expect(FS.lstat(kept) == nil); #expect(FS.lstat(onA)?.kind == .dir)
        #expect(await b.engine.status().stores[0].keptOriginal == onA)
        await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store, path: kept) }; #expect(FS.lstat(onA)?.kind == .dir)       // the same yes, sent twice
        #expect(try await b.engine.deleteKeptOriginal(store: store, path: onA) > 0)
    }
    @Test func f05_aDeletionThatWasGivenUpOnGoesNoFurther() async throws {
        let (b, kept, _) = try await moved(), go = DispatchSemaphore(value: 0); await b.engine.set(stall: 0.5); await #expect(throws: Failure.self) { try await b.engine.work(store) { go.wait() } }
        await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store) }; #expect(FS.lstat(kept + "/one/x.jsonl") != nil); go.signal()
        let a = try Folder(kept), l = try Folder(FS.readlink(b.projects)!), job = Job(), found = try Compare.check(a, l, job); job.stop()
        #expect(throws: CancellationError.self) { try Compare.remove(a, l, found, job: job) }; #expect(FS.lstat(kept + "/one/x.jsonl") != nil)
    }
    @Test(arguments: ["auth.json", ".credentials-old", "test-token.txt", "secrets/x"]) func f06_filesThatMayHoldLoginsStayHere(name: String) async throws {
        for later in [false, true] {
            let b = try await Bench(files: 2), nas = try await b.root(), p = b.projects + "/one/" + name
            let make: @Sendable () -> Void = { mkdir(b.projects + "/one/secrets", 0o700); b.append(p, "x") }; if later { await once(b, at: "verified") { make() } } else { make() }
            let e = await #expect(throws: Failure.self) { try await b.engine.move(store: store, to: nas) { _ in } }; #expect(e?.message.contains("logins") == true)
            #expect(FS.lstat(b.projects)?.kind == .dir); #expect(((try? FS.walk(b.drive)) ?? []).allSatisfy { !$0.rel.hasSuffix(name) })
        }
    }
    @Test func f06_nothingPrivateLeavesTheStandIn() async throws {
        let (b, _, _) = try await moved(); rename(b.drive + "/nas", b.drive + "/off"); _ = await b.engine.tick(); let here = FS.readlink(b.projects)!
        for n in ["auth.json", "state.sqlite", "new.jsonl"] { b.append(b.projects + "/" + n, A) }; rename(b.drive + "/off", b.drive + "/nas"); let said = await b.engine.tick()
        #expect(await phase(b) == .switched); #expect(b.read(b.projects + "/new.jsonl") == A); #expect(FS.lstat(b.projects + "/auth.json") == nil && FS.lstat(b.projects + "/state.sqlite") == nil)
        #expect(b.read(here + "/auth.json") == A); #expect(said.contains { $0.text.contains("2 files") })
    }
    @Test func f07_onlyAGrownChatMayBeLonger() async throws {
        let b = try await Bench(files: 2), nas = try await b.root(); put("{}", b.projects + "/one/data.json"); b.append(b.projects + "/one/x.jsonl", A); let r = try await b.engine.move(store: store, to: nas) { _ in }
        b.append(b.projects + "/one/data.json", "."); await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store) }; truncate(b.projects + "/one/data.json", 2)
        FS.setDates(b.projects + "/one/data.json", mtime: FS.lstat(r.keptOriginal! + "/one/data.json")!.mtime)
        b.append(b.projects + "/one/x.jsonl", "{\"r\":"); await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store) }
        b.append(b.projects + "/one/x.jsonl", "1}\n"); #expect(try await b.engine.deleteKeptOriginal(store: store) > 0)
    }
    @Test func f08_tagsOnTheFolderItselfMoveToo() async throws {
        let b = try await Bench(files: 2), nas = try await b.root(); #expect(setxattr(b.projects, "org.test.tag", "yes", 3, 0, 0) == 0); chmod(b.projects, 0o750)
        let r = try await b.engine.move(store: store, to: nas) { _ in }; #expect(getxattr(r.resolvedPath, "org.test.tag", nil, 0, 0, 0) == 3); #expect(FS.lstat(r.resolvedPath)?.mode == 0o750)
        removexattr(r.resolvedPath, "org.test.tag", 0); await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store) }
    }
    @Test func f09_anEmptyFolderInPlaceOfTheSourceNeverEmptiesTheStore() async throws {
        let (b, _, _) = try await moved(), ssd = try await b.root("ssd"), a = FS.readlink(b.projects)!; await once(b, at: "verified") { rename(a, a + "-gone"); mkdir(a, 0o700) }
        await #expect(throws: Failure.self) { try await b.engine.move(store: store, to: ssd) { _ in } }
        #expect(FS.readlink(b.projects)?.contains("/ssd/") != true); let part = b.drive + "/ssd/test-mac/claude-projects.partial"; #expect(FS.lstat(part + "/one/x.jsonl") != nil && FS.lstat(part + "-removed") == nil)
    }
    @Test func f10_aSwitchThatOutlastsItsTimeNeverReversesAfterwards() async throws {
        let b = try await Bench(files: 2), nas = try await b.root(), go = DispatchSemaphore(value: 0), before = try b.contents(b.projects), new = b.projects + "/one/new.jsonl"; await b.engine.set(stall: 1)
        await b.engine.testing(afterSwap: { b.append(new, "new"); go.wait() }); let r = try? await b.engine.move(store: store, to: nas) { _ in }
        _ = await b.engine.tick(); let settled = await phase(b), said = r?.phase; go.signal(); try await Task.sleep(for: .milliseconds(500)); await b.engine.testing(); for _ in 0..<3 { _ = await b.engine.tick() }
        let s = await b.engine.status().stores[0], c = await b.context.config.value.storeRoots[store]
        #expect(said == nil || said == s.phase); #expect(settled == .switched && s.phase == .switched && s.rootID == nas && c == nas && FS.readlink(b.projects) == s.resolvedPath)
        #expect(b.read(new) == "new"); #expect(try b.contents(b.projects + "/").filter { $0.key != "one/new.jsonl" } == before)
    }
    @Test func f10_aDriveThatCannotBeReadJustAfterTheSwitchDoesNotReverseIt() async throws {
        let b = try await Bench(files: 2), nas = try await b.root(), d = b.drive + "/nas/test-mac/claude-projects/one", new = b.projects + "/one/new.jsonl"
        await b.engine.testing(afterSwap: { b.append(new, "new"); chmod(d, 0) }); _ = try? await b.engine.move(store: store, to: nas) { _ in }; chmod(d, 0o755); await b.engine.testing(); b.restart()
        for _ in 0..<2 { _ = await b.engine.tick() }; #expect(await phase(b) == .switched); #expect(b.read(new) == "new")
    }
    @Test(arguments: [false, true]) func f11_aMissingChatIsPutBack(crash: Bool) async throws {
        let b = try await Bench(files: 3), nas = try await b.root(), d = b.drive + "/nas/test-mac/claude-projects/one/", want = b.read(b.projects + "/one/chat1.jsonl")
        let harm: @Sendable () -> Void = { unlink(d + "chat1.jsonl"); b.append(d + "unrelated.txt", "new") }
        if crash { await b.engine.testing(crashAt: "swapped"); _ = try? await b.engine.move(store: store, to: nas) { _ in }; harm(); b.restart() } else { await b.engine.testing(afterSwap: harm); _ = try? await b.engine.move(store: store, to: nas) { _ in } }
        for _ in 0..<2 { _ = await b.engine.tick() }; #expect(await phase(b) == .switched); #expect(b.read(b.projects + "/one/chat1.jsonl") == want); #expect(b.read(b.projects + "/one/unrelated.txt") == "new")
    }
    @Test(arguments: ["back-linked", "back-placed"]) func f12_aDamagedCopyIsNotGivenItsName(at step: String) async throws {
        let (b, _, _) = try await moved(); rename(b.drive + "/nas", b.drive + "/off"); _ = await b.engine.tick(); mkdir(b.projects + "/one", 0o700); b.append(b.projects + "/one/new.jsonl", A)
        rename(b.drive + "/off", b.drive + "/nas"); await b.engine.testing(crashAt: step); _ = await b.engine.tick(); let one = b.projects + "/one"
        let f = try #require(try FileManager.default.contentsOfDirectory(atPath: one).first { $0.hasPrefix(".agenthelper-part-") || $0 == "new.jsonl" }), fd = open(one + "/" + f, O_WRONLY); pwrite(fd, "XX", 2, 3); close(fd)
        b.restart(); for _ in 0..<2 { _ = await b.engine.tick() }; #expect(b.read(one + "/new.jsonl") == A || b.beside("new", "from").contains(A)); #expect(await phase(b) == .switched)
    }
    @Test(arguments: ["verified", "after"]) func f13_anEditOfTheSameLengthAndDateIsSeen(at step: String) async throws {
        let b = try await Bench(files: 2), nas = try await b.root(), n = "/one/memory/red.md"; put("red", b.projects + n)
        let edit: @Sendable (String) -> Void = { p in let m = FS.lstat(p)!.mtime, fd = open(p, O_WRONLY); pwrite(fd, "tan", 3, 0); close(fd); FS.setDates(p, mtime: m) }
        if step == "verified" { await once(b, at: step) { edit(b.projects + n) } }; let r = try await b.engine.move(store: store, to: nas) { _ in }
        if step == "after" { edit(r.keptOriginal! + n); _ = await b.engine.tick() }; #expect(await phase(b) == .switched)
        let dir = b.projects + "/one/memory/"; #expect(try FileManager.default.contentsOfDirectory(atPath: dir).contains { b.read(dir + $0) == "tan" })
    }
    @Test func f13_aNewTagIsNotANewVersion() async throws {
        let (b, kept, _) = try await moved(); #expect(setxattr(kept + "/one/x.jsonl", "org.test.tag", "yes", 3, 0, 0) == 0); for _ in 0..<2 { _ = await b.engine.tick() }; #expect(b.beside("x", "late").isEmpty)
    }
    @Test func f14_aDatabaseThatAppearsLaterStopsTheMove() async throws {
        let b = try await Bench(files: 2), nas = try await b.root(); await once(b, at: "verified") { b.append(b.projects + "/one/state.sqlite", "x"); b.append(b.projects + "/one/state.sqlite-wal", "x") }
        await #expect(throws: Failure.self) { try await b.engine.move(store: store, to: nas) { _ in } }; #expect(FS.lstat(b.projects)?.kind == .dir); #expect(try FS.walk(b.drive).allSatisfy { !$0.rel.contains("sqlite") })
    }
    @Test func f17_aLinkThatWouldOpenSomethingElseStopsTheMove() async throws {
        for (link, ok) in [("../outside", false), ("one/chat0.jsonl", true), ("one/../../outside", false)] {
            let b = try await Bench(files: 2), nas = try await b.root(); symlink(link, b.projects + "/reference")
            #expect((try? await b.engine.move(store: store, to: nas) { _ in })?.phase == (ok ? .switched : nil))
            #expect(FS.lstat(b.projects)?.kind == (ok ? .link : .dir)); if ok { #expect(b.read(b.projects + "/reference") == b.read(b.projects + "/one/chat0.jsonl")) }
        }
    }
    @Test func f18_aPlaceOnThisMacIsNotedBeforeItIsUsed() async throws {
        let (b, _, _) = try await moved(), db = b.context.db; rename(b.drive + "/nas", b.drive + "/off")
        try await db.run("CREATE TRIGGER full BEFORE UPDATE ON kv BEGIN SELECT RAISE(ABORT, 'full'); END"); _ = await b.engine.tick(); try await db.run("DROP TRIGGER full"); _ = await b.engine.tick()
        b.append(b.projects + "/away.jsonl", A); b.restart(); rename(b.drive + "/off", b.drive + "/nas"); for _ in 0..<2 { _ = await b.engine.tick() }
        #expect(await phase(b) == .switched); #expect(b.read(b.projects + "/away.jsonl") == A); #expect(FS.readlink(b.projects)?.contains("/nas/") == true)
    }
    @Test func f19_aPlaceThatIsWaitedForCannotBeRemoved() async throws {
        let b = try await Bench(files: 2), nas = try await b.root(), fd = open(b.projects + "/one/chat1.jsonl", O_WRONLY | O_APPEND); #expect(try await b.engine.move(store: store, to: nas) { _ in }.phase == .verifying)
        await #expect(throws: Failure.self) { try await b.engine.removeRoot(nas) }; #expect(try await b.engine.plan(store: store, to: nil).blockers.isEmpty); try await b.context.config.update { $0.roots = [] }; close(fd); _ = await b.engine.tick(); #expect(FS.lstat(b.projects)?.kind == .dir)
    }
    @Test func f20_unreadableNotesAreNotAnEmptyList() async throws {
        let (b, _, _) = try await moved(); try await b.context.db.run("UPDATE kv SET v='{' WHERE k LIKE 'storage/%'"); b.restart(); let s = await b.engine.status().stores
        #expect(!s.allSatisfy { $0.phase == .original && $0.rootID == nil })        // what the uninstaller asks
    }
    @Test func f21_comingBackKeepsTheRoomAskedFor() async throws {
        let (b, _, _) = try await moved(); rename(b.drive + "/nas", b.drive + "/off"); _ = await b.engine.tick(); b.append(b.projects + "/new.jsonl", A); rename(b.drive + "/off", b.drive + "/nas")
        try await b.context.config.update { $0.defaultKeepFreeGB = 100_000 }; for _ in 0..<2 { _ = await b.engine.tick() }; #expect(await phase(b) == .away); #expect(try FS.walk(b.drive).allSatisfy { !$0.rel.contains("agenthelper-part") })
        try await b.context.config.update { $0.defaultKeepFreeGB = 0 }; _ = await b.engine.tick(); #expect(await phase(b) == .switched); #expect(b.read(b.projects + "/new.jsonl") == A)
    }
    @Test func f23_aStopDuringDeletionHidesNothing() async throws {
        for step in ["delete-checked", "delete-last"] {
            let (b, _, _) = try await moved(); await b.engine.testing(crashAt: step); _ = try? await b.engine.deleteKeptOriginal(store: store); b.restart(); let s = await b.engine.status().stores[0]
            #expect(FS.lstat(s.keptOriginal ?? "")?.kind == .dir); #expect(try await b.engine.deleteKeptOriginal(store: store) > 0); #expect(try FileManager.default.contentsOfDirectory(atPath: b.home + "/.claude") == ["projects"])
        }
    }
    @Test func f25_emptyStretchesTakeNoSpace() async throws {
        let b = try await Bench(files: 1), nas = try await b.root(), p = b.projects + "/one/hole.bin", fd = open(p, O_RDWR | O_CREAT, 0o600); pwrite(fd, "a", 1, 0); ftruncate(fd, 64 << 20); pwrite(fd, "z", 1, 64 << 20); close(fd)
        let r = try await b.engine.move(store: store, to: nas) { _ in }; var s = stat(); #expect(stat(r.resolvedPath + "/one/hole.bin", &s) == 0); #expect(s.st_size == 64 << 20 + 1 && s.st_blocks * 512 < 20 << 20)
        #expect(try Hash.file(p).sha == Hash.file(r.keptOriginal! + "/one/hole.bin").sha)
    }
    @Test func c07_aPlaceIsHeldFromTheFirstMoment() async throws {
        let b = try await Bench(files: 2), nas = try await b.root(), said = Flag(); await once(b, at: "verified") { said.stop = (try? await b.engine.removeRoot(nas)) == nil }
        #expect(try await b.engine.move(store: store, to: nas) { _ in }.phase == .switched); #expect(said.stop)
        // The same name for another folder is not the same place.
        let c = try await Bench(files: 2), other = try await c.root(), fd = open(c.projects + "/one/chat1.jsonl", O_WRONLY | O_APPEND); _ = try await c.engine.move(store: store, to: other) { _ in }
        mkdir(c.drive + "/else", 0o700); try await c.context.config.update { $0.roots[0].path = c.drive + "/else" }; close(fd); _ = await c.engine.tick(); #expect(FS.lstat(c.projects)?.kind == .dir)
        #expect(try await c.engine.move(store: store, to: nil) { _ in }.phase == .original)
    }
    @Test func c08_aStoreHasOneWorkerAtATime() async throws {
        let b = try await Bench(files: 2), nas = try await b.root(), held = Flag()
        for step in ["copied", "verified", "placed", "ready", "swapped", "switched"] { await b.engine.testing(during: { s in if s == step { _ = await b.engine.tick(); if await !b.engine.busy.contains(store) { held.stop = true }; if (try? await b.engine.deleteKeptOriginal(store: store)) != nil { held.stop = true } } })
            _ = try await b.engine.move(store: store, to: await b.engine.state(b.engine.spec(store)).rootID == nil ? nas : nil) { _ in }; #expect(!held.stop, "\(step)") }
        #expect(await b.engine.busy.isEmpty)
    }
    @Test func c09_twoQuestionsToASlowDriveAreOne() async throws {
        let (b, _, _) = try await moved(), live = FS.readlink(b.projects)!, asked = Tally(); await b.engine.set(probe: 3) { p in if p == live { asked.add(); usleep(300_000) }; return FS.lstat(p) }
        let r = try #require(await b.engine.root("nas")); async let one = b.engine.reach(r, folder: live); async let two = b.engine.tick(); let (x, said) = await (one, two)
        #expect(x == .yes); #expect(asked.n <= 3); #expect(!said.contains { $0.kind == "storage-away" }); #expect(FS.readlink(b.projects) == live)
        // Really stuck: asked once, however often it is wanted.
        let go = DispatchSemaphore(value: 0), stuck = Tally(); try await Task.sleep(for: .milliseconds(50)); await b.engine.set(probe: 0.2) { p in if p == live { stuck.add(); go.wait() }; return FS.lstat(p) }
        for _ in 0..<3 { #expect(await b.engine.reach(r, folder: live) == .hung) }; #expect(stuck.n == 1); for _ in 0..<9 { go.signal() }
    }
    @Test func f22_anAddedFolderOnASilentDriveHoldsUpNothing() async throws {
        let b = try await Bench(files: 2), added = b.base + "/slow/.claude-work", go = DispatchSemaphore(value: 0); try await b.context.config.update { $0.extraClaudeConfigDirs = [added] }
        await b.engine.set(probe: 0.3) { p in if p.hasPrefix(added) { go.wait() }; return FS.lstat(p) }; let t = Date(); #expect(await b.engine.status().stores.map(\.id) == [store]); #expect(Date().timeIntervalSince(t) < 5); for _ in 0..<20 { go.signal() }
    }
    @Test func f15_foldersThatDifferOnlyInCapitalsStopTheMove() throws {
        let e = Entry(kind: .dir, size: 0, mtime: 0, mode: 0o700, dev: 0), b = NSTemporaryDirectory(), f = try Folder(b)
        #expect(StoreCatalog.barrier([("Work", e), ("work", e)], in: f, tool: b, mixesCapitals: true) != nil); #expect(StoreCatalog.barrier([("Work", e), ("work", e)], in: f, tool: b, mixesCapitals: false) == nil)
    }
    @Test func f16_oneNameSpelledTwoWaysIsAnErrorNotACrash() { #expect(FS.twin(["caf\u{e9}", "cafe\u{301}"]) != nil); #expect(FS.twin(["a", "A", "b"]) == nil) }
    @Test func f24_theWayBackCountsOnlyWhatItCanUse() async throws {
        let (b, kept, _) = try await moved(), spec = try await b.engine.spec(store), full = try await b.engine.makePlan(spec, nil); let big = kept + "/one/big.bin"; FS.setDates(big, mtime: FS.lstat(big)!.mtime + 5_000_000_000)
        #expect(full.need == 0 && full.plan.blockers.isEmpty); #expect(try await b.engine.makePlan(spec, nil).need == 3_000_000)
        #expect(try await b.engine.move(store: store, to: nil) { _ in }.phase == .original)
    }
}
final class Tally: @unchecked Sendable { private let l = NSLock(); private var c = 0; func add() { l.withLock { c += 1 } }; var n: Int { l.withLock { c } } }
