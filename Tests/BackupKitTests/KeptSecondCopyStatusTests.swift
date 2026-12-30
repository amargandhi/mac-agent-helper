import Foundation
import Testing
import HelperCore
@testable import BackupKit

struct KeptSecondCopyStatusTests {
    @Test func secondPhaseStartsBeforeDriveWorkAndOnlyCompletedChecksAdvance() async throws {
        let rig = try await CopyRig()
        try await rig.on(["history.keep": true])
        try rig.write(rig.chat, CopyRig.said("saved here"))
        let engine = rig.engine(), local = rig.clock, drive = local.addingTimeInterval(12)
        let first = await engine.run("asked") { step in
            if step == "Saving to the drive" { rig.clock = drive }
        }
        #expect(first.job?.finishedAt == drive)
        #expect(first.job?.state == "checked")
        #expect(first.lastChecked == local)
        #expect(first.backup?.lastChecked == drive)
        #expect(first.backup?.counts.items == 1)
        let changed = await engine.over
        rig.clock += 60
        // The drive is already up to date. There may be no per-file progress callback.
        let interrupted = await engine.run("asked") { step in
            if step == "Saving to the drive" { changed.isSet = true }
        }
        #expect(interrupted.job?.state == "incomplete")
        #expect(interrupted.job?.problem == interrupted.backup?.problems.first?.text)
        #expect(quiet(interrupted))
        #expect(interrupted.lastChecked == rig.clock)
        #expect(interrupted.backup?.lastChecked == drive)
        #expect(interrupted.backup?.problems.contains { $0.id == "interrupted" } == true)
        rig.clock += 60
        let recovered = await engine.run("asked")
        #expect(recovered.job?.state == "checked" && recovered.job?.problem == nil)
        #expect(recovered.backup?.lastChecked == rig.clock)
        #expect(recovered.backup?.problems.isEmpty == true)
    }

    @Test func waitingForTheSecondDriveDoesNotUndoTheLocalCheck() async throws {
        let rig = try await CopyRig()
        try await rig.on(["history.keep": true])
        try rig.write(rig.chat, CopyRig.said("local first"))
        let available = rig.answers
        rig.answers = { root, _ in root.id == HistoryPlan.here }
        let engine = rig.engine()
        let waiting = await engine.run("asked")
        let drive = try #require(waiting.backup)
        #expect(quiet(waiting) && waiting.lastChecked == rig.clock)
        #expect(waiting.counts.uncopied == 0 && waiting.job?.uncopied == 0)
        #expect(drive.waitingFor?.what == "drive" && drive.behind > 0 && drive.lastChecked == nil)
        #expect(waiting.job?.state == "waiting" && waiting.job?.problem == drive.waitingFor?.text)
        rig.clock += 60
        rig.answers = available
        let recovered = await rig.engine().run("asked")
        #expect(recovered.job?.state == "checked" && recovered.job?.problem == nil)
        #expect(recovered.backup?.lastChecked == rig.clock && recovered.backup?.behind == 0)
    }

    @Test func unreadableSecondStateEndsTheJobWithoutReplacingTheRecord() async throws {
        let rig = try await CopyRig()
        try await rig.on(["history.keep": true])
        try rig.write(rig.chat, CopyRig.said("archive"))
        let engine = rig.engine()
        try await engine.ready()
        try await rig.db.set(CopiesEngine.second, "unreadable")
        let status = await engine.run("asked")
        #expect(quiet(status) && status.lastChecked == rig.clock)
        #expect(status.job?.finishedAt == rig.clock && status.job?.state == "incomplete")
        #expect(status.job?.problem != nil)
        #expect(status.backup?.problems.map(\.id) == ["state"])
        #expect(try await rig.db.get(CopiesEngine.second) == "unreadable")
    }

    @Test func turningOnLocalCopiesDoesNotInheritTheDriveCheck() async throws {
        let rig = try await CopyRig()
        try await rig.on(["history.keep": true])
        let engine = rig.engine()
        try await engine.ready()
        var previous = CopyState()
        previous.active = "ssd"; previous.lastChecked = rig.clock; previous.free = 321
        try await engine.save(previous)
        let (plan, _) = await engine.choices()
        let local = try await engine.turn(plan)
        #expect(local.lastChecked == nil)
        #expect(local.free == nil)
        let second = await engine.state(CopiesEngine.second)
        #expect(second.lastChecked == rig.clock)
        #expect(second.free == 321)
    }

    @Test func secondCountsFollowBothLedgersAndOtherWriters() async throws {
        let rig = try await CopyRig()
        try await rig.on(["history.keep": true])
        let engine = rig.engine(), db = rig.db
        try await engine.ready()
        try await db.run("""
            INSERT INTO copies_version VALUES('v','ssd','pro','codex','chats','k','chat','',NULL,NULL,NULL,1,NULL,0,0,0,'{"rules":1}')
            """)
        try await db.run("INSERT INTO copies_part VALUES('ssd','part','pro',37,0,1,0)")
        try await db.run(#"INSERT INTO originals_file VALUES('ssd','pro','core','chat',5,'{"dst":5}')"#)
        let (plan, _) = await engine.choices(), c = await engine.conf()
        let first = try #require(await engine.backup(plan, c))
        #expect(first.counts.bytes == 42 && first.counts.versions == 1 && first.chats == 1)
        var state = CopyState()
        state.active = "ssd"; state.connected = false; state.uncopied = 2
        try await engine.save(state, CopiesEngine.second)
        let visits = StatementVisits()
        await db.watch(visits)
        let again = try #require(await engine.backup(plan, c))
        await db.watch(nil)
        #expect(again.place?.connected == false && again.behind == 2)
        #expect(again.counts.bytes == 42)
        #expect(again.problems.map(\.id) == ["behind"])
        #expect(!visits.rows.keys.contains { $0.contains("originals_file") || $0.contains("copies_version") || $0.contains("copies_part") })

        enum Undo: Error { case requested }
        do {
            try await db.transaction { d in
                try d.run("UPDATE originals_file SET bytes=0,record='{}'")
                throw Undo.requested
            }
        } catch Undo.requested {}
        #expect(await engine.backup(plan, c)?.counts.bytes == 42)
        try await db.run(#"UPDATE originals_file SET bytes=9,record='{"dst":9}'"#)
        #expect(await engine.backup(plan, c)?.counts.bytes == 46)
        try await db.run("UPDATE copies_part SET bytes=51")
        #expect(await engine.backup(plan, c)?.counts.bytes == 60)
        let other = try CopyRig(at: rig.top)
        try await other.db.run("UPDATE copies_version SET damaged=1")
        let damaged = try #require(await engine.backup(plan, c))
        #expect(damaged.chats == 0 && damaged.counts.items == 0 && damaged.counts.versions == 0)
        try await db.run("UPDATE copies_version SET damaged=0")
        #expect(await engine.backup(plan, c)?.chats == 1)
        var otherWriter = c
        otherWriter.macID = "mini"
        #expect(await engine.backup(plan, otherWriter)?.counts.bytes == 0)
        #expect(await engine.backup(plan, c)?.counts.bytes == 60)
        state.active = "other"
        try await engine.save(state, CopiesEngine.second)
        #expect(await engine.backup(plan, c)?.counts.versions == 0)
    }

    @Test func failedSecondSumStaysPartialUntilRecounted() async throws {
        let rig = try await CopyRig()
        try await rig.on(["history.keep": true])
        let engine = rig.engine()
        try await engine.ready()
        try await rig.db.run("INSERT INTO copies_part VALUES('ssd','part','pro',37,0,1,0)")
        try await rig.db.run(#"INSERT INTO originals_file VALUES('ssd','pro','core','chat',5,'{"dst":5}')"#)
        #expect(await engine.status().backup?.counts.bytes == 42)
        try await rig.db.run("UPDATE originals_file SET record='unreadable'")
        let partial = try #require(await engine.status().backup)
        #expect(partial.counts.bytes == 42)
        #expect(partial.problems.contains { $0.id == "counts" })
        #expect(await engine.status().backup?.problems.contains { $0.id == "counts" } == true)
        try await rig.db.run("UPDATE originals_file SET record='{}'")
        #expect(await engine.status().backup?.problems.contains { $0.id == "counts" } == true)
        try await rig.db.run(#"UPDATE originals_file SET bytes=12,record='{"dst":12}'"#)
        let recovered = try #require(await engine.status().backup)
        #expect(recovered.counts.bytes == 49 && recovered.problems.isEmpty)
        try await rig.db.set(CopiesEngine.second, "unreadable")
        let unknown = try #require(await engine.status().backup)
        #expect(unknown.lastChecked == nil && unknown.place == nil)
        #expect(unknown.problems.map(\.id) == ["state"])
    }
}
