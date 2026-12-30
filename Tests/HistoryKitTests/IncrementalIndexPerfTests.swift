import Foundation
import HelperCore
import Testing
@testable import HistoryKit

struct IncrementalIndexPerfTests {
    // read() always stats the file again, including when the queued size is stale.
    private func read(_ indexer: HistoryIndexer, _ url: URL, atMost: Int64 = .max) async -> HistoryIndexer.Result {
        let file = TranscriptFile(url: url, size: 0, modified: 0)
        return await indexer.read([file], until: .infinity, rest: 0, atMost: atMost)
    }

    @Test func unchangedSkipsCheckpointAndTinyGrowthUsesIt() async throws {
        let f = try Fixture(), db = f.context.db
        try await f.engine.prepare()
        let indexer = HistoryIndexer(db: db)
        let padding = String(repeating: #"{"type":"ignored","value":"padding"}"# + "\n", count: 4096)
        try f.write(prompt + padding)
        let first = await read(indexer, f.file)
        try #require(first.changed == 1 && first.failures == 0)
        let size = try #require(try await db.run("SELECT length(state) n FROM history_files").first?["n"]?.int)
        let initial = await indexer.checkpointBytes, saves = await indexer.saveTransactions
        for _ in 0..<8 {
            let same = await read(indexer, f.file)
            #expect(same.changed == 0 && !same.hasSaved && same.left.isEmpty && same.failures == 0)
        }
        #expect(await indexer.checkpointBytes == initial)
        #expect(await indexer.saveTransactions == saves)

        let next = assistant(4)
        try f.append(next)
        let appended = await read(indexer, f.file, atMost: Int64(next.utf8.count))
        #expect(appended.changed == 1 && appended.failures == 0 && appended.left.isEmpty)
        #expect(await indexer.checkpointBytes == initial + Int(size))
        #expect(try await db.run("SELECT count(*) n FROM history_messages").first?["n"]?.int == 2)
    }

    @Test func correctedTruncatedAndInvalidatedFilesAreReadAgain() async throws {
        let f = try Fixture(), db = f.context.db
        try await f.engine.prepare()
        let indexer = HistoryIndexer(db: db)
        try f.write(prompt + assistant(3))
        #expect(await read(indexer, f.file).changed == 1)
        let corrected = prompt.replacingOccurrences(of: "orchard", with: "meadows")
        try f.write(corrected + assistant(3))
        try FileManager.default.setAttributes([.modificationDate: f.date], ofItemAtPath: f.file.path)
        #expect(await read(indexer, f.file).changed == 1)
        #expect(try await db.run("SELECT 1 FROM history_fts WHERE body LIKE '%meadows%'").count == 1)
        try f.write(corrected)
        #expect(await read(indexer, f.file).changed == 1)
        #expect(try await db.run("SELECT 1 FROM history_messages WHERE kind='answer'").isEmpty)
        // Mask upgrades and interrupted reads must never take the unchanged shortcut.
        try await db.run("UPDATE history_files SET state=NULL")
        #expect(await read(indexer, f.file).changed == 1)
        try await db.run("UPDATE history_files SET complete=0")
        let resumed = await read(indexer, f.file)
        #expect(resumed.hasSaved && resumed.failures == 0)
        #expect(try await db.run("SELECT complete FROM history_files").first?["complete"]?.int == 1)
    }

    @Test func aSingleAppendReadsJustItsLastSafeName() async throws {
        let f = try Fixture(), db = f.context.db
        try await f.engine.prepare()
        let indexer = HistoryIndexer(db: db), names = f.directory.appending(path: "session_index.jsonl")
        try f.write(codex)
        try #require(await read(indexer, f.file).changed == 1)
        let chosen = #"{"id":"c","thread_name":"Cedar bridge"}"#
        let other = (0..<1024).map { #"{"id":"other\#($0)","thread_name":"Park \#($0)"}"# }
        let list = (other + [#"{"id":"c","thread_name":"Earlier"}"#, chosen,
                             #"{"id":"c","thread_name":"private@example.invalid"}"#, "{"]).joined(separator: "\n")
        try f.write(list, to: names)
        #expect(await indexer.names([f.directory]) == 1)
        let full = await indexer.nameWork
        #expect(full.lines == 1028 && full.bytes == list.utf8.count)
        #expect(await indexer.names([f.directory]) == 0)
        let idle = await indexer.nameWork
        #expect(idle.lines == 0 && idle.runs == 0 && idle.bytes == 0)

        try f.append(#"{"type":"turn_context","payload":{"model":"mint"}}"# + "\n")
        try #require(await read(indexer, f.file).changed == 1)
        // A failed title update cannot advance the saved row number. The retry must still see this append.
        try await db.run("""
            CREATE TRIGGER hold_title BEFORE UPDATE OF title ON history_runs
            WHEN new.id='c' BEGIN SELECT RAISE(ABORT,'fixture'); END
            """)
        #expect(await indexer.names([f.directory]) == 0)
        try await db.run("DROP TRIGGER hold_title")
        #expect(await indexer.names([f.directory]) == 1)
        let delta = await indexer.nameWork
        #expect(delta.lines == 1 && delta.runs == 1 && delta.bytes == chosen.utf8.count)
        #expect(try await db.run("SELECT title FROM history_runs WHERE id='c'").first?["title"]?.string == "Cedar bridge")

        // Replacing the list or clearing records must invalidate even an otherwise matching high water mark.
        try f.write(chosen.replacingOccurrences(of: "Cedar", with: "Maple"), to: names)
        #expect(await indexer.names([f.directory]) == 1)
        try await db.set("records.change", "new generation")
        try await db.run("UPDATE history_runs SET title=NULL WHERE id='c'")
        #expect(await indexer.names([f.directory]) == 1)
        #expect(try await db.run("SELECT title FROM history_runs WHERE id='c'").first?["title"]?.string == "Maple bridge")
    }
}
