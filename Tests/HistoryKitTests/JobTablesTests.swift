import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct JobTablesTests {
    private let columns = [
        "job_start": "run mac segment at head branch dirty flags end_at end_head end_dirty files added removed",
        "job_commit": "run mac segment sha at files added removed",
        "job_test": "run mac segment call family result ran passed failed skipped at",
        "job_rules": "id hash kind name bytes",
        "job_rule_use": "run mac segment rule at"
    ]

    @Test func onlyTheFieldsMissingFromTheRun() async throws {
        let db = try Database(path: ":memory:")
        try await JobTables.prepare(db)
        let tables = try await db.run("SELECT name FROM sqlite_master WHERE type='table' AND name GLOB 'job_*'")
        #expect(Set(tables.compactMap { $0["name"]?.string }) == Set(columns.keys))
        #expect(Set(JobTables.names) == Set(columns.keys))
        for (name, expected) in columns {
            let rows = try await db.run("SELECT name FROM pragma_table_info(?) ORDER BY cid", [.text(name)])
            #expect(rows.compactMap { $0["name"]?.string }.joined(separator: " ") == expected, "\(name)")
        }
    }

    @Test func theLongestRowsFit() async throws {
        let db = try Database(path: ":memory:"), n = Int32.max, at = 1_780_000_000.25
        try await JobTables.prepare(db)
        // Fractions make SQLite store both dates in full. A second id equal to the first would be left out.
        for (digits, limit) in [(64, 36), (40, 60)] {
            let head = String(repeating: "a", count: digits), end = String(repeating: "b", count: digits)
            let branch = String(repeating: "é", count: limit / 2)
            #expect(JobTables.branch(branch, beside: head) == branch)
            #expect(JobTables.branch(branch + "x", beside: head) == nil)
            let a = try #require(JobTables.bytes(head)), b = try #require(JobTables.bytes(end))
            #expect(a.count == digits / 2 && b.count == digits / 2)
            try await db.run("""
                INSERT INTO job_start VALUES(\(n),\(n),0,?,?,?,99999,511,?,?,99999,99999,99999999,99999999)
                """, [.real(at), .blob(a), .text(branch), .real(at + 120), .blob(b)])
            try await Self.checkSize("job_start", db)
            try await db.run("DELETE FROM job_start")
        }
        try await db.run("INSERT INTO job_commit VALUES(\(n),\(n),0,?,?,99999,99999999,99999999)", [.text(String(repeating: "f", count: 40)), .real(at)])
        try await db.run("INSERT INTO job_test VALUES(\(n),\(n),0,\(n),6,2,99999999,33333333,33333333,33333333,?)", [.real(at)])
        try await db.run("INSERT INTO job_rules VALUES(\(n),zeroblob(16),5,?,\(n))", [.text(String(repeating: "s", count: 40))])
        try await db.run("INSERT INTO job_rule_use VALUES(\(n),\(n),0,\(n),?)", [.real(at)])
        for name in columns.keys where name != "job_start" { try await Self.checkSize(name, db) }
    }

    private static func checkSize(_ name: String, _ db: isolated Database) throws {
        let row = try db.run("SELECT max(mx_payload) bytes FROM dbstat WHERE name=?", [.text(name)])
        let bytes = try #require(row.first?["bytes"]?.int)
        #expect((1...160).contains(bytes), "\(name) took \(bytes) bytes")
    }

    private static func snapshot(_ db: isolated Database, older: Bool) throws -> [String] {
        var result: [String] = []
        for row in try db.run("SELECT *,quote(sql) definition FROM sqlite_master ORDER BY type,name") {
            let table = try #require(row["tbl_name"]?.string)
            if older && JobTables.names.contains(table) { continue }
            let definition = try #require(row["definition"]?.string)
            result.append("\(row["type"]?.string ?? "") \(row["name"]?.string ?? "") \(table) \(row["rootpage"]?.int ?? -1) \(definition)")
            guard row["type"]?.string == "table" else { continue }
            // The new version number is the one new row in an old table.
            let whereClause = older && table == "kv" ? " WHERE k<>'job_tables'" : ""
            let count = try db.run("SELECT count(*) n FROM \"\(table)\"\(whereClause)")
            result.append(String(try #require(count.first?["n"]?.int)))
        }
        return result
    }

    @Test func preparingAddsOnlyTheFiveTablesAndTheirVersion() async throws {
        let m = try await UsageMac(), db = m.context.db
        try m.write([prompt + assistant(5)], end: "")
        _ = await m.engine.index(deadline: 30); try await m.count(); await m.engine.joinRuns(nil, deadline: 30)
        try await HistoryTables.prepare(db)
        // Leave a counted, searchable chat and all the old tables in place.
        for name in columns.keys { try await db.run("DROP TABLE \(name)") }
        try await db.run("DELETE FROM kv WHERE k='job_tables'")
        try #require(try await db.run("SELECT * FROM usage_request").count == 1)
        try #require(try await db.run("SELECT * FROM history_messages").isEmpty == false)
        let before = try await Self.snapshot(db, older: true)
        try await JobTables.prepare(db)
        #expect(try await Self.snapshot(db, older: true) == before)
        #expect(try await db.get("job_tables") == "1")
        try await db.run("INSERT INTO job_start(run,mac,segment,at,flags) VALUES(7,3,0,2,0)")
        let once = try await Self.snapshot(db, older: false)
        let changes = try await db.run("SELECT total_changes() n").first?["n"]?.int
        try await JobTables.prepare(db)
        #expect(try await Self.snapshot(db, older: false) == once)
        #expect(try await db.run("SELECT total_changes() n").first?["n"]?.int == changes)
    }

    @Test func anOlderReaderCanSaveTheMarkAgain() throws {
        struct OldMark: Codable {
            struct State: Codable { var tool: Provider? = nil, run: String? = nil, fast: Bool, records: Bool, forked: Bool }
            var offset: Int64, skipping: Bool, state: State
        }
        var mark = UsageMark()
        mark.offset = 4097; mark.state.tool = .codex; mark.state.run = "r1"; mark.state.fast = true
        mark.state.job = JobState(open: [.init(id: "a", what: 1, family: 3)], calls: 2, rules: [45])
        let saved = try JSONEncoder().encode(mark)
        #expect(try JSONDecoder().decode(UsageMark.self, from: saved).state.job == mark.state.job)
        let old = try JSONDecoder().decode(OldMark.self, from: saved)
        #expect(old.offset == 4097 && old.state.run == "r1" && old.state.fast)
        let back = try JSONDecoder().decode(UsageMark.self, from: JSONEncoder().encode(old))
        #expect(back.offset == mark.offset && back.state.tool == .codex && back.state.run == "r1")
        #expect(back.state.fast && back.state.job == nil)
    }
}
