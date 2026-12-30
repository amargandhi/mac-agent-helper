import Foundation
import HelperCore
import Testing
@testable import HistoryKit

// Optional encoder for tests that generate larger fixtures.
extension TranscriptReader {
    static var decoder: String? {
        ["/usr/bin/zstd", "/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"]
            .first(where: FileManager.default.isExecutableFile)
    }
}

@Suite struct IndexingTests {
    @Test func skipsOversizeAndRecoversPartialLine() async throws {
        let f = try Fixture()
        let huge = assistant(100, id: "large").replacingOccurrences(of: "waterfall", with: String(repeating: "a", count: 5_300_000))
        try f.write("malformed\n" + huge + prompt + assistant(6).prefix(45))
        #expect(await f.engine.index(deadline: 0) == 0)
        #expect(try await f.runs().isEmpty)
        #expect(await f.index() == 1)
        #expect(try await f.runs().first?.outputTokens == 0)
        try f.append(String(assistant(6).dropFirst(45)))
        #expect(await f.index() == 1)
        #expect(try await f.runs().first?.outputTokens == 6)
        #expect(try await f.find("orchard").count == 1)
    }

    private func packed(_ text: String, to url: URL) throws {
        let n = text.utf8.count
        try #require((256...65535).contains(n))
        let h = (n << 3) | 1
        let header: [UInt8] = [0x28,0xb5,0x2f,0xfd,0x60, UInt8(n & 255), UInt8((n - 256) >> 8),
                               UInt8(h & 255), UInt8((h >> 8) & 255), UInt8(h >> 16)]
        try (Data(header) + Data(text.utf8)).write(to: url)
    }

    @Test func packedChatCountsOnceWithoutAnExternalTool() async throws {
        let m = try await UsageMac(folderName: "codex:default")
        let start = "2026-05-01T10:00:00Z"
        let lines = [meta("c1", start), turn(start), record("resp_1", "2026-05-01T10:00:05Z", [100,0,0,10,0])]
        try packed(lines.joined(separator: "\n") + "\n", to: m.chats.appending(path: "a.jsonl.zst"))
        #expect(try await m.total().output == 10)
        #expect(try await m.total().output == 10)
    }

    @Test func compressedCodex() async throws {
        let f = try Fixture()
        let url = f.directory.appending(path: "sample.jsonl.zst")
        try packed(codex, to: url)
        #expect(await f.index() == 1)
        #expect(await f.index() == 0)
        #expect(try await f.runs().first?.outputTokens == 10)
        #expect(try await f.find("bridge").count == 1)
    }

    @Test func shortPassAndResumption() async throws {
        let f = try Fixture()
        let old = f.directory.appending(path: "older.jsonl")
        let many = (0..<1000).map { assistant(1, id: "msg-\($0)") }.joined()
        try f.write(prompt + many, to: old)
        try FileManager.default.setAttributes([.modificationDate: f.date], ofItemAtPath: old.path)
        try f.write(codex)
        let start = ProcessInfo.processInfo.systemUptime
        _ = await f.engine.index(deadline: 0.05)
        #expect(ProcessInfo.processInfo.systemUptime - start < 30)
        let partial = try await f.runs()
        if !partial.isEmpty { #expect(partial.contains { $0.id == "c" }) }
        _ = await f.index()
        #expect(try await f.points("claude") == [1000])
        #expect(try await f.week().tokensOut == 1010)
        #expect(try await f.week().runs == 2)
        #expect(await f.index() == 0)
    }

    @Test func sameSizeRewriteAndSharedSeries() async throws {
        let f = try Fixture()
        try await f.context.db.record("tokens/claude", 90, at: f.date, src: "other")
        try f.write(prompt + assistant(7))
        #expect(await f.index() == 1)
        try f.write(prompt + assistant(2))
        try FileManager.default.setAttributes([.modificationDate: f.date], ofItemAtPath: f.file.path)
        #expect(await f.index() == 1)
        #expect(try await f.runs().first?.outputTokens == 7)
        #expect(try await f.points("claude").compactMap { $0 }.sorted() == [7, 90])
        #expect(try await f.find("waterfall").count == 1)
    }

    @Test func caseSensitiveUsageIdentifiersAndRoute() async throws {
        let f = try Fixture()
        try f.write(prompt + assistant(5, id: "A") + assistant(3, id: "a"))
        let archived = f.directory.appending(path: "archive")
        try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
        try f.write(codex, to: archived.appending(path: "rollout-2025-01-01-01234567-89ab-cdef-0123-456789abcdef.jsonl"))
        let link = f.directory.appending(path: "alias.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.file)
        #expect(await f.index() == 2)
        #expect(try await f.points("claude") == [8])
        #expect(try await f.week().ownerPrompts == 2)
        let incomplete = assistant(4, id: "gap", hour: 1).replacingOccurrences(of: #","output_tokens":4"#, with: "")
        try f.append(incomplete)
        #expect(await f.index() == 1)
        #expect(try await f.points("claude") == [8])      // no figure yet, so nothing is claimed
        try f.append(assistant(4, id: "gap", hour: 1))
        #expect(await f.index() == 1)
        #expect(try await f.points("claude") == [8, 4])
    }

    @Test func newestCopyWinsWithoutInflatingTotals() async throws {
        let f = try Fixture()
        let archived = f.directory.appending(path: "archive.jsonl")
        try f.write(codex.replacingOccurrences(of: "bridge", with: "mountain"), to: archived)
        try FileManager.default.setAttributes([.modificationDate: f.date], ofItemAtPath: archived.path)
        try f.write(codex)
        #expect(await f.index() == 1)
        #expect(try await f.find("mountain").isEmpty)
        #expect(try await f.find("bridge").count == 1)
        #expect(try await f.week().tokensOut == 10)
        #expect(await f.index() == 0)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: archived.path)
        #expect(await f.index() == 1)
        #expect(try await f.find("mountain").count == 1)
        #expect(try await f.find("bridge").isEmpty)
        #expect(try await f.week().tokensOut == 10)
        #expect(try await f.week().runs == 1)
    }

    @Test func aMovedFolderIsNotReadAgain() async throws {
        let f = try Fixture(), home = f.directory.appending(path: "projects"), away = f.directory.appending(path: "drive")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try f.write(prompt + assistant(5), to: home.appending(path: "s.jsonl"))
        let engine = HistoryEngine(f.context, roots: [home], rest: 0); #expect(await engine.index(deadline: 60) == 1)
        try FileManager.default.moveItem(at: home, to: away); try FileManager.default.createSymbolicLink(at: home, withDestinationURL: away)
        #expect(await engine.index(deadline: 60) == 0); #expect(await engine.indexFailures == 0)
        #expect(try await f.context.db.run("SELECT path FROM history_files").count == 1)
        try f.write(prompt + assistant(5) + assistant(7, id: "next"), to: away.appending(path: "s.jsonl"))
        #expect(await engine.index(deadline: 60) == 1); #expect(try await f.points("claude") == [12])
    }
    @Test func aForkedChatDoesNotCountRepliesTwice() async throws {
        let f = try Fixture(); try f.write(prompt + assistant(5))
        try f.write((prompt + assistant(5) + assistant(9, id: "own")).replacingOccurrences(of: #""sessionId":"s""#, with: #""sessionId":"fork""#), to: f.directory.appending(path: "fork.jsonl"))
        #expect(await f.index() == 2); #expect(try await f.runs().count == 2)
        #expect(try await f.points("claude") == [14]); #expect(try await f.week().tokensOut == 14)
    }

    @Test func picturesAreCutOutOfALineAndTheWordsAroundThemStay() throws {
        for n in [4096, 4097, 300_000] {
            let picture = String(repeating: "aB3+/", count: n / 5) + String(repeating: "x", count: n % 5)
            let d = LineBuffer(LineBuffer.longest), bytes = Array(#"{"a":"before the picture","data":"\#(picture)","b":"after é \n it","more":"\#(picture)"}"#.utf8); d.add(bytes, bytes.count); d.dropPictures()
            let o = try #require(try JSONSerialization.jsonObject(with: d.data) as? [String: String]); #expect(o["a"] == "before the picture" && o["b"] == "after é \n it")
            #expect(o["data"]?.count == (n > 4096 ? 16 : n) && o["more"] == o["data"])
        }
        let none = LineBuffer(1); none.dropPictures(); #expect(none.count == 0)
    }
}
