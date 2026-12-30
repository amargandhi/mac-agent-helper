import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// What must never happen to a copy, one test for each finding in the project’s own notes. Deleting is switched on here, so that it can go wrong.
@Suite(.serialized) struct CopiesSafetyTests {
    private let fm = FileManager.default
    private func rig(_ more: [String: JSONValue?] = [:]) async throws -> CopyRig { let r = try await CopyRig(); try await r.on(["history.away": "stage"].merging(more) { $1 }); return r }
    private let other = ".claude/projects/-work-film/n.jsonl"
    private func waiting(_ r: CopyRig) -> URL { r.base.appending(path: "history-waiting/\(Text.shortHash("ssd"))/copies") }
    private func said(_ r: CopyRig, _ id: String, _ out: String) async throws -> String { let u = try await r.engine().restore(id, to: r.top.appending(path: out)), n = try #require(try fm.contentsOfDirectory(atPath: u.path).first { $0 != "Chat.md" }); return try String(contentsOf: u.appending(path: n), encoding: .utf8) }
    private func mode(_ u: URL, _ m: Int) throws { try fm.setAttributes([.posixPermissions: m], ofItemAtPath: u.path) }
    /// Every file below, with what is in it.
    private func files(_ u: URL) -> [String: Data] { (fm.enumerator(atPath: u.path)?.allObjects as? [String] ?? []).reduce(into: [:]) { if let d = try? Data(contentsOf: u.appending(path: $1)) { $0[$1] = d } } }
    private func age(_ u: URL, _ r: CopyRig, days: Double) throws { try fm.setAttributes([.modificationDate: r.clock.addingTimeInterval(-days * 86400)], ofItemAtPath: u.path) }

    // MARK: 1. What waits on this Mac
    @Test func aRefusedDeliveryLosesNothing() async throws {
        let r = try await rig(), away = r.top.appending(path: "gone"); try r.write(r.chat, CopyRig.said("one")); #expect(quiet(await r.engine().run("asked"))); try fm.moveItem(at: r.place, to: away)
        try r.write(other, CopyRig.said("only here")); #expect(await r.engine().run("asked").counts.waiting == 1); let id = try #require(try await r.copies().last?.id), held = files(waiting(r)); try fm.removeItem(at: r.home.appending(path: other)); try fm.moveItem(at: away, to: r.place)
        let was = r.clock; r.clock += 60; try mode(r.archive.appending(path: "parts"), 0o555); for _ in 0..<2 { let s = await r.engine().run("drive"); #expect(s.counts.waiting == 1 && s.lastChecked == was && !s.problems.isEmpty, "\(s)") }
        #expect(files(waiting(r)) == held); #expect(try await said(r, id, "here") == CopyRig.said("only here")); try mode(r.archive.appending(path: "parts"), 0o755)
        let s = await r.engine().run("drive"); #expect(quiet(s) && s.counts.waiting == 0 && s.counts.items == 2, "\(s)"); #expect(absent(waiting(r))); #expect(try await said(r, id, "there") == CopyRig.said("only here"))
    }
    /// Two Macs with one name. The second saved something here before it ever saw the drive.
    @Test func whatWaitedFollowsTheMacsNewName() async throws {
        let a = try await rig(); try a.write(a.chat, CopyRig.said("from A")); #expect(quiet(await a.engine().run("asked"))); let theirs = files(a.archive)
        let b = try await rig(), away = b.top.appending(path: "gone"); b.writer = "anotherone02"; b.place = a.place; try await b.config.update { [p = a.place.path] in $0.roots[0].path = p }; try fm.moveItem(at: a.place, to: away)
        try b.write(b.chat, CopyRig.said("from B")); #expect(await b.engine().run("asked").counts.waiting == 1); let id = try #require(try await b.copies().last?.id); try fm.removeItem(at: b.home.appending(path: b.chat)); try fm.moveItem(at: away, to: a.place)
        // The name is changed, and then the drive refuses.
        let mine = a.place.appending(path: "history/pro-anothe"); try fm.createDirectory(at: mine.appending(path: "parts"), withIntermediateDirectories: true); try mode(mine.appending(path: "parts"), 0o555)
        let s = await b.engine().run("drive"); #expect(s.counts.waiting == 1 && !s.problems.isEmpty, "\(s)"); #expect(try await said(b, id, "here") == CopyRig.said("from B")); try mode(mine.appending(path: "parts"), 0o755)
        let t = await b.engine().run("drive"); #expect(quiet(t) && t.counts.waiting == 0 && t.counts.items == 1, "\(t)"); #expect(try await said(b, id, "there") == CopyRig.said("from B")); #expect(files(a.archive) == theirs); #expect(!b.parts(mine).isEmpty)
    }
    /// The database was lost as well, and the files that wait still know what they are.
    @Test func whatWaitedIsFoundAgainUnderAnyName() async throws {
        let r = try await rig(), away = r.top.appending(path: "gone"); try fm.moveItem(at: r.place, to: away); try r.write(r.chat, CopyRig.said("one")); #expect(await r.engine().run("asked").counts.waiting == 1); try fm.removeItem(at: r.home.appending(path: r.chat))
        for t in ["copies_version", "copies_part", "copies_list", "copies_seen"] { try await r.db.run("DELETE FROM \(t)") }; try await r.config.update { $0.macID = "renamed" }; try fm.moveItem(at: away, to: r.place)
        let s = await r.engine().run("drive"); #expect(quiet(s) && s.counts.items == 1 && s.counts.waiting == 0, "\(s)")
    }

    // MARK: 2. Originals that got shorter, or cannot be seen
    @Test(arguments: [0, 1]) func aShortenedChatKeepsItsLastWholeCopy(lines: Int) async throws {
        let r = try await rig(["history.keep_days": 1]), whole = CopyRig.said("one") + CopyRig.said("two"), u = try r.write(r.chat, whole); #expect(quiet(await r.engine().run("asked"))); let id = try #require(try await r.copies().last?.id)
        r.clock += 25 * 3600; let h = try FileHandle(forWritingTo: u); try h.truncate(atOffset: lines == 0 ? 0 : UInt64(CopyRig.said("one").utf8.count)); try h.close()
        for _ in 0..<3 { let s = await r.engine().run("asked"); #expect(s.leftOut.contains { $0.text.contains("shortened or missing") }, "\(s.leftOut)"); _ = try? await r.engine().deleteExpired(); r.clock += 25 * 3600 }
        #expect(try await said(r, id, "out") == whole)
        // The whole chat is back: the warning goes, and so may the copy, once a newer one has it all.
        try r.write(r.chat, whole + CopyRig.said("three")); let s = await r.engine().run("asked"); #expect(quiet(s) && !s.leftOut.contains { $0.text.contains("shortened") }, "\(s.leftOut)"); #expect(try r.text(try #require(try await r.copies().last)) == whole + CopyRig.said("three")); for _ in 0..<3 { r.clock += 25 * 3600; #expect(quiet(await r.engine().run("asked"))) }; #expect(try await !r.copies().contains { $0.id == id })
    }
    @Test func anArchiveWithoutTheOtherFolderIsStillFound() async throws {
        let r = try await rig(["history.keep_days": 1, "history.data": .array(["chats", "archived"])]), id = UUID().uuidString.lowercased(), p = ".codex-work/archived_sessions/rollout-2026-12-20T10-00-00-\(id).jsonl"; try r.write(p, CopyRig.codex(id, "hello")); let empty = r.home.appending(path: ".codex-work/sessions"); try fm.createDirectory(at: empty, withIntermediateDirectories: true)
        #expect(quiet(await r.engine().run("asked"))); let v = try #require(try await r.copies().last?.id); try fm.removeItem(at: empty)
        for _ in 0..<2 { r.clock += 25 * 3600; let s = await r.engine().run("asked"); #expect(s.counts.items == 1 && s.counts.gone == 0); _ = try? await r.engine().deleteExpired() }; #expect(try await said(r, v, "out") == CopyRig.codex(id, "hello"))
    }
    /// The folder itself cannot be seen, on a drive that is not here for example. That is not the same as a deleted chat.
    @Test func aFolderThatWentAwayIsNotADeletedChat() async throws {
        let r = try await rig(["history.keep_days": 1]); try r.write(r.chat, CopyRig.said("one")); #expect(quiet(await r.engine().run("asked"))); let id = try #require(try await r.copies().last?.id), top = r.home.appending(path: ".claude/projects"), off = r.top.appending(path: "off"); try fm.moveItem(at: top, to: off)
        r.clock += 25 * 3600; for _ in 0..<2 { let s = await r.engine().run("asked"); #expect(s.leftOut.contains { $0.text.contains("shortened or missing") }, "\(s.leftOut)"); _ = try? await r.engine().deleteExpired() }; #expect(try await said(r, id, "out") == CopyRig.said("one"))
        try fm.moveItem(at: off, to: top); #expect(await !r.engine().run("asked").leftOut.contains { $0.text.contains("shortened or missing") })
        // Deleted for certain: it is counted as such, and the last copy stays all the same.
        try fm.removeItem(at: r.home.appending(path: r.chat)); for _ in 0..<3 { r.clock += 25 * 3600; let s = await r.engine().run("asked"); #expect(quiet(s) && s.counts.gone == 1) }; #expect(try await r.copies().map(\.id) == [id])
    }

    // MARK: 3. Changing one's mind while it runs
    enum Change: String, CaseIterable { case stop, off, pause, forEver, folder, limit }
    private func make(_ c: Change, _ r: CopyRig, _ e: CopiesEngine) async throws {
        switch c {
        case .stop: await e.stop(); case .off: try await r.choose(["history.on": false]); case .pause: try await r.db.set("history.paused", "1"); case .forEver: try await r.choose(["history.keep_days": nil])
        case .folder: try await r.choose(["history.place": "nas"]); case .limit: break
        }
    }
    private final class Box: @unchecked Sendable { var e: CopiesEngine?, did = false }
    /// Two versions, the first of them due, and a new chat to copy. Then something changes before the next part.
    private func due(_ c: Change) async throws -> (CopyRig, [String]) {
        let r = try await rig(["history.keep_days": 1, "history.max_gb": c == .limit ? 0.000_01 : nil]); try r.write(r.chat, CopyRig.said("one")); #expect(quiet(await r.engine().run("asked"))); r.clock += 60; try r.append(r.chat, CopyRig.said("two")); #expect(quiet(await r.engine().run("asked")))
        r.clock += 25 * 3600; #expect(quiet(await r.engine().run("asked"))); #expect(await r.engine().status().expiry?.due == 1, "said a day before"); #expect(try await r.copies().count == 2)
        r.clock += 25 * 3600; try r.write(other, (0..<(c == .limit ? 400 : 1)).map { CopyRig.said("new \($0) \(UUID().uuidString)") }.joined()); return (r, try await r.copies().map(\.id))
    }
    private func whole(_ r: CopyRig, _ ids: [String], _ why: Change) async throws {
        try await r.db.set("history.paused", "0"); #expect(try await r.copies().map(\.id).prefix(2) == ids[...], "\(why)"); for l in try CopyFolder(url: r.archive).open(create: false).listNames() { #expect(try CopyFolder(url: r.archive).open(create: false).read(l).removed.isEmpty, "\(why)") }
        for (i, v) in ids.enumerated() { #expect(try await said(r, v, "\(why)\(i)") == (i == 0 ? CopyRig.said("one") : CopyRig.said("one") + CopyRig.said("two")), "\(why)") }
    }
    @Test(arguments: Change.allCases) func aChangeWhileItCopiesDeletesNothing(change: Change) async throws {
        let (r, ids) = try await due(change), box = Box()
        let e = CopiesEngine(context: HelperContext(config: r.config, db: r.db), home: r.home, base: r.base, now: { r.clock }, writer: r.writer, isBusy: { [self] in
            if !box.did { box.did = true; let s = DispatchSemaphore(value: 0); Task.detached { try? await make(change, r, box.e!); s.signal() }; s.wait() }; return false }, removes: true); box.e = e
        _ = await e.run("asked"); #expect(box.did); try await whole(r, ids, change)
    }
    /// The very last moment: the copies are found, and the list that would remove them is not written yet.
    @Test(arguments: [Change.stop, .off, .pause, .forEver, .folder]) func aChangeJustBeforeTheyGoDeletesNothing(change: Change) async throws {
        let (r, ids) = try await due(change), e = r.engine(), box = Box()
        _ = await e.run("asked") { [self] t in if t.hasPrefix("Deleting"), !box.did { box.did = true; let s = DispatchSemaphore(value: 0); Task.detached { try? await make(change, r, e); s.signal() }; s.wait() } }
        #expect(box.did, "it got that far"); try await whole(r, ids, change)
    }
    @Test func deletingByHandChecksEverythingAgain() async throws {
        let (r, ids) = try await due(.stop); #expect(quiet(await r.engine(removes: false).run("asked"))); #expect(try await r.engine().expired().count == 1); #expect(try await r.engine().deleteExpired(2) == 0, "another number than the person was told"); let locked = r.home.appending(path: ".claude/projects/-work-film"); try mode(locked, 0o000); await #expect(throws: Failure.self) { try await r.engine().deleteExpired() }; try mode(locked, 0o755); try await whole(r, ids, .stop)
        #expect(try await r.engine().deleteExpired(1) == 1); #expect(try await r.copies().map(\.id).first == ids[1])
    }

    // MARK: The four limits on deleting
    /// A chat with an older version that is well past any number of days, and as many whole passes as anyone could want.
    private func old(_ more: [String: JSONValue?] = [:]) async throws -> (CopyRig, [String]) {
        let r = try await rig(more); try r.write(r.chat, CopyRig.said("one")); #expect(quiet(await r.engine().run("asked"))); r.clock += 60; try r.append(r.chat, CopyRig.said("two")); #expect(quiet(await r.engine().run("asked"))); return (r, try await r.copies().map(\.id))
    }
    private func passes(_ r: CopyRig, _ n: Int = 4, days: Double = 40) async { for _ in 0..<n { r.clock += days * 86400; _ = await r.engine().run("asked") } }

    enum Chooser: CaseIterable { case nobody, upgrade, agent, agentShortens, agentAfterThePerson }
    /// 1. Only a person's own number of days starts it.
    @Test(arguments: Chooser.allCases) func nothingGoesUntilAPersonChoosesDays(who: Chooser) async throws {
        let (r, ids) = try await old(); switch who {
        case .nobody: break
        case .upgrade: try await r.config.update { $0.backupEnabled = true; $0.libraryRootID = "ssd"; $0.backupHours = 1 }; try await r.db.run("DELETE FROM setup_mark"); try await r.db.run("INSERT OR REPLACE INTO setup_choice VALUES('history.keep_days','30')")
        case .agent: try await r.choose(["history.keep_days": 1], person: false)
        case .agentShortens: try await r.choose(["history.keep_days": 30_000]); try await r.choose(["history.keep_days": 1], person: false)
        case .agentAfterThePerson: try await r.choose(["history.keep_days": 1]); try await r.choose(["history.keep_days": nil], person: false); try await r.choose(["history.keep_days": 1], person: false) }
        r.clock += 60; try r.append(r.chat, CopyRig.said("three")); #expect(quiet(await r.engine().run("asked"))); let o = try CopyFolder(url: r.archive).open(journal: CopyJournal(r.base.appending(path: "history-made.jsonl"))), half = try o.save(Data("half".utf8)).0.name, before = files(r.place); r.clock = Date()
        await passes(r); #expect(try await r.copies().map(\.id).prefix(2) == ids[...], "\(who)"); #expect(before.allSatisfy { files(r.place)[$0.key] == $0.value } && r.parts().contains(half), "\(who)"); #expect(await r.engine().status().removed == nil); await #expect(throws: Failure.self) { try await r.engine().deleteExpired() }
    }
    /// 2. When something does go, it is that version's own pieces and nothing else anywhere: not the original, not another Mac's folder, not a file that merely looks like ours.
    @Test func onlyItsOwnPiecesGo() async throws {
        let (r, ids) = try await old(["history.keep_days": 1]), first = try #require(try await r.copies().first), body = Data("theirs".utf8)
        let theirs = r.place.appending(path: "history/mini"); try fm.copyItem(at: r.archive, to: theirs); try fm.removeItem(at: theirs.appending(path: "owner")); try Data("anotherwriter".utf8).write(to: theirs.appending(path: "owner"))
        for p in ["history/pro/parts/\(UUID().uuidString).raw", "history/pro/parts/\(UUID().uuidString).lzfse", "history/pro/lists/000001790000001-\(digest(Data("x".utf8))).json", "history/pro/notes.txt", "history/old.raw", "\(UUID().uuidString).raw"] { try body.write(to: r.place.appending(path: p)) }
        let before = files(r.place), home = files(r.home); await passes(r); let after = files(r.place), went = Set(before.keys).subtracting(after.keys); #expect(try await r.copies().map(\.id) == [ids[1]])
        #expect(went == Set(first.pieces.map { "history/pro/parts/" + $0.part.name }), "\(went)"); #expect(after.allSatisfy { before[$0.key] == nil || before[$0.key] == $0.value }); #expect(files(r.home) == home)
        // Each one is written down.
        let gone = try await r.db.run("SELECT * FROM copies_gone"); #expect(gone.count == 1 && gone[0]["id"]?.string == ids[0] && gone[0]["who"]?.string == "schedule" && (gone[0]["bytes"]?.int ?? 0) > 0); #expect(await r.engine().status().removed?.count == 1)
    }
    enum Original: CaseIterable { case there, deleted, unreadable, folderGone, newestIsRotten }
    /// 3. The last good copy stays, whatever its age and whatever became of the original.
    @Test(arguments: Original.allCases) func theLastCopyAlwaysStays(now: Original) async throws {
        let (r, ids) = try await old(["history.keep_days": 1]), u = r.home.appending(path: r.chat), folder = u.deletingLastPathComponent(); switch now {
        case .there: break
        case .deleted: try fm.removeItem(at: u)
        case .unreadable: try mode(folder, 0)
        case .folderGone: try fm.removeItem(at: folder)
        case .newestIsRotten:                       // the right size, and the look through all pieces is not due
            r.clock += 25 * 3600; #expect(quiet(await r.engine().run("asked"))); r.clock += 86400 + 60
            for p in try #require(try await r.copies().last).pieces { let f = r.archive.appending(path: "parts/" + p.part.name); try Data(try Data(contentsOf: f).map { $0 ^ 1 }).write(to: f) }; try await r.db.run("UPDATE copies_part SET looked=?", [.real(r.clock.timeIntervalSince1970)]) }
        await passes(r, now == .newestIsRotten ? 1 : 4, days: now == .newestIsRotten ? 0 : 200); if now == .unreadable { try mode(folder, 0o755) }
        let keep = now == .newestIsRotten ? 0 : 1; #expect(try await said(r, ids[keep], "\(now)") == CopyRig.said("one") + (keep == 1 ? CopyRig.said("two") : ""), "\(now)")
    }
    enum Unsettled: CaseIterable { case days, kinds, home, lastPassFailed, slow, folder }
    /// 4. Everything is due and was said a day before. Then something is different from the last whole pass: this pass takes nothing, and the one after it may.
    @Test(arguments: Unsettled.allCases) func nothingGoesOnTheFirstPassAfterAChange(what: Unsettled) async throws {
        let (r, ids) = try await old(["history.keep_days": 1]); r.clock += 25 * 3600; #expect(quiet(await r.engine().run("asked"))); #expect(await r.engine().status().expiry?.due == 1); r.clock += 25 * 3600; let usual = r.answers; switch what {
        case .days: try await r.db.run("UPDATE setup_choice SET value='2' WHERE field='history.keep_days'")
        case .kinds: try await r.choose(["history.data": .array(["chats"])])
        case .home: try await r.config.update { $0.extraClaudeConfigDirs = [r.home.appending(path: ".claude-two").path] }
        case .lastPassFailed: let l = r.home.appending(path: ".codex/sessions"); try fm.createDirectory(at: l, withIntermediateDirectories: true); try mode(l, 0); _ = await r.engine().run("asked"); try mode(l, 0o755)
        case .slow: r.answers = { r, s in s > 2 ? await usual(r, s) : false }
        case .folder: try await r.db.run("UPDATE copies_place SET path=path || '/'"); try await r.config.update { $0.roots[0].path += "/" } }
        await #expect(throws: Failure.self, "\(what)") { try await r.engine().deleteExpired() }; _ = await r.engine().run("asked"); #expect(try await r.copies().map(\.id) == ids, "\(what)"); #expect(try await said(r, ids[0], "back") == CopyRig.said("one"))
        r.answers = usual; for _ in 0..<2 { r.clock += 3 * 86400; _ = await r.engine().run("asked") }; #expect(try await r.copies().map(\.id) == [ids[1]], "\(what)")
    }

    // MARK: 8. Files that are not ours
    @Test func onlyAProvenLeftoverGoes() async throws {
        let r = try await rig(["history.keep_days": 1]); try r.write(r.chat, CopyRig.said("one")); #expect(quiet(await r.engine().run("asked"))); let raw = "00000000-0000-4000-8000-000000000001.raw", mine = ["lists/notes.json", "lists/000001790000001-\(digest(Data("x".utf8))).json", "parts/" + raw, "parts/owner.txt"].map { r.archive.appending(path: $0) }
        for u in mine { try Data("{\"half\":1}".utf8).write(to: u); try age(u, r, days: 2) }; let before = files(r.archive); for _ in 0..<3 { #expect(quiet(await r.engine().run("asked"))); r.clock += 86400 }; #expect(before.allSatisfy { files(r.archive)[$0.key] == $0.value })
    }
    /// A partial list stays without blocking cleanup of an unrelated unfinished piece.
    @Test func anInterruptedWriteGoesAfterADay() async throws {
        let r = try await rig(["history.keep_days": 1]); try r.write(r.chat, CopyRig.said("one")); #expect(quiet(await r.engine().run("asked"))); let o = try CopyFolder(url: r.archive).open(journal: CopyJournal(r.base.appending(path: "history-made.jsonl")))
        let a = try o.save(Data("half a".utf8)).0.name, b = try o.save(Data("half b".utf8)).0.name, l = "000001790000001-\(digest(Data("x".utf8))).json"; try o.lists.create(l, Data("half".utf8)); let ua = r.archive.appending(path: "parts/" + a), ub = r.archive.appending(path: "parts/" + b), ul = r.archive.appending(path: "lists/" + l)
        #expect(quiet(await r.engine().run("asked"))); #expect([ua, ub, ul].allSatisfy { !absent($0) }, "it may still be written")
        try fm.moveItem(at: ub, to: r.top.appending(path: "x")); try Data("theirs".utf8).write(to: ub); r.clock = Date().addingTimeInterval(2 * 86400)
        let status = await r.engine().run("asked")
        #expect(status.leftOut.contains { $0.why == "partial_list" }); #expect(try Data(contentsOf: ul) == Data("half".utf8))
        for _ in 0..<2 { #expect(quiet(await r.engine().run("asked"))) }; #expect(absent(ua)); #expect(try Data(contentsOf: ub) == Data("theirs".utf8)); #expect(try await r.copies().count == 1)
    }
    @Test func anUnreadableListBetweenPublicationAndCommitSurvives() async throws {
        let r = try await rig(); try r.write(r.chat, CopyRig.said("one")); #expect(quiet(await r.engine().run("asked")))
        let o = try CopyFolder(url: r.archive).open(journal: CopyJournal(r.base.appending(path: "history-made.jsonl")))
        let text = CopyRig.said("only here"), (part, stored) = try o.save(Data(text.utf8))
        var c = try #require(try await r.copies().first); c.id = Copy.newID(); c.key += "-other"; c.pieces = [Piece(part: part, stored: stored)]
        c.bytes = Int64(part.bytes); c.hash = Copy.hash(c.pieces)
        let n = try o.write(CopyList(mac: "pro", at: r.clock, copies: [c], removed: [])), u = r.archive.appending(path: "lists/" + n)
        try age(u, r, days: 3); try mode(u, 0); _ = await r.engine().run("asked")
        try #require(!absent(u)); try mode(u, 0o600); _ = await r.engine().run("asked")
        let recovered = try #require(try await r.copies().first { $0.id == c.id })
        #expect(try r.text(recovered) == text)
    }

    @Test func aClockRollbackDoesNotReverseSuccession() async throws {
        let r = try await rig(["history.keep_days": 1]); r.clock += 7200
        let u = try r.write(r.chat, CopyRig.said("one")); #expect(quiet(await r.engine().run("asked")))
        r.clock = r.clock.addingTimeInterval(-3600); try r.append(r.chat, CopyRig.said("two")); #expect(quiet(await r.engine().run("asked")))
        let latest = try #require(try await r.copies().first); try fm.removeItem(at: u)
        // Rebuild from lists, whose names are also in reverse order.
        for t in ["copies_version", "copies_part", "copies_list"] { try await r.db.run("DELETE FROM \(t)") }
        await passes(r); #expect(try await r.copies().map(\.id) == [latest.id])
        #expect(try await said(r, "s1", "back") == CopyRig.said("one") + CopyRig.said("two"))
    }

    @Test func aRestoredCounterCannotMakeAnOfflineAppendOld() async throws {
        let r = try await rig(["history.keep_days": 1]), away = r.top.appending(path: "away")
        try await r.db.set("copies.sequence", "99")
        let u = try r.write(r.chat, CopyRig.said("one")); _ = await r.engine().run("asked")
        try fm.moveItem(at: r.place, to: away)
        for t in ["copies_version", "copies_part", "copies_list", "copies_seen"] { try await r.db.run("DELETE FROM \(t)") }
        try await r.db.set("copies.sequence", "20")
        r.clock += 60; try r.append(r.chat, CopyRig.said("two")); _ = await r.engine().run("asked")
        let saved = try #require(try await r.copies().first); #expect(saved.sequence == 21)
        try fm.removeItem(at: u); try fm.moveItem(at: away, to: r.place)
        await passes(r)
        #expect(try await r.copies().count == 2)
        #expect(try await said(r, saved.id, "back").contains("two"))
        #expect(try await r.engine().expired().count == 0)
    }

    private func shortened() async throws -> (CopyRig, Copy, URL) {
        let r = try await rig(["history.keep_days": 1, "history.away": "wait"])
        try r.write(r.chat, CopyRig.said("one") + CopyRig.said("two")); _ = await r.engine().run("asked")
        let whole = try #require(try await r.copies().first), o = try CopyFolder(url: r.archive).open()
        let name = try #require(try o.listNames().first)
        r.clock += 60; try r.write(r.chat, CopyRig.said("one")); _ = await r.engine().run("asked")
        #expect(try await r.copies().last?.shrank == true)
        return (r, whole, o.folder.lists.appending(path: name))
    }
    @Test func theWholeListCanArriveAfterItsShortenedSuccessor() async throws {
        let (r, whole, u) = try await shortened()
        try fm.removeItem(at: r.home.appending(path: r.chat)); try mode(u, 0)
        for t in ["copies_short", "copies_version", "copies_part", "copies_list", "copies_seen"] { try await r.db.run("DELETE FROM \(t)") }
        _ = await r.engine().run("asked"); #expect(try await r.copies().count == 1)
        try mode(u, 0o600); await passes(r)
        #expect(try await CopyLedger(db: r.db).shorts()[whole.key] == whole.id)
        #expect(try await said(r, whole.id, "back").contains("two"))
    }
    @Test func aFailedReplacementCommitKeepsTheWholeChatProtected() async throws {
        let (r, whole, _) = try await shortened()
        try await r.db.run("CREATE TRIGGER cut BEFORE INSERT ON copies_version BEGIN SELECT RAISE(ABORT,'cut'); END")
        r.clock += 60; try r.append(r.chat, CopyRig.said("two") + CopyRig.said("three"))
        _ = await r.engine().run("asked")
        #expect(try await r.copies().count == 2)
        #expect(try await CopyLedger(db: r.db).shorts()[whole.key] == whole.id)
    }
    @Test func anUnnumberedSuccessorNeedsAVersionID() async throws {
        let (r, ids) = try await old(), e = r.engine()
        try await r.db.run("UPDATE copies_version SET record=json_remove(record,'$.sequence') WHERE id=?", [.text(ids[1])])
        await #expect(throws: Failure.self) { _ = try await e.restore("s1", to: r.top.appending(path: "unsure")) }
        #expect(try await said(r, ids[1], "exact").contains("two"))
        var choice = ClearChoice(); choice.what = [.older]; choice.lastOnes = true
        #expect(try await e.clearPlan(choice).goes.files == 0)
    }
    @Test func statusReusesExpiryUntilVersionsOrGuardsChange() async throws {
        let (r, ids) = try await old(["history.keep_days": 1]), e = r.engine()
        for _ in 0..<3 { #expect(await e.status().expiry?.count == 1) }
        #expect(await e.expiryScans == 1)
        let c = try #require(try await r.copies().first)
        try await CopyLedger(db: r.db).short(c.key, keep: ids[0])
        #expect(await e.status().expiry?.count == 0)
        try await r.db.run("DELETE FROM copies_short"); #expect(await e.status().expiry?.count == 1)
        try await r.db.run("UPDATE copies_version SET damaged=1 WHERE id=?", [.text(ids[1])])
        #expect(await e.status().expiry?.count == 0)
        #expect(await e.expiryScans == 4)
    }

    @Test func ambiguousVersionsCannotExpire() async throws {
        let (r, _) = try await old(["history.keep_days": 1]); r.clock += 3 * 86400
        for expression in ["json_remove(record,'$.sequence')", "json_set(record,'$.sequence',1)"] {
            try await r.db.run("UPDATE copies_version SET record=\(expression)")
            #expect(try await r.engine().expired().count == 0)
            #expect(await r.engine().status().expiry?.count == 0)
        }
    }

    @Test func theDatabaseCanCancelExpiryWhileTheDriveIsBeingChecked() async throws {
        let (r, ids) = try await due(.stop)
        r.answers = { [db = r.db] _, _ in
            do {
                if try await !db.run("SELECT k FROM kv WHERE k LIKE 'copies.expiring.%'").isEmpty {
                    try await db.run("DELETE FROM setup_choice WHERE field='history.keep_days'")
                }
                return true
            } catch { return false }
        }
        #expect(try await r.engine().deleteExpired(1) == 0)
        #expect(try await r.db.run("SELECT 1 FROM setup_choice WHERE field='history.keep_days'").isEmpty)
        try await whole(r, ids, .forEver)
    }

    @Test func aPartialRemovalListCanBeLeftInPlaceAndRetried() async throws {
        let (r, ids) = try await due(.stop), usual = r.answers
        let folder = CopyFolder(url: r.archive), half = Data("{".utf8)
        r.answers = { [db = r.db] _, _ in
            do {
                if let n = try await db.run("SELECT json_extract(v,'$.name') AS name FROM kv WHERE k LIKE 'copies.expiring.%'").first?["name"]?.string {
                    try half.write(to: folder.lists.appending(path: n), options: .withoutOverwriting)
                }
                return true
            } catch { return false }
        }
        await #expect(throws: (any Error).self) { try await r.engine().deleteExpired(1) }
        r.answers = usual
        let o = try folder.open(), partial = try #require(try CopyRun.onDrive(o, "pro").incomplete.first)
        #expect(try await r.copies().map(\.id) == ids)
        #expect(try await r.engine().deleteExpired(1) == 1)
        #expect(try Data(contentsOf: folder.lists.appending(path: partial)) == half)
        #expect(try await r.copies().map(\.id) == [ids[1]])
    }

    @Test func aPublishedExpiryIsAuditedOnceAfterARestart() async throws {
        let (r, ids) = try await due(.stop)
        // Fail the final transaction after the drive accepted the removal.
        try await r.db.run("CREATE TRIGGER cut BEFORE INSERT ON copies_gone BEGIN SELECT RAISE(ABORT,'cut'); END")
        await #expect(throws: (any Error).self) { try await r.engine().deleteExpired(1) }
        let o = try CopyFolder(url: r.archive).open()
        #expect(try CopyRun.onDrive(o, "pro").removed == Set([ids[0]]))
        let pending = try await r.db.run("SELECT json_extract(v,'$.authorised') AS ok FROM kv WHERE k LIKE 'copies.expiring.%'")
        #expect(pending.first?["ok"]?.int == 1)
        #expect(try await r.copies().count == 2)
        try await r.db.run("DROP TRIGGER cut"); try await r.choose(["history.keep_days": nil])
        for _ in 0..<2 { _ = await r.engine().run("asked") }
        let audit = try await r.db.run("SELECT id,who FROM copies_gone")
        #expect(audit.count == 1 && audit.first?["id"]?.string == ids[0] && audit.first?["who"]?.string == "owner")
        #expect(try await r.db.run("SELECT k FROM kv WHERE k LIKE 'copies.expiring.%'").isEmpty)
    }

    @Test func aTornJournalDoesNotStopSavingOrLoseOtherNotes() async throws {
        let r = try await rig(), file = r.base.appending(path: "history-made.jsonl")
        let a = CopyJournal.Made(UUID().uuidString + ".raw", stat()), b = CopyJournal.Made(UUID().uuidString + ".raw", stat())
        var data = try JSONEncoder().encode(a); data.append(Data("\n{\"n\":\n".utf8))
        data.append(try JSONEncoder().encode(b)); data.append(Data("\n{\"i\":".utf8)); try data.write(to: file)
        try r.write(r.chat, CopyRig.said("one"))
        let e = r.engine(), s = await e.run("asked")
        #expect(s.problems.contains { $0.id == "journal" }); #expect(s.counts.versions == 1)
        let journal = await e.journal
        #expect(try journal.has(a)); #expect(try journal.has(b)); #expect(try !journal.has(b, forCleanup: true))
        #expect(try Data(contentsOf: file) == data)
    }

    @Test func keepingForeverRetiresOnlyCommittedNotes() async throws {
        let r = try await rig(), file = r.base.appending(path: "history-made.jsonl")
        try r.write(r.chat, CopyRig.said("one")); #expect(quiet(await r.engine().run("asked")))
        let o = try CopyFolder(url: r.archive).open(journal: CopyJournal(file)), part = try o.save(Data("unfinished".utf8)).0
        r.clock += 60; try r.append(r.chat, CopyRig.said("two")); #expect(quiet(await r.engine().run("asked")))
        let lines = try Data(contentsOf: file).split(separator: 10)
        #expect(lines.count == 1)
        let line = try #require(lines.first); #expect(try JSONDecoder().decode(CopyJournal.Made.self, from: line).n == part.name)
    }

    @Test func anOldJournalHasNoFileSizeCutOffAndReadFailuresAreReported() async throws {
        let r = try await rig(), file = r.base.appending(path: "history-made.jsonl")
        let journal = CopyJournal(file), note = CopyJournal.Made(UUID().uuidString + ".raw", stat())
        var old = note; old.writing = nil
        var line = try JSONEncoder().encode(old); line.append(Data(repeating: 32, count: 16 * 1024)); line.append(10)
        try line.write(to: file); let h = try FileHandle(forWritingTo: file); try h.seekToEnd()
        for _ in 0..<4096 { try h.write(contentsOf: line) }; try h.close()
        try mode(file, 0); #expect(throws: ArchiveError.self) { try journal.has(note) }
        try mode(file, 0o600); #expect(try journal.has(note))
        try journal.compact(); #expect(try Data(contentsOf: file).count < 1024)
        #expect(try CopyJournal(file).has(note))
    }

    /// Removed is for good, whatever the lists are called and in whatever order they are read. Before 2039 the old names did not sort by time.
    @Test func aRemovedCopyNeverComesBack() async throws {
        let r = try await rig(["history.keep_days": 1]); r.clock = Date(timeIntervalSince1970: 1_798_156_800); try await r.choose(["history.keep_days": 1]); try r.write(r.chat, CopyRig.said("one") + CopyRig.said(String(repeating: "word ", count: 220_000))); #expect(quiet(await r.engine().run("asked"))); let id = try #require(try await r.copies().last?.id)
        r.clock += 86400; try r.append(r.chat, CopyRig.said("two")); #expect(quiet(await r.engine().run("asked"))); for _ in 0..<2 { r.clock += 86400 + 60; #expect(quiet(await r.engine().run("asked"))) }; let left = try await r.copies(); #expect(left.count == 1 && left[0].id != id)
        for u in try fm.contentsOfDirectory(at: r.archive.appending(path: "lists"), includingPropertiesForKeys: nil) { let n = u.lastPathComponent, i = n.lastIndex(of: "-")!; try fm.moveItem(at: u, to: u.deletingLastPathComponent().appending(path: String(format: "%015d", Int32(truncatingIfNeeded: Int(n[..<i])!)) + n[i...])) }
        for t in ["", "copies_version", "copies_part", "copies_list"] { if !t.isEmpty { try await r.db.run("DELETE FROM \(t)") }; await #expect(throws: Failure.self) { try await r.engine().restore(id, to: r.top.appending(path: "no")) } }
        let s = await r.engine().run("asked"); #expect(s.counts.versions == 1); #expect(try await said(r, left[0].id, "yes").contains("two"))
    }
    /// While a waiting copy is delivered, something else has the name of its piece, or its piece cannot be read just now.
    @Test(arguments: [true, false]) func aPieceInTheWayStaysAsItIs(foreign: Bool) async throws {
        let r = try await rig(), away = r.top.appending(path: "gone"); try r.write(r.chat, CopyRig.said("one")); #expect(quiet(await r.engine().run("asked"))); try fm.moveItem(at: r.place, to: away); try r.write(other, CopyRig.said("only here")); _ = await r.engine().run("asked"); try fm.removeItem(at: r.home.appending(path: other)); try fm.moveItem(at: away, to: r.place)
        let name = try #require(r.parts(waiting(r)).first), u = r.archive.appending(path: "parts/" + name), d = foreign ? Data("somebody else’s".utf8) : try Data(contentsOf: waiting(r).appending(path: "parts/" + name)); try d.write(to: u); if !foreign { try mode(u, 0o000) }
        let s = await r.engine().run("drive"); #expect(!s.problems.isEmpty && s.counts.waiting == 1, "\(s)"); try mode(u, 0o600); #expect(try Data(contentsOf: u) == d); if !foreign { #expect(quiet(await r.engine().run("drive"))) } else { try fm.removeItem(at: u) }
        let t = await r.engine().run("drive"); #expect(quiet(t) && t.counts.waiting == 0 && t.counts.items == 2, "\(t)")
    }

    // MARK: 7. Another drive with the same name
    private func untouched(_ d: Disk) -> Bool { absent(URL(fileURLWithPath: d.mount).appending(path: "history")) }
    /// Chosen before the drive had a name on the list, then swapped for another one at the very same path.
    @Test(arguments: [true, false]) func aSwappedDriveGetsNothing(staged: Bool) async throws {
        let r = try await rig(), a = try Disk(megabytes: 24), b = try Disk(megabytes: 24, like: a); defer { a.eject(); b.eject() }
        r.place = URL(fileURLWithPath: a.mount); let root = StorageRoot(id: "ssd", title: "SSD", kind: .local, driveID: nil, path: a.mount); try await r.config.update { $0.roots = [root] }
        try r.write(r.chat, CopyRig.said("one")); let none = await r.engine().run("asked"); #expect(none.waitingFor?.what == "drive_unknown" && untouched(a), "nobody chose it yet: \(none)")
        try await r.engine().check(root); if staged { try a.detach(); #expect(await r.engine().run("asked").counts.waiting == 1) } else { #expect(quiet(await r.engine().run("asked"))); try a.detach() }
        try b.attach(); try r.append(r.chat, CopyRig.said("two")); let s = await r.engine().run("drive"); #expect(s.place?.connected == false && s.counts.waiting == 1, "\(s)"); #expect(untouched(b))
        // The helper's own list is lost as well: what waits still knows its drive.
        for t in ["copies_version", "copies_part", "copies_list", "copies_seen", "copies_place"] { try await r.db.run("DELETE FROM \(t)") }; _ = await r.engine().run("drive"); #expect(untouched(b)); try b.detach()
        try a.attach(); let t = await r.engine().run("drive"); #expect(quiet(t) && t.counts.waiting == 0, "\(t)"); let last = try #require(try await r.copies().last?.id); #expect(try await said(r, last, "out").contains("two"))
    }
    /// Another drive with the same name, and the folder is chosen again. It says that both are needed, writes nothing there, and goes on there once somebody says to use it now.
    @Test func aSwappedDriveIsUsedOnlyWhenSomebodySaysSo() async throws {
        let r = try await rig(), a = try Disk(megabytes: 24), b = try Disk(megabytes: 24, like: a); defer { a.eject(); b.eject() }; try await a.use(r); try await r.choose(["history.level": "core"]); let e = r.engine()
        try r.write(r.chat, CopyRig.said("one")); #expect(quiet(await e.run("asked"))); try a.detach(); try b.attach(); let id = try URL(fileURLWithPath: b.mount).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString, two = StorageRoot(id: "ssd-2", title: "SSD", kind: .external, driveID: id, path: b.mount)
        try await r.config.update { $0.roots.append(two) }; try await e.check(two); try await r.choose(["history.place": "ssd-2"]); try r.append(r.chat, CopyRig.said("two")); r.clock += 60
        let s = await e.run("asked"); #expect(s.move?.to == "ssd-2" && s.move?.message == "Folder unchanged. Reconnect both drives to continue.", "\(String(describing: s.move))"); #expect(untouched(b) && s.counts.waiting == 1)
        _ = try await e.leave(); r.clock += 60; let t = await e.run("asked"); #expect(quiet(t) && t.move == nil && t.place?.id == "ssd-2" && t.place?.connected == true, "\(t)"); #expect(try Data(contentsOf: URL(fileURLWithPath: b.mount + "/core/pro/claude/projects/-work-film/s1.jsonl")) == Data(contentsOf: r.home.appending(path: r.chat)))
    }
    /// The place was taken off the list while copies waited, and its short name went to an unrelated drive.
    @Test func aReusedNameDoesNotInheritWhatWaits() async throws {
        let r = try await rig(), a = try Disk(megabytes: 24), b = try Disk(megabytes: 24); defer { a.eject(); b.eject() }; try await a.use(r); let first = try #require(await r.config.value.roots.first)
        let nas = r.top.appending(path: "nas"); try fm.createDirectory(at: nas, withIntermediateDirectories: true); let e = r.engine(); try r.write(r.chat, CopyRig.said("for a")); try await e.check(first); try a.detach(); #expect(await e.run("asked").counts.waiting == 1); #expect(await e.waits(for: "ssd"))
        try await r.config.update { $0.roots.append(StorageRoot(id: "nas", title: "NAS", kind: .local, driveID: nil, path: nas.path)) }; try await r.choose(["history.place": "nas"]); _ = try await e.leave(); _ = await e.run("asked"); #expect(await e.waits(for: "ssd"), "it may not be taken off the list")
        // Taken off all the same, by an older helper.
        try await b.use(r); let second = try #require(await r.config.value.roots.first); try await r.config.update { $0.roots.append(StorageRoot(id: "nas", title: "NAS", kind: .local, driveID: nil, path: nas.path)) }; try await e.check(second)
        for _ in 0..<2 { let s = await r.engine().run("asked"); #expect(untouched(b)); #expect(s.leftOut.contains { $0.why == "no_drive" }, "\(s.leftOut)") }; #expect(await !e.waits(for: "ssd"))
        try a.attach(); let back = StorageRoot(id: "film", title: "Film", kind: .external, driveID: first.driveID, path: a.mount); try await r.config.update { $0.roots.append(back) }; try await e.check(back)
        let t = await r.engine().run("drive"); #expect(!t.leftOut.contains { $0.why == "no_drive" }, "\(t)"); #expect(untouched(b)); let c = try #require(try await r.copies("film").last); r.place = URL(fileURLWithPath: a.mount); #expect(try r.text(c).contains("for a"))
    }
}
