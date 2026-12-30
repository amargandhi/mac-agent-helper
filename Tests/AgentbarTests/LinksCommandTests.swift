import Foundation
import Testing
@testable import agentbar
import HelperCore

@Suite struct LinksCommandTests {
    @Test func eachFormSendsWhatTheHelperExpects() throws {
        let read = try LinksCommand.command(["links", "--json"], environment: [:]).request
        #expect(read.verb == "links" && read.args.isEmpty)
        let remove = try LinksCommand.command(["link-remove", "air", "--owner-said", "Remove the old Air"], environment: [:]).request
        #expect(remove.verb == "link-remove" && remove.args == ["mac": "air", "owner_said": "Remove the old Air"])
        let owner = try LinksCommand.command(["link-readd", "U-AIR", "--owner"], environment: [:]).request
        #expect(owner.caller.agent == "owner" && owner.args == ["mac": "U-AIR", "owner": true])
        #expect(throws: Failure.self) { try LinksCommand.command(["link-readd", "air", "--owner"], environment: ["CLAUDECODE": "1"]) }
        #expect(throws: Failure.self) { try LinksCommand.command(["link-remove"], environment: [:]) }
        #expect(throws: Failure.self) { try LinksCommand.command(["links", "--frobnicate", "x"], environment: [:]) }
        #expect(try LinksCommand.answer(["now"]) == nil)
    }
}
