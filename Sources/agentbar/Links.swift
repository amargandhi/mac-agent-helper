import Foundation
import HelperCore

/// `agentbar links`: linking Macs through iCloud, as the helper reads it. `link-remove MAC` and `link-readd MAC` are the owner's, or Manage with the owner's words.
/// The helper writes the lines; they stay English here. docs/CONTRACT.md, "Linking Macs".
enum LinksCommand {
    /// For `agentbar links --help`, once it is listed in OwnCommands.help.
    static let help = """
    agentbar links [--on MAC] [--json]    your Macs that found each other through iCloud, and the state of each
    agentbar link-remove MAC --owner-said "…"    stop letting that Mac in. Your other Macs follow within a minute
    agentbar link-readd MAC --owner-said "…"    let a removed Mac in again, or accept its changed key
    In the owner's terminal use --owner in place of --owner-said.
    """
    /// Nil when it is not one of these.
    static func answer(_ argv: [String], send: (Command) -> Answer = { $0.run() }) throws -> Answer? {
        guard let o = try? Options(argv), let verb = o.peek, ["links", "link-remove", "link-readd"].contains(verb) else { return nil }
        return send(try command(argv))
    }
    static func command(_ argv: [String], environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Command {
        var o = try Options(argv); let verb = o.pop()!, json = try o.flag("json"), id = o.take("id"), owner = try o.flag("owner"); var a = Arguments()
        if let id, !safeID(id) { throw badRequestID() }
        var caller = callerFrom(environment)
        if owner {
            guard caller.agent == "unknown" else { throw Failure(.ownerOnly, "This terminal reports an agent session.", fix: "Use Mac Agent Helper, or a separate window of Terminal, iTerm or Ghostty.") }
            caller.agent = "owner"; a["owner"] = true
        }
        if let on = o.take("on") { guard safeID(on) else { throw usage("Invalid Mac id.") }; a["on"] = .string(on) }
        if verb != "links" {
            a["mac"] = .string(try o.required("mac", positional: true))
            if let words = o.take("owner-said") { try refuseSecrets(words); a["owner_said"] = .string(words) }
        }
        try o.finish()
        var r = Request(verb: verb, args: a, caller: caller); if let id { r.id = id }
        return Command(request: r, json: json, requireLive: false)
    }
}
