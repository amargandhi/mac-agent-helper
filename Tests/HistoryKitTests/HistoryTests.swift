import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct HistoryTests {
    @Test func streamedUsageAndAppendAcrossRestart() async throws {
        let f = try Fixture()
        try f.write(prompt + assistant(1) + assistant(8) + assistant(8))
        #expect(await f.index() == 1)
        #expect(await f.index() == 0)
        let first = try #require(await f.runs().first)
        #expect(first.title == "Find the orchard map.")
        #expect(first.model == "amber" && first.effort == "high")
        #expect(first.inputTokens == 12 && first.outputTokens == 8)
        #expect(first.promptBy == "owner" && first.project == "Park")
        #expect(try await f.find("waterfall").count == 1)
        #expect(try await f.find("privateThought").isEmpty)
        try f.append(assistant(10) + assistant(7, id: "next", hour: 1))
        let other = HistoryEngine(f.context, roots: [f.directory], rest: 0)
        #expect(await other.index(deadline: 60) == 1)
        let run = try #require(await f.runs().first)
        #expect(run.inputTokens == 24 && run.outputTokens == 17)
        #expect(try await f.points("claude") == [10, 7])
        #expect(try await f.week().ownerPrompts == 1)
    }

    @Test func codexMirrorsAndModelChange() async throws {
        let f = try Fixture()
        try f.write(codex)
        #expect(await f.index() == 1)
        try f.append(#"""
        {"type":"turn_context","timestamp":"2025-01-01T01:01:00Z","payload":{"model":"sage","effort":"high"}}
        {"type":"event_msg","timestamp":"2025-01-01T01:02:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"output_tokens":19}}}}
        {"type":"event_msg","timestamp":"2025-01-01T01:03:00Z","payload":{"type":"task_complete","last_agent_message":"Walk slowly."}}
        """#)
        #expect(await f.index() == 1)
        let run = try #require(await f.runs().first)
        #expect(run.title == "Cross the bridge")
        #expect(run.outputTokens == 19 && run.inputTokens == 100)
        #expect(run.effort == "high" && run.endedAt != nil)
        #expect(try await f.find("intermediate").isEmpty)
        #expect(try await f.find("bridge").count == 1)
        #expect(try await f.find("slowly").count == 1)
        #expect(try await f.points("codex") == [10, 9])
        let review = try await f.week()
        #expect(review.ownerPrompts == 1 && review.tokensOut == 19)
        #expect(review.byModel == ["mint": 10, "sage": 9])
        #expect(review.byProject == ["Brook": 1])
    }

    @Test func antigravityWithoutChunksOrTools() async throws {
        let f = try Fixture()
        let logs = f.directory.appending(path: "id/.system_generated/logs")
        let chunks = logs.appending(path: "chunks/transcript_full")
        try FileManager.default.createDirectory(at: chunks, withIntermediateDirectories: true)
        let text = #"""
        {"type":"USER_INPUT","source":"USER_EXPLICIT","step_index":0,"created_at":"2025-01-01T00:00:00Z","content":"Where is the garden?"}
        {"type":"PLANNER_RESPONSE","step_index":1,"created_at":"2025-01-01T00:02:00Z","model":"sky","input_tokens":8,"output_tokens":3,"content":"excluded","tool_calls":[{}]}
        {"type":"GENERIC","step_index":2,"created_at":"2025-01-01T00:03:00Z","content":"excluded"}
        {"type":"PLANNER_RESPONSE","step_index":3,"created_at":"2025-01-01T00:04:00Z","model":"sky","input_tokens":9,"output_tokens":4,"content":"Beside the pond."}
        """#
        for url in [logs.appending(path: "transcript_full.jsonl"), logs.appending(path: "transcript.jsonl"),
                    chunks.appending(path: "1.jsonl")] { try f.write(text, to: url) }
        #expect(await f.index() == 1)
        #expect(try await f.find("excluded").isEmpty)
        #expect(try await f.find("pond").count == 1)
        #expect(try await f.points("antigravity") == [7])
        #expect(try await f.week().ownerPrompts == 1)
    }

    @Test func agentReportSurvivesRewriteWithoutRatings() async throws {
        let f = try Fixture()
        try f.write(prompt + assistant(43))
        #expect(await f.index() == 1)
        try await f.engine.claim(run: "s", outcome: "done", text: "The map is ready")
        #expect(try await f.week().verdicts.isEmpty)
        try f.write(prompt.replacingOccurrences(of: "orchard", with: "beach"))
        #expect(await f.index() == 1)
        let run = try #require(await f.runs().first)
        #expect(run.claim?.contains("ready") == true && run.verdict == nil)
        #expect(try await f.week().notes.allSatisfy { !$0.contains("verdict") })
        #expect(try await f.find("orchard").isEmpty)
        #expect(try await f.find("beach").count == 1)
        // The words are gone, but the tokens were used: a rewritten chat does not give them back.
        #expect(try await f.points("claude") == [43])
    }

    @Test func noSensitiveContentOrToolOutput() async throws {
        let f = try Fixture()
        try f.write(prompt.replacingOccurrences(of: "orchard", with: "orchard API_KEY=exampleValue") + #"""
        {"type":"user","message":{"content":[{"type":"tool_result","content":"forbidden"}]}}
        {"type":"assistant","message":{"content":[{"type":"text","text":"forbidden"},{"type":"tool_use","input":"forbidden"}]}}
        {"type":"assistant","message":{"content":[{"type":"text","text":"forbidden sk-proj-madeupvalue"}]}}
        {"type":"assistant","message":{"content":"forbidden Authorization: Bearer exampleValue"}}
        """#)
        try f.write(codex, to: f.directory.appending(path: "token-cache.jsonl"))
        #expect(await f.index() == 1)
        // The messages are found by their other words. What a tool was given or gave back is not.
        #expect(try await f.find("orchard").count == 1)
        #expect(try await f.find("forbidden").count == 2)
        #expect(try await f.runs().first?.title == "Redacted prompt")
        let words = try await f.context.db.run("SELECT body FROM history_fts").compactMap { $0["body"]?.string }
        #expect(words == ["Find the orchard API_KEY=[removed]\nmap.", "forbidden [removed]", "forbidden Authorization: [removed]"], "\(words)")
    }

    @Test func safeFTS() async throws {
        let f = try Fixture()
        try f.write(prompt)
        #expect(await f.index() == 1)
        for q in ["", "\" * ", "NOT ) OR:", "a:b ^ -", "NEAR( , )", "\u{0}", String(repeating: "a ", count: 600)] {
            _ = try await f.find(q)
        }
        let hit = try #require(await f.find("\"orchard * (map").first)
        #expect(hit.snippet == "Find the orchard map.")
        #expect(try await f.engine.search("map", limit: -1).isEmpty)
    }

    @Test func attributionAndUnknowns() async throws {
        let f = try Fixture()
        for (label, field) in ["agent": "\"isSidechain\":true,\"agentId\":\"agent\"",
                               "t3": "\"entrypoint\":\"t3-code\"", "unknown": "\"promptSource\":\"sdk\""] {
            let line = prompt.replacingOccurrences(of: "\"turnOrigin\":\"human\"", with: field)
                .replacingOccurrences(of: "\"sessionId\":\"s\"", with: "\"sessionId\":\"\(label)\"")
            try f.write(line, to: f.directory.appending(path: label + ".jsonl"))
        }
        #expect(await f.index() == 3)
        let runs = try await f.runs()
        #expect(Set(runs.map(\.promptBy)) == ["t3", "agent", "unknown"])
        #expect(runs.allSatisfy { $0.title == "Find the orchard map." && $0.verdict == nil })
        #expect(try await f.week().ownerPrompts == 0)
    }

    @Test func activityInsideReviewWindow() async throws {
        let f = try Fixture()
        let old = (prompt + assistant(72)).replacingOccurrences(of: "2025-01-01", with: "2024-12-01")
        let future = assistant(93, id: "later").replacingOccurrences(of: "2025-01-01", with: "2025-02-01")
        try f.write(old + assistant(2, id: "current") + future)
        #expect(await f.index() == 1)
        let review = try await f.week()
        #expect(review.ownerPrompts == 0)
        #expect(review.runs == 1 && review.tokensOut == 2)
        #expect(review.byModel == ["amber": 2])
    }

    @Test func codexPerMessageThenCumulative() async throws {
        let f = try Fixture()
        let event = #"""
        {"type":"event_msg","timestamp":"2025-01-01T00:08:00Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":12,"output_tokens":4}}}}

        """#
        try f.write(codex + event + event)
        #expect(await f.index() == 1)
        #expect(try await f.points("codex") == [14])
        try f.append(#"""
        {"type":"event_msg","timestamp":"2025-01-01T00:10:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":52,"output_tokens":14}}}}
        """#)
        #expect(await f.index() == 1)
        #expect(try await f.points("codex") == [14])
        #expect(try await f.runs().first?.inputTokens == 52)
    }
}
