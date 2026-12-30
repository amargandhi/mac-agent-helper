import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// Ways to lose a file that a review found. Each one stays closed.
@Suite struct KeptFaultTests {
    let k = KeptTests(), folder = "originals/pro/claude/projects/-work-film/"
    func clear(_ e: CopiesEngine, now: Bool = false, _ f: (inout ClearChoice) -> Void) async throws -> ClearedHistory { let c = k.choice(f); return try await e.clear(c, mark: try await e.clearPlan(c).mark, now: now) }
    func notes(_ r: CopyRig) async throws -> [String] { try await r.db.run("SELECT version FROM copies_short").compactMap { $0["version"]?.string } }

    /// The whole chat, before the tool made it shorter, stays kept on the other place.
    @Test func clearingHereLeavesTheOtherPlacesGuard() async throws {
        let r = try await k.rig("light", ["history.keep": true]), e = r.engine(); try r.write(r.chat, k.result + k.result + k.result); _ = await e.run("asked"); try r.write(r.chat, CopyRig.said("short")); r.clock += 60; _ = await e.run("asked")
        let kept = try await notes(r); #expect(!kept.isEmpty); _ = try await clear(e, now: true) { $0.place = HistoryPlan.here; $0.everything = true; $0.lastOnes = true }; #expect(try await notes(r) == kept)
        _ = try await clear(e, now: true) { $0.place = "ssd"; $0.everything = true; $0.lastOnes = true }; #expect(try await notes(r).isEmpty)
    }
    @Test func puttingBackKeepsTheWholeVersionUnderItsNewID() async throws {
        let r = try await CopyRig(); try await r.on(["history.keep_days": 1])
        let e = r.engine(), whole = CopyRig.said("one") + CopyRig.said("two")
        try r.write(r.chat, whole); _ = await e.run("asked")
        r.clock += 60; try r.write(r.chat, CopyRig.said("one")); _ = await e.run("asked")
        let old = try #require(try await notes(r).first)
        let c = try await clear(e) { $0.everything = true; $0.lastOnes = true }
        #expect(try await notes(r).isEmpty); _ = try await e.putBack(c.id)
        let restored = try #require(try await r.copies().first)
        #expect(restored.id != old); #expect(try await notes(r) == [restored.id])
        try FileManager.default.removeItem(at: r.home.appending(path: r.chat))
        for _ in 0..<4 { r.clock += 2 * 86400; _ = await r.engine().run("asked") }
        #expect(try await r.copies().contains { $0.id == restored.id }); #expect(try r.text(restored) == whole)
    }

    private func save(_ d: Data, in folder: OriginalsFolderOnDrive) throws -> SavedOriginal {
        let x = try folder.place("example", modified: 100, stamp: Date()) { put in try d.withUnsafeBytes { try put($0) } }
        return SavedOriginal(mark: "made", src: x.size, srcSum: x.sum, dst: x.size, dstSum: x.sum, state: x.state, at: 100, modified: 100, tail: x.tail)
    }
    @Test(arguments: [true, false]) func aChangeWhileTheCloneIsBeingBuiltSurvives(_ replace: Bool) async throws {
        let r = try await CopyRig(), f = try OriginalsFolderOnDrive(r.place, level: .all, mac: "pro", writer: r.writer)
        guard f.canClone else { return }
        let first = Data("first".utf8), more = Data(" second".utf8), other = Data("owner".utf8), old = try save(first, in: f)
        let src = try r.write("source", first + more), h = try FileHandle(forReadingFrom: src); defer { try? h.close() }
        let u = f.url.appending(path: "example")
        let result = try f.regrow("example", old, modified: 200, clone: h.fileDescriptor) { put in
            try other.write(to: u, options: replace ? .atomic : [])
            try more.withUnsafeBytes { try put($0) }
        }
        #expect(result != nil); #expect(k.bytes(u) == first + more)
        let reopened = try OriginalsFolderOnDrive(r.place, level: .all, mac: "pro", writer: r.writer)
        #expect(k.tree(reopened.url).values.contains(other))
    }
    @Test func aChangedSourcePrefixCannotReplaceTheGoodCopy() async throws {
        let r = try await CopyRig(), f = try OriginalsFolderOnDrive(r.place, level: .all, mac: "pro", writer: r.writer)
        guard f.canClone else { return }
        let first = Data(repeating: 65, count: 80_000), more = Data("more".utf8), old = try save(first, in: f)
        var changed = first + more; changed[0] ^= 1
        let src = try r.write("source", changed), h = try FileHandle(forReadingFrom: src); defer { try? h.close() }
        do {
            _ = try f.regrow("example", old, modified: 200, clone: h.fileDescriptor) { put in try more.withUnsafeBytes { try put($0) } }
            Issue.record("An edited prefix was accepted")
        } catch ArchiveError.changed {}
        #expect(k.bytes(f.url.appending(path: "example")) == first)
    }
    @Test(arguments: [true, false]) func aMoveRejectsADamagedPrefixEvenWithTheRightTail(_ growing: Bool) async throws {
        let r = try await k.rig("all"), e = r.engine(), c = await r.config.value
        try await e.ready()
        let a = CopyDrive(c.roots[0], mac: "pro", config: c), b = CopyDrive(c.roots[1], mac: "pro", config: c)
        let source = try OriginalsFolderOnDrive(r.place, level: .all, mac: "pro", writer: r.writer)
        let target = try OriginalsFolderOnDrive(k.second(r), level: .all, mac: "pro", writer: r.writer)
        let run = await e.run(HistoryPlan(), nil, "asked", c, { _ in })
        var move = run.carry(a, to: b, .all, "", since: Date(timeIntervalSince1970: 50)); move.allowClone = false
        let (from, to) = move.ledgers(), prefix = Data(repeating: 65, count: 80_000)
        let old = try save(prefix, in: target), good = try save(growing ? prefix + Data("more".utf8) : prefix, in: source)
        try await from.save([("example", good)], asides: []); try await to.save([("example", old)], asides: [])
        let path = target.url.appending(path: "example"); var bad = prefix; bad[0] ^= 1
        try bad.write(to: path); try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: path.path)
        if growing {
            await #expect(throws: CopyStop.self) { _ = try await move.go() }
            #expect(try await to.files()["example"] == old)
        }
        _ = try await move.go()
        #expect(k.bytes(path) == k.bytes(source.url.appending(path: "example")))
    }

    /// Something else now has the name of a piece. Neither is lost.
    @Test func puttingBackNeverDeletesTheGoodOne() async throws {
        let r = try await k.rig("light"), e = r.engine(); _ = await e.run("asked"); let parts = r.place.appending(path: "history/pro/parts"), was = k.tree(parts), n = try await r.copies().count; let c = try await clear(e) { $0.everything = true }; #expect(k.tree(parts).isEmpty)
        let one = try #require(was.keys.sorted().first), u = parts.appending(path: one); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data("not it".utf8).write(to: u)
        _ = try await e.putBack(c.id); #expect(k.bytes(u) == was[one]); #expect(k.tree(parts).values.contains(Data("not it".utf8))); #expect(try await r.copies().count == n)
    }
    /// Two versions share a piece. Each clear can be put back alone, and deleting one leaves the other whole.
    @Test(arguments: [0, 1, 2]) func clearsThatShareAPiece(_ order: Int) async throws {
        let r = try await k.rig("light"), e = r.engine(), long = String(repeating: CopyRig.said("a line that is long enough to fill a piece of its own"), count: 60_000); try r.write(r.chat, long); _ = await e.run("asked"); try r.append(r.chat, CopyRig.said("more")); r.clock += 3600; _ = await e.run("asked")
        let n = try await r.copies().count, older = try await clear(e) { $0.what = [.older] }; #expect(try await r.copies().count == n - 1); let rest = try await clear(e) { $0.everything = true }; #expect(try await r.copies().isEmpty)
        switch order {
        case 0: #expect(try await e.putBack(older.id).state == "restored"); #expect(try await r.copies().count == 1); #expect(try await e.putBack(rest.id).state == "restored"); #expect(try await r.copies().count == n)
        case 1: #expect(try await e.putBack(rest.id).state == "restored"); #expect(try await e.putBack(older.id).state == "restored"); #expect(try await r.copies().count == n)
        default: _ = try await e.deleteNow(rest.id); #expect(try await e.putBack(older.id).state == "restored"); #expect(try await r.copies().count == 1) }
        #expect(await e.cleared().isEmpty)
    }
    @Test(arguments: [false, true]) func puttingBackWaitsForTheSharedPiece(_ removed: Bool) async throws {
        let r = try await k.rig("light"), e = r.engine(), long = String(repeating: CopyRig.said("a line that is long enough to fill a piece of its own"), count: 60_000)
        try r.write(r.chat, long); _ = await e.run("asked"); try r.append(r.chat, CopyRig.said("more")); r.clock += 3600; _ = await e.run("asked")
        let versions = try await r.copies().filter { $0.chat == "s1" && $0.kind == .chats }; try #require(versions.count == 2)
        let old = versions[0], shared = try #require(Set(old.pieces.map(\.part.name)).intersection(versions[1].pieces.map(\.part.name)).first)
        let older = try await clear(e) { $0.what = [.older] }, u = r.archive.appending(path: "parts/" + shared), good = try Data(contentsOf: u)
        func isBack() async throws -> Bool { try await r.copies().contains { $0.key == old.key && $0.hash == old.hash } }
        #expect(try await !isBack())
        if removed { try FileManager.default.removeItem(at: u) } else { var bad = good; bad[0] ^= 1; try bad.write(to: u) }
        #expect(try await e.putBack(older.id).state == "held"); #expect(try await !isBack()); #expect(await e.cleared().contains { $0.id == older.id })
        try good.write(to: u); #expect(try await e.putBack(older.id).state == "restored"); #expect(try await isBack())
    }
    /// Earlier versions alone, put back.
    @Test func earlierVersionsComeBackOnTheList() async throws {
        let r = try await k.rig("all"), e = r.engine(); _ = await e.run("asked"); try r.write(KeptTests.two, String(repeating: CopyRig.said("rewritten"), count: 6)); r.clock += 60; _ = await e.run("asked"); func n() async throws -> Int { try await r.db.run("SELECT name FROM originals_aside WHERE place='ssd'").count }
        #expect(try await n() == 1); let c = try await clear(e) { $0.what = [.older] }; #expect(try await n() == 0); _ = try await e.putBack(c.id); #expect(try await n() == 1)
    }
    /// The chat grew between the save and the clear. What was added is saved.
    @Test func whatWasAddedBeforeTheClearIsNotForgotten() async throws {
        let r = try await k.rig("all"), e = r.engine(); _ = await e.run("asked"); let c = k.choice { $0.tools = ["claude"] }, p = try await e.clearPlan(c); try r.append(r.chat, CopyRig.said("ten more")); r.clock += 5; _ = try await e.clear(c, mark: p.mark, now: true); r.clock += 60; _ = await e.run("asked")
        #expect(k.bytes(r.place.appending(path: folder + "s1.jsonl")) == k.bytes(r.home.appending(path: r.chat))); #expect(try await r.copies().count == 1); #expect(k.bytes(r.place.appending(path: folder + "s2.jsonl")) == nil)
    }
    @Test func olderOnesClearedAtTheBackupStayCleared() async throws {
        let r = try await k.rig("all", ["history.keep": true]), e = r.engine(); _ = await e.run("asked"); try r.write(KeptTests.two, String(repeating: CopyRig.said("rewritten"), count: 6)); r.clock += 60; _ = await e.run("asked"); func olds() -> Int { k.tree(r.place.appending(path: "originals")).keys.filter { $0.contains(".before-") }.count }
        #expect(olds() == 1); let n = try await r.copies("ssd").count; 
        // Nothing else has the words of the one that was written over, so it goes only when a person adds it.
        #expect(try await e.clearPlan(k.choice { $0.place = "ssd"; $0.what = [.older] }).last.files > 0); _ = try await clear(e, now: true) { $0.place = "ssd"; $0.what = [.older]; $0.lastOnes = true }; #expect(olds() == 0); let m = try await r.copies("ssd").count; #expect(m < n); r.clock += 60; let st = await e.run("asked"); #expect(st.backup?.behind == 0); #expect(olds() == 0); #expect(try await r.copies("ssd").count == m)
        #expect(k.tree(k.here(r).appending(path: "originals")).keys.contains { $0.contains(".before-") })
    }
    /// A file that went from the new place in the middle of a move is copied again before the place changes.
    @Test func aMoveLooksAtWhatItsListSays() async throws {
        let r = try await k.rig("all"), e = r.engine(); _ = await e.run("asked"); try await r.choose(["history.place": "hdd"]); r.clock += 60; _ = await e.run("asked"); try await r.choose(["history.place": "ssd"]); r.clock += 60; _ = await e.run("asked"); let f = k.second(r).appending(path: folder)
        try FileManager.default.removeItem(at: f.appending(path: "s1.jsonl")); try Data("spoiled!".utf8).write(to: f.appending(path: "s2.jsonl")); try await r.choose(["history.place": "hdd"]); r.clock += 60; let st = await e.run("asked"); #expect(st.place?.id == "hdd" && st.move == nil)
        #expect(k.bytes(f.appending(path: "s1.jsonl")) == Data(k.result.utf8)); #expect(k.bytes(f.appending(path: "s2.jsonl")) == Data((k.result + k.result).utf8)); #expect(k.tree(f).values.contains(Data("spoiled!".utf8)))
    }
    /// Somebody changed the kept file by hand, without changing its length. It is put beside, not written over.
    @Test func aCloneDoesNotReplaceWhatSomebodyChanged() async throws {
        let r = try await k.rig("all", ["history.on": false, "history.keep": true]), e = r.engine(), long = String(repeating: CopyRig.said("a line"), count: 4000); try r.write(r.chat, long); _ = await e.run("asked"); let u = k.here(r).appending(path: folder + "s1.jsonl"); var d = try #require(k.bytes(u)); d.replaceSubrange(0..<4, with: Data("MINE".utf8)); try d.write(to: u)
        try r.append(r.chat, CopyRig.said("on")); r.clock += 60; _ = await e.run("asked"); #expect(k.bytes(u) == k.bytes(r.home.appending(path: r.chat))); #expect(k.tree(u.deletingLastPathComponent()).values.contains(d))
    }
    /// The drive goes in the middle: the clear is held on, not forgotten.
    @Test func aDriveThatIsAwayForgetsNothing() async throws {
        let r = try await k.rig("all"), e = r.engine(); _ = await e.run("asked"); let was = k.tree(r.place.appending(path: "originals")), c = try await clear(e) { $0.everything = true }, away = r.top.appending(path: "gone"); try FileManager.default.moveItem(at: r.place, to: away)
        _ = try? await e.putBack(c.id); try FileManager.default.createDirectory(at: r.place, withIntermediateDirectories: true); _ = try? await e.putBack(c.id); #expect(await e.cleared().contains { $0.id == c.id })
        try FileManager.default.removeItem(at: r.place); try FileManager.default.moveItem(at: away, to: r.place); r.clock += 60; _ = await e.run("asked"); if await !e.cleared().isEmpty { _ = try await e.putBack(c.id) }; #expect(await e.cleared().isEmpty); #expect(k.tree(r.place.appending(path: "originals")) == was)
    }
}
