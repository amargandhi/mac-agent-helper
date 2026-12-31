import Foundation
import HelperCore
import Testing
@testable import HistoryKit

private struct SavedChats: CopyService {
    static let gravity = #"{"step_index":1,"type":"PLANNER_RESPONSE","source":"MODEL","status":"DONE","model":"gemini-4-neon","created_at":"2026-05-01T10:00:00Z","input_tokens":9,"output_tokens":4,"content":"Mallards"}"#
    static let text = ["claude": prompt, "codex": codex, "antigravity": gravity,
                       "t3": #"{"id":"q","role":"user","text":"paint it blue","timestamp":"2025-01-01T00:00:00Z"}"#]
    func lines(_ version: String, _ line: @escaping @Sendable (Data) -> Void) async throws {
        for part in try #require(Self.text[version]).split(separator: "\n") { line(Data(part.utf8)) }
    }
    func status() async -> CopiesStatus { CopiesStatus() }
    func accept(_ why: String) async throws -> CopyJob { throw Failure(.failed, "") }
    func run(_ why: String, progress: @escaping @Sendable (String) -> Void) async -> CopiesStatus { CopiesStatus() }
    func stop() async {}; func look() async -> Bool { true }; func check(_ place: StorageRoot) async throws {}
    func leave() async throws -> CopiesStatus { CopiesStatus() }; func restore(_ v: String, to folder: URL) async throws -> URL { folder }
    func deleteExpired() async throws -> Int { 0 }; func week(_ s: DateInterval) async throws -> HistoryWeek { throw Failure(.failed, "") }
}

struct ReaderRulesTests {
    private let time = "2026-05-01T10:00:00Z"
    private func raised(_ name: String, _ version: Int = 2) -> [ReaderRule] {
        ReaderRules.builtIn.map { var r = $0; if r.name == name { r.version = version }; return r }
    }
    private func start(_ m: UsageMac, _ rules: [ReaderRule], db: Database? = nil) async throws -> HistoryEngine {
        let context = HelperContext(config: m.context.config, db: db ?? m.context.db)
        let e = HistoryEngine(context, roots: [m.chats], usage: await m.engine.countedRoots(), home: m.home, rest: 0)
        // Only preparation sees the override. Both readers must save the versions they found there.
        try await ReaderRules.$table.withValue(rules) { try await e.prepare() }
        return e
    }
    private func read(_ e: HistoryEngine, copies: Bool = false) async throws {
        try await e.prepare()
        let c = await e.usageCounter()
        let more = try await c.count(e.countedRoots(), until: .infinity, rest: 0, past: false)
        #expect(more == false)
        _ = await e.index(deadline: 60, rest: 0, count: false)
        #expect(await e.indexFailures == 0)
        if copies { #expect(await e.index(copies: SavedChats(), deadline: 60)) }
    }
    private func copies(_ db: Database) async throws {
        try await HistoryTables.prepare(db)
        for id in SavedChats.text.keys.sorted() {
            try await db.run("""
                INSERT INTO copies_version(id,place,mac,provider,kind,key,chat,title,copied,last,checked,waiting,bytes,record)
                VALUES(?1,'ssd','mini',?2,?3,?1,?1,'Park',100,99,101,0,10,'{}')
                """, [.text(id), .text(id == "t3" ? "codex" : id), .text(id == "t3" ? "t3" : "chats")])
        }
    }
    private func mixed(_ m: UsageMac) async throws -> Int64 {
        let a = said("Elm") + "\n" + reply("one", time) + "\n", b = prompt + reply("two", time, session: "s") + "\n"
        let c = [meta("c1", time), turn(time), #"{"type":"event_msg","payload":{"type":"user_message","message":"Hazel"}}"#, record("r", time, [20,0,0,2,0])].joined(separator: "\n")
        let g = "brain/pond/.system_generated/logs/transcript_full.jsonl"
        try m.write([a], end: ""); try m.write([codex], "c.jsonl"); try m.write([SavedChats.gravity], g)
        try PackedChatTests.frame(b).write(to: m.chats.appending(path: "b.jsonl.zst"))
        try PackedChatTests.frame(c + "\n").write(to: m.chats.appending(path: "d.jsonl.zst"))
        for (i, name) in ["a.jsonl", "b.jsonl.zst", "c.jsonl", "d.jsonl.zst", g].enumerated() { try m.date(name, at(time).addingTimeInterval(Double(i))) }
        try await copies(m.context.db); try await read(m.engine, copies: true)
        #expect(try await number(m.context.db, "usage_request") == 5)
        #expect(try await number(m.context.db, "history_runs") == 5)
        #expect(try await m.context.db.run("SELECT DISTINCT key FROM copies_text").count == 4)
        return Int64(a.utf8.count + b.utf8.count)
    }
    private func number(_ db: Database, _ from: String) async throws -> Int {
        let rows = try await db.run("SELECT count(*) n FROM " + from)
        return Int(try #require(rows.first?["n"]?.int))
    }
    private func rows(_ db: Database, _ sql: String) async throws -> [String] {
        try await db.run(sql).map { row in
            row.sorted { $0.key < $1.key }.map { k, v in
                if case .blob(let b) = v { return k + "=" + b.base64EncodedString() }
                return k + "=" + String(reflecting: v)
            }.joined(separator: "|")
        }.sorted()
    }
    private func ids(_ db: Database, _ table: String) async throws -> [String: Int64] {
        let r = try await db.run("SELECT path,rowid n FROM " + table)
        return try Dictionary(uniqueKeysWithValues: r.map { row in (try #require(row["path"]?.string), try #require(row["n"]?.int)) })
    }

    @Test func sameAsStartingWithNothing() async throws {
        let m = try await UsageMac(), db = m.context.db, fresh = try Database(path: ":memory:")
        _ = try await mixed(m)
        let rules = raised("labels"), e = try await start(m, rules)
        #expect(try await db.get("usage_coverage") == nil)
        #expect(try await db.get(HistoryStore.readOnce) == "0")
        try await read(e, copies: true)
        let rebuilt = try await start(m, rules, db: fresh)
        try await copies(fresh); try await read(rebuilt, copies: true)
        for q in ["* FROM usage_request", "key,mac,ran,folder,account,own FROM usage_copy", "* FROM usage_proof", "* FROM history_runs",
                  "run,mid,kind,author,at,body FROM history_messages LEFT JOIN history_fts ON history_fts.rowid=seq",
                  "key,at,body FROM copies_text LEFT JOIN copies_fts ON copies_fts.rowid=seq"] {
            let expected = try await rows(fresh, "SELECT " + q)
            #expect(try await rows(db, "SELECT " + q) == expected, "\(q)")
        }
        #expect(try await number(db, "reader_file") == 14)
    }

    @Test(arguments: ["claude.tokens", "claude.words"])
    func justOneProvider(_ name: String) async throws {
        let m = try await UsageMac(), db = m.context.db, bytes = try await mixed(m), tokens = name == "claude.tokens"
        let old = try await ids(db, "history_files"), usage = try await ids(db, "usage_file")
        let found = try await m.engine.search("orchard", limit: 5)
        try #require(found.count == 1)
        let causes = try await RevisionCounts.saved(db)
        #expect(try await number(db, "usage_proof") == 5)
        let other = " WHERE path NOT GLOB '*/a.jsonl' AND path NOT GLOB '*/b.jsonl.zst'"
        let checks = ["SELECT rowid,* FROM history_files" + other, "SELECT rowid,* FROM usage_file" + other,
                      "SELECT rowid,* FROM usage_request", "SELECT * FROM usage_copy", "SELECT rowid,* FROM usage_proof"]
        var before: [[String]] = []
        for q in checks { before.append(try await rows(db, q)) }
        // Two keys are aliases for rowid and usage_copy has none. Catch even a write of identical values.
        for t in ["usage_request", "usage_proof", "usage_copy"] { for op in ["INSERT", "UPDATE", "DELETE"] {
            try await db.run("CREATE TEMP TRIGGER stop_\(op)_\(t) AFTER \(op) ON \(t) BEGIN SELECT raise(ABORT,'unexpected write'); END")
        } }
        let e = try await start(m, raised(name))
        #expect(try await number(db, "usage_file WHERE size=-2") == (tokens ? 2 : 0))
        #expect(try await number(db, "history_files WHERE state IS NULL") == (tokens ? 0 : 2))
        let versions = try await db.run("SELECT version FROM copies_indexed WHERE version LIKE '~%' ORDER BY version").compactMap { $0["version"]?.string }
        #expect(versions == (tokens ? [] : ["~claude", "~t3"]))
        try await read(e, copies: true)
        #expect(await e.usageCounter().bytesRead == (tokens ? bytes : 0))
        let now = try await ids(db, "history_files"), counted = try await ids(db, "usage_file")
        #expect(old.filter { now[$0.key] != $0.value }.count == (tokens ? 0 : 2))
        #expect(usage.filter { counted[$0.key] != $0.value }.count == (tokens ? 2 : 0))
        for (i, q) in checks.enumerated() { #expect(try await rows(db, q) == before[i]) }
        #expect(try await RevisionCounts.saved(db) == causes)
        // Search hit ids contain the temporary message sequence.
        let hits = try await e.search("orchard", limit: 5)
        #expect(hits.map { var h = $0; h.id = ""; return h } == found.map { var h = $0; h.id = ""; return h })
    }

    @Test func rollbackKeepsTheFileFormatAndRecognisesAnOlderWriter() async throws {
        let m = try await UsageMac(), db = m.context.db
        try m.write([PastSearchTests.chat("one", "Park", ["Magnolia basic bearer LampFox9"])])
        try await read(m.engine)
        #expect(try await db.get("history_version") == "3")
        #expect(try await db.get("history_mask") == "4")
        // The installed program replaces checkpoints without knowing the new masking rule.
        try await db.run("UPDATE history_fts SET body='Magnolia basic bearer LampFox9'")
        try await db.run("INSERT OR REPLACE INTO history_files SELECT * FROM history_files")
        #expect(try await db.run("SELECT 1 FROM history_mask_due").count == 1)
        try await HistoryStore.prepare(db)
        #expect(try await db.get("history_mask") == "4")
        #expect(try await number(db, "history_fts WHERE history_fts MATCH 'LampFox9'") == 0)
        #expect(try await number(db, "history_fts WHERE history_fts MATCH 'Magnolia'") == 1)
        #expect(try await number(db, "history_files WHERE complete=0 OR state IS NULL") == 0)
    }

    @Test func upgradingMaskedWordsLeavesOtherChatsAndCountsAlone() async throws {
        let m = try await UsageMac(), db = m.context.db
        let marked = ["Cedar 日本 Basic Bearer LanternFox7", "Wren --password is orchardfox", "Birch token=secret: copperfox"]
        let plain = ["Holly basic bearer AmberFox9", "Juniper 日本 nonba\u{200B}sic x-bearer MeadowFox8"]
        try m.write([PastSearchTests.chat("one", "Park", ["The willow"] + marked), reply("r", time, session: "one")])
        try m.write([PastSearchTests.chat("two", "Park", ["The basic settings were removed."] + plain)], "b.jsonl")
        try m.write([codex], "c.jsonl")
        try await read(m.engine)
        let timeline = try await rows(db, "SELECT * FROM history_messages")
        let expected = try await rows(db, "SELECT rowid,body FROM history_fts")
        let counts = try await rows(db, "SELECT rowid,* FROM usage_file"), requests = try await rows(db, "SELECT * FROM usage_request")
        let coverage = try await db.get("usage_coverage"), files = try await ids(db, "history_files")
        let settings = try await m.engine.search("settings", limit: 5)
        try #require(settings.count == 1 && !requests.isEmpty && coverage != nil)
        // Put back both indexes as the old reader actually wrote them, including a hidden separator and a label it discarded.
        for text in marked + plain {
            let old = Clean.masked(text, classes: [.all, .once]), new = Clean.masked(text)
            try #require(old != new && old.contains(Clean.mark) == marked.contains(text))
            try #require(try await db.changes("UPDATE history_fts SET body=? WHERE body=?", [.text(old), .text(new)]) == 1)
        }
        try await db.run("INSERT INTO history_words_due SELECT seq FROM history_messages")
        try #require(try await WordIndex.history.work(db, until: .infinity, rest: 0))
        try await db.set("history_mask", "3")
        try #require(try await number(db, "history_words WHERE history_words MATCH 'lanternfox7 OR meadowfox8'") == 2)
        let e = try await start(m, ReaderRules.builtIn)
        #expect(try await rows(db, "SELECT * FROM history_messages") == timeline)
        #expect(try await number(db, "history_files WHERE state IS NULL") == 1)
        #expect(try await number(db, "history_files WHERE path LIKE '%/a.jsonl' AND state IS NULL AND complete=0") == 1)
        #expect(try await db.get(HistoryStore.readOnce) == "0")
        #expect(try await db.get("usage_coverage") == coverage)
        #expect(try await e.search("settings", limit: 5) == settings)
        for t in ["history_fts", "history_words"] {
            #expect(try await number(db, "\(t) WHERE \(t) MATCH 'lanternfox7 OR orchardfox OR copperfox OR amberfox9 OR meadowfox8'") == 0)
        }
        // Stop before any queued file is opened. Both the ordinary words of the chat and the repaired bodies remain usable.
        let next = try await start(m, ReaderRules.builtIn)
        for q in ["willow", "holly", "juniper", "cedar", "wren", "birch"] { #expect(try await next.search(q, limit: 5).count == 1) }
        try await read(next)
        #expect(await next.usageCounter().bytesRead == 0)
        #expect(try await rows(db, "SELECT rowid,* FROM usage_file") == counts)
        #expect(try await rows(db, "SELECT * FROM usage_request") == requests)
        #expect(try await rows(db, "SELECT * FROM history_messages") == timeline)
        #expect(try await rows(db, "SELECT rowid,body FROM history_fts") == expected)
        let done = try await ids(db, "history_files")
        #expect(files.filter { done[$0.key] != $0.value }.count == 1)
        let again = try await start(m, ReaderRules.builtIn)
        #expect(try await db.get(HistoryStore.readOnce) == "1")
        #expect(await again.index(deadline: 60, rest: 0, count: false) == 0)
        #expect(try await ids(db, "history_files") == done)
        #expect(try await again.search("settings", limit: 5) == settings)
    }

    @Test func maskingWhenTheOriginalIsAwayKeepsTheTimelineAndAllOtherWords() async throws {
        let m = try await UsageMac(), db = m.context.db, text = "Elm first\nand Basic Bearer LemonFox9\nthen the harbour\ntoken=secret: CopperFox7\n\nand the lantern last"
        try m.write([PastSearchTests.chat("away", "Park", ["Draw the pond", text.replacingOccurrences(of: "\n", with: "\\n")])]); try await read(m.engine)
        let before = try await rows(db, "SELECT * FROM history_messages")
        try #require(try await db.changes("UPDATE history_fts SET body=? WHERE body=?", [.text(Clean.masked(text, classes: [.all, .once])), .text(Clean.masked(text))]) == 1)
        try await db.set("history_mask", "3")
        let here = m.chats.appending(path: "a.jsonl"), away = m.folder.appending(path: "away")
        try FileManager.default.moveItem(at: here, to: away)
        let e = try await start(m, ReaderRules.builtIn)
        _ = await e.index(deadline: 60, rest: 0, count: false)
        // The file is gone for good as far as anybody knows, and these words are nowhere else: before the first key, between the two, and after the last.
        for q in ["elm", "harbour", "lantern", "pond"] { #expect(try await e.search(q, limit: 5).count == 1, "\(q)") }
        for t in ["history_fts", "history_words"] { #expect(try await number(db, "\(t) WHERE \(t) MATCH 'lemonfox9 OR copperfox7'") == 0) }
        let kept = try #require(try await db.run("SELECT body FROM history_fts WHERE history_fts MATCH 'elm'").first?["body"]?.string)
        #expect(!kept.contains("LemonFox9") && !kept.contains("CopperFox7") && kept.hasPrefix("Elm first\nand Basic [removed]") && kept.hasSuffix("\n\nand the lantern last"))
        #expect(try await e.pastGaps().isEmpty)
        #expect(try await rows(db, "SELECT * FROM history_messages") == before)
        // An older reader working in a different chat must not redact the only copy again.
        try await db.run("INSERT OR REPLACE INTO history_files(path,size,modified,complete,state) VALUES('elsewhere',0,0,1,NULL)")
        try await HistoryStore.prepare(db)
        #expect(try await db.run("SELECT 1 FROM history_mask_due").isEmpty)
        try await db.run("DELETE FROM history_files WHERE path='elsewhere'")
        // A later start does not touch it again.
        let later = try await start(m, ReaderRules.builtIn); _ = await later.index(deadline: 60, rest: 0, count: false)
        #expect(try await db.run("SELECT body FROM history_fts WHERE history_fts MATCH 'elm'").first?["body"]?.string == kept)
        try FileManager.default.moveItem(at: away, to: here)
        _ = await e.index(deadline: 60, rest: 0, count: false)
        #expect(try await e.pastGaps().isEmpty)
        #expect(try await db.run("SELECT body FROM history_fts WHERE history_fts MATCH 'elm'").first?["body"]?.string == Clean.masked(text))
        #expect(try await rows(db, "SELECT * FROM history_messages") == before)
    }

    @Test func upgradingBeforeVersionThreeAlsoChecksRawBodies() async throws {
        let m = try await UsageMac(), db = m.context.db, raw = "Elm --passphrase is mintfox"
        try m.write([PastSearchTests.chat("old", "Park", ["Draw the gate", raw])]); try await read(m.engine)
        try #require(try await db.changes("UPDATE history_fts SET body=? WHERE body=?", [.text(raw), .text(Clean.masked(raw))]) == 1)
        try await db.set("history_version", "2")
        let e = try await start(m, ReaderRules.builtIn)
        #expect(try await e.search("mintfox", limit: 5).isEmpty)
        #expect(try await e.search("elm", limit: 5).first?.snippet == Clean.masked(raw))
        #expect(try await number(db, "history_files WHERE complete=0 AND state IS NULL") == 1)
    }

    @Test func coverageAndMasking() async throws {
        let all = ReaderRules.builtIn, mask = try #require(all.first { $0.name == "mask" })
        // Clean.masked decides for every provider's words, saved copies too. A provider that another rule knows and mask does not
        // would be passed over when mask is raised, and its copies would keep what the older rule left in.
        #expect(Set(["claude", "codex", "antigravity", "t3"]).isSubset(of: mask.providers))
        let known = Set(all.filter { $0.uses(.search) || $0.uses(.copies) }.flatMap(\.providers))
        #expect(mask.providers == known && known == Set(Provider.allCases.map(\.rawValue) + ["t3"]))
        #expect(mask.plain && mask.packed && mask.copies)
        #expect(mask.readers == [.search])
        for reader in RuleQueue.allCases {
            for tool in Provider.allCases.map(\.rawValue) + (reader == .copies ? ["t3"] : []) {
                let rules = all.filter { $0.uses(reader) && $0.providers.contains(tool) }
                let plain = rules.contains { $0.plain }, packed = rules.contains { $0.packed }
                #expect(plain && (packed || reader == .copies))
            }
        }
        let database = all.contains { $0.uses(.tokens) && $0.providers.contains("antigravity") && $0.database }
        #expect(database)
        let names = Set(all.map(\.name)), others = all.flatMap(\.with)
        #expect(names.count == all.count && names.isSuperset(of: others))
        let m = try await UsageMac(), db = m.context.db; _ = try await mixed(m)
        try await db.run("INSERT INTO usage_file VALUES('/away/pond.db',1,2,?)", [.blob(Data("{}".utf8))])
        // The pattern of keys decides for the words and for the labels beside the counts. Either rule reaches all of both.
        for name in ["labels", "mask"] {
            _ = try await start(m, raised(name))
            #expect(try await number(db, "history_files WHERE complete=0 AND state IS NULL") == 5)
            #expect(try await number(db, "copies_indexed WHERE version LIKE '~%'") == 4)
            #expect(try await number(db, "usage_file WHERE size=-2 AND mark IS NULL") == 6)
            try await db.run("UPDATE usage_file SET size=1,mark=? WHERE path LIKE '%.db'", [.blob(Data("{}".utf8))])
            try await read(start(m, raised(name)), copies: true)
            try await db.run("UPDATE usage_file SET size=1,mark=? WHERE path LIKE '%.db'", [.blob(Data("{}".utf8))])
        }
        try await db.run("DELETE FROM usage_file WHERE path LIKE '%.db'")
        let unpack = raised("mask").map { r in var r = r; if r.name == "unpack" { r.version = 2 }; return r }
        _ = try await start(m, unpack)
        for q in ["history_files WHERE state IS NULL", "usage_file WHERE mark IS NULL"] {
            #expect(try await number(db, q) == 2)
            #expect(try await number(db, q + " AND path GLOB '*.zst'") == 2)
        }
        #expect(try await number(db, "copies_indexed WHERE version LIKE '~%'") == 0)
    }

    @Test func unknownAndUnclaimedFiles() async throws {
        let f = try Fixture(), db = f.context.db; try await f.engine.prepare()
        for (path, mark) in [("a.db", "{}"), ("b.jsonl", "bad"), ("c.jsonl", "codex"), ("d.zst", "codex"), ("e.jsonl", "future")] {
            let body = mark == "bad" ? mark : #"{"state":{"tool":"\#(mark)"}}"#
            try await db.run("INSERT INTO usage_file VALUES(?,1,2,?)", [.text(path), .blob(Data(body.utf8))])
        }
        var rules = raised("claude.tokens")
        for i in rules.indices { rules[i].packed = false }
        try await ReaderRules.$table.withValue(rules) { try await UsageStore(db: db).prepare() }
        let marked = try await db.run("SELECT path FROM usage_file WHERE size=-2 ORDER BY path").compactMap { $0["path"]?.string }
        #expect(marked == ["b.jsonl", "d.zst", "e.jsonl"])
        try await ReaderRules.$table.withValue(raised("antigravity.db")) { try await UsageStore(db: db).prepare() }
        #expect(try await number(db, "usage_file WHERE path='a.db' AND size=-2") == 1)
    }

    @Test func theDatabaseBesideAChatIsReadByBothReaders() async throws {
        let m = try await UsageMac(), db = m.context.db; _ = try await mixed(m)
        _ = try await start(m, raised("antigravity.db"))
        for q in ["history_files WHERE state IS NULL", "usage_file WHERE mark IS NULL"] {
            #expect(try await number(db, q) == 1)
            #expect(try await number(db, q + " AND path LIKE '%/pond/%'") == 1)
        }
    }

    @Test func aNewRuleStartsAtTwo() async throws {
        let m = try await UsageMac(), db = m.context.db; _ = try await mixed(m)
        // Split off at 1 it reads nothing again, and taken out at 1 neither. One for something newly found has to start at 2.
        var found = ReaderRule(name: "found", readers: [.search, .tokens], providers: ["codex"], copies: true)
        let marks = ["history_files WHERE state IS NULL", "usage_file WHERE mark IS NULL", "copies_indexed WHERE version LIKE '~%'"]
        for rules in [ReaderRules.builtIn + [found], ReaderRules.builtIn] {
            _ = try await start(m, rules)
            for q in marks + ["reader_rule", "reader_file"] { #expect(try await number(db, q) == 0) }
        }
        found.version = 2; _ = try await start(m, ReaderRules.builtIn + [found])
        #expect(try await number(db, marks[0]) == 2)
        #expect(try await number(db, marks[1]) == 2)
        #expect(try await number(db, marks[2]) == 1)
    }

    @Test func nothingSaysHowACopyWasPacked() async throws {
        let m = try await UsageMac(), db = m.context.db; _ = try await mixed(m)
        let frames = ReaderRule(name: "frames", version: 2, readers: [.search], providers: ["codex"], plain: false, copies: true)
        _ = try await start(m, ReaderRules.builtIn + [frames])
        let copies = try await db.run("SELECT version FROM copies_indexed WHERE version LIKE '~%'").compactMap { $0["version"]?.string }
        #expect(copies == ["~codex"])
        #expect(try await number(db, "history_files WHERE state IS NULL") == 1)
        #expect(try await number(db, "history_files WHERE state IS NULL AND path LIKE '%/d.jsonl.zst'") == 1)
    }

    @Test func aProgramNotesOnlyItsOwnVersions() async throws {
        let m = try await UsageMac(), db = m.context.db, file = m.folder.appending(path: "db.sqlite").path
        try m.write([codex]); try await read(m.engine)
        // Another program raises a rule while this one still reads by the version before.
        let rules = raised("lines"), before = try await start(m, ReaderRules.builtIn)
        _ = try await start(m, rules, db: try Database(path: file))
        try await read(before)
        for q in ["history_files WHERE state IS NULL", "usage_file WHERE mark IS NULL", "reader_file"] { #expect(try await number(db, q) == 0) }
        let next = try await start(m, rules, db: try Database(path: file))
        for q in ["history_files WHERE state IS NULL", "usage_file WHERE mark IS NULL"] { #expect(try await number(db, q) == 1) }
        try await read(next)
        #expect(try await number(db, "reader_file WHERE rule='lines' AND version=2") == 2)
    }

    @Test func shadowedChatUsesTheMarkBeforeItGoes() async throws {
        let m = try await UsageMac(), db = m.context.db
        try m.write([codex]); try m.write([codex], "b.jsonl"); try await read(m.engine)
        let rules = raised("claude.words").map { r in var r = r; if r.name == "codex.tokens" { r.version = 2 }; return r }
        let e = try await start(m, rules)
        #expect(try await number(db, "history_files WHERE state IS NULL") == 0)
        #expect(try await number(db, "usage_file WHERE mark IS NULL") == 2)
        try await read(e)
        let next = try await start(m, rules)
        #expect(try await number(db, "history_files WHERE state IS NULL") == 0)
        try await read(next); #expect(await next.usageCounter().bytesRead == 0)
    }

    @Test func firstStartAndAnOrdinarySave() async throws {
        let m = try await UsageMac(), db = m.context.db
        try m.write([reply("one", time)]); try await read(m.engine)
        let old = try await ids(db, "history_files")
        for t in ["reader_file", "reader_rule"] { try await db.run("DROP TABLE " + t) }
        var extra = ReaderRule(name: "new", readers: [.tokens], providers: ["claude"])
        let e = try await start(m, ReaderRules.builtIn + [extra])
        #expect(try await number(db, "usage_file WHERE mark IS NULL") == 0)
        #expect(try await number(db, "history_files WHERE state IS NULL") == 0)
        try await read(e); #expect(await e.usageCounter().bytesRead == 0)
        #expect(try await ids(db, "history_files") == old)
        try m.write([codex], "b.jsonl"); try await read(e)
        for t in ["reader_file", "reader_rule"] { #expect(try await number(db, t) == 0) }
        extra.version = 2; _ = try await start(m, ReaderRules.builtIn + [extra])
        #expect(try await number(db, "usage_file WHERE size=-2") == 1)
        #expect(try await number(db, "usage_file WHERE size=-2 AND path LIKE '%/a.jsonl'") == 1)
    }

    @Test func newestFirstInTheUsualNumberOfRounds() async throws {
        let n = max(1, ProcessInfo.processInfo.environment["RULES_FILES"].flatMap(Int.init) ?? 300), limit = 41
        func rounds(_ old: Bool) async throws -> Int {
            let m = try await UsageMac(), db = m.context.db
            for i in 0..<n {
                let name = "chat-\(i).jsonl"
                try m.write([reply("\(i)", time, session: "s\(i)")], name); try m.date(name, at(time).addingTimeInterval(Double(i)))
            }
            try await m.count()
            if old { try await db.set("usage_version", "3") }
            let e = try await start(m, old ? ReaderRules.builtIn : raised("claude.tokens")), c = await e.usageCounter()
            #expect(try await number(db, "usage_file WHERE size=-2") == n)
            let roots = await e.countedRoots()
            for round in 1...(n / limit + 3) {
                let more = try await c.count(roots, until: .infinity, rest: 0, atMost: limit, past: false)
                let left = max(0, n - round * limit), cover = try await c.coverage()
                #expect(cover.files == n && cover.filesLeft == left)
                let paths = try await db.run("SELECT path FROM usage_file WHERE size<0 ORDER BY modified").compactMap { $0["path"]?.string }
                #expect(paths == (0..<left).map { m.chats.appending(path: "chat-\($0).jsonl").path })
                if !more { #expect(left == 0); return round }
            }
            Issue.record("The queue never ended."); return n
        }
        let before = try await rounds(true)
        #expect(try await rounds(false) <= before + 1)
    }

    @Test func anOlderReaderReplacedTheSameRows() async throws {
        let m = try await UsageMac(), db = m.context.db, rules = raised("labels")
        _ = try await mixed(m); try await read(start(m, rules), copies: true)
        for t in ["usage_file", "history_files"] {
            try await db.run("INSERT OR REPLACE INTO \(t) SELECT * FROM \(t) WHERE path LIKE '%/a.jsonl'")
        }
        try await db.run("INSERT OR REPLACE INTO copies_indexed SELECT * FROM copies_indexed WHERE version='t3'")
        try await db.run("INSERT OR REPLACE INTO usage_file SELECT path,-1,modified,mark FROM usage_file WHERE path LIKE '%/c.jsonl'")
        try await db.run("INSERT OR REPLACE INTO history_files SELECT path,size,modified,0,state FROM history_files WHERE path LIKE '%/c.jsonl'")
        // A clear edits marks in place. Only one of them is then read again by the old reader.
        try await db.run("UPDATE usage_file SET mark=CAST(json_set(CAST(mark AS TEXT),'$.cleared',json('true')) AS BLOB)")
        try await db.run("INSERT OR REPLACE INTO usage_file SELECT * FROM usage_file WHERE path LIKE '%/b.jsonl.zst'")
        let e = try await start(m, rules)
        for (q, names) in [("usage_file WHERE mark IS NULL", ["a.jsonl","b.jsonl.zst","c.jsonl"]), ("history_files WHERE state IS NULL", ["a.jsonl","c.jsonl"])] {
            let paths = try await db.run("SELECT path FROM " + q + " ORDER BY path").compactMap { $0["path"]?.string }
            #expect(paths == names.map { m.chats.appending(path: $0).path })
        }
        #expect(try await number(db, "copies_indexed WHERE version LIKE '~%'") == 1)
        #expect(try await number(db, "copies_indexed WHERE version='~t3'") == 1)
        #expect(try await number(db, "reader_file") == 8)
        try await read(e, copies: true)
        let before = try await rows(db, "SELECT * FROM reader_file")
        _ = try await start(m, rules)
        #expect(before.count == 14)
        #expect(try await rows(db, "SELECT * FROM reader_file") == before)
    }

    @Test func prepareAndSaveAreAllOrNothing() async throws {
        let m = try await UsageMac(), db = m.context.db
        try m.write([reply("first", time)]); try await read(m.engine)
        try await read(start(m, raised("labels")))
        let queries = ["reader_rule", "reader_file", "history_files", "usage_file", "kv WHERE k IN ('usage_coverage','history_read_once')"]
        var before: [[String]] = []
        for q in queries { before.append(try await rows(db, "SELECT * FROM " + q)) }
        try await db.run("CREATE TEMP TRIGGER stop BEFORE UPDATE OF size ON usage_file BEGIN SELECT raise(ABORT,'stop'); END")
        await #expect(throws: Database.SQLError.self) { _ = try await start(m, raised("labels", 3)) }
        for (i, q) in queries.enumerated() { #expect(try await rows(db, "SELECT * FROM " + q) == before[i]) }
        try await db.run("DROP TRIGGER stop")
        let e = try await start(m, raised("labels", 3)), c = await e.usageCounter(), roots = await e.countedRoots()
        #expect(try await number(db, "reader_rule WHERE version=3") == 3)
        #expect(try await number(db, "reader_file") == 0)
        try await db.run("CREATE TEMP TRIGGER stop AFTER INSERT ON reader_file BEGIN SELECT raise(ABORT,'stop'); END")
        await #expect(throws: Database.SQLError.self) { _ = try await c.count(roots, until: .infinity, rest: 0) }
        #expect(try await number(db, "reader_file") == 0)
        #expect(try await number(db, "usage_file WHERE size=-2") == 1)
        try await db.run("DROP TRIGGER stop"); try await read(e)
        #expect(try await number(db, "reader_file WHERE version=3") == 2)
        let back = try await start(m, ReaderRules.builtIn)
        #expect(try await number(db, "usage_file WHERE size=-2") == 1)
        #expect(try await number(db, "history_files WHERE state IS NULL") == 1)
        try await read(back)
        for t in ["reader_file", "reader_rule"] { #expect(try await number(db, t) == 0) }
        try await db.run("INSERT INTO reader_rule VALUES('tokens','future',5)")
        try await db.run("INSERT INTO reader_file SELECT 'tokens',path,'future',5,'old' FROM usage_file")
        _ = try await start(m, ReaderRules.builtIn)
        #expect(try await number(db, "usage_file WHERE size=-2") == 1)
        for t in ["reader_file", "reader_rule"] { #expect(try await number(db, t) == 0) }
    }

    @Test func aRestartKeepsFinishedAndPartialWork() async throws {
        let m = try await UsageMac(), db = m.context.db, rules = raised("claude.tokens")
        let padding = String(repeating: "{}" + String(repeating: " ", count: 4093) + "\n", count: 280)
        let long = reply("head", time) + "\n" + padding + reply("tail", time) + "\n"
        try m.write([long], end: ""); try m.date("a.jsonl", at(time))
        try m.write([reply("short", time)], "b.jsonl"); try m.date("b.jsonl", at(time).addingTimeInterval(30))
        try await m.count()
        let e = try await start(m, rules), c = await e.usageCounter(), roots = await e.countedRoots()
        #expect(try await c.count(roots, until: .infinity, rest: 0, atMost: 1))
        let middle = try await start(m, rules), partial = await middle.usageCounter()
        #expect(try await number(db, "usage_file WHERE size=-2") == 1)
        #expect(try await partial.count(roots, until: .infinity, rest: 0, atMostBytes: 1))
        let offset = try #require(try await db.run("SELECT json_extract(CAST(mark AS TEXT),'$.offset') n FROM usage_file WHERE size=-1").first?["n"]?.int)
        try #require(offset > 0 && offset < Int64(long.utf8.count))
        let done = try await ids(db, "usage_file WHERE size>=0")
        #expect(done.count == 1)
        let next = try await start(m, rules), counter = await next.usageCounter()
        #expect(try await number(db, "usage_file WHERE size=-2") == 0)
        _ = try await counter.count(roots, until: .infinity, rest: 0)
        #expect(await counter.bytesRead == Int64(long.utf8.count) - offset)
        #expect(try await ids(db, "usage_file WHERE path LIKE '%/b.jsonl'") == done)
        #expect(try await number(db, "usage_request") == 3)
    }

    @Test func replacementClearAndMissingFolders() async throws {
        let m = try await UsageMac(), db = m.context.db, rules = raised("labels")
        try m.write([said("oak"), reply("old", time)])
        let later = "2026-05-01T12:00:00Z"
        try m.write([reply("away", later, session: "away")], "drive/b.jsonl")
        try m.write([reply("gone", later, session: "gone")], "c.jsonl")
        try await read(m.engine)
        try m.write([said("birch"), reply("new", time), reply("later", later)])
        try await read(start(m, rules))
        #expect(try await number(db, "usage_request") == 5)
        try FileManager.default.moveItem(at: m.chats.appending(path: "drive"), to: m.folder.appending(path: "away"))
        try FileManager.default.removeItem(at: m.chats.appending(path: "c.jsonl"))
        let cutoff = at("2026-05-01T11:00:00Z").timeIntervalSince1970
        try await db.atomically { d in
            for group in ["tokens", "chats"] { try Cleared.set(group, [cutoff], d) }
            try d.run("DELETE FROM history_messages"); try d.run("DELETE FROM history_runs")
            for t in ["usage_copy", "usage_proof", "usage_request"] { try d.run("DELETE FROM \(t) WHERE key IN (SELECT key FROM usage_request WHERE at<=?)", [.real(cutoff)]) }
        }
        let newer = raised("labels", 3)
        try await read(start(m, newer))
        #expect(try await number(db, "usage_request") == 3)
        #expect(try await number(db, "usage_request WHERE at<=\(cutoff)") == 0)
        #expect(try await number(db, "history_messages WHERE at<=\(cutoff)") == 0)
        let next = try await start(m, newer)
        #expect(try await db.get(HistoryStore.readOnce) == "1")
        #expect(try await db.get("usage_coverage") != nil)
        #expect(try await number(db, "history_files WHERE state IS NULL AND complete=1") == 2)
        #expect(try await number(db, "reader_file") == 2)
        try await read(next); #expect(await next.usageCounter().bytesRead == 0)
        #expect(try await number(db, "usage_request") == 3)
    }
}
