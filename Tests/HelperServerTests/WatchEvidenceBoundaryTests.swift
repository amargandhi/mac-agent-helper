import HelperCore
import Testing
@testable import HistoryKit
@testable import HelperIntelligence
@testable import HelperServer

struct WatchEvidenceBoundaryTests {
    private let now = 1_800_000_000.0
    private var sources: WatchDesk.Sources { WatchDesk.Sources(runs: [], needs: { [] }) }

    private func fixture() async throws -> Database {
        let db = try Database(path: ":memory:")
        try await HistoryStore.prepare(db)
        try await UsageStore(db: db).prepare()
        try await db.run("INSERT INTO usage_name VALUES(101,'pro'),(102,'chat'),(103,'claude')")
        return db
    }

    // Every request contributes one output token. Keys and revisions start at one.
    private func add(_ keys: ClosedRange<Int>, to db: Database) async throws {
        let bounds: [Database.Value] = [.int(Int64(keys.lowerBound)), .int(Int64(keys.upperBound))]
        try await db.run("""
            WITH RECURSIVE n(i) AS (SELECT ? UNION ALL SELECT i+1 FROM n WHERE i<?)
            INSERT INTO usage_request SELECT i,?,103,0,0,102,102,0,101,0,0,0,0,0,0,1,0 FROM n
            """, bounds + [.real(now - 30)])
        try await db.run("""
            INSERT INTO usage_copy(key,mac,ran,folder,account,rev)
            SELECT key,101,1,0,0,key FROM usage_request WHERE key BETWEEN ? AND ?
            """, bounds)
    }

    @Test(arguments: [399, 400, 401])
    func deltaLimitAndDelayedCorrections(changes: Int) async throws {
        let db = try await fixture(), desk = WatchDesk(db: db, mac: "pro")
        try await add(1...1, to: db)
        _ = await desk.look(sources, now: now)
        try await add(2...(changes + 1), to: db)
        let first = await desk.look(sources, now: now + 1)
        #expect(first.burn?.bars.tokens == changes + 1)
        #expect(await desk.reads.loads == (changes > 400 ? 2 : 1))
        let quiet = await desk.look(sources, now: now + 2)
        #expect(quiet.burn?.at == now + 2)
        #expect(quiet.unread == nil)

        var book = WatchBook(at: now)
        book.put(quiet)
        var have = book.part(after: nil, room: 24_000, titles: false)
        for correction in [10, 12] {
            try await db.run("UPDATE usage_request SET output=? WHERE key=1", [.int(Int64(correction))])
            try await db.run("UPDATE usage_copy SET rev=(SELECT max(rev)+1 FROM usage_copy) WHERE key=1")
            let time = now + Double(correction - 6)
            book.put(await desk.look(sources, now: time))
            have.take(book.part(after: have.mark, room: 24_000, titles: false))
            if changes > 400 {
                #expect(have.unread == ["tokens"])
                #expect(have.burn == quiet.burn)
                #expect(have.agents.first?.own == nil)
            } else {
                #expect(have.unread == nil)
                #expect(have.burn?.at == time)
                #expect(have.burn?.bars.tokens == changes + correction)
            }
        }
        let applied = await desk.look(sources, now: now + 11)
        #expect(applied.unread == nil)
        #expect(applied.burn?.at == now + 11)
        #expect(applied.burn?.bars.tokens == changes + 12)
        #expect(applied.agents.first?.own?.tokens == changes + 12)
        #expect(await desk.reads.loads == (changes > 400 ? 2 : 1))
        await desk.end()
        #expect(await desk.isOpen == false)
    }

    @Test func withdrawalDuringPauseKeepsLastConfirmedTime() async throws {
        let db = try await fixture(), desk = WatchDesk(db: db, mac: "pro")
        try await add(1...1, to: db)
        _ = await desk.look(sources, now: now)
        try await add(2...402, to: db)
        let before = await desk.look(sources, now: now + 1)
        try await db.run("UPDATE usage_request SET mac=0 WHERE key=1")
        try await db.run("INSERT INTO usage_withdrawn VALUES(1,403)")
        let pending = await desk.look(sources, now: now + 5)
        #expect(pending.unread == ["tokens"])
        #expect(pending.burn == before.burn)
        let after = await desk.look(sources, now: now + 11)
        #expect(after.unread == nil)
        #expect(after.burn?.bars.tokens == 401)
        #expect(await desk.reads.loads == 3)
        await desk.end()
    }

    @Test func reloadLimitRejectsOnlyTheOverflowAndRecovers() async throws {
        let db = try await fixture(), desk = WatchDesk(db: db, mac: "pro")
        try await add(1...19_999, to: db)
        let first = await desk.look(sources, now: now)
        #expect(first.burn?.bars.tokens == 19_999)
        try await add(20_000...20_000, to: db)
        try await db.set("usage_book", "second")
        let full = await desk.look(sources, now: now + 1)
        #expect(full.burn?.bars.tokens == 20_000)
        #expect(full.agents.first?.own?.tokens == 20_000)
        try await add(20_001...20_001, to: db)
        try await db.set("usage_book", "third")
        let capped = await desk.look(sources, now: now + 2)
        #expect(capped.unread == ["tokens"])
        #expect(capped.burn == full.burn)
        #expect(capped.agents.first?.own == nil)
        #expect(await desk.reads.rows == 60_000)
        await desk.end()
        let noBaseline = await desk.look(sources, now: now + 3)
        #expect(noBaseline.unread == ["tokens"])
        #expect(noBaseline.burn == nil)
        #expect(noBaseline.counts?.subagents == nil)
        #expect(await desk.look(sources, now: now + 4).unread == ["tokens"])
        #expect(await desk.reads.loads == 1)
        try await db.run("UPDATE usage_request SET mac=0 WHERE key=1")
        try await db.run("INSERT INTO usage_withdrawn VALUES(1,20002)")
        let recovered = await desk.look(sources, now: now + 34)
        #expect(recovered.unread == nil)
        #expect(recovered.burn?.bars.tokens == 20_000)
        #expect(recovered.burn?.at == now + 34)
        await desk.end()
    }

    @Test(arguments: [2_000, 2_001])
    func incompleteFamilyWithholdsOnlyBranchAndChildCount(relatives: Int) async throws {
        let db = try await fixture(), desk = WatchDesk(db: db, mac: "pro")
        try await add(1...1, to: db)
        try await db.run("""
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<?)
            INSERT INTO usage_name SELECT 1000+i,'relative-'||i FROM n
            """, [.int(Int64(relatives))])
        try await db.run("""
            INSERT INTO run_fact(run,mac,chat,parent,provider,app,project,first,last,stop)
            SELECT id,101,102,102,103,0,0,1,2,'finished' FROM usage_name WHERE id>1000
            """)
        try await db.run("""
            INSERT INTO run_part(fact,q,mac,model,account,project,fast,band,provider,requests,new_input,cache_read,write_5m,write_1h,output,thinking)
            SELECT id,0,101,0,0,0,0,0,103,1,0,0,0,0,1,0 FROM run_fact
            """)
        for n in 1...2 {
            if n == 2 { try await add(2...2, to: db) }
            let part = await desk.look(sources, now: now + Double(n))
            let chat = try #require(part.agents.first)
            #expect(part.unread == nil)
            #expect(part.burn?.bars.tokens == n)
            #expect(chat.own?.tokens == n)
            #expect(chat.children == (relatives == 2_000 ? relatives : nil))
            #expect(chat.branch?.tokens == (relatives == 2_000 ? relatives + n : nil))
        }
        await desk.end()
    }
}
