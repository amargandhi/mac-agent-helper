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

    @Test func theOpenedSnapshotIsWhatIsPackedAgainWithNoZstdProgram() throws {
        let f = try Fixture(); defer { f.clean() }
        let url = f.base.appending(path: "a.jsonl.zst"), out = f.base.appending(path: "masked")
        try safe.write(to: url)
        var replaced = false
        try MaskedZstd.write(url, to: out) {
            if !replaced { try (Self.pack("{\"text\":\"token=Bearer Elm7 end\"}\n")).write(to: url, options: .atomic); replaced = true }
        }
        #expect(try Self.unpack(out) == Data("{}\n".utf8))
        // One line of 64 MiB and its line break.
        var oversized = Data([0x28,0xb5,0x2f,0xfd,0,56])
        for _ in 0..<512 { oversized.append(contentsOf: [2,0,16,97]) }
        oversized.append(contentsOf: [9,0,0,10])
        try oversized.write(to: url)
        #expect(throws: ArchiveError.tooLong) {
            try MaskedZstd.write(url, to: f.base.appending(path: "long"), stops: {})
        }
    }

    /// Codex packs its chats. A chat with a login in it used to be left out on a Mac without a zstd program; now it is masked and packed with the compressor built in.
    @Test func aPackedChatWithALoginIsMaskedAndPackedAgain() throws {
        let f = try Fixture(); defer { f.clean() }
        let url = f.base.appending(path: "a.jsonl.zst"), out = f.base.appending(path: "masked")
        let words = (0..<20_000).map { "{\"n\":\($0),\"text\":\"some words for line \($0), über café \u{2019}\"}\n" }.joined()
        let chat = words + "{\"text\":\"token=Bearer Elm7 end\"}\n" + words + "last line without its end"
        try Self.pack(chat).write(to: url)
        try MaskedZstd.write(url, to: out) {}
        let back = try Self.unpack(out)
        #expect(back == Data(chat.replacingOccurrences(of: "token=Bearer Elm7 end", with: "token=[removed] end").utf8))
        #expect(try Data(contentsOf: out).count < back.count / 4)
        // The zstd program, where there is one, reads it too, checksum and all.
        if let tool = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"].first(where: FileManager.default.isExecutableFile) {
            let p = Process(), pipe = Pipe(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = ["-dcq", out.path]; p.standardOutput = pipe
            try p.run(); let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            #expect(p.terminationStatus == 0); #expect(d == back)
        }
    }

    /// A tool's output with stray bytes that are not UTF-8 is saved, its logins masked and every other byte as it was.
    @Test func textThatIsNotUTF8IsMaskedByteForByte() throws {
        let stray = Data([0xff, 0xfe, 0x80, 0x41, 0xc3])
        let d = Data("head ".utf8) + stray + Data(" token=Bearer Elm7 end ".utf8) + stray + Data("tail".utf8)
        #expect(String(data: d, encoding: .utf8) == nil)
        #expect(try OriginalsRun.masked(d) == Data("head ".utf8) + stray + Data(" token=[removed] end ".utf8) + stray + Data("tail".utf8))
        let clean = Data("plain ".utf8) + stray
        #expect(try OriginalsRun.masked(clean) == clean)
    }

    static func pack(_ s: String) throws -> Data {
        let f = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString); defer { try? FileManager.default.removeItem(at: f) }
        guard FileManager.default.createFile(atPath: f.path, contents: nil) else { throw ArchiveError.scratchFull }
        let h = try FileHandle(forWritingTo: f); let p = try ZstdPacker(h); try p.write(Data(s.utf8)); try p.finish(); try h.close()
        return try Data(contentsOf: f)
    }
    static func unpack(_ url: URL) throws -> Data {
        let input = try openReader(url); defer { try? input.close() }
        let reader = ZstdReader(input); var out = Data()
        while let d = try reader.read(upToCount: 1 << 20) { out += d }
        return out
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

    @Test func repackingDropsSkippedBytesEvenWhenTextWasClean() throws {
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
