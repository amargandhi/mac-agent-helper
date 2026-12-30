import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// What an outside review of 27 December 2026 found, each as it was before.
@Suite struct RunReviewTests {
    // MARK: Words in a chat file that are not what they should be
    private func odd(_ id: String = "1", session: String = "s1") -> String {
        reply(id, "2026-05-01T10:00:00Z", session: session).from("/opt/hidden/launcher", version: "/opt/hidden/build 9").replacingOccurrences(of: "\"requestId\"", with: "\"effort\":\"/opt/hidden/effort\",\"requestId\"").replacingOccurrences(of: "\"content\":[", with: "\"content\":[{\"type\":\"tool_use\",\"id\":\"a\",\"name\":\"/opt/hidden/tool\",\"input\":{}},")
    }
    @Test func aPathWhereANameBelongsIsNeitherSavedNorSent() async throws {
        let m = try await UsageMac(); try m.write([odd()]); try m.write([reply("2", "2026-05-01T10:00:00Z", session: "s2").from("sdk-ts", version: "2.1.358-beta.1")], "b.jsonl"); try await m.count(); await m.engine.joinRuns(nil, deadline: 20)
        let sent = try await m.engine.runNotes(after: 0, book: nil, limit: 10).notes.joined(); #expect(!sent.contains("hidden") && sent.contains("sdk-ts") && sent.contains("2.1.358-beta.1"))
        let p = try await m.facts(), r = try #require(p.runs.first { $0.run == "s1" }); #expect(r.app == nil && r.appWord == nil && r.toolVersion == nil && r.tools?.used == 1 && p.runs.first { $0.run == "s2" }?.app == "Claude Code")
        let saved = try await m.context.db.run("SELECT coalesce(origin,'')||coalesce(version,'')||coalesce(effort,'')||coalesce(asked,'') w FROM usage_run"); #expect(!saved.contains { $0["w"]?.string?.contains("hidden") == true })
    }
    @Test func aPathFromAnotherMacIsNotKept() async throws {
        let m = try await UsageMac("pro"), now = at("2026-06-01T00:00:00Z"); try await m.engine.usageCounter().prepare(); var n = RunNote(run: "r1", provider: .codex)
        n.started = at("2026-05-01T10:00:00Z").timeIntervalSince1970; n.last = n.started; n.word = "/opt/hidden/launcher"; n.version = "~/hidden"; n.asked = "/opt/hidden/model.gguf"; n.effort = "a/hidden"; n.project = "/srv/hidden"; n.claim = "/hidden"; n.tools = RunTools(used: 2, byTool: ["Bash": 1, "/opt/hidden/tool": 1]); n.limits = [RunLimit(account: "sam@example.com", window: "week", before: 1)]
        try await m.engine.addRunNotes(RunNotePage(book: "b", notes: [String(decoding: try Wire.encoder().encode(n), as: UTF8.self)], next: 1, more: false, to: now, complete: true), from: "mini", now: now)
        _ = try await m.facts(); for t in ["SELECT body w FROM run_note", "SELECT text w FROM usage_name"] { let all = try await m.context.db.run(t).compactMap { $0["w"]?.string }.joined(separator: " "); #expect(!all.contains("hidden") && !all.contains("sam@"), "\(t)") }
        #expect(try await m.facts().runs.first?.tools?.used == 2)
    }
    @Test func whatWasSavedBeforeIsCleanedAndSentAgain() async throws {
        let m = try await UsageMac("mini"), db = m.context.db; try m.write([reply("1", "2026-05-01T10:00:00Z").from("cli")]); try await m.count(); await m.engine.joinRuns(nil, deadline: 20); let before = try await m.engine.runNotes(after: 0, book: nil, limit: 10).next
        // As the version before had it, here and in a note from another Mac.
        try await db.run("UPDATE usage_run SET origin='/opt/hidden/launcher',version='/opt/hidden/9'"); try await db.run("UPDATE run_note SET body=json_set(body,'$.word','/opt/hidden/launcher')"); try await db.run("INSERT INTO run_note SELECT run,(SELECT id FROM usage_name WHERE text='claude'),0,body FROM run_note")
        try await db.run("INSERT INTO usage_name(text) VALUES('/opt/hidden/launcher')"); try await db.run("UPDATE run_fact SET app=(SELECT id FROM usage_name WHERE text='/opt/hidden/launcher')"); try await db.set("run_facts", "3")
        let again = HistoryEngine(m.context, roots: [m.chats], usage: [UsageRoot(url: m.chats, folder: "claude:default")], home: m.home, rest: 0); await again.joinRuns(nil, deadline: 20)
        for t in ["SELECT body w FROM run_note", "SELECT text w FROM usage_name", "SELECT coalesce(origin,'')||coalesce(version,'') w FROM usage_run"] { #expect(!(try await db.run(t).contains { $0["w"]?.string?.contains("hidden") == true }), "\(t)") }
        let p = try await again.runNotes(after: before, book: db.get("usage_book"), limit: 10); #expect(p.notes.count == 1, "the clean one goes to the other Macs")
    }

    // MARK: A switch of account
    private func limits(_ t: String, _ to: Int, minutes: Int = 10080) -> String { #"{"timestamp":"\#(t)","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":4,"window_minutes":\#(minutes),"resets_at":\#(to)}}}}"# }
    /// One chat from 10:00 on, with a request at 12:00. The folder went from one account to the next at 11:00.
    private func account(_ words: [String], history: [(String, String, String?)] = [("codex/a", "2026-05-03T00:00:00Z", "2026-05-03T11:00:00Z"), ("codex/b", "2026-05-03T11:00:01Z", nil)], resets: [(String, String, Int)]) async throws -> String {
        let m = try await UsageMac(home: "/work", folderName: "codex:default"), db = m.context.db; try await db.run("CREATE TABLE usage_signin(folder TEXT NOT NULL, account TEXT NOT NULL, since REAL NOT NULL, until REAL)")
        for (a, x, y) in history { try await db.run("INSERT INTO usage_signin VALUES('codex:default',?,?,?)", [.text(a), .real(at(x).timeIntervalSince1970), y.map { .real(at($0).timeIntervalSince1970) } ?? .null]) }
        for (a, w, t) in resets { try await db.record("resets/\(a)/\(w)", Double(t), at: at("2026-05-03T10:00:00Z"), src: "test") }
        let first = [meta("c1", "2026-05-03T10:00:00Z"), turn("2026-05-03T10:00:00Z"), record("x", "2026-05-03T10:00:01Z", [100, 0, 0, 20, 0]), record("y", "2026-05-03T12:00:00Z", [100, 0, 0, 20, 0])]
        try m.write((first + words).sorted { $0.dropFirst(14).prefix(20) < $1.dropFirst(14).prefix(20) }); try await m.count(); try await m.count()
        return try await db.run("SELECT a.text t FROM usage_request r JOIN usage_name a ON a.id=r.account WHERE r.at=?", [.real(at("2026-05-03T12:00:00Z").timeIntervalSince1970)]).first?["t"]?.string ?? "none"
    }
    private let old = Int(at("2026-05-06T00:00:00Z").timeIntervalSince1970), new = Int(at("2026-05-09T00:00:00Z").timeIntervalSince1970)
    @Test func aLaterReadingSaysNothingAboutARequestHoursBefore() async throws {
        let known = [("codex/a", "week", old), ("codex/b", "week", new)]
        #expect(try await account([limits("2026-05-03T12:00:01Z", new)], resets: known) == "codex/b"); #expect(try await account([limits("2026-05-03T11:59:30Z", old)], resets: known) == "codex/a")
        #expect(try await account([limits("2026-05-03T15:00:00Z", new)], resets: known) == "", "it may have signed in again in between"); #expect(try await account([limits("2026-05-03T10:00:02Z", old)], resets: known) == "", "nor does one from before the switch")
        // The same reset said before and after it holds in between.
        #expect(try await account([limits("2026-05-03T10:00:02Z", old), limits("2026-05-03T13:00:00Z", old)], resets: known) == "codex/a")
    }
    @Test func onlyTheWeekAndOnlyTheAccountsItCouldHaveUsedCount() async throws {
        #expect(try await account([limits("2026-05-03T12:00:01Z", new, minutes: 1440)], resets: [("codex/a", "1d", old), ("codex/b", "1d", new)]) == "", "a day is too short to tell accounts apart")
        // An account the folder had long before this chat began.
        let long = [("codex/z", "2026-01-01T00:00:00Z", "2026-02-01T00:00:00Z"), ("codex/a", "2026-05-03T00:00:00Z", "2026-05-03T11:00:00Z"), ("codex/b", "2026-05-03T11:00:01Z", nil)] as [(String, String, String?)]
        #expect(try await account([limits("2026-05-03T12:00:01Z", new)], history: long, resets: [("codex/z", "week", new), ("codex/a", "week", old)]) == ""); #expect(try await account([limits("2026-05-03T12:00:01Z", new)], resets: [("codex/a", "week", new), ("codex/b", "week", new)]) == "", "it fits both")
    }

    /// The words that prove it come in a later line, and only say again what was said before.
    @Test func theSameResetSaidAgainPlacesWhatCameInBetween() async throws {
        let m = try await UsageMac(home: "/work", folderName: "codex:default"), db = m.context.db; try await db.run("CREATE TABLE usage_signin(folder TEXT NOT NULL, account TEXT NOT NULL, since REAL NOT NULL, until REAL)")
        for (a, x, y) in [("codex/a", "2026-05-03T00:00:00Z", "2026-05-03T11:00:00Z"), ("codex/b", "2026-05-03T11:00:01Z", nil)] as [(String, String, String?)] { try await db.run("INSERT INTO usage_signin VALUES('codex:default',?,?,?)", [.text(a), .real(at(x).timeIntervalSince1970), y.map { .real(at($0).timeIntervalSince1970) } ?? .null]) }
        for (a, t) in [("codex/a", old), ("codex/b", new)] { try await db.record("resets/\(a)/week", Double(t), at: at("2026-05-03T10:00:00Z"), src: "test") }
        func who() async throws -> [String] { try await db.run("SELECT a.text t FROM usage_request r JOIN usage_name a ON a.id=r.account ORDER BY r.at").compactMap { $0["t"]?.string } }
        try m.write([meta("c1", "2026-05-03T10:00:00Z"), turn("2026-05-03T10:00:00Z"), record("x", "2026-05-03T10:00:01Z", [100, 0, 0, 20, 0]), limits("2026-05-03T10:00:02Z", old), record("y", "2026-05-03T12:00:00Z", [100, 0, 0, 20, 0])]); try await m.count(); #expect(try await who() == ["codex/a", ""])
        try m.append(limits("2026-05-03T13:00:00Z", old) + "\n"); try await m.count(); try await m.count(); #expect(try await who() == ["codex/a", "codex/a"])
    }

    // MARK: Chats without a count
    @Test func aGroupSaysHowManyOfItsChatsHaveNoCount() async throws {
        let m = try await UsageMac(); try m.write([said("Hello there", "2026-05-01T09:59:00.000Z").replacingOccurrences(of: "\"type\":\"user\"", with: "\"type\":\"user\",\"entrypoint\":\"cli\"").replacingOccurrences(of: "\"s1\"", with: "\"bare\"")], "bare.jsonl"); try m.write([reply("1", "2026-05-02T10:00:00Z").from("t3-code")])
        try await m.count(); _ = await m.engine.index(deadline: 20); await m.engine.joinRuns(nil, deadline: 20); let s = try await m.summary({ _ in }, .init(prices: FakePrices(models: ["amber": [(.distantPast, [2, 1, 3, 4, 10])]], step: nil), zone: "UTC"))
        // As JSON, because what is not there is the point.
        let v = try Wire.decoder().decode(JSONValue.self, from: Wire.encoder().encode(s)); func rows(_ k: String) -> [JSONValue] { if case .array(let a)? = v[k] { return a }; return [] }
        #expect(v["total"]?["chats"] == 2 && v["total"]?["notCounted"] == 1 && v["total"]?["tokens"]?["input"] == 10)
        let first = try #require(rows("days").first), last = try #require(rows("days").last), none = try #require(rows("models").first { $0["id"] == "" })
        for x in [first, none] { #expect(x["chats"] == 1 && x["notCounted"] == 1 && x["tokens"] == nil && x["requests"] == nil && x["usd"] == nil, "\(x)") }
        #expect(last["notCounted"] == nil && last["tokens"]?["input"] == 10 && last["usd"] != nil)
    }

    // MARK: Reading beside a count
    @Test func totalsAndLaterPagesNeitherWriteNorWaitForAWriter() async throws {
        let m = try await UsageMac(); for i in 1...3 { try m.write([reply("\(i)", "2026-05-0\(i)T10:00:00Z", session: "s\(i)")], "\(i).jsonl") }; try await m.count(); await m.engine.joinRuns(nil, deadline: 20)
        let path = try #require(try await m.context.db.run("PRAGMA database_list").first { $0["name"]?.string == "main" }?["file"]?.string), other = try Database(path: path), store = await m.engine.usageCounter().store
        var q = RunQuery(from: at("2026-05-01T00:00:00Z"), to: at("2026-06-01T00:00:00Z")); q.limit = 1; let ask = RunFactAsk(aliases: [UsageAlias(mac: "far", id: "claude/x", account: "claude/never-seen")], macs: ["far": "Far"], zone: "UTC")
        let first = try await m.engine.runFacts(q, ask); #expect(first.total == 3 && first.coverage.macs.count == 2 && first.next != nil); q.after = first.next
        #expect(try await m.context.db.run("SELECT 1 x FROM usage_name WHERE text='claude/never-seen'").isEmpty, "a question adds no words")
        // Another writer has the file, and one more run was added. The list goes on as it began.
        try await other.run("INSERT INTO run_fact(run,mac,chat,parent,provider,app,project,first,last,stop) SELECT run+1000,mac,run+1000,0,provider,app,project,first,last-86400,stop FROM run_fact LIMIT 1"); try await other.run("BEGIN IMMEDIATE")
        let began = ProcessInfo.processInfo.systemUptime, next = try await m.engine.runFacts(q, ask), all = try await store.summary(q, ask) { _ in FactCoverage() }; #expect(ProcessInfo.processInfo.systemUptime - began < 2); try await other.run("ROLLBACK")
        #expect(next.runs.map(\.run) == ["s2"] && next.total == 3 && next.coverage == first.coverage); #expect(all.total.requests == 3)
    }
}
