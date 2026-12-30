import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Copies that were made earlier, with the drive here or away. The chats and words are made up.
private actor Shelf: CopyService {
    var text: [String: String] = [:], isAway = false, read: [String] = []
    func put(_ id: String, _ t: String) { text[id] = t }; func away(_ b: Bool) { isAway = b }
    func lines(_ v: String, _ line: @escaping @Sendable (Data) -> Void) async throws { guard !isAway, let t = text[v] else { throw Failure(.notMet, "Copy offline.") }; read.append(v); for l in t.split(separator: "\n") { line(Data(l.utf8)) } }
    func status() async -> CopiesStatus { CopiesStatus() }; func accept(_ why: String) async throws -> CopyJob { throw Failure(.failed, "") }; func run(_ why: String, progress: @escaping @Sendable (String) -> Void) async -> CopiesStatus { CopiesStatus() }
    func stop() async {}; func look() async -> Bool { !isAway }; func check(_ p: StorageRoot) async throws {}; func leave() async throws -> CopiesStatus { CopiesStatus() }; func restore(_ v: String, to: URL) async throws -> URL { to }
    func deleteExpired() async throws -> Int { 0 }; func week(_ s: DateInterval) async throws -> HistoryWeek { throw Failure(.failed, "") }
}
@Suite struct CopiesSearchTests {
    private let day = Date(timeIntervalSince1970: 1_735_689_600)       // 1 January 2025, UTC
    private func copy(_ f: Fixture, _ id: String, chat: String, mac: String = "mini", provider: String = "claude", kind: String = "chats", title: String = "A chat", at: Double, sequence: Int64? = nil, damaged: Bool = false, waiting: Bool = false) async throws {
        try await HistoryTables.prepare(f.context.db); let t = day.timeIntervalSince1970 + at
        let record = sequence.map { "{\"sequence\":\($0)}" } ?? "{}"
        try await f.context.db.run("INSERT INTO copies_version(id,place,mac,provider,kind,key,chat,title,project,started,last,copied,checked,waiting,bytes,damaged,record) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            [.text(id), .text("ssd"), .text(mac), .text(provider), .text(kind), .text("\(provider)/chat/\(chat)"), .text(chat), .text(title), .text("Park"), .real(t), .real(t + 60), .real(t + 100), .real(t + 100), .int(waiting ? 1 : 0), .int(10), .int(damaged ? 1 : 0), .text(record)])
    }
    private func ids(_ f: Fixture, _ q: CopySearch, here: Set<String> = []) async throws -> [String] { try await f.engine.find(copies: q, here: here, titles: ["ssd": "SSD"]).items.map(\.id) }

    /// From another Mac, or gone from this one: found by its words with the drive away.
    @Test func aChatThatIsOnlyInTheCopies() async throws {
        let f = try Fixture(), s = Shelf(); try await copy(f, "v_1", chat: "gone", title: "Orchard", at: 0); try await copy(f, "v_2", chat: "gone", title: "Orchard", at: 7200); await s.put("v_2", prompt + assistant(6))
        let q = CopySearch(words: "waterfall"); let before = try await f.engine.find(copies: q, here: [], titles: [:]); #expect(before.items.isEmpty && !before.complete && before.note == "Index incomplete. More results may appear.")
        #expect(await f.engine.index(copies: s, deadline: 20)); await s.away(true); #expect(await f.engine.index(copies: s, deadline: 20)); #expect(await s.read == ["v_2"], "the newest one, once")
        let r = try await f.engine.find(copies: q, here: [], titles: ["ssd": "SSD"]), i = try #require(r.items.first); #expect(r.complete && r.items.count == 1 && i.id == "v_2" && i.versions.map(\.id) == ["v_2", "v_1"] && !i.here && i.place == "SSD" && i.mac == "mini" && i.snippet?.contains("waterfall") == true)
        #expect(try await ids(f, CopySearch(words: "privateThought")).isEmpty); #expect(try await ids(f, CopySearch(words: "orchard 100%_")).isEmpty)
    }
    @Test func theNewestSaveWinsWhenTheClockGoesBack() async throws {
        let f = try Fixture(), s = Shelf()
        try await copy(f, "v_2", chat: "a", title: "Sunset", at: 10800)
        try await copy(f, "v_1", chat: "a", title: "Sunset", at: 9000)
        try await copy(f, "v_3", chat: "a", title: "Sunset", at: 7200, sequence: 9)
        try await copy(f, "v_4", chat: "a", title: "Dawn", at: 0, sequence: 10)
        await s.put("v_4", prompt + assistant(6))
        #expect(await f.engine.index(copies: s, deadline: 20))
        #expect(await s.read == ["v_4"])
        let found = try await f.engine.find(copies: CopySearch(), here: [], titles: [:])
        let chat = try #require(found.items.first)
        #expect(chat.id == "v_4" && chat.title == "Dawn" && chat.versions.map(\.id) == ["v_4", "v_3", "v_2", "v_1"])
        #expect(try await ids(f, CopySearch(words: "waterfall")) == ["v_4"])
        #expect(try await ids(f, CopySearch(words: "sunset")) == ["v_3"])
    }
    /// What was said in T3 Code is only in its database, so it is always found through its copy.
    @Test func aChatOfT3Code() async throws {
        let f = try Fixture(), s = Shelf(); try await copy(f, "v_1", chat: "t", provider: "codex", kind: "t3", title: "Barn", at: 0)
        await s.put("v_1", #"{"id":"m1","role":"user","text":"paint it blue","timestamp":"2025-01-01T00:00:00.000Z","type":"t3_message"}"# + "\n" + #"{"id":"m2","role":"assistant","text":"cobalt then","timestamp":"2025-01-01T00:00:01.000Z","type":"t3_message"}"# + "\n" + #"{"id":"m3","left_out":"text that could not be read","role":"user","type":"t3_message"}"#)
        #expect(await f.engine.index(copies: s, deadline: 20)); for w in ["blue", "cobalt"] { #expect(try await ids(f, CopySearch(words: w)) == ["v_1"]) }; #expect(try await ids(f, CopySearch(words: "could")).isEmpty)
    }
    @Test func readingAnOlderCopyCannotPutAnAmbiguousValueBackInSearch() async throws {
        let f = try Fixture(), s = Shelf()
        for version in [2, 3] {
            let id = "v_\(version)"
            try await copy(f, id, chat: id, provider: "codex", kind: "t3", at: 0)
            try await f.context.db.run("UPDATE copies_version SET record=json_set(record,'$.rules',?) WHERE id=?", [.int(Int64(version)), .text(id)])
            let line = version == 2 ? "Meadow Authorization: Basic [removed] CopperFox7 end token=[removed] MossFox7" : "Oak token=[removed]\n\nTulips"
            let json = try JSONSerialization.data(withJSONObject: ["id": "m", "role": "user", "text": line, "timestamp": "2025-01-01T00:00:00Z"])
            await s.put(id, String(decoding: json, as: UTF8.self))
        }
        try #require(await f.engine.index(copies: s, deadline: 20))
        for word in ["copperfox7", "mossfox7"] { #expect(try await ids(f, CopySearch(words: word)).isEmpty) }
        #expect(try await ids(f, CopySearch(words: "meadow")) == ["v_2"])
        #expect(try await ids(f, CopySearch(words: "tulips")) == ["v_3"])
    }

    @Test func anOlderReaderCanBeTheFirstToIndexASavedCopy() async throws {
        let f = try Fixture(), db = f.context.db, s = Shelf()
        try await copy(f, "v_1", chat: "one", provider: "codex", kind: "t3", at: 0)
        await s.put("v_1", #"{"id":"m","role":"user","text":"Meadow","timestamp":"2025-01-01T00:00:00Z"}"#)
        try #require(await f.engine.index(copies: s, deadline: 20))
        try await db.run("DROP TRIGGER copies_indexed_mask")
        try await db.run("UPDATE copies_fts SET body='Meadow basic bearer LampFox9'")
        try await HistoryStore.prepare(db)
        #expect(try await ids(f, CopySearch(words: "lampfox9")).isEmpty)
        #expect(try await ids(f, CopySearch(words: "meadow")) == ["v_1"])
        #expect(try await db.get("history_mask") == "4")
    }

    @Test func upgradingBothIndexesIsAtomicAndWaitsOnlyForTheAffectedCopy() async throws {
        let f = try Fixture(), db = f.context.db, s = Shelf()
        let first = "Oak 日本 Basic Bearer CopperFox7", other = "Clover 日本 basic bearer MossFox7"
        try f.write(PastSearchTests.chat("local", "Park", ["Local meadow", first]))
        _ = await f.index()
        for (id, text) in [("v_1", first), ("v_2", other)] {
            try await copy(f, id, chat: id, provider: "codex", kind: "t3", at: 0)
            await s.put(id, #"{"id":"m","role":"user","text":"\#(text)","timestamp":"2025-01-01T00:00:00Z"}"#)
        }
        try #require(await f.engine.index(copies: s, deadline: 20))
        let wanted = try await ids(f, CopySearch(words: "clover"))
        try #require(wanted == ["v_2"])
        for index in [WordIndex.history, .copies] {
            for raw in [first, other] {
                try await db.run("UPDATE \(index.name)_fts SET body=? WHERE body=?", [.text(Clean.masked(raw, classes: [.all, .once])), .text(Clean.masked(raw))])
            }
            try await db.run("INSERT INTO \(index.name)_words_due SELECT seq FROM \(index.rows)")
            try #require(try await index.work(db, until: .infinity, rest: 0))
        }
        #expect(try await db.get("history_mask") == "4")
        try await db.run("INSERT OR REPLACE INTO copies_indexed SELECT * FROM copies_indexed")
        try await db.run("INSERT OR REPLACE INTO history_files SELECT * FROM history_files")
        #expect(try await db.run("SELECT 1 FROM history_mask_due").count == 3)
        await s.away(true)
        try await db.run("CREATE TEMP TRIGGER stop_mask BEFORE DELETE ON history_mask_due BEGIN SELECT raise(ABORT,'interrupted'); END")
        await #expect(throws: Database.SQLError.self) { try await HistoryStore.prepare(db) }
        #expect(try await db.run("SELECT 1 FROM history_mask_due").count == 3)
        #expect(try await db.get(HistoryStore.readOnce) == "1")
        #expect(try await db.run("SELECT 1 FROM copies_indexed WHERE version LIKE '~%'").isEmpty)
        for table in ["history_fts", "history_words", "copies_fts", "copies_words"] {
            #expect(try await db.run("SELECT rowid FROM \(table) WHERE \(table) MATCH 'copperfox7'").count == 1)
        }
        try await db.run("DROP TRIGGER stop_mask")
        let e = HistoryEngine(f.context, roots: [f.directory], rest: 0)
        try await e.prepare()
        #expect(try await db.run("SELECT version FROM copies_indexed ORDER BY key").compactMap { $0["version"]?.string } == ["~v_1", "v_2"])
        #expect(try await db.run("SELECT seq FROM copies_text").count == 2)
        for table in ["history_fts", "history_words", "copies_fts", "copies_words"] {
            #expect(try await db.run("SELECT rowid FROM \(table) WHERE \(table) MATCH 'copperfox7 OR mossfox7'").isEmpty)
        }
        _ = await e.index(deadline: 60, rest: 0, count: false)
        #expect(await e.index(copies: s, deadline: 20) == false)
        let away = try await e.find(copies: CopySearch(words: "clover"), here: [], titles: [:])
        #expect(!away.complete && away.items.map(\.id) == wanted && away.items.first?.snippet == Clean.masked(other))
        // The affected one waits for its shelf. Until then its other words can be found, and its key cannot.
        #expect(try await e.find(copies: CopySearch(words: "oak"), here: [], titles: [:]).items.map(\.id) == ["v_1"])
        await s.away(false)
        let again = HistoryEngine(f.context, roots: [f.directory], rest: 0)
        try #require(await again.index(copies: s, deadline: 20))
        let back = try await again.find(copies: CopySearch(words: "oak"), here: [], titles: [:])
        #expect(back.complete && back.items.map(\.id) == ["v_1"] && back.items.first?.snippet == Clean.masked(first))
        let done = HistoryEngine(f.context, roots: [f.directory], rest: 0)
        #expect(await done.index(copies: s, deadline: 20))
        #expect(await s.read.sorted() == ["v_1", "v_1", "v_2"])
    }

    @Test func aDriveThatIsAwayLeavesItUnread() async throws {
        let f = try Fixture(), s = Shelf(); try await copy(f, "v_1", chat: "gone", at: 0); await s.put("v_1", prompt); await s.away(true); #expect(await f.engine.index(copies: s, deadline: 5) == false); #expect(try await f.engine.find(copies: CopySearch(words: "orchard"), here: [], titles: [:]).complete == false)
        await s.away(false); #expect(await f.engine.index(copies: s, deadline: 5)); #expect(try await ids(f, CopySearch(words: "orchard")) == ["v_1"])
    }
    /// A chat that is still here is not read a second time.
    @Test func aChatThatIsStillHereIsFoundByTheLiveIndex() async throws {
        let f = try Fixture(), s = Shelf(); try f.write(prompt + assistant(6)); #expect(await f.index() == 1); try await copy(f, "v_1", chat: "s", at: 3600); try await seen(f, "v_1"); #expect(await f.engine.index(copies: s, deadline: 5)); #expect(await s.read.isEmpty); #expect(try await ids(f, CopySearch(words: "waterfall")) == ["v_1"])
    }
    private func seen(_ f: Fixture, _ id: String) async throws { try await f.context.db.run("INSERT INTO copies_seen VALUES(?,'claude','chats','k','{}',2,?,NULL)", [.text(f.file.path), .text(id)]) }
    /// Words that came after the copy, or that another Mac's chat of the same ID never had, do not lead to it.
    @Test func whatIsFoundIsWhatTheCopySays() async throws {
        let f = try Fixture(), s = Shelf(); try f.write(prompt + assistant(6) + #"{"type":"user","uuid":"p9","sessionId":"s","timestamp":"2025-01-01T09:00:00Z","message":{"role":"user","content":"lilac"}}"# + "\n"); #expect(await f.index() == 1)
        try await copy(f, "v_1", chat: "s", title: "oak", at: 3600); try await seen(f, "v_1"); try await copy(f, "v_2", chat: "s", mac: "air", title: "oak", at: 3600); try await copy(f, "v_3", chat: "s", kind: "file-history", title: "lilac.txt", at: 7200); await s.put("v_2", #"{"type":"user","uuid":"q","sessionId":"s","timestamp":"2025-01-01T00:05:00Z","message":{"role":"user","content":"birch"}}"#)
        let first = try await f.engine.find(copies: CopySearch(words: "birch"), here: [], titles: [:]); #expect(first.items.isEmpty && !first.complete, "not read yet, and that is said"); #expect(await f.engine.index(copies: s, deadline: 20)); #expect(await s.read == ["v_2"])
        #expect(try await ids(f, CopySearch(words: "lilac")).isEmpty); #expect(try await ids(f, CopySearch(words: "waterfall")) == ["v_1"]); #expect(try await ids(f, CopySearch(words: "birch")) == ["v_2"]); #expect(Set(try await ids(f, CopySearch(words: "oak"))) == ["v_1", "v_2"])
        // The original lost something since. Then only the copy itself can say what is in it.
        try await f.context.db.run("INSERT INTO copies_short SELECT key,id FROM copies_version WHERE id='v_1'"); #expect(try await f.engine.find(copies: CopySearch(words: "waterfall"), here: [], titles: [:]).complete == false); await s.put("v_1", prompt); #expect(await f.engine.index(copies: s, deadline: 20)); #expect(try await ids(f, CopySearch(words: "waterfall")).isEmpty); #expect(try await ids(f, CopySearch(words: "orchard")) == ["v_1"])
    }
    /// A match on an older version leads to that version, and one version in two folders is one.
    @Test func theVersionThatFitsIsGiven() async throws {
        let f = try Fixture(); try await copy(f, "v_1", chat: "a", title: "Sunset grade", at: 0); try await copy(f, "v_2", chat: "a", title: "Renamed", at: 7200); try await f.context.db.run("INSERT INTO copies_version SELECT id,'nas',mac,provider,kind,key,chat,title,project,started,last,copied,checked,waiting,bytes,damaged,record FROM copies_version")
        let i = try #require(try await f.engine.find(copies: CopySearch(words: "sunset"), here: ["nas"], titles: ["nas": "NAS"]).items.first); #expect(i.id == "v_1" && i.title == "Sunset grade" && i.place == "NAS" && i.here && i.versions.map(\.id) == ["v_2", "v_1"], "\(i)"); #expect(try await ids(f, CopySearch(words: "renamed")) == ["v_2"])
    }
    /// A chat too long to read all of is not passed off as read.
    @Test func aChatThatWasCutIsSaid() async throws {
        let f = try Fixture(), s = Shelf(); try await copy(f, "v_1", chat: "a", at: 0); await s.put("v_1", prompt + "\n" + String(repeating: "x", count: 17 << 20)); #expect(await f.engine.index(copies: s, deadline: 30)); let r = try await f.engine.find(copies: CopySearch(words: "orchard"), here: [], titles: [:]); #expect(r.items.count == 1 && !r.complete)
    }
    @Test func byProviderMacDayAndTitle() async throws {
        let f = try Fixture(); try await copy(f, "v_1", chat: "a", title: "Repair audio drift", at: 0); try await copy(f, "v_2", chat: "b", mac: "air", provider: "codex", title: "Orchard map", at: 2 * 86400); try await copy(f, "v_3", chat: "c", title: "Rotten", at: 86400, damaged: true); try await copy(f, "v_4", chat: "d", kind: "plans", title: "plan.md", at: 3 * 86400); try await copy(f, "v_5", chat: "e", title: "Waiting", at: 4 * 86400, waiting: true)
        #expect(try await ids(f, CopySearch()) == ["v_2", "v_1"], "only chats, and only when they were checked"); #expect(try await ids(f, CopySearch(provider: "codex")) == ["v_2"]); #expect(try await ids(f, CopySearch(mac: "AIR")) == ["v_2"]); #expect(try await ids(f, CopySearch(day: DateInterval(start: day, duration: 86400))) == ["v_1"])
        #expect(try await ids(f, CopySearch(words: "audio drift")) == ["v_1"]); for w in ["plan", "waiting", "rotten"] { #expect(try await ids(f, CopySearch(words: w)).isEmpty) }; #expect(try await ids(f, CopySearch(limit: 1)) == ["v_2"])
        let all = try await f.engine.find(copies: CopySearch(), here: [], titles: [:]).items; #expect(all.map(\.here) == [false, false]); #expect(try await f.engine.find(copies: CopySearch(), here: ["ssd"], titles: [:]).items.allSatisfy(\.here))
    }
}
