import Foundation
import HelperCore

let speedHelp = """
MacAgentHelper speed [--on MAC] [--kind internet|mac|drive] [--limit N]    how this Mac is connected and its last tests
MacAgentHelper speed test internet            about 12 seconds
MacAgentHelper speed test mac NAME            both ways over SSH, and the round trip, about 10 seconds
  Add --over thunderbolt|ethernet|wifi to test one that is not in use. Without it the test takes the one in use
MacAgentHelper speed routes [NAME] [--on MAC]    which connections lead to the other Macs, the one in use, and the last speed of each
MacAgentHelper speed test drive [NAME]        writes, reads back and removes one test file, about 10 seconds. No name: the startup disk
MacAgentHelper speed stop [--on MAC]          stops the test that is running there. Control-C stops the one it started
MacAgentHelper speed plan internet|mac|drive [NAME]    how much data the test would use. Nothing runs
  Add --on MAC to run it from another Mac. One test at a time on each Mac. Agents may run these.
  On a phone hotspot a test is refused. Add --hotspot only when the owner agrees to use mobile data.
  With --json, speeds are in bytes a second. "limit" says what held it back: ssh, shared (other work on the same SSH connection), link, far-link, or missing when not known.
MacAgentHelper show network [--at 03:00 | --since 24h] [--on MAC]    Wi-Fi, Ethernet, Thunderbolt or a hotspot, now or then
"""

extension Options {
    mutating func speedCommand() throws -> (verb: String, args: Arguments) {
        var a: Arguments = [:]; let kinds = ["internet", "mac", "drive"]
        guard let word = pop() else {
            if let k = take("kind") { guard kinds.contains(k) else { throw usage("Unknown kind.", "Choose internet, mac or drive.") }; a["kind"] = .string(k) }
            if let n = take("limit") { a["limit"] = .number(Double(try positive(n, max: 100))) }
            return ("speed", a)
        }
        if word == "stop" { return ("speed-test", ["stop": true]) }
        if word == "routes" { a["routes"] = true; if let m = pop() { a["to"] = .string(m) }; return ("speed", a) }
        guard ["test", "plan"].contains(word) else { throw usage("Unknown action.", "MacAgentHelper speed --help") }
        let kind = try choice("kind", kinds); a["kind"] = .string(kind)
        if kind == "mac" { a["to"] = .string(try required("Mac name", positional: true)) } else if kind == "drive", let d = pop() { a["to"] = .string(d) }
        if try flag("hotspot") { a["hotspot"] = true }; if kind == "mac", has("over") { a["route"] = .string(try choice("over", MacRoute.Kind.allCases.filter(\.isLocal).map(\.rawValue), positional: false)) }
        if word == "plan" { a["plan"] = true; return ("speed", a) }
        a["timeout_s"] = 60; return ("speed-test", a)
    }
}

extension Command {
    /// What a test will use, asked just before it starts. nil: not a test, or not known, and then the test itself says what is wrong.
    func plan(send: (Request, TimeInterval) throws -> Answer = { try Transport().send($0, timeout: $1) }) -> String? {
        guard request.verb == "speed-test", request.args["stop"] == nil else { return nil }
        var a = request.args; a["timeout_s"] = nil; a["plan"] = true; let q = Request(verb: "speed", args: a, caller: request.caller)
        guard let r = try? send(q, request.args["on"] == nil ? 10 : 30), r.req == q.id, r.error == nil, r.data?["refused"]?.string == nil, let t = r.data?["text"]?.string else { return nil }; return Text.safe(t, max: 300)
    }
    /// The request that stops this test, and no other one.
    var stopsTest: Request? {
        guard request.verb == "speed-test", request.args["stop"] == nil else { return nil }
        var a: Arguments = ["stop": true, "test": .string(request.id)]; a["on"] = request.args["on"]; return Request(verb: "speed-test", args: a, caller: request.caller)
    }
    /// Control-C, a closed Terminal window and an agent that gives up on the command end the test with it, so that it does not go on using the connection for nobody. Keep what this returns while the test runs.
    func stopWithMe() -> [DispatchSourceSignal] {
        guard let q = stopsTest else { return [] }
        return [SIGINT, SIGTERM, SIGHUP].compactMap { n in
            // Whoever started this so that it goes on without them, as nohup does, has the signal ignored already.
            if let was = signal(n, SIG_IGN), unsafeBitCast(was, to: Int.self) == 1 { return nil }
            let s = DispatchSource.makeSignalSource(signal: n, queue: .global()); s.setEventHandler { _ = try? Transport().send(q, timeout: 5); exit(128 + n) }; s.resume(); return s
        }
    }
}
