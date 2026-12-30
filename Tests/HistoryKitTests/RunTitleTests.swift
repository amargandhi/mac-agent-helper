import Foundation
import HelperCore
import SQLite3
import Testing
@testable import HistoryKit

/// Made-up files shaped like those of each tool. Every one of these was "Untitled" before.
@Suite struct RunTitleTests {
    private let a = "0b6f1c1e-0000-4000-8000-0000000000c1", b = "0b6f1c1e-0000-4000-8000-0000000000c2"
    private func user(_ text: String, _ id: String, entry: String, agent: String? = nil, uuid: String = "u1") -> String { #"{"parentUuid":null,"isSidechain":\#(agent != nil),\#(agent.map { "\"agentId\":\"\($0)\"," } ?? "")"type":"user","message":{"role":"user","content":"\#(text)"},"uuid":"\#(uuid)","timestamp":"2026-05-01T10:00:00Z","entrypoint":"\#(entry)","sessionId":"\#(id)","cwd":"/work/Park"}"# }
    private func codex(_ id: String, _ head: String, _ text: String) -> [String] { [
        #"{"timestamp":"2026-05-01T10:00:00Z","type":"session_meta","payload":{"id":"\#(id)","session_id":"\#(id)",\#(head),"cwd":"/work/Brook"}}"#,
        #"{"timestamp":"2026-05-01T10:00:01Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>x</environment_context>"}]}}"#,
        #"{"timestamp":"2026-05-01T10:00:02Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"\#(text)"}]}}"#] }
    private func titles(_ m: UsageMac) async throws -> [String: String] {
        // However long it takes: a question joins the runs for a moment only, and on a crowded Mac an answer can come before the last of them.
        while await m.engine.index(deadline: 60) > 0 {}; #expect(await m.engine.passDone()); while await m.engine.joinRuns(nil, deadline: 60, rest: 0) {}
        let runs = try await m.engine.runs(from: .distantPast, limit: 50), facts = try await m.facts({ $0.subagents = true; $0.from = at("2020-01-01T00:00:00Z") }, .init(titles: true)).titles ?? [:]
        let t = Dictionary(uniqueKeysWithValues: runs.map { ($0.id, $0.title) }); for (k, v) in facts { #expect(t[k] == v, "both lists say the same") }; return t
    }
    @Test func theFirstLineThatWasTypedNamesAChatOfEveryTool() async throws {
        let m = try await UsageMac()
        try m.write([user("## Paint the harbour wall\\nand the gate\\n\\nThank you", a, entry: "t3-code")], a + ".jsonl"); try m.write([user("<command-name>/clear</command-name>", b, entry: "sdk-cli"), user("Count the kites", b, entry: "sdk-cli", uuid: "u2")], b + ".jsonl")
        try m.write(codex("e1", #""originator":"codex_exec","source":"exec""#, "Look for the lost oar"), "e.jsonl"); try m.write(codex("t1", #""originator":"T3 Code","source":"vscode""#, "Mend the net"), "t.jsonl")
        #expect(try await titles(m) == [a: "Paint the harbour wall and the gate", b: "Count the kites", "e1": "Look for the lost oar", "t1": "Mend the net"])
    }
    @Test func aSubagentIsNamedByWhatItWasStartedForOrByItsChat() async throws {
        let m = try await UsageMac(); try m.write([user("Paint the wall", a, entry: "claude-desktop"), reply("1", "2026-05-01T10:00:01Z", session: a)], a + ".jsonl")
        for (n, more) in [("h1", ""), ("h2", ""), ("h3", "")] { try m.write([user("You are a helper. Do it.", a, entry: "claude-desktop", agent: n), reply(n, "2026-05-01T10:01:00Z", session: a, agent: n)], "\(a)/subagents/agent-\(n).jsonl"); _ = more }
        try m.write([#"{"agentType":"general","description":"Choose the colours"}"#], "\(a)/subagents/agent-h1.meta.json"); try m.write([#"{"agentType":"general","description":"Mix the paint","parentAgentId":"h1"}"#], "\(a)/subagents/agent-h2.meta.json")
        try m.write(codex("p1", #""originator":"Codex Desktop","source":"vscode""#, "Mend the net"), "p.jsonl"); try m.write(codex("k1", #""parent_thread_id":"p1","agent_path":"/root/find_the_holes","source":{"subagent":{"thread_spawn":{"parent_thread_id":"p1"}}}"#, "Find them"), "k.jsonl")
        #expect(try await titles(m) == [a: "Paint the wall", "h1": "Choose the colours", "h2": "Mix the paint", "h3": "Sub-agent of Paint the wall", "p1": "Mend the net", "k1": "find the holes"])
        let helper = try #require(try await m.facts { $0.runs = ["h2"] }.runs.first, "every run is joined, so this one is there"); #expect(helper.parent == "h1", "a helper of a helper")
    }
    @Test func theToolsOwnNameComesFirst() async throws {
        let m = try await UsageMac(), leaf = #"{"type":"summary","summary":"SUMMARY","leafUuid":"LEAF"}"#
        func summary(_ t: String, _ l: String) -> String { leaf.replacingOccurrences(of: "SUMMARY", with: t).replacingOccurrences(of: "LEAF", with: l) }
        try m.write([summary("Somebody else's chat", "elsewhere"), summary("Harbour colours", "u1"), user("hello", a, entry: "cli")], a + ".jsonl")
        try m.write([user("hello", b, entry: "cli"), #"{"type":"custom-title","customTitle":"My own name","sessionId":"\#(b)"}"#], b + ".jsonl"); #expect(try await titles(m) == [a: "Harbour colours", b: "My own name"])
    }
    @Test func aThreadOfT3CodeHasItsNameThere() async throws {
        let m = try await UsageMac(), file = m.folder.appending(path: "statev2.sqlite")
        do { let d = try Database(path: file.path)
            try await d.run("CREATE TABLE orchestration_v2_projection_threads(thread_id TEXT,title TEXT,deleted_at TEXT)"); try await d.run("CREATE TABLE orchestration_v2_projection_provider_threads(provider_thread_id TEXT,thread_id TEXT,updated_at TEXT,payload_json TEXT)")
            for (t, name, id) in [("x", "Boat repairs", a), ("y", "Net repairs", "t1"), ("z", "New thread", b)] { try await d.run("INSERT INTO orchestration_v2_projection_threads VALUES(?,?,NULL)", [.text(t), .text(name)]); try await d.run("INSERT INTO orchestration_v2_projection_provider_threads VALUES(?,?,'1',?)", [.text("p" + t), .text(t), .text(#"{"nativeThreadRef":{"nativeId":"\#(id)"}}"#)]) } }
        try m.write([user("hello", a, entry: "t3-code")], a + ".jsonl"); try m.write(codex("t1", #""originator":"T3 Code","source":"vscode""#, "hi"), "t.jsonl"); try m.write([user("Count the kites", b, entry: "t3-code")], b + ".jsonl")
        let e = HistoryEngine(m.context, roots: [m.chats], usage: [UsageRoot(url: m.chats, folder: "")], home: m.home, rest: 0, t3: file); _ = await e.index(deadline: 30)
        #expect(Dictionary(uniqueKeysWithValues: try await e.runs(from: .distantPast, limit: 9).map { ($0.id, $0.title) }) == [a: "Boat repairs", "t1": "Net repairs", b: "Count the kites"])
    }
}
