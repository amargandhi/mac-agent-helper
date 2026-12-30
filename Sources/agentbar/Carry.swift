import Foundation
import HelperCore

let carryHelp = """
MacAgentHelper carry [--on MAC]                    show whether saved chats are carried home through another Mac, and what is left to send
MacAgentHelper carry --through MAC [--limit MB/s|none] [--space GB]    switch carrying on, or change the Mac. MAC puts them where it saves chats
MacAgentHelper carry --off                         switch carrying off. Nothing more is sent, and what is already placed stays
MacAgentHelper carry now [--hotspot]               send what is left now, even on battery
MacAgentHelper carry stop                          stop sending after the current part
MacAgentHelper carry take MAC [--off]              on the carrying Mac, allow or stop carrying for MAC
  For a Mac that is away from its drive. Saved chats travel over the SSH link between your Macs, never through an outside service, and are checked on arrival.
  Carrying stays off until switched on, and nothing is sent unless saving chats is on. On its own, it waits on a phone hotspot, in Low Data Mode and on battery.
  A copy stays on this Mac until the other Mac has it in place. Use --hotspot only when the owner agrees to use mobile data.
"""

extension Options {
    mutating func carryCommand() throws -> (verb: String, args: Arguments) {
        var a: Arguments = [:]
        switch pop() {
        case nil:
            if try flag("off") { a["on_carry"] = false } else if let m = take("through") { a["through"] = .string(m); a["on_carry"] = true }
            if let l = take("limit") { if l == "none" { a["limit_mbps"] = .null } else { guard let n = Double(l), CarryPlan.speeds.contains(n) else { throw usage("--limit is MB/s from 0.1 to 1000, or none.", "MacAgentHelper carry --help") }; a["limit_mbps"] = .number(n) } }
            if let g = take("space") { guard let n = Double(g), CarryPlan.spools.contains(n) else { throw usage("--space is GB from 0.1 to 100.", "MacAgentHelper carry --help") }; a["spool_gb"] = .number(n) }
            guard !a.isEmpty else { return ("carry", a) }; a["action"] = "set"; a["timeout_s"] = 60
        case "now": a["action"] = "send"; if try flag("hotspot") { a["hotspot"] = true }; a["timeout_s"] = 60
        case "stop": a["action"] = "stop"
        case "take": a["action"] = "take"; a["mac"] = .string(try required("Mac name", positional: true)); a["value"] = .bool(try !flag("off"))
        default: throw usage("Unknown action.", "MacAgentHelper carry --help")
        }
        return ("carry-set", a)
    }
}
