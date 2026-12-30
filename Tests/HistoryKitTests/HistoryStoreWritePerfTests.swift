import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// What the save of a few new lines writes, and that it leaves the same behind as replacing whole rows did.
struct HistoryStoreWritePerfTests {
    private let f: Fixture
    private var db: Database { f.context.db }

    init() async throws {
        f = try Fixture()
        try await f.engine.prepare()
    }

    private func path(_ n: Int) -> String { "/made-up/projects/-work-Park/\(n)-orchard-chat.jsonl" }

    private func chat(_ n: Int, _ step: Int, path other: String? = nil, last: Double? = nil, title: String = "Paint the gate",
                      says: String? = nil) async throws -> SavedChat {
        var state = Checkpoint()
        state.id = "run\(n)"; state.tool = "claude"; state.offset = Int64(1000 + step); state.tail = String(repeating: "t", count: 64)
        state.started = 1000; state.last = last ?? Double(2000 + step); state.project = "Park"; state.model = "amber"; state.title = title; state.author = "owner"
        state.lines = (0..<6).map { "line-\($0)-of-the-chat-as-a-hash" }
        var batch = Batch()
        if let says { batch.messages = [.init(id: "m\(step)", kind: "answer", author: "agent", at: Double(2000 + step), body: says)] }
        let file = TranscriptFile(url: URL(fileURLWithPath: other ?? path(n)), size: Int64(5000 + step), modified: Double(3000 + step))
        return SavedChat(file: file, state: state, batch: batch, reset: false, complete: true, generation: try await db.get("records.change"))
    }

    /// Few enough that each index of the runs is a single page, so its number says whether it was written.
    private func fill(_ count: Int = 20) async throws {
        var group: [SavedChat] = []
        for n in 0..<count { group.append(try await chat(n, 0, says: "Walk to the harbour \(n)")) }
        let outcomes = try await HistoryStore.save(db, group: group)
        try #require(outcomes.allSatisfy { $0 == .saved })
        try await db.run("INSERT OR IGNORE INTO usage_name(text) SELECT id FROM history_runs")
        try await db.run("DELETE FROM run_dirty")
    }

    private func number(_ sql: String, _ values: [Database.Value] = []) async throws -> Int64? {
        try await db.run(sql, values).first?["n"]?.int
    }
    private func fileRow(_ n: Int) async throws -> Int64? { try await number("SELECT rowid n FROM history_files WHERE path=?", [.text(path(n))]) }
    private func runRow(_ n: Int) async throws -> Int64? { try await number("SELECT rowid n FROM history_runs WHERE id=?", [.text("run\(n)")]) }
    private func waits(_ n: Int) async throws -> Bool {
        try await !db.run("SELECT 1 x FROM run_dirty d JOIN usage_name u ON u.id=d.run WHERE u.text=?", [.text("run\(n)")]).isEmpty
    }
    /// The numbers of the pages in SQLite's side file, which is emptied before. Each has a heading of 24 bytes that begins with its number.
    private func written(_ work: () async throws -> Void) async throws -> [Int64] {
        let size = Int(try #require(try await number("SELECT page_size n FROM pragma_page_size")))
        try await db.run("PRAGMA wal_checkpoint(TRUNCATE)")
        try await work()
        let log = [UInt8](try Data(contentsOf: f.directory.appending(path: "db.sqlite-wal")))
        return stride(from: 32, to: log.count, by: 24 + size).map { at in log[at..<at + 4].reduce(0) { $0 << 8 | Int64($1) } }
    }
    private func root(_ name: String) async throws -> Int64 {
        try #require(try await number("SELECT rootpage n FROM sqlite_master WHERE name=?", [.text(name)]))
    }

    /// Lines of tools are most of what an agent writes. They change the last date of a chat, and neither its id nor its path.
    @Test(arguments: [1, 4]) func onlyTheDateOfARunIsWritten(chats: Int) async throws {
        try await fill()
        let id = try await root("sqlite_autoindex_history_runs_1"), path = try await root("sqlite_autoindex_history_runs_2")
        let recent = try await root("history_recent"), found = try await root("sqlite_autoindex_history_files_1")
        for step in 1...6 {
            var group: [SavedChat] = []
            for n in 0..<chats { group.append(try await chat(n * 3, step)) }
            let these = group
            let pages = try await written {
                let results = try await HistoryStore.save(db, group: these)
                #expect(results == Array(repeating: .saved, count: chats))
            }
            #expect(!pages.contains(id) && !pages.contains(path), "\(pages)")
            #expect(pages.contains(recent) && pages.contains(found), "the last date and the new number of the checkpoint")
        }
        #expect(try await db.run("PRAGMA integrity_check").first?["integrity_check"]?.string == "ok")
    }

    @Test func aRunStaysInItsPlaceAndACheckpointGetsAHigherNumber() async throws {
        try await fill()
        let place = try await runRow(5)
        var last = try #require(try await fileRow(5))
        for step in 1...12 {
            if step % 3 == 0 { _ = try await HistoryStore.save(db, try await chat(6, step)) }
            let saved = try await HistoryStore.save(db, try await chat(5, step, title: step > 6 ? "Mend the roof" : "Paint the gate", says: step % 4 == 0 ? "Lantern \(step)" : nil))
            #expect(saved.outcome == .saved)
            let now = try #require(try await fileRow(5))
            #expect(now > last); last = now
            #expect(try await number("SELECT max(rowid) n FROM history_files") == now)
            let row = try #require(try await db.run("SELECT f.size,f.modified,r.last_seen,r.title FROM history_files f JOIN history_runs r ON r.path=f.path WHERE r.id='run5'").first)
            #expect(row["size"]?.int == Int64(5000 + step) && row["modified"]?.double == Double(3000 + step))
            #expect(row["last_seen"]?.double == Double(2000 + step) && row["title"]?.string == (step > 6 ? "Mend the roof" : "Paint the gate"))
        }
        #expect(try await runRow(5) == place)
        #expect(try await number("SELECT count(*) n FROM history_files") == 20)
        #expect(try await db.run("SELECT 1 FROM history_mask_due").isEmpty)
        #expect(try await number("SELECT count(*) n FROM history_messages WHERE run='run5'") == 4)
        #expect(try await db.run("SELECT id FROM history_runs ORDER BY last_seen DESC LIMIT 2").compactMap { $0["id"]?.string }.sorted() == ["run5", "run6"])
    }

    @Test func onlyNewsIsJoinedAgain() async throws {
        try await fill()
        _ = try await HistoryStore.save(db, try await chat(3, 1))
        #expect(try await waits(3), "a new date")
        try await db.run("DELETE FROM run_dirty")
        // The file is longer, but no line in it had a message or a date.
        let before = try #require(try await fileRow(3))
        #expect(try await HistoryStore.save(db, try await chat(3, 2, last: 2001)).outcome == .saved)
        #expect(try await number("SELECT size n FROM history_files WHERE path=?", [.text(path(3))]) == 5002)
        let after = try #require(try await fileRow(3))
        #expect(after > before)
        #expect(try await db.run("SELECT 1 FROM run_dirty").isEmpty)
        // A message can be as old as the last one.
        _ = try await HistoryStore.save(db, try await chat(3, 3, last: 2001, says: "Meadow"))
        #expect(try await waits(3), "a message")
        try await db.run("DELETE FROM run_dirty")
        _ = try await HistoryStore.save(db, try await chat(3, 4, last: 2001, title: "Mend the roof"))
        #expect(try await waits(3), "a title")
        try await db.run("DELETE FROM run_dirty")
        // Read from its beginning again: the counts beside it may be others now.
        var again = try await chat(3, 5, last: 2001, title: "Mend the roof"); again.state.kept = 0
        _ = try await HistoryStore.save(db, again)
        #expect(try await waits(3), "a reread")
    }

    @Test func aNewerCopyStillTakesTheRunOver() async throws {
        try await fill()
        let copy = "/made-up/archive/4-orchard-chat.jsonl"
        #expect(try await HistoryStore.save(db, try await chat(4, 9, path: copy, says: "Meadow")).outcome == .saved)
        #expect(try await db.run("SELECT path FROM history_runs WHERE id='run4'").compactMap { $0["path"]?.string } == [copy])
        #expect(try await number("SELECT count(*) n FROM history_runs") == 20)
        #expect(try await number("SELECT count(*) n FROM history_files") == 21)
        #expect(try await waits(4))
        #expect(try await db.run("SELECT body FROM history_fts JOIN history_messages ON seq=history_fts.rowid WHERE run='run4'").compactMap { $0["body"]?.string } == ["Meadow"])
        // The older one gives way, and does not take the row back.
        for step in 1...2 { #expect(try await HistoryStore.save(db, try await chat(4, step)).outcome == .shadowed) }
        #expect(try await db.run("SELECT path FROM history_runs WHERE id='run4'").compactMap { $0["path"]?.string } == [copy])
        #expect(try await number("SELECT count(*) n FROM history_files") == 21)
    }

    @Test func aSaveThatFailsLeavesBothRowsAsTheyWere() async throws {
        try await fill()
        _ = try await HistoryStore.save(db, try await chat(2, 1))
        let files = "SELECT rowid,path,size,modified,complete,hex(state) state FROM history_files ORDER BY rowid"
        func said(_ sql: String) async throws -> [String] { try await db.run(sql).map { r in r.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "|") } }
        let before = try await said(files), runs = try await said("SELECT * FROM history_runs ORDER BY id")
        for stop in ["BEFORE INSERT ON history_files WHEN new.size=5002", "BEFORE UPDATE ON history_runs WHEN new.last_seen=2002"] {
            try await db.run("CREATE TEMP TRIGGER stop_save \(stop) BEGIN SELECT RAISE(ABORT,'stop'); END")
            await #expect(throws: Database.SQLError.self) { _ = try await HistoryStore.save(db, try await chat(2, 2, says: "Viaduct")) }
            #expect(try await said(files) == before); #expect(try await said("SELECT * FROM history_runs ORDER BY id") == runs)
            // Beside others only the one that cannot be saved is left out.
            #expect(try await HistoryStore.save(db, group: [try await chat(2, 2, says: "Viaduct")]) == [.failed])
            #expect(try await said(files) == before); #expect(try await said("SELECT * FROM history_runs ORDER BY id") == runs)
            try await db.run("DROP TRIGGER stop_save")
        }
        #expect(try await db.run("SELECT 1 FROM history_messages WHERE mid='m2'").isEmpty)
        #expect(try await HistoryStore.save(db, try await chat(2, 2, says: "Viaduct")).outcome == .saved)
        #expect(try await db.run("SELECT rowid FROM history_fts WHERE history_fts MATCH 'viaduct'").count == 1)
    }
}
