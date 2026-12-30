import Foundation
import Testing
import HelperCore
@testable import StorageKit

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["AH_TEST_DRIVE"] == nil))
struct StorageCountEvidenceTests {
    @Test func aFailedFirstWalkIsUnknownAndAnEmptyWalkIsKnown() async throws {
        let b = try await Bench(files: 0), engine = b.engine
        let spec = try await engine.spec(store)
        // The folder disappears after discovery, before the first total.
        try FS.renameNew(spec.path, b.base + "/saved")
        await engine.count(spec)
        let failed = await engine.state(spec), shown = await engine.describe(spec)
        #expect(failed.countedAt == nil && failed.countAttempt != nil && failed.countProblem != nil)
        #expect(shown.health == .warning && shown.message.contains("not been counted"))
        #expect(!shown.message.contains(b.base))
        try FS.mkdir(spec.path, new: true)
        for _ in 0..<10 { await engine.count(spec) }
        #expect(await engine.counts == 1)
        try await engine.retrySize(spec)
        let empty = await engine.state(spec), now = await engine.describe(spec)
        #expect(empty.countedAt != nil && empty.countedAt == empty.countAttempt && empty.countProblem == nil)
        #expect(now.files == 0 && now.bytes == 0 && now.health == .ok && !now.message.contains("not been counted"))
    }

    @Test func aFailedRefreshPreservesBothTotalsAndTheirDateUntilRecovery() async throws {
        let b = try await Bench(files: 1), engine = b.engine
        let first = try #require(await engine.status().stores.first { $0.id == store })
        let spec = first.spec, saved = b.base + "/saved"
        let date = try #require(await engine.state(spec).countedAt)
        try FS.renameNew(spec.path, saved)
        for pause in [600.0, 1200, 2400, 3600, 3600] {
            try await engine.retrySize(spec)
            let failed = await engine.state(spec), shown = await engine.describe(spec)
            #expect(failed.countedAt == date && failed.countProblem != nil)
            #expect(shown.health == .warning && shown.message.contains("Last counted"))
            #expect(shown.bytes == first.bytes && shown.files == first.files)
            #expect(await engine.countPause[store] == pause)
        }
        try FS.renameNew(saved, spec.path)
        b.append(spec.path + "/one/extra.txt", "more")
        let nas = try await b.root()
        let plan = try await engine.plan(store: store, to: nas)
        #expect(plan.bytes == first.bytes + 4 && plan.files == first.files + 1)
        try await engine.retrySize(spec)
        let fresh = await engine.describe(spec)
        #expect(fresh.bytes == plan.bytes && fresh.files == plan.files)
        #expect(fresh.health == .ok && !fresh.message.contains("Size check failed"))
    }

    @Test func anOldJournalDateDoesNotTurnAnUnknownSizeIntoZero() async throws {
        let b = try await Bench(files: 0)
        try await b.engine.ready()
        var old = StoreState(id: store, path: b.projects, live: b.projects)
        old.countedAt = Date() // Older helpers also stamped failed walks.
        try await old.save(b.context.db)
        let loaded = try #require(try await StoreState.load(b.context.db, store))
        #expect(loaded.countedAt == nil && loaded.sizeNote.contains("not been counted"))
        b.restart()
        let shown = try #require(await b.engine.status().stores.first { $0.id == store })
        #expect(shown.bytes > 0 && shown.files > 0 && shown.health == .ok)
    }

    @Test func aVerifiedMoveReplacesTheFailedReadingAndKeepsItsOwnInventory() async throws {
        let b = try await Bench(files: 1), engine = b.engine, nas = try await b.root()
        let spec = try await engine.spec(store)
        try FS.renameNew(spec.path, b.base + "/saved")
        await engine.count(spec)
        try FS.renameNew(b.base + "/saved", spec.path)
        let expected = try FS.total(spec.path)
        let moved = try await engine.move(store: store, to: nas) { _ in }
        #expect(moved.phase == .switched && moved.files == expected.files && moved.bytes == expected.bytes)
        let state = await engine.state(spec)
        #expect(state.countedAt != nil && state.countedAt == state.countAttempt && state.countProblem == nil)
        #expect(!moved.message.contains("Size check failed"))
    }

    @Test func aMissingDriveRecordCannotAuthoriseAnotherMoveOrDeletion() async throws {
        let b = try await Bench(files: 1), nas = try await b.root()
        let moved = try await b.engine.move(store: store, to: nas) { _ in }
        let kept = try #require(moved.keptOriginal)
        try await b.context.config.update { $0.roots.removeAll() }
        let plan = try await b.engine.plan(store: store, to: nil)
        #expect(!plan.blockers.isEmpty)
        await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store, path: kept) }
        #expect(FS.lstat(kept + "/one/chat0.jsonl")?.kind == .file)
    }

    @Test func aReplacementAtTheKeptPathIsNeitherCopiedNorRemoved() async throws {
        let b = try await Bench(files: 1), nas = try await b.root()
        let moved = try await b.engine.move(store: store, to: nas) { _ in }
        let kept = try #require(moved.keptOriginal)
        try FS.renameNew(kept, b.base + "/original")
        try FS.mkdir(kept, new: true)
        // Even an empty replacement would otherwise pass a content comparison.
        b.restart()
        await #expect(throws: Failure.self) { try await b.engine.deleteKeptOriginal(store: store, path: kept) }
        #expect(FS.lstat(kept)?.kind == .dir)
        b.append(kept + "/other.txt", "unrelated")
        _ = await b.engine.tick()
        #expect(FS.lstat(moved.resolvedPath + "/other.txt") == nil)
        #expect(b.read(kept + "/other.txt") == "unrelated")
        #expect(FS.lstat(b.base + "/original/one/chat0.jsonl")?.kind == .file)
    }

    @Test func aForeignLinkAtTheSwapNameIsLeftAlone() async throws {
        let b = try await Bench(files: 1), nas = try await b.root(), engine = b.engine
        let other = b.base + "/someone-else"
        await engine.testing(during: { [weak engine] step in
            guard step == "ready", let entry = await engine?.states[store]?.move?.entry else { return }
            try? FS.symlink(other, at: entry)
        })
        await #expect(throws: Failure.self) { try await engine.move(store: store, to: nas) { _ in } }
        let entry = try #require(await engine.states[store]?.move?.entry)
        #expect(FS.readlink(entry) == other)
        #expect(FS.lstat(b.projects)?.kind == .dir)
        await engine.testing()
    }
}

private extension StorageEngine {
    /// Make just the retry due, without changing the date of the successful measurement.
    func retrySize(_ spec: StoreSpec) async throws {
        if states[spec.id]?.countProblem != nil { states[spec.id]?.countAttempt = .distantPast }
        else { countPause[spec.id] = 0 }
        await count(spec)
        for _ in 0..<500 where counting.contains(spec.id) { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!counting.contains(spec.id))
    }
}
