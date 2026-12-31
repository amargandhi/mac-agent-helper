import Foundation
import HelperCore
import Testing
@testable import HistoryKit

struct ProviderReaderTests {
    /// Only file metadata is needed to identify the writer.
    private static let claude = #"{"type":"assistant","sessionId":"sample","message":{}}"#
    private static let codex = #"{"type":"session_meta","payload":{"id":"sample"}}"#
    private static let gravity = #"{"type":"PLANNER_RESPONSE","step_index":1}"#

    /// The three whose chats this reader and the transcript reader both read. Copilot CLI's are counted only (CopilotUsageTests).
    @Test(arguments: [Provider.claude, .codex, .antigravity])
    func bothReadersKeepTheFirstChoiceWhenResuming(_ provider: Provider) throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let path: String
        let first: String
        switch provider {
        case .claude:
            path = ".claude/projects/test/sample.jsonl"
            first = Self.claude
        case .codex:
            path = ".codex/sessions/sample.jsonl"
            first = Self.codex
        case .antigravity:
            path = ".gemini/antigravity/brain/sample/.system_generated/logs/transcript.jsonl"
            first = Self.gravity
        // Their chats are not searched yet (docs/PROVIDERS.md), so there is no transcript reader to agree with. GeminiUsageTests and GrokUsageTests cover their usage readers.
        case .grok, .gemini, .opencode, .copilot, .muse:
            return
        }
        let url = home.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let other = provider == .codex ? Self.claude : Self.codex
        let data = Data(["{}", first, other, ""].joined(separator: "\n").utf8)
        try data.write(to: url)
        let file = TranscriptFile(url: url, size: Int64(data.count), modified: 1)
        let reader = try TranscriptReader(file)
        let lines = try reader.read(maxBytes: data.count, end: .infinity).split(separator: 10)
        try #require(lines.count == 3)
        let places = UsagePlaces(home: home.path)
        var usage = UsageParser(state: UsageState(), path: url.path, places: places)
        var transcript = TranscriptParser(state: Checkpoint(), file: file, places: places)
        for (index, line) in lines.enumerated() {
            try line.withUnsafeBytes { bytes in
                let start = try #require(bytes.bindMemory(to: UInt8.self).baseAddress)
                usage.line(UsageBytes(p: start, end: bytes.count))
            }
            let accepted = transcript.consume(Data(line))
            #expect(accepted)
            if index == 0 {
                // The Antigravity path alone identifies its usage file.
                #expect(usage.state.tool == (provider == .antigravity ? provider : nil))
                #expect(transcript.state.tool == nil)
            } else {
                #expect(usage.state.tool == provider)
                #expect(transcript.state.tool == provider.rawValue)
            }
            if index == 1 {
                usage = UsageParser(state: usage.state, path: url.path, places: places)
                transcript = TranscriptParser(state: transcript.state, file: file, places: places)
            }
        }
    }
}
