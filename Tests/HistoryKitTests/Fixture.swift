import Foundation
import HelperCore
import Testing
@testable import HistoryKit

final class Fixture {
    let directory: URL
    let file: URL
    let context: HelperContext
    let engine: HistoryEngine
    let date = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01 00:00 UTC

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appending(path: "session.jsonl")
        context = HelperContext(config: try ConfigStore(url: directory.appending(path: "config.json")),
                                db: try Database(path: directory.appending(path: "db.sqlite").path))
        engine = HistoryEngine(context, roots: [directory], rest: 0)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func write(_ text: String, to url: URL? = nil) throws {
        try Data(text.utf8).write(to: url ?? file)
    }

    func append(_ text: String) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    func runs() async throws -> [RunRecord] { try await engine.runs(from: .distantPast, limit: 50) }
    func find(_ q: String) async throws -> [SearchHit] { try await engine.search(q, limit: 10) }
    func week() async throws -> WeekReview { try await engine.week(ending: date.addingTimeInterval(7200)) }

    func points(_ name: String) async throws -> [Double?] {
        try await context.db.points("tokens/" + name, from: date, to: date.addingTimeInterval(7200)).map(\.value)
    }

    func index() async -> Int {
        // It ends as soon as all is read. A decoder is a program of its own at background priority, which a crowded Mac can keep waiting for minutes.
        let result = await engine.index(deadline: 600)
        #expect(await engine.indexFailures == 0)
        return result
    }
}

let prompt = #"""
{"type":"user","uuid":"p1","sessionId":"s","turnOrigin":"human","cwd":"/repo/Park","timestamp":"2025-01-01T00:05:00.234Z","message":{"role":"user","content":"Find the orchard\nmap."}}

"""#

func assistant(_ output: Int, id: String = "reply", hour: Int = 0) -> String {
    #"""
    {"type":"assistant","sessionId":"s","timestamp":"2025-01-01T0\#(hour):10:00Z","effort":"high","message":{"id":"\#(id)","model":"amber","usage":{"input_tokens":12,"output_tokens":\#(output)},"stop_reason":"end_turn","content":[{"type":"thinking","thinking":"privateThought"},{"type":"text","text":"Look north of the waterfall."}]}}

    """#
}

let codex = #"""
{"type":"session_meta","timestamp":"2025-01-01T00:00:00Z","payload":{"id":"c","source":"cli","cwd":"/repo/Brook"}}
{"type":"response_item","timestamp":"2025-01-01T00:01:00Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"# AGENTS.md instructions"},{"type":"input_text","text":"<environment_context>"}]}}
{"type":"turn_context","timestamp":"2025-01-01T00:01:00Z","payload":{"model":"mint","effort":"low"}}
{"type":"response_item","timestamp":"2025-01-01T00:02:00Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>"},{"type":"input_text","text":"Cross the bridge"}]}}
{"type":"event_msg","timestamp":"2025-01-01T00:02:00Z","payload":{"type":"user_message","message":"Cross the bridge"}}
{"type":"response_item","timestamp":"2025-01-01T00:04:00Z","payload":{"type":"message","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"intermediate"}]}}
{"type":"response_item","timestamp":"2025-01-01T00:05:00Z","payload":{"type":"function_call_output","output":"intermediate"}}
{"type":"event_msg","timestamp":"2025-01-01T00:06:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":40,"output_tokens":10},"last_token_usage":{"input_tokens":40,"output_tokens":10}}}}
{"type":"event_msg","timestamp":"2025-01-01T00:06:01Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":40,"output_tokens":10}}}}
{"type":"response_item","timestamp":"2025-01-01T00:09:00Z","payload":{"type":"message","role":"assistant","phase":"final_answer","content":[{"type":"output_text","text":"Walk slowly."}]}}

"""#
