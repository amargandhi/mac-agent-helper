import Foundation
import HelperCore
@testable import HelperServer
@testable import HistoryKit
import Testing

extension FakeHistory: JobCarding {
    func jobCard(_ run: String, after: Int?, limit: Int, git: (any CheckoutLooking)?) async throws -> JobCard? {
        w.did("card")
        guard run == "r1" else { return nil }
        var c = JobCard(id: "pro/r1"); c.words = try await runWords(run); c.next = after; c.testsInAll = limit; return c
    }
}

@Suite struct JobCardTests {
    @Test func localOnlyBeforeEvenAskingWhichChat() async throws {
        let r = try await Rig(); defer { r.done() }
        let secret = "private-chat"
        let sent = await r.ask("job-card", ["id": .string(secret), "on": "mini"], as: Rig.app)
        let ssh = await r.ask("job-card", ["id": .string(secret)], as: Rig.far)
        let peer = await r.ask("job-card", [:], as: Rig.far, via: "mini")
        for a in [sent, ssh, peer] {
            #expect(a.error?.code == .usage && a.error?.message == Who.noTitles && a.data == nil)
            #expect(!String(decoding: Wire.bytes(a), as: UTF8.self).contains(secret))
        }
        #expect(!r.w.acts.contains { $0 == "card" || $0.contains("job-card") })
    }
    @Test func oneLocalChat() async throws {
        let r = try await Rig(); defer { r.done() }
        #expect(Router.chatless.contains("job-card"))
        let a = await r.ask("job-card", ["id": "pro/r1", "after": 90, "limit": 12], as: Rig.app)
        let c = try Wire.decode(JobCard.self, from: #require(a.data))
        #expect(c.id == "pro/r1" && c.next == 90 && c.testsInAll == 12 && a.text.contains("made-up prompt"))
        #expect(await r.ask("job-card", ["id": "r1"]).data?["testsInAll"]?.double == 50)
        #expect(await r.ask("job-card", ["id": "gone"]).error?.code == .notFound)
        #expect(await r.ask("job-card", ["id": "mini/r1"]).error?.code == .notFound)
        #expect(await r.ask("job-card", ["id": "r1", "limit": 201]).error?.code == .usage)
    }

    private func router(_ r: Rig, _ engine: HistoryEngine) -> Router {
        let w = r.w
        return Router(hub: r.hub, ctx: r.ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w),
            storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: engine, proxy: FakeProxy(w: w)))
    }

    @Test func noCallerCanSaveARating() async throws {
        let r = try await Rig(); defer { r.done() }
        let engine = HistoryEngine(r.ctx, roots: []), db = r.ctx.db
        try await engine.prepare()
        try await db.run("INSERT INTO history_runs(id,path) VALUES('r1','one')")
        let x = router(r, engine), caller = Caller(agent: "claude", run: "r1", pid: 1)
        let rating: Args = ["run": "r1", "value": "good"]
        for args in [rating, rating.merging(["owner": true]) { $1 }, ["values": .object(["r1": "good"])]] {
            let a = await x.answer(Request(verb: "verdict", args: args, caller: caller), peer: Rig.agent)
            #expect(a.error != nil)
            #expect(try await db.run("SELECT 1 x FROM sqlite_master WHERE name='history_verdicts'").isEmpty)
        }
        let owner = Request(verb: "verdict", args: rating, caller: Caller(agent: "app", pid: 1))
        #expect(await x.answer(owner, peer: Rig.app).error != nil)
        #expect(try await db.run("SELECT 1 x FROM sqlite_master WHERE name='history_verdicts'").isEmpty)
    }

    @Test func sharedNotesAndExportsLeaveTheCardHere() async throws {
        let r = try await Rig(); defer { r.done() }
        let chats = r.folder.appending(path: "chats"), db = r.ctx.db
        try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
        let text = #"""
        {"type":"user","uuid":"a","sessionId":"brook","turnOrigin":"human","gitBranch":"private-branch","timestamp":"2026-05-01T10:00:00Z","message":{"role":"user","content":"Find the kingfisher."}}
        {"type":"assistant","uuid":"b","sessionId":"brook","requestId":"q1","timestamp":"2026-05-01T10:00:01Z","message":{"id":"m1","role":"assistant","type":"message","model":"amber","content":[{"type":"text","text":"It flew away."}],"stop_reason":"end_turn","usage":{"input_tokens":12,"output_tokens":4}}}

        """#
        try Data(text.utf8).write(to: chats.appending(path: "a.jsonl"))
        let engine = HistoryEngine(r.ctx, roots: [chats], usage: [UsageRoot(url: chats, folder: "claude:default")], home: r.folder.path, rest: 0)
        _ = await engine.index(deadline: 20)
        try await db.run("INSERT INTO job_commit SELECT run,mac,segment,'fedcba9',at,2,3,4 FROM job_start")
        try await db.run("INSERT INTO job_test SELECT run,mac,segment,0,3,1,987654321,987654321,0,0,at FROM job_start")
        try await db.run("INSERT INTO job_rules VALUES(1,x'1234',5,'private-skill',20)")
        try await db.run("INSERT INTO job_rule_use SELECT run,mac,segment,1,at FROM job_start")
        await engine.joinRuns(nil, deadline: 20)
        let card = try #require(try await engine.jobCard("brook"))
        #expect(card.words?.first == "Find the kingfisher." && card.start?.branch == "private-branch")
        #expect(card.commits.first?.sha == "fedcba9" && card.tests.first?.ran == 987654321 && card.rules.first?.name == "private-skill")
        let x = router(r, engine), page = try await x.runPage([:])
        let shared = try #require(page.data), notes = try Wire.decode(RunNotePage.self, from: shared)
        let sent = String(decoding: Wire.bytes(shared), as: UTF8.self)
        try #require(notes.notes.count == 1)
        let args: Args = ["what": "runs", "after": "runs", "from": "2026-05-01T00:00:00Z", "to": "2026-05-02T00:00:00Z"]
        let export = await x.answer(Request(verb: "export", args: args, caller: Caller(agent: "claude", pid: 1)), peer: Rig.agent)
        let data = try #require(export.data, "\(export.text)")
        let rows = String(decoding: Wire.bytes(data), as: UTF8.self)
        #expect(rows.contains("brook") && notes.notes[0].contains("brook"))
        let privateWords = JobTables.names + ["kingfisher", "private-branch", "private-skill", "fedcba9", "987654321", "testsInAll", "parentCheckout"]
        for word in privateWords {
            #expect(sent.contains(word) == false, "\(word)")
            #expect(rows.contains(word) == false, "\(word)")
        }
        #expect(ExportSchema.records.contains { $0.name.hasPrefix("job_") } == false)
    }

    @Test func clearingAndPuttingBackEvenAfterARuleNumberWasUsedAgain() async throws {
        let r = try await Rig(); defer { r.done() }
        let db = r.ctx.db, store = RecordsStore(db: db, base: r.folder, macID: "pro")
        try await HistoryEngine(r.ctx, roots: [r.folder]).prepare()
        try await db.run("INSERT OR IGNORE INTO usage_name(text) VALUES('pro'),('mini')")
        let mine = "(SELECT id FROM usage_name WHERE text='pro')", other = "(SELECT id FROM usage_name WHERE text='mini')"
        try await db.run("INSERT INTO job_start(run,mac,segment,at,flags) VALUES(1,\(mine),0,1,2),(2,\(other),0,2,2)")
        try await db.run("INSERT INTO job_commit VALUES(1,\(mine),0,'aaaaaaa',2,1,2,3)")
        try await db.run("INSERT INTO job_test VALUES(1,\(mine),0,1,1,1,2,2,0,0,3)")
        try await db.run("INSERT INTO job_rules VALUES(1,x'01',1,NULL,1),(2,x'02',2,NULL,2)")
        try await db.run("INSERT INTO job_rule_use VALUES(1,\(mine),0,1,4),(1,\(mine),0,2,5),(2,\(other),0,1,4)")
        try await db.run("INSERT INTO rule_text VALUES(1,'one'),(2,'two')"); try await db.run("INSERT INTO rule_place VALUES(1,'/a/CLAUDE.md',1,4,4),(2,'/b/CLAUDE.md',2,5,9)")
        var mark = UsageMark()
        mark.offset = 42; mark.state.job = JobState(open: [.init(id: "waiting", what: 1, family: 3)], calls: 5, rules: [123])
        try await db.run("INSERT INTO usage_file VALUES('chat',42,1,?)", [.blob(try JSONEncoder().encode(mark))])
        let p = try await store.preview(.chats), saved = try await store.clear(.chats, mark: p.mark)
        let row = try await db.run("SELECT CAST(mark AS TEXT) m FROM usage_file WHERE path='chat'")
        let json = try #require(row.first?["m"]?.string)
        let cleared = try JSONDecoder().decode(UsageMark.self, from: Data(json.utf8))
        #expect(cleared.cleared == true && cleared.offset == 42)
        #expect(cleared.state.job?.open == nil && cleared.state.job?.rules == nil)
        #expect(json.contains("\"open\"") == false && json.contains("\"rules\"") == false)
        #expect(try await db.run("SELECT mac FROM job_start WHERE mac=\(other)").count == 1)
        for name in ["job_start", "job_commit", "job_test", "job_rule_use"] {
            #expect(try await db.run("SELECT 1 FROM \(name) WHERE mac=\(mine)").isEmpty)
        }
        #expect(try await db.run("SELECT id FROM job_rules").compactMap { $0["id"]?.int } == [1])
        #expect(try await db.run("SELECT body FROM rule_text").compactMap { $0["body"]?.string } == ["one"]); #expect(try await db.run("SELECT 1 FROM rule_place").count == 1)
        try await db.run("INSERT INTO job_rules VALUES(2,x'03',3,NULL,3)"); try await db.run("INSERT INTO rule_text VALUES(2,'three')")
        try await store.restore(saved.id)
        for name in ["job_start", "job_commit", "job_test"] {
            #expect(try await db.run("SELECT 1 FROM \(name) WHERE mac=\(mine)").count == 1)
        }
        let uses = try await db.run("SELECT hex(hash) h FROM job_rule_use JOIN job_rules ON rule=id ORDER BY run,at")
        #expect(uses.compactMap { $0["h"]?.string } == ["01", "02", "01"])
        let words = try await db.run("SELECT hex(hash) h,body,(SELECT group_concat(place) FROM rule_place WHERE rule=id) p FROM job_rules JOIN rule_text ON rule=id ORDER BY h")
        #expect(words.map { "\($0["h"]?.string ?? "") \($0["body"]?.string ?? "") \($0["p"]?.string ?? "")" } == ["01 one /a/CLAUDE.md", "02 two /b/CLAUDE.md", "03 three "])
        let again = try await store.preview(.chats), last = try await store.clear(.chats, mark: again.mark)
        try await store.deleteNow(last.id)
        #expect(await store.cleared().isEmpty)
        #expect(try await db.run("SELECT * FROM job_rule_use WHERE mac=\(mine)").isEmpty)
    }

    // With only run_title from the 95a9afa0 chat plan, its entire verification
    // and merge fit here. No current reader decides what that version can see.
    @Test(arguments: [false, true])
    func installedHelperCanPutBackNewClear(withEvidence: Bool) async throws {
        let h = try await CardArchive(), db = h.db
        try await h.addCardTables(withEvidence)
        let item = try await h.clear()
        #expect(item.rows == (withEvidence ? 2 : 1))
        let listed = await h.store.cleared()
        #expect(listed.map(\.rows) == [item.rows])
        try await h.attach(item)
        let oldRows = try #require(try await db.run("SELECT rows FROM records_cleared WHERE id=?", [.text(item.id)]).first?["rows"]?.int)
        let check = try await db.run("PRAGMA saved.integrity_check")
        try #require(check.count == 1 && check.first?["integrity_check"]?.string == "ok")
        let inventory = try await db.run("SELECT name,n FROM saved.inventory")
        try #require(inventory.count == 1 && inventory.first?["name"]?.string == "run_title")
        let titles = try await db.run("SELECT count(*) n FROM saved.run_title")
        try #require(titles.first?["n"]?.int == oldRows && inventory.first?["n"]?.int == oldRows)
        let jobs = try await db.run("SELECT name FROM saved.inventory_job")
        #expect(Set(jobs.compactMap { $0["name"]?.string }) == Set(JobTables.names))
        try await db.run("BEGIN")
        try await db.run("INSERT OR IGNORE INTO main.run_title SELECT * FROM saved.run_title")
        #expect(try await db.run("SELECT title FROM main.run_title").first?["title"]?.string == "Kingfisher")
        try await db.run("ROLLBACK")
        try await db.run("DETACH DATABASE saved")
        try await h.store.restore(item.id)
        #expect(try await db.run("SELECT title FROM run_title").first?["title"]?.string == "Kingfisher")
        #expect(try await db.run("SELECT * FROM job_start").count == (withEvidence ? 1 : 0))
    }

    @Test func installedClearSurvivesFirstJobClear() async throws {
        let h = try await CardArchive(), db = h.db
        let old = try await h.clear()   // no job tables or job_rows column
        try await h.addCardTables(true)
        let newer = try await h.clear()
        #expect(newer.rows == 1)
        try await h.store.restore(old.id)
        #expect(try await db.run("SELECT title FROM run_title").first?["title"]?.string == "Kingfisher")
        #expect(try await db.run("SELECT * FROM job_start").isEmpty)
        try await h.store.restore(newer.id)
        #expect(try await db.run("SELECT * FROM job_start").count == 1)
    }

    @Test func earlyCombinedInventoryStillRestores() async throws {
        let h = try await CardArchive(), db = h.db
        try await h.addCardTables(true)
        let item = try await h.clear()
        try await h.attach(item)
        try await db.run("INSERT INTO saved.inventory SELECT * FROM saved.inventory_job")
        try await db.run("DROP TABLE saved.inventory_job")
        try await db.run("UPDATE records_cleared SET rows=rows+job_rows,job_rows=NULL")
        try await db.run("DETACH DATABASE saved")
        try await h.store.restore(item.id)
        #expect(try await db.run("SELECT * FROM job_start").count == 1)
        #expect(try await db.run("SELECT * FROM run_title").count == 1)
    }

    @Test(arguments: ["DROP TABLE saved.inventory_job", "DELETE FROM saved.job_start",
                      "DELETE FROM saved.inventory_job WHERE name='job_test'",
                      "UPDATE records_cleared SET job_rows=0", "DELETE FROM saved.run_title"])
    func damageToEitherInventoryStopsTheWholeRestore(_ damage: String) async throws {
        let h = try await CardArchive(), db = h.db
        try await h.addCardTables(true)
        let item = try await h.clear()
        try await h.attach(item)
        try await db.run(damage)
        try await db.run("DETACH DATABASE saved")
        await #expect(throws: Failure.self) { try await h.store.restore(item.id) }
        #expect(try await db.run("SELECT * FROM run_title").isEmpty)
        #expect(try await db.run("SELECT * FROM job_start").isEmpty)
        let listed = await h.store.cleared()
        #expect(listed.map(\.id) == [item.id])
        #expect(FileManager.default.fileExists(atPath: h.archive(item).path))
    }
}

private final class CardArchive: Sendable {
    let base: URL, db: Database, store: RecordsStore
    init() async throws {
        base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        db = try Database(path: base.appending(path: "test.sqlite").path)
        store = RecordsStore(db: db, base: base, macID: "pro")
        try await db.run("CREATE TABLE usage_name(id INTEGER PRIMARY KEY, text TEXT UNIQUE)")
        try await db.run("INSERT INTO usage_name VALUES(1,'pro')")
        try await db.run("CREATE TABLE run_title(run TEXT PRIMARY KEY, title TEXT, parent TEXT) WITHOUT ROWID")
        try await db.run("INSERT INTO run_title VALUES('r1','Kingfisher',NULL)")
    }
    deinit { try? FileManager.default.removeItem(at: base) }
    func addCardTables(_ withEvidence: Bool) async throws {
        try await JobTables.prepare(db)
        if withEvidence { try await db.run("INSERT INTO job_start(run,mac,segment,at,flags) VALUES(1,1,0,1,2)") }
    }
    func clear() async throws -> ClearedRecords {
        let p = try await store.preview(.chats)
        let item = try await store.clear(.chats, mark: p.mark)
        #expect(item.rows == p.rows)
        return item
    }
    func archive(_ item: ClearedRecords) -> URL { base.appending(path: "deleted-records/\(item.id).sqlite") }
    func attach(_ item: ClearedRecords) async throws {
        try await db.run("ATTACH DATABASE ? AS saved", [.text(archive(item).path)])
    }
}
