import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// Cut off, damaged or hostile: nothing that was saved is lost, and nothing is called saved that is not. Made-up homes and drives only.
@Suite struct HardenTests {
    private func rig(_ level: String = "all") async throws -> CopyRig { let r = try await CopyRig(); try await r.on(["history.level": .string(level)]); return r }
    private func tree(_ r: CopyRig) -> URL { r.place.appending(path: "originals/pro") }
    private let saved = "claude/projects/-work-film/s1.jsonl"

    /// The power went between making the owner's mark and writing it.
    @Test func anEmptyOwnersMarkDoesNotLockTheFolderForGood() async throws {
        let r = try await rig(), t = tree(r); try r.write(r.chat, CopyRig.said("hello")); try FileManager.default.createDirectory(at: t.appending(path: ".partial"), withIntermediateDirectories: true); try Data().write(to: t.appending(path: ".owner"))
        let st = await r.engine().run("asked"); #expect(quiet(st)); #expect(st.originals?.waitingFor == nil)
        #expect(try Data(contentsOf: t.appending(path: saved)) == Data(CopyRig.said("hello").utf8)); #expect(try String(contentsOf: t.appending(path: ".owner"), encoding: .utf8) == r.writer)
    }
    @Test func anEmptyMarkBesideSavedChatsIsNotTakenOver() async throws {
        let r = try await rig(), t = tree(r); try r.write(r.chat, CopyRig.said("hello")); try FileManager.default.createDirectory(at: t.appending(path: "claude"), withIntermediateDirectories: true); try Data().write(to: t.appending(path: ".owner"))
        #expect(await r.engine().run("asked").originals?.waitingFor == "taken")
    }
    /// macOS did not say which Mac this is. Two such Macs must not be taken for one.
    @Test func aMacThatDoesNotKnowItselfClaimsNothing() async throws {
        let r = try await rig(), root = try #require(await r.config.value.roots.first)
        #expect(throws: ArchiveError.self) { try CopyDrive.claim(root, ["pro"], writer: "") }
        #expect(throws: ArchiveError.self) { try OriginalsFolderOnDrive(r.place, level: .all, mac: "pro", writer: "") }
    }
    /// Cut short on the drive, and the tool has deleted its own. The list still names it, so it has to be said each time.
    @Test func aSavedChatThatWasCutShortStaysReported() async throws {
        let r = try await rig(); try r.write(r.chat, CopyRig.said("hello") + CopyRig.said("more")); try r.write(".claude/projects/-work-film/s2.jsonl", CopyRig.said("two")); let e = r.engine(); #expect(quiet(await e.run("asked")))
        let u = tree(r).appending(path: saved), whole = try Data(contentsOf: u); try FileManager.default.removeItem(at: r.home.appending(path: r.chat)); try whole.prefix(20).write(to: u)
        r.clock += 86400 * 2; for _ in 0..<3 { r.clock += 600; let st = await e.run("asked"); #expect(st.problems.map(\.id) == ["damaged"], "\(st.problems)"); #expect(!st.failed) }
        // Whole again, for example from the drive's own snapshot.
        try whole.write(to: u); r.clock += 600; let st = await e.run("asked"); #expect(quiet(st), "\(st.problems)")
    }
    /// The look was made, and the run ended before the file was saved again. The next one still knows.
    @Test func whatWasFoundShortIsRememberedWhenTheRunEnds() async throws {
        let r = try await rig(); try r.write(r.chat, CopyRig.said("hello") + CopyRig.said("more")); let e = r.engine(); #expect(quiet(await e.run("asked")))
        let u = tree(r).appending(path: saved), whole = try Data(contentsOf: u); try whole.prefix(20).write(to: u); r.clock += 86400 * 2
        r.room = 0; _ = await e.run("time"); r.room = 1 << 50; r.clock += 600; _ = await e.run("time"); #expect(try Data(contentsOf: u) == whole)
    }
    /// A call that hung on a network drive comes back after its run was given up, and after the next run saved more.
    @Test func aCallThatComesBackLateTakesNothingAway() async throws {
        let r = try await rig(), old = Data("one\n".utf8), new = Data("two\nthree\n".utf8)
        func folder() throws -> OriginalsFolderOnDrive { try OriginalsFolderOnDrive(r.place, level: .all, mac: "pro", writer: r.writer) }
        let a = try folder(), x = try a.place("claude/x.jsonl", modified: 1000, stamp: Date()) { put in try old.withUnsafeBytes { try put($0) } }, b = try folder(), u = b.url.appending(path: "claude/x.jsonl")
        let was = SavedOriginal(mark: "m", src: x.size, srcSum: x.sum, dst: x.size, dstSum: x.sum, state: x.state, at: 0, modified: 1000, tail: x.tail)
        #expect(throws: (any Error).self) { try a.extend("claude/x.jsonl", was, modified: 1001) { _ in a.leave(); _ = try b.extend("claude/x.jsonl", was, modified: 1001) { put in try new.withUnsafeBytes { try put($0) } }; throw ArchiveError.unavailable } }
        #expect(try Data(contentsOf: u) == old + new)
        #expect(throws: (any Error).self) { try a.place("claude/x.jsonl", modified: 1000, stamp: Date()) { put in try old.withUnsafeBytes { try put($0) } } }
        #expect(try Data(contentsOf: u) == old + new); #expect(try FileManager.default.contentsOfDirectory(atPath: u.deletingLastPathComponent().path) == ["x.jsonl"])
    }
    /// Another user of a shared drive writes a list whose sizes cannot be. It must not stop saving, now or at any later run.
    @Test func aListWithSizesThatCannotBeStopsNothing() async throws {
        let r = try await rig("light"); try r.write(r.chat, CopyRig.said("hello")); let e = r.engine(); #expect(quiet(await e.run("asked"))); let o = try CopyFolder(url: r.archive).open(), good = try #require(try await r.copies().first)
        var bad = good; bad.id = Copy.newID(); bad.key = "claude/chat/evil"; bad.bytes = .max; for i in bad.pieces.indices { bad.pieces[i].stored = .max }; let p = bad.pieces[0]; bad.pieces.append(Piece(part: Part(name: UUID().uuidString + ".raw", bytes: p.part.bytes, hash: p.part.hash), stored: .max))
        try o.write(CopyList(mac: "pro", at: r.clock, copies: [bad], removed: []))
        try r.append(r.chat, CopyRig.said("more")); r.clock += 60; let one = await e.run("asked"); #expect(one.counts.versions == 2); r.clock += 60; let two = await e.run("asked"); #expect(quiet(two), "\(two.problems)"); #expect(two.counts.bytes > 0)
    }
    /// The list for other programs could not be written that time. Nothing changes afterwards, and it is made all the same.
    @Test func aListThatCouldNotBeWrittenIsWrittenLater() async throws {
        let r = try await rig(); try r.write(r.chat, CopyRig.said("hello")); let e = r.engine(); #expect(quiet(await e.run("asked"))); let list = tree(r).appending(path: "files.jsonl")
        try r.write(".claude/projects/-work-film/s2.jsonl", CopyRig.said("two")); r.clock += 60; try #require(chflags(list.path, UInt32(UF_IMMUTABLE)) == 0); _ = await e.run("time"); try #require(chflags(list.path, 0) == 0)
        #expect(try !String(contentsOf: list, encoding: .utf8).contains("s2.jsonl")); r.clock += 60; _ = await e.run("time"); #expect(try String(contentsOf: list, encoding: .utf8).contains("s2.jsonl"))
    }
    @Test func aPieceFromAnotherMacWithAPlaceThatCannotBe() async throws {
        let t = try await CarryTests.Two(); try t.away.write(t.away.chat, CopyRig.said("hello")); _ = await t.copies.run("asked"); await t.send()
        let i = CarryTalk.Item(name: UUID().uuidString + ".raw", bytes: .max, sum: "x"), d = try CarryTalk.pack([CarryTalk.Piece(item: i, at: .max, data: Data("abc".utf8))])
        await #expect(throws: (any Error).self) { _ = try await t.carrier.take(["step": "put", "d": .string(d)], from: "pro", spool: 1 << 40) }
    }
    @Test(arguments: [Double.nan, .infinity, 1e300, -1e300]) func aTimeThatCannotBe(_ t: Double) async throws {
        let r = try await rig(), f = try OriginalsFolderOnDrive(r.place, level: .all, mac: "pro", writer: r.writer), d = Data("one\n".utf8)
        _ = try f.place("claude/x.jsonl", modified: t, stamp: Date()) { put in try d.withUnsafeBytes { try put($0) } }; #expect(try Data(contentsOf: f.url.appending(path: "claude/x.jsonl")) == d)
    }

    // MARK: Many lists
    /// As many lists as that many rounds would leave, with one copy in each. One of them was removed for good since.
    private func manyLists(_ r: CopyRig, _ n: Int) async throws -> (open: CopyFolder.Open, dead: String) {
        try r.write(r.chat, CopyRig.said("hello")); #expect(quiet(await r.engine().run("asked"))); let o = try CopyFolder(url: r.archive).open(), good = try #require(try await r.copies().first)
        for i in 1..<n { var c = good; c.id = Copy.newID(); c.key = "claude/chat/made-up-\(i)"; c.copied = good.copied + Double(i); try o.write(CopyList(mac: "pro", at: r.clock + Double(i), copies: [c], removed: [])) }
        let dead = try o.read(try #require(try o.listNames().last)).copies[0].id; try o.write(CopyList(mac: "pro", at: r.clock + Double(n), copies: [], removed: [dead])); return (o, dead)
    }
    /// What the drive says it holds, whatever lists that is spread over.
    private func said(_ o: CopyFolder.Open) throws -> [String] { let l = try CopyRun.onDrive(o, "pro"); #expect(l.broken.isEmpty); return try (l.copies + l.dead.values).map { String(decoding: try CopyCode.write.encode($0), as: UTF8.self) }.sorted() + l.removed.sorted() }
    @Test func manyListsBecomeOne() async throws {
        let r = try await rig("light"), (o, dead) = try await manyLists(r, 300), was = try said(o), e = r.engine(); #expect(try o.listNames().count == 301)
        r.clock += 3600; let one = await e.run("asked"); #expect(quiet(one), "\(one.problems)"); #expect(try o.listNames().count == 1); #expect(try said(o) == was); #expect(one.counts.versions == 299)
        // The next rounds find nothing wrong, know no list that is gone, and what was removed stays removed.
        for _ in 0..<2 { r.clock += 86400; #expect(quiet(await e.run("asked"))) }; #expect(try await r.db.run("SELECT name FROM copies_list").compactMap { $0["name"]?.string } == o.listNames()); #expect(try await !r.copies().contains { $0.id == dead })
        // A Mac that lost its own notes knows all of it from the drive.
        for t in ["copies_version", "copies_part", "copies_list", "copies_seen"] { try await r.db.run("DELETE FROM \(t)") }; r.clock += 3600; #expect(await r.engine().run("asked").counts.versions == 299)
    }
    @Test func aFewListsStayAndManyWaitForTheNextDay() async throws {
        let r = try await rig("light"), (o, _) = try await manyLists(r, 150), e = r.engine(); r.clock += 3600; #expect(quiet(await e.run("asked"))); #expect(try o.listNames().count == 151)
        let good = try #require(try await r.copies().first); func more(_ n: Int) throws { for i in 0..<n { var c = good; c.id = Copy.newID(); c.key = "claude/chat/more-\(c.id)"; try o.write(CopyList(mac: "pro", at: r.clock + Double(i), copies: [c], removed: [])) } }
        try more(100); r.clock += 3600; #expect(quiet(await e.run("asked"))); #expect(try o.listNames().count == 1); try more(250); r.clock += 3600; #expect(quiet(await e.run("asked"))); #expect(try o.listNames().count == 251); r.clock += 86400; #expect(quiet(await e.run("asked"))); #expect(try o.listNames().count == 1)
    }
    /// One that cannot be read may name a copy that nothing else does. Then all of them stay.
    @Test func noListGoesWhileOneIsBroken() async throws {
        let r = try await rig("light"), (o, _) = try await manyLists(r, 250), n = try #require(try o.listNames().dropFirst(5).first), e = r.engine(); r.clock += 60; r.room = 0; _ = await e.run("asked"); r.room = 1 << 50; let before = try o.listNames().count
        try Data("{}".utf8).write(to: r.archive.appending(path: "lists/" + n)); r.clock += 86400; _ = await e.run("asked"); #expect(try o.listNames().count >= before)
    }
    @Test func cutOffAnywhereWhileListsAreGathered() async throws {
        struct Cut: Error {}
        let r = try await rig("light"), (o, _) = try await manyLists(r, 12), was = try said(o), e = r.engine(), c = await r.config.value, run = await e.run(HistoryPlan(), nil, "asked", c, { _ in }); r.clock += 60; #expect(quiet(await e.run("asked")))
        let drive = CopyDrive(try #require(await r.config.value.roots.first), mac: "pro", config: await r.config.value), names = try o.listNames(), kept = try names.map { ($0, try Data(contentsOf: r.archive.appending(path: "lists/" + $0))) }
        for stop in 1...14 { var n = 0; do { try await run.gather(drive, o, forgets: false) { n += 1; if n == stop { throw Cut() } } } catch is Cut {}; #expect(try said(o) == was, "after step \(stop)")
            // And the next run is content with what it finds, and the next time finishes it.
            r.clock += 60; let st = await r.engine().run("asked"); #expect(quiet(st), "after step \(stop): \(st.problems)"); try await run.gather(drive, o, forgets: false); #expect(try o.listNames().count == 1 && said(o) == was)
            for n in try o.listNames() { try FileManager.default.removeItem(at: r.archive.appending(path: "lists/" + n)) }; for (n, d) in kept { try d.write(to: r.archive.appending(path: "lists/" + n)) } }
    }

    // MARK: Damage of the same length
    private func hurt(_ u: URL) throws { var d = try Data(contentsOf: u); d[d.startIndex + 30] ^= 1; let h = try FileHandle(forWritingTo: u); try h.write(contentsOf: d); try h.close() }
    /// One byte is wrong on the drive and the length is right. The original has not changed since, and is saved again all the same. The bad one stays beside it.
    @Test(arguments: ["all", "core"]) func damageOfTheSameLengthIsSavedAgain(_ level: String) async throws {
        let r = try await rig(level); try r.write(r.chat, CopyRig.said("hello")); try r.write(".claude/projects/-work-film/s1/tool-results/a.txt", String(repeating: "made up. ", count: 20)); r.clock += 1; let e = r.engine(); #expect(quiet(await e.run("asked")))
        r.clock += 3600; try r.append(r.chat, CopyRig.said("more")); #expect(quiet(await e.run("asked")))                   // grown: only the new line was read back
        let top = r.place.appending(path: level == "all" ? "originals/pro" : "core/pro"), files = try #require(FileManager.default.enumerator(at: top, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { ["jsonl", "txt"].contains($0.pathExtension) && $0.lastPathComponent != "files.jsonl" }; #expect(files.count == 2, "\(files.map(\.lastPathComponent))")
        let good = try files.map { try Data(contentsOf: $0) }; for u in files { try hurt(u) }
        r.clock += 2 * 86400; let st = await e.run("time"); #expect(st.problems.map(\.id) == ["copy"], "\(st.problems)"); for (u, d) in zip(files, good) { #expect(try Data(contentsOf: u) == d, "\(u.lastPathComponent)") }
        #expect(st.originals?.versions == 2); r.clock += 600; #expect(quiet(await e.run("time")))
    }
    /// The same, and the tool has deleted its own. It is said until it is whole again, also when only its length is looked at in between.
    @Test func damageOfTheSameLengthWithoutAnOriginalStaysReported() async throws {
        let r = try await rig(); try r.write(r.chat, CopyRig.said("hello")); try r.write(".claude/projects/-work-film/s2.jsonl", CopyRig.said("two")); let e = r.engine(); #expect(quiet(await e.run("asked"))); let u = tree(r).appending(path: saved), whole = try Data(contentsOf: u)
        try FileManager.default.removeItem(at: r.home.appending(path: r.chat)); try hurt(u); r.clock += 2 * 86400
        for _ in 0..<3 { r.clock += 86400; let st = await e.run("time"); #expect(st.problems.map(\.id) == ["damaged"], "\(st.problems)"); #expect(!st.failed) }
        try whole.write(to: u); r.clock += 86400; let st = await e.run("time"); #expect(quiet(st), "\(st.problems)")
    }
    /// Not opened is not damaged. Nothing is written again for it, and it is looked at the next day.
    @Test func whatCannotBeOpenedNowIsNotCalledDamaged() async throws {
        let r = try await rig(); for n in 1...2 { try r.write(".claude/projects/-work-film/s\(n).jsonl", CopyRig.said("chat \(n)")) }; let e = r.engine(); #expect(quiet(await e.run("asked"))); let u = tree(r).appending(path: "claude/projects/-work-film/s1.jsonl"), was = try Data(contentsOf: u), all = try FileManager.default.subpathsOfDirectory(atPath: tree(r).path).sorted()
        chmod(u.path, 0); for _ in 0..<2 { r.clock += 86400; let st = await e.run("time"); #expect(quiet(st), "\(st.problems)") }; chmod(u.path, 0o600); #expect(try Data(contentsOf: u) == was); #expect(try FileManager.default.subpathsOfDirectory(atPath: tree(r).path).sorted() == all)
        var bad = was; bad[bad.count / 2] ^= 1; try bad.write(to: u); r.clock += 86400; _ = await e.run("time"); #expect(try Data(contentsOf: u) == was, "now it is read, and saved again")
    }
    /// It is on the drive no more, and the tool has deleted its own. That is said until it is back, or for 30 days. One that can be saved again is saved, without a word.
    @Test func aSavedChatThatVanishedIsSaid() async throws {
        let r = try await rig(); for n in 1...3 { try r.write(".claude/projects/-work-film/s\(n).jsonl", CopyRig.said("chat \(n)")) }; let e = r.engine(); #expect(quiet(await e.run("asked"))); let fm = FileManager.default, u = (1...3).map { tree(r).appending(path: "claude/projects/-work-film/s\($0).jsonl") }, whole = try Data(contentsOf: u[0]), list = tree(r).appending(path: "files.jsonl")
        for n in 1...2 { try fm.removeItem(at: r.home.appending(path: ".claude/projects/-work-film/s\(n).jsonl")) }; for f in u { try fm.removeItem(at: f) }
        for _ in 0..<2 { r.clock += 86400; let st = await e.run("time"); #expect(st.problems.map(\.id) == ["vanished"] && st.problems.first?.text.hasPrefix("2 saved files") == true, "\(st.problems)"); #expect(!st.failed && st.waitingFor == nil) }; #expect(fm.fileExists(atPath: u[2].path))
        // Put back: found, read whole, and on the list again. Another one in its place, or half of it, is not taken for it.
        try whole.write(to: u[0]); r.clock += 86400; var st = await e.run("time"); #expect(st.problems.count == 1 && st.problems.first?.text.hasPrefix("A saved file") == true, "\(st.problems)"); #expect(try String(contentsOf: list, encoding: .utf8).contains("s1.jsonl"))
        try Data(repeating: 65, count: 4000).write(to: u[1]); r.clock += 86400; st = await e.run("time"); #expect(st.problems.map(\.id) == ["damaged"], "\(st.problems)"); try fm.removeItem(at: u[1]); r.clock += 86400; st = await e.run("time"); #expect(st.problems.map(\.id) == ["vanished"], "\(st.problems)")
        r.clock += 31 * 86400; st = await e.run("time"); #expect(quiet(st), "\(st.problems)")
    }
    /// Somebody asks for a save an hour after the last one. A file whose bytes changed on the drive, with its length and time kept, is found then, not on the next day.
    @Test(arguments: ["core", "all", "light"]) func damageIsFoundWhenASaveIsAskedFor(_ level: String) async throws {
        let r = try await rig(level), fm = FileManager.default; for i in 0..<3 { try r.write(".claude/projects/-work-film/s\(i).jsonl", CopyRig.said("chat \(i)")) }; let e = r.engine(); #expect(quiet(await e.run("asked")))
        let top = level == "light" ? r.archive.appending(path: "parts") : r.place.appending(path: "\(level == "all" ? "originals" : "core")/pro/claude/projects/-work-film"), u = top.appending(path: level == "light" ? try #require(r.parts().first) : "s1.jsonl"), good = try Data(contentsOf: u), at = try fm.attributesOfItem(atPath: u.path)[.modificationDate]
        var d = good; d[d.count / 2] ^= 1; let h = try FileHandle(forWritingTo: u); try h.write(contentsOf: d); try h.close(); try fm.setAttributes([.modificationDate: at as Any], ofItemAtPath: u.path)
        r.clock += 3600; #expect(quiet(await e.run("time")), "by itself it has its turn on another day"); let st = await e.run("asked"); #expect(!st.problems.isEmpty, "\(st)")
        r.clock += 3600; let after = await e.run("asked"); #expect(quiet(after), "\(after.problems)"); if level != "light" { #expect(try Data(contentsOf: u) == good) }
    }
    /// On a share a name with an accent was not found again a few seconds after it was written, so the file was saved again and again, and never counted.
    @Test func aNameWithAnAccentHasOneSpellingOnAShare() {
        let whole = "claude/o20 \u{E9}.txt", parts = "claude/o20 e\u{301}.txt", bytes = { (s: String) in Array(s.utf8) }, on = OriginalsFolderOnDrive.spelled
        #expect(bytes(on(whole, "smbfs")) == bytes(parts) && bytes(on(parts, "smbfs")) == bytes(parts)); #expect(bytes(on("a/\u{304C} \u{4E2D}.txt", "smbfs")) == bytes("a/\u{304B}\u{3099} \u{4E2D}.txt"))
        #expect(bytes(on(whole, "apfs")) == bytes(whole) && on("claude/plain.txt", "smbfs") == "claude/plain.txt" && on(".partial/x", "smbfs") == ".partial/x")
    }
    /// macOS took 232 seconds to say that a share has no hard links, for every list that was written there. So it is not asked. The way without them never writes over a file.
    @Test func aShareIsNotAskedForLinks() throws {
        #expect(!HeldFolder.hasLinks("smbfs") && HeldFolder.hasLinks("apfs") && HeldFolder.hasLinks("nfs")); let u = FileManager.default.temporaryDirectory.appending(path: "links-" + UUID().uuidString); try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: u) }
        let f = open(u.path, O_RDONLY); defer { close(f) }; #expect(HeldFolder.triesLinks(f))
        let h = try HeldFolder(u), d = Data("list".utf8); try h.create("a", d); try h.publish("a", as: "b", data: d); #expect(try h.read("b", limit: 10) == d); try h.create("c", Data("other".utf8)); #expect(throws: (any Error).self) { try h.publish("c", as: "b", data: Data("other".utf8)) }; #expect(try h.read("b", limit: 10) == d)
    }
    /// Each day those that were not read for longest, and none twice before all of them were.
    @Test func aPartIsReadEachDayAndAllOfThemInTime() async throws {
        let r = try await rig(); for i in 0..<6 { try r.write(".claude/projects/-work-film/s\(i).jsonl", CopyRig.said("chat \(i)")) }; let e = r.engine(); #expect(quiet(await e.run("asked"))); await e.read(atLeast: 1)
        func read() async throws -> [Double] { try await r.db.run("SELECT record FROM originals_file ORDER BY path").compactMap { try JSONDecoder().decode(SavedOriginal.self, from: Data(($0["record"]?.string ?? "").utf8)).looked } }
        for n in 1...6 { r.clock += 86400; #expect(quiet(await e.run("time"))); #expect(try await read().count == n) }; #expect(Set(try await read()).count == 6)
    }
}
