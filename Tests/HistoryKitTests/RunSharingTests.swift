import Foundation
import HelperCore
import Testing
@testable import HistoryKit

extension UsageMac {
    /// Everything another Mac gets from this one, as over the link: the counts first, then what is known of the runs.
    func share(with other: UsageMac, now: Date = at("2026-12-01T00:00:00Z")) async throws {
        try await send(to: other, limit: 100, now: now); await engine.joinRuns(nil, deadline: 20)
        for _ in 0..<1000 {
            let (book, cursor) = try await other.engine.runNotesCursor(of: id)
            let p = try await Wire.decoder().decode(RunNotePage.self, from: Wire.encoder().encode(engine.runNotes(after: cursor, book: book, limit: 2)))
            try await other.engine.addRunNotes(p, from: id, now: now); if !p.more { return }
        }
        Issue.record("The pages never ended.")
    }
}
/// Fixed readings, and how often each account was asked about.
private final class FakeReadings: RunReadings, @unchecked Sendable {
    private let lock = NSLock(); private var _gone = false, _asked: [String] = []
    var gone: Bool { get { lock.withLock { _gone } } set { lock.withLock { _gone = newValue } } }; var asked: [String] { lock.withLock { _asked } }
    func limitsAround(account: String, from: Date, to: Date) async -> [RunLimit] { lock.withLock { _asked.append(account) }; return gone ? [] : [RunLimit(account: account, window: "week", before: 10, beforeAt: from, after: 12, afterAt: to)] }
    func macDuring(from: Date, to: Date) async -> RunMac? { var m = RunMac(); if !gone { m.covered = 1; m.cpuAverage = 40; m.agentsMost = 2; m.power = "mains" }; return m }
}

@Suite struct RunSharingTests {
    private let macs = ["pro": "Pro", "mini": "Mini", "air": "Air"]
    private func ask(_ me: String) -> RunFactAsk { RunFactAsk(macs: macs.filter { $0.key != me }, titles: true, zone: "UTC") }

    @Test func aKnownGapSurvivesJoiningAndSharing() async throws {
        let m = try await UsageMac(), other = try await UsageMac("two")
        try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count()
        var cover = UsageCoverage.Mac(id: "one", title: "One", complete: true, to: at("2026-06-01T00:00:00Z"))
        for failed in [1, 0] {
            cover.failed = failed; cover.notRead = failed
            try await m.context.db.set("usage_coverage", String(decoding: Wire.encoder().encode(cover), as: UTF8.self))
            try await m.share(with: other)
            let here = try await m.summary(), there = try await other.facts()
            #expect(here.coverage.macs.first?.complete == (failed == 0))
            #expect(there.coverage.macs.first { $0.mac == "one" }?.complete == (failed == 0))
        }
    }

    @Test func aChatOnThreeMacsIsOneRunOfTheMacThatDidTheWork() async throws {
        let pro = try await UsageMac("pro"), mini = try await UsageMac("mini"), air = try await UsageMac("air")
        let chat = (0..<4).map { reply("\($0)", "2026-05-01T10:0\($0):00Z", new: 1, out: 10, cwd: "/Users/made-up-pro/Park").from("t3-code") }, shared = reply("y", "2026-05-02T10:00:00Z", new: 0, out: 5, session: "s8", cwd: "/work/Hill").from("cli")
        try pro.write(chat); try mini.write(Array(chat.prefix(2))); try air.write(chat); try mini.write([shared], "b.jsonl"); try air.write([shared], "b.jsonl")
        for m in [pro, mini, air] { try await m.count() }
        for m in [pro, mini, air] { for o in [pro, mini, air] where o.id != m.id { try await o.share(with: m) } }
        for m in [pro, mini, air] {
            let p = try await m.facts({ _ in }, ask(m.id)), u = try await m.report()
            #expect(p.total == 2 && p.runs.map(\.run) == ["s8", "s1"] && p.runs.map(\.mac) == [nil, "pro"] && p.runs.map(\.app) == ["Claude Code", "T3 Code"] && p.runs[1].tokens?.output == 40, "on \(m.id)")
            #expect(try await m.summary({ _ in }, ask(m.id)).total.tokens?.total == u.total.tokens.total && u.total.tokens.total == 49, "on \(m.id)")
            #expect(p.coverage.macs.count == 3 && p.coverage.macs.allSatisfy { $0.complete && $0.to != nil }, "on \(m.id)")
        }
    }
    @Test func aMacThatIsOffIsStillInTheAnswerWithItsDate() async throws {
        let pro = try await UsageMac("pro"), mini = try await UsageMac("mini"); try mini.write([reply("1", "2026-05-01T10:00:00Z", cwd: "/Users/made-up-mini/Lake")]); try await mini.count(); try await mini.share(with: pro)
        // Nothing more is asked of it. A third Mac has sent nothing at all, for one because its version is older.
        let p = try await pro.facts({ _ in }, ask("pro")), far = try #require(p.coverage.macs.first { $0.mac == "mini" }), none = try #require(p.coverage.macs.first { $0.mac == "air" })
        #expect(p.runs.map(\.mac) == ["mini"] && far.title == "Mini" && far.to != nil && far.complete && none.to == nil && !none.complete)
        // The counts came but the rest did not: the run is there, and how it ended is not known.
        let air = try await UsageMac("air"); try air.write([reply("2", "2026-05-03T10:00:00Z", session: "s2", cwd: "/Users/made-up-air/Lake").from("t3-code")]); try await air.count(); try await air.send(to: pro)
        let q = try await pro.facts({ _ in }, ask("pro")), r = try #require(q.runs.first { $0.run == "s2" }); #expect(r.mac == "air" && r.app == nil && r.stop == .unknown && r.tools == nil && r.saved == nil && q.coverage.macs.first { $0.mac == "air" }?.to == nil)
        try await air.share(with: pro); #expect(try await pro.facts({ _ in }, ask("pro")).runs.first { $0.run == "s2" }?.app == "T3 Code")
    }
    @Test func onlyWhatChangedIsSentAndNothingTwice() async throws {
        let pro = try await UsageMac("pro"), mini = try await UsageMac("mini"); for i in 0..<5 { try mini.write([reply("\(i)", "2026-05-01T10:0\(i):00Z", session: "s\(i)")], "\(i).jsonl") }
        try await mini.count(); try await mini.share(with: pro); let (book, cursor) = try await pro.engine.runNotesCursor(of: "mini")
        await mini.engine.joinRuns(nil, deadline: 20); #expect(try await mini.engine.runNotes(after: cursor, book: book, limit: 100).notes.isEmpty)
        try mini.append(reply("9", "2026-05-01T11:00:00Z", session: "s3").from("t3-code") + "\n", "3.jsonl"); try await mini.count(); await mini.engine.joinRuns(nil, deadline: 20)
        let p = try await mini.engine.runNotes(after: cursor, book: book, limit: 100); #expect(p.notes.count == 1 && p.next > cursor && !p.more)
        // A database started afresh over there is read from its beginning.
        #expect(try await mini.engine.runNotes(after: 999, book: "another", limit: 100).notes.count == 5)
        // What came from another Mac is never passed on as this one's own.
        #expect(try await pro.engine.runNotes(after: 0, book: nil, limit: 100).notes.isEmpty)
    }
    @Test func nothingPrivateCrosses() async throws {
        let m = try await UsageMac("mini"); try m.write([said("Find the hidden orchard", "2026-05-01T09:59:00.000Z").replacingOccurrences(of: "\"type\":\"user\"", with: "\"type\":\"user\",\"entrypoint\":\"cli\""), reply("1", "2026-05-01T10:00:00Z", cwd: "/Users/made-up-mini/Lake").replacingOccurrences(of: "\"content\":[", with: "\"content\":[{\"type\":\"tool_use\",\"id\":\"a\",\"name\":\"Edit\",\"input\":{\"file_path\":\"/Users/made-up-mini/Lake/secret-plan.md\"}},")])
        _ = await m.engine.index(deadline: 20); try await m.engine.claim(run: "s1", outcome: "done", text: "wrote to sam@example.com about it"); await m.engine.joinRuns(FakeReadings(), deadline: 20)
        let p = try await m.engine.runNotes(after: 0, book: nil, limit: 10), text = p.notes.joined()
        #expect(p.notes.count == 1 && text.contains("Lake")); for w in ["orchard", "/Users", "secret", "@", "wrote", "made-up"] { #expect(!text.contains(w), "\(w)") }
    }
    @Test func aStrangePageCannotAddWhatIsNotTrue() async throws {
        let m = try await UsageMac("pro"), now = at("2026-06-01T00:00:00Z"); try await m.engine.usageCounter().prepare(); func line(_ f: (inout RunNote) -> Void) throws -> String { var n = RunNote(run: "r1", provider: .claude); n.started = at("2026-05-01T10:00:00Z").timeIntervalSince1970; n.last = n.started; f(&n); return String(decoding: try Wire.encoder().encode(n), as: UTF8.self) }
        let odd = try line { $0.word = "/Users/sam/secret"; $0.turns = -4; $0.ran = 9; $0.tools = RunTools(used: -1); $0.claim = "two words"; $0.limits = [RunLimit(account: "claude/a", window: "week", before: -3, after: 20, others: 7)] }
        try await m.engine.addRunNotes(RunNotePage(book: "b", notes: [odd, "rubbish", String(repeating: "x", count: 40_000)], next: 3, more: false, to: now, complete: true), from: "mini", now: now)
        let p = try await m.facts({ _ in }, ask("pro")), r = try #require(p.runs.first); #expect(p.total == 1 && r.app == nil && r.turns == nil && r.verdict == nil && r.tools == nil && r.claim == nil && r.mac == "mini")
        #expect(r.limits.first?.before == nil && r.limits.first?.after == 20 && r.limits.first?.others == 0, "how many others there were is counted here, never taken from a page"); #expect(p.coverage.macs.first { $0.mac == "mini" }?.complete == false, "a line was not understood")
        #expect(try await m.engine.runNotesCursor(of: "mini").cursor == 3); try await m.engine.addRunNotes(RunNotePage(book: "b", notes: [odd], next: 9, more: false, to: now, complete: true), from: "pro", now: now); #expect(try await m.engine.runNotesCursor(of: "pro").cursor == 0, "nobody speaks for this Mac")
    }

    // MARK: Accounts, limits and the Mac
    private func signIns(_ m: UsageMac, _ folder: String, _ rows: [(String, String, String?)]) async throws {
        try await m.context.db.run("CREATE TABLE IF NOT EXISTS usage_signin(folder TEXT NOT NULL, account TEXT NOT NULL, since REAL NOT NULL, until REAL)"); try await m.context.db.run("DELETE FROM usage_signin")
        for (a, from, to) in rows { try await m.context.db.run("INSERT INTO usage_signin VALUES(?,?,?,?)", [.text(folder), .text(a), .real(at(from).timeIntervalSince1970), to.map { .real(at($0).timeIntervalSince1970) } ?? .null]) }
    }
    @Test func aRunHasTheReadingsAroundItAndKeepsThem() async throws {
        let m = try await UsageMac(home: "/work"), r = FakeReadings(); try await signIns(m, "claude:default", [("claude/a", "2026-04-01T00:00:00Z", nil)])
        for i in 1...3 { try m.write([reply("\(i)", "2026-05-01T10:0\(i):00Z", session: "s\(i)")], "\(i).jsonl") }; try m.write([reply("4", "2026-05-01T12:00:00Z", session: "s4")], "4.jsonl"); try await m.count(); await m.engine.joinRuns(r, deadline: 20)
        var f = try #require(try await m.facts().runs.first { $0.run == "s1" }); #expect(f.account == "claude/a" && f.accountProof == .folder && f.limits.map(\.before) == [10] && f.limits.first?.others == 2 && f.load?.cpuAverage == 40 && f.load?.agentsMost == 2)
        #expect(try await m.facts().runs.first { $0.run == "s4" }?.limits.first?.others == 0, "nobody else was at work then")
        // Asked once for each run, and not again while nothing changes. Readings that were thinned out later take nothing away.
        #expect(r.asked.count == 4); await m.engine.joinRuns(r, deadline: 20); #expect(r.asked.count == 4); r.gone = true
        try m.append(reply("9", "2026-05-01T10:30:00Z", session: "s1") + "\n", "1.jsonl"); try await m.count(); await m.engine.joinRuns(r, deadline: 20); f = try #require(try await m.facts().runs.first { $0.run == "s1" }); #expect(r.asked.count == 5 && f.requests == 2 && f.limits.first?.after == 12 && f.load?.covered == 1)
    }
    @Test func aRunWithTwoAccountsIsMixedAndAProvenOneSaysSo() async throws {
        let m = try await UsageMac(home: "/work"), db = m.context.db; try await signIns(m, "claude:default", [("claude/a", "2026-04-01T00:00:00Z", "2026-05-01T11:00:00Z"), ("claude/b", "2026-05-01T11:00:01Z", nil)])
        try await db.run("CREATE TABLE usage_account(id TEXT PRIMARY KEY, provider TEXT NOT NULL)"); for a in ["claude/a", "claude/b"] { try await db.run("INSERT INTO usage_account VALUES(?,'claude')", [.text(a)]) }
        try await m.engine.noteSession("s1", account: "claude/a", entry: "cli", at: at("2026-05-01T09:59:00Z")); try await m.engine.noteSession("s1", account: "claude/b", entry: "cli", at: at("2026-05-01T11:30:00Z")); try await m.engine.noteSession("s2", account: "claude/b", entry: "cli", at: at("2026-05-01T11:59:00Z"))
        try m.write([reply("1", "2026-05-01T10:00:00Z", new: 0, out: 5), reply("2", "2026-05-01T12:00:00Z", new: 0, out: 9)]); try m.write([reply("3", "2026-05-01T12:00:00Z", session: "s2")], "b.jsonl"); try await m.count(); await m.engine.joinRuns(FakeReadings(), deadline: 20)
        let p = try await m.facts(), one = try #require(p.runs.first { $0.run == "s1" }); #expect(one.accountProof == .mixed && one.account == "claude/b" && Set(one.limits.map(\.account)) == ["claude/a", "claude/b"]); #expect(p.runs.first { $0.run == "s2" }?.accountProof == .session)
        #expect(try await m.facts { $0.account = "claude/a" }.runs.map(\.run) == ["s1"], "found under each of its accounts"); #expect(p.coverage.accountKnown == 1)
    }
    @Test func aCodexSessionThatKeepsItsOldSignInIsNotGivenToTheNewAccount() async throws {
        let old = 1_778_400_000, new = 1_778_700_000
        func limits(_ t: String, _ to: Int) -> String { #"{"timestamp":"\#(t)","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":4,"window_minutes":10080,"resets_at":\#(to)}}}}"# }
        func chat(_ id: String, _ start: String, _ late: String, _ to: Int?) -> [String] { [meta(id, start), turn(start), record("\(id)a", start, [100, 40, 0, 20, 5], thread: id, session: id)] + (to.map { [limits(late, $0)] } ?? []) + [record("\(id)b", late, [100, 40, 0, 20, 5], thread: id, session: id)] }
        let m = try await UsageMac(home: "/work", folderName: "codex:default"), db = m.context.db; try await signIns(m, "codex:default", [("codex/a", "2026-04-01T00:00:00Z", "2026-05-03T11:00:00Z"), ("codex/b", "2026-05-03T11:00:01Z", nil)])
        for (a, t) in [("codex/a", old), ("codex/b", new)] { try await db.record("resets/\(a)/week", Double(t), at: at("2026-05-03T10:00:00Z"), src: "test") }
        // The provider named each account's reset when it was asked. The first three began before the switch and go on after it. The last began after it.
        try m.write(chat("kept", "2026-05-03T10:00:00Z", "2026-05-03T12:00:00Z", old + 40), "1.jsonl"); try m.write(chat("moved", "2026-05-03T10:01:00Z", "2026-05-03T12:01:00Z", new), "2.jsonl"); try m.write(chat("silent", "2026-05-03T10:02:00Z", "2026-05-03T12:02:00Z", nil), "3.jsonl"); try m.write(chat("fresh", "2026-05-03T11:30:00Z", "2026-05-03T12:03:00Z", nil), "4.jsonl")
        try await m.count()
        func of(_ r: String) async throws -> [String] { try await m.facts({ $0.runs = [r] }).runs.first.map { [$0.account ?? "", $0.accountProof.rawValue] } ?? [] }
        #expect(try await of("kept") == ["codex/a", "folder"]); #expect(try await of("moved")[1] == "mixed", "one part before the switch and one after"); #expect(try await of("silent") == ["", "unknown"], "what it used after the switch is nobody's, so it is not the first account's chat"); #expect(try await of("fresh") == ["codex/b", "folder"])
        let by = try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), by: .account, zone: "UTC")).rows.map { [$0.id: $0.figures.requests] }; #expect(by.contains(["": 1]), "what the silent one used after the switch is nobody's")
        let part = try #require(try await m.facts({ $0.runs = ["silent"] }).runs.first); #expect(part.accounts?.map { [$0.id: $0.requests] } == [["codex/a": 1], ["": 1]] || part.accounts?.map { [$0.id: $0.requests] } == [["": 1], ["codex/a": 1]], "\(part.accounts ?? [])")
        for a in ["codex/a", "unknown"] { #expect(try await m.facts { $0.account = a }.runs.contains { $0.run == "silent" }, "found under each") }
        let all = try await m.facts(), sum = try await m.summary(); #expect(all.coverage.accountKnown == 0.75 && sum.coverage.accountKnown == 0.75, "\(all.coverage) \(sum.coverage)")
        // Its next line says whose limits those were, and what was already counted is looked at again.
        try m.append(limits("2026-05-03T12:02:01Z", old) + "\n", "3.jsonl"); try await m.count(); try await m.count(); #expect(try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), by: .account, zone: "UTC")).rows.map { [$0.id: $0.figures.requests] }.contains(["codex/a": 5]))
    }
    @Test func aCheckedCopyIsSaidAndWithoutSavingNothingIs() async throws {
        let m = try await UsageMac(), db = m.context.db; try m.write([said("Hello there", "2026-05-01T09:59:00.000Z"), reply("1", "2026-05-01T10:00:00Z")]); try m.write([reply("2", "2026-05-02T10:00:00Z", session: "s2")], "b.jsonl"); try await m.count(); _ = await m.engine.index(deadline: 20)
        await m.engine.joinRuns(nil, deadline: 20); #expect(try await m.facts().runs.map(\.saved) == [nil, nil])
        try await HistoryTables.prepare(db); let path = try #require(try await db.run("SELECT path FROM history_runs WHERE id='s1'").first?["path"]?.string)
        try await db.run("INSERT INTO copies_version(id,place,mac,provider,kind,key,chat,title,copied,checked,waiting,bytes,record) VALUES('v','p','one','claude','chat','k','s1','',1,2,0,9,'')"); try await db.run("INSERT INTO copies_seen(path,provider,kind,key,stamp,rules,version) VALUES(?,'claude','chat','k','',1,'v')", [.text(path)])
        try await m.engine.usageCounter().store.noteCopies(me: "one"); await m.engine.joinRuns(nil, deadline: 20); #expect(try await m.facts({ $0.runs = ["s1"] }).runs.first?.saved == true)
        try await db.run("UPDATE copies_version SET damaged=1"); try await db.run("INSERT INTO run_dirty SELECT run,1 FROM run_fact"); await m.engine.joinRuns(nil, deadline: 20); #expect(try await m.facts().runs.map(\.saved) == [false, false])
    }
    @Test func aDatabaseFromAnEarlierBuildGetsWhatWasAddedSince() async throws {
        let m = try await UsageMac(), db = m.context.db; try m.write([reply("1", "2026-05-01T10:00:00Z")]); try await m.count(); await m.engine.joinRuns(nil, deadline: 20)
        for t in ["run_reset", "run_later", "run_title"] { try await db.run("DROP TABLE \(t)") }; try await db.set("run_facts", "2")
        let again = HistoryEngine(m.context, roots: [m.chats], usage: [UsageRoot(url: m.chats, folder: "claude:default")], home: m.home, rest: 0)
        let p = try await again.runFacts(RunQuery(from: at("2026-05-01T00:00:00Z"), to: at("2026-06-01T00:00:00Z")), RunFactAsk(titles: true)); #expect(p.runs.map(\.run) == ["s1"])
        #expect(try await db.run("SELECT 1 x FROM run_dirty UNION ALL SELECT 1 FROM run_again").isEmpty, "nothing is read or joined again for it")
    }
}
