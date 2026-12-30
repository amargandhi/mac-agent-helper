import Foundation
import Testing
import HelperCore
@testable import agentbar

@Suite struct HereCommandTests {
    private func parse(_ w: String...) throws -> Request { try Command.parse(w, environment: [:]).request }
    @Test func saysUntilWhen() throws {
        let r = try parse("here", "until", "16:00"); #expect(r.verb == "here" && r.args["action"] == "say"); #expect(try #require(ISO8601DateFormatter().date(from: r.args["until"]?.string ?? "")) > Date())
        let far = try parse("here", "until", "16:00", "--on", "air"); #expect(far.args["until_local"] == "16:00" && far.args["until"] == nil && far.args["on"] == "air")
        #expect(try parse("here", "for", "3h").args["for_s"] == 10800); #expect(try parse("here", "end").args == ["action": "end"])
        let q = try parse("here"); #expect(q.verb == "show" && q.args["topic"] == "macs"); #expect(try parse("fit", "--lasts", "3h").args["lasts_s"] == 10800)
        for bad in [["here", "until"], ["here", "until", "26:00"], ["here", "soon"], ["here", "for"]] { #expect(throws: Failure.self) { try Command.parse(bad, environment: [:]) } }
    }
}
