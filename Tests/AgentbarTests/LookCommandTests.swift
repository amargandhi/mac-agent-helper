import Foundation
import Testing
@testable import HelperCore
@testable import agentbar

struct LookCommandTests {
    private func request(_ a: String...) throws -> Request { try Command.parse(["review"] + a, environment: [:]).request }
    private func args(_ a: String...) throws -> Arguments { var r = try Command.parse(["review"] + a, environment: [:]).request.args; r["zone"] = nil; return r }
    private let found = LookAnswer(.done, from: Date(timeIntervalSince1970: 1_767_225_600), to: Date(timeIntervalSince1970: 1_767_225_600 + 6 * 86400), zone: "UTC", project: "alpha")

    @Test func eachQuestionIsOneRequest() throws {
        for q in ["done", "tokens", "circles", "again"] { #expect(try request(q).verb == "look" && args(q) == ["question": .string(q), "range": "7d"]) }
        #expect(try args("tokens", "--range", "30d", "--project", "alpha") == ["question": "tokens", "range": "30d", "project": "alpha"]); #expect(try request("done").args["zone"] == .string(TimeZone.current.identifier))
        #expect(try args("model") == ["question": "model"] && args("model", "--old", "a-1", "--new", "a-2", "--project", "alpha") == ["question": "model", "old": "a-1", "new": "a-2", "project": "alpha"])
        for s in [["done", "--range", "decade"], ["model", "--range", "7d"], ["again", "--on", "mini"], ["done", "--old", "a"], ["model", "--old", " "], ["done", "more"]] { #expect(throws: Failure.self, "\(s)") { try Command.parse(["review"] + s, environment: [:]) } }
        let c = try Command.parse(["review", "circles"]); #expect(c.timeout == 45 && c.read); #expect(try request().verb == "review" && request("list").verb == "reviews")
    }
    @Test func askGivesTheRequestForAnAgent() throws {
        let a = try #require(try LookCommand.answer(["review", "done", "--ask"], send: { c in #expect(c.request.verb == "look"); return Answer(req: c.request.id, text: "facts", raw: Wire.bytes(found)) }))
        #expect(a.error == nil && a.text == LookPack.text(found, now: Date()) && a.data?["request"]?.string == a.text)
        #expect(try LookCommand.answer(["review", "done"], send: { Answer(req: $0.request.id, text: "facts") })?.text == "facts")
        for s in [["review"], ["review", "list"], ["show"], []] { #expect(try LookCommand.answer(s, send: { _ in Issue.record("asked"); return .init(req: "") }) == nil) }
    }
    @Test func anOlderHelperAndNoHelperAreSaid() throws {
        let old = try LookCommand.answer(["review", "again"], send: { .failed($0.request.id, Failure(.usage, "There is no command called \"look\". Nothing was done.")) })
        #expect(old?.error?.message == LookCommand.old && old?.error?.fix?.contains("MacAgentHelper review has the facts") == true)
        let r = Recorded(snapshot: FleetSnapshot(me: "pro", macs: [], accounts: [], needs: [], events: []), now: Date()), gone = r.answer(try request("done")); #expect(gone.outcome == .partial && gone.text.hasPrefix("Unknown.") && gone.data == nil)
        #expect(try LookCommand.answer(["review", "done", "--ask"], send: { _ in gone })?.error?.code == .appDown)
    }
    @Test func theHelpNamesThem() { for w in ["review done", "review model", "--ask", "review save"] { #expect(reviewHelp.contains(w)) }; #expect(firstPage.contains("review done")) }
}
