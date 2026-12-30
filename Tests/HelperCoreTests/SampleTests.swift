import Foundation
import Testing
@testable import HelperCore

@Suite struct SampleTests {
    static let names = ["cpu/pro", "cpu/mini", "cpu/", "cpu", "cpu0", "cpu./x", "CPU/pro", "usage/claude/é/5h", "usage/claude/e\u{301}/5h", "usage/claude/a_b/5h", "usage/claude/a%/week", "disk/mac/net:unas/share", "disk/mac/🗂/x", "disk/mac2/x", "état/pro"]
    @Test func aPrefixFindsTheSameNamesThroughTheIndex() async throws {
        let db = try Database(path: ":memory:")
        for n in Self.names { for i in 0..<5 { try await db.record(n, Double(i)) } }
        for p in ["cpu/", "cpu", "usage/", "usage/claude/", "usage/claude/é/", "usage/claude/a_b/", "usage/claude/a%/", "disk/mac/", "disk/mac/net:unas/", "disk/", "état/", "usage/claude/e\u{301}", "usage/claude/é", "none/", "/", ""] {
            let old = try await db.run("SELECT DISTINCT series FROM sample WHERE substr(series,1,length(?))=?", [.text(p), .text(p)]).compactMap { $0["series"]?.string }
            #expect(try await db.seriesNames(prefix: p) == old, "\(p)")
        }
        // An accent written on its own counts as one character for Swift and as two for SQLite.
        try await db.record("disk/mini/net:box/Cafe\u{301}", 1); for p in ["disk/mini/net:box/Cafe\u{301}", "disk/mini/net:box/Ca"] { #expect(try await db.seriesNames(prefix: p) == ["disk/mini/net:box/Cafe\u{301}"]) }; #expect(try await db.seriesNames(prefix: "disk/mini/net_box/C").isEmpty)
        let plan = try await db.run("EXPLAIN QUERY PLAN SELECT MIN(series) FROM sample WHERE series>=? AND series<?", [.text("cpu/"), .text("cpu0")]).compactMap { $0["detail"]?.string }
        #expect(plan.contains { $0.hasPrefix("SEARCH") } && !plan.contains { $0.hasPrefix("SCAN") })
    }
    @Test func pointsKeepGapsOrderAndBothEnds() async throws {
        let db = try Database(path: ":memory:"), t = Date(timeIntervalSince1970: 1_800_000_000)
        for (i, v) in [(3, 3.5), (1, nil), (2, 0), (0, 1), (4, 9)] as [(Double, Double?)] { try await db.record("cpu/a", v, at: t.addingTimeInterval(i)) }
        try await db.record("cpu/b", 7, at: t); try await db.run("INSERT INTO sample VALUES(?,'cpu/a',?,'')", [.real(t.timeIntervalSince1970 + 2.5), .int(6)])
        try await db.record("cpu/z", -0.0, at: t); #expect(try await db.points("cpu/z", from: t, to: t).first?.value?.sign == .plus)
        let p = try await db.points("cpu/a", from: t, to: t.addingTimeInterval(3))
        #expect(p.map(\.value) == [1, nil, 0, 6, 3.5] && p.map { $0.at.timeIntervalSince(t) } == [0, 1, 2, 2.5, 3])
    }
    @Test func aTransactionUsesAStatementAgainAndSoDoesTheNext() async throws {
        let db = try Database(path: ":memory:"); try await db.run("CREATE TABLE t(k TEXT PRIMARY KEY, v, w)")
        let before = await db.prepared, long = String(repeating: "é", count: 5000)
        func values(_ i: Int) -> (Database.Value, Database.Value) { switch i % 5 { case 0: (.text(long), .null); case 1: (.blob(Data([1, 2, UInt8(i % 250)])), .text("")); case 2: (.null, .real(1.5)); case 3: (.int(Int64(i)), .blob(Data())); default: (.text("s"), .int(0)) } }
        try await db.transaction { d in for i in 0..<100 { let (v, w) = values(i), back = try d.run("INSERT INTO t VALUES(?,?,?) RETURNING k", [.text("\(i)"), v, w]).first?["k"]?.string; #expect(back == "\(i)") } }
        #expect(await db.prepared - before == 3)     // begin, insert, commit
        let rows = try await db.run("SELECT * FROM t"); #expect(rows.count == 100)
        for r in rows { let i = Int(r["k"]!.string!)!; switch i % 5 { case 0: #expect(r["v"]?.string == long && r["w"]?.string == nil && r["w"]?.double == nil); case 1: #expect(r["w"]?.string == ""); case 2: #expect(r["v"]?.string == nil && r["v"]?.int == nil && r["w"]?.double == 1.5); case 3: #expect(r["v"]?.int == Int64(i)); if case .blob(let d)? = r["w"] { #expect(d.isEmpty) }; default: #expect(r["v"]?.string == "s" && r["w"]?.int == 0) } }
        // A clash half way undoes everything, and the next one works.
        await #expect(throws: Database.SQLError.self) { try await db.transaction { d in for i in [200, 201, 5, 202] { try d.run("INSERT INTO t VALUES(?,?,?)", [.text("\(i)"), .null, .null]) } } }
        #expect(try await db.run("SELECT COUNT(*) AS n FROM t").first?["n"]?.int == 100)
        await #expect(throws: Database.SQLError.self) { try await db.run("INSERT INTO t VALUES(?,1,1)", [.text("x"), .text("one too many")]) }
        try await db.transaction { d in for i in 300..<340 { try d.run("INSERT INTO t VALUES(?,?,?)", [.text("\(i)"), .null, .null]); _ = try d.run("SELECT \(i) AS n") } }
        try await db.run("DROP TABLE t"); try await db.transaction { d in try d.run("CREATE TABLE t(k)"); try d.run("INSERT INTO t VALUES(?)", [.int(1)]); try d.run("ALTER TABLE t ADD COLUMN z DEFAULT 7"); let z = try d.run("SELECT * FROM t").first?["z"]?.int; #expect(z == 7) }
        // The next one makes only its begin and commit, also when a column came in between, and a table that went is an error only for its own words.
        func one(_ d: isolated Database, _ i: Int64) throws -> Database.Value? { try d.run("INSERT INTO t(k) VALUES(?)", [.int(i)]); return try d.run("SELECT * FROM t WHERE k=?", [.int(i)]).first?["y"] }
        try await db.transaction { d in _ = try one(d, 2) }; let made = await db.prepared
        try await db.transaction { d in _ = try one(d, 3) }; #expect(await db.prepared - made == 2)
        try await db.run("ALTER TABLE t ADD COLUMN y DEFAULT 5"); try await db.transaction { d in let y = try one(d, 4)?.int; #expect(y == 5) }
        try await db.run("DROP TABLE t"); await #expect(throws: Database.SQLError.self) { try await db.transaction { d in _ = try one(d, 5) } }
        try await db.run("CREATE TABLE t(k, y)"); try await db.transaction { d in let y = try one(d, 6)?.int; #expect(y == nil) }; await db.shrink()
        #expect(try await db.run("SELECT COUNT(*) AS n FROM t").first?["n"]?.int == 1)
    }
    /// Zero is said when the row was there and nothing about it was new, whatever a trigger did.
    @Test func howManyRowsAStatementChanged() async throws {
        let db = try Database(path: ":memory:"); try await db.run("CREATE TABLE t(k PRIMARY KEY, v)"); try await db.run("CREATE TABLE u(k)")
        try await db.run("CREATE TRIGGER g BEFORE INSERT ON t BEGIN INSERT INTO u VALUES(new.k); END")
        let put = "INSERT INTO t VALUES(?1,?2) ON CONFLICT(k) DO UPDATE SET v=excluded.v WHERE excluded.v>v"
        try await db.transaction { d in for (k, v, n) in [(1, 5, 1), (1, 5, 0), (1, 6, 1), (2, 1, 1), (1, 2, 0)] as [(Int64, Int64, Int)] { let c = try d.changes(put, [.int(k), .int(v)]); #expect(c == n) } }
        #expect(try await db.changes("UPDATE t SET v=0") == 2)
    }
}
