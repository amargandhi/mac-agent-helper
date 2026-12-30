import Foundation
import Testing
import HelperCore
@testable import StorageKit

/// Each failure Astra reproduced in the project’s own notes, by its number there.
@Suite(.serialized, .timeLimit(.minutes(2))) struct AstraTests {
    let A = "{\"r\":\"A\"}\n", B = "{\"r\":\"B\"}\n", C = "{\"r\":\"C\"}\n"
    func moved(_ first: String) async throws -> (b: Bench, kept: String, live: String) {
        let b = try await Bench(files: 5), nas = try await b.root(); b.append(b.projects + "/one/x.jsonl", first)
        let r = try await b.engine.move(store: store, to: nas) { _ in }; #expect(r.phase == .switched); return (b, r.keptOriginal!, b.projects + "/one/x.jsonl")
    }
    func phase(_ b: Bench) async -> StorePhase? { await b.engine.status().stores.first { $0.id == store }?.phase }

    /// 2 and 3: late work, a cut-short write and a program in the middle of a record.
    @Test func lateWorkNeverTouchesAChatInUse() async throws {
        let (b, kept, live) = try await moved(A), was = FS.lstat(live)!.ino, fd = open(live, O_WRONLY | O_APPEND)
        b.append(kept + "/one/x.jsonl", B); _ = "{\"r\":".withCString { write(fd, $0, strlen($0)) }; _ = await b.engine.tick(); _ = await b.engine.tick()
        _ = "\"C\"}\n".withCString { write(fd, $0, strlen($0)) }; close(fd); _ = await b.engine.tick()
        #expect(b.read(live) == A + C); #expect(FS.lstat(live)!.ino == was); #expect(b.beside("x", "late") == [A + B])
    }
    @Test func aDriveComingBackNeverTouchesAChatInUse() async throws {
        let (b, _, live) = try await moved(A), fd = open(live, O_WRONLY | O_APPEND)
        rename(b.drive + "/nas", b.drive + "/off"); _ = await b.engine.tick(); mkdir(b.projects + "/one", 0o700); b.append(live, A + B)
        let once = Flag(); await b.engine.testing(during: { s in if ["append-noted", "back-copied"].contains(s), !once.stop { once.stop = true; _ = "{\"r\":".withCString { write(fd, $0, strlen($0)) } } })
        rename(b.drive + "/off", b.drive + "/nas"); _ = await b.engine.tick(); #expect(once.stop)
        _ = "\"C\"}\n".withCString { write(fd, $0, strlen($0)) }; close(fd); _ = await b.engine.tick()
        #expect(b.read(live) == A + C); #expect(b.beside("x", "from") == [A + B])
    }
    /// New: a file with the name of a temporary file.
    @Test func aTemporaryFileThatIsNotOursIsLeftAlone() async throws {
        let (b, kept, live) = try await moved(A), found = [live + ".agenthelper-part", b.projects + "/one/new.jsonl.agenthelper-part"]
        for f in found { b.append(f, "someone's work") }; b.append(kept + "/one/x.jsonl", B); b.append(kept + "/one/new.jsonl", C); _ = await b.engine.tick()
        for f in found { #expect(b.read(f) == "someone's work") }; #expect(b.read(b.projects + "/one/new.jsonl") == C)
    }
    /// 9
    @Test func twoRecordsNeverMatchOne() async throws {
        let (b, kept, live) = try await moved(A); truncate(live, 0); b.append(kept + "/one/x.jsonl", A); _ = await b.engine.tick()
        if b.read(live) == "" { b.append(live, A) }; b.append(live, B); #expect(b.read(live) == A + B); _ = await b.engine.tick()
        await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store) }; #expect(b.read(kept + "/one/x.jsonl") == A + A)
    }
    /// 10
    @Test func lostTagsRefuseDeletion() async throws {
        let b = try await Bench(files: 3), nas = try await b.root(), p = b.projects + "/one/chat1.jsonl"; guard b.real == nil else { return }
        #expect(setxattr(p, "org.test.tag", "yes", 3, 0, 0) == 0); let r = try await b.engine.move(store: store, to: nas) { _ in }
        #expect(removexattr(p, "org.test.tag", 0) == 0); await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store) }; #expect(FS.lstat(r.keptOriginal!)?.kind == .dir)
    }
    /// 4: same size, same date, other bytes; and a file that has gone.
    @Test(arguments: ["placed", "ready"], [true, false]) func aDamagedCopyIsNeverSwitchedTo(at step: String, gone: Bool) async throws {
        let b = try await Bench(files: 5), nas = try await b.root(), before = try b.contents(b.projects), done = Flag(), f = b.drive + "/nas/test-mac/claude-projects/one/chat3.jsonl"
        await b.engine.testing(during: { s in
            guard s == step, !done.stop else { return }; done.stop = true; if gone { unlink(f); return }
            let e = FS.lstat(f)!, fd = open(f, O_WRONLY); pwrite(fd, "X", 1, 2); close(fd); FS.setDates(f, mtime: e.mtime)
        })
        _ = try await b.engine.move(store: store, to: nas) { _ in }; for _ in 0..<3 { _ = await b.engine.tick() }
        #expect(done.stop); #expect(await phase(b) == .switched); #expect(try b.contents(b.projects + "/") == before)
    }
    /// 5
    @Test func aWaitingCopyThatHasGoneIsNotSwitchedTo() async throws {
        let b = try await Bench(files: 5), nas = try await b.root(), p = b.projects + "/one/chat1.jsonl", fd = open(p, O_WRONLY | O_APPEND), dst = b.drive + "/nas/test-mac/claude-projects"
        #expect(try await b.engine.move(store: store, to: nas) { _ in }.phase == .verifying); rename(dst, dst + "-gone"); close(fd); for _ in 0..<2 { _ = await b.engine.tick() }
        #expect(FS.lstat(b.projects)?.kind == .dir); #expect(await phase(b) == .original)
        #expect(try await b.engine.move(store: store, to: nas) { _ in }.phase == .switched)
    }
    /// 6
    @Test func aBusyStoreStillFallsBack() async throws {
        let (b, _, live) = try await moved(A), ssd = try await b.root("ssd"), e = b.engine, d = b.drive, path = b.projects, seen = Flag(), a = A, c = B
        await e.testing(during: { s in
            guard s == "verified" else { return }; rename(d + "/nas", d + "/off"); _ = await e.tick()
            seen.stop = FS.readlink(path)?.contains(".agenthelper-away-") == true; mkdir(path + "/one", 0o700); b.append(live, c)
        })
        await #expect(throws: Failure.self) { try await e.move(store: store, to: ssd) { _ in } }; #expect(seen.stop); #expect(await phase(b) == .away)
        await e.testing(); rename(d + "/off", d + "/nas"); _ = await e.tick(); #expect(b.read(live) == a); #expect(b.beside("x", "from") == [c])
    }
    /// 7
    @Test func aWaitingMoveFollowsItsDriveWhole() async throws {
        let (b, _, live) = try await moved(A), ssd = try await b.root("ssd"), fd = open(live, O_WRONLY | O_APPEND), r = await b.context.config.value.roots[0]
        #expect(try await b.engine.move(store: store, to: ssd) { _ in }.phase == .verifying)
        rename(r.path, r.path + "-1"); try await b.engine.rebase(r, to: r.path + "-1"); close(fd); for _ in 0..<2 { _ = await b.engine.tick() }
        #expect(await phase(b) == .switched); let old = r.path + "-1/test-mac/claude-projects/one/x.jsonl"; b.append(old, B); _ = await b.engine.tick()
        #expect(b.beside("x", "late") == [A + B]); #expect(b.read(live) == A)
    }
}
