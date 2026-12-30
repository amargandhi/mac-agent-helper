import Testing
@testable import agentbar
import HelperCore

@Suite struct ChangeCommandTests {
    @Test func parsesChange() throws {
        let base = ["show", "change", "--model", "new"]
        let simple = try Command.parse(base, environment: [:])
        #expect(simple.request.verb == "show")
        #expect(simple.request.args == ["topic": "change", "model": "new"])
        #expect(simple.timeout > 12)
        let full = try Command.parse(base + ["--from-model", "old", "--since", "7d", "--against", "1d12h", "--json"], environment: [:])
        #expect(full.json)
        #expect(full.request.args == ["topic": "change", "model": "new", "from_model": "old", "since": "7d", "against": "129600s"])
    }

    @Test func requiresModelAndKeepsOptionsLocal() {
        #expect(throws: Failure.self) { try Command.parse(["show", "change"], environment: [:]) }
        for option in ["--model", "--from-model", "--against"] {
            #expect(throws: Failure.self) { try Command.parse(["show", "history", option, "7d"], environment: [:]) }
        }
        #expect(throws: Failure.self) { try Command.parse(["show", "change", "--model", "new", "--against", "bad"], environment: [:]) }
    }
}
