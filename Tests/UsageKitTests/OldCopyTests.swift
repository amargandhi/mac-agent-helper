import Foundation
import HelperCore
import SQLite3
import Testing
@testable import UsageKit

struct OldCopyTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var old: URL { root.appending(path: "old/helper.sqlite") }
    private var live: URL { root.appending(path: "helper.sqlite") }
    private let now = Date(timeIntervalSince1970: 1_798_700_000)        // 31 Dec 2026
    private let t0 = 1_798_300_000.0                                    // 26 Dec 2026

    /// An earlier copy as the helper left it, written out in full: no side file.
    private func makeOld(_ rows: [(String, Double, Double?, String)]) throws {
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open(old.path, &db) == SQLITE_OK, let db else { throw Failure(.failed, "open") }
        defer { sqlite3_close(db) }
        #expect(sqlite3_exec(db, "PRAGMA journal_mode=DELETE; CREATE TABLE sample(at REAL NOT NULL, series TEXT NOT NULL, value REAL, src TEXT NOT NULL DEFAULT '')", nil, nil, nil) == SQLITE_OK)
        for (series, at, value, src) in rows {
            let v = value.map { String($0) } ?? "NULL"
            #expect(sqlite3_exec(db, "INSERT INTO sample VALUES(\(at),'\(series)',\(v),'\(src)')", nil, nil, nil) == SQLITE_OK)
        }
    }
    private func done() { try? FileManager.default.removeItem(at: root) }

    @Test func addsOnlyWhatCameBeforeAndKeepsWhereFrom() async throws {
        defer { done() }
        let a = "usage/claude/1a2b3c4d5e/5h", b = "usage/codex/d37bbff67a/week", r = "resets/claude/1a2b3c4d5e/5h"
        try makeOld([
            (a, t0, 10, "claude get_usage"), (a, t0 + 600, 12, "peer"), (a, t0 + 1200, nil, "failed"),
            (a, t0 + 3600, 50, "claude get_usage"),                 // same time as this Mac's own first reading
            (a, t0 + 7200, 99, "claude get_usage"),                 // after it
            (r, t0, t0 + 18_000, "limits"),
            (b, t0 + 60, 3, "codex session"),                       // a limit this Mac has not read yet
            ("usage/nobody/x/5h", t0, 1, "peer"), ("usage/claude/a b/5h", t0, 1, "peer"), (a, t0 + 30, -4, "peer"),
            ("usage/claude/1a2b3c4d5e/week", 1_000, 1, "peer"), ("cpu/studio", t0, 30, "helper")
        ])
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try Database(path: live.path)
        try await db.atomically { d in try d.record(a, 40, at: Date(timeIntervalSince1970: t0 + 3600), src: "claude get_usage") }
        try await db.atomically { d in try d.record(a, 41, at: Date(timeIntervalSince1970: t0 + 7200), src: "claude get_usage") }

        let first = try await OldCopy.save(path: old.path, live: live, now: now, db: db)
        #expect(first.new == 4 && first.series == 2)                // three of a before this Mac's first, one of b
        #expect(first.later == 2 && first.already == 0 && first.skipped == 4)
        #expect(first.from == Date(timeIntervalSince1970: t0) && first.to == Date(timeIntervalSince1970: t0 + 1200))

        // This Mac's own readings are as they were.
        let own = try await db.run("SELECT at,value,src FROM sample WHERE series=? AND src<>? ORDER BY at", [.text(a), .text(OldCopy.source)])
        #expect(own.map { $0["value"]?.double } == [40, 41] && own.allSatisfy { $0["src"]?.string == "claude get_usage" })
        // The gap stays a gap, and the reset comes with its readings.
        let added = try await db.run("SELECT series,at,value FROM sample WHERE src=? ORDER BY series,at", [.text(OldCopy.source)])
        #expect(added.count == 5)
        #expect(added.contains { $0["series"]?.string == a && $0["at"]?.double == t0 + 1200 && $0["value"]?.double == nil })
        #expect(added.contains { $0["series"]?.string == r })
        // Where each one came from.
        let kept = try await db.run("SELECT series,at,was,f.file,imported FROM old_copy_reading r JOIN old_copy_file f ON f.id=r.file ORDER BY series,at")
        #expect(kept.count == 5 && kept.allSatisfy { $0["file"]?.string == old.path && $0["imported"]?.double == now.timeIntervalSince1970 })
        #expect(kept.first { $0["series"]?.string == a && $0["at"]?.double == t0 + 600 }?["was"]?.string == "peer")

        // The same copy again adds nothing; a reading that came before is not counted twice.
        let again = try await OldCopy.save(path: old.path, live: live, now: now, db: db)
        #expect(again.new == 0 && again.already == 4 && again.later == 2)
        #expect(try await db.run("SELECT count(*) n FROM sample WHERE src=?", [.text(OldCopy.source)]).first?["n"]?.int == 5)
        // The path is kept once for the file, not once for each reading.
        #expect(try await db.run("SELECT count(*) n FROM old_copy_file").first?["n"]?.int == 1)
    }

    /// Found in review: a `sample` that is a view over an endless query kept a core busy until the helper restarted. Only a plain table is read, and not for ever.
    @Test func onlyAPlainTableAndNotForEver() async throws {
        defer { done() }
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        var raw: OpaquePointer?
        #expect(sqlite3_open(old.path, &raw) == SQLITE_OK)
        #expect(sqlite3_exec(raw, """
            PRAGMA journal_mode=DELETE;
            CREATE VIEW sample AS WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n) SELECT 'usage/claude/x/5h' series, 1798300000.0 at, 1.0 value, 'peer' src FROM n WHERE i < 0
            """, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(raw)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try Database(path: live.path), began = Date()
        await #expect(throws: Failure.self) { try await OldCopy.save(path: old.path, live: live, now: now, db: db) }
        #expect(Date().timeIntervalSince(began) < 10)
        #expect(try await db.run("SELECT count(*) n FROM sample").first?["n"]?.int == 0)
        // A plain table whose column is worked out by SQLite in one step is refused too.
        try FileManager.default.removeItem(at: old)
        #expect(sqlite3_open(old.path, &raw) == SQLITE_OK)
        #expect(sqlite3_exec(raw, "PRAGMA journal_mode=DELETE; CREATE TABLE sample(series TEXT, at REAL, src TEXT, value REAL GENERATED ALWAYS AS (length(hex(zeroblob(10)))) VIRTUAL); INSERT INTO sample(series,at,src) VALUES('usage/claude/x/5h',1798300000,'peer')", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(raw)
        await #expect(throws: Failure.self) { try await OldCopy.save(path: old.path, live: live, now: now, db: db) }
    }

    /// Found in review: after limit records are cleared, a file's number is never given to another one.
    @Test func aFileNumberIsNeverUsedTwice() async throws {
        defer { done() }
        try makeOld([("usage/claude/1a2b3c4d5e/5h", t0, 10, "peer")])
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try Database(path: live.path)
        _ = try await OldCopy.save(path: old.path, live: live, now: now, db: db)
        let first = try await db.run("SELECT max(id) id FROM old_copy_file").first?["id"]?.int
        try await db.run("DELETE FROM old_copy_reading"); try await db.run("DELETE FROM old_copy_file"); try await db.run("DELETE FROM sample")
        _ = try await OldCopy.save(path: old.path, live: live, now: now, db: db)
        let second = try await db.run("SELECT max(id) id FROM old_copy_file").first?["id"]?.int
        #expect(first != nil && second != nil && second! > first!)
    }

    @Test func refusesWhatItCannotReadWhole() async throws {
        defer { done() }
        try makeOld([("usage/claude/1a2b3c4d5e/5h", t0, 10, "peer")])
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try Database(path: live.path)
        // A side file that still holds part of the copy.
        try Data(repeating: 1, count: 32).write(to: URL(fileURLWithPath: old.path + "-wal"))
        await #expect(throws: Failure.self) { try await OldCopy.save(path: old.path, live: live, now: now, db: db) }
        try FileManager.default.removeItem(atPath: old.path + "-wal")
        // This Mac's own database, a missing file, a link and a relative path.
        await #expect(throws: Failure.self) { try await OldCopy.save(path: live.path, live: live, now: now, db: db) }
        await #expect(throws: Failure.self) { try await OldCopy.save(path: root.appending(path: "none.sqlite").path, live: live, now: now, db: db) }
        let link = root.appending(path: "link.sqlite")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: old)
        await #expect(throws: Failure.self) { try await OldCopy.save(path: link.path, live: live, now: now, db: db) }
        await #expect(throws: Failure.self) { try await OldCopy.save(path: "old/helper.sqlite", live: live, now: now, db: db) }
        // The copy itself is left exactly as it was.
        #expect(!FileManager.default.fileExists(atPath: old.path + "-wal") && !FileManager.default.fileExists(atPath: old.path + "-shm"))
        #expect(try await db.run("SELECT count(*) n FROM sample").first?["n"]?.int == 0)
    }

    @Test func seriesNames() {
        #expect(OldCopy.usable("usage/antigravity/5e4d3c2b1a/5h-claude"))
        #expect(OldCopy.usable("resets/claude/1a2b3c4d5e/week-fable"))
        #expect(!OldCopy.usable("usage/claude/1a2b3c4d5e"))
        #expect(!OldCopy.usable("tokens/claude/x/y"))
        #expect(!OldCopy.usable("usage/claude/A B/5h"))
    }
}
