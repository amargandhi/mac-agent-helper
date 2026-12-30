import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Many requests from another Mac at once: the same answer as page by page, and far less written. All of it is made up.
struct UsageInboxTests {
    /// Keys in no order, as real ones are. `again` lines come a second time, later and longer, as when a reply went on.
    private func pages(_ n: Int, each: Int, again: Int = 0, book: String = "b", seed: UInt64 = 7) -> [UsagePage] {
        var x = seed; func next() -> UInt64 { x = x &* 6364136223846793005 &+ 1442695040888963407; return x >> 1 ^ x >> 23 }
        let names = ["claude", "codex", "amber", "mint", "Park", "Brook", "claude/A", "claude/B"] + (0..<40).map { "chat-\($0)" }
        var lines: [(String, String)] = []
        for i in 0..<n {
            let key = Int64(bitPattern: next()), t = 1_777_629_600_000 + i * 40_000, ran = [2, 2, 2, 1, 0][i % 5]
            func line(_ out: Int, _ late: Int) -> (String, String) { ("\(key) \(t) \(i % 2) \(2 + i % 2) \(i % 7 == 0 ? -1 : 4 + i % 2) \(8 + i * 40 / n) \(8 + i * 40 / n) \(i % 9 == 0 ? -1 : 6 + i % 2) \(ran) \(i % 11 == 0 ? 1 : 0) \(i % 13 == 0 ? 250_000 : 10) 5 0 0 \(out) 1", "\(t + late) \(i % 3 == 0 ? 6 : 1)") }
            lines.append(line(7, 0)); if i < again { lines.append(line(90, 5000)) }
        }
        // A later copy lies some pages after the first.
        if again > 0 { let late = stride(from: 1, to: again * 2, by: 2).map { lines[$0] }; lines = lines.enumerated().filter { $0.offset >= again * 2 || $0.offset % 2 == 0 }.map(\.element) + late }
        return stride(from: 0, to: lines.count, by: each).map { s in let e = min(s + each, lines.count)
            var p = UsagePage(book: book, names: names, rows: lines[s..<e].map(\.0).joined(separator: "\n"), next: e, more: e < lines.count, coverage: .init(id: "x", title: "X", complete: true, to: at("2026-11-30T00:00:00Z"))); p.proof = lines[s..<e].map(\.1).joined(separator: "\n"); return p }
    }
    private let now = at("2026-12-01T00:00:00Z")
    private func all(_ m: UsageMac) async throws -> [String] {
        var out: [String] = []
        for q in ["SELECT r.key,r.at,p.text p,o.text o,j.text j,c.text c,u.text u,a.text a,m.text m,fast,band,new_input,cache_read,write_5m,write_1h,output,thinking FROM usage_request r JOIN usage_name p ON p.id=provider JOIN usage_name o ON o.id=model JOIN usage_name j ON j.id=project JOIN usage_name c ON c.id=chat JOIN usage_name u ON u.id=run JOIN usage_name a ON a.id=account JOIN usage_name m ON m.id=mac ORDER BY r.key",
                  "SELECT * FROM usage_proof ORDER BY key", "SELECT key,m.text m,ran,a.text a,rev,own FROM usage_copy JOIN usage_name m ON m.id=mac JOIN usage_name a ON a.id=account ORDER BY 1,2",
                  "SELECT hour FROM usage_dirty ORDER BY 1", "SELECT n.text t FROM run_dirty JOIN usage_name n ON n.id=run ORDER BY 1", "SELECT * FROM usage_peer ORDER BY mac"] {
            out += try await m.context.db.run(q).map { r in r.keys.sorted().map { "\($0)=\(r[$0]!)" }.joined(separator: " ") }
        }
        return out
    }
    private func fill(_ m: UsageMac, _ pages: [UsagePage], from mac: String = "x") async throws { for p in pages { try await m.engine.addUsage(p, from: mac, now: now) } }

    @Test func aPeerWithANewerCursorReceivesRequestsAfterRepair() async throws {
        let source = try await UsageMac("one"), peer = try await UsageMac("two")
        let dir = source.folder.appending(path: "restored"), db = dir.appending(path: "db.sqlite")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try await source.context.db.set("usage_book", "original")
        try DatabaseCare.backUp(source.folder.appending(path: "db.sqlite"), settings: nil)
        try source.write([reply("a", "2026-05-01T10:00:00Z"), reply("b", "2026-05-01T11:00:00Z")])
        try await source.count(); try await source.send(to: peer)
        let before = try await peer.engine.usageCursor(of: source.id)
        try #require(before.book == "original" && before.cursor >= 2)
        try FileManager.default.copyItem(at: source.folder.appending(path: "db.sqlite.backup"), to: dir.appending(path: "db.sqlite.backup"))
        try #require(try DatabaseCare.healIfNeeded(db) != nil)
        let restored = try await UsageMac(source.id, in: dir)
        try restored.write([reply("c", "2026-05-01T12:00:00Z")])
        try await restored.count(); try await restored.send(to: peer)
        let after = try await peer.engine.usageCursor(of: source.id)
        #expect(after.book != before.book && after.cursor == 1)
        #expect(try await peer.report().total.requests == 3)
    }

    @Test func fullPagesTogetherGiveWhatSmallOnesGive() async throws {
        let one = try await UsageMac(), two = try await UsageMac()
        for m in [one, two] { try await fill(m, pages(900, each: 300, seed: 3), from: "y"); try await fill(m, pages(900, each: 300, seed: 7), from: "y") }        // some are known from a third Mac
        try await fill(one, pages(4200, each: 500, again: 700)); try await fill(two, pages(4200, each: 1200, again: 700))
        let a = try await all(one), b = try await all(two); #expect(a.count > 9000 && a == b)
        #expect(try await two.context.db.run("SELECT 1 x FROM usage_inbox").isEmpty)
        #expect(try await two.engine.usageCursor(of: "x").cursor == 4900)
        // The same once more changes nothing.
        try await fill(two, pages(4200, each: 1200, again: 700)); #expect(try await all(two).filter { !$0.contains("hour=") } == b.filter { !$0.contains("hour=") })
    }
    @Test func aRestartGoesOnAfterTheLastPageThatCame() async throws {
        let m = try await UsageMac(), p = pages(5000, each: 1000); try await fill(m, Array(p[..<3]))
        #expect(try await m.engine.usageCursor(of: "x").cursor == 3000)
        let later = HistoryEngine(m.context, roots: [m.chats], usage: [], home: m.home, rest: 0); #expect(try await later.usageCursor(of: "x").cursor == 3000)
        #expect(try await m.context.db.run("SELECT 1 x FROM usage_request").isEmpty, "not half of it")
        // The other Mac went to sleep: what is here is counted, and is not called complete.
        try await later.settleUsage(from: "x", now: now); var r = try await m.report(); #expect(r.total.requests == 3000 && r.coverage.macs.last?.complete == false && r.coverage.macs.last?.to == nil)
        #expect(try await later.usageCursor(of: "x").cursor == 3000); for x in p[3...] { try await later.addUsage(x, from: "x", now: now) }
        r = try await m.report(); #expect(r.total.requests == 5000 && r.coverage.macs.last?.complete == true)
    }
    @Test func totalsStayWithEachPageUntilSettlement() async throws {
        let m = try await UsageMac(), db = m.context.db
        var p = pages(2100, each: 1000)
        for i in 0...1 {
            p[i].totals = [ToolTotal(chat: "s\(i)", began: now.addingTimeInterval(-60), until: now,
                                     models: [.init(name: "amber", tokens: .init(output: 10 + i))])]
            p[i].totalsNext = i + 1
        }
        try await fill(m, Array(p.prefix(2)))
        let later = HistoryEngine(m.context, roots: [m.chats], usage: [], home: m.home, rest: 0)
        let pending = try await later.usageCursor(of: "x")
        #expect(pending.cursor == 2000 && pending.totals == 0)
        #expect(try await db.get("usage_totals/x") == nil)
        #expect(try await db.run("SELECT 1 FROM usage_total").isEmpty)
        try await db.run("CREATE TRIGGER stop_totals BEFORE INSERT ON usage_total WHEN new.output=11 BEGIN SELECT raise(ABORT,'stop'); END")
        await #expect(throws: Database.SQLError.self) { try await later.settleUsage(from: "x", now: now) }
        #expect(try await db.get("usage_totals/x") == nil)
        #expect(try await db.run("SELECT 1 FROM usage_total").isEmpty)
        #expect(try await db.run("SELECT 1 FROM usage_inbox").count == 2)
        try await db.run("DROP TRIGGER stop_totals")
        // The last page carries no totals cursor.
        try await later.addUsage(p[2], from: "x", now: now)
        #expect(try await db.run("SELECT output FROM usage_total WHERE rev=0 ORDER BY output").compactMap { $0["output"]?.int } == [10, 11])
        #expect(try await db.get("usage_totals/x") == "2 b")
        let done = try await later.usageCursor(of: "x")
        #expect(done.cursor == 2100 && done.totals == 2)
        #expect(try await db.run("SELECT 1 FROM usage_inbox").isEmpty)
        #expect(try await m.report().total.requests == 2100)
    }

    @Test func aKeptPageThatCannotBeReadIsAskedForAgain() async throws {
        let m = try await UsageMac(), p = pages(3000, each: 1000); try await fill(m, Array(p[..<2])); try await m.context.db.run("UPDATE usage_inbox SET body=x'00' WHERE n=2")
        await #expect(throws: Failure.self) { try await m.engine.settleUsage(from: "x", now: now) }; #expect(try await m.engine.usageCursor(of: "x").cursor == 0)
        try await fill(m, p); #expect(try await m.report().total.requests == 3000)
        // SQLite also lists its own temp schema once the reader queue has been used.
        let schemas = try await m.context.db.run("PRAGMA database_list").map { $0["name"]?.string }
        #expect(schemas == ["main"] || schemas == ["main", "temp"])
    }
    /// The first full copy from another Mac wrote 2 GB for 127 MB. What is written is the side file and then the database.
    @Test func manyRequestsAreWrittenOnce() async throws {
        let m = try await UsageMac(); try await m.engine.usageCounter().prepare(); try await m.context.db.run("PRAGMA wal_checkpoint(TRUNCATE)")
        func size(_ s: String) throws -> Int { try FileManager.default.attributesOfItem(atPath: m.folder.appending(path: "db.sqlite" + s).path)[.size] as? Int ?? 0 }
        let before = try size(""); try await fill(m, pages(30_000, each: 2000)); let side = try size("-wal")
        try await m.context.db.run("PRAGMA wal_checkpoint(TRUNCATE)"); let added = try size("") - before
        #expect(added > 3_000_000 && side + added < added * 3, "\(side / 1000) KB beside \(added / 1000) KB"); #expect(try await m.report().total.requests == 30_000)
    }
}
