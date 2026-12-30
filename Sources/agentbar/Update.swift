import Foundation
import HelperCore

let updateHelp = """
MacAgentHelper update --check [--on MAC|--all] [--json]
  Looks for a new version now and changes nothing. For each Mac: the version that runs, whether it is behind, whether now is a safe time
  and what it waits for. Then what changed for agents, in a few lines. Every level of access may do this.
MacAgentHelper update [--on MAC|--all] [--up-to 90s] [--json]
  Installs the newest version on this Mac, on another one, or on all of them. It is downloaded once and sent on over SSH.
  An agent's request waits for the owner: they click Update in Mac Agent Helper. Only if the owner chose in Settings, General that agents may install does it start at once.
  Each Mac ends as updated, current, away, waiting, put_back or refused, or unfinished when that is not known. "reason" says why in one word.
  It waits while chats are being saved, copied or moved there, and while an agent's hold runs. Your own hold counts too: release it first.
  put_back: the new helper did not answer, so the earlier version runs again. Do not try the same version again: tell the owner.
MacAgentHelper update status [--json]    how the last request went. It goes on by itself, also when this command has ended or the helper is being replaced
MacAgentHelper update stop    takes back what has not begun
Exit 0 when a Mac was updated or is current, or while it waits. Exit 5 when nothing worked. A lower version is never installed.
"""

/// `MacAgentHelper update`. The helper does all of it. This only asks, and looks again until it is over: the helper itself is replaced in between.
struct UpdateCommand {
    enum Action: Equatable { case check, install, status, stop }
    struct Asked: Equatable { var action = Action.install, on: String?, owner = false, seconds = 90.0 }
    typealias Ask = (Arguments, TimeInterval) -> Answer

    static func parse(_ o: Options) throws -> Asked {
        var o = o; _ = o.pop(); _ = try o.flag("json"); _ = o.take("id"); _ = try o.flag("require-live"); var a = Asked()
        a.owner = try o.flag("owner"); let check = try o.flag("check"), all = try o.flag("all"); a.on = o.take("on")
        if all { guard a.on == nil else { throw usage("Use --on or --all, not both. Nothing was done.") }; a.on = "all" }
        if let w = o.pop() { guard !check, a.on == nil, let x: Action = ["status": .status, "stop": .stop, "check": .check][w] else { throw usage("Use update --check, update, update status or update stop. Nothing was done.", "MacAgentHelper update --help") }; a.action = x } else if check { a.action = .check }
        if let t = o.take("up-to") { guard a.action == .install else { throw usage("--up-to goes with update. Nothing was done.") }; a.seconds = Double(try seconds(t)) }
        guard (0...3600).contains(a.seconds) else { throw usage("--up-to is 1 hour at most. Nothing was done.") }
        try o.finish(); return a
    }
    static func answer(_ o: Options, ask: Ask? = nil, pause: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }, clock: () -> Double = { ProcessInfo.processInfo.systemUptime }) throws -> Answer {
        let a = try parse(o), ask = try ask ?? asker(owner: a.owner), until = clock() + a.seconds
        switch a.action {
        case .check: var args: Arguments = ["action": "check"]; args["on"] = a.on.map(JSONValue.string); return ask(args, 45)
        case .status: return ask(["action": "status"], 10)
        case .stop: return ask(["action": "stop"], 10)
        case .install: break
        }
        var args: Arguments = ["action": "install"]; args["on"] = a.on.map(JSONValue.string)
        var last = ask(args, 45)
        // Nothing more happens before the owner has clicked, so nobody is kept waiting for that.
        while last.error == nil, last.data?["over"]?.bool == false, last.data?["waits_for_owner"]?.bool != true, clock() < until {
            pause(2); let next = ask(["action": "status"], 10)
            // It is being replaced. A reply that was lost on the way comes as "safe to ask again", without any data.
            if let e = next.error, [.appDown, .sandboxed, .unconfirmed].contains(e.code) || e.retry == "safe" && next.data == nil { continue }
            last = next
        }
        return last
    }
    private static func asker(owner: Bool) throws -> Ask {
        var caller = callerFrom(ProcessInfo.processInfo.environment)
        if owner {
            guard caller.agent == "unknown" else { throw Failure(.ownerOnly, "The owner flag is for the owner's terminal. Nothing was done.", fix: "Leave --owner out. The owner clicks Update in Mac Agent Helper.") }
            caller.agent = "owner"
        }
        return { args, s in var a = args; a["timeout_s"] = .number(s); if owner { a["owner"] = true }; return Command(request: Request(verb: "update", args: a, caller: caller), json: false, requireLive: false).run() }
    }
}
