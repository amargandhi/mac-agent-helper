import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Grok Build's sessions as its terminal program lays them out: `<url-encoded folder>/<session id>/summary.json` and `usage.json`,
/// beside the conversation's own `updates.jsonl` and `chat_history.jsonl`. Every figure, folder and id here is made up.
struct GrokUsageTests {
    private static let one = "019b5a10-0000-7000-8000-000000000001", two = "019b5a10-0000-7000-8000-000000000002", child = "019b5a10-0000-7000-8000-000000000003"
    private func mac() async throws -> UsageMac {
        try await UsageMac(folderName: "grok:default", in: FileManager.default.temporaryDirectory.appending(path: "grok-" + UUID().uuidString))
    }
    private func group(_ cwd: String) -> String { cwd.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! }
    private func json(_ o: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]), as: UTF8.self) }
    private func summary(_ id: String, cwd: String, model: String = "grok-build-1", kind: String = "interactive", parent: String? = nil) -> String {
        var o: [String: Any] = ["info": ["id": id, "cwd": cwd], "generated_title": "made-up title", "current_model_id": model, "session_kind": kind,
                                "created_at": "2026-05-01T09:00:00Z", "updated_at": "2026-05-01T10:05:00Z", "num_messages": 4, "chat_format_version": 1]
        if let parent { o["parent_session_id"] = parent }
        return json(o)
    }
    /// One turn as `grok usage <id>` prints it. `models`: per model input, output, cache read, cache write.
    private func turn(_ n: Int, id: String?, at: String, input: Int, output: Int, write: Int = 0, reasoning: Int = 0, total: Int, model: String? = nil, models: [String: [Int]] = [:]) -> [String: Any] {
        var t: [String: Any] = ["turnNumber": n, "endedAt": at, "inputTokens": input, "outputTokens": output, "cacheCreationTokens": write, "reasoningTokens": reasoning,
                                "totalTokens": total, "modelCalls": 2, "costUsdTicks": 1_000_000, "costIsPartial": false, "usageIsIncomplete": false]
        if let id { t["turnId"] = id }; if let model { t["primaryModelId"] = model }
        if !models.isEmpty { t["modelUsage"] = models.mapValues { ["inputTokens": $0[0], "outputTokens": $0[1], "cacheReadInputTokens": $0[2], "cacheCreationInputTokens": $0[3], "modelCalls": 1] } }
        return t
    }
    private func usage(_ id: String, _ turns: [[String: Any]]) -> String { json(["sessionId": id, "updatedAt": "2026-05-01T10:05:00Z", "turns": turns]) }
    private func write(_ m: UsageMac, _ id: String, cwd: String, summary s: String? = nil, _ turns: [[String: Any]]) throws {
        let dir = group(cwd) + "/" + id
        try m.write([s ?? summary(id, cwd: cwd)], dir + "/summary.json")
        try m.write([usage(id, turns)], dir + "/usage.json")
        // The conversation itself, with figures that look like usage, must never be counted.
        try m.write([#"{"sessionUpdate":"agent_message_chunk","_meta":{"usage":{"inputTokens":999999,"outputTokens":999999}}}"#], dir + "/updates.jsonl")
        try m.write([#"{"role":"assistant","usage":{"input_tokens":999999,"output_tokens":999999},"message":{"model":"claude-opus-4-6","usage":{"input_tokens":999999,"output_tokens":5}}}"#], dir + "/chat_history.jsonl")
        try m.write([#"{"turnCount":2,"contextTokensUsed":999999,"primaryModelId":"grok-build-1"}"#], dir + "/signals.json")
    }
    private func q(_ g: UsageGroup) -> UsageQuery { UsageQuery(.custom, from: at("2026-01-01T00:00:00Z"), by: g, zone: "UTC") }

    @Test func eachTurnIsCountedPerModelWithItsProjectAndChat() async throws {
        let m = try await mac()
        // Headless shape: input leaves the cache out, total = input + cache read + cache write + output.
        try write(m, Self.one, cwd: "/work/Pond", [
            turn(1, id: "t-1", at: "2026-05-01T10:00:00Z", input: 120, output: 30, write: 50, reasoning: 10, total: 1200,
                 models: ["grok-build-1": [100, 20, 900, 50], "grok-build-mini": [20, 10, 100, 0]]),
            turn(2, id: "t-2", at: "2026-05-01T10:05:00Z", input: 40, output: 8, reasoning: 3, total: 548, model: "grok-build-1")
        ])
        #expect(try await m.total() == UsageTokens(newInput: 160, cacheRead: 1500, cacheWrite5m: 50, output: 38, thinking: 3))
        let models = Dictionary(try await m.report(q(.model)).rows.map { ($0.id, $0.figures.requests) }, uniquingKeysWith: +)
        #expect(models == ["grok-build-1": 2, "grok-build-mini": 1])
        #expect(try await m.report(q(.provider)).rows.map(\.id) == ["grok"])
        #expect(try await m.report(q(.project)).rows.map(\.id) == ["Pond"])
    }

    @Test func inputThatHoldsTheCacheIsSplitByTheTurnsTotal() async throws {
        let m = try await mac()
        // Session-update shape: input is the whole prompt, so total = input + output.
        try write(m, Self.one, cwd: "/work/Pond", [turn(1, id: "t-1", at: "2026-05-01T10:00:00Z", input: 1050, output: 20, write: 50, total: 1070,
                                                       models: ["grok-build-1": [1050, 20, 900, 50]])])
        #expect(try await m.total() == UsageTokens(newInput: 100, cacheRead: 900, cacheWrite5m: 50, output: 20))
    }

    @Test func aTurnRewrittenWithMoreIsCountedOnceAndTheNewOneAdded() async throws {
        let m = try await mac()
        let first = turn(1, id: "t-1", at: "2026-05-01T10:00:00Z", input: 10, output: 5, total: 15, model: "grok-build-1")
        try write(m, Self.one, cwd: "/work/Pond", [first])
        #expect(try await m.total().total == 15)
        try m.write([usage(Self.one, [first, turn(2, id: "t-2", at: "2026-05-01T10:01:00Z", input: 7, output: 3, total: 10, model: "grok-build-1")])], group("/work/Pond") + "/\(Self.one)/usage.json")
        try m.date(group("/work/Pond") + "/\(Self.one)/usage.json", Date().addingTimeInterval(2))
        #expect(try await m.total().total == 25)
        try await m.count()
        #expect(try await m.total().total == 25)
    }

    @Test func subagentsAreInTheirParentsTurnAndForksShareTheirTurns() async throws {
        let m = try await mac()
        let shared = turn(1, id: "t-1", at: "2026-05-01T10:00:00Z", input: 10, output: 5, total: 15, model: "grok-build-1")
        try write(m, Self.one, cwd: "/work/Pond", [shared])
        // A fork copies the turns it started from, with their ids.
        try write(m, Self.two, cwd: "/work/Pond", summary: summary(Self.two, cwd: "/work/Pond", kind: "fork", parent: Self.one),
                  [shared, turn(2, id: "t-9", at: "2026-05-01T11:00:00Z", input: 4, output: 1, total: 5, model: "grok-build-1")])
        try write(m, Self.child, cwd: "/work/Pond", summary: summary(Self.child, cwd: "/work/Pond", kind: "subagent", parent: Self.one),
                  [turn(1, id: "c-1", at: "2026-05-01T10:00:30Z", input: 500, output: 500, total: 1000, model: "grok-build-mini")])
        #expect(try await m.total().total == 20)
        #expect(try await m.report().total.requests == 2)
    }

    @Test func unknownIsNeverZero() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "grok-" + UUID().uuidString), dir = home.appending(path: group("/work/Pond") + "/" + Self.one)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: home) }
        try Data(summary(Self.one, cwd: "/work/Pond").utf8).write(to: dir.appending(path: "summary.json"))
        let file = dir.appending(path: "usage.json")
        // Figures that are not numbers, a turn with none at all, and one that is not an object.
        try Data(json(["turns": [["turnNumber": 1, "turnId": "t-1", "inputTokens": "ten", "outputTokens": true], ["turnNumber": 2, "turnId": "t-2"], "turn three"]]).utf8).write(to: file)
        let read = try GrokUsage.read(TranscriptFile(url: file, size: 1, modified: 1_800_000_000), UsagePlaces(home: home.path), after: nil)
        #expect(read.items.isEmpty && read.unreadable == 2)
        try Data("not json".utf8).write(to: file)
        #expect(throws: (any Error).self) { try GrokUsage.read(TranscriptFile(url: file, size: 1, modified: 1), UsagePlaces(home: home.path), after: nil) }
    }

    @Test func withoutTurnsTheWholeChatIsOneRequestAtItsLastTurn() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "grok-" + UUID().uuidString), dir = home.appending(path: "slug-made-up/" + Self.one)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: home) }
        // A folder name too long to encode is a slug; `.cwd` beside the chats says which folder it was.
        try Data("/work/Long Pond\n".utf8).write(to: home.appending(path: "slug-made-up/.cwd"))
        try Data(json(["info": ["id": Self.one], "last_active_at": "2026-05-02T08:00:00Z", "current_model_id": "grok-build-1"]).utf8).write(to: dir.appending(path: "summary.json"))
        let file = dir.appending(path: "usage.json")
        try Data(json(["session": ["inputTokens": 30, "outputTokens": 6, "totalTokens": 136, "turnCount": 3]]).utf8).write(to: file)
        let items = try GrokUsage.read(TranscriptFile(url: file, size: 1, modified: 1), UsagePlaces(home: home.path), after: nil).items
        #expect(items.count == 1)
        let i = try #require(items.first)
        #expect(i.provider == .grok && i.chat == Self.one && i.run == Self.one && i.model == "grok-build-1" && i.project == "Long Pond")
        #expect(i.at == at("2026-05-02T08:00:00Z").timeIntervalSince1970 && i.grade == 1)
        #expect(i.tokens == UsageTokens(newInput: 30, cacheRead: 100, output: 6))
    }

    @Test func timesAndFolderNames() {
        #expect(GrokUsage.time("2026-05-01T10:00:00.250Z") == at("2026-05-01T10:00:00Z").timeIntervalSince1970 + 0.25)
        #expect(GrokUsage.time(1_777_629_600_000) == 1_777_629_600 && GrokUsage.time(1_777_629_600) == 1_777_629_600)
        #expect(GrokUsage.time(true) == nil && GrokUsage.time("yesterday") == nil && GrokUsage.time(12) == nil)
        #expect(GrokUsage.cwd(of: URL(filePath: "/x/%2FUsers%2Fme%2FMy%20Repo")) == "/Users/me/My Repo")
        #expect(UsageTold.amounts(.grok) == [.newInput, .cacheRead, .cacheWrite, .output, .thinking])
    }
}
