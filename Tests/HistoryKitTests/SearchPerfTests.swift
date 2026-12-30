import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct SearchPerfTests {
    private func fill(_ db: Database, count: Int) async throws {
        try await db.transaction { d in
            try d.run("INSERT INTO history_runs(id,title,last_seen) VALUES('long','A long chat',100)")
            try d.run("""
                WITH RECURSIVE ids(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM ids WHERE i<?)
                INSERT INTO history_messages(seq,run,mid,kind,at) SELECT i,'long',i,'prompt',i FROM ids
                """, [.int(Int64(count))])
            try d.run("INSERT INTO history_fts(rowid,body) SELECT seq,'orchard word'||seq FROM history_messages")
        }
    }

    @Test func batchKeepsTheByteBoundaryAndRemovesOldTerms() async throws {
        let f = try Fixture(), db = f.context.db, index = WordIndex.history
        try await f.engine.prepare()
        try await fill(db, count: 260)
        try await db.run("UPDATE history_fts SET body='内存' WHERE rowid IN (1,2,259,260)")
        try await db.run("UPDATE history_fts SET body=? WHERE rowid=258", [.text(String(repeating: " ", count: 1 << 20) + "猫")])
        #expect(try await index.step(db, 260))
        #expect(try await db.run("SELECT max(id) m FROM history_words_due").first?["m"]?.int == 257)
        #expect(try await db.run("SELECT id FROM history_words_docsize ORDER BY id").compactMap { $0["id"]?.int } == [258,259,260])
        #expect(try await index.step(db, 256))
        #expect(try await db.run("SELECT id FROM history_words_due").compactMap { $0["id"]?.int } == [1])
        try await db.transaction { d in
            try d.run("DELETE FROM history_messages WHERE seq=259")
            try d.run("UPDATE history_messages SET at=400 WHERE seq=260")
            try d.run("UPDATE history_fts SET body='plain' WHERE rowid=260")
        }
        #expect(try await index.work(db, until: .infinity, rest: 0))
        #expect(try await db.run("SELECT rowid FROM history_words WHERE history_words MATCH '内存' ORDER BY rowid").compactMap { $0["rowid"]?.int } == [1,2])
    }

    @Test func queueAndIndexRollBackTogetherAcrossBatches() async throws {
        let f = try Fixture(), db = f.context.db
        try await f.engine.prepare()
        try await fill(db, count: 130)
        try await db.run("UPDATE history_fts SET body='東京' WHERE rowid=130")
        try await db.run("CREATE TEMP TRIGGER fail_last BEFORE DELETE ON history_words_due WHEN old.id=1 BEGIN SELECT RAISE(ABORT,'synthetic'); END")
        await #expect(throws: Database.SQLError.self) { _ = try await WordIndex.history.step(db, 130) }
        #expect(try await db.run("SELECT count(*) n FROM history_words_due").first?["n"]?.int == 130)
        #expect(try await db.run("SELECT id FROM history_words_docsize").isEmpty)
        try await db.run("DROP TRIGGER fail_last")
        #expect(try await WordIndex.history.step(db, 130))
        #expect(try await db.run("SELECT id FROM history_words_docsize").first?["id"]?.int == 130)
    }

    @Test func repeatedVocabularyMissAvoidsScansAndNewWritesAreVisible() async throws {
        let f = try Fixture(), db = f.context.db
        try await f.engine.prepare()
        try await fill(db, count: 256)
        let side = try await f.engine.usageCounter().store.side.open(db)
        // Give this test its own last lookup so parallel fixtures cannot evict it.
        let index = WordIndex(name: "history", rows: "history_messages")
        let query = SearchText.words("zztail")
        for reader in [side, db] {
            let cold = StatementVisits(), warm = StatementVisits()
            await reader.watch(cold)
            #expect(try await index.wider(query, isEmpty: true, reader) == nil)
            await reader.watch(warm)
            #expect(try await index.wider(query, isEmpty: true, reader) == nil)
            await reader.watch(nil)
            if cold.loops > 0 {
                #expect((cold.rows["history_fts_vocab"] ?? 0) >= 256)
                #expect((warm.rows["history_fts_vocab"] ?? 0) == 0)
            }
            try await db.run("UPDATE history_fts SET body='prefixzztail' WHERE rowid=1")
            let expanded = try await index.wider(query, isEmpty: true, reader)
            #expect(expanded?.first?.contains([SearchText.Word(text: "prefixzztail", signs: 0)]) == true)
            try await db.run("UPDATE history_fts SET body='orchard word1' WHERE rowid=1")
            #expect(try await index.wider(query, isEmpty: true, reader) == nil)
        }
    }

    @Test func aPageOfOneChatFetchesItsDetailsOnce() async throws {
        let f = try Fixture(), db = f.context.db
        try await f.engine.prepare()
        try await fill(db, count: 300)
        let side = try await f.engine.usageCounter().store.side.open(db), visits = StatementVisits()
        await side.watch(visits)
        let hits = try await f.engine.past("orchard", project: nil, skip: nil, limit: 1)
        await side.watch(nil)
        #expect(hits.map(\.run) == ["long"])
        #expect(hits.first?.at?.timeIntervalSince1970 == 300)
        if visits.loops > 0 {
            #expect((visits.rows["history_recent"] ?? 0) == 0)
            #expect(visits.rows["sqlite_autoindex_history_runs_1"] == 1)
        }
        try await db.run("INSERT INTO history_claims VALUES('long','done','Finished work')")
        let again = try await f.engine.past("orchard", project: nil, skip: nil, limit: 1)
        #expect(again.first?.snippet == "Finished work")
        #expect(again.first?.at == hits.first?.at)
    }
}
