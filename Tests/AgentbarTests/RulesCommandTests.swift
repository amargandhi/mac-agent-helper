import Foundation
import HelperCore
import Testing
@testable import agentbar

@Suite struct RulesCommandTests {
    private func args(_ a: [String]) throws -> Arguments { try Command.parse(a, environment: [:]).request.args }
    @Test func whatCanBeAsked() throws {
        #expect(try args(["rules"]).isEmpty && args(["rules", "--file", "AGENTS.md", "--limit", "5"]) == ["file": "AGENTS.md", "limit": 5] && args(["rules", "0A1b2c3d"]) == ["mark": "0a1b2c3d"])
        for bad in [["rules", "AGENTS.md"], ["rules", "abc"], ["rules", "--limit", "0"], ["rules", "--limit", "501"], ["outages", "--days", "0"], ["outages", "--provider", "antigravity"], ["outages", "now"]] { #expect(throws: Failure.self, "\(bad)") { try args(bad) } }
        #expect(try args(["outages"]).isEmpty && args(["outages", "--days", "7", "--provider", "codex"]) == ["days": 7, "provider": "codex"]); #expect(try Command.parse(["rules"], environment: [:]).read)
        for v in ["rules", "outages"] { #expect(verbPage(v)?.contains("MacAgentHelper \(v)") == true && firstPage.contains("  \(v) ")) }
    }
}
