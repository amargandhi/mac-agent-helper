import Testing
import HelperCore
@testable import BackupKit

struct CopyTotalsTests {
    private enum Undo: Error { case requested }

    @Test func quietChecksShareCountsUntilAnyWriterChangesThem() async throws {
        let rig = try await CopyRig()
        try await rig.on()
        let engine = rig.engine()
        _ = await engine.status()
        try await rig.db.set("unrelated", "1")
        _ = await engine.status()
        #expect(await engine.recounts == 1)

        try await rig.db.run("""
            INSERT INTO copies_version VALUES('v','ssd','pro','codex','chats','k','chat','',NULL,NULL,NULL,1,NULL,0,0,0,'{"rules":1}')
            """)
        let saved = await engine.status()
        #expect(saved.counts.items == 1 && saved.byProvider["codex"]?.saved == 1)
        #expect(saved.leftOut.contains { $0.why == "older_check" })
        do {
            try await rig.db.transaction { db in
                try db.run("DELETE FROM copies_version")
                throw Undo.requested
            }
        } catch Undo.requested {}
        _ = await engine.status()
        #expect(await engine.recounts == 2)
        try await rig.db.run("UPDATE copies_version SET waiting=1")
        try await rig.db.run("INSERT INTO copies_part VALUES('ssd','part','pro',37,1,1,0)")
        let waiting = await engine.status()
        #expect(waiting.counts.waiting == 1 && waiting.counts.items == 0 && waiting.counts.bytes == 37)
        #expect(await engine.recounts == 3)

        let other = try CopyRig(at: rig.top)
        try await other.db.run("DELETE FROM copies_version WHERE id='v'")
        let gone = await engine.status()
        #expect(gone.counts.waiting == 0 && gone.byProvider.isEmpty)
        #expect(await engine.recounts == 4)
    }

    @Test func failedCountKeepsVerifiedFiguresAndRetries() async throws {
        let rig = try await CopyRig()
        try await rig.on()
        let engine = rig.engine()
        _ = await engine.status()
        try await rig.db.run("INSERT INTO copies_part VALUES('ssd','part','pro',37,1,1,0)")
        let saved = await engine.status()
        #expect(saved.counts.bytes == 37)
        // A temporary table hides the real column on this test connection only.
        try await rig.db.run("CREATE TEMP TABLE copies_part (place TEXT, mac TEXT)")
        try await rig.db.run("UPDATE main.copies_part SET bytes=52")
        let partial = await engine.status()
        #expect(partial.problems.contains { $0.id == "counts" })
        #expect(partial.counts.bytes == 37)
        try await rig.db.run("DROP TABLE temp.copies_part")
        let recovered = await engine.status()
        #expect(recovered.counts.bytes == 52 && !recovered.problems.contains { $0.id == "counts" })
    }
}
