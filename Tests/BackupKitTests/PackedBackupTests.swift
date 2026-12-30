import Foundation
import HelperCore
import Testing
@testable import BackupKit

@Suite struct PackedBackupTests {
    private let safe = Data([0x28,0xb5,0x2f,0xfd,0x20,3,25,0,0,123,125,10])
    private let skip = Data([0x50,0x2a,0x4d,0x18,4,0,0,0,116,101,115,116])

    /// A short input with 4 MiB of output, followed by a small block with a bad checksum.
    private var damaged: Data {
        var data = Data([0x28,0xb5,0x2f,0xfd,4,56])
        for _ in 0..<32 { data.append(contentsOf: [2,0,16,97]) }
        data.append(contentsOf: [9,0,0,10,0,0,0,0])
        return data
    }

    @Test func failedEntryRemovesOnlyNewPieces() throws {
        let f = try Fixture(); defer { f.clean() }
        let folder = try OpenFolder(f.source)
        try f.write("{}\n")
        let plain = try openReader(f.chat); defer { try? plain.close() }
        let original = try saveStream(plain, old: nil, folder: folder, key: "a", path: "a.jsonl", stamp: Stamp(f.chat))
        let url = f.base.appending(path: "a.jsonl.zst")
        try (safe + damaged).write(to: url)
        let before = try folder.list()
        let input = try openReader(url); defer { try? input.close() }
        #expect(throws: ZstdReader.Fault.checksum) {
            try saveStream(input, old: original, folder: folder, key: "a", path: "a.jsonl", stamp: Stamp(url), packed: true)
        }
        #expect(try folder.list() == before)
    }

    @Test func withoutAnEncoderOnlyAnInspectedSnapshotCanBeSaved() throws {
        let f = try Fixture(); defer { f.clean() }
        let url = f.base.appending(path: "a.jsonl.zst"), out = f.base.appending(path: "masked")
        try safe.write(to: url)
        var replaced = false
        try MaskedZstd.write(url, to: out, using: nil) {
            if !replaced { try (safe + skip).write(to: url, options: .atomic); replaced = true }
        }
        #expect(try Data(contentsOf: out) == safe)
        #expect(throws: ArchiveError.missingDecoder) {
            try MaskedZstd.write(url, to: f.base.appending(path: "skipped"), using: nil) {}
        }
        // One line of 64 MiB and its line break.
        var oversized = Data([0x28,0xb5,0x2f,0xfd,0,56])
        for _ in 0..<512 { oversized.append(contentsOf: [2,0,16,97]) }
        oversized.append(contentsOf: [9,0,0,10])
        try oversized.write(to: url)
        #expect(throws: ArchiveError.tooLong) {
            try MaskedZstd.write(url, to: f.base.appending(path: "long"), using: nil) {}
        }
    }

    @Test func anOlderDecoderExclusionGetsAnotherAttemptWithTheSameStamp() async throws {
        let r = try await CopyRig()
        try await r.on(["history.level": "core"])
        try r.write(".codex/sessions/2026/12/20/rollout-a.jsonl.zst", safe)
        let engine = r.engine()
        _ = await engine.run("asked")
        try await r.db.run("""
            UPDATE originals_file SET record=json_set(json_remove(record,'$.packedRule'),'$.left','opaque')
            WHERE path LIKE '%.jsonl.zst'
            """)
        _ = await engine.run("asked")
        let saved = try await r.db.run("""
            SELECT 1 FROM originals_file WHERE path LIKE '%.jsonl.zst'
              AND json_extract(record,'$.packedRule') IS NOT NULL AND json_extract(record,'$.left') IS NULL
            """)
        #expect(saved.count == 1)
    }

    @Test(.enabled(if: MaskedZstd.tool != nil)) func repackingDropsSkippedBytesEvenWhenTextWasClean() throws {
        let f = try Fixture(); defer { f.clean() }
        let url = f.base.appending(path: "a.jsonl.zst"), out = f.base.appending(path: "masked")
        try (safe + skip).write(to: url)
        try MaskedZstd.write(url, to: out) {}
        let input = try openReader(out); defer { try? input.close() }
        let reader = ZstdReader(input)
        #expect(try reader.read(upToCount: 100) == Data("{}\n".utf8))
        #expect(try reader.read(upToCount: 100) == nil)
        #expect(!reader.skipped)
    }
}
