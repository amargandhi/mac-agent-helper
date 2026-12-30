import Foundation
import HelperCore
import Testing
@testable import agentbar

@Suite struct CarryCommandTests {
    func ask(_ words: String...) throws -> Request { try Command.parse(["carry"] + words, environment: [:]).request }
    @Test func eachWordIsOneQuestion() throws {
        #expect(try ask().verb == "carry" && ask().args.isEmpty); #expect(try ask("--on", "air").args == ["on": "air"])
        #expect(try ask("--through", "mini", "--limit", "2.5", "--space", "4").args == ["action": "set", "through": "mini", "on_carry": true, "limit_mbps": 2.5, "spool_gb": 4, "timeout_s": 60]); #expect(try ask("--limit", "none").args == ["action": "set", "limit_mbps": .null, "timeout_s": 60])
        #expect(try ask("--off").verb == "carry-set" && ask("--off").args["on_carry"] == false); #expect(try ask("now", "--hotspot").args == ["action": "send", "hotspot": true, "timeout_s": 60]); #expect(try ask("stop").args == ["action": "stop"])
        #expect(try ask("take", "pro").args == ["action": "take", "mac": "pro", "value": true]); #expect(try ask("take", "pro", "--off", "--on", "mini").args == ["action": "take", "mac": "pro", "value": false, "on": "mini"])
    }
    @Test func whatMakesNoSenseIsRefused() { for w in [["else"], ["--limit", "fast"], ["--limit", "0"], ["--space", "9000"], ["take"], ["now", "--limit", "2"], ["--through", "mini", "extra"]] { #expect(throws: Failure.self) { try Command.parse(["carry"] + w, environment: [:]) } } }
    @Test func aPieceFromAnotherMacPassesOnlyAsItIs() throws {
        let r = Request(verb: "carry-in", args: ["step": "hello", "d": "{}"], caller: Caller(agent: "agent-helper", pid: 1)), c = try Command.parse(["--json", "--peer", "pro", "raw"], environment: [:], input: { try Wire.encoder().encode(r) }); #expect(c.request.verb == "carry-in" && c.request.caller.viaPeer == "pro" && c.request.args == r.args)
        #expect(throws: Failure.self) { try Command.parse(["carry-in"]) }
    }
}
