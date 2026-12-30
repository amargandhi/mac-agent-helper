import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// The findings of the project’s own notes from 10 on. Made-up chats in temporary folders.
@Suite(.serialized) struct CopiesHighTests {
    private let fm = FileManager.default
    private static let a = "0199aaaa-0000-7000-8000-000000000001", b = "0199aaaa-0000-7000-8000-000000000002"
    private func rig(_ more: [String: JSONValue?] = [:]) async throws -> CopyRig { let r = try await CopyRig(); try await r.on(more); return r }
    private func rollout(_ id: String, home: String = ".codex", day: Int = 20, archived: Bool = false) -> String { "\(home)/\(archived ? "archived_sessions" : "sessions/2026/12/\(day)")/rollout-2026-12-\(day)T10-00-00-\(id).jsonl" }
    private func texts(_ r: CopyRig) async throws -> [String] { try await r.copies().map { try r.text($0) } }

    // MARK: 10. Only what was asked for
    @Test(arguments: ["stage", "wait"]) func inManualModeADriveThatComesBackGetsOnlyWhatWasAskedFor(away: String) async throws {
        let r = try await rig(["history.every_h": 0, "history.away": .string(away)]), off = r.top.appending(path: "off"); try r.write(r.chat, CopyRig.said("asked for")); try fm.moveItem(at: r.place, to: off); _ = await r.engine().run("asked")
        r.clock += 60; try r.write(".claude/projects/-work-film/later.jsonl", CopyRig.said("nobody asked")); try fm.moveItem(at: off, to: r.place)
        for why in ["drive", "retry", "schedule"] { r.clock += 3600; let s = await r.engine().run(why); #expect(quiet(s), "\(why) \(s)"); #expect(try await r.copies().map(\.chat) == ["s1"], "\(away) \(why)") }
        #expect(quiet(await r.engine().run("asked"))); #expect(Set(try await r.copies().map(\.chat)) == ["s1", "later"])
    }
    /// With a time of its own there is nothing to ask for.
    @Test func withATimeSetEveryRunLooksAtEverything() async throws {
        let r = try await rig(["history.every_h": 0, "history.after_chat": true]); try r.write(r.chat, CopyRig.said("one")); #expect(quiet(await r.engine().run("chat"))); try r.write(".claude/projects/-work-film/later.jsonl", CopyRig.said("two")); #expect(quiet(await r.engine().run("drive"))); #expect(try await r.copies().count == 2)
    }
    @Test func aStopBetweenTheAcceptanceAndTheStartCounts() async throws {
        let r = try await rig(), e = r.engine(); try r.write(r.chat, CopyRig.said("one")); let j = try await e.accept("asked"); await e.stop(); let s = await e.run("asked")
        #expect(s.job?.id == j.id && s.job?.state == "stopped"); #expect(try await r.copies().isEmpty && r.parts().isEmpty); #expect(quiet(await e.run("asked"))); #expect(try await r.copies().count == 1)
    }

    // MARK: 12. The same length and the same time
    @Test func anEditThatKeepsLengthAndTimeIsCopied() async throws {
        let r = try await rig(), u = try r.write(r.chat, CopyRig.said("reed")); #expect(quiet(await r.engine().run("asked"))); let t = try #require(try fm.attributesOfItem(atPath: u.path)[.modificationDate] as? Date)
        r.clock += 60; let h = try FileHandle(forWritingTo: u); try h.write(contentsOf: Data(CopyRig.said("lake").utf8)); try h.close(); try fm.setAttributes([.modificationDate: t], ofItemAtPath: u.path)
        for _ in 0..<2 { #expect(quiet(await r.engine().run("asked"))) }; #expect(try await texts(r) == [CopyRig.said("reed"), CopyRig.said("lake")])
        // Touched, and still the same: no new version.
        r.clock += 60; try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: u.path); #expect(quiet(await r.engine().run("asked"))); #expect(try await r.copies().count == 2)
    }

    // MARK: 13. Two homes, and a chat that was turned back
    @Test(arguments: [true, false]) func twoCodexHomesStayApart(theOtherIsNewer: Bool) async throws {
        let r = try await rig(["history.data": .array(["chats", "archived"])]), one = CopyRig.codex(Self.a, "The long one") + CopyRig.codex(Self.a, "with more"), two = CopyRig.codex(Self.a, "The short one"), work = rollout(Self.a, home: ".codex-work"), u = try r.write(rollout(Self.a), one), v = try r.write(work, two)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(theOtherIsNewer ? -500 : 500)], ofItemAtPath: u.path); #expect(quiet(await r.engine().run("asked"))); #expect(Set(try await texts(r)) == [one, two]); _ = v
        // Put away in its own home: the same chat, nothing new.
        let old = r.home.appending(path: rollout(Self.a, home: ".codex-work", archived: true)); try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true); try fm.moveItem(at: r.home.appending(path: work), to: old)
        r.clock += 60; let s = await r.engine().run("asked"); #expect(quiet(s) && s.counts.versions == 2 && s.counts.gone == 0, "\(s.counts)")
        // Turned back: another file of the same chat.
        r.clock += 60; let back = CopyRig.codex(Self.a, "Turned back"); try r.write(rollout(Self.a + "_" + Self.b, day: 21), back); #expect(quiet(await r.engine().run("asked"))); let all = try await r.copies(); #expect(all.count == 3 && all.allSatisfy { $0.chat == Self.a }, "\(all.map(\.chat))")
        for (i, c) in all.enumerated() { let o = try await r.engine().restore(c.id, to: r.top.appending(path: "out\(i)")); #expect(try fm.contentsOfDirectory(atPath: o.path).filter { $0.hasSuffix(".jsonl") }.map { try String(contentsOf: o.appending(path: $0), encoding: .utf8) } == [try r.text(c)]) }
        // Three files with this ID: which one is for the person to say.
        do { _ = try await r.engine().restore(Self.a, to: r.top.appending(path: "which")); Issue.record("it chose one by itself") } catch let f as Failure { #expect(f.code == .ambiguous, "\(f)") }
        r.clock += 60; #expect(quiet(await r.engine().run("asked"))); #expect(try await r.copies().count == 3)
    }
    /// One chat in both folders of one home. The same bytes are one chat, other bytes are not dropped without a word.
    @Test(arguments: [true, false]) func oneChatInBothFolders(same: Bool) async throws {
        let r = try await rig(["history.data": .array(["chats", "archived"])]), one = CopyRig.codex(Self.a, "One"), two = same ? one : CopyRig.codex(Self.a, "Two"); try r.write(rollout(Self.a), one); try r.write(rollout(Self.a, archived: true), two)
        for _ in 0..<2 { r.clock += 60; let s = await r.engine().run("asked"); #expect(quiet(s) && s.counts.gone == 0) }; #expect(Set(try await texts(r)) == [one, two]); #expect(try await r.copies().count == (same ? 1 : 2))
    }

    // MARK: 14. A sub-agent's chat that was not chosen
    enum Hidden: CaseIterable { case blankFirst, inPlaceOfAnother, archived }
    @Test(arguments: Hidden.allCases, [true, false]) func aChildThatWasNotChosenIsNeverWritten(how: Hidden, here: Bool) async throws {
        let r = try await rig(["history.data_codex": .array([how == .archived ? "archived" : "chats"]), "history.away": "stage"]), none = await r.engine().run("asked"), child = CopyRig.codex(Self.b, "CHILDWORDS", child: true), path = rollout(Self.b, archived: how == .archived)
        #expect(quiet(none)); if how == .inPlaceOfAnother { try r.write(path, CopyRig.codex(Self.b, "main words")); #expect(quiet(await r.engine().run("asked"))) }; let before = try await r.copies().count
        if !here { try fm.moveItem(at: r.place, to: r.top.appending(path: "off")) }; r.clock += 60; try r.write(path, how == .blankFirst ? "\n \n" + child : child); _ = await r.engine().run("asked")
        #expect(try await r.copies().count == before); let waiting = r.base.appending(path: "history-waiting/\(Text.shortHash("ssd"))/copies"); if !here { try fm.moveItem(at: r.top.appending(path: "off"), to: r.place) }
        #expect(r.parts(waiting).isEmpty && r.parts().count == before); #expect(((try? fm.contentsOfDirectory(atPath: waiting.appending(path: "lists").path)) ?? []).isEmpty); #expect(try await !r.everything().contains("CHILDWORDS"))
        try await r.choose(["history.data_codex": .array(["chats", "subagents", "archived"])]); #expect(quiet(await r.engine().run("asked"))); #expect(quiet(await r.engine().run("asked"))); let c = try await r.copies(); #expect(c.count == before + 1); #expect(try r.text(try #require(c.last)).contains("CHILDWORDS"))
    }

    // MARK: 16. A chat by its ID
    @Test func aFileIsNeverGivenForAChat() async throws {
        let r = try await rig(["history.data": .array(["chats", "file-history"])]); try r.write(r.chat, CopyRig.said("one")); #expect(quiet(await r.engine().run("asked"))); r.clock += 60; try r.write(".claude/file-history/s1/code@v1", "let a = 1\n"); #expect(quiet(await r.engine().run("asked"))); let f = try #require(try await r.copies().last); #expect(f.kind == .fileHistory && f.chat == "s1")
        for wiped in [false, true] {
            if wiped { for t in ["copies_version", "copies_part", "copies_list", "copies_seen"] { try await r.db.run("DELETE FROM \(t)") } }
            let o = try await r.engine().restore("s1", to: r.top.appending(path: "out\(wiped)")); #expect(Set(try fm.contentsOfDirectory(atPath: o.path)) == ["s1.jsonl", "Chat.md"]); let p = try await r.engine().restore(f.id, to: r.top.appending(path: "file\(wiped)")); #expect(try fm.contentsOfDirectory(atPath: p.path) == ["code@v1"])
        }
    }
    @Test func aNewestCopyThatStillWaitsIsNamed() async throws {
        let r = try await rig(["history.away": "stage"]); try r.write(r.chat, CopyRig.said("one")); #expect(quiet(await r.engine().run("asked"))); try fm.moveItem(at: r.place, to: r.top.appending(path: "off")); r.clock += 60; try r.append(r.chat, CopyRig.said("two")); _ = await r.engine().run("asked"); let v = try #require(try await r.copies().last?.id)
        do { _ = try await r.engine().restore("s1", to: r.top.appending(path: "out")); Issue.record("given without a word") } catch let f as Failure { #expect("\(f.message) \(f.fix ?? "")".contains(v), "\(f)") }
        #expect(try String(contentsOf: try await r.engine().restore(v, to: r.top.appending(path: "out")).appending(path: "s1.jsonl"), encoding: .utf8).contains("two"))
    }
    /// What was read for searching goes with the last copy of it, not before.
    @Test func searchedWordsStayWithTheirCopy() async throws {
        let r = try await rig(); try r.write(r.chat, CopyRig.said("one")); try r.write(".claude/projects/-work-film/s2.jsonl", CopyRig.said("two")); #expect(quiet(await r.engine().run("asked"))); let c = try await r.copies(); #expect(c.count == 2)
        for x in c { try await r.db.run("INSERT INTO copies_text(key,at) VALUES(?,1)", [.text(x.id)]); try await r.db.run("INSERT INTO copies_fts(rowid,body) VALUES(last_insert_rowid(),?)", [.text("birch")]); try await r.db.run("INSERT INTO copies_indexed VALUES(?,?)", [.text(x.mac + "/" + x.key), .text(x.id)]) }
        _ = try await CopyLedger(db: r.db).remove([c[0].id], place: "ssd", mac: "pro"); #expect(try await r.db.run("SELECT key FROM copies_text").map { $0["key"]?.string } == [c[1].id]); #expect(try await r.db.run("SELECT version FROM copies_indexed").map { $0["version"]?.string } == [c[1].id])
    }

    // MARK: 17. Where a copy may be put, whoever saved it
    @Test func aWorkingFolderIsRefusedBeforeAnythingIsLookedUp() async throws {
        let r = try await rig(); try r.write(r.chat, CopyRig.said("one")); #expect(quiet(await r.engine().run("asked")))
        for id in ["s1", "t3/nothing"] { for to in [r.home.appending(path: ".claude/projects/Imported"), r.place.appending(path: "history/pro/Imported"), r.top.appending(path: "home")] {
            do { _ = try await r.engine().restore(id, to: to); Issue.record("\(id) \(to.path)") } catch let f as Failure { #expect(f.code == .notMet, "\(id): \(f)") } } }
        #expect(absent(r.home.appending(path: ".claude/projects/Imported")))
    }
}
