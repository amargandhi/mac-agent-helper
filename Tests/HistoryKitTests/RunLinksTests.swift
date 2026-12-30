import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// A made-up database of T3 Code, with only the columns that are read.
struct MadeUpT3 {
    let file: URL, db: Database
    static let front = "orchestration_v2_projection_"
    static let tables = ["provider_threads(provider_thread_id TEXT,thread_id TEXT,first_run_ordinal INTEGER,updated_at TEXT,payload_json TEXT)", "threads(thread_id TEXT,title TEXT,deleted_at TEXT,created_at TEXT,payload_json TEXT)",
                         "runs(run_id TEXT,thread_id TEXT,provider_thread_id TEXT,status TEXT,requested_at TEXT,completed_at TEXT,payload_json TEXT)", "nodes(node_id TEXT,provider_thread_id TEXT)",
                         "subagents(run_id TEXT,parent_node_id TEXT,thread_id TEXT,provider_thread_id TEXT,origin TEXT,driver TEXT,started_at TEXT)", "runtime_requests(provider_turn_id TEXT,kind TEXT,status TEXT,created_at TEXT,resolved_at TEXT,payload_json TEXT,runtime_request_id TEXT)",
                         "provider_turns(provider_turn_id TEXT,provider_thread_id TEXT)", "run_attempts(provider_thread_id TEXT,attempt_ordinal INTEGER,payload_json TEXT,attempt_id TEXT)"]
    init(_ m: UsageMac, without: Set<String> = []) async throws {
        file = m.folder.appending(path: "statev2.sqlite"); db = try Database(path: file.path)
        for t in Self.tables where !without.contains(String(t.prefix { $0 != "(" })) { try await db.run("CREATE TABLE \(Self.front)\(t)") }
    }
    private func add(_ table: String, _ v: [String?]) async throws { try await db.run("INSERT INTO \(Self.front)\(table) VALUES(\(v.map { _ in "?" }.joined(separator: ",")))", v.map { $0.map(Database.Value.text) ?? .null }) }
    /// The chat `run` behind a thread. `from`: what its thread says of where it came from.
    func chat(_ run: String, thread: String? = nil, at: String = "2026-05-01T10:00:00.000Z", from: String = "{}") async throws {
        let t = thread ?? "thread-" + run; try await add("threads", [t, "New thread", nil, at, from]); try await add("provider_threads", ["p-" + run, t, "1", at, #"{"nativeThreadRef":{"nativeId":"\#(run)"}}"#]); try await add("provider_turns", ["turn-" + run, "p-" + run])
        try await add("runs", ["run-" + run, t, "p-" + run, "completed", at, at, #"{"startedAt":"\#(at)"}"#])
    }
    func task(_ run: String, by: String, at: String, origin: String = "app_owned") async throws { try await add("subagents", ["run-" + by, nil, "thread-" + by, "p-" + run, origin, "codex", at]) }
    func sendsAway(_ run: String, at: String) async throws { try await add("subagents", ["run-" + run, nil, "thread-" + run, nil, "app_owned", "remote", at]) }
    func asks(_ run: String, _ kind: String, at: String, until: String?, status: String = "resolved", decision: String? = nil) async throws { try await add("runtime_requests", ["turn-" + run, kind, status, at, until, decision.map { #"{"decision":"\#($0)","words":"never kept"}"# } ?? #"{"words":"never kept"}"#, UUID().uuidString]) }
    func ends(_ run: String, _ status: String, at: String, started: Bool = true) async throws { try await add("runs", [UUID().uuidString, "thread-" + run, "p-" + run, status, at, at, started ? #"{"startedAt":"\#(at)"}"# : "{}"]) }
}
extension UsageMac {
    fileprivate func made(_ t3: URL) -> HistoryEngine { HistoryEngine(context, roots: [chats], usage: [UsageRoot(url: chats, folder: "claude:default")], home: home, rest: 0, t3: t3) }
    fileprivate func read(_ t3: MadeUpT3) async throws { _ = try await RunLinks.save(try #require(T3Work.read(t3.file)), mac: id, context.db); while await engine.joinRuns(nil, deadline: 60, rest: 0) {} }
    fileprivate func all() async throws -> [String: RunFact] { Dictionary(uniqueKeysWithValues: try await facts({ $0.from = at("2020-01-01T00:00:00Z") }).runs.map { ($0.run, $0) }) }
}

/// Which chat started which, and when one waited, as T3 Code wrote it down. All of it made up.
@Suite struct RunLinksTests {
    private let a = "a-chat", b = "b-chat"
    private func codex(_ id: String, _ time: String = "2026-05-01T10:05") -> [String] { [meta(id, time + ":00Z"), turn(time + ":01Z"), total(time + ":02Z", [100, 0, 0, 10, 0])] }
    private func rig(_ without: Set<String> = []) async throws -> (UsageMac, MadeUpT3) {
        let m = try await UsageMac(), t = try await MadeUpT3(m, without: without)
        try m.write([reply("1", "2026-05-01T10:00:00Z", session: a)], a + ".jsonl"); try m.write([reply("2", "2026-05-01T10:20:00Z", session: b)], b + ".jsonl"); try m.write(codex("c-task"), "c-task.jsonl"); try m.write(codex("c-alone", "2026-05-01T11:05"), "c-alone.jsonl")
        _ = await m.engine.index(deadline: 60); try await m.count(); return (m, t)
    }

    @Test func aChatOfAnotherProviderIsTiedToTheOneThatStartedIt() async throws {
        let (m, t) = try await rig()
        try await t.chat(a); try await t.chat("c-task", at: "2026-05-01T10:05:00.000Z"); try await t.task("c-task", by: a, at: "2026-05-01T10:04:59.500Z"); try await t.chat("c-alone")
        try await t.chat(b, at: "2026-05-01T10:20:00.000Z", from: #"{"launchedFrom":{"threadId":"thread-\#(a)"}}"#)
        // One that a tool started by itself is known from its own files.
        try await t.task("c-alone", by: a, at: "2026-05-01T11:05:00.000Z", origin: "provider_native")
        try await m.read(t); let f = try await m.all()
        #expect(f["c-task"]?.startedBy == RunStarter(run: a, mac: "one", provider: .claude, at: Date(timeIntervalSince1970: at("2026-05-01T10:04:59Z").timeIntervalSince1970 + 0.5), how: .task))
        #expect(f[b]?.startedBy?.run == a && f[b]?.startedBy?.how == .thread && f[a]?.startedOthers == 2 && f[a]?.startedBy == nil)
        #expect(f["c-alone"]?.startedBy == nil && f["c-alone"]?.startedOthers == nil && f["c-task"]?.parent == nil, "it stays a chat of its own")
        for by in [a, "one/" + a] { #expect(try await m.facts { $0.startedBy = by }.runs.map(\.run).sorted() == [b, "c-task"], "\(by)") }
        #expect(try await m.facts { $0.startedBy = a; $0.provider = "codex" }.runs.map(\.run) == ["c-task"]); #expect(try await m.facts { $0.startedBy = "c-task" }.runs.isEmpty); #expect(try await m.facts { $0.startedBy = "nobody" }.runs.isEmpty)
    }
    @Test func waitsAndStopsAreKeptWithoutAWord() async throws {
        let (m, t) = try await rig(); try await t.chat(a)
        try await t.asks(a, "user_input", at: "2026-05-01T10:01:00.000Z", until: "2026-05-01T10:03:00.000Z"); try await t.asks(a, "command", at: "2026-05-01T10:05:00.000Z", until: "2026-05-01T10:05:30.000Z", decision: "decline")
        try await t.asks(a, "file-change", at: "2026-05-01T10:06:00.000Z", until: nil, status: "pending"); try await t.asks(a, "command", at: "2026-05-01T10:07:00.000Z", until: "2026-05-01T10:07:01.000Z", status: "cancelled")
        try await t.ends(a, "interrupted", at: "2026-05-01T10:09:00.000Z"); try await t.ends(a, "failed", at: "2026-05-01T10:10:00.000Z"); try await t.ends(a, "cancelled", at: "2026-05-01T10:11:00.000Z", started: false)
        try await t.db.run("INSERT INTO \(MadeUpT3.front)run_attempts VALUES('p-\(a)',2,?,'try-2'),('p-\(a)',1,?,'try-1')", [.text(#"{"startedAt":"2026-05-01T10:12:00.000Z"}"#), .text(#"{"startedAt":"2026-05-01T10:00:00.000Z"}"#)])
        try await m.read(t); let h = try #require(try await m.all()[a]?.halts)
        #expect(h.questions == 1 && h.questionSeconds == 120 && h.approvals == 3 && h.approvalSeconds == 31 && h.interrupted == 1 && h.failed == 1 && h.cancelled == 0 && h.restarted == 1 && h.left == nil, "\(h)")
        #expect(h.list.map(\.kind) == [.question, .command, .fileChange, .command, .interrupted, .failed, .restarted] && h.list.map(\.answer) == [.answered, .declined, nil, .withdrawn, nil, nil, nil])
        // The answer comes later. A line stays when the other program has thrown it away.
        try await t.db.run("UPDATE \(MadeUpT3.front)runtime_requests SET status='resolved',resolved_at='2026-05-01T10:06:10.000Z',payload_json='{\"decision\":\"acceptForSession\"}' WHERE kind='file-change'"); try await t.db.run("DELETE FROM \(MadeUpT3.front)runtime_requests WHERE kind='user_input'")
        try await m.read(t); let later = try #require(try await m.all()[a]?.halts); #expect(later.questions == 1 && later.approvals == 3 && later.approvalSeconds == 41 && later.list[2].answer == .acceptedForSession)
        for r in try await m.context.db.run("SELECT body FROM run_note") { #expect(r["body"]?.string?.contains("never kept") == false) }
    }
    @Test func nothingIsWrittenWhileNothingIsNew() async throws {
        let (m, t) = try await rig(); try await t.chat(a); try await t.chat("c-task"); try await t.task("c-task", by: a, at: "2026-05-01T10:05:00.123Z")
        // Two in the same moment are two.
        for d in ["accept", "decline"] { try await t.asks(a, "command", at: "2026-05-01T10:01:00.100Z", until: "2026-05-01T10:01:09.000Z", decision: d) }
        let work = try #require(T3Work.read(t.file)); #expect(try await RunLinks.save(work, mac: m.id, m.context.db) == 2)
        #expect(try await RunLinks.save(work, mac: m.id, m.context.db) == 0); #expect(try await RunLinks.save(try #require(T3Work.read(t.file)), mac: m.id, m.context.db) == 0)
        try await t.db.run("DELETE FROM \(MadeUpT3.front)subagents"); try await t.db.run("DELETE FROM \(MadeUpT3.front)runtime_requests"); #expect(try await RunLinks.save(try #require(T3Work.read(t.file)), mac: m.id, m.context.db) == 0)
        while await m.engine.joinRuns(nil, deadline: 60, rest: 0) {}; let f = try await m.all(); #expect(f["c-task"]?.startedBy?.run == a, "it stays"); #expect(f[a]?.halts?.approvals == 2 && Set(f[a]!.halts!.list.map(\.answer)) == [.accepted, .declined])
        // What is left of its database points to somebody else now. What was written down first stays.
        try await t.chat(b); try await t.task("c-task", by: b, at: "2026-05-01T10:05:00.123Z"); #expect(try await RunLinks.save(try #require(T3Work.read(t.file)), mac: m.id, m.context.db) == 0)
    }
    @Test func anotherVersionOfT3CodeLosesOnlyThePartItChanged() async throws {
        let (m, t) = try await rig(["runtime_requests", "run_attempts"]); try await t.chat(a); try await t.chat("c-task"); try await t.task("c-task", by: a, at: "2026-05-01T10:05:00.000Z")
        let w = try #require(T3Work.read(t.file)); #expect(w.unread == [.requests, .attempts] && w.starts["c-task"]?.by == a && w.halts.isEmpty)
        #expect(T3Work.read(m.folder.appending(path: "none.sqlite")) == nil)
        // The names of its threads and the links are read in one go, once in ten minutes.
        let e = m.made(t.file); _ = await e.index(deadline: 60); while await e.joinRuns(nil, deadline: 60, rest: 0) {}; #expect(try await m.all()["c-task"]?.startedBy?.run == a)
    }
    @Test func theNamesOfItsThreadsAreNotNeededForTheRest() async throws {
        let (m, t) = try await rig(); try await t.chat(a); try await t.asks(a, "command", at: "2026-05-01T10:01:00.000Z", until: nil); try await t.db.run("ALTER TABLE \(MadeUpT3.front)threads RENAME COLUMN title TO heading")
        let e = m.made(t.file); _ = await e.index(deadline: 60); while await e.joinRuns(nil, deadline: 60, rest: 0) {}; #expect(try await m.all()[a]?.halts?.approvals == 1); #expect(RunTitles.t3(t.file) == nil)
    }
    @Test func aChatOnAnotherMacIsFoundByItsThread() async throws {
        let pro = try await UsageMac("pro"), mini = try await UsageMac("mini"), air = try await UsageMac("air"), here = try await MadeUpT3(pro), there = try await MadeUpT3(mini)
        try pro.write([reply("1", "2026-05-01T10:00:00Z", session: a, cwd: "/Users/made-up-pro/Park")], a + ".jsonl"); try mini.write(codex("far"), "far.jsonl")
        for m in [pro, mini] { _ = await m.engine.index(deadline: 60); try await m.count() }
        // Such names are real, and look like a key.
        let name = "mcp:launch:" + String(repeating: "0123456789abcdef", count: 4); #expect(Clean.id(name) == nil && T3Work.thread(name).flatMap(Clean.id) == T3Work.thread(name))
        try await here.chat(a, thread: name); try await here.db.run("INSERT INTO \(MadeUpT3.front)subagents VALUES('run-\(a)',NULL,?,NULL,'app_owned','remote','2026-05-01T10:05:00.000Z')", [.text(name)]); try await there.chat("far", at: "2026-05-01T10:05:01.000Z", from: #"{"delegatedFrom":{"threadId":"\#(name)"}}"#); try await there.asks("far", "command", at: "2026-05-01T10:05:03.000Z", until: "2026-05-01T10:05:09.000Z", decision: "accept")
        try await pro.read(here); try await mini.read(there)
        // Before the other Mac has told, somebody started it and nobody knows who.
        #expect(try await mini.all()["far"]?.startedBy == RunStarter(at: at("2026-05-01T10:05:01Z"), how: .task))
        for (from, to) in [(pro, mini), (mini, pro), (pro, air), (mini, air)] { try await from.share(with: to) }
        for m in [pro, mini, air] {
            let f = try await m.all(); #expect(f["far"]?.startedBy == RunStarter(run: a, mac: "pro", provider: .claude, at: at("2026-05-01T10:05:01Z"), how: .task), "on \(m.id)"); #expect(f[a]?.startedOthers == 1, "on \(m.id)")
            #expect(try await m.facts { $0.startedBy = "pro/" + a }.runs.map(\.id) == ["mini/far"], "on \(m.id)"); #expect(try await m.facts { $0.startedBy = "mini/" + a }.runs.isEmpty, "it was not at work there"); #expect(f["far"]?.halts?.approvals == 1 && f["far"]?.halts?.list.first?.answer == .accepted, "on \(m.id)")
        }
        // Two Macs name two chats. Neither is named, and neither counts it.
        try await air.context.db.run("INSERT INTO run_start SELECT s.run,-9,(SELECT id FROM usage_name WHERE text='far'),0,'task',5 FROM run_start s WHERE s.run=(SELECT id FROM usage_name WHERE text='far')")
        let two = try await air.all(); #expect(two["far"]?.startedBy != nil && two["far"]?.startedBy?.run == nil && two["far"]?.startedBy?.mac == nil && two[a]?.startedOthers == nil); #expect(try await air.facts { $0.startedBy = a }.runs.isEmpty)
        // A second chat behind that thread: which of the two it was is not known, so neither is named.
        try await pro.context.db.run("INSERT OR IGNORE INTO usage_name(text) VALUES('other')"); try await pro.context.db.run("INSERT INTO run_thread SELECT n.id,t.mac,t.thread FROM run_thread t,usage_name n WHERE n.text='other'")
        let f = try await pro.all(); #expect(f["far"]?.startedBy?.run == nil && f["far"]?.startedBy != nil && f[a]?.startedOthers == nil)
    }
    @Test func whatAPersonClearedDoesNotComeBack() async throws {
        let (m, t) = try await rig(); try await t.chat(a); try await t.chat("c-task"); try await t.task("c-task", by: a, at: "2026-05-01T10:05:00.000Z"); try await t.asks(a, "command", at: "2026-05-01T10:01:00.000Z", until: nil); try await t.asks(a, "command", at: "2026-05-02T10:01:00.000Z", until: nil)
        try await m.context.db.set("records.chats", String(at("2026-05-01T12:00:00Z").timeIntervalSince1970)); try await m.read(t)
        #expect(try await m.context.db.run("SELECT 1 x FROM run_start").isEmpty); #expect(try await m.context.db.run("SELECT at FROM run_halt").map { $0["at"]?.double } == [at("2026-05-02T10:01:00Z").timeIntervalSince1970])
        try await t.sendsAway(a, at: "2026-05-01T10:06:00.000Z"); try await m.read(t); #expect(try await m.context.db.run("SELECT 1 x FROM run_thread").isEmpty, "it sent that before"); try await t.sendsAway(a, at: "2026-05-02T10:06:00.000Z"); try await m.read(t); #expect(try await m.context.db.run("SELECT 1 x FROM run_thread").count == 1)
        try await m.context.db.run("DELETE FROM history_runs"); try await m.context.db.run("DELETE FROM run_halt"); try await m.read(t); #expect(try await m.context.db.run("SELECT 1 x FROM run_halt").isEmpty)
    }
    /// The other Mac takes no note over a certain length, and would go on without it.
    @Test func aLongNoteLosesItsOldestWaitsFirst() async throws {
        let (m, t) = try await rig(), other = try await UsageMac("two"); try await t.chat(a); for i in 10..<59 { try await t.asks(a, "command", at: "2026-05-01T10:\(i):00.000Z", until: "2026-05-01T10:\(i):09.000Z") }; try await m.read(t)
        let run = try #require(try await m.context.db.run("SELECT id FROM usage_name WHERE text=?", [.text(a)]).first?["id"]), row = try #require(try await m.context.db.run("SELECT body FROM run_note WHERE run=?", [run]).first?["body"]?.string)
        var n = try Wire.decoder().decode(RunNote.self, from: Data(row.utf8)); n.limits = []; let halts = n.halts; n.halts = nil
        while try Wire.encoder().encode(n).count < RunNote.most - 1000 { n.limits!.append(RunLimit(account: "claude/made-up-\(n.limits!.count)", window: "week")) }; n.halts = halts; let long = String(decoding: try Wire.encoder().encode(n), as: UTF8.self)
        try #require(long.utf8.count > RunNote.most); n.halts = nil; try #require(try Wire.encoder().encode(n).count < RunNote.most); try await m.context.db.run("UPDATE run_note SET body=? WHERE run=?", [.text(long), run])
        let p = try await m.engine.runNotes(after: 0, book: nil, limit: 100); #expect(p.notes.allSatisfy { $0.utf8.count <= RunNote.most }); try await other.engine.addRunNotes(p, from: "one", now: at("2026-12-01T00:00:00Z"))
        let got = try #require(try await other.context.db.run("SELECT body FROM run_note WHERE run=(SELECT id FROM usage_name WHERE text=?)", [.text(a)]).first?["body"]?.string), h = try #require(try Wire.decoder().decode(RunNote.self, from: Data(got.utf8)).halts); #expect(h.approvals == 49 && h.list.count < 49 && h.list.count + (h.left ?? 0) == 49)
    }
    @Test func aNoteOfAnotherVersionAndOneThatCannotBeTrue() throws {
        let old = try Wire.decoder().decode(RunNote.self, from: Data(#"{"run":"r","provider":"claude","ran":1}"#.utf8)); #expect(old.from == nil && old.thread == nil && old.halts == nil)
        var n = RunNote(run: "r", provider: .claude); n.from = RunFrom(run: "../x", thread: "ok", how: "magic", at: -1); n.thread = "a b/c\n"; var h = try #require(RunHalts([RunHalt(kind: .command, at: at("2026-05-01T10:00:00Z")), RunHalt(kind: .failed, at: at("2099-05-01T10:00:00Z"))])); n.halts = h
        let c = try #require(n.checked(at("2026-06-01T00:00:00Z"))); #expect(c.from == RunFrom(run: nil, thread: "ok", how: nil, at: nil) && c.thread == nil && c.halts?.list.count == 1)
        h.failed = -3; n.halts = h; n.from = RunFrom(run: nil, thread: nil, how: "task", at: 5); #expect(n.checked(at("2026-06-01T00:00:00Z"))?.halts == nil && n.checked(at("2026-06-01T00:00:00Z"))?.from == nil)
        let many = try #require(RunHalts((0..<100).map { RunHalt(kind: .question, at: Date(timeIntervalSince1970: 1e9 + Double($0)), until: Date(timeIntervalSince1970: 1e9 + Double($0) + 2)) })); #expect(many.questions == 100 && many.questionSeconds == 200 && many.list.count == RunHalts.most && many.left == 40 && many.list.last?.at == Date(timeIntervalSince1970: 1e9 + 99))
        var less = many; #expect(less.shorten() && less.list.count == 30 && less.left == 70 && less.questions == 100 && less.list.last == many.list.last); while less.shorten() {}; #expect(less.list.isEmpty && less.left == 100)
        let newer = try Wire.decoder().decode(RunHalt.self, from: Data(String(decoding: try Wire.encoder().encode(RunHalt(kind: .restarted, at: at("2026-05-01T10:00:00Z"))), as: UTF8.self).replacingOccurrences(of: ":8", with: ":77").utf8)); #expect(newer.kind == .unknown && !newer.kind.isWait)
    }
}
