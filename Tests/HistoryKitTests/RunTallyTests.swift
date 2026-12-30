import Foundation
import HelperCore
import Testing
@testable import HistoryKit

// Lines shaped like those of the tools, made up for these tests.
private let sid = "0b6f1c1e-0000-4000-8000-0000000000a1"
private func says(_ id: String, _ time: String, _ content: String, stop: String? = "end_turn", run: String = sid, agent: String? = nil) -> String {
    #"{"parentUuid":null,"isSidechain":\#(agent != nil),\#(agent.map { #""agentId":"\#($0)","# } ?? "")"message":{"model":"amber","id":"\#(id)","type":"message","role":"assistant","content":[\#(content)],"stop_reason":\#(stop.map { "\"\($0)\"" } ?? "null"),"usage":{"input_tokens":1,"output_tokens":1}},"requestId":"r\#(id)","type":"assistant","uuid":"u\#(id)","timestamp":"\#(time)","cwd":"/work/Park","sessionId":"\#(run)","version":"2.1.0","entrypoint":"cli"}"#
}
private func call(_ id: String, _ name: String, _ input: String = "{}") -> String { #"{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}"# }
private func back(_ id: String, _ time: String, bad: Bool = false, extra: String = "", run: String = sid) -> String {
    #"{"parentUuid":"x","isSidechain":false,"type":"user","message":{"role":"user","content":[{"tool_use_id":"\#(id)","type":"tool_result","content":"a private answer"\#(bad ? #","is_error":true"# : "")}]},"uuid":"b\#(id)","timestamp":"\#(time)"\#(extra),"cwd":"/work/Park","sessionId":"\#(run)"}"#
}
private func typed(_ text: String, _ time: String, run: String = sid) -> String { #"{"parentUuid":"x","isSidechain":false,"type":"user","message":{"role":"user","content":\#(text)},"uuid":"t\#(time)","timestamp":"\#(time)","cwd":"/work/Park","sessionId":"\#(run)","entrypoint":"cli"}"# }
private func notice(_ text: String, _ kind: String, _ time: String) -> String {
    #"{"parentUuid":"x","isSidechain":false,"type":"assistant","uuid":"n","timestamp":"\#(time)","message":{"id":"n1","model":"<synthetic>","role":"assistant","stop_reason":"stop_sequence","type":"message","usage":{"input_tokens":0,"output_tokens":0},"content":[{"type":"text","text":"\#(text)"}]},"error":"\#(kind)","isApiErrorMessage":true,"sessionId":"\#(sid)"}"#
}
private func event(_ body: String, _ time: String) -> String { #"{"timestamp":"\#(time)","type":"event_msg","payload":{\#(body)}}"# }
private func step(_ body: String, _ time: String) -> String { #"{"timestamp":"\#(time)","type":"response_item","payload":{\#(body)}}"# }
private let text = #"{"type":"text","text":"Done."}"#

@Suite struct RunTallyTests {
    private func run(_ lines: [String], _ name: String = sid + ".jsonl", id: String? = nil) async throws -> RunFact {
        let m = try await UsageMac(); try m.write(lines, name); try await m.count()
        return try #require(try await m.facts { $0.subagents = true }.runs.first { id == nil || $0.run == id })
    }
    @Test func aClaudeRunSaysWhichToolsItUsedAndWhatItChanged() async throws {
        let r = try await run([
            says("1", "2026-05-01T10:00:00Z", call("a", "Edit", #"{"file_path":"/work/Park/secret-plan.md","old_string":"x","new_string":"y"}"#), stop: "tool_use"),
            back("a", "2026-05-01T10:00:01Z", extra: #","toolUseResult":{"filePath":"/work/Park/secret-plan.md","structuredPatch":[{"oldStart":1,"oldLines":2,"newStart":1,"newLines":3,"lines":[" same","-x","+y","+z"]}]}"#),
            says("2", "2026-05-01T10:00:02Z", call("b", "Write", #"{"file_path":"/work/Park/new.md","content":"one\ntwo\n"}"#), stop: "tool_use"),
            back("b", "2026-05-01T10:00:03Z", extra: #","toolUseResult":{"type":"create","filePath":"/work/Park/new.md","content":"one\ntwo\n","structuredPatch":[]}"#),
            says("3", "2026-05-01T10:00:04Z", call("c", "Edit", #"{"file_path":"/work/Park/third.md"}"#) + "," + call("d", "Bash", #"{"command":"ls \"is_error\":true"}"#), stop: "tool_use"),
            back("c", "2026-05-01T10:00:05Z", bad: true), back("d", "2026-05-01T10:00:06Z"), says("4", "2026-05-01T10:01:00Z", text)
        ])
        #expect(r.tools == RunTools(used: 4, failed: 1, filesChanged: 2, linesAdded: 4, linesRemoved: 1, byTool: ["Edit": 2, "Write": 1, "Bash": 1]) && r.stop == .finished && r.stopAt == at("2026-05-01T10:01:00Z"))
        // Without the tool's own patch nobody knows how many lines it was. The file is counted all the same.
        let plain = try await run([says("1", "2026-05-01T10:00:00Z", call("a", "Edit", #"{"file_path":"/f"}"#), stop: "tool_use"), back("a", "2026-05-01T10:00:01Z")]); #expect(plain.tools?.filesChanged == 1 && plain.tools?.linesAdded == nil && plain.stop == .open && plain.stopAt == nil)
    }
    @Test func aLimitIsToldFromAnErrorAnInterruptionAndANormalEnd() async throws {
        let start = says("1", "2026-05-01T10:00:00Z", call("a", "Bash"), stop: "tool_use"), when = "2026-05-01T10:05:00Z"
        for (words, kind, stop) in [("You've hit your session limit · resets 3pm", "rate_limit", RunStop.limit), ("You've hit your weekly limit · resets Mon", "rate_limit", .limit), ("Claude AI usage limit reached|1750000000", "rate_limit", .limit), ("5-hour limit reached ∙ resets 3pm", "rate_limit", .limit), ("Credit balance is too low", "billing_error", .limit),
                                    ("API Error: Request rejected (429)", "rate_limit", .error), ("API Error: 529 Overloaded", "overloaded", .error), ("Please run /login", "authentication_failed", .error)] {
            let r = try await run([start, notice(words, kind, when)]); #expect(r.stop == stop && r.stopAt == at(when), "\(words)")
        }
        #expect(try await run([start, typed(#"[{"type":"text","text":"[Request interrupted by user for tool use]"}]"#, when)]).stop == .interrupted)
        #expect(try await run([start, says("2", when, text)]).stop == .finished)
        // Somebody who only talks about a limit was not stopped by one.
        #expect(try await run([start, says("2", when, #"{"type":"text","text":"You've hit your session limit"}"#)]).stop == .finished)
        #expect(try await run([says("2", when, text), typed(#""One more thing""#, "2026-05-01T10:06:00Z")]).stop == .open); #expect(try await run([says("2", when, text), typed(#""<command-name>/exit</command-name>""#, "2026-05-01T10:06:00Z")]).stop == .finished)
        // It went on after the limit was reset.
        #expect(try await run([start, notice("You've hit your session limit", "rate_limit", when), typed(#""Go on""#, "2026-05-01T12:00:00Z"), says("3", "2026-05-01T12:01:00Z", text)]).stop == .finished)
    }
    @Test func aSubagentAndACopiedStartAreNotCountedTwice() async throws {
        let m = try await UsageMac(), old = "0b6f1c1e-0000-4000-8000-0000000000b2"
        try m.write([says("1", "2026-05-01T10:00:00Z", call("a", "Agent"), stop: "tool_use"), back("a", "2026-05-01T10:03:00Z"), says("2", "2026-05-01T10:04:00Z", text)], sid + ".jsonl")
        try m.write([says("s1", "2026-05-01T10:01:00Z", call("x", "Read") + "," + call("y", "Read"), stop: "tool_use", agent: "h1"), notice("You've hit your session limit", "rate_limit", "2026-05-01T10:02:00Z").replacingOccurrences(of: "\"isSidechain\":false", with: "\"isSidechain\":true,\"agentId\":\"h1\"")], "\(sid)/subagents/agent-h1.jsonl")
        // A chat that goes on from the first one begins with its lines, under the old id.
        try m.write([says("1", "2026-05-01T10:00:00Z", call("a", "Agent"), stop: "tool_use"), says("9", "2026-05-02T10:00:00Z", call("z", "Grep"), stop: "tool_use", run: old)], old + ".jsonl"); try await m.count()
        let r = Dictionary(uniqueKeysWithValues: try await m.facts { $0.subagents = true }.runs.map { ($0.run, $0) })
        #expect(r[sid]?.tools?.byTool == ["Agent": 1] && r[sid]?.stop == .finished && r["h1"]?.tools?.byTool == ["Read": 2] && r["h1"]?.stop == .limit && r["h1"]?.parent == sid && r[old]?.tools?.byTool == ["Grep": 1] && r[old]?.stop == .open)
        #expect(try await m.facts { $0.stop = "limit"; $0.subagents = true }.runs.map(\.run) == ["h1"])
    }
    @Test func aCodexRunSaysTheSame() async throws {
        let head = [meta("c1", "2026-05-01T10:00:00Z"), turn("2026-05-01T10:00:01Z"), event(#""type":"task_started""#, "2026-05-01T10:00:02Z"), record("x", "2026-05-01T10:00:05Z", [100, 40, 0, 20, 5])], end = "2026-05-01T10:09:00Z"
        func ends(_ more: [String]) async throws -> RunFact { try await run(head + more, "rollout.jsonl") }
        let r = try await ends([
            step(#""type":"function_call","name":"exec_command","arguments":"{\"cmd\":\"cat private\"}","call_id":"a""#, "2026-05-01T10:01:00Z"), step(#""type":"function_call_output","call_id":"a","output":"Chunk ID: 1\nProcess exited with code 2\nOutput:\nprivate words""#, "2026-05-01T10:01:01Z"),
            step(#""type":"function_call","name":"exec_command","arguments":"{}","call_id":"b""#, "2026-05-01T10:01:02Z"), step(#""type":"function_call_output","call_id":"b","output":"Process exited with code 0\nOutput:\nProcess exited with code 1""#, "2026-05-01T10:01:03Z"),
            step(#""type":"custom_tool_call","name":"apply_patch","input":"*** Begin Patch","call_id":"p""#, "2026-05-01T10:01:04Z"),
            event(#""type":"patch_apply_end","call_id":"p","success":true,"changes":{"/work/a.md":{"type":"update","unified_diff":"@@ -1,2 +1,2 @@\n same\n-old\n+new\n+more\n","move_path":null},"/work/b.md":{"type":"add","content":"1\n2\n3\n"}}"#, "2026-05-01T10:01:05Z"),
            event(#""type":"task_complete","last_agent_message":"Done.""#, end)])
        #expect(r.tools == RunTools(used: 3, failed: 1, filesChanged: 2, linesAdded: 5, linesRemoved: 1, byTool: ["exec_command": 2, "apply_patch": 1]) && r.stop == .finished && r.stopAt == at(end))
        #expect(try await ends([event(#""type":"task_complete","last_agent_message":null,"error":{"message":"x","codex_error_info":"usage_limit_exceeded"}"#, end)]).stop == .limit)
        #expect(try await ends([event(#""type":"task_complete","last_agent_message":null,"error":{"message":"x","codex_error_info":"server_overloaded"}"#, end)]).stop == .error); #expect(try await ends([event(#""type":"task_complete","last_agent_message":null,"error":{"message":"x","codex_error_info":{"http_connection_failed":{"http_status_code":500}}}"#, end)]).stop == .error)
        #expect(try await ends([event(#""type":"turn_aborted","reason":"interrupted""#, end)]).stop == .interrupted); #expect(try await ends([]).stop == .open); #expect(try await ends([event(#""type":"task_complete","last_agent_message":null"#, end)]).stop == .unknown)
        #expect(try await ends([event(#""type":"token_count","info":null,"rate_limits":{"primary":{"used_percent":100.0,"window_minutes":300,"resets_at":1777632000},"rate_limit_reached_type":"rate_limit_reached"}"#, "2026-05-01T10:08:00Z"), event(#""type":"task_complete","last_agent_message":null"#, end)]).stop == .limit)
    }
    @Test func aNewerCodexChatIsCountedByItsFinishedSteps() async throws {
        let r = try await run([meta("c1", "2026-05-01T10:00:00Z"), turn("2026-05-01T10:00:01Z"), record("x", "2026-05-01T10:00:05Z", [100, 40, 0, 20, 5]),
            event(#""type":"item_completed","item":{"type":"UserMessage","id":"m","content":[]}"#, "2026-05-01T10:00:06Z"), step(#""type":"custom_tool_call","name":"exec","call_id":"a","input":"private""#, "2026-05-01T10:01:00Z"),
            event(#""type":"item_completed","item":{"type":"CommandExecution","id":"1","command":["private"],"status":"completed"}"#, "2026-05-01T10:01:01Z"), event(#""type":"item_completed","item":{"type":"CommandExecution","id":"2","status":"failed"}"#, "2026-05-01T10:01:02Z"),
            event(#""type":"item_completed","item":{"type":"McpToolCall","id":"3","server":"s","tool":"lookup","status":"completed"}"#, "2026-05-01T10:01:03Z"), event(#""type":"item_completed","item":{"type":"FileChange","id":"4","status":"completed","changes":{"/a":{"type":"delete","content":"1\n2\n"}}}"#, "2026-05-01T10:01:04Z"),
            event(#""type":"task_complete","last_agent_message":"Done.""#, "2026-05-01T10:02:00Z")], "rollout.jsonl")
        #expect(r.tools == RunTools(used: 4, failed: 1, filesChanged: 1, linesAdded: 0, linesRemoved: 2, byTool: ["shell": 2, "lookup": 1, "apply_patch": 1]))
    }
    @Test func readingAgainAddsNothingAndNoWordsAreKept() async throws {
        let m = try await UsageMac(), lines = [says("1", "2026-05-01T10:00:00Z", call("a", "Edit", #"{"file_path":"/work/Park/secret-plan.md"}"#), stop: "tool_use"), back("a", "2026-05-01T10:00:01Z")]
        try m.write(lines, sid + ".jsonl"); try await m.count(); let first = try await m.facts().runs; #expect(first[0].tools?.used == 1)
        try m.append(says("2", "2026-05-01T10:02:00Z", call("b", "Bash", #"{"command":"private"}"#), stop: "tool_use") + "\n" + back("b", "2026-05-01T10:02:01Z", bad: true) + "\n", sid + ".jsonl"); try await m.count()
        let second = try await m.facts().runs; #expect(second[0].tools == RunTools(used: 2, failed: 1, filesChanged: 1, byTool: ["Edit": 1, "Bash": 1]))
        // A copy of the whole chat somewhere else, and the same file written anew.
        try m.write(lines, "copy/" + sid + ".jsonl"); try await m.count(); #expect(try await m.facts().runs == second)
        for t in ["usage_file", "run_tally", "run_note", "usage_name"] { for r in try await m.context.db.run("SELECT * FROM \(t)") { for (k, v) in r where k != "path" { let s = switch v { case .text(let s): s; case .blob(let d): String(decoding: d, as: UTF8.self); default: "" }; #expect(!s.contains("secret-plan") && !s.contains("private"), "\(t).\(k)") } } }
    }
    /// A database of the version before has counted everything and knows nothing of this.
    @Test func oldChatsAreFilledInSlowlyWithoutCountingTheirTokensAgain() async throws {
        let m = try await UsageMac(), before = [says("1", "2026-05-01T10:00:00Z", call("a", "Bash"), stop: "tool_use"), back("a", "2026-05-01T10:00:01Z"), says("2", "2026-05-01T10:02:00Z", text)]
        try m.write(before, sid + ".jsonl"); try await m.count(); let total = try await m.report().total
        try await m.context.db.run("UPDATE usage_file SET mark=CAST(json_remove(CAST(mark AS TEXT),'$.state.tally') AS BLOB)"); for t in ["run_tally", "run_note", "run_fact", "run_part"] { try await m.context.db.run("DELETE FROM \(t)") }; try await m.context.db.set("run_facts", "")
        let again = try await UsageMac(in: m.folder); let old = try await again.facts().runs[0]; #expect(old.tools == nil && old.stop == .unknown)
        try await again.count(); let r = try await again.facts().runs[0]; #expect(r.tools?.used == 1 && r.stop == .finished); #expect(try await again.report().total == total); let left = try await again.context.db.run("SELECT 1 x FROM run_again"); #expect(left.isEmpty)
        #expect(try await again.engine.usageCounter().coverage().complete)
        let read = await again.engine.usageCounter().bytesRead; try await again.count(); #expect(await again.engine.usageCounter().bytesRead == read, "once is enough")
        // It goes on from there like any other.
        try again.append(says("3", "2026-05-01T10:03:00Z", call("c", "Bash"), stop: "tool_use") + "\n", sid + ".jsonl"); try await again.count(); #expect(try await again.facts().runs[0].tools?.used == 2); #expect(m.id == again.id)
    }
    @Test func aRepositoryAndItsWorktreesAreOneProject() throws {
        let top = FileManager.default.temporaryDirectory.appending(path: "places-" + UUID().uuidString); defer { try? FileManager.default.removeItem(at: top) }
        func make(_ p: String) throws { try FileManager.default.createDirectory(at: top.appending(path: p), withIntermediateDirectories: true) }
        try make("Harbour/.git/worktrees/fix"); try make("Harbour/Sources/Kit"); try make("elsewhere/fix/Sources"); try make("Plain")
        try Data("gitdir: \(top.path)/Harbour/.git/worktrees/fix\n".utf8).write(to: top.appending(path: "elsewhere/fix/.git"))
        let p = UsagePlaces(home: "/Users/made-up"); func name(_ s: String) -> String? { p.look(s).project }
        #expect(name(top.path + "/Harbour") == "Harbour" && name(top.path + "/Harbour/Sources/Kit") == "Harbour" && name(top.path + "/elsewhere/fix/Sources") == "Harbour" && name(top.path + "/Plain") == "Plain")
        #expect(name("/Users/made-up/Harbour/.claude/worktrees/brave-otter") == "Harbour" && name("/Users/made-up/.codex/worktrees/a1b2/Harbour/Sources") == "Harbour" && name("/Users/made-up/.t3/worktrees/Harbour/t3code-1a") == "Harbour" && name("/gone/Lake") == "Lake")
    }
}
