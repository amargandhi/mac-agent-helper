import Foundation
import Testing
@testable import agentbar
import HelperCore

@Suite struct SpeedCommandTests {
    private func ask(_ words: String...) throws -> Request { try Command.parse(words, environment: [:], now: Date(timeIntervalSince1970: 1_800_000_000)).request }

    @Test func words() throws {
        #expect(try ask("speed").verb == "speed" && ask("speed", "--kind", "drive", "--limit", "5").args == ["kind": "drive", "limit": 5])
        let t = try ask("speed", "test", "mac", "Mini", "--on", "air"); #expect(t.verb == "speed-test" && t.args == ["kind": "mac", "to": "Mini", "on": "air", "timeout_s": 60]); #expect(try Command.parse(["speed", "test", "internet"], environment: [:]).timeout > 40)
        #expect(try ask("speed", "test", "internet", "--hotspot").args["hotspot"] == true); #expect(try ask("speed", "test", "drive").args["to"] == nil); #expect(try ask("speed", "plan", "drive", "Shuttle").args == ["kind": "drive", "to": "Shuttle", "plan": true])
        for bad in [["speed", "test"], ["speed", "test", "moon"], ["speed", "test", "mac"], ["speed", "go"], ["speed", "test", "internet", "Shuttle"], ["speed", "--kind", "moon"]] { #expect(throws: Failure.self, "\(bad)") { try Command.parse(bad, environment: [:]) } }
        #expect(try ask("show", "network", "--since", "24h").args["since"] != nil && ask("show", "network", "--at", "03:00").args["at"] != nil)
    }
    @Test func routesForAllMacsOrOne() throws {
        let all = try ask("speed", "routes"), one = try ask("speed", "routes", "Mini")
        #expect(all.verb == "speed" && all.args == ["routes": true])
        #expect(one.verb == "speed" && one.args == ["routes": true, "to": "Mini"])
    }
    @Test func thePlanAndTheTestAskForTheSameWay() throws {
        let c = try Command.parse(["speed", "test", "mac", "Mini", "--over", "ethernet"], environment: [:])
        #expect(c.request.verb == "speed-test" && c.request.args == ["kind": "mac", "to": "Mini", "route": "ethernet", "timeout_s": 60])
        var plan: Request?; _ = c.plan { q, _ in plan = q; return Answer(req: q.id) }
        #expect(plan?.verb == "speed" && plan?.args == ["kind": "mac", "to": "Mini", "route": "ethernet", "plan": true])
        for bad in [["speed", "test", "mac", "Mini", "--over", "moon"], ["speed", "test", "internet", "--over", "ethernet"]] {
            let e = #expect(throws: Failure.self) { try Command.parse(bad, environment: [:]) }; #expect(e?.code == .usage)
        }
    }
    /// What it will use is said first. With no answer to that, the test itself says what is wrong.
    @Test func theAmountIsSaidBeforeATestStarts() throws {
        let c = try Command.parse(["speed", "test", "drive", "Shuttle"], environment: [:])
        var asked: Request?; let said = c.plan { q, _ in asked = q; return Answer(req: q.id, data: .object(["text": "Writes up to 1 GB."])) }
        #expect(said == "Writes up to 1 GB."); #expect(asked?.verb == "speed" && asked?.args == ["kind": "drive", "to": "Shuttle", "plan": true])
        #expect(c.plan { q, _ in Answer(req: q.id, data: .object(["text": "x", "refused": "On a hotspot."])) } == nil); #expect(c.plan { _, _ in throw Failure(.appDown, "no") } == nil); #expect(try Command.parse(["speed"], environment: [:]).plan { _, _ in Issue.record("nothing to say"); return Answer(req: "") } == nil)
    }
    @Test func aTestCanBeStopped() throws {
        let s = try Command.parse(["speed", "stop", "--on", "air"], environment: [:]); #expect(s.request.verb == "speed-test" && s.request.args == ["stop": true, "on": "air"]); #expect(s.plan { _, _ in Issue.record("nothing to say"); return Answer(req: "") } == nil && s.stopsTest == nil)
        let t = try Command.parse(["speed", "test", "drive", "Shuttle", "--on", "air"], environment: [:]); #expect(t.stopsTest?.args == ["stop": true, "on": "air", "test": .string(t.request.id)], "only the one that it started"); #expect(t.stopsTest?.id != t.request.id)
        #expect(try Command.parse(["show", "network"], environment: [:]).stopsTest == nil); #expect(throws: Failure.self) { try Command.parse(["speed", "stop", "internet"], environment: [:]) }
    }
    @Test func withTheHelperDownNothingIsClaimed() throws {
        for w in [["speed"], ["speed", "test", "internet"]] { let a = try Command.parse(w, environment: [:]).run(facts: URL(filePath: "/nowhere")) { _, _ in throw Failure(.appDown, "It is not running.") }; #expect(a.error?.code == .appDown && a.error?.message.contains("No speed was measured") == true) }
    }
}
