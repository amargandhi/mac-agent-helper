import CryptoKit
import Foundation
import Testing
@testable import HistoryKit

struct TranscriptPerfTests {
    private static let picture = "data:image/png;base64," + String(repeating: "aB/+c123", count: 8192)

    private func parser() -> TranscriptParser {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let file = TranscriptFile(url: home.appending(path: "sample.jsonl"), size: 0, modified: 1)
        let state = Checkpoint(id: "sample", tool: "codex", model: "sample-model", origin: "owner")
        return TranscriptParser(state: state, file: file, places: UsagePlaces(home: home.path))
    }

    /// Passing ended: false on a complete record forces the original JSON reader.
    @Test func picturesLeaveTheSameSearchableMessagesAndCheckpoint() throws {
        let picture = Self.picture
        let content = #"[{"type":"input_text","text":"Blue 🌈"},{"type":"input_image","image_url":"\#(picture)"},{"type":"input_text","text":"lake alex@example.com"}]"#
        let rows = [
            #"{"timestamp":"2026-05-01T10:00:01Z","type":"response_item","payload":{"type":"message","role":"user","id":"m1","content":\#(content)}}"#,
            #"{"timestamp":"2026-05-01T10:00:02Z","type":"event_msg","payload":{"type":"user_message","message":"Blue 🌈\nlake alex@example.com","images":["\#(picture)","\#(picture)"]}}"#,
            #"{"timestamp":"2026-05-01T10:00:03Z","type":"event_msg","payload":{"type":"item_completed","item":{"id":"m2","content":\#(content),"type":"UserMessage"}}}"#,
            #"{"timestamp":"2026-05-01T10:00:04Z","type":"response_item","payload":{"type":"message","role":"user","id":"m3","content":\#(content)}}"#
        ]
        var fast = parser(), full = parser()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for row in rows {
            let bytes = Data(row.utf8)
            let compact = try #require(TranscriptParser.withoutPictures(bytes))
            #expect(compact.count * 100 < bytes.count)
            let accepted = fast.consume(bytes), reference = full.consume(bytes, ended: false)
            #expect(accepted && reference)
            let actualState = try encoder.encode(fast.state), expectedState = try encoder.encode(full.state)
            #expect(actualState == expectedState)
            #expect(fast.batch.bytes == full.batch.bytes)
            #expect(fast.batch.messages.map(\.body) == full.batch.messages.map(\.body))
            #expect(fast.batch.messages.map(\.id) == full.batch.messages.map(\.id))
            #expect(fast.batch.messages.map(\.at) == full.batch.messages.map(\.at))
        }
        #expect(fast.batch.messages.count == 2)
        #expect(fast.batch.messages.allSatisfy { $0.kind == "prompt" && $0.author == "owner" && $0.body == "Blue 🌈\nlake [removed]" })
    }

    @Test func ordinaryWordsAndEscapedPictureKeysRemainSearchable() throws {
        let words = #"{"image_url":"data:image/png;base64,\#(String(repeating: "blue hills ", count: 2048))"}"#
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let quoted = String(decoding: try encoder.encode(words), as: UTF8.self)
        let row = Data(#"{"type":"event_msg","payload":{"type":"agent_message","phase":"final_answer","message":\#(quoted),"id":"m4"}}"#.utf8)
        #expect(TranscriptParser.withoutPictures(row) == nil)
        var p = parser()
        let accepted = p.consume(row)
        #expect(accepted)
        #expect(p.batch.messages.first?.body == Clean.masked(words))
        func legacy(_ value: String) -> String { Data(SHA256.hash(data: Data(value.utf8)).prefix(16)).base64EncodedString() }
        #expect(p.state.mirror == legacy("answer" + words))
        #expect(p.batch.messages.first?.id == legacy("m4"))
    }

    @Test func pictureValidationChecksEveryByteAtEveryWordOffset() {
        let prefix = Data(#"{"type":"event_msg","payload":{"images":["data:image/png;base64,"#.utf8)
        let end = Data(#""]}}"#.utf8)
        var row = prefix + Data(repeating: 65, count: 16_384) + end
        let start = prefix.count + 128
        // Every byte that would need decoding must take the normal reader.
        for offset in 0..<8 {
            for value in UInt8.min...UInt8.max where value != 34 {
                row[start + offset] = value
                let simple = (32...126).contains(value) && value != 92
                #expect((TranscriptParser.withoutPictures(row) != nil) == simple)
            }
            row[start + offset] = 65
        }
    }
    @Test func partialMalformedAndDeepLinesStillUseTheOriginalRules() {
        let picture = Self.picture
        var p = parser()
        let start = #"{"type":"event_msg","payload":{"type":"user_message","message":"sample","images":["\#(picture)"]"#
        let partial = p.consume(Data(start.utf8), ended: false)
        #expect(!partial)
        let invalid = Data((start + #","image_url":"\#(picture)\q"}}"#).utf8)
        let accepted = p.consume(invalid)
        #expect(!accepted)
        let nested = String(repeating: "[", count: 150) + String(repeating: "]", count: 150)
        let deep = p.consume(Data((start + #","other":\#(nested)}}"#).utf8))
        #expect(!deep && p.state.deep == 1 && p.batch.messages.isEmpty)
    }

    @Test func unsafeBytesAndSmallSavingsLeaveTheRecordAlone() {
        let head = Data(#"{"type":"event_msg","payload":{"type":"user_message","images":["\#(Self.picture)"#.utf8)
        let tail = Data(#""],"message":"sample"}}"#.utf8)
        for bad in [UInt8(0), 10, 31, 92, 128, 255] {
            var bytes = head
            bytes.append(bad)
            bytes.append(tail)
            #expect(TranscriptParser.withoutPictures(bytes) == nil)
        }
        let longText = String(repeating: "text ", count: 16000)
        let large = head + Data(#""],"message":"\#(longText)"}}"#.utf8)
        #expect(TranscriptParser.withoutPictures(large) == nil)
    }

    @Test func toolOutputStaysAvailableToTheUsageReader() {
        let row = Data(#"{"timestamp":"2026-05-01T10:00:05Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"McpToolCall","tool":"sample","status":"failed","image_url":"\#(Self.picture)"}}}"#.utf8)
        var p = parser()
        let accepted = p.consume(row)
        #expect(accepted && p.batch.messages.isEmpty && p.state.last != nil)
        var usage = UsageParser(state: UsageState(), path: p.file.url.path, places: p.places)
        row.withUnsafeBytes { raw in
            if let start = raw.bindMemory(to: UInt8.self).baseAddress {
                usage.line(UsageBytes(p: start, end: raw.count))
            }
        }
        #expect(usage.tally.byTool == ["sample": 1] && usage.tally.failed == 1)
    }
}
