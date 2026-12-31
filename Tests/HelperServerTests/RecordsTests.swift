import Foundation
import HelperCore
@testable import HelperServer
@testable import HistoryKit
import Testing
import Synchronization

private final class RecordHome {
    static let now = Date(timeIntervalSince1970: 1_735_689_600 + 1800)
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let db: Database, engine: HistoryEngine, store: RecordsStore, context: HelperContext
    var file: URL { base.appending(path: "story.jsonl") }
    var folder: URL { base.appending(path: "deleted-records") }
    func archive(_ id: String) -> URL { folder.appending(path: id + ".sqlite") }

    init() async throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        db = try Database(path: base.appending(path: "test.sqlite").path)
        let config = base.appending(path: "made-up.json")
        try Wire.encoder().encode(Config(macID: "here", macTitle: "Here")).write(to: config)
        context = HelperContext(config: try ConfigStore(url: config), db: db)
        engine = HistoryEngine(context, roots: [base], rest: 0)
        store = RecordsStore(db: db, base: base, macID: "here", repairChats: { try HistoryEngine.repairRestoredChats($0, after: $1) }, clock: { RecordHome.now })
        try append(0, "orchard")
        try await scan(engine)
        try await db.transaction { d in
            try d.record("usage/blue/week", 51, at: RecordHome.now, src: "provider")
            try d.record("resets/blue/week", 123, at: RecordHome.now, src: "limits")
            try d.record("usage/green/week", 27, at: RecordHome.now, src: "peer")
            try d.record("cpu/here", 8, at: RecordHome.now)
            try d.run("INSERT INTO limit_plan VALUES('blue','small',1735689600)")
            try d.run("INSERT INTO limit_reset(account,window,expected,observed,resets,used,before,read) VALUES('blue','week',1735689500,1735689600,NULL,1,51,1735689000)")
            try d.run("INSERT INTO limit_far VALUES('there',1,2,'{}')")
            try d.run("INSERT INTO usage_name(text) VALUES('there')")
            try d.run("INSERT INTO usage_copy SELECT 999,id,2,0,0,0,0 FROM usage_name WHERE text='there'")
            try d.run("INSERT INTO usage_request SELECT 999,10,0,0,0,0,999,0,id,0,0,1,0,0,0,2,0 FROM usage_name WHERE text='there'")
            try d.run("INSERT INTO run_note SELECT 999,id,0,'{}' FROM usage_name WHERE text='there'")
            try d.run("INSERT INTO run_fact(run,mac,chat,parent,provider,app,project,first,last,stop) SELECT 999,id,0,0,0,0,0,1,2,'unknown' FROM usage_name WHERE text='there'")
            try d.run("INSERT INTO usage_peer VALUES('there','book',42,'{}')")
            try d.run("INSERT INTO run_peer VALUES('there','book',43,1,1)")
            try d.run("INSERT INTO usage_session VALUES('s',1,'blue',NULL)")
            try d.run("CREATE TABLE copies_test(id TEXT)")
            try d.run("INSERT INTO copies_test VALUES('keep')")
            try d.run("DELETE FROM run_dirty WHERE run=999")
        }
    }
    deinit { try? FileManager.default.removeItem(at: base) }

    func append(_ hour: Int, _ word: String) throws {
        let line = #"""
        {"type":"user","uuid":"p\#(hour)","sessionId":"s","turnOrigin":"human","timestamp":"2025-01-01T0\#(hour):05:00Z","message":{"role":"user","content":"Find the \#(word)."}}
        {"type":"assistant","sessionId":"s","timestamp":"2025-01-01T0\#(hour):10:00Z","message":{"id":"m\#(hour)","model":"amber","usage":{"input_tokens":12,"output_tokens":7},"stop_reason":"end_turn","content":[{"type":"text","text":"Look north."}]}}
        """# + "\n"
        if hour == 0 { try Data(line.utf8).write(to: file); return }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd(); try handle.write(contentsOf: Data(line.utf8))
    }
    func scan(_ h: HistoryEngine) async throws {
        _ = await h.index(deadline: 60)
        #expect(await h.indexFailures == 0)
        #expect(await h.joinRuns(nil, deadline: 60) == false)
    }
    func count(_ source: String) async throws -> Int64 {
        try #require(try await db.run("SELECT count(*) n FROM " + source).first?["n"]?.int)
    }
    func check(_ absent: RecordGroup? = nil) async throws {
        #expect(try await count("usage_request WHERE key<>999") == (absent == .tokens ? 0 : 1))
        // The hours by chat, from which the projects are made, go and come with the requests.
        for t in ["usage_hour", "usage_work"] { #expect(try await count(t + " WHERE hour>1000000") == (absent == .tokens ? 0 : 1), "\(t)") }
        #expect(try await count("history_runs") == (absent == .chats ? 0 : 1))
        #expect(try await count("history_fts WHERE history_fts MATCH 'orchard'") == (absent == .chats ? 0 : 1))
        #expect(try await count("run_fact WHERE run<>999") == (absent == .chats ? 0 : 1))
        #expect(try await count("limit_plan") == (absent == .limits ? 0 : 1))
        #expect(try await count("limit_reset") == (absent == .limits ? 0 : 1))
        #expect(try await count("sample WHERE series LIKE '%/blue/%'") == (absent == .limits ? 0 : 2))
        for t in ["usage_request WHERE key=999", "usage_copy WHERE key=999", "run_note WHERE run=999", "run_fact WHERE run=999",
                  "usage_peer WHERE cursor=42", "run_peer WHERE cursor=43", "limit_far", "sample WHERE src='peer'", "sample WHERE series='cpu/here'",
                  "usage_session", "copies_test", "history_files", "usage_file"] { #expect(try await count(t) == 1) }
    }
    func clear(_ group: RecordGroup) async throws -> ClearedRecords {
        let p = try await store.preview(group)
        #expect(p.rows > 0); #expect(p.bytes > 0); #expect(p.from != nil); #expect(p.to != nil)
        return try await store.clear(group, mark: p.mark)
    }
}

private extension RecordHome {
    /// How often a word stands in the bytes of the database, its log and what was set aside. The chats of the tool do not count.
    func raw(_ word: String) throws -> Int {
        let files = ((try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix("test.sqlite") } + ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []); var n = 0
        for f in files { guard let d = try? Data(contentsOf: f) else { continue }; var at = d.startIndex; while let r = d.range(of: Data(word.utf8), in: at..<d.endIndex) { n += 1; at = r.upperBound } }; return n
    }
    /// Many chats, read in several goes, so that the search index has joined its parts more than once.
    func fill(_ name: String, _ words: [String], _ n: Int, goes: Int = 6) async throws {
        let u = base.appending(path: name + ".jsonl"); try Data().write(to: u); let h = try FileHandle(forWritingTo: u); defer { try? h.close() }
        for g in 0..<goes { var s = ""; for i in 0..<n { let t = 1_735_689_600 + Double(g * n + i); s += #"{"type":"user","uuid":"\#(name)\#(g)-\#(i)","sessionId":"\#(name)","turnOrigin":"human","timestamp":"\#(Date(timeIntervalSince1970: t).formatted(.iso8601))","message":{"role":"user","content":"\#(words[i % words.count]) number \#(i) and \#(words[(i / 3) % words.count])\#(i % 40)"}}"# + "\n" }
            try h.write(contentsOf: Data(s.utf8)); try await scan(engine) }
    }
}

struct RecordsTests {
    /// Deleted for good: the words are in no byte of the database any more, neither in free pages nor in the index or the log.
    @Test func whatWasClearedIsInNoDailyCopy() async throws {
        let home = try await RecordHome(), file = home.base.appending(path: "test.sqlite")
        #expect(try DatabaseCare.backUp(file, settings: nil, every: 0)); #expect(try DatabaseCare.backUp(file, settings: nil, every: 0))
        for end in [".backup", ".backup-1"] { #expect(FileManager.default.fileExists(atPath: file.path + end)) }
        _ = try await home.store.clear(.limits, mark: try await home.store.preview(.limits).mark)
        for end in [".backup", ".backup-1"] { #expect(!FileManager.default.fileExists(atPath: file.path + end)) }
        #expect(try DatabaseCare.backUp(file, settings: nil))
        let copy = try Database(path: file.path + ".backup")
        #expect(try await copy.run("SELECT 1 FROM sample WHERE series LIKE '%/blue/%'").isEmpty)
        #expect(try await !copy.run("SELECT 1 FROM sample WHERE series='cpu/here'").isEmpty)
    }

    @Test func deletedForGoodIsGoneFromTheBytes() async throws {
        let h = try await RecordHome(), words = ["quetzalorb", "zymurgist", "雪豹山谷", "Ærøskøbing"], parts = words + ["etzalorb", "murgist"]; try await h.fill("wild", words, 400); for w in parts { #expect(try h.raw(w) > 0, "\(w)") }
        let p = try await h.store.preview(.chats), c = try await h.store.clear(.chats, mark: p.mark); #expect(await h.store.wipe()); #expect(try h.raw("zymurgist") > 0)            // it can still be put back
        try await h.store.deleteNow(c.id); #expect(await h.store.wipe()); for w in parts { let left = try h.raw(w); #expect(left == 0, "\(w) \(left)") }; #expect(try await h.db.get(Wipe.key) == nil)
        #expect(try await h.db.run("PRAGMA integrity_check").first?["integrity_check"]?.string == "ok"); try await h.fill("later", ["marmalade"], 20, goes: 1); #expect(try await h.count("history_fts WHERE history_fts MATCH 'marmalade'") > 0)
    }
    /// Cleared, then the database is damaged, then it is mended from the daily copy: nothing that was cleared comes back.
    @Test(arguments: ["history_runs", "history_files"]) func aRepairBringsNothingBack(_ hurtTable: String) async throws {
        let h = try await RecordHome(), wild = "wild-quokka-of-2025-hills", fm = FileManager.default, file = h.base.appending(path: "test.sqlite"); try await h.fill(wild, ["quetzalorb"], 200)
        // One line has no time of its own. It is as old as the lines around it.
        let f0 = try FileHandle(forWritingTo: h.base.appending(path: wild + ".jsonl")); try f0.seekToEnd(); try f0.write(contentsOf: Data((#"{"type":"user","uuid":"untimed","sessionId":"wild-quokka-of-2025-hills","turnOrigin":"human","message":{"role":"user","content":"quetzalorb without a time"}}"# + "\n").utf8)); try f0.close(); try await h.scan(h.engine)
        for _ in 0..<2 { #expect(try DatabaseCare.backUp(file, settings: nil, every: 0)) }; let copied = try Data(contentsOf: URL(fileURLWithPath: file.path + ".backup")); #expect(copied.range(of: Data("quetzalorb".utf8)) != nil)
        try copied.write(to: URL(fileURLWithPath: file.path + ".damaged-20250101-000000"))           // kept from an earlier repair
        let p = try await h.store.preview(.chats), c = try await h.store.clear(.chats, mark: p.mark); try await h.store.deleteNow(c.id); #expect(await h.store.wipe()); #expect(try h.raw("quetzalorb") == 0); #expect(try DatabaseCare.backUp(file, settings: nil, every: 0))
        let page = try #require(try await h.db.run("SELECT rootpage n FROM sqlite_master WHERE name='\(hurtTable)'").first?["n"]?.int), top = h.base.appending(path: "hurt"); try fm.createDirectory(at: top, withIntermediateDirectories: true); let hurt = top.appending(path: "test.sqlite")
        try await h.db.run("PRAGMA wal_checkpoint(TRUNCATE)"); for end in ["", ".backup"] { try fm.copyItem(atPath: file.path + end, toPath: hurt.path + end) }; try fm.copyItem(at: h.base.appending(path: wild + ".jsonl"), to: top.appending(path: wild + ".jsonl"))          // the tool still has the chat
        let f = try FileHandle(forWritingTo: hurt); try f.seek(toOffset: UInt64((page - 1) * 4096)); try f.write(contentsOf: Data(repeating: 0x99, count: 4096)); try f.close(); try Data("11".utf8).write(to: URL(fileURLWithPath: hurt.path + ".check"))
        #expect(try DatabaseCare.healIfNeeded(hurt) != nil)
        // The helper reads every chat again after a repair. What was cleared stays gone, and what is said from now on is found.
        let healed = try Database(path: hurt.path), config = top.appending(path: "made-up.json"); try Wire.encoder().encode(Config(macID: "here", macTitle: "Here")).write(to: config); let reader = HistoryEngine(HelperContext(config: try ConfigStore(url: config), db: healed), roots: [top], rest: 0); try await h.scan(reader)
        #expect(try await healed.run("SELECT 1 x FROM history_messages").isEmpty); #expect(try await healed.run("SELECT 1 x FROM history_runs").isEmpty); try await healed.run("PRAGMA wal_checkpoint(TRUNCATE)")
        for u in try fm.contentsOfDirectory(at: top, includingPropertiesForKeys: nil) where u.lastPathComponent.hasPrefix("test.sqlite") { let isGone = try Data(contentsOf: u).range(of: Data("quetzalorb".utf8)) == nil; #expect(isGone, "\(u.lastPathComponent)") }
        let f2 = try FileHandle(forWritingTo: top.appending(path: wild + ".jsonl")); try f2.seekToEnd(); try f2.write(contentsOf: Data((#"{"type":"user","uuid":"later","sessionId":"wild-quokka-of-2025-hills","turnOrigin":"human","timestamp":"2025-01-01T05:00:00Z","message":{"role":"user","content":"marmalade from now on"}}"# + "\n").utf8)); try f2.close(); try await h.scan(reader)
        #expect(try await healed.run("SELECT 1 x FROM history_messages").count == 1); let title = try await healed.run("SELECT title FROM history_runs").first?["title"]?.string ?? ""; #expect(!title.contains("quetzalorb"))
        let again = healed; #expect(try await !again.run("SELECT 1 x FROM sample WHERE series='cpu/here'").isEmpty); #expect(try await again.run("SELECT 1 x FROM limit_far").count == 1)
    }
    /// An old chat that comes in after a clear was never cleared. It is read as ever, also without a repair in between.
    @Test func anOldChatThatComesLaterIsNotCleared() async throws {
        let h = try await RecordHome(); for g in [RecordGroup.tokens, .chats] { _ = try await h.clear(g) }
        try await h.fill("late", ["marmalade"], 20, goes: 1); let n = try await h.count("history_messages WHERE run LIKE '%late'"), told = try await h.count("usage_request WHERE key<>999"); #expect(n > 0); #expect(try await h.count("history_fts WHERE history_fts MATCH 'orchard'") == 0)
        // Read from its beginning once more it is still not taken for a cleared one. The cleared one is, also when the tool has moved it.
        try await h.db.run("UPDATE history_files SET complete=0,state=NULL"); try await h.db.run("UPDATE usage_file SET size=-1,mark=NULL"); let again = HistoryEngine(h.context, roots: [h.base], rest: 0); try await h.scan(again)
        #expect(try await h.count("history_messages WHERE run LIKE '%late'") == n); #expect(try await h.count("usage_request WHERE key<>999") == told); #expect(try await h.count("history_fts WHERE history_fts MATCH 'orchard'") == 0); #expect(try await h.count("run_fact WHERE run<>999 AND requests>0") == 0)
    }
    /// The one pass over old chats, and Claude Code's own total of a chat, bring nothing back.
    @Test func thePassOverOldChatsBringsNothingBack() async throws {
        let h = try await RecordHome(), began = 1_735_689_600_000
        func total(_ output: Int) throws {
            let f = try FileHandle(forWritingTo: h.file); defer { try? f.close() }; try f.seekToEnd()
            try f.write(contentsOf: Data((#"{"type":"cost-state","sessionId":"s","startTime":\#(began),"modelUsage":{"amber":{"inputTokens":50,"outputTokens":\#(output),"costUSD":1}}}"# + "\n").utf8))
        }
        try total(90); try await h.scan(h.engine)
        #expect(try await h.count("usage_total") == 1); #expect(try await h.count("run_route") > 0)
        for g in [RecordGroup.tokens, .chats] { _ = try await h.clear(g) }
        #expect(try await h.count("usage_total") == 0); #expect(try await h.count("run_route") == 0)
        try await h.db.run("UPDATE usage_file SET mark=CAST(json_remove(CAST(mark AS TEXT),'$.state.routes') AS BLOB)")
        try await h.db.run("DELETE FROM kv WHERE k='usage_ends_pass'"); try await h.db.set(HistoryStore.readOnce, "1")
        let counter = await h.engine.usageCounter(), roots = await h.engine.countedRoots()
        for _ in 0..<3 { _ = try await counter.count(roots, until: .infinity, rest: 0) }
        #expect(try await h.db.get("usage_ends_pass") == "done"); #expect(try await h.count("past_end") == 0)
        for t in ["usage_total", "run_route", "run_route_local", "usage_miss"] { #expect(try await h.count(t) == 0, "\(t)") }
        try total(120); try await h.scan(h.engine); #expect(try await h.count("usage_total") == 0)
    }
    @Test func aChatThatTheToolMovedStaysCleared() async throws {
        let h = try await RecordHome(), name = "0a1b2c3d-0000-4000-8000-00000000abcd", fm = FileManager.default; try await h.fill(name, ["marmalade"], 20, goes: 1); #expect(try await h.count("history_fts WHERE history_fts MATCH 'marmalade'") > 0); _ = try await h.clear(.chats)
        let to = h.base.appending(path: "archived"); try fm.createDirectory(at: to, withIntermediateDirectories: true); try fm.moveItem(at: h.base.appending(path: name + ".jsonl"), to: to.appending(path: name + ".jsonl")); try await h.scan(HistoryEngine(h.context, roots: [h.base], rest: 0))
        #expect(try await h.count("history_fts WHERE history_fts MATCH 'marmalade'") == 0); #expect(try await h.count("history_runs") == 0)
    }
    /// The older of two clears is put back and the newer one is not. Reading the file again takes nothing away and brings nothing else.
    @Test func putBackStaysWhenTheChatIsReadAgain() async throws {
        let h = try await RecordHome(), item = try await h.clear(.chats); let later = RecordHome.now.timeIntervalSince1970 + 50; try await h.db.transaction { d in try Cleared.set("chats", try Cleared.all("chats", d) + [later], d) }
        try await h.store.restore(item.id); #expect(try await h.db.get("records.chats") == String(later)); let had = try await h.count("history_messages"), title = try await h.db.run("SELECT title FROM history_runs").first?["title"]?.string; #expect(had > 0)
        for _ in 0..<2 { try await h.db.run("UPDATE history_files SET complete=0,state=NULL"); try await h.scan(HistoryEngine(h.context, roots: [h.base], rest: 0)) }
        #expect(try await h.count("history_messages") == had); #expect(try await h.count("history_fts WHERE history_fts MATCH 'orchard'") == 1); #expect(try await h.db.run("SELECT title FROM history_runs").first?["title"]?.string == title)
    }
    /// A file that is read from its beginning again, for a newer version for example, brings nothing back. When it is put back, all of it is there, whichever clear is put back first.
    @Test(arguments: [false, true]) func readAgainAndPutBack(_ isNewestFirst: Bool) async throws {
        let h = try await RecordHome(); var items: [ClearedRecords] = []
        for (n, g) in [RecordGroup.tokens, .chats, .limits].enumerated() { let s = RecordsStore(db: h.db, base: h.base, macID: "here", clock: { RecordHome.now.addingTimeInterval(Double(n)) }); let p = try await s.preview(g); items.append(try await s.clear(g, mark: p.mark)) }
        let second = RecordsStore(db: h.db, base: h.base, macID: "here", clock: { RecordHome.now.addingTimeInterval(60) })
        for g in [RecordGroup.tokens, .chats] { try await h.db.transaction { d in try Cleared.set(g.rawValue, try Cleared.all(g.rawValue, d) + [RecordHome.now.timeIntervalSince1970 + 50], d) } }         // a second clear that found nothing new
        try await h.db.run("UPDATE history_files SET complete=0,state=NULL"); try await h.db.run("UPDATE usage_file SET size=-1,mark=NULL"); let again = HistoryEngine(h.context, roots: [h.base], rest: 0); try await h.scan(again); try await h.scan(again)
        #expect(try await h.count("usage_request WHERE key<>999") == 0); #expect(try await h.count("history_messages") == 0); #expect(try await h.count("history_runs") == 0)
        let title = try await h.db.run("SELECT CAST(state AS TEXT) s FROM history_files").compactMap { $0["s"]?.string }; #expect(!title.isEmpty && title.allSatisfy { !$0.contains("orchard") })
        for g in [RecordGroup.tokens, .chats] { try await h.db.transaction { d in try Cleared.set(g.rawValue, try Cleared.all(g.rawValue, d).filter { $0 < RecordHome.now.timeIntervalSince1970 + 49 }, d) } }
        for i in isNewestFirst ? items.reversed() : items { try await second.restore(i.id) }; for k in RecordGroup.allCases { #expect(try await h.db.get("records." + k.rawValue) == nil) }
        try await h.scan(again); try await h.scan(HistoryEngine(h.context, roots: [h.base], rest: 0)); #expect(try await h.count("usage_request WHERE key<>999") == 1); #expect(try await h.count("history_fts WHERE history_fts MATCH 'orchard'") == 1)
    }
    /// Somebody reads the log all the time: the daily copies are taken away once, not each minute.
    @Test func aBusyLogTakesNoNewCopyAway() async throws {
        let h = try await RecordHome(), file = h.base.appending(path: "test.sqlite"); try await h.db.set(Wipe.key, "files,log"); let other = try Database(path: file.path); try await other.run("BEGIN"); _ = try await other.run("SELECT count(*) n FROM kv"); try await h.db.set("made-up", "1")
        #expect(await h.store.wipe() == false); #expect(try await h.db.get(Wipe.key) == "log"); #expect(try DatabaseCare.backUp(file, settings: nil, every: 0)); #expect(await h.store.wipe() == false); #expect(FileManager.default.fileExists(atPath: file.path + ".backup"))
        try await other.run("COMMIT"); #expect(await h.store.wipe()); #expect(FileManager.default.fileExists(atPath: file.path + ".backup"))
    }
    /// No daily copy is made while something is being cleared, one that was begun before is thrown away, and one that was cut off goes.
    @Test func noDailyCopyKeepsWhatIsCleared() async throws {
        let h = try await RecordHome(), fm = FileManager.default, file = h.base.appending(path: "test.sqlite"); func has(_ end: String) -> Bool { fm.fileExists(atPath: file.path + end) }
        #expect(try DatabaseCare.backUp(file, settings: nil, every: 0)); try Data("cut off".utf8).write(to: URL(fileURLWithPath: file.path + ".backup.new")); #expect(!DatabaseCare.wantsCopy(file))
        try await DatabaseCare.withoutCopies(file) { #expect(!has(".backup") && !has(".backup.new")); let isMade = try DatabaseCare.backUp(file, settings: nil, every: 0); #expect(!isMade && !has(".backup")) }
        #expect(DatabaseCare.wantsCopy(file)); #expect(try DatabaseCare.backUp(file, settings: nil)); #expect(has(".backup") && !DatabaseCare.wantsCopy(file))
        // One that is refused takes no copy away.
        await #expect(throws: Failure.self) { try await h.store.clear(.limits, mark: "0.000000000000000000") }; #expect(has(".backup"))
    }
    /// Somebody is at the Mac: all is done but the writing anew, which waits.
    @Test func theFileIsWrittenAnewWhenNobodyIsThere() async throws {
        let h = try await RecordHome(); try await h.fill("wild", ["quetzalorb"], 200); let p = try await h.store.preview(.chats), c = try await h.store.clear(.chats, mark: p.mark); try await h.store.deleteNow(c.id)
        #expect(await h.store.wipe { false } == false); #expect(try await h.db.get(Wipe.key) == "rewrite,log"); #expect(try await h.count("history_fts WHERE history_fts MATCH 'quetzalorb'") == 0); #expect(await h.store.wipe()); #expect(try await h.db.get(Wipe.key) == nil); #expect(try h.raw("quetzalorb") == 0)
    }
    /// One chat goes with its words, the others stay in search.
    @Test func oneChatsWordsGoAndTheOthersStay() async throws {
        let h = try await RecordHome(), words = ["quetzalorb", "雪豹山谷"]; try await h.fill("wild", words, 300); try await h.fill("tame", ["marmalade", "海獭"], 300); let tame = try await h.count("history_messages WHERE run LIKE '%tame'"); #expect(tame > 0)
        try await h.db.run("CREATE TABLE IF NOT EXISTS kept_clear(id TEXT PRIMARY KEY)"); try await h.db.run("CREATE TABLE IF NOT EXISTS kept_gone(clear TEXT NOT NULL, name TEXT NOT NULL, PRIMARY KEY(clear,name))"); let at = "\(h.base.lastPathComponent)/"
        for n in ["wild", "tame"] { try await h.db.run("INSERT INTO kept_gone VALUES('k',?)", [.text(at + n + ".jsonl")]) }; try FileManager.default.removeItem(at: h.base.appending(path: "wild.jsonl"))         // the tool still has the other one
        try await h.db.run("INSERT INTO reader_file SELECT 'search',path,'mask',2,'made-up' FROM history_files")
        // RecordHome also starts with story.jsonl. Verify every path before and after the wipe.
        func savedPaths() async throws -> [String] {
            try await h.db.run("SELECT path FROM reader_file ORDER BY path").compactMap { $0["path"]?.string }.map { URL(filePath: $0).lastPathComponent }
        }
        let before = try await savedPaths()
        #expect(before == ["story.jsonl", "tame.jsonl", "wild.jsonl"])
        try await h.db.transaction { try Wipe.mark(Wipe.history, $0) }; #expect(await h.store.wipe { false } == false); for w in words + ["etzalorb"] { let left = try h.raw(w); print("one chat cleared, \(w): \(left) traces before the file is written anew") }; #expect(await h.store.wipe()); for w in words + ["etzalorb"] { let left = try h.raw(w); #expect(left == 0, "\(w) \(left)") }
        #expect(try await h.count("history_messages WHERE run LIKE '%tame'") == tame); #expect(try await h.count("history_fts WHERE history_fts MATCH 'marmalade'") > 0); #expect(try h.raw("marmalade") > 0); try await h.scan(h.engine); #expect(try h.raw("quetzalorb") == 0)
        let after = try await savedPaths()
        #expect(after == ["story.jsonl", "tame.jsonl"])
    }
    /// A large one, while somebody else writes.
    @Test func aWipeKeepsNobodyWaiting() async throws {
        let h = try await RecordHome(); try await h.fill("wild", ["quetzalorb " + String(repeating: "plain words of a long chat ", count: 40)], 12_000, goes: 2); let p = try await h.store.preview(.chats), c = try await h.store.clear(.chats, mark: p.mark); try await h.store.deleteNow(c.id)
        let store = h.store, clock = ContinuousClock(), a = clock.now, work = Task { await store.wipe() }; var worst = Duration.zero, n = 0; while try await h.db.get(Wipe.key) != nil, n < 2000 { let b = clock.now; try await h.db.record("cpu/here", 1, at: RecordHome.now); worst = max(worst, clock.now - b); n += 1; try await Task.sleep(for: .milliseconds(5)) }
        #expect(await work.value); print("wipe of \(p.bytes / 1_000_000) MB says \(clock.now - a), longest step \(await store.longest), longest wait of a writer \(worst)"); #expect(try h.raw("quetzalorb") == 0); #expect(worst < .milliseconds(500))
    }

    @Test(arguments: RecordGroup.allCases)
    func separate(_ group: RecordGroup) async throws {
        let h = try await RecordHome(), item = try await h.clear(group)
        #expect(await h.store.cleared() == [item])
        for (url, mode) in [(h.folder, 0o700), (h.archive(item.id), 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == mode)
        }
        try await h.check(group)
        let restarted = HistoryEngine(h.context, roots: [h.base], rest: 0)
        try await h.scan(restarted)
        try await h.check(group)
        try await h.store.restore(item.id)
        try await h.check()
        #expect(await h.store.cleared().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: h.archive(item.id).path))
    }

    @Test(arguments: [RecordGroup.tokens, .chats])
    func continued(_ group: RecordGroup) async throws {
        let h = try await RecordHome(), item = try await h.clear(group)
        try h.append(1, "meadow")
        try await h.scan(h.engine)
        #expect(try await h.count("usage_request WHERE key<>999") == (group == .tokens ? 1 : 2))
        #expect(try await h.count("history_fts WHERE history_fts MATCH 'orchard'") == (group == .chats ? 0 : 1))
        #expect(try await h.count("history_fts WHERE history_fts MATCH 'meadow'") == 1)
        #expect(try await h.count("run_fact WHERE run<>999 AND requests=1") == 1)
        try await h.store.restore(item.id)
        #expect(try await h.count("usage_request WHERE key<>999") == 2)
        for word in ["meadow", "orchard"] {
            #expect(try await h.count("history_fts WHERE history_fts MATCH '\(word)'") == 1)
        }
    }

    private enum Crash: Error { case stopped }
    @Test(arguments: RecordsStore.Step.allCases)
    func interrupted(_ step: RecordsStore.Step) async throws {
        let h = try await RecordHome()
        let s = RecordsStore(db: h.db, base: h.base, macID: "here", clock: { RecordHome.now }) { if $0 == step { throw Crash.stopped } }
        let p = try await s.preview(.chats)
        await #expect(throws: Crash.self) { try await s.clear(.chats, mark: p.mark) }
        let live = try Database(path: h.base.appending(path: "test.sqlite").path)
        let again = RecordsStore(db: live, base: h.base, macID: "here", clock: { RecordHome.now })
        let saved = await again.cleared()
        #expect(saved.count == (step == .committed ? 1 : 0))
        try await h.check(step == .committed ? .chats : nil)
        if let item = saved.first { try await again.restore(item.id); try await h.check() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: h.folder.path).isEmpty)
    }

    @Test func sharedReadsDuringLargeClear() async throws {
        let h = try await RecordHome()
        try await h.db.run("""
            WITH RECURSIVE rows(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM rows WHERE n<300000)
            INSERT INTO sample SELECT n,'usage/generated/week',n%100,'provider' FROM rows
            """)
        let preview = try await h.store.preview(.limits)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let finished = Mutex(false)
        let store = RecordsStore(db: h.db, base: h.base, macID: "here", clock: { RecordHome.now }) {
            if $0 == .created { signal.yield(()) }
        }
        let clear = Task {
            defer { finished.withLock { $0 = true }; signal.finish() }
            return try await store.clear(.limits, mark: preview.mark)
        }
        var reads = 0
        for await _ in started {
            while !finished.withLock({ $0 }) {
                let start = ContinuousClock.now
                let value = try await h.db.run("SELECT id FROM copies_test").first?["id"]?.string
                let elapsed = start.duration(to: .now)
                #expect(value == "keep")
                #expect(elapsed < .milliseconds(250))
                reads += 1
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        let item = try await clear.value
        #expect(reads > 0)
        #expect(item.rows == preview.rows)
        #expect(try await h.count("sample WHERE series='usage/generated/week'") == 0)
        try await store.restore(item.id)
        #expect(try await h.count("sample WHERE series='usage/generated/week'") == 300_000)
    }

    @Test func sameSizeEditAfterCopyStopsClear() async throws {
        let h = try await RecordHome()
        let preview = try await h.store.preview(.limits)
        let (copied, signal) = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        let store = RecordsStore(db: h.db, base: h.base, macID: "here", clock: { RecordHome.now }) {
            if $0 == .copied {
                signal.yield(())
                guard resume.wait(timeout: .now() + 3) == .success else { throw Crash.stopped }
            }
        }
        let clear = Task {
            defer { signal.finish() }
            return try await store.clear(.limits, mark: preview.mark)
        }
        for await _ in copied {
            defer { resume.signal() }
            try await h.db.run("UPDATE sample SET value=52 WHERE series='usage/blue/week'")
        }
        do {
            _ = try await clear.value
            Issue.record("Cleared an edited reading")
        } catch let failure as Failure {
            #expect(failure.code == .stale)
        }
        #expect(try await h.count("sample WHERE series='usage/blue/week' AND value=52") == 1)
        #expect(await h.store.cleared().isEmpty)
    }

    @Test func simultaneousClearsKeepBothArchives() async throws {
        let h = try await RecordHome()
        let other = RecordsStore(db: h.db, base: h.base, macID: "here", clock: { RecordHome.now })
        let limits = try await h.store.preview(.limits), tokens = try await other.preview(.tokens)
        let store = h.store
        async let a = store.clear(.limits, mark: limits.mark)
        async let b = other.clear(.tokens, mark: tokens.mark)
        let (first, second) = try await (a, b)
        let saved = await store.cleared()
        #expect(Set(saved.map(\.id)) == Set([first.id, second.id]))
        try await store.restore(first.id)
        try await other.restore(second.id)
        try await h.check()
    }

    @Test func refuse() async throws {
        let h = try await RecordHome()
        let full = RecordsStore(db: h.db, base: h.base, macID: "here", clock: { RecordHome.now }, space: 0, after: { _ in })
        let p = try await full.preview(.limits)
        await #expect(throws: Failure.self) { try await full.clear(.limits, mark: p.mark) }
        try await h.db.run("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<600) INSERT INTO sample(series,at,value,src) SELECT 'usage/red/day',?+i,2,'here' FROM n", [.real(RecordHome.now.timeIntervalSince1970)])
        await #expect(throws: Failure.self) { try await h.store.clear(.limits, mark: p.mark) }
        try await h.db.run("DELETE FROM sample WHERE series='usage/red/day' AND at>?", [.real(RecordHome.now.timeIntervalSince1970)])
        await #expect(throws: Failure.self) { try await h.store.clear(.tokens, mark: p.mark) }
        try await h.check()
        #expect(await h.store.cleared().isEmpty)
    }

    /// One reading more since it was shown is no reason to ask again. It goes and comes back with the others.
    @Test func oneReadingMoreIsNoOtherChoice() async throws {
        let h = try await RecordHome(), p = try await h.store.preview(.limits); try await h.db.record("usage/red/day", 2, at: RecordHome.now)
        let c = try await h.store.clear(.limits, mark: p.mark); #expect(c.rows == p.rows + 1); try await h.store.restore(c.id); #expect(try await h.store.preview(.limits).rows == p.rows + 1)
    }

    @Test func expiryAndRemoval() async throws {
        let h = try await RecordHome(), a = try await h.clear(.limits), b = try await h.clear(.tokens)
        try await h.store.deleteNow(b.id)
        #expect(!FileManager.default.fileExists(atPath: h.archive(b.id).path))
        await h.store.purgeOld(now: a.at.addingTimeInterval(400 * 86400))       // a clock that jumped ahead for a while
        await h.store.purgeOld(now: a.at.addingTimeInterval(29 * 86400))
        await h.store.purgeOld(now: a.at.addingTimeInterval(30 * 86400 - 1))
        #expect(await h.store.cleared() == [a])
        await h.store.purgeOld(now: a.at.addingTimeInterval(30 * 86400))
        #expect(!FileManager.default.fileExists(atPath: h.archive(a.id).path))
        await #expect(throws: Failure.self) { try await h.store.restore(a.id) }
    }

    @Test func readingsFromChats() async throws {
        let h = try await RecordHome(), file = h.base.appending(path: "made-up.jsonl")
        func reading(_ hour: Int) -> Data {
            let line = #"{"timestamp":"2025-01-01T0\#(hour):15:00Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":\#(hour + 1),"window_minutes":300,"resets_at":1735707600}}}}"#
            return Data((line + "\n").utf8)
        }
        try reading(0).write(to: file)
        try await h.scan(h.engine)
        #expect(try await h.count("limit_codex") == 1)
        let item = try await h.clear(.limits)
        let next = HistoryEngine(h.context, roots: [h.base], rest: 0)
        try await h.scan(next)
        #expect(try await h.count("limit_codex") == 0)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd(); try handle.write(contentsOf: reading(1)); try handle.close()
        try await h.scan(next)
        #expect(try await h.count("limit_codex") == 1)
        #expect(try await h.count("limit_codex WHERE used1=2") == 1)
        try await h.store.restore(item.id)
        #expect(try await h.count("limit_codex") == 2)
    }

    @Test func restoringClearedChatsFromAnOlderReaderRepairsOnlyThoseWordsBeforeSearch() async throws {
        let h = try await RecordHome(), item = try await h.clear(.chats)
        // A saved group from before the new masking rule. Its file may no longer be available.
        let text = "Elm first\nand Basic Bearer LemonFox9\nthen the harbour\ntoken=secret: CopperFox7\n\nand the lantern last"
        let old = Clean.masked(text, classes: [.all, .once])
        try #require(old.contains("CopperFox7"))
        try await h.db.run("ATTACH DATABASE ? AS earlier", [.text(h.archive(item.id).path)])
        try await h.db.run("DROP TABLE IF EXISTS earlier.history_mask")
        try #require(try await h.db.changes("UPDATE earlier.history_fts SET body=? WHERE history_fts MATCH 'orchard'", [.text(old)]) == 1)
        try await h.db.run("DETACH DATABASE earlier")
        try FileManager.default.removeItem(at: h.file)
        try await h.fill("newer", ["marmalade"], 20, goes: 1)
        let live = try await h.count("history_fts WHERE history_fts MATCH 'marmalade'")
        try #require(live > 0)
        // A failed repair must keep the archive and leave the live index unchanged.
        let unavailable = RecordsStore(db: h.db, base: h.base, macID: "here", clock: { RecordHome.now })
        await #expect(throws: Failure.self) { try await unavailable.restore(item.id) }
        #expect(await h.store.cleared() == [item])
        #expect(try await h.count("history_fts WHERE history_fts MATCH 'elm OR lemonfox9 OR copperfox7'") == 0)
        try await h.store.restore(item.id)
        for t in ["history_fts", "history_words"] { #expect(try await h.count("\(t) WHERE \(t) MATCH 'lemonfox9 OR copperfox7'") == 0) }
        #expect(try await h.count("history_fts WHERE history_fts MATCH 'elm AND harbour AND lantern'") == 1)
        #expect(try await h.count("history_fts WHERE history_fts MATCH 'marmalade'") == live)
    }

    /// Chats cleared by a helper that still made the table of ratings come back: an empty table is left out, rows are put back.
    @Test(arguments: [0, 1]) func chatsSavedWithTheOldTableOfRatingsComeBack(_ rated: Int) async throws {
        let h = try await RecordHome(), item = try await h.clear(.chats)
        #expect(try await h.count("sqlite_master WHERE name='history_verdicts'") == 0)
        try await h.db.run("ATTACH DATABASE ? AS earlier", [.text(h.archive(item.id).path)])
        try await h.db.run("CREATE TABLE earlier.history_verdicts(run TEXT PRIMARY KEY,value TEXT,relay TEXT)")
        if rated == 1 { try await h.db.run("INSERT INTO earlier.history_verdicts VALUES('s','accepted',NULL)") }
        try await h.db.run("INSERT INTO earlier.inventory VALUES('history_verdicts',?)", [.int(Int64(rated))])
        try await h.db.run("DETACH DATABASE earlier")
        try await h.db.run("UPDATE records_cleared SET rows=rows+? WHERE id=?", [.int(Int64(rated)), .text(item.id)])
        try await h.store.restore(item.id)
        try await h.check()
        #expect(try await h.count("sqlite_master WHERE name='history_verdicts'") == Int64(rated))
        if rated == 1 { #expect(try await h.db.run("SELECT value FROM history_verdicts WHERE run='s'").first?["value"]?.string == "accepted") }
    }

    @Test func comingBackAfterAnOlderHelperRestoredClearedChats() async throws {
        let h = try await RecordHome(), item = try await h.clear(.chats)
        // A bracket following a label can be the start of a block. With no
        // original, the repair must protect the whole block up to the empty line.
        let text = "Orchard\ntoken=secret: CopperFox7\nLantern\n\nHarbour"
        let old = Clean.masked(text, classes: [.all, .once])
        try #require(old.contains("CopperFox7"))
        try FileManager.default.removeItem(at: h.file)
        try await h.db.run("ATTACH DATABASE ? AS saved", [.text(h.archive(item.id).path)])
        // The installed reader restores a cleared group without writing a history_files checkpoint.
        try await h.db.transaction { d in
            try d.run("INSERT INTO main.history_runs SELECT * FROM saved.history_runs")
            try d.run("INSERT INTO main.history_messages SELECT * FROM saved.history_messages")
            try d.run("INSERT INTO main.history_fts(rowid,body) SELECT rowid,? FROM saved.history_fts WHERE history_fts MATCH 'orchard'", [.text(old)])
            try Cleared.set("chats", [], d)
            try d.set("records.change", UUID().uuidString)
            try d.run("UPDATE records_cleared SET state='restoring_done' WHERE id=? AND state='saved'", [.text(item.id)])
            try d.run("DELETE FROM records_cleared WHERE id=?", [.text(item.id)])
        }
        try await h.db.run("DETACH DATABASE saved")
        try #require(try await h.count("history_fts WHERE history_fts MATCH 'copperfox7'") == 1)
        let current = HistoryEngine(h.context, roots: [h.base], rest: 0)
        try await current.prepare()
        #expect(try await h.count("history_fts WHERE history_fts MATCH 'copperfox7'") == 0)
        #expect(try await h.count("history_fts WHERE history_fts MATCH 'orchard AND harbour'") == 1)
        #expect(try await h.count("history_fts WHERE history_fts MATCH 'lantern'") == 0)
        // Once the original returns the continuation is known to be ordinary text.
        try h.append(0, text.replacingOccurrences(of: "\n", with: "\\n"))
        try await h.scan(current)
        #expect(try await h.count("history_fts WHERE history_fts MATCH 'orchard AND lantern AND harbour'") == 1)
        #expect(try await h.count("history_fts WHERE history_fts MATCH 'copperfox7'") == 0)
        #expect(try await h.count("history_mask_due") == 0)
    }

    @Test func clearingBeforeTheFirstPreparationAfterARollbackIsRepairedWhenRestored() async throws {
        let h = try await RecordHome(), old = Clean.masked("Orchard\nand Basic Bearer LemonFox9\ntoken=secret: CopperFox7\n\nLantern", classes: [.all, .once])
        try #require(old.contains("CopperFox7"))
        // The installed reader reads the file again during a rollback: its own words, and a new checkpoint.
        try #require(try await h.db.changes("UPDATE history_fts SET body=? WHERE history_fts MATCH 'orchard'", [.text(old)]) == 1)
        try await h.db.run("INSERT OR REPLACE INTO history_files SELECT * FROM history_files")
        try #require(try await h.count("history_mask_due WHERE src='history_files'") == 1)
        // Back on this version the chats are cleared before anything has prepared the search, and are put back after it.
        let item = try await h.clear(.chats)
        try FileManager.default.removeItem(at: h.file)
        try await HistoryEngine(h.context, roots: [h.base], rest: 0).prepare()
        #expect(try await h.count("history_mask_due") == 0)
        try await h.store.restore(item.id)
        for t in ["history_fts", "history_words"] { #expect(try await h.count("\(t) WHERE \(t) MATCH 'copperfox7'") == 0) }
        #expect(try await h.count("history_fts WHERE history_fts MATCH 'orchard AND lantern'") == 1)
    }

    @Test func restoringCurrentChatsKeepsWordsAfterAMark() async throws {
        let h = try await RecordHome(), text = "orchard [removed] marmalade"
        try #require(try await h.db.changes("UPDATE history_fts SET body=? WHERE history_fts MATCH 'orchard'", [.text(text)]) == 1)
        let item = try await h.clear(.chats)
        try await h.store.restore(item.id)
        #expect(try await h.count("history_fts WHERE history_fts MATCH 'orchard AND marmalade'") == 1)
    }

    @Test func incompleteCopyCannotBeRestored() async throws {
        let h = try await RecordHome(), item = try await h.clear(.limits)
        try await h.db.run("ATTACH DATABASE ? AS incomplete", [.text(h.archive(item.id).path)])
        try await h.db.run("DELETE FROM incomplete.limit_plan")
        try await h.db.run("DETACH DATABASE incomplete")
        await #expect(throws: Failure.self) { try await h.store.restore(item.id) }
        try await h.check(.limits)
        #expect(await h.store.cleared() == [item])
    }

    @Test func sharedEvidence() async throws {
        let h = try await RecordHome()
        try await h.db.run("INSERT INTO usage_copy SELECT r.key,n.id,1,0,0,0,0 FROM usage_request r JOIN usage_name n ON n.text='there' WHERE r.key<>999")
        let implicit = RecordsStore(db: h.db, base: h.base, clock: { RecordHome.now })
        let preview = try await implicit.preview(.tokens)
        let item = try await implicit.clear(.tokens, mark: preview.mark)
        #expect(try await h.count("usage_copy WHERE rev=0") == 2)
        #expect(try await h.count("usage_request") == 2)
        try await implicit.restore(item.id)
        #expect(try await h.count("usage_request") == 2)
        #expect(try await h.count("usage_copy") == 3)
    }

    @Test func newerReadingWins() async throws {
        let h = try await RecordHome(), item = try await h.clear(.limits)
        try await h.db.record("usage/blue/week", 75, at: RecordHome.now, src: "provider")
        try await h.store.restore(item.id)
        #expect(try await h.count("sample WHERE series='usage/blue/week' AND value=75") == 1)
        #expect(try await h.count("sample WHERE series='usage/blue/week'") == 1)
    }
}
