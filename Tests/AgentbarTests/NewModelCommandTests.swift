import Foundation
import Testing
@testable import agentbar
import HelperCore

struct NewModelCommandTests {
    private func request(_ a: String...) throws -> Request { try Command.parse(a, environment: [:]).request }
    @Test func scanTakesAFolderFromWhereTheCallerStands() throws {
        let plain = try request("setup", "scan"); #expect(plain.verb == "setup-scan" && plain.args == ["timeout_s": 60])
        #expect(try request("setup", "scan", "/tmp/a/../b", "--all").args == ["folder": "/tmp/b", "all": true, "timeout_s": 60])
        #expect(try request("setup", "scan", "--json").args["full"] == true)
        #expect(try request("setup", "scan", "x").args["folder"]?.string == FileManager.default.currentDirectoryPath + "/x")
        #expect(try Command.parse(["setup", "scan"], environment: [:]).timeout >= 60)
        #expect(throws: Failure.self) { try request("setup", "fix") }; #expect(throws: Failure.self) { try request("setup", "scan", "--force") }
    }
    @Test func changesAndSwitch() throws {
        #expect(try request("changes", "--days", "7").args == ["days": 7]); #expect(try request("changes").args.isEmpty)
        for d in ["0", "x", "400"] { #expect(throws: Failure.self) { try request("changes", "--days", d) } }
        #expect(try request("changes", "--local").args == ["local": true])
        // Anything narrower than a plain folder goes as one value, which an older helper refuses instead of reading more than was asked.
        #expect(try request("switch", "/tmp/b", "--product", "codex", "--to-model", "gpt-6.3-astra", "--include-shared").args["folder"] == .object(["path": "/tmp/b", "product": "codex", "to_model": "gpt-6.3-astra", "include_shared": true]))
        #expect(try request("setup", "scan", "/tmp/A  B").args["folder"] == "/tmp/A  B"); #expect(throws: Failure.self) { try request("switch", "--product", "other") }; #expect(throws: Failure.self) { try request("setup", "scan", "--include-shared") }; #expect(throws: Failure.self) { try request("setup", "scan", " ") }
        let s = try Command.parse(["switch"], environment: [:]); #expect(s.request.verb == "switch" && s.read)
    }
}
