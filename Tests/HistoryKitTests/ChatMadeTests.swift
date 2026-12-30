import Foundation
import HelperCore
@testable import HistoryKit
import Testing

/// Made-up chats. Only a command's own answer makes a link sure.
@Suite struct ChatMadeTests {
    private func read(_ lines: [[String: Any]]) throws -> ChatMade {
        let f = FileManager.default.temporaryDirectory.appending(path: "made-\(UUID().uuidString).jsonl"); defer { try? FileManager.default.removeItem(at: f) }
        try lines.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }.joined(separator: "\n").write(to: f, atomically: true, encoding: .utf8); return try #require(MadeReader.read(f.path, "run"))
    }
    private func at(_ s: Int) -> String { Date(timeIntervalSince1970: 1_800_000_000 + Double(s)).formatted(.iso8601) }
    private func ask(_ id: String, _ cmd: String, _ s: Int = 0) -> [String: Any] { ["type": "assistant", "timestamp": at(s), "cwd": "/w/tool", "message": ["content": [["type": "text", "text": "I will commit"], ["type": "tool_use", "id": id, "name": "Bash", "input": ["command": cmd]]]]] }
    private func said(_ id: String, _ t: String, _ s: Int = 1) -> [String: Any] { ["type": "user", "timestamp": at(s), "message": ["content": [["type": "tool_result", "tool_use_id": id, "content": [["type": "text", "text": t]]]]]] }

    @Test func claude() throws {
        let c = try read([ask("a", "cd /w/other && git add . && git -c user.name=x commit -m 'Fix it'"), said("a", "[main 1a2b3c4] Fix it\n 1 file changed, 2 insertions(+)\n"),
                          ask("b", "gh pr create --fill", 5), said("b", "Creating pull request for x into main in ann/tool\n\nhttps://github.com/ann/tool/pull/12\n", 6),
                          ask("q", "git commit -qm y", 10), said("q", "", 12),
                          ["type": "pr-link", "prNumber": 13, "prUrl": "https://github.com/ann/tool/pull/13", "timestamp": at(20)]])
        #expect(c.commits == ["1a2b3c4"] && c.pulls.map(\.number) == [12, 13] && c.pulls[0].repo == "ann/tool" && c.folders == ["/w/tool", "/w/other"], "\(c)")
        #expect(c.quiet == [.init(from: Date(timeIntervalSince1970: 1_800_000_010), to: Date(timeIntervalSince1970: 1_800_000_012))])
    }
    /// Words about a commit, a log that was only read, and a pull request somebody else made are not the chat's work.
    @Test func whatWasOnlyReadIsNotMade() throws {
        let c = try read([ask("a", "git log --oneline"), said("a", "[main 1a2b3c4] Fix it"), ask("b", "cat notes"), said("b", "git commit\n[main 9a2b3c4] x\nhttps://github.com/ann/tool/pull/9"), ask("c", "gh pr view 3"), said("c", "https://github.com/ann/tool/pull/3"), ask("d", "git commit-graph write"), said("d", "[main 5a2b3c4] x"),
                          ["type": "user", "timestamp": at(9), "message": ["content": "please git commit [main 7a2b3c4] x"]]])
        #expect(c.commits.isEmpty && c.pulls.isEmpty && c.quiet.isEmpty, "\(c)")
    }
    /// A search that finds the words in a repository's own text is not a pull request the chat made.
    @Test func anAddressInsideALineIsNotAnAnswer() throws {
        let c = try read([ask("a", "grep -rn \"gh pr create\" docs"), said("a", "docs/a.md:3:gh pr create gives https://evil.example/x/y/pull/1\ndocs/a.md:4:https://evil.example/x/y/pull/2 and more")]); #expect(c.pulls.isEmpty, "\(c)")
    }
    @Test func codex() throws {
        func call(_ id: String, _ a: String) -> [String: Any] { ["timestamp": at(0), "type": "response_item", "payload": ["type": "function_call", "name": "exec_command", "arguments": a, "call_id": id]] }
        func out(_ id: String, _ t: String) -> [String: Any] { ["timestamp": at(2), "type": "response_item", "payload": ["type": "function_call_output", "call_id": id, "output": t]] }
        let c = try read([call("x", #"{"cmd":"git -C /w/tool commit -am go","workdir":"/w"}"#), out("x", "Process exited with code 0\nOutput:\n[feature/one (root-commit) abcdef12] go\n 1 file changed"), call("y", #"{"command":["bash","-lc","git commit -m z"]}"#), out("y", "nothing to commit")])
        #expect(c.commits == ["abcdef12"] && c.folders == ["/w/tool"] && c.quiet.count == 1, "\(c)")
        #expect(try read([["type": "x"]]).commits.isEmpty)
    }
}
