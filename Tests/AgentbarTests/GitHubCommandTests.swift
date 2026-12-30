import Foundation
import HelperCore
import Testing
@testable import agentbar

@Suite struct GitHubCommandTests {
    func ask(_ words: String...) throws -> Request { try Command.parse(words, environment: [:]).request }
    @Test func words() throws {
        let a = try ask("github"); #expect(a.verb == "github" && a.args["repo"] == nil); #expect(try ask("github", "a/b", "--now", "--on", "mini").args["now"] == true && ask("github", "a/b", "--on", "mini").args["on"] == "mini")
        #expect(try ask("github", "https://ann:word@github.com/a/b.git").args["repo"] == "github.com/a/b", "a login in an address goes no further than this")
        #expect(try ask("fit", "--repo", "a/b").args["repo"] == "a/b"); for w in [["github", "ab"], ["github", "a/b", "c"], ["github", "a/b;x"], ["fit", "--repo", "x"]] { #expect(throws: Failure.self, "\(w)") { try Command.parse(w, environment: [:]) } }
        #expect(CanCommand.place("github").topics == ["github"]); #expect(githubHelp.contains("OWNER/REPO"))
    }
    @Test func work() throws { let q = try ask("github", "work", "--days", "3"); #expect(q.args["what"] == "work" && q.args["days"] == 3); #expect(throws: Failure.self) { try Command.parse(["github", "work", "--days", "90"], environment: [:]) } }
    @Test func raw() throws {
        let r = Request(verb: "github", args: ["local": true], caller: Caller(agent: "agent-helper", pid: 1)); #expect(try Command.parse(["--json", "--peer", "pro", "raw"], environment: [:], input: { try Wire.encoder().encode(r) }).request.verb == "github")
    }
}
