import Foundation
import HelperCore
import Testing
@testable import HistoryKit

private actor SearchShelf: CopyService {
    private(set) var tried: [String] = []
    private var away = true
    var duringRead: (@Sendable () async throws -> Void)?
    func change(_ f: @escaping @Sendable () async throws -> Void) { duringRead = f }
    func reconnect() { away = false }
    func lines(_ id: String, _ line: @escaping @Sendable (Data) -> Void) async throws {
        tried.append(id)
        if away && id.hasPrefix("z") { throw Failure(.notMet, "Offline.") }
        line(Data(#"{"type":"user","uuid":"u","sessionId":"s","message":{"role":"user","content":"Meadow 日本 [removed] CanaryTrail7"}}"#.utf8))
        try await duringRead?()
    }
    func status() async -> CopiesStatus { CopiesStatus() }
    func accept(_ why: String) async throws -> CopyJob { throw Failure(.failed, "") }
    func run(_ why: String, progress: @escaping @Sendable (String) -> Void) async -> CopiesStatus { CopiesStatus() }
    func stop() async {}
    func look() async -> Bool { !away }
    func check(_ place: StorageRoot) async throws {}
    func leave() async throws -> CopiesStatus { CopiesStatus() }
    func restore(_ version: String, to folder: URL) async throws -> URL { folder }
    func deleteExpired() async throws -> Int { 0 }
    func week(_ span: DateInterval) async throws -> HistoryWeek { throw Failure(.failed, "") }
}

@Suite struct SavedCopyMaskAndQueueTests {
    private func insert(_ db: Database, _ id: String, record: String = #"{"rules":2}"#, time: Double = 1) async throws {
        try await db.run("""
            INSERT INTO copies_version(id,place,mac,provider,kind,key,chat,title,project,copied,checked,waiting,bytes,record)
            VALUES(?,'ssd','m','claude','chats',?,?,'Map [removed] CanaryTrail7','Park [removed] CanaryTrail7',?,1,0,10,?)
            """, [.text(id), .text(id), .text(id), .real(time), .text(record)])
    }

    @Test(arguments: [#"{"rules":2}"#, "", "{}", #"{"rules":"3"}"#])
    func ambiguousWordsNeverReachEitherIndex(record: String) async throws {
        let f = try Fixture(), db = f.context.db
        try await HistoryTables.prepare(db)
        try await insert(db, "a", record: record)
        try #require(await f.engine.index(copies: SearchShelf(), deadline: 20))
        for table in ["copies_fts", "copies_words"] {
            #expect(try await db.run("SELECT rowid FROM \(table) WHERE \(table) MATCH 'canarytrail7'").isEmpty)
        }
        let hit = try #require(try await f.engine.find(copies: CopySearch(words: "meadow"), here: [], titles: [:]).items.first)
        #expect(hit.title == "Map" && hit.project == "Park")
        #expect(hit.snippet?.contains("CanaryTrail7") == false)
        #expect(try await f.engine.find(copies: CopySearch(words: "canarytrail7"), here: [], titles: [:]).items.isEmpty)
    }

    @Test func alreadyIndexedAndRollbackCopiesAreRepairedOffline() async throws {
        let f = try Fixture(), db = f.context.db
        _ = await f.engine.ready()
        try await insert(db, "a")
        try await db.run("INSERT INTO copies_text(seq,key) VALUES(1,'a')")
        for _ in 0..<2 {
            try await db.run("INSERT OR REPLACE INTO copies_fts(rowid,body) VALUES(1,'Meadow 日本 [removed] CanaryTrail7')")
            try await db.run("INSERT OR REPLACE INTO copies_indexed VALUES('m/a','a')")
            try await db.run("INSERT OR IGNORE INTO copies_words_due VALUES(1)")
            try #require(try await WordIndex.copies.work(db, until: .infinity, rest: 0))
            for table in ["copies_fts", "copies_words"] {
                try #require(try await db.run("SELECT rowid FROM \(table) WHERE \(table) MATCH 'canarytrail7'").count == 1)
            }
            let hit = try await f.engine.find(copies: CopySearch(words: "meadow"), here: [], titles: [:])
            #expect(hit.items.first?.snippet?.contains("CanaryTrail7") == false)
            try #require(try await WordIndex.copies.work(db, until: .infinity, rest: 0))
            for table in ["copies_fts", "copies_words"] {
                #expect(try await db.run("SELECT rowid FROM \(table) WHERE \(table) MATCH 'canarytrail7'").isEmpty)
            }
        }
    }

    @Test(arguments: [49, 50, 51])
    func passesTiedOfflineRowsThenWrapsAndRetries(blocked: Int) async throws {
        let f = try Fixture(), db = f.context.db, shelf = SearchShelf()
        try await HistoryTables.prepare(db)
        for i in 0..<blocked { try await insert(db, "z\(i)") }
        try await insert(db, "a")
        #expect(await f.engine.index(copies: shelf, deadline: 20) == false)
        let first = await shelf.tried
        #expect(first.count <= 50 && Set(first).count == first.count)
        try await insert(db, "new", time: 2)
        #expect(await f.engine.index(copies: shelf, deadline: 20) == false)
        let partial = try await f.engine.find(copies: CopySearch(words: "meadow"), here: [], titles: [:])
        #expect(!partial.complete && Set(partial.items.map(\.id)) == ["new", "a"])
        await shelf.reconnect()
        #expect(await f.engine.index(copies: shelf, deadline: 20))
        #expect(try await db.run("SELECT version FROM copies_indexed").count == blocked + 2)
    }

    @Test(arguments: ["clear", "damage", "cancel", "supersede"])
    func invalidatedReadCannotPublish(_ change: String) async throws {
        let f = try Fixture(), db = f.context.db, shelf = SearchShelf()
        try await HistoryTables.prepare(db)
        try await insert(db, "a")
        await shelf.change {
            switch change {
            case "clear": try await db.run("DELETE FROM copies_version")
            case "damage": try await db.run("UPDATE copies_version SET damaged=1")
            case "supersede":
                try await db.run("""
                    INSERT INTO copies_version(id,place,mac,provider,kind,key,chat,title,copied,checked,waiting,bytes,record)
                    VALUES('b','ssd','m','claude','chats','a','a','Map',2,2,0,10,'{}')
                    """)
            default: withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        let engine = f.engine
        let task = Task { await engine.index(copies: shelf, deadline: 20) }
        _ = await task.value
        #expect(await shelf.tried == ["a"])
        for table in ["copies_text", "copies_indexed", "copies_fts"] {
            #expect(try await db.run("SELECT 1 FROM \(table)").isEmpty)
        }
    }
}
