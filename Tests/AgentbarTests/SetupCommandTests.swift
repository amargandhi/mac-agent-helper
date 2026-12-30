import Foundation
import Testing
@testable import agentbar
import HelperCore

@Suite struct SetupCommandTests {
    private func parse(_ a: [String], _ input: String = "") throws -> Request { try Command.parse(a, environment: ["CLAUDECODE": "1"]) { Data(input.utf8) }.request }
    @Test func reading() throws {
        #expect(try parse(["setup"]).verb == "setup"); #expect(try parse(["setup", "drives"]).args == ["field": "drives"]); #expect(try parse(["setup", "drives.names.d1"]).args == ["field": "drives.names"])
        #expect(try parse(["setup", "status", "--json"]).args == ["status": true]); #expect(try parse(["access"]).args == ["field": "access.level"])
        #expect(try parse(["activity"]).args == ["action": "history"]); #expect(try parse(["setup", "scan"]).verb == "setup-scan")
        #expect(throws: Failure.self) { try parse(["setup", "drive"]) }
    }
    @Test func changing() throws {
        let r = try parse(["setup", "set", "notify.on=off", "vpn.server=a=b", "--owner-said", "Do it", "--dry-run", "--on", "mini"])
        #expect(r.verb == "setup-set" && r.args["values"] == .object(["notify.on": "off", "vpn.server": "a=b"]) && r.args["owner_said"] == "Do it" && r.args["dry_run"] == true && r.args["on"] == "mini")
        #expect(try parse(["setup", "apply", "-"], #"{"history.every_h": 12}"#).args["values"] == .object(["history.every_h": 12]))
        #expect(try parse(["access", "read"]).args["values"] == .object(["access.level": "read"])); #expect(try parse(["undo", "s_1"]).args["id"] == "s_1")
        for bad in [["setup", "set"], ["setup", "set", "notify.on"], ["setup", "set", "a.b=1", "a.b=2"], ["setup", "set", "=1"], ["setup", "apply", "/nowhere/at/all.json"]] { #expect(throws: Failure.self) { try parse(bad) } }
        #expect(throws: Failure.self) { try parse(["setup", "apply", "-"], "[1]") }
        #expect(throws: Failure.self) { try parse(["setup", "set", "notify.on=off", "--owner"]) }
    }
    @Test func askingAndUndoingOnAnotherMac() throws {
        let a = try parse(["setup", "set", "notify.on=off", "--ask", "--each"]); #expect(a.args["action"] == "ask" && a.args["each"] == true && a.args["ask"] == nil)
        #expect(try parse(["setup", "approve", "a_1"]).args["id"] == "a_1"); #expect(throws: Failure.self) { try parse(["setup", "approve"]) }
        #expect(try parse(["setup", "withdraw"]).args["action"] == "decline")
        for form in [["setup", "--on", "mini", "retry"], ["setup", "retry", "--on", "mini"]] { let c = try parse(form); #expect(c.verb == "setup-set" && c.args["on"] == "mini" && c.args["action"] == "retry", "\(form)") }
        #expect(throws: Failure.self) { try parse(["awake", "undo", ""]) }; #expect(throws: Failure.self) { try parse(["setup", "undo", ""]) }
    }
}
