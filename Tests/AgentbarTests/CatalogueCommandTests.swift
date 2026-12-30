import Foundation
import Testing
@testable import agentbar
import HelperCore

struct CatalogueCommandTests {
    @Test func theFormsAnAgentUses() throws {
        #expect(try Command.parse(["catalogue", "show", "--section", "models"]).request.args == ["action": "show", "section": "models"])
        #expect(try Command.parse(["catalogue", "undo", "c_1"]).request.args == ["action": "undo", "id": "c_1"])
        let set = try Command.parse(["catalogue", "set", "--source", "https://claude.com/pricing"]) { Data(#"{"limit":"week","title":"Week"}"#.utf8) }.request
        #expect(set.verb == "catalogue" && set.args == ["action": "set", "source": "https://claude.com/pricing", "entries": .object(["limit": "week", "title": "Week"])])
        #expect(throws: Failure.self) { try Command.parse(["catalogue", "set"]) { Data("not json".utf8) } }
        #expect(throws: Failure.self) { try Command.parse(["catalogue", "set"]) { Data(repeating: 32, count: 300_000) } }
        #expect(throws: Failure.self) { try Command.parse(["catalogue", "check", "extra"]) }
    }
    @Test func panelColoursPassThroughWithoutASource() throws {
        let set = try Command.parse(["catalogue", "set"]) { Data(##"{"panel":{"colours":{"claude":"#1122AA","account:codex/0123456789":null}}}"##.utf8) }.request
        #expect(set.args["entries"]?["panel"]?["colours"] == .object(["claude": "#1122AA", "account:codex/0123456789": .null]))
    }
    @Test func theAutomaticCheckIsForTheHelperToAllow() throws {
        #expect(try Command.parse(["catalogue", "auto", "off"], environment: [:]).request.args == ["action": "auto", "value": "off"])
        #expect(throws: Failure.self) { try Command.parse(["catalogue", "auto", "off", "--owner"], environment: ["CLAUDECODE": "1"]) }
        #expect(throws: Failure.self) { try Command.parse(["catalogue", "auto", "later", "--owner"], environment: [:]) }
        let r = try Command.parse(["catalogue", "auto", "off", "--owner"], environment: [:]).request; #expect(r.verb == "catalogue" && r.args == ["action": "auto", "value": "off", "owner": true])
    }
    @Test func acceptingIsForTheOwner() throws {
        #expect(throws: Failure.self) { try Command.parse(["catalogue", "accept", "p_1"], environment: [:]) }
        #expect(throws: Failure.self) { try Command.parse(["catalogue", "accept", "p_1", "--owner-said", "yes"], environment: [:]) }
        #expect(throws: Failure.self) { try Command.parse(["catalogue", "accept", "p_1", "--owner"], environment: ["CLAUDECODE": "1"]) }
        #expect(try Command.parse(["catalogue", "accept", "p_1", "--owner"], environment: [:]).request.verb == "catalogue-accept")
    }
}
