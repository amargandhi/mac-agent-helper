import Foundation
import HelperCore
import Synchronization
import Testing
@testable import HistoryKit

@Suite struct MessageDiffTests {
    private func line(_ n: Int, _ body: String, run: String = "s", time: Int = 100, author: String = "human") -> String {
        #"{"type":"user","uuid":"p\#(n)","sessionId":"\#(run)","turnOrigin":"\#(author)","timestamp":\#(time),"message":{"role":"user","content":"\#(body)"}}"#
    }

    private func scan(_ m: UsageMac, _ limit: GroupLimit = .init()) async throws -> HistoryIndexer.Result {
        try await m.engine.prepare()
        let indexer = await m.engine.indexer
        await indexer.group(limit)
        return await indexer.scan([m.chats], until: .infinity, rest: 0)
    }

    private func again(_ db: Database) async throws {
        try await db.run("UPDATE history_files SET complete=0,state=NULL")
    }

    private func rows(_ db: Database) async throws -> [String] {
        try await db.run("""
            SELECT json_array(run,mid,kind,author,at,body) AS message
            FROM history_messages LEFT JOIN history_fts ON history_fts.rowid=seq ORDER BY seq
            """).compactMap { $0["message"]?.string }
    }

    private func watch(_ db: Database) async throws {
        try await db.run("CREATE TEMP TABLE writes(name TEXT, op TEXT)")
        for table in ["history_messages", "history_words_due"] {
            for op in ["INSERT", "UPDATE", "DELETE"] {
                try await db.run("""
                    CREATE TEMP TRIGGER watch_\(table)_\(op) AFTER \(op) ON \(table)
                    BEGIN INSERT INTO writes VALUES('\(table)','\(op)'); END
                    """)
            }
        }
    }

    private func indexRows(_ db: Database) async throws -> [Int64] {
        let ids = try await db.run("SELECT rowid FROM history_fts ORDER BY rowid").compactMap { $0["rowid"]?.int }
        let data = try await db.run("SELECT count(*) n,sum(id) total FROM history_fts_data").first
        return ids + [try #require(data?["n"]?.int), try #require(data?["total"]?.int)]
    }

    @Test(arguments: [false, true])
    func unchangedEvenAcrossSlices(packed: Bool) async throws {
        let m = try await UsageMac(), db = m.context.db
        let long = (0..<650).map { line($0, $0 == 649 ? "Hillside" : "Path \($0)") }
        let name = packed ? "long.jsonl.zst" : "long.jsonl"
        if packed {
            try PackedChatTests.frame(long.joined(separator: "\n") + "\n").write(to: m.chats.appending(path: name))
        } else { try m.write(long, name) }
        try m.write([line(1, "Turn left", run: "plain"), line(1, "Turn right", run: "plain")])
        try PackedChatTests.frame(line(2, "Daffodils", run: "packed") + "\n").write(to: m.chats.appending(path: "b.jsonl.zst"))
        try m.date(name, at("2026-05-03T09:00:00Z"))
        // Tied files share the packed queue. Keep a plain file waiting so the packed reader can yield.
        try m.date("a.jsonl", at("2026-05-02T09:00:00Z"))
        try m.date("b.jsonl.zst", at("2026-05-01T09:00:00Z"))
        try #require(try await scan(m).changed == 3)
        try #require(try await WordIndex.history.work(db, until: .infinity, rest: 0))
        let before = try await indexRows(db)
        #expect(before.count == 654)
        try await watch(db)
        try await again(db)
        #expect(try await scan(m).changed == 3)
        #expect(try await indexRows(db) == before)

        try await again(db)
        let indexer = await m.engine.indexer
        await indexer.turns(.init(seconds: .infinity, bytes: 65537))
        let first = await indexer.scan([m.chats], until: .infinity, rest: 0, atMost: 1)
        try #require(!first.walked && first.changed == 1)
        let saved = try await db.run("SELECT json_extract(CAST(state AS TEXT),'$.kept') k FROM history_files WHERE state IS NOT NULL")
        let kept = try #require(saved.first?["k"]?.int)
        #expect(kept > 256 && kept < 650)
        #expect(try await m.engine.search("Hillside", limit: 1).count == 1)
        let next = HistoryEngine(m.context, roots: [m.chats], rest: 0)
        try await next.prepare()
        #expect(await next.index(deadline: 60, rest: 0, count: false) == 3)
        #expect(try await db.run("SELECT 1 FROM history_files WHERE complete<>1 OR json_type(CAST(state AS TEXT),'$.kept') IS NOT NULL").isEmpty)
        #expect(try await db.run("SELECT * FROM writes").isEmpty)
        #expect(try await WordIndex.history.isDone(db))
        #expect(try await indexRows(db) == before)
    }

    @Test func editsMatchANewIndex() async throws {
        let a = line(1, "Birch"), b = line(2, "Meadow"), c = line(3, "Barn"), x = line(4, "Lane")
        let change = line(2, "Viaduct", time: 200, author: "agent")
        let many = (10..<280).map { line($0, "Map \($0)") }
        for edited in [[a, change, c], [x, a, b, c], [a, x, b, c], [a, b, c, x], [a, c], [a, b],
                       [a, c, b], [a, b, c, change], [a, b, c] + many + [change]] {
            let m = try await UsageMac(), fresh = try await UsageMac(), db = m.context.db
            try m.write([a, b, c])
            try #require(try await scan(m).done)
            try m.write(edited)
            try await again(db)
            try #require(try await scan(m).done)
            try fresh.write(edited)
            try #require(try await scan(fresh, .none).done)
            let expected = try await rows(fresh.context.db)
            #expect(try await rows(db) == expected)
            #expect(try await WordIndex.history.work(db, until: .infinity, rest: 0))
            if edited.contains(change) {
                #expect(try await m.engine.search("Viaduct", limit: 1).count == 1)
                #expect(try await m.engine.search("Meadow", limit: 1).isEmpty)
            }
        }
    }

    @Test func masksPreviouslyUnmaskedText() async throws {
        let m = try await UsageMac(), db = m.context.db, fresh = try await UsageMac()
        let body = "Café orchard password: dummy7Qx9dummy4Z"
        for mac in [m, fresh] {
            try mac.write([line(1, body)])
            try #require(try await scan(mac).done)
        }
        try await db.run("UPDATE history_fts SET body=?", [.text(body)])
        try await db.run("INSERT INTO history_words_due SELECT seq FROM history_messages")
        #expect(try await WordIndex.history.work(db, until: .infinity, rest: 0))
        try await watch(db)
        try await again(db)
        try #require(try await scan(m).done)
        #expect(try await WordIndex.history.work(db, until: .infinity, rest: 0))
        #expect(try await db.run("SELECT 1 FROM writes WHERE name='history_messages' AND op='UPDATE'").count == 1)
        let expected = try await rows(fresh.context.db)
        #expect(try await rows(db) == expected)
        #expect(try await m.engine.search("orchard", limit: 2).count == 1)
        #expect(try await m.engine.search("dummy7Qx9dummy4Z", limit: 2).isEmpty)
    }

    @Test func clearedAndReplacedRuns() async throws {
        let m = try await UsageMac(), db = m.context.db
        let old = line(1, "Orchard"), new = line(2, "Hillside", time: 300)
        try m.write([old, new])
        try #require(try await scan(m).done)
        try await db.set("records.chats", "200")
        try await db.run("DELETE FROM history_messages WHERE at<=200")
        try #require(try await WordIndex.history.work(db, until: .infinity, rest: 0))
        try await watch(db)
        try await again(db)
        #expect(try await scan(m).done)
        #expect(try await m.engine.search("Orchard", limit: 2).isEmpty)
        #expect(try await m.engine.search("Hillside", limit: 2).count == 1)
        #expect(try await db.run("SELECT * FROM writes").isEmpty)
        // Put back: it stays, and what the file says after it is put behind it as before.
        try await db.run("INSERT INTO history_messages(run,mid,kind,author,at) VALUES('s','back','user','human',100)")
        try await again(db)
        #expect(try await scan(m).done)
        #expect(try await db.run("SELECT at FROM history_messages ORDER BY seq").compactMap { $0["at"]?.double } == [100, 300])
        #expect(try await db.run("SELECT 1 FROM writes WHERE name='history_messages' AND op='DELETE'").count == 1)
        try await db.run("DELETE FROM kv WHERE k='records.chats'")
        try m.write([line(2, "Mill", run: "next")])
        try await again(db)
        #expect(try await scan(m).done)
        #expect(try await db.run("SELECT run FROM history_messages").compactMap { $0["run"]?.string } == ["next"])
        #expect(try await db.run("SELECT id FROM history_runs").compactMap { $0["id"]?.string } == ["next"])
        #expect(try await m.engine.search("Hillside", limit: 2).isEmpty)
    }

    /// Between two turns of a reread a long chat is still what it was: its date, its model, its title and all it says. `cleared`: something was cleared long before it began.
    @Test(arguments: [false, true])
    func aLongChatStaysWholeBetweenTurns(cleared: Bool) async throws {
        let m = try await UsageMac(), db = m.context.db, fresh = try await UsageMac(), day = "2026-05-01T"
        func time(_ n: Int) -> String { day + String(format: "%02d:%02d:%02dZ", 9 + n / 3600, n / 60 % 60, n % 60) }
        var lines = (0..<700).map { n in n % 2 == 0 ? line(n, n == 698 ? "Hillside" : "Path \(n)", time: Int(at(time(n)).timeIntervalSince1970)) : reply("\(n)", time(n), session: "s", model: n < 500 ? "amber" : "mint") }
        lines.append(#"{"type":"custom-title","customTitle":"The long way round","sessionId":"s"}"#)
        for mac in [m, fresh] { try mac.write(lines); try mac.date("a.jsonl", at("2026-05-02T09:00:00Z")) }
        func run(_ mac: UsageMac) async throws -> [String] {
            try await mac.context.db.run("SELECT json_array(id,tool,started,last_seen,ended,project,model,effort,title,author) r FROM history_runs").compactMap { $0["r"]?.string }
        }
        try #require(try await scan(m).done); try #require(try await scan(fresh, .none).done)
        let known = try await run(m), texts = try await rows(db)
        try #require(known.count == 1 && known[0].contains("The long way round") && known[0].contains("mint"))
        if cleared { try await db.set("records.chats", "1000") }
        try #require(try await WordIndex.history.work(db, until: .infinity, rest: 0))
        // The last file never yields. Queue an older file with no messages behind each reread.
        try m.write(["{}"], "waiting.jsonl")
        try m.date("waiting.jsonl", at("2026-05-01T09:00:00Z"))
        try await watch(db); try await again(db)
        let indexer = await m.engine.indexer
        await indexer.turns(.init(seconds: .infinity, bytes: 65537))
        var turns = 0, done = false
        while !done, turns < 50 {
            done = await indexer.scan([m.chats], until: .infinity, rest: 0, atMost: 1).done; turns += 1
            #expect(try await run(m) == known); #expect(try await rows(db) == texts)
            if turns == 1 { #expect(try await db.run("SELECT 1 FROM history_files WHERE complete=0 AND state IS NOT NULL").count == 1) }
        }
        #expect(turns > 2 && turns < 50)
        #expect(try await db.run("SELECT * FROM writes").isEmpty)
        #expect(try await run(fresh) == known); #expect(try await rows(fresh.context.db) == texts)

        // The same chat, but the end of it is gone from the file: when all is read, it is what the file says now.
        try m.write(Array(lines.prefix(500))); try m.date("a.jsonl", at("2026-05-02T10:00:00Z")); done = false; turns = 0
        try m.date("waiting.jsonl", at("2026-05-01T10:00:00Z"))
        while !done, turns < 50 {
            done = await indexer.scan([m.chats], until: .infinity, rest: 0, atMost: 1).done; turns += 1
            if !done { #expect(try await run(m) == known); #expect(try await rows(db) == texts) }
        }
        #expect(done && turns > 2 && turns < 50)
        let last = try await db.run("SELECT last_seen,model,title FROM history_runs").first
        #expect(last?["last_seen"]?.double == at(time(499)).timeIntervalSince1970 && last?["model"]?.string == "amber" && last?["title"]?.string == "Path 0")
        #expect(try await rows(db) == Array(texts.prefix(500)))
    }

    private func shortChats(_ count: Int, in m: UsageMac, messages: Int = 1) throws {
        for i in 0..<count {
            let name = "chat\(i).jsonl"
            try m.write((0..<messages).map { line($0, "Path \($0)", run: "s\(i)") }, name)
            try m.date(name, Date(timeIntervalSince1970: 1_800_000_000 - Double(i)))
        }
    }

    @Test func shortChatsShareTransactions() async throws {
        var expected = [String]()
        let limits: [(GroupLimit, Int)] = [(.none, 40), (.init(), 3), (.init(chats: 10), 4), (.init(bytes: 1), 40)]
        for (limit, transactions) in limits {
            let m = try await UsageMac()
            try shortChats(40, in: m, messages: 14)
            let result = try await scan(m, limit)
            #expect(result.done && result.changed == 40)
            #expect(await m.engine.indexer.saveTransactions == transactions)
            #expect(try await WordIndex.history.isDone(m.context.db))
            let actual = try await rows(m.context.db)
            if limit == .none { expected = actual }
            #expect(actual.count == 560)
            #expect(actual == expected)
        }
    }

    @Test func oneBadChatRollsBackAlone() async throws {
        let m = try await UsageMac(), db = m.context.db
        try shortChats(5, in: m)
        try await m.engine.prepare()
        try await db.run("""
            CREATE TEMP TRIGGER reject_chat AFTER INSERT ON history_messages WHEN new.run='s2'
            BEGIN SELECT RAISE(ABORT,'unreadable'); END
            """)
        let result = try await scan(m)
        #expect(result.walked && !result.done && result.changed == 4 && result.failures == 1)
        #expect(await m.engine.indexer.saveTransactions == 1)
        #expect(try await db.get(HistoryStore.gaps) == "1")
        #expect(try await db.run("SELECT * FROM history_files").count == 4)
        #expect(try await db.run("SELECT * FROM history_runs WHERE id='s2'").isEmpty)
        #expect(try await rows(db).count == 4)
        try await db.run("DROP TRIGGER reject_chat")
        #expect(try await scan(m).changed == 1)
    }

    @Test func flushesBeforeADirectSaveAndAtThePassLimit() async throws {
        let m = try await UsageMac(), db = m.context.db, indexer = await m.engine.indexer
        try await m.engine.prepare()
        try shortChats(4, in: m)
        try m.write((0..<300).map { line($0, "Mill \($0)", run: "long") }, "chat1.jsonl")
        try m.date("chat1.jsonl", Date(timeIntervalSince1970: 1_799_999_999))
        let part = await indexer.scan([m.chats], until: .infinity, rest: 0, atMost: 3)
        #expect(part.changed == 3 && !part.walked)
        let runs = try await db.run("SELECT run FROM history_messages GROUP BY run ORDER BY min(seq)")
        #expect(runs.compactMap { $0["run"]?.string } == ["s0", "long", "s2"])
        #expect(await indexer.saveTransactions == 4)
        #expect(await indexer.scan([m.chats], until: .infinity, rest: 0).changed == 1)
    }

    @Test(arguments: [false, true])
    func newestCopyWinsInEitherOrder(olderFirst: Bool) async throws {
        let m = try await UsageMac(), db = m.context.db, indexer = await m.engine.indexer
        try await m.engine.prepare()
        try m.write([line(1, "Mill")])
        try m.write([line(1, "Meadow")], "b.jsonl")
        let early = at("2026-05-01T09:00:00Z"), late = early.addingTimeInterval(60)
        try m.date("a.jsonl", early)
        try m.date("b.jsonl", olderFirst ? early.addingTimeInterval(-60) : late)
        // The queue keeps the dates it walked, the reader checks them afresh.
        _ = await indexer.scan([m.chats], until: .infinity, rest: 0, atMost: 0)
        if olderFirst { try m.date("b.jsonl", late) }
        let result = await indexer.scan([m.chats], until: .infinity, rest: 0)
        #expect(result.done && result.changed == (olderFirst ? 2 : 1))
        #expect(await indexer.saveTransactions == 1)
        #expect(try await m.engine.search("Mill", limit: 1).isEmpty)
        #expect(try await m.engine.search("Meadow", limit: 1).count == 1)
        try await again(db)
        try await watch(db)
        #expect(try await scan(m).changed == 1)
        #expect(try await db.run("SELECT * FROM writes").isEmpty)
        try m.date("a.jsonl", late.addingTimeInterval(60))
        #expect(try await scan(m).changed == 1)
        #expect(try await db.run("SELECT 1 FROM writes WHERE name='history_messages' AND op='DELETE'").count == 1)
        #expect(try await m.engine.search("Mill", limit: 1).count == 1)
        #expect(try await m.engine.search("Meadow", limit: 1).isEmpty)
    }

    @Test func aGrowingChatTakesItsRunBack() async throws {
        let m = try await UsageMac(), indexer = await m.engine.indexer
        let early = at("2026-05-01T09:00:00Z")
        try m.write([line(1, "Orchard")])
        try m.date("a.jsonl", early)
        try #require(try await scan(m).done)
        try m.append(line(2, "Hillside") + "\n")
        try m.date("a.jsonl", early.addingTimeInterval(10))
        try m.write([line(1, "Meadow")], "b.jsonl")
        try m.date("b.jsonl", early.addingTimeInterval(20))
        _ = await indexer.scan([m.chats], until: .infinity, rest: 0, atMost: 0)
        try m.date("a.jsonl", early.addingTimeInterval(30))
        let result = await indexer.scan([m.chats], until: .infinity, rest: 0)
        #expect(result.changed == 2 && result.done)
        #expect(try await m.engine.search("Orchard", limit: 1).count == 1)
        #expect(try await m.engine.search("Hillside", limit: 1).count == 1)
        #expect(try await m.engine.search("Meadow", limit: 1).isEmpty)
    }

    @Test(arguments: [false, true])
    func stoppingWithChatsHeld(cancel: Bool) async throws {
        let m = try await UsageMac(), indexer = await m.engine.indexer, root = m.chats
        try await m.engine.prepare()
        try shortChats(6, in: m)
        let calls = Mutex(0)
        let clock = TurnClock(now: { calls.withLock { $0 >= 4 ? 100 : 0 } }, processor: {
            let n = calls.withLock { $0 += 1; return $0 }
            if n == 4 && cancel { withUnsafeCurrentTask { $0?.cancel() } }
            return 0
        })
        await indexer.turns(.none, clock: clock)
        let task = Task { await indexer.scan([root], until: 100, rest: 0) }
        let stopped = await task.value
        #expect(task.isCancelled == cancel)
        #expect(!stopped.walked && stopped.changed == 2 && stopped.failures == 0)
        #expect(try await rows(m.context.db).count == 2)
        #expect(await indexer.saveTransactions == 1)
        await indexer.turns(.none)
        let rest = await indexer.scan([root], until: .infinity, rest: 0)
        #expect(rest.done && rest.changed == 4)
        #expect(try await rows(m.context.db).count == 6)
    }

    @Test(arguments: [false, true])
    func failedGroupReturnsToTheQueue(generationChanged: Bool) async throws {
        let m = try await UsageMac(), db = m.context.db, indexer = await m.engine.indexer
        try await m.engine.prepare()
        try shortChats(4, in: m)
        _ = await indexer.scan([m.chats], until: .infinity, rest: 0, atMost: 0)
        if generationChanged {
            try await db.run("""
                CREATE TEMP TRIGGER interrupt_group AFTER DELETE ON history_queue WHEN NOT EXISTS(SELECT 1 FROM history_queue)
                BEGIN INSERT OR REPLACE INTO kv VALUES('records.change','moved'); END
                """)
        } else {
            try await db.run("""
                CREATE TEMP TRIGGER interrupt_group AFTER INSERT ON history_runs WHEN new.id='s2'
                BEGIN SELECT RAISE(ROLLBACK,'stop'); END
                """)
        }
        let result = await indexer.scan([m.chats], until: .infinity, rest: 0)
        #expect(!result.done)
        #expect(result.failures == (generationChanged ? 0 : 1))
        #expect(try await db.get(HistoryStore.gaps) == "1")
        if generationChanged {
            #expect(!result.walked && result.changed == 0)
            #expect(try await db.run("SELECT * FROM history_files").isEmpty)
            #expect(try await rows(db).isEmpty)
            #expect(try await db.run("SELECT * FROM history_queue").count == 4)
        } else {
            // Rolling back the group retries each chat separately. Only s2 still fails.
            #expect(result.walked && result.changed == 3)
            #expect(try await db.run("SELECT * FROM history_files WHERE complete=1").count == 3)
            #expect(try await db.run("SELECT run FROM history_messages ORDER BY run").compactMap { $0["run"]?.string } == ["s0", "s1", "s3"])
            #expect(try await db.run("SELECT * FROM history_queue").isEmpty)
        }
        try await db.run("DROP TRIGGER interrupt_group")
        let retry = await indexer.scan([m.chats], until: .infinity, rest: 0)
        #expect(retry.done && retry.changed == (generationChanged ? 4 : 1))
        #expect(try await rows(db).count == 4)
        #expect(try await db.get(HistoryStore.gaps) == "0")
    }
}
