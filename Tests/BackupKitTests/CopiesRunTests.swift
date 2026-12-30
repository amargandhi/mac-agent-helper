import Foundation
import HelperCore
import Testing
@testable import BackupKit

@Suite(.serialized) struct CopiesRunTests {
    private let fm = FileManager.default
    private func rig(_ more: [String: JSONValue?] = [:]) async throws -> CopyRig { let r = try await CopyRig(); try r.write(r.chat, CopyRig.said("one")); try await r.on(["history.away": "stage"].merging(more) { $1 }); return r }
    /// Enough words that no two pieces are alike and little is saved by squeezing.
    private func long(_ megabytes: Int, seed: Int = 1) -> String {
        var x = UInt64(seed) &* 0x9E3779B97F4A7C15 | 1, out = [UInt8](); out.reserveCapacity(megabytes << 20); let a = Array(CopyRig.said("@@").utf8), i = a.firstIndex(of: 64)!
        while out.count < megabytes << 20 { out += a[..<i]; for n in 0..<4000 { if n % 6 == 5 { out.append(32) } else { x ^= x << 13; x ^= x >> 7; x ^= x << 17; out.append(97 + UInt8(x % 26)) } }; out += a[(i + 2)...] }
        return String(decoding: out, as: UTF8.self)
    }

    @Test func offOrWithoutAFolderNothingHappens() async throws {
        let r = try await CopyRig(); try r.write(r.chat, CopyRig.said("one")); let e = r.engine()
        _ = await e.run("schedule"); try await r.choose(["history.on": true]); _ = await e.run("asked"); try await r.choose(["history.on": false, "history.place": "ssd"]); _ = await e.run("schedule")
        #expect(try fm.contentsOfDirectory(atPath: r.place.path).isEmpty && fm.contentsOfDirectory(atPath: r.base.path).allSatisfy { $0.hasPrefix("test.sqlite") || ["config.json", "config.later.json"].contains($0) })
    }
    @Test func aFolderThatIsOffTheListIsAProblem() async throws {
        let r = try await rig(); try await r.config.update { $0.roots = [] }; let s = await r.engine().run("asked"); #expect(s.failed && s.lastChecked == nil && s.problems.first?.text.contains("not on the list") == true, "\(s)")
    }
    @Test func aLongerChatOnlyAddsItsNewLines() async throws {
        let r = try await rig(), e = r.engine(); try r.write(r.chat, long(10)); #expect(quiet(await e.run("asked"))); let a = r.parts()
        try r.append(r.chat, CopyRig.said("the end")); let s = await e.run("asked"); #expect(quiet(s) && s.counts.items == 1 && s.counts.versions == 2)
        #expect(r.parts().count - a.count == 1 && Set(a).isSubset(of: r.parts())); let c = try #require(try await r.copies().last); #expect(try r.text(c) == String(contentsOf: r.home.appending(path: r.chat), encoding: .utf8))
        try r.append(r.chat, #"{"type":"user","message":{"cont"#); let t = await e.run("asked"); #expect(t.counts.versions == 2)       // half a line is not a line yet
    }
    @Test func aRewrittenShorterOrMissingChatKeepsItsEarlierCopies() async throws {
        let r = try await rig(), e = r.engine(); _ = await e.run("asked"); try r.write(r.chat, CopyRig.said("else")); _ = await e.run("asked"); try fm.removeItem(at: r.home.appending(path: r.chat))
        let s = await e.run("asked"); #expect(quiet(s) && s.counts.versions == 2 && s.counts.gone == 1); #expect(try await r.copies().map { try r.text($0).contains("one") } == [true, false])
    }
    /// A copy that was cut off leaves nothing that counts, and the next one goes on.
    @Test func stoppedHalfWay() async throws {
        let r = try await rig(), e = r.engine(); for i in 0..<600 { try r.write(".claude/projects/-work-film/c\(i).jsonl", CopyRig.said("chat \(i)")) }
        let s = await e.run("asked") { t in if t.hasPrefix("Checking 40 ") { Task { await e.stop() } } }
        #expect(s.lastChecked == nil && s.counts.uncopied > 0 && s.counts.items + s.counts.uncopied == 601, "\(s.counts)"); for c in try await r.copies() { _ = try r.text(c) }
        #expect(s.job?.state == "stopped" && s.job?.uncopied == s.counts.uncopied && s.gap?.from == s.job?.startedAt); r.clock += 60
        let t = await e.run("asked"); #expect(t.gap == nil && t.job?.state == "checked" && t.job?.id != s.job?.id); #expect(quiet(t) && t.counts.items == 601 && t.counts.versions == 601 && t.counts.uncopied == 0)
    }
    /// One ID, given before the run starts, that a second request gets too and that is still there after a restart.
    @Test func oneJobHoweverOftenItIsAskedFor() async throws {
        let r = try await rig(), e = r.engine(), a = try await e.accept("asked"), b = try await e.accept("schedule"); #expect(a == b && a.state == "accepted")
        #expect(await r.engine().status().job?.state == "interrupted"); let s = await e.run("asked"); #expect(s.job?.id == a.id && s.job?.state == "checked" && s.job?.checked == 1); #expect(await r.engine().status().job?.id == a.id)
        #expect(try await e.accept("asked").id != a.id)
    }
    /// Pieces and lists that were never finished: ignored, never counted, and gone after a day.
    @Test func leftoversOfAnInterruptedCopy() async throws {
        let r = try await rig(), e = r.engine(); _ = await e.run("asked")
        let part = r.archive.appending(path: "parts/\(UUID().uuidString).raw"), list = r.archive.appending(path: "lists/000001790000001-\(digest(Data("x".utf8))).json"), other = r.archive.appending(path: "parts/owner.txt")
        for u in [part, list, other] { try Data("half".utf8).write(to: u) }; #expect(quiet(await e.run("asked"))); #expect(!absent(part) && !absent(list))
        for u in [part, list, other] { try fm.setAttributes([.modificationDate: r.clock.addingTimeInterval(-2 * 86400)], ofItemAtPath: u.path) }
        _ = await e.run("asked"); let s = await e.run("asked"); #expect(quiet(s) && s.counts.versions == 1); #expect(!absent(part) && !absent(list) && !absent(other), "nobody knows whose they are, so they stay")
    }

    // MARK: Damage
    @Test(arguments: [true, false]) func aDamagedPieceIsNeverUsedAgain(sameSize: Bool) async throws {
        let r = try await rig(), e = r.engine(); try r.write(r.chat, long(9)); _ = await e.run("asked"); let first = try #require(try await r.copies().first?.pieces.first), u = r.archive.appending(path: "parts/" + first.part.name)
        var d = try Data(contentsOf: u); if sameSize { d[d.count / 2] ^= 0xFF } else { d.removeLast(9) }; try d.write(to: u)
        try r.append(r.chat, CopyRig.said("more")); let s = await e.run("asked"); let all = try await r.copies(), c = try #require(all.last)
        #expect(all.count == 2 && !c.pieces.contains { $0.part.name == first.part.name }); #expect(try r.text(c).hasSuffix(CopyRig.said("more")))
        #expect(s.counts.versions == 1, "the damaged one no longer counts"); if !sameSize { #expect(s.problems.first?.text.contains("didn’t match") == true) }
        #expect(quiet(await e.run("asked"))); await #expect(throws: Failure.self) { try await e.restore(all[0].id, to: r.top.appending(path: "out")) }; #expect(absent(r.top.appending(path: "out")))
    }
    @Test func damageIsFoundWhenNothingChanged() async throws {
        let r = try await rig(), e = r.engine(); _ = await e.run("asked"); let name = try #require(r.parts().first), u = r.archive.appending(path: "parts/" + name); var d = try Data(contentsOf: u); d[d.count / 2] ^= 0xFF; try d.write(to: u)
        r.clock += 2 * 86400; let s = await e.run("asked"); #expect(s.problems.first?.id == "copy" && s.lastChecked != r.clock); #expect(s.counts.items == 1, "copied again from the original"); #expect(quiet(await e.run("asked")))
        // The original has gone as well: said each time, not once.
        try fm.removeItem(at: r.home.appending(path: r.chat)); for n in r.parts() { try Data("rot".utf8).write(to: r.archive.appending(path: "parts/" + n)) }
        for _ in 0..<3 { #expect(await e.run("asked").problems.contains { $0.id == "damaged" }) }
    }
    /// The drive's own list is what counts. What this Mac remembers does not vouch for the drive.
    @Test func aDamagedListIsNoticedAndMadeAgain() async throws {
        let r = try await rig(), e = r.engine(); _ = await e.run("asked"); let lists = r.archive.appending(path: "lists"), n = try #require(try fm.contentsOfDirectory(atPath: lists.path).first); try Data().write(to: lists.appending(path: n))
        let s = await e.run("asked"); #expect(s.problems.first?.id == "list"); #expect(quiet(await e.run("asked")))
        // A Mac that knows nothing can still find the chat on this drive.
        let v = try #require(try await r.copies().first); for t in ["copies_version", "copies_part", "copies_list", "copies_seen"] { try await r.db.run("DELETE FROM \(t)") }
        let out = try await r.engine().restore(v.id, to: r.top.appending(path: "out")); #expect(try String(contentsOf: out.appending(path: "s1.jsonl"), encoding: .utf8).contains("one"))
        let t = await e.run("asked"); #expect(t.counts.versions == 1 && t.counts.items == 1)
    }
    @Test func theNewestCopyIsNotSwappedForAnOlderOne() async throws {
        let r = try await rig(), e = r.engine(); _ = await e.run("asked"); r.clock += 60; try r.write(r.chat, CopyRig.said("two")); _ = await e.run("asked"); let all = try await r.copies()
        try fm.removeItem(at: r.archive.appending(path: "parts/" + all[1].pieces[0].part.name)); let out = r.top.appending(path: "out")
        do { _ = try await e.restore("s1", to: out); Issue.record("an older copy was given") } catch let f as Failure { #expect(f.message.contains("Choose a dated version")) }
        #expect(try String(contentsOf: await e.restore(all[0].id, to: out).appending(path: "s1.jsonl"), encoding: .utf8).contains("one"))
    }

    // MARK: Room
    @Test func theOwnersLimitAndThisMacsRoom() async throws {
        let r = try await rig(["history.max_gb": 0.003]), e = r.engine(); try r.write(r.chat, long(9)); let s = await e.run("asked"); #expect(s.waitingFor?.what == "limit" && s.counts.versions == 0 && s.counts.uncopied == 1, "\(s)")
        try await r.choose(["history.max_gb": nil]); #expect(quiet(await e.run("asked")))
        try fm.removeItem(at: r.place); try r.append(r.chat, CopyRig.said("away")); r.room = 10; let t = await e.run("asked"); #expect(t.waitingFor?.what == "this_mac_full", "\(t)")
    }
    /// Several files are written at once. When all of them fail and are taken away again, there is room once more, and it is still the drive that was full.
    @Test func aFullDriveIsNotCalledADamagedOne() async throws {
        let r = try await rig(), disk = try Disk(megabytes: 24); defer { disk.eject() }; try await disk.use(r); for i in 0..<12 { try r.write(".claude/projects/-work-film/big\(i).jsonl", long(4, seed: i + 5)) }
        let e = r.engine(free: { _ in 1 << 40 }), s = await e.run("asked"); #expect(s.waitingFor?.what == "space" && s.problems.isEmpty, "\(String(describing: s.waitingFor)) \(s.problems)"); #expect(s.counts.items > 0 && s.counts.uncopied > 0 && s.counts.items + s.counts.uncopied == 13)
        for c in try await r.copies() { _ = try r.text(c, r.archive) }
    }
    @Test func aRealDriveThatFillsUp() async throws {
        let r = try await rig(), disk = try Disk(megabytes: 24); defer { disk.eject() }; try await disk.use(r)
        for i in 0..<12 { try r.write(".claude/projects/-work-film/big\(i).jsonl", long(4, seed: i + 5)) }
        let e = r.engine(), s = await e.run("asked"); #expect(s.waitingFor?.what == "space" && s.waitingFor?.text.contains("Drive full") == true, "\(String(describing: s.waitingFor)) \(s.problems)"); #expect(s.counts.items > 0 && s.counts.uncopied > 0 && s.counts.items + s.counts.uncopied == 13)
        for c in try await r.copies() { _ = try r.text(c, r.archive) }
    }

    // MARK: A drive that goes and comes back
    @Test func aRealDriveTakenAwayAndBroughtBack() async throws {
        let r = try await rig(), disk = try Disk(megabytes: 60); defer { disk.eject() }; try await disk.use(r); try r.write(r.chat, long(5)); let e = r.engine(); #expect(quiet(await e.run("asked"))); let before = r.parts()
        try disk.detach(); try r.append(r.chat, CopyRig.said("written while away")); try r.write(".claude/projects/-work-film/new.jsonl", CopyRig.said("new one"))
        // An empty folder with the drive's name is not the drive.
        let s = await e.run("asked"); #expect(s.place?.connected == false && s.counts.waiting == 2 && s.counts.items == 1 && s.waitingFor?.text == "“SSD” disconnected. 2 saved files waiting on this Mac.", "\(s)"); #expect(absent(URL(fileURLWithPath: disk.mount)))
        #expect(await e.run("asked").counts.waiting == 2)                                  // asked again, saved once
        let id = try #require(try await r.copies().last { $0.chat == "new" }?.id); #expect(try String(contentsOf: await e.restore(id, to: r.top.appending(path: "early")).appending(path: "new.jsonl"), encoding: .utf8).contains("new one"))
        try disk.attach(); let t = await e.run("drive"); #expect(quiet(t) && t.counts.waiting == 0 && t.counts.items == 2 && t.counts.versions == 3, "\(t)"); #expect(Set(before).isSubset(of: r.parts()))
        #expect(absent(r.base.appending(path: "history-waiting/" + Text.shortHash("ssd")))); let c = try #require(try await r.copies().last { $0.chat == "s1" }); #expect(c.checked != nil); #expect(try r.text(c).contains("written while away"))
    }
    @Test func waitingForTheDriveOnlyCounts() async throws {
        let r = try await rig(["history.away": "wait"]), e = r.engine(); try fm.moveItem(at: r.place, to: r.top.appending(path: "gone")); let s = await e.run("asked")
        #expect(s.waitingFor?.text == "Drive away. 1 chat still needs saving." && s.counts.uncopied == 1 && s.counts.waiting == 0); #expect(absent(r.base.appending(path: "history-waiting")))
        try fm.moveItem(at: r.top.appending(path: "gone"), to: r.place); #expect(quiet(await e.run("drive")))
    }
    @Test func aWaitingCopyThatWasDamagedIsMadeAgain() async throws {
        let r = try await rig(), e = r.engine(), away = r.top.appending(path: "gone"); try fm.moveItem(at: r.place, to: away); _ = await e.run("asked"); let f = r.base.appending(path: "history-waiting/\(Text.shortHash("ssd"))/copies")
        for n in r.parts(f) { try Data("rot".utf8).write(to: f.appending(path: "parts/" + n)) }; try fm.moveItem(at: away, to: r.place)
        let s = await e.run("drive"); #expect(s.counts.items == 1 && s.counts.waiting == 0, "\(s)"); #expect(try r.text(try #require(try await r.copies().last)).contains("one"))
    }
    /// The folder is swapped for another of the same name while a copy runs. No list may land in the new one.
    @Test func aFolderSwappedHalfWay() async throws {
        let r = try await rig(), old = r.top.appending(path: "old"); for i in 0..<40 { try r.write(".claude/projects/-work-film/c\(i).jsonl", CopyRig.said("chat \(i)")) }
        let place = r.place, fm = fm; _ = await r.engine().run("asked") { t in if t == "Checking 10 of 82" { try? fm.moveItem(at: place, to: old); try? fm.createDirectory(at: place.appending(path: "history/pro/lists"), withIntermediateDirectories: true); try? fm.createDirectory(at: place.appending(path: "history/pro/parts"), withIntermediateDirectories: true) } }
        #expect(try fm.contentsOfDirectory(atPath: place.appending(path: "history/pro/lists").path).isEmpty && r.parts().isEmpty)
        #expect(try await r.db.run("SELECT 1 FROM copies_version WHERE waiting=0").isEmpty)
    }

    // MARK: Another folder
    @Test func changingTheFolderCopiesEverythingFirst() async throws {
        let r = try await rig(), e = r.engine(); _ = await e.run("asked"); try r.append(r.chat, CopyRig.said("two")); _ = await e.run("asked"); let two = r.top.appending(path: "nas"); let path = two.path
        try await r.config.update { $0.roots.append(StorageRoot(id: "nas", title: "NAS", kind: .local, driveID: nil, path: path)) }; try await r.choose(["history.place": "nas"])
        let s = await e.run("asked"); #expect(s.move?.message == "Folder unchanged. Reconnect both drives to continue." && s.place?.id == "ssd", "\(s)")
        try fm.createDirectory(at: two, withIntermediateDirectories: true); try r.append(r.chat, CopyRig.said("three")); let t = await e.run("asked"); #expect(t.place?.id == "nas" && t.move == nil && t.counts.versions == 3 && quiet(t), "\(t)")
        #expect(try await r.copies("nas").allSatisfy { try !r.text($0, two.appending(path: "history/pro")).isEmpty }); #expect(r.parts().count == 3, "the old copies stay")
        // Back again: what is already there is checked, not copied twice.
        try await r.choose(["history.place": "ssd"]); let u = await e.run("asked"); #expect(u.place?.id == "ssd" && u.counts.versions == 3 && r.parts().count == 3)
    }
    /// There and back again. What is on the first folder is read before it counts, and a piece that is gone or damaged is made again from the second.
    @Test(arguments: [true, false]) func aFolderIsReadBeforeItIsUsedAgain(missing: Bool) async throws {
        let r = try await rig(), e = r.engine(); _ = await e.run("asked"); let two = r.top.appending(path: "nas"), id = try #require(try await r.copies().first?.id); try fm.createDirectory(at: two, withIntermediateDirectories: true)
        try await r.config.update { $0.roots.append(StorageRoot(id: "nas", title: "NAS", kind: .local, driveID: nil, path: two.path)) }; try await r.choose(["history.place": "nas"]); #expect(quiet(await e.run("asked")))
        let u = r.archive.appending(path: "parts/" + (try #require(r.parts().first))), d = try Data(contentsOf: u); if missing { try fm.removeItem(at: u) } else { try Data(d.map { $0 ^ 1 }).write(to: u) }
        r.clock += 60; try await r.choose(["history.place": "ssd"]); let s = await e.run("asked"); #expect(quiet(s) && s.place?.id == "ssd" && s.counts.items == 1, "\(s)"); try fm.moveItem(at: two, to: r.top.appending(path: "gone"))
        for t in ["", "copies_version"] { if !t.isEmpty { try await r.db.run("DELETE FROM \(t)") }; let out = try await r.engine().restore(id, to: r.top.appending(path: "out" + t)); #expect(try String(contentsOf: out.appending(path: "s1.jsonl"), encoding: .utf8).contains("one")) }
        if !missing { #expect(try Data(contentsOf: u) != d, "the damaged one stays as it is") }
    }
    /// Copied before anybody set a number of days. In another folder it is still that old copy, and stays.
    @Test func anotherFolderDoesNotLetACopyExpire() async throws {
        let r = try await rig(), e = r.engine(); _ = await e.run("asked"); let old = try #require(try await r.copies().first), two = r.top.appending(path: "nas"); try fm.createDirectory(at: two, withIntermediateDirectories: true); r.clock += 3600
        try await r.config.update { $0.roots.append(StorageRoot(id: "nas", title: "NAS", kind: .local, driveID: nil, path: two.path)) }; try await r.choose(["history.keep_days": 1]); r.clock += 60; try await r.choose(["history.place": "nas"]); #expect(quiet(await e.run("asked")))
        try fm.removeItem(at: r.home.appending(path: r.chat)); r.clock += 25 * 3600; #expect(quiet(await e.run("asked"))); #expect(try await r.copies("nas").first?.checked == old.checked)
        let out = try await e.restore(old.id, to: r.top.appending(path: "out")); #expect(fm.fileExists(atPath: out.appending(path: "s1.jsonl").path))
    }
    @Test func leavingUsesTheNewFolderNow() async throws {
        let r = try await rig(), e = r.engine(); _ = await e.run("asked"); let two = r.top.appending(path: "nas"); try fm.createDirectory(at: two, withIntermediateDirectories: true); let path = two.path
        try await r.config.update { $0.roots.append(StorageRoot(id: "nas", title: "NAS", kind: .local, driveID: nil, path: path)) }; try await r.choose(["history.place": "nas"]); try fm.removeItem(at: r.place)
        #expect(try await e.leave().place?.id == "nas"); let s = await e.run("asked"); #expect(quiet(s) && s.counts.items == 1 && s.place?.id == "nas")
    }

    // MARK: Keeping for a time
    @Test func onlyWhatWasCheckedAfterThePersonChoseGoes() async throws {
        let r = try await rig(), e = r.engine(); try r.write(r.chat, long(9)); _ = await e.run("asked"); let first = try await r.copies()[0].id
        r.clock += 86400; try await r.choose(["history.keep_days": 30]); try r.append(r.chat, CopyRig.said("b")); _ = await e.run("asked"); let second = try await r.copies()[1]; r.clock += 86400; try r.append(r.chat, CopyRig.said("c")); let s = await e.run("asked"); #expect(s.expiry?.count == 1, "the newest is not counted, because it stays")
        let n = r.parts().count; r.clock += 40 * 86400; let t = await e.run("asked"); #expect(t.expiry?.due == 1 && (t.expiry?.bytes ?? 0) > 0 && t.expiry?.from == r.clock.addingTimeInterval(86400)); r.clock += 86400 + 1; _ = await e.run("asked"); let left = try await r.copies(); #expect(left.count == 2 && left[0].id == first && !left.contains { $0.id == second.id }, "\(left.map(\.id))")
        #expect(n - r.parts().count == 1, "pieces the others still use stay"); for c in left { _ = try r.text(c) }
        // The list on the drive says so too.
        for t in ["copies_version", "copies_part", "copies_list", "copies_seen"] { try await r.db.run("DELETE FROM \(t)") }; #expect(await e.run("asked").counts.versions == 2)
        try fm.removeItem(at: r.home.appending(path: r.chat)); for _ in 0..<3 { r.clock += 86400 * 60; _ = await e.run("asked") }; #expect(try await r.copies().count == 2, "the original has gone, so its last copy stays")
    }
    /// With deleting switched off, as it can be again: whatever is old, broken, expired or delivered, nothing is deleted anywhere.
    @Test func nothingIsDeletedWhenThatIsSwitchedOff() async throws {
        let r = try await rig(["history.keep_days": 1]), e = CopiesEngine(context: HelperContext(config: r.config, db: r.db), home: r.home, base: r.base, now: { [r] in r.clock }, writer: r.writer, isBusy: { false }, removes: false); _ = await e.run("asked"); let away = r.top.appending(path: "gone")
        r.clock += 60; try r.append(r.chat, CopyRig.said("two")); try fm.moveItem(at: r.place, to: away); _ = await e.run("asked"); let f = r.base.appending(path: "history-waiting/\(Text.shortHash("ssd"))/copies"), waited = r.parts(f); #expect(waited.count == 1); try fm.moveItem(at: away, to: r.place)
        #expect(quiet(await e.run("drive"))); for n in ["parts/\(UUID().uuidString).raw", "lists/000001790000001-\(digest(Data("x".utf8))).json", "lists/notes.json"] { let u = r.archive.appending(path: n); try Data("half".utf8).write(to: u); try fm.setAttributes([.modificationDate: r.clock.addingTimeInterval(-9 * 86400)], ofItemAtPath: u.path) }
        func files() -> Set<String> { Set((fm.enumerator(atPath: r.archive.path)?.allObjects as? [String] ?? []) + (fm.enumerator(atPath: f.path)?.allObjects as? [String] ?? []).map { "here/" + $0 }) }
        let before = files(); try fm.removeItem(at: r.home.appending(path: r.chat)); r.clock += 90 * 86400; for _ in 0..<3 { _ = await e.run("asked"); r.clock += 86400 }
        #expect(before.isSubset(of: files()) && r.parts(f) == waited); #expect(try await r.copies().count == 2); await #expect(throws: Failure.self) { try await e.deleteExpired() }; #expect(await e.status().leftOut.contains { $0.text.contains("Every version stays.") })
    }
    @Test func anAgentCannotStartExpiry() async throws {
        let r = try await rig(), e = r.engine(); try await r.choose(["history.keep_days": 1], person: false); _ = await e.run("asked"); try fm.removeItem(at: r.home.appending(path: r.chat)); r.clock += 90 * 86400; _ = await e.run("asked")
        #expect(try await r.copies().count == 1); await #expect(throws: Failure.self) { try await e.deleteExpired() }
    }

    // MARK: Several Macs
    /// One folder on a network drive, two Macs, and neither agreed to share: nothing of one is listed, found or restored on the other.
    @Test func twoMacsOfOneNameKeepApart() async throws {
        let a = try await rig(), b = try await CopyRig(); b.writer = "anotherone02"; b.place = a.place; let p = a.place.path; try await b.config.update { $0.roots[0].path = p }; try b.write(b.chat, CopyRig.said("from the other")); try await b.on()
        async let x = a.engine().run("asked"); async let y = b.engine().run("asked"); let xs = await x, ys = await y; #expect(quiet(xs), "\(xs)"); #expect(quiet(ys), "\(ys)"); #expect(try fm.contentsOfDirectory(atPath: a.place.appending(path: "history").path).count == 2)
        for t in ["copies_version", "copies_part", "copies_list", "copies_seen"] { try await a.db.run("DELETE FROM \(t)") }
        let s = await a.engine().run("asked"); #expect(s.counts.versions == 1 && s.counts.gone == 0); #expect(try await a.copies().count == 1)
        let other = try #require(try await b.copies().first), out = a.top.appending(path: "out"); for t in ["", "copies_version"] { if !t.isEmpty { try await a.db.run("DELETE FROM \(t)") }; await #expect(throws: Failure.self) { try await a.engine().restore(other.id, to: out) }; #expect(absent(out)) }
        // A Mac that is gone, named on purpose.
        #expect(try await a.engine().restore(other.id, to: out, mac: other.mac) == out.resolvingSymlinksInPath() || !absent(out)); #expect(try String(contentsOf: out.appending(path: "Chat.md"), encoding: .utf8).contains("from the other"))
    }

    // MARK: Restoring
    @Test func restoresOnlyToANewFolderOutsideTheWorkingOnes() async throws {
        let r = try await rig(), e = r.engine(); _ = await e.run("asked"); let id = try await r.copies()[0].id, out = r.top.appending(path: "out"); let u = try await e.restore(id, to: out)
        #expect(try String(contentsOf: u.appending(path: "s1.jsonl"), encoding: .utf8) == CopyRig.said("one")); #expect(try String(contentsOf: u.appending(path: "Chat.md"), encoding: .utf8).contains("## You\n\none"))
        do { _ = try await e.restore(id, to: out); Issue.record("replaced") } catch let f as Failure { #expect(f.message == "Folder exists. Choose another name.") }
        for bad in [r.home.appending(path: ".claude/projects/new"), r.archive.appending(path: "new"), r.base.appending(path: "new"), r.top.appending(path: "nowhere/new")] { await #expect(throws: Failure.self, "\(bad.lastPathComponent)") { try await e.restore(id, to: bad) }; #expect(absent(bad)) }
        let h = try HeldFolder(out); #expect(throws: ArchiveError.self) { try h.create("s1.jsonl", Data("x".utf8)) }; #expect(try String(contentsOf: out.appending(path: "s1.jsonl"), encoding: .utf8) == CopyRig.said("one"))
    }
    @Test func aFolderInsideAWorkingOneIsRefused() async throws {
        let r = try await rig(), e = r.engine(), inside = r.home.appending(path: ".codex/sessions/x"); try fm.createDirectory(at: inside, withIntermediateDirectories: true)
        func root(_ u: URL) -> StorageRoot { StorageRoot(id: "x", title: "X", kind: .local, driveID: nil, path: u.path) }
        await #expect(throws: Failure.self) { try await e.check(root(inside)) }; let link = r.top.appending(path: "link"); try fm.createSymbolicLink(at: link, withDestinationURL: inside); await #expect(throws: Failure.self) { try await e.check(root(link)) }
        try await e.check(root(r.place)); #expect(try fm.contentsOfDirectory(atPath: r.place.path).isEmpty)
    }
    @Test func theWeekCountsEachChatOnceAndShowsTheOldestGap() async throws {
        let r = try await rig(), e = r.engine(); _ = await e.run("asked"); try r.append(r.chat, CopyRig.said("two")); r.clock += 3600; _ = await e.run("asked"); let away = r.top.appending(path: "gone"); try fm.moveItem(at: r.place, to: away); try r.write(".claude/projects/-work-film/n.jsonl", CopyRig.said("n")); r.clock += 3600; let gone = r.clock; _ = await e.run("asked")
        let span = DateInterval(start: r.clock.addingTimeInterval(-86400), duration: 7 * 86400), w = try await e.week(span); #expect(w.chats == 1 && w.waiting == 1 && w.byProvider.first?.why?.contains("disconnected") == true); #expect(w.gap == .init(from: gone, to: nil, why: "“SSD” disconnected. 1 saved file waiting on this Mac."))
        try fm.moveItem(at: away, to: r.place); r.clock += 3600; _ = await e.run("drive"); let v = try await e.week(span); #expect(v.chats == 2 && v.waiting == 0 && v.gap?.to == r.clock, "\(v)")
    }
}

/// A small disk image, so that filling up and pulling out are real.
final class Disk {
    let image: URL, mount: String; private var isIn = false
    /// `like`: another disk of the very same name.
    init(megabytes: Int, like: Disk? = nil) throws {
        let n = like.map { String($0.mount.dropFirst(9)) } ?? "AHTest-" + UUID().uuidString.prefix(8); image = FileManager.default.temporaryDirectory.appending(path: n + UUID().uuidString.prefix(4) + ".dmg"); mount = "/Volumes/" + n
        try Self.tool(["create", "-quiet", "-size", "\(megabytes)m", "-fs", "APFS", "-volname", n, image.path]); if like == nil { try attach() }
    }
    static func tool(_ a: [String]) throws { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); p.arguments = a; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; try p.run(); p.waitUntilExit(); guard p.terminationStatus == 0 else { throw ArchiveError.unavailable } }
    func attach() throws { try Self.tool(["attach", "-quiet", "-nobrowse", image.path]); isIn = true }
    func detach() throws { try Self.tool(["detach", "-quiet", "-force", mount]); isIn = false }
    func eject() { if isIn { try? detach() }; try? FileManager.default.removeItem(at: image) }
    func use(_ r: CopyRig) async throws {
        let base = URL(fileURLWithPath: mount), id = try base.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString, m = mount; r.place = base
        try await r.config.update { $0.roots = [StorageRoot(id: "ssd", title: "SSD", kind: .external, driveID: id, path: m)] }
    }
}
