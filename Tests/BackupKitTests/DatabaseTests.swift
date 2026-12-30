import Foundation
import Testing
import HelperCore
import SQLite3
@testable import BackupKit

struct DatabaseTests {
    @Test func messageBookmarksAndThreads() async throws {
        let f = try Fixture()
        defer { f.clean() }
        let url = f.source.appending(path: "statev2.sqlite")
        let db = try Database(path: url.path)
        try await db.run("CREATE TABLE projection_thread_messages(message_id TEXT,thread_id TEXT,role TEXT,text TEXT,context_json TEXT)")
        try await db.run("CREATE TABLE orchestration_v2_projection_messages(thread_id TEXT, search_text TEXT,payload_json TEXT)")
        try await db.run("INSERT INTO projection_thread_messages VALUES('1','a','user','hello','marker')")
        try await db.run(#"INSERT INTO orchestration_v2_projection_messages VALUES('b',NULL,'{"text":"world","unrelated":"marker"}')"#)
        let engine = BackupEngine(sources: ["t3": f.source], destination: f.destination)
        #expect(try await engine.backup().sources.first?.saved == 2)
        try await db.run("INSERT INTO projection_thread_messages VALUES('2','a','assistant','reply','marker')")
        #expect(try await engine.backup().sources.first?.saved == 3)
        _ = try await engine.backup()
        let entries = try f.entries("t3")
        #expect(entries.count == 3)
        #expect(entries.allSatisfy { $0.parts.allSatisfy { $0.name.hasSuffix(".lzfse") } })
        let all = try await f.restore(engine, id: "t3")
        #expect(all.split(separator: "\n").count == 3)
        #expect(!all.contains("marker"))
        let thread = try await f.restore(engine, id: "t3/a")
        #expect(thread.contains("hello") && thread.contains("reply") && !thread.contains("world"))
    }

    @Test func antigravityWAL() async throws {
        let f = try Fixture()
        defer { f.clean() }
        let db = try Database(path: f.source.appending(path: "chat.db").path)
        try await db.run("CREATE TABLE steps(n INTEGER)")
        try await db.run("INSERT INTO steps VALUES(42)")
        let engine = BackupEngine(sources: ["antigravity": f.source], destination: f.destination)
        #expect(try await engine.backup().health == .ok)
        let file = try await engine.restore("chat", to: f.base.appending(path: "restore"))
        let restored = try Database(path: file.path)
        #expect(try await restored.run("SELECT n FROM steps").first?["n"]?.int == 42)
    }

    @Test func noMessageTablesIsUnhealthy() async throws {
        let f = try Fixture()
        defer { f.clean() }
        let file = f.source.appending(path: "statev2.sqlite")
        _ = try Database(path: file.path)
        let engine = BackupEngine(sources: ["t3": file], destination: f.destination)
        let report = try await engine.backup()
        #expect(report.health == .problem)
        #expect(report.sources.first?.oldestUnprotected != nil)
        #expect(try f.entries("t3").isEmpty)
    }
}

extension DatabaseTests {
    @Test func pagedExportDetectsGapsBelowBookmark() async throws {
        let f = try Fixture()
        defer { f.clean() }
        let url = f.source.appending(path: "statev2.sqlite")
        let db = try Database(path: url.path)
        try await db.run("CREATE TABLE projection_thread_messages(text TEXT, created_at TEXT)")
        try await db.run("""
            WITH RECURSIVE series(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM series WHERE n<520)
            INSERT INTO projection_thread_messages SELECT 'line', '2020-01-01T00:00:00Z' FROM series
            """)
        let engine = BackupEngine(sources: ["t3": url], destination: f.destination)
        #expect(try await engine.backup().sources.first?.saved == 520)
        try await db.run("DELETE FROM projection_thread_messages WHERE rowid=10")
        try await db.run("INSERT INTO projection_thread_messages VALUES('new','2020-01-01T00:00:00Z')")
        let status = await engine.status()
        #expect(status.health == .problem)
        #expect(status.sources.first?.oldestUnprotected == ISO8601DateFormatter().date(from: "2020-01-01T00:00:00Z"))
        let run = try await engine.backup()
        #expect(run.health == .problem)
        #expect(run.sources.first?.saved == 520)
        #expect(try await f.restore(engine, id: "t3").split(separator: "\n").count == 521)
    }
}
