import Foundation
import HelperCore
import Testing
@testable import agentbar

struct MailboxCommandTests {
    private func parse(_ a: String...) throws -> Request { try Command.parse(a, environment: [:]).request }
    @Test func readsAndChanges() throws {
        for r in [try parse("mailbox"), try parse("mailbox", "show")] { #expect(r.verb == "mailbox" && r.args == ["action": "show"]) }
        #expect(try parse("mailbox", "on", "--all", "--owner-said", "turn it on").args == ["action": "on", "every_mac": true, "owner_said": "turn it on"])
        #expect(try parse("mailbox", "off", "--all").args == ["action": "off", "on": "all"]); #expect(try parse("mailbox", "new-key").args["action"] == "new-key")
        for bad in [["mailbox", "maybe"], ["mailbox", "show", "--all"], ["mailbox", "off", "--owner-said", "x"], ["mailbox", "on", "extra"]] { #expect(throws: Failure.self, "\(bad)") { try Command.parse(bad, environment: [:]) } }
    }
    /// Another Mac's helper sends its words through `raw`, and nobody types one.
    @Test func aWordPassesOnlyAsRaw() throws {
        let d = try Wire.encoder().encode(Request(verb: "mailbox-word", args: ["uuid": "x"], caller: Caller(agent: "agent-helper", pid: 1)))
        #expect(try Command.parse(["--json", "--peer", "mini", "raw"], environment: [:], input: { d }).request.caller.viaPeer == "mini"); #expect(throws: Failure.self) { try parse("mailbox-word") }
    }
    @Test func aChatPermissionReadIsNotAPublicCommand() throws {
        let d = try Wire.encoder().encode(Request(verb: "sync-permission", caller: Caller(agent: "agent-helper", pid: 1)))
        let r = try Command.parse(["--json", "--peer", "mini", "raw"], environment: [:], input: { d }).request
        #expect(r.verb == "sync-permission" && r.caller.viaPeer == "mini")
        #expect(throws: Failure.self) { try parse("sync-permission") }
    }
}
