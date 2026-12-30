import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// Keeping on this Mac, backing up, moving, clearing and putting back. Made-up homes only.
@Suite struct KeptTests {
    let result = CopyRig.said("ran it", user: false) + #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"line one"}]}}"# + "\n"
    static let two = ".claude/projects/-work-film/s2.jsonl", old = ".claude/projects/-work-film/s0.jsonl"
    func bytes(_ u: URL) -> Data? { try? Data(contentsOf: u) }
    /// Every file under a folder, with what is in it. Our own marks and lists do not count.
    func tree(_ u: URL) -> [String: Data] { (FileManager.default.enumerator(atPath: u.path)?.allObjects as? [String] ?? []).reduce(into: [:]) { o, n in var i = stat(); let p = n.split(separator: "/"); guard p.last?.hasPrefix(".") == false, !p.contains(".deleted"), !p.contains(".partial"), p.last != "files.jsonl", lstat(u.path + "/" + n, &i) == 0, i.st_mode & S_IFMT == S_IFREG else { return }; o[n] = bytes(u.appending(path: n)) } }
    func rig(_ level: String, _ more: [String: JSONValue?] = [:]) async throws -> CopyRig {
        let r = try await CopyRig(), other = r.top.appending(path: "second").path; try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        try await r.config.update { $0.roots.append(StorageRoot(id: "hdd", title: "HDD", kind: .local, driveID: nil, path: other)) }; try await r.on(["history.level": .string(level)].merging(more) { $1 })
        try r.write(r.chat, result); try r.write(Self.two, result + result); try r.write(Self.old, (result + CopyRig.said("old")).replacingOccurrences(of: "2026-12-20", with: "2026-05-01")); try r.write(".claude/projects/-work-film/s1/tool-results/a.txt", String(repeating: "out ", count: 5000)); try age(r, Self.old, 100); return r
    }
    func age(_ r: CopyRig, _ p: String, _ days: Double) throws { try FileManager.default.setAttributes([.modificationDate: r.clock.addingTimeInterval(-days * 86400)], ofItemAtPath: r.home.appending(path: p).path) }
    func here(_ r: CopyRig) -> URL { r.base.appending(path: "SavedHistory") }
    func second(_ r: CopyRig) -> URL { r.top.appending(path: "second") }
    static let dead = Date(timeIntervalSince1970: 1)
    func rows(_ r: CopyRig, _ place: String) async throws -> Int { Int(try await r.db.run("SELECT COUNT(*) AS n FROM originals_file WHERE place=?", [.text(place)]).first?["n"]?.int ?? 0) }

    // MARK: Keeping here
    @Test(arguments: ["core", "all"]) func keepingHereNeedsNoDrive(_ level: String) async throws {
        let r = try await rig(level, ["history.on": false, "history.keep": true]), st = await r.engine().run("asked"); #expect(quiet(st)); #expect(st.place?.id == HistoryPlan.here); #expect(st.backup == nil)
        #expect(tree(here(r)).keys.contains("\(level == "all" ? "originals" : "core")/pro/claude/projects/-work-film/s1.jsonl")); #expect(tree(r.place).isEmpty); #expect(try await rows(r, HistoryPlan.here) == 4)
    }
    @Test func aCloneTakesNoSpaceAndStaysWhenTheOriginalGoes() async throws {
        let r = try await rig("all", ["history.on": false, "history.keep": true]), big = Data((0..<40_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }), p = ".claude/projects/-work-film/big.jsonl"; try r.write(p, big); let e = r.engine(); _ = await e.run("asked")          // measured on a quiet disk image: the clone of 100 MB takes nothing, and after 1 MB was added 1 MB
        let u = here(r).appending(path: "originals/pro/claude/projects/-work-film/big.jsonl"); #expect(bytes(u) == big); var a = stat(), b = stat(); #expect(lstat(u.path, &a) == 0)
        for n in 0..<3 { try r.append(p, CopyRig.said("more \(n)")); r.clock += 60; _ = await e.run("asked"); #expect(bytes(u) == bytes(r.home.appending(path: p))) }; #expect(lstat(u.path, &b) == 0 && a.st_ino != b.st_ino)
        let last = bytes(r.home.appending(path: p)); try FileManager.default.removeItem(at: r.home.appending(path: p)); r.clock += 60; _ = await e.run("asked"); #expect(bytes(u) == last); #expect(tree(here(r)).keys.filter { $0.contains(".before-") }.isEmpty)
    }
    @Test func littleSpaceStillKeepsWhatTakesNone() async throws {
        let r = try await rig("all", ["history.on": false, "history.keep": true]); try await r.config.update { $0.defaultKeepFreeGB = 15 }; r.room = 12_000_000_000; let st = await r.engine().run("asked")
        #expect(st.waitingFor?.what == "space"); #expect(tree(here(r).appending(path: "originals")).count == 4); #expect(tree(here(r).appending(path: "history/pro/parts")).isEmpty)
        r.room = 500_000_000; try r.append(r.chat, result); r.clock += 60; _ = await r.engine().run("asked"); #expect(bytes(here(r).appending(path: "originals/pro/claude/projects/-work-film/s1.jsonl")) == Data(result.utf8))       // the last gigabyte is the Mac's
    }
    /// All, saved here while the drive was away, and Core from then on: nothing whole reaches the drive any more.
    @Test func whatWasSavedWholeGoesNowhereNewAfterASmallerLevel() async throws {
        let r = try await rig("all", ["history.keep": true]), e = r.engine(), away = r.top.appending(path: "gone"); try FileManager.default.moveItem(at: r.place, to: away); _ = await e.run("asked"); #expect(!tree(here(r).appending(path: "originals")).isEmpty)
        try await r.choose(["history.level": "core"]); try FileManager.default.moveItem(at: away, to: r.place); r.clock += 60; let st = await e.run("asked"); #expect(st.backup?.behind == 0 && st.backup?.waitingFor == nil)
        #expect(tree(r.place.appending(path: "originals")).isEmpty); #expect(!tree(r.place.appending(path: "core")).isEmpty)
    }
    @Test(arguments: ["light", "core", "all"]) func bothHoldTheSame(_ level: String) async throws {
        let r = try await rig(level, ["history.keep": true]), e = r.engine(), st = await e.run("asked"), l = level == "all" ? "originals" : level; #expect(quiet(st)); let b = try #require(st.backup); #expect(b.behind == 0 && b.waitingFor == nil && b.problems.isEmpty); #expect(b.place?.id == "ssd"); #expect(b.lastChecked != nil)
        #expect(try await r.copies("ssd").count == r.copies(HistoryPlan.here).count); if level != "light" { let a = tree(here(r).appending(path: l)); #expect(a.count == (level == "all" ? 4 : 4)); #expect(a == tree(r.place.appending(path: l))) }
        // The drive goes. This Mac goes on, and the drive gets the rest when it is back.
        let away = r.top.appending(path: "gone"); try FileManager.default.moveItem(at: r.place, to: away); try r.append(r.chat, CopyRig.said("later")); r.clock += 60; let s2 = await e.run("asked"); #expect(quiet(s2)); #expect(s2.backup?.waitingFor?.what == "drive"); #expect((s2.backup?.behind ?? 0) > 0)
        try FileManager.default.moveItem(at: away, to: r.place); r.clock += 60; let s3 = await e.run("asked"); #expect(s3.backup?.behind == 0 && s3.backup?.waitingFor == nil); if level != "light" { #expect(tree(here(r).appending(path: l)) == tree(r.place.appending(path: l))) }
        // Nothing on the drive goes because it went here.
        let n = try await r.copies("ssd").count; try await r.choose(["history.keep": .some(false)]); _ = await e.run("asked"); #expect(try await r.copies("ssd").count >= n)
    }
    @Test func theDriveInUseBecomesTheBackup() async throws {
        let r = try await rig("core"), e = r.engine(); _ = await e.run("asked"); let was = tree(r.place.appending(path: "core")); try FileManager.default.removeItem(at: r.home.appending(path: Self.two)); try await r.choose(["history.keep": .some(true)]); r.clock += 60; let st = await e.run("asked")
        #expect(st.place?.id == HistoryPlan.here); #expect(st.move == nil); #expect(quiet(st)); #expect(st.backup?.behind == 0); #expect(was.allSatisfy { tree(r.place.appending(path: "core"))[$0.key] == $0.value }); #expect(tree(here(r).appending(path: "core")).count == 3)
    }

    // MARK: Moving
    @Test(arguments: ["light", "core", "all"]) func movingTakesEverythingAndLeavesTheOld(_ level: String) async throws {
        let r = try await rig(level), e = r.engine(), l = level == "all" ? "originals" : level; _ = await e.run("asked"); try r.write(r.chat, CopyRig.said("short")); r.clock += 60; _ = await e.run("asked"); try FileManager.default.removeItem(at: r.home.appending(path: Self.old))
        let was = tree(r.place), copies = try await r.copies().map(\.id); let p = try await e.movePlan(to: "hdd"); #expect(p.problem == nil && p.files > 0 && p.bytes > 0 && p.seconds != nil); #expect(tree(second(r)).isEmpty)
        try await r.choose(["history.place": "hdd"]); r.clock += 60; let st = await e.run("asked"); #expect(quiet(st)); #expect(st.place?.id == "hdd" && st.move == nil)
        if level != "light" { let new = tree(second(r).appending(path: l)); #expect(new == tree(r.place.appending(path: l))); #expect(new.keys.contains { $0.contains(".before-") }); var a = stat(), b = stat(); let f = "/\(l)/pro/claude/projects/-work-film/s0.jsonl"; #expect(lstat(r.place.path + f, &a) == 0 && lstat(second(r).path + f, &b) == 0 && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && b.st_mode & 0o777 == 0o600) }
        #expect(tree(r.place) == was); #expect(Set(try await r.copies("hdd").map(\.id)).isSuperset(of: copies))
        // New saves go there from then on, and nothing is copied twice.
        try r.append(Self.two, CopyRig.said("new")); r.clock += 60; _ = await e.run("asked"); #expect(tree(r.place) == was); let again = try await e.movePlan(to: "ssd"); #expect(again.already > 0)
    }
    @Test func aMoveWaitsForItsDriveAndGoesOn() async throws {
        let r = try await rig("all"), e = r.engine(); _ = await e.run("asked"); let away = r.top.appending(path: "x"); try FileManager.default.moveItem(at: second(r), to: away); try await r.choose(["history.place": "hdd"]); r.clock += 60; let st = await e.run("asked"); #expect(st.move != nil && st.waitingFor?.what == "move" && st.place?.id == "ssd")
        try r.append(r.chat, CopyRig.said("meanwhile")); r.clock += 60; _ = await e.run("asked"); #expect(bytes(r.place.appending(path: "originals/pro/claude/projects/-work-film/s1.jsonl")) == bytes(r.home.appending(path: r.chat)))
        try FileManager.default.moveItem(at: away, to: second(r)); r.clock += 60; let s2 = await e.run("asked"); #expect(s2.move == nil && s2.place?.id == "hdd"); #expect(tree(second(r).appending(path: "originals")) == tree(r.place.appending(path: "originals")))
    }
    /// The new drive is full. The old folder is the one in use until then, so everything goes on being saved there, and it is said which drive is full.
    @Test(arguments: ["core", "all"]) func aMoveThatWaitsForRoomGoesOnSavingAtTheOldPlace(_ level: String) async throws {
        let r = try await rig(level), l = level == "all" ? "originals" : level, there = second(r).path, room = Room(), e = r.engine(free: { $0.path.hasPrefix(there) ? room.value : 1 << 50 }); #expect(quiet(await e.run("asked")))
        try await r.choose(["history.place": "hdd"]); r.clock += 60; let st = await e.run("asked"), said = try #require(st.move?.message); #expect(st.waitingFor?.what == "space" && st.place?.id == "ssd"); #expect(said.contains("“HDD”") && said == st.waitingFor?.text, "\(said)")
        let new = ".claude/projects/-work-film/s9.jsonl"; try r.append(r.chat, CopyRig.said("meanwhile")); try r.write(new, result); r.clock += 60; let s1 = await e.run("schedule"); #expect(s1.move != nil && s1.originals?.lastChecked == r.clock, "\(String(describing: s1.originals))")
        func same(_ u: URL, _ p: String) -> Bool { bytes(u.appending(path: "\(l)/pro/claude/" + p.dropFirst(8))) == bytes(r.home.appending(path: p)) }
        #expect(same(r.place, r.chat) && same(r.place, new)); room.value = 1 << 50; r.clock += 60; let s2 = await e.run("retry"); #expect(quiet(s2) && s2.move == nil && s2.place?.id == "hdd", "\(s2)"); #expect(same(second(r), r.chat) && same(second(r), new)); #expect(tree(second(r).appending(path: l)) == tree(r.place.appending(path: l)))
    }
    final class Room: @unchecked Sendable { private let lock = NSLock(); private var v: Int64 = 10; var value: Int64 { get { lock.withLock { v } } set { lock.withLock { v = newValue } } } }
    /// Nothing starts by itself, and the drive went during the save that was asked for. When it is back all of that follows, the readable files too, and nothing else.
    @Test(arguments: ["core", "all"]) func whatWasAskedForIsReadableToo(_ level: String) async throws {
        let r = try await rig(level, ["history.every_h": 0]), l = level == "all" ? "originals" : level, away = r.top.appending(path: "x"), fm = FileManager.default, later = ".claude/projects/-work-film/s9.jsonl"
        try fm.moveItem(at: r.place, to: away); #expect(await r.engine().run("asked").waitingFor?.what == "drive"); try r.write(later, result); try fm.moveItem(at: away, to: r.place); r.clock += 60
        let st = await r.engine().run("drive"), top = r.place.appending(path: "\(l)/pro/claude/projects/-work-film"); #expect(quiet(st)); #expect(tree(top).keys.sorted() == ["s0.jsonl", "s1.jsonl", "s1/tool-results/a.txt", "s2.jsonl"]); #expect(st.originals?.tools.first?.waiting == 1, "\(String(describing: st.originals))")
        // Asked for once, not for ever.
        try r.append(r.chat, CopyRig.said("nobody asked")); let was = tree(top); r.clock += 60; _ = await r.engine().run("retry"); #expect(tree(top) == was); r.clock += 60; #expect(quiet(await r.engine().run("asked"))); #expect(tree(top).count == 5)
    }
    /// The whole chat lies in the readable folder, so that is what comes back, with its tool output. An older version, or one whose readable file no longer matches, comes from the copies.
    @Test(arguments: ["core", "all", "light"]) func restoringGivesTheWholeChat(_ level: String) async throws {
        let r = try await rig(level), e = r.engine(), l = level == "all" ? "originals" : "core"; #expect(quiet(await e.run("asked"))); let old = try #require(try await r.copies().last { $0.name.hasSuffix("s1.jsonl") }?.id)
        func back(_ id: String, _ n: Int) async throws -> String { try String(contentsOf: try await e.restore(id, to: r.top.appending(path: "back\(n)")).appending(path: "s1.jsonl"), encoding: .utf8) }
        #expect(try await back(old, 1).contains("line one") == (level != "light")); try r.append(r.chat, result + CopyRig.said("more")); r.clock += 60; #expect(quiet(await e.run("asked"))); #expect(try await !back(old, 2).contains("line one"))
        // What the short one lacks is said, and nothing when the whole chat came back.
        #expect(try await e.restored(old, to: r.top.appending(path: "told"), mac: nil).missing.contains(.tools))
        let new = try #require(try await r.copies().last { $0.name.hasSuffix("s1.jsonl") }?.id); #expect(new != old); if level == "light" { return }
        let u = r.place.appending(path: "\(l)/pro/claude/projects/-work-film/s1.jsonl"); #expect(try await back(new, 3) == String(contentsOf: u, encoding: .utf8)); #expect(try await !e.restored(new, to: r.top.appending(path: "all"), mac: nil).missing.contains(.tools)); var d = try Data(contentsOf: u); d[40] ^= 1; try d.write(to: u); let short = try await back(new, 4); #expect(!short.contains("line one") && short.contains("more"))
    }
    @Test func aMoveToThisMacAndBack() async throws {
        let r = try await rig("core"), e = r.engine(); _ = await e.run("asked"); try FileManager.default.removeItem(at: r.home.appending(path: Self.two)); try await e.wantsMove(to: HistoryPlan.here); try await r.choose(["history.keep": .some(true), "history.on": .some(false)]); r.clock += 60; let st = await e.run("asked")
        #expect(st.place?.id == HistoryPlan.here && st.move == nil); #expect(tree(here(r).appending(path: "core")) == tree(r.place.appending(path: "core"))); #expect(tree(here(r).appending(path: "core")).count == 4)
        try await r.choose(["history.keep": .some(false), "history.on": .some(true), "history.place": "hdd"]); r.clock += 60; let s2 = await e.run("asked"); #expect(s2.place?.id == "hdd" && s2.move == nil); #expect(tree(second(r).appending(path: "core")) == tree(here(r).appending(path: "core")))
    }
    @Test func whatWasChangedAtTheOldPlaceStaysThereAndIsSaid() async throws {
        let r = try await rig("all"), e = r.engine(); _ = await e.run("asked"); let u = r.place.appending(path: "originals/pro/claude/projects/-work-film/s2.jsonl"); try FileManager.default.removeItem(at: r.home.appending(path: Self.two)); try Data("broken".utf8).write(to: u)
        try await r.choose(["history.place": "hdd"]); r.clock += 60; let st = await e.run("asked"); #expect(st.place?.id == "hdd"); #expect(st.problems.contains { $0.id == "move" }); #expect(bytes(u) == Data("broken".utf8)); #expect(tree(second(r).appending(path: "originals")).count == 3)
    }
    @Test func placesThatCannotBeOneAreRefused() async throws {
        let r = try await rig("all"), e = r.engine(); _ = await e.run("asked"); func root(_ p: String) -> StorageRoot { StorageRoot(id: "n", title: "N", kind: .local, driveID: nil, path: p) }
        await #expect(throws: Failure.self) { try await e.check(root(r.place.appending(path: "originals/pro").path)) }; try FileManager.default.createDirectory(at: here(r), withIntermediateDirectories: true); await #expect(throws: Failure.self) { try await e.check(root(here(r).path)) }
        #expect(try await e.movePlan(to: "ssd").problem == "same"); #expect(try await e.movePlan(to: r.place.appending(path: "originals/pro").path).problem == "inside"); #expect(try await e.movePlan(to: "/nowhere/at/all").problem == "away"); r.room = 100; try await r.config.update { $0.defaultKeepFreeGB = 1 }; #expect(try await e.movePlan(to: "hdd").problem == "full")
        try FileManager.default.createDirectory(at: second(r).appending(path: "core/othermac"), withIntermediateDirectories: true); try Data("someoneelse1".utf8).write(to: second(r).appending(path: "core/othermac/.owner")); #expect(try await e.movePlan(to: "hdd").others == ["othermac"]); #expect((try? FileManager.default.contentsOfDirectory(atPath: second(r).path)) == ["core"])
    }

    // MARK: Clearing
    func choice(_ f: (inout ClearChoice) -> Void) -> ClearChoice { var c = ClearChoice(); f(&c); return c }
    @Test(arguments: ["light", "core", "all"]) func clearingOldOnesCanBePutBack(_ level: String) async throws {
        let r = try await rig(level), e = r.engine(); try age(r, Self.old, 100); _ = await e.run("asked"); let was = tree(r.place), copies = try await r.copies().count, c = choice { $0.days = 30 }
        let p = try await e.clearPlan(c); #expect(p.goes.chats == 1 && p.goes.bytes > 0 && p.last.files == 0 && p.unknown == 0); #expect(tree(r.place) == was)
        await #expect(throws: Failure.self) { try await e.clear(c, mark: "other", now: false) }; let k = try await e.clear(c, mark: p.mark, now: false); #expect(k.state == "held" && k.stayed == 0); #expect(bytes(r.home.appending(path: Self.old)) != nil)
        #expect(!tree(r.place).keys.contains { $0.contains("s0.jsonl") }); #expect(try await r.copies().count == copies - 1)
        // The next save leaves it where it is, until somebody goes on with it.
        r.clock += 60; let st = await e.run("asked"); #expect(quiet(st)); #expect(try await r.copies().count == copies - 1); #expect(!tree(r.place).keys.contains { $0.contains("s0.jsonl") })
        let b = try await e.putBack(k.id); #expect(b.state == "restored"); #expect(try await r.copies().count == copies); if level != "light" { let l = level == "all" ? "originals" : "core"; #expect(tree(r.place.appending(path: l)) == was.reduce(into: [:]) { if $1.key.hasPrefix(l + "/") { $0[String($1.key.dropFirst(l.count + 1))] = $1.value } }) }
        #expect(await e.cleared().isEmpty); r.clock += 60; #expect(quiet(await e.run("asked"))); #expect(try await r.copies().count == copies)
    }
    @Test func whatGrewAfterAClearIsSavedAgain() async throws {
        let r = try await rig("all"), e = r.engine(); _ = await e.run("asked"); let c = choice { $0.tools = ["claude"] }, k = try await e.clear(c, mark: try await e.clearPlan(c).mark, now: false); #expect(k.chats == 3); #expect(try await rows(r, "ssd") == 0); r.clock += 60; _ = await e.run("asked"); #expect(try await rows(r, "ssd") == 0)
        try r.append(r.chat, CopyRig.said("on")); r.clock += 60; _ = await e.run("asked"); #expect(try await rows(r, "ssd") == 1); #expect(bytes(r.place.appending(path: "originals/pro/claude/projects/-work-film/s1.jsonl")) == bytes(r.home.appending(path: r.chat)))
        // What comes back then stands beside it.
        _ = try await e.putBack(k.id); let t = tree(r.place.appending(path: "originals/pro/claude/projects/-work-film")); #expect(t["s1.jsonl"] == bytes(r.home.appending(path: r.chat))); #expect(t.first { $0.key.hasPrefix("s1.jsonl.before-") }?.value == Data(result.utf8)); #expect(t["s2.jsonl"] != nil)
    }
    @Test(arguments: ["light", "core", "all"]) func theLastCopyIsNamedAndLeftOut(_ level: String) async throws {
        let r = try await rig(level), e = r.engine(); _ = await e.run("asked"); try FileManager.default.removeItem(at: r.home.appending(path: Self.two)); r.clock += 60; _ = await e.run("asked"); var c = choice { $0.what = [.chats] }; let p = try await e.clearPlan(c); #expect(p.last.chats == 1 && p.goes.chats == 2 && p.named.count == 1)
        _ = try await e.clear(c, mark: p.mark, now: true); #expect(try await r.copies().count == 1); #expect(await e.cleared().isEmpty); c.lastOnes = true; let q = try await e.clearPlan(c); #expect(q.goes.chats == 1); await #expect(throws: Failure.self) { try await e.clear(c, mark: p.mark, now: true) }
        _ = try await e.clear(c, mark: q.mark, now: true); #expect(try await r.copies().isEmpty); #expect(!tree(r.place).keys.contains { $0.contains("/parts/") || $0.contains("s2") })
        // The titles are not on the drive any more either.
        for (n, d) in tree(r.place) where n.contains("/lists/") { #expect(!String(decoding: d, as: UTF8.self).contains("\"title\"")) }
    }
    @Test func onlyOurOwnGoes() async throws {
        let r = try await rig("all"), e = r.engine(); _ = await e.run("asked"); let f = r.place.appending(path: "originals/pro/claude/projects/-work-film"), other = r.place.appending(path: "originals/mini/claude"); try Data("mine".utf8).write(to: f.appending(path: "notes.txt")); try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true); try Data("theirs".utf8).write(to: other.appending(path: "x"))
        try Data("changed by hand".utf8).write(to: f.appending(path: "s1.jsonl")); let c = choice { $0.everything = true }, p = try await e.clearPlan(c); #expect(p.unknown == 1); let k = try await e.clear(c, mark: p.mark, now: false); #expect(k.stayed == 1)
        #expect(bytes(f.appending(path: "notes.txt")) == Data("mine".utf8)); #expect(bytes(f.appending(path: "s1.jsonl")) == Data("changed by hand".utf8)); #expect(bytes(other.appending(path: "x")) == Data("theirs".utf8)); _ = try await e.deleteNow(k.id); #expect(bytes(f.appending(path: "notes.txt")) != nil && bytes(other.appending(path: "x")) != nil); #expect(bytes(r.home.appending(path: Self.two)) != nil)
        // A folder that has become a link leads nowhere.
        try r.append(Self.two, result); r.clock += 60; _ = await e.run("asked"); let out = r.top.appending(path: "outside"); try FileManager.default.moveItem(at: f, to: out); try FileManager.default.createSymbolicLink(at: f, withDestinationURL: out); let q = try await e.clearPlan(c); if q.goes.files > 0 { _ = try? await e.clear(c, mark: q.mark, now: true) }; #expect(bytes(out.appending(path: "s2.jsonl")) != nil)
    }
    @Test func olderOnesToolOutputAndASize() async throws {
        let r = try await rig("all"), e = r.engine(); _ = await e.run("asked"); try r.write(Self.two, CopyRig.said("rewritten") + result + result + result); r.clock += 60; _ = await e.run("asked"); let all = tree(r.place).count
        let o = try await e.clearPlan(choice { $0.what = [.older] }); #expect(o.goes.files >= 1 && o.goes.chats == 0); let t = try await e.clearPlan(choice { $0.what = [.toolOutput] }); #expect(t.goes.files == 1 && t.goes.bytes == 20_000); let film = try await e.clearPlan(choice { $0.projects = ["film"] }); #expect(film.goes.chats + film.last.chats == 3, "\(film.goes) \(film.last)"); #expect(try await e.clearPlan(choice { $0.projects = ["other"] }).goes.files == 0); #expect(try await e.clearPlan(choice { $0.tools = ["codex"] }).goes.files == 0)
        let d = choice { $0.downTo = t.total - 100 }, p = try await e.clearPlan(d); #expect(p.goes.chats == 1); _ = try await e.clear(d, mark: p.mark, now: true); #expect(tree(r.place).count < all); #expect(!tree(r.place).keys.contains { $0.contains("s0.jsonl") }); #expect(try await e.clearPlan(choice { $0.downTo = 1 << 40 }).goes.files == 0)
    }
    @Test func afterThirtyDaysItGoes() async throws {
        let r = try await rig("all"), e = r.engine(); _ = await e.run("asked"); let c = choice { $0.days = 30 }; let k = try await e.clear(c, mark: try await e.clearPlan(c).mark, now: false); r.clock += 29 * 86400; await e.tidyCleared(); #expect(await e.cleared().count == 1); r.clock += 2 * 86400; await e.tidyCleared(); #expect(await e.cleared().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: r.place.appending(path: "originals/pro/.deleted").path)); await #expect(throws: Failure.self) { try await e.putBack(k.id) }; _ = await e.run("asked"); #expect(!tree(r.place).keys.contains { $0.contains("s0.jsonl") })
    }
    /// A clock that jumps ahead for a while has not let 30 days go by.
    @Test func aClockThatJumpsAheadDeletesNothingAtOnce() async throws {
        let r = try await rig("all"), e = r.engine(); _ = await e.run("asked"); let c = choice { $0.days = 30 }, k = try await e.clear(c, mark: try await e.clearPlan(c).mark, now: false), right = r.clock
        r.clock += 400 * 86400; await e.tidyCleared(); r.clock += 3600; await r.engine().tidyCleared(); _ = await e.run("asked"); #expect(await e.cleared().count == 1); r.clock = right + 7200; await e.tidyCleared()
        // It is right again. What was noted meanwhile counts for nothing, and the 30 days are 30 days.
        r.clock = right + 29.5 * 86400; await e.tidyCleared(); #expect(await e.cleared().count == 1); r.clock = right + 30.6 * 86400; await e.tidyCleared(); #expect(await e.cleared().isEmpty); await #expect(throws: Failure.self) { try await e.putBack(k.id) }
    }
    @Test func aMacThatWasOffForWeeksDeletesADayLater() async throws {
        let r = try await rig("all"), e = r.engine(); _ = await e.run("asked"); let c = choice { $0.days = 30 }; _ = try await e.clear(c, mark: try await e.clearPlan(c).mark, now: false)
        r.clock += 50 * 86400; await e.tidyCleared(); #expect(await e.cleared().count == 1); r.clock += 86400; await e.tidyCleared(); #expect(await e.cleared().isEmpty)
    }
    /// Cut off after every single step, and gone on with by another helper.
    @Test(arguments: [false, true]) func aClearThatWasCutOffIsFinished(_ isNow: Bool) async throws {
        for cut in 0..<8 {
            let r = try await rig("all"), e = r.engine(); _ = await e.run("asked"); let c = choice { $0.what = [.chats] }, p = try await e.clearPlan(c), (plan, _) = await e.choices(), conf = await e.conf(), root = try #require(try await e.ledger.known(conf.roots.first { $0.id == "ssd" }!, base: r.base))
            let k = KeptClear(run: await e.run(plan, nil, "clear", conf, { _ in }), drive: CopyDrive(root, mac: "pro", config: conf), title: "SSD"), one = try await k.begin(try await k.pick(c), now: isNow), items = try await k.notes.items(one.id), f = try #require(try KeptFolder(r.place, level: .all, mac: "pro", writer: r.writer))
            // Some of the files are aside already, and nothing is noted about it.
            for i in items.filter({ $0.kind == "file" }).prefix(cut) { try f.move(i.name, to: ".deleted/\(one.id)/\(i.name)") }; if cut > 4 { let g = try #require(try KeptFolder(r.place, level: .light, mac: "pro", writer: r.writer)); for i in items.filter({ $0.kind == "part" }).prefix(cut - 4) { try g.move("parts/" + i.name, to: ".deleted/\(one.id)/parts/" + i.name) } }
            let e2 = r.engine(); r.clock += 60; _ = await e2.run("asked"); let left = await e2.cleared(); #expect(left.count == (isNow ? 0 : 1)); #expect(left.allSatisfy { $0.state == "held" && $0.stayed == 0 }); #expect(try await r.copies().isEmpty, "\(cut)"); #expect(!tree(r.place).keys.contains { $0.contains("s0") || $0.contains("s2") }); _ = p
            if let l = left.first { _ = try await e2.putBack(l.id); #expect(try await r.copies().count == 3); #expect(bytes(r.place.appending(path: "originals/pro/claude/projects/-work-film/s2.jsonl")) == bytes(r.home.appending(path: Self.two))) }
        }
    }
    @Test func clearingOneOfTwoLeavesTheOther() async throws {
        let r = try await rig("all", ["history.keep": true]), e = r.engine(); _ = await e.run("asked"); let there = tree(r.place.appending(path: "originals")), c = choice { $0.place = HistoryPlan.here; $0.everything = true }; _ = try await e.clear(c, mark: try await e.clearPlan(c).mark, now: true); #expect(tree(here(r).appending(path: "originals")).isEmpty); r.clock += 60; _ = await e.run("asked"); #expect(tree(r.place.appending(path: "originals")) == there); #expect(tree(here(r).appending(path: "originals")).isEmpty)
        let d = choice { $0.place = "ssd"; $0.days = 30 }; _ = try await e.clear(d, mark: try await e.clearPlan(d).mark, now: false); r.clock += 60; let st = await e.run("asked"); #expect(st.backup?.behind == 0); #expect(!tree(r.place).keys.contains { $0.contains("s0") })
    }
    /// One chat by its ID, with all that is its own. The others stay, those with a like name too.
    @Test(arguments: ["light", "core", "all"]) func oneChatByItsID(_ level: String) async throws {
        let r = try await rig(level, ["history.data": .array(["chats", "subagents"])]), e = r.engine(), near = ".claude/projects/-work-film/s1x.jsonl"
        try r.write(near, result); try r.write(".claude/projects/-work-film/s1/subagents/agent-a1.jsonl", CopyRig.said("Look for the clip", extra: #","isSidechain":true,"agentId":"a1""#)); try r.write(".claude/projects/-work-film/s1.jsonl.superseded-20261221", result)
        _ = await e.run("asked"); try r.write(r.chat, CopyRig.said("rewritten") + result + result); r.clock += 60; _ = await e.run("asked"); let was = tree(r.place), copies = try await r.copies(), mine = copies.filter { $0.chat != "s1x" && ($0.chat.hasPrefix("s1") || $0.chat == "agent-a1") }; #expect(mine.count >= 4)
        for bad in ["s", "s1.jsonl", "S1", "", "other"] { let p = try await e.clearPlan(choice { $0.chats = [bad] }); #expect(p.goes.files == 0 && p.last.files == 0, "\(bad)") }
        let c = choice { $0.chats = ["s1"]; $0.lastOnes = true }, p = try await e.clearPlan(c); #expect(p.goes.files > 0 && p.goes.bytes > 0); #expect(tree(r.place) == was)
        #expect(try await e.clearPlan(choice { $0.chats = [mine.first { $0.chat == "s1" }!.id]; $0.lastOnes = true }).goes == p.goes)
        #expect(try await e.clearPlan(choice { $0.chats = ["s1"]; $0.lastOnes = true; $0.everything = true }).goes == p.goes); #expect(try await e.clearPlan(choice { $0.chats = ["s1"]; $0.lastOnes = true; $0.tools = ["codex"] }).goes.files == 0)
        await #expect(throws: Failure.self) { try await e.clear(c, mark: "other", now: false) }; let k = try await e.clear(c, mark: p.mark, now: false); #expect(k.state == "held" && k.stayed == 0 && k.files == p.goes.files)
        func others(_ t: [String: Data]) -> [String: Data] { t.filter { x in !x.key.contains("/history/") && !x.key.contains("/lists/") && !x.key.contains("/parts/") && !x.key.contains("/s1.") && !x.key.contains("/s1/") } }
        #expect(Set(try await r.copies().map(\.id)) == Set(copies.map(\.id)).subtracting(mine.map(\.id))); let now = tree(r.place); #expect(!now.keys.contains { $0.contains("/s1.") || $0.contains("/s1/") }); #expect(others(now) == others(was)); #expect(bytes(r.home.appending(path: r.chat)) != nil)
        r.clock += 60; _ = await e.run("asked"); #expect(try await r.copies().count == copies.count - mine.count)
        // A version comes back under a new ID, never under the one that was taken off the lists.
        func held(_ c: [Copy]) -> [String] { c.map { "\($0.kind.rawValue) \($0.chat) \($0.hash)" }.sorted() }; #expect(try await e.putBack(k.id).state == "restored"); let again = try await r.copies(); #expect(held(again) == held(copies)); if level != "light" { let l = level == "all" ? "originals/" : "core/"; #expect(tree(r.place).filter { $0.key.hasPrefix(l) } == was.filter { $0.key.hasPrefix(l) }) }
        let q = try await e.clearPlan(c); _ = try await e.clear(c, mark: q.mark, now: true); #expect(try await r.copies().count == copies.count - mine.count); #expect(await e.cleared().isEmpty); #expect(others(tree(r.place)) == others(was))
    }
    @Test func theLastCopyOfOneChatIsSaidAndStays() async throws {
        let r = try await rig("all"), e = r.engine(); _ = await e.run("asked"); try FileManager.default.removeItem(at: r.home.appending(path: Self.two)); r.clock += 60; _ = await e.run("asked")
        var c = choice { $0.chats = ["s2"] }; let p = try await e.clearPlan(c); #expect(p.goes.files == 0 && p.last.chats == 1 && p.named.count == 1); await #expect(throws: Failure.self) { try await e.clear(c, mark: p.mark, now: false) }
        c.lastOnes = true; c.words = true; let q = try await e.clearPlan(c); #expect(q.goes.chats == 1); let k = try await e.clear(c, mark: q.mark, now: false); #expect(try await r.db.run("SELECT name FROM kept_gone").count == 1); _ = try await e.deleteNow(k.id); #expect(!tree(r.place).keys.contains { $0.contains("s2") }); #expect(try await r.copies().count == 2)
    }
    /// The words in search go only when that was chosen, and only once it is deleted for good.
    @Test func theWordsGoOnlyWhenChosen() async throws {
        let r = try await rig("light"), e = r.engine(); _ = await e.run("asked"); func names() async throws -> Int { try await r.db.run("SELECT name FROM kept_gone").count }
        let a = choice { $0.days = 30 }; _ = try await e.clear(a, mark: try await e.clearPlan(a).mark, now: true); #expect(try await names() == 0); #expect(try await r.db.get(Wipe.key)?.contains("words,") == false)
        let b = choice { $0.everything = true; $0.words = true }, k = try await e.clear(b, mark: try await e.clearPlan(b).mark, now: false); #expect(try await names() == 2); let at = try await r.db.run("SELECT name FROM kept_gone").compactMap { $0["name"]?.string }; #expect(at.allSatisfy { $0.hasPrefix("/") && FileManager.default.fileExists(atPath: $0) }, "\(at)"); _ = try await e.putBack(k.id); #expect(try await names() == 0)
        _ = try await e.clear(b, mark: try await e.clearPlan(b).mark, now: true); #expect(try await names() == 2); #expect(try await r.db.get(Wipe.key)?.hasPrefix("words,") == true)
    }
}
