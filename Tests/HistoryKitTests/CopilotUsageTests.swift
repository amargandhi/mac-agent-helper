import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Copilot CLI's events in the shape the open parsers read them (llm-tokei, obol), with made-up content. There is no real one on this Mac.
private enum Events {
    static func start(_ id: String, cwd: String = "/work/Pond", at: String = "2026-05-01T10:00:00.000Z") -> String {
        #"{"type":"session.start","id":"e-start-\#(id)","timestamp":"\#(at)","data":{"sessionId":"\#(id)","selectedModel":"claude-sonnet-4.5","context":{"cwd":"\#(cwd)"}}}"#
    }
    static let asked = #"{"type":"user.message","id":"e-user","timestamp":"2026-05-01T10:00:01.000Z","data":{"content":"count the made-up ducks"}}"#
    static let answered = #"{"type":"assistant.message","id":"e-answer","timestamp":"2026-05-01T10:00:09.000Z","data":{"messageId":"m1","content":"Seven made-up ducks. The session.shutdown is later.","toolRequests":[],"outputTokens":40}}"#
    /// inputTokens holds the cache, as both parsers read it.
    static func end(_ event: String, at: String = "2026-05-01T10:30:00.000Z", _ models: [(String, input: Int, output: Int, reasoning: Int, read: Int, write: Int, calls: Int)]) -> String {
        let metrics = models.map { m in #""\#(m.0)":{"requests":{"count":\#(m.calls),"cost":1},"usage":{"inputTokens":\#(m.input),"outputTokens":\#(m.output),"reasoningTokens":\#(m.reasoning),"cacheReadTokens":\#(m.read),"cacheWriteTokens":\#(m.write)}}"# }
        return #"{"type":"session.shutdown","id":"\#(event)","timestamp":"\#(at)","data":{"shutdownType":"routine","totalPremiumRequests":2,"modelMetrics":{\#(metrics.joined(separator: ","))}}}"#
    }
}

struct CopilotUsageTests {
    private func mac() async throws -> UsageMac {
        try await UsageMac(folderName: "copilot:default", in: FileManager.default.temporaryDirectory.appending(path: "copilot-" + UUID().uuidString))
    }
    private let year = UsageQuery(.custom, from: at("2026-01-01T00:00:00Z"), zone: "UTC")
    private func by(_ g: UsageGroup) -> UsageQuery { UsageQuery(.custom, from: at("2026-01-01T00:00:00Z"), by: g, zone: "UTC") }

    @Test func theEndOfASessionSaysItsTokensForEachModel() async throws {
        let m = try await mac(), id = "5f0c1d2e-0000-4000-8000-00000000c0de"
        try m.write([Events.start(id), Events.asked, Events.answered,
                     Events.end("e-end", [("claude-sonnet-4.5", input: 52_030, output: 3_140, reasoning: 40, read: 48_000, write: 1_200, calls: 3),
                                          ("copilot/gpt-5.2-mini", input: 900, output: 60, reasoning: 0, read: 0, write: 0, calls: 1)])], "\(id)/events.jsonl")
        #expect(try await m.total() == UsageTokens(newInput: 2_830 + 900, cacheRead: 48_000, cacheWrite5m: 1_200, output: 3_200, thinking: 40))
        let models = Dictionary(try await m.report(by(.model)).rows.map { ($0.id, $0.figures.requests) }, uniquingKeysWith: +)
        #expect(Set(models.keys) == ["claude-sonnet-4-5", "gpt-5.2-mini"], "\(models)")
        #expect(try await m.report(by(.project)).rows.map(\.id) == ["Pond"])
        #expect(try await m.report(by(.provider)).rows.map(\.id) == [Provider.copilot.rawValue])
        let chats = try await m.report(by(.chat)).rows.map(\.id)
        #expect(chats.count == 1 && chats.first?.contains(id) == true, "\(chats)")
    }

    /// Copilot writes no figure for each request. Until a session ends its tokens are unknown, so nothing is counted, not zero.
    @Test func anOpenSessionHasNoTokensUntilItEnds() async throws {
        let m = try await mac(), id = "5f0c1d2e-0000-4000-8000-0000000000a1"
        try m.write([Events.start(id), Events.asked, Events.answered], "\(id).jsonl")
        _ = try await m.total()
        #expect(try await m.report(year).total.requests == 0)
        try m.append(Events.end("e-end", [("claude-sonnet-4.5", input: 100, output: 10, reasoning: 0, read: 60, write: 0, calls: 1)]) + "\n", "\(id).jsonl")
        try m.date("\(id).jsonl", Date().addingTimeInterval(5))
        #expect(try await m.total() == UsageTokens(newInput: 40, cacheRead: 60, output: 10))
        // Taken up again and ended again: its figures start anew, and both ends count.
        try m.append([Events.start(id, at: "2026-05-02T09:00:00.000Z"), Events.end("e-end-2", at: "2026-05-02T09:10:00.000Z", [("claude-sonnet-4.5", input: 5, output: 1, reasoning: 0, read: 0, write: 0, calls: 1)])].joined(separator: "\n") + "\n", "\(id).jsonl")
        try m.date("\(id).jsonl", Date().addingTimeInterval(10))
        #expect(try await m.total() == UsageTokens(newInput: 45, cacheRead: 60, output: 11))
        #expect(try await m.report(year).total.requests == 2)
        // Read again from its start, nothing counts twice.
        try await m.context.db.run("UPDATE usage_file SET size=-1,mark=NULL")
        #expect(try await m.total() == UsageTokens(newInput: 45, cacheRead: 60, output: 11))
    }

    @Test func figuresThatMakeNoSenseAreMissingAndSaidToBe() async throws {
        let m = try await mac(), id = "5f0c1d2e-0000-4000-8000-0000000000b2"
        try m.write([Events.start(id), Events.end("e-end", [("claude-sonnet-4.5", input: 10, output: 1, reasoning: 0, read: 50, write: 0, calls: 1),
                                                         ("made-up-model", input: 30, output: 3, reasoning: 0, read: 0, write: 0, calls: 1)])], "\(id).jsonl")
        #expect(try await m.total() == UsageTokens(newInput: 30, output: 3))
        let r = try await m.report(year)
        #expect(r.total.requests == 1 && r.coverage.macs.first?.failed == 1 && r.total.cost.isFloor)
    }

    @Test func chatsAreNamedByTheirFileOrFolder() {
        #expect(CopilotUsage.chat("/x/.copilot/session-state/abc/events.jsonl") == "abc")
        #expect(CopilotUsage.chat("/x/.copilot/session-state/abc.jsonl") == "abc")
        #expect(CopilotUsage.isEvent("session.shutdown") && CopilotUsage.isEvent("assistant.message") && !CopilotUsage.isEvent("session_meta"))
    }
}
