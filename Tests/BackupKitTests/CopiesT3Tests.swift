import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// T3 Code's database, laid out as T3 Code lays it out.
final class T3 {
    let db: Database, url: URL
    init(_ r: CopyRig, _ file: String = "statev2.sqlite") async throws {
        url = r.home.appending(path: ".t3/userdata/" + file); try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true); db = try Database(path: url.path); let isNew = file == "statev2.sqlite", f = isNew ? "orchestration_v2_projection_" : "projection_"
        try await db.run("CREATE TABLE \(f)threads(thread_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, title TEXT NOT NULL, \(isNew ? "default_provider TEXT NOT NULL, payload_json TEXT NOT NULL" : "model TEXT NOT NULL"), created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT)")
        try await db.run(isNew ? "CREATE TABLE \(f)messages(message_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, run_id TEXT, node_id TEXT, role TEXT NOT NULL, streaming INTEGER NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL, payload_json TEXT NOT NULL, search_text TEXT)"
            : "CREATE TABLE \(f)thread_messages(message_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, turn_id TEXT, role TEXT NOT NULL, text TEXT NOT NULL, is_streaming INTEGER NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL)")
    }
    func thread(_ id: String, _ title: String = "Paint", _ who: String = "claudeAgent") async throws { try await db.run("INSERT INTO orchestration_v2_projection_threads VALUES(?,'p',?,?,'{}','2026-12-20T10:00:00.000Z','2026-12-20T10:00:00.000Z',NULL)", [.text(id), .text(title), .text(who)]) }
    func say(_ id: String, _ t: String, _ body: String, in thread: String = "a", role: String = "user", at: Int = 0, streaming: Bool = false, search: String? = nil) async throws {
        let raw = body.hasPrefix("RAW:") ? String(body.dropFirst(4)) : String(decoding: try JSONSerialization.data(withJSONObject: ["text": body, "unrelated": "marker-" + t]), as: UTF8.self)
        try await db.run("INSERT OR REPLACE INTO orchestration_v2_projection_messages VALUES(?,?,NULL,NULL,?,?,?,'2026-12-20T10:00:00.000Z',?,?)", [.text(id), .text(thread), .text(role), .int(streaming ? 1 : 0), .text("2026-12-20T10:00:\(String(format: "%02d", at)).000Z"), .text(raw), search.map { .text($0) } ?? .null])
    }
}
/// T3 Code's own chats. Every word in them is made up.
@Suite struct CopiesT3Tests {
    private func on(_ r: CopyRig) async throws { try await r.on(["history.data": .array(["t3"])]) }
    private func restored(_ r: CopyRig, _ e: CopiesEngine, _ id: String) async throws -> (chat: String, files: [String]) {
        let to = r.top.appending(path: "back-" + UUID().uuidString); let u = try await e.restore(id, to: to); return (try String(contentsOf: u.appending(path: "Chat.md"), encoding: .utf8), try FileManager.default.contentsOfDirectory(atPath: u.path).sorted())
    }

    /// The words themselves are what is copied, found and given back: never another field, and never anything else that is in there.
    @Test func theWordsAreCopiedAndComeBack() async throws {
        let r = try await CopyRig(); try await on(r); let t = try await T3(r); try await t.thread("a"); try await t.say("m1", "x", "Paint the barn blue"); try await t.say("m2", "x", "Blue it is", role: "assistant", at: 1, search: "something else")
        let e = r.engine(); #expect(quiet(await e.run("asked"))); let c = try #require(try await r.copies().first); #expect(try await r.copies().count == 1 && c.kind == .t3 && c.provider == .claude && c.chat == "a" && c.title == "Paint" && c.checked != nil && c.left.isEmpty)
        let s = try r.text(c); #expect(s.contains("Paint the barn blue") && s.contains("Blue it is") && !s.contains("marker") && !s.contains("something else"))
        let b = try await restored(r, e, "a"); #expect(b.files == ["Chat.md", "a.jsonl"]); #expect(b.chat.contains("## You\n\nPaint the barn blue") && b.chat.contains("Blue it is"))
        #expect(quiet(await e.run("asked"))); #expect(try await r.copies().count == 1, "nothing changed, so nothing is added")
        #expect(try FileManager.default.contentsOfDirectory(atPath: r.home.appending(path: ".t3/userdata").path).allSatisfy { $0.hasPrefix("statev2.sqlite") } && r.parts().count == 1)
    }
    /// It is a choice of its own, for each provider.
    @Test func onlyWhereItIsChosen() async throws {
        let r = try await CopyRig(); try await r.on(["history.data": .array(["chats"])]); let t = try await T3(r); try await t.thread("a"); try await t.say("m1", "x", "Paint the barn blue"); #expect(quiet(await r.engine().run("asked"))); #expect(try await r.copies().isEmpty)
        try await r.choose(["history.data_claude": .array(["t3"]), "history.data_codex": .array(["chats"])]); try await t.thread("b", "Other", "codex"); try await t.say("m2", "x", "Not this one", in: "b"); #expect(quiet(await r.engine().run("asked"))); #expect(try await r.copies().map(\.chat) == ["a"], "only from the provider it was chosen for")
    }
    @Test func secretsNeverReachACopy() async throws {
        let r = try await CopyRig(); try await on(r); let t = try await T3(r); try await t.thread("a", "My key " + CopyRig.secrets[0]); for (i, s) in CopyRig.secrets.enumerated() { try await t.say("m\(i)", "x", "the password: \(s) and that is all", at: i) }
        #expect(quiet(await r.engine().run("asked"))); let all = try await r.everything(); #expect(all.contains("and that is all")); for s in CopyRig.secrets { #expect(!all.contains(s)) }
    }
    /// T3 Code fills a message in after it adds it, and can change one without a new date.
    @Test func aMessageThatChangedWithTheSameDateIsCopiedAgain() async throws {
        let r = try await CopyRig(); try await on(r); let t = try await T3(r), e = r.engine(); try await t.thread("a"); try await t.say("m1", "x", "The ans", role: "assistant", streaming: true); #expect(quiet(await e.run("asked")))
        r.clock += 60; try await t.say("m1", "x", "The answer is hello", role: "assistant"); #expect(quiet(await e.run("asked"))); var all = try await r.copies(); #expect(all.count == 2 && !all[1].shrank); #expect(try r.text(all[1]).contains("The answer is hello"))
        r.clock += 60; try await t.say("m1", "x", "The answer is jelly", role: "assistant"); let s = await e.run("asked"); all = try await r.copies(); #expect(all.count == 3 && all[2].shrank, "the same length, the same date, other words"); #expect(try r.text(all[2]).contains("jelly") && r.text(all[1]).contains("hello")); #expect(s.leftOut.contains { $0.why == "short" }, "the copy before has words the chat has lost")
    }
    /// A message that is gone makes the copy before it the whole one. When it is all there again, the newest is.
    @Test func aMessageThatVanished() async throws {
        let r = try await CopyRig(); try await on(r); let t = try await T3(r), e = r.engine(); try await t.thread("a"); try await t.say("m1", "x", "first"); try await t.say("m2", "x", "second", at: 1); _ = await e.run("asked"); let one = try #require(try await r.copies().first)
        r.clock += 60; try await t.db.run("DELETE FROM orchestration_v2_projection_messages WHERE message_id='m1'"); _ = await e.run("asked"); #expect(try await CopyLedger(db: r.db).shorts() == ["t3/t3/a.jsonl": one.id])
        r.clock += 60; try await t.say("m1", "x", "first"); _ = await e.run("asked"); #expect(try await CopyLedger(db: r.db).shorts().isEmpty)
    }
    /// With the drive away only the length is known, and a longer chat can still have lost a message. `before`: it had lost it already, so the whole one was kept for that.
    @Test(arguments: [false, true]) func aMessageThatVanishedWhileTheDriveWasAway(before: Bool) async throws {
        let r = try await CopyRig(), off = r.top.appending(path: "off"), fm = FileManager.default; try await on(r); let t = try await T3(r), e = r.engine(), l = CopyLedger(db: r.db), k = "t3/t3/a.jsonl"; try await t.thread("a"); try await t.say("m1", "x", "first"); try await t.say("m2", "x", "second", at: 1); #expect(quiet(await e.run("asked"))); let one = try #require(try await r.copies().first)
        func lose() async throws { r.clock += 60; try await t.db.run("DELETE FROM orchestration_v2_projection_messages WHERE message_id='m1'") }
        if before { try await lose(); _ = await e.run("asked"); #expect(try await l.shorts() == [k: one.id]) }
        try fm.moveItem(at: r.place, to: off); if !before { try await lose() }; r.clock += 60; try await t.say("m3", "x", "A much longer answer than both of them", role: "assistant", at: 2); #expect(await e.run("asked").counts.waiting == 1); #expect(try await l.shorts() == [k: one.id], "longer, but not known to be whole")
        try fm.moveItem(at: off, to: r.place); r.clock += 60; #expect(quiet(await e.run("drive"))); #expect(try await l.shorts() == [k: one.id])
        r.clock += 60; try await t.say("m4", "x", "more", at: 3); _ = await e.run("asked"); #expect(try await l.shorts() == [k: one.id], "read on the drive: it is still gone")
        r.clock += 60; try await t.say("m1", "x", "first"); _ = await e.run("asked"); #expect(try await l.shorts().isEmpty, "read on the drive: all of it is there")
    }
    /// A chat that only grew is not called shorter, and is seen to be whole once the drive can be read.
    @Test func aChatThatOnlyGrewWhileTheDriveWasAway() async throws {
        let r = try await CopyRig(), off = r.top.appending(path: "off"), fm = FileManager.default; try await on(r); let t = try await T3(r), e = r.engine(); try await t.thread("a"); try await t.say("m1", "x", "first"); #expect(quiet(await e.run("asked")))
        try fm.moveItem(at: r.place, to: off); r.clock += 60; try await t.say("m2", "x", "second", at: 1); _ = await e.run("asked"); #expect(try await r.copies().last?.shrank == false)
        try fm.moveItem(at: off, to: r.place); r.clock += 60; try await t.say("m3", "x", "third", at: 2); #expect(quiet(await e.run("drive"))); #expect(try await CopyLedger(db: r.db).shorts().isEmpty)
    }
    /// A copy without the words is never passed off as one.
    @Test(arguments: ["RAW:{not json", #"RAW:{"unrelated":"marker"}"#, #"RAW:{"text":true}"#, #"RAW:{"text":null}"#]) func aMessageWithoutText(_ bad: String) async throws {
        let r = try await CopyRig(); try await on(r); let t = try await T3(r), e = r.engine(); try await t.thread("a"); try await t.say("m1", "x", bad, search: "words from search"); var s = await e.run("asked"); #expect(try await r.copies().isEmpty); #expect(s.leftOut.contains { $0.why == "t3_text" && $0.count == 1 })
        try await t.say("m2", "x", "But this can be read", at: 1); s = await e.run("asked"); let c = try #require(try await r.copies().first); #expect(c.left["lines"] == 1 && s.leftOut.contains { $0.why == "t3_text" }); #expect(try r.text(c).contains("But this can be read") && !r.text(c).contains("words from search"))
        #expect(await e.run("asked").leftOut.contains { $0.why == "t3_text" }, "and it is still said when nothing changed")
        try await t.say("m1", "x", "Now it is there"); s = await e.run("asked"); #expect(!s.leftOut.contains { $0.why == "t3_text" }); #expect(try await r.copies().last?.left.isEmpty == true)
    }
    /// 600 messages: all of them come back, and with any piece spoiled or gone the restore fails instead of giving the rest.
    @Test(arguments: [false, true]) func aMissingMiddleNeverPasses(_ gone: Bool) async throws {
        let r = try await CopyRig(); try await on(r); let t = try await T3(r), e = r.engine(); try await t.thread("a"); let long = (0..<3000).map { _ in String(UInt64.random(in: 0...(.max)), radix: 36) }.joined(separator: " ")
        for i in 0..<600 { try await t.say(String(format: "m%03d", i), "x", "number \(i) of them. \(long)", at: i % 60) }; #expect(quiet(await e.run("asked"))); let c = try #require(try await r.copies().first); #expect(c.pieces.count > 2)
        #expect(try T3Store(t.url).said(in: "a").map { "\($0.at ?? "") \($0.id)" } == (0..<600).map { (String(format: "%02d", $0 % 60), String(format: "m%03d", $0)) }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map { "2026-12-20T10:00:\($0.0).000Z \($0.1)" }, "in the order they were said")
        let whole = try await restored(r, e, "a").chat; // One pass over the lines: looking through 23 MB 600 times took minutes.
        let heads = Set(whole.utf8.split(separator: UInt8(ascii: "\n")).map { String(decoding: $0.prefix { $0 != UInt8(ascii: ".") }.prefix(24), as: UTF8.self) }); for i in 0..<600 { #expect(heads.contains("number \(i) of them")) }
        let u = r.archive.appending(path: "parts/" + c.pieces[1].part.name); if gone { try FileManager.default.removeItem(at: u) } else { var d = try Data(contentsOf: u); d[d.count / 2] ^= 1; try d.write(to: u) }
        // Neither the helper's own list nor a new one hides it.
        for x in [e, r.engine()] { let to = r.top.appending(path: UUID().uuidString); await #expect(throws: (any Error).self) { try await x.restore("a", to: to) }; #expect(!FileManager.default.fileExists(atPath: to.path)) }
        // The next copy sees it and saves it again from T3 Code.
        r.clock += 60; try await t.say("m999", "x", "one more", at: 59); _ = await e.run("asked"); #expect(try await restored(r, e, "a").chat == whole + "## You\n\none more\n\n")
    }
    /// It is copied while T3 Code has it open and has not yet moved the newest words into the file, and T3 Code can go on writing.
    @Test func whileItIsInUse() async throws {
        let r = try await CopyRig(); try await on(r); let t = try await T3(r), e = r.engine(); try await t.db.run("PRAGMA journal_mode=WAL"); try await t.db.run("PRAGMA wal_autocheckpoint=0"); try await t.thread("a"); try await t.say("m1", "x", "only in the log"); #expect(quiet(await e.run("asked"))); #expect(try r.text(try #require(try await r.copies().first)).contains("only in the log"))
        r.clock += 60; try await t.say("m2", "x", "and this", at: 1); #expect(quiet(await e.run("asked"))); #expect(try r.text(try #require(try await r.copies().last)).contains("and this"))
    }
    /// The first database stays when T3 Code moves on. What is in both is kept once, what is only in the first is kept too.
    @Test func bothDatabases() async throws {
        let r = try await CopyRig(); try await on(r); let old = try await T3(r, "state.sqlite")
        for (i, id) in ["a", "a", "b", "c"].enumerated() { if i != 1 { try await old.db.run("INSERT INTO projection_threads VALUES(?,'p',?,'gpt-made-up','','',NULL)", [.text(id), .text("Old " + id)]) }; try await old.db.run("INSERT INTO projection_thread_messages VALUES(?,?,NULL,'user',?,0,'2026-12-20T10:00:0\(i).000Z','2026-12-20T10:00:00.000Z')", [.text("m\(i)"), .text(id), .text("from \(id) \(i)")]) }
        let e = r.engine(); #expect(quiet(await e.run("asked"))); #expect(Set(try await r.copies().map(\.key)) == ["t3/t3-earlier/a.jsonl", "t3/t3-earlier/b.jsonl", "t3/t3-earlier/c.jsonl"]); #expect(try await r.copies().allSatisfy { $0.provider == .codex })
        // "a" moved whole, "b" lost its message on the way, and "c" did not move.
        let new = try await T3(r); r.clock += 60; try await new.thread("a"); try await new.thread("b"); try await new.say("m0", "x", "from a 0"); try await new.say("m1", "x", "from a 1", at: 1); try await new.say("m9", "x", "from b 9", in: "b")
        let s = await e.run("asked"); #expect(quiet(s) && !s.leftOut.contains { $0.why == "short" }); #expect(try await r.copies().map(\.key).suffix(2).sorted() == ["t3/t3/a.jsonl", "t3/t3/b.jsonl"])
        let fresh = try await CopyRig(); try await on(fresh); try FileManager.default.copyItem(at: r.home.appending(path: ".t3"), to: fresh.home.appending(path: ".t3")); #expect(quiet(await fresh.engine().run("asked"))); #expect(Set(try await fresh.copies().map(\.key)) == ["t3/t3/a.jsonl", "t3/t3/b.jsonl", "t3/t3-earlier/b.jsonl", "t3/t3-earlier/c.jsonl"])
    }
    /// Whose chat it is, from T3 Code's driver. A newer driver is that provider's even when it runs another maker's model, and only its whole name counts.
    @Test func theDriverSaysWhoseChatItIs() {
        for (driver, p) in [("claudeAgent", Provider.claude), ("codex", .codex), ("antigravity", .antigravity), ("cursor", .grok), ("grok", .grok), ("opencode", .opencode),
                            ("githubCopilot", .copilot), ("copilot", .copilot), ("muse", .muse), ("claude-sonnet-5", .claude), ("gpt-made-up", .codex)] { #expect(T3Store.provider(driver) == p, "\(driver)") }
        #expect(T3Store.provider("museum-model") != .muse)
    }
    /// One that was deleted in T3 Code is not copied, and an earlier copy of it stays.
    @Test func aDeletedChat() async throws {
        let r = try await CopyRig(); try await on(r); let t = try await T3(r), e = r.engine(); for id in ["a", "b"] { try await t.thread(id); try await t.say("m" + id, "x", "said in \(id)", in: id) }; try await t.db.run("UPDATE orchestration_v2_projection_threads SET deleted_at='2026-12-20T10:00:00.000Z' WHERE thread_id='b'"); _ = await e.run("asked"); #expect(try await r.copies().map(\.chat) == ["a"])
        r.clock += 60; try await t.db.run("UPDATE orchestration_v2_projection_threads SET deleted_at='2026-12-20T10:00:00.000Z'"); _ = await e.run("asked"); #expect(try await r.copies().map(\.chat) == ["a"]); #expect(try await restored(r, e, "a").chat.contains("said in a"))
    }
    /// A new layout, a file that is no database, or a link that leads elsewhere: it is said, nothing is guessed, and earlier copies stay as they are.
    @Test func whatCannotBeReadIsSaid() async throws {
        let r = try await CopyRig(); try await on(r); let t = try await T3(r), e = r.engine(); try await t.thread("a"); try await t.say("m1", "x", "hello"); #expect(quiet(await e.run("asked"))); try await t.db.run("ALTER TABLE orchestration_v2_projection_messages RENAME COLUMN payload_json TO body")
        var s = await e.run("asked"); #expect(s.problems.map(\.id) == ["read_t3"] && s.problems[0].text.contains("does not know yet")); #expect(!s.leftOut.contains { $0.why == "short" }); #expect(try await restored(r, e, "a").chat.contains("hello"))
        for f in try FileManager.default.contentsOfDirectory(atPath: t.url.deletingLastPathComponent().path) { try FileManager.default.removeItem(at: t.url.deletingLastPathComponent().appending(path: f)) }; try r.write(".t3/userdata/statev2.sqlite", String(repeating: "no database ", count: 100)); s = await e.run("asked"); #expect(s.problems.map(\.id) == ["read_t3"])
        try FileManager.default.removeItem(at: t.url); let other = try r.write("elsewhere.sqlite", "x"); try FileManager.default.createSymbolicLink(at: t.url, withDestinationURL: other); s = await e.run("asked"); #expect(s.problems.map(\.id) == ["read_t3"]); #expect(try await r.copies().count == 1)
    }
}
