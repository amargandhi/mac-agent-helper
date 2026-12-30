import Foundation
import SQLite3
import HelperCore
import Testing
@testable import HistoryKit

/// Finding a chat by a word somebody typed, in any language, without knowing how it is kept.
struct LanguageSearchTests {
    static func fill(_ f: Fixture, _ chats: [(String, String)]) async throws {
        for (id, t) in chats { try f.write(PastSearchTests.chat(id, "Park", [t]), to: f.directory.appending(path: "\(id).jsonl")) }
        #expect(await f.index() == chats.count)
    }
    static let said: [(id: String, text: String)] = [
        ("zh", "昨天的内存泄漏已经修复了。"), ("zhOld", "記憶體之外，內存洩漏也要看。"), ("mixed", "请看Hub.swift的内存泄漏问题"), ("cat", "我的猫在睡觉"), ("trap", "今天天气很好"),
        ("ja", "昨日のメモリリークはまだ直っていません"), ("jaHalf", "ﾒﾓﾘﾘｰｸを確認"), ("jaFind", "全文検索の速度を改善"), ("jaServer", "サーバを再起動した"),
        ("ko", "메모리를 많이 쓰고 누수가 있어요"), ("koParts", "메모리누수 확인".decomposedStringWithCanonicalMapping), ("th", "เมื่อวานเราพูดถึงหน่วยความจำแล้ว"), ("ar", "تحدثنا عن الذاكرة أمس"), ("arMarks", "ذَاكِرَة الجهاز"), ("he", "דיברנו על הזיכרון"), ("hePoints", "זִיכָּרוֹן פנוי"), ("hi", "कल मेमोरी की बात हुई"),
        ("ru", "Нашли утечку в кэше"), ("pl", "Brakuje pamięci na dysku"), ("de", "Das Arbeitsspeicherleck an der Straße"), ("tr", "İSTANBUL ışık"), ("vi", "Bộ nhớ bị đầy"), ("fr", "Une défaillance du réseau"), ("emoji", "Shipped 🚀 by 👩🏽‍💻"), ("words", "Arbeitsspeicher verbraucht Reservoir Bildschirm Fernsprecher Plattentausch"), ("en", "The signed build of parseHubState failed")]
    static let asks: [(String, Set<String>)] = [
        ("内存泄漏", ["zh", "zhOld", "mixed"]), ("内存", ["zh", "zhOld", "mixed"]), ("內存洩漏", ["zh", "zhOld", "mixed"]), ("存", ["zh", "zhOld", "mixed"]), ("猫", ["cat"]), ("貓", ["cat"]), ("觉", ["cat"]), ("Hub.swift 内存泄漏", ["mixed"]), ("hub.swift", ["mixed"]), ("ＨＵＢ", ["mixed"]), ("泄漏修复", ["zh"]),
        ("メモリ", ["ja", "jaHalf"]), ("ﾒﾓﾘ", ["ja", "jaHalf"]), ("めもり", ["ja", "jaHalf"]), ("検索", ["jaFind"]), ("サーバー", ["jaServer"]), ("全文検索", ["jaFind"]),
        ("메모리", ["ko", "koParts"]), ("누수", ["ko", "koParts"]), ("หน่วยความจำ", ["th"]), ("ความจำ", ["th"]), ("ذاكرة", ["ar", "arMarks"]), ("זיכרון", ["he", "hePoints"]), ("मेमोरी", ["hi"]),
        ("утечка", ["ru"]), ("УТЕЧКУ", ["ru"]), ("pamięć", ["pl"]), ("pamieci", ["pl"]), ("Speicherleck", ["de"]), ("strasse", ["de"]), ("istanbul", ["tr"]), ("IŞIK", ["tr"]), ("bo nho", ["vi"]), ("bộ nhớ", ["vi"]), ("DEFAILLANCE", ["fr"]), ("🚀", ["emoji"]), ("👩‍💻", ["emoji"]), ("🚀 shipped", ["emoji"]), ("🚀 build", []),
        ("signed", ["en"]), ("signing", []), ("parsehubstate", ["en"]), ("Hub", ["mixed"]), ("ＡＲＢＥＩＴＳＳＰＥＩＣＨＥＲＬＥＣＫ", ["de"]), ("peicher brauch eservoir ildsch", ["words"]), ("天汽", []), ("内漏", [])]
    @Test func aWordThatWasTypedIsFoundInEveryLanguage() async throws {
        let f = try Fixture(); try await Self.fill(f, Self.said)
        for (q, want) in Self.asks {
            let ids = Set(try await f.find(q).map(\.id)); var got: Set<String> = []
            for i in ids { got.formUnion(try await f.context.db.run("SELECT run FROM history_messages WHERE seq=?", [.int(Int64(i.dropFirst(8))!)]).compactMap { $0["run"]?.string }) }
            #expect(got == want, "\(q): \(got.sorted())")
        }
        #expect(try await f.context.db.run("SELECT body FROM history_fts JOIN history_messages ON seq=history_fts.rowid WHERE run='zhOld'").first?["body"]?.string == "記憶體之外，內存洩漏也要看。", "what was said is never changed")
        // Plain English is in the first index only, so a second one costs nothing for it.
        #expect(try await f.context.db.run("SELECT id FROM history_words_docsize WHERE id=(SELECT seq FROM history_messages WHERE run='en')").isEmpty)
    }
    @Test func askedBeforeInAnotherForm() async throws {
        let f = try Fixture(); try await Self.fill(f, Self.said)
        for (q, want) in [("修复 Hub.swift 内存泄漏", "mixed"), ("之前有没有修过內存洩漏的問題嗎", "zh"), ("メモリリークを直したことはありますか", "ja"), ("ﾒﾓﾘﾘｰｸは直りましたか", "ja"), ("메모리 누수를 고쳤나요", "ko"), ("Мы исправили утечки?", "ru"), ("signing the build fails", "en"), ("brak pamięć", "pl"), ("หน่วยความจำรั่วหรือไม่", "th")] as [(String, String)] {
            let a = try await f.engine.past(q, project: nil, skip: nil, limit: 3); #expect(a.contains { $0.run == want }, "\(q): \(HistoryEngine.stems(q)) \(a.map(\.run))")
        }
        #expect(try await f.engine.past("修复 Hub.swift 内存泄漏", project: nil, skip: nil, limit: 3).first?.run == "mixed")
        #expect(HistoryEngine.stems("How do we fix the signing of builds, before it fails?") == ["fix", "sign", "build", "fail"])
    }
    @Test func anExcerptIsCutAtWholeSignsAndMarksTheRightPlace() throws {
        let long = String(repeating: "这里先说了很多别的事情。", count: 40) + "后来发现👩🏽‍💻內存洩漏在Hub.swift里，" + String(repeating: "然后又说了很多别的事情。", count: 40)
        let e = SearchText.excerpt(long, ["内存泄漏"]); #expect(e.contains("內存洩漏在Hub.swift里") && e.count < 80 && e.hasPrefix(" … ") && e.hasSuffix(" … "), "\(e)"); #expect(!e.contains("\u{FFFD}"))
        for (q, text, want) in [("内存泄漏", "看內存洩漏吧", ["內存洩漏"]), ("存", "看內存洩漏吧，存", ["存", "存"]), ("めもり", "空きﾒﾓﾘです", ["ﾒﾓﾘ"]), ("がい", "ｶﾞｲﾄﾞ", ["ｶﾞｲ"]), ("defaillance", "Une défaillance.", ["défaillance"]), ("🚀", "a 🚀🚀 b", ["🚀", "🚀"]), ("ความจำ", "หน่วยความจำรั่ว", ["ความจำ"]), ("ذاكرة", "ذَاكِرَة", ["ذَاكِرَة"]), ("hub swift", "Hub.swift的", ["Hub", "swift"])] as [(String, String, [String])] {
            #expect(SearchText.marks(q, in: text).map { String(text[$0]) } == want, "\(q)")
        }
    }
    /// A store as today's version left it: no second index. An older version opens it afterwards too.
    @Test func anOlderStoreIsReadInSmallStepsAndStaysGoodForTheOlderVersion() async throws {
        let f = try Fixture(); let more = (0..<150).map { ("m\($0)", "第\($0)次提到内存泄漏") }; try await Self.fill(f, Self.said.map { ($0.id, $0.text) } + more); let db = f.context.db
        func forget() async throws { for t in ["insert", "update", "delete"] { try await db.run("DROP TRIGGER history_words_\(t)") }; for t in ["history_words", "history_words_due"] { try await db.run("DROP TABLE \(t)") }; try await db.run("DELETE FROM kv WHERE k='history_words'") }
        try await forget(); try await WordIndex.history.prepare(db)
        #expect(try await f.engine.pastRead() == false, "it says that not everything can be found yet"); #expect(try await f.find("signed").count == 1, "and finds what it did before")
        // Two small steps, then a stop. The newest come first, and the rest is still on the list.
        #expect(try await WordIndex.history.step(db, 40)); let half = try await f.engine.search("内存泄漏", limit: 500).count; #expect(half > 0 && half < 153)
        let again = HistoryEngine(f.context, roots: [f.directory], rest: 0); #expect(try await again.search("内存泄漏", limit: 500).count == half)
        // A step that fails leaves nothing half done.
        struct Stop: Error {}; try? await db.transaction { d in try d.run("DELETE FROM history_words_due"); throw Stop() }; #expect(try await WordIndex.history.isDone(db) == false)
        #expect(try await WordIndex.history.work(db, until: .infinity, rest: 0)); #expect(try await again.search("内存泄漏", limit: 500).count == 153)
        _ = await again.index(deadline: 60); #expect(try await again.pastRead(), "every chat was looked at once since this engine began")
        // The older version comes back: another connection that does not know our cutter adds, changes and removes.
        let path = f.directory.appending(path: "db.sqlite").path; var old: OpaquePointer?; #expect(sqlite3_open(path, &old) == SQLITE_OK); defer { sqlite3_close(old) }
        for s in ["DELETE FROM history_messages WHERE run='zh'", "INSERT INTO history_messages(run,mid,kind,author,at) VALUES('cat','new','prompt','owner',1)", "INSERT INTO history_fts(rowid,body) VALUES(last_insert_rowid(),'又一次内存泄漏')", "INSERT INTO history_messages(run,mid,kind,author,at) SELECT run,mid,kind,'agent',at FROM history_messages WHERE run='mixed' ON CONFLICT(run,mid,kind) DO UPDATE SET author=excluded.author", "INSERT INTO history_messages(run,mid,kind,author,at) SELECT run,mid,kind,'owner',at FROM history_messages WHERE run='mixed' ON CONFLICT(run,mid,kind) DO UPDATE SET author=excluded.author", "INSERT OR REPLACE INTO history_fts(rowid,body) SELECT seq,'别的事' FROM history_messages WHERE run='mixed'", "SELECT count(*) FROM history_fts WHERE history_fts MATCH 'signed'", "PRAGMA quick_check"] {
            #expect(sqlite3_exec(old, s, nil, nil, nil) == SQLITE_OK, "\(s): \(String(cString: sqlite3_errmsg(old)))")
        }
        #expect(try await again.pastRead() == false); #expect(try await again.search("别的事", limit: 5).count == 1, "the first index answers until then")
        #expect(try await WordIndex.history.work(db, until: .infinity, rest: 0)); #expect(try await again.search("内存泄漏", limit: 500).count == 152); #expect(try await again.search("别的事", limit: 5).count == 1)
    }
    @Test func savedCopiesAreFoundTheSameWay() async throws {
        let f = try Fixture(); let db = f.context.db; _ = await f.engine.ready()
        for (i, (v, title, text)) in [("v_1", "記憶體", "昨天的內存洩漏"), ("v_2", "メモ", "ﾒﾓﾘを見る"), ("v_3", "Plain", "signed build"), ("v_4", "检索速度", "nothing")].enumerated() {
            try await db.run("INSERT INTO copies_version(id,place,mac,provider,kind,key,chat,title,copied,checked,waiting,bytes,record) VALUES(?,'ssd','m','claude','chats',?,?,?,1,1,0,9,'')", [.text(v), .text(v), .text(v), .text(title)])
            try await db.run("INSERT INTO copies_indexed VALUES(?,?)", [.text("m/" + v), .text(v)]); try await db.run("INSERT INTO copies_text(seq,key,at) VALUES(?,?,1)", [.int(Int64(i + 1)), .text(v)]); try await db.run("INSERT INTO copies_fts(rowid,body) VALUES(?,?)", [.int(Int64(i + 1)), .text(text)])
        }
        func look(_ q: String) async throws -> HistoryFound { try await f.engine.find(copies: CopySearch(words: q), here: ["ssd"], titles: [:]) }
        #expect(try await look("signed").complete == false); #expect(try await WordIndex.copies.work(db, until: .infinity, rest: 0))
        for (q, v) in [("内存泄漏", "v_1"), ("内存", "v_1"), ("めもり", "v_2"), ("signed", "v_3"), ("檢索", "v_4")] { let r = try await look(q); #expect(r.items.map(\.id) == [v] && r.complete, "\(q): \(r.items.map(\.id))") }
        #expect(try await look("内存").items.first?.snippet == "昨天的內存洩漏")
        try await db.run("DELETE FROM copies_text WHERE key='v_1'"); #expect(try await look("内存").items.isEmpty); #expect(try await WordIndex.copies.work(db, until: .infinity, rest: 0)); #expect(try await db.run("SELECT id FROM copies_words_docsize WHERE id=1").isEmpty)
    }
}
