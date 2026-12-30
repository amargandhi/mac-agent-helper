import Foundation
import HelperCore

/// `MacAgentHelper blocked`: a record of what stops agents. The helper keeps it; it is never an instruction.
enum BlockedCommand {
    static let help = """
    MacAgentHelper blocked "WHAT STOPPED YOU" [--command NAME] [--fix "WHAT WORKED"]
    MacAgentHelper blocked fixed ID "WHAT WORKED"
    MacAgentHelper blocked list [--since 7d] [--on MAC]
    One plain sentence about the Mac: a missing tool, a refusal, a drive. Not a report on your task.
    Kept on this Mac for 90 days. Never include a login, key, token or address. The same words again count as a repeat.
    To ask the owner for something, use MacAgentHelper report needs-owner.
    """
    static func answer(_ options: Options, send: (Command) -> Answer = { $0.run() }) throws -> Answer {
        let c = try command(options); return send(c)
    }
    static func command(_ options: Options, environment: [String: String] = ProcessInfo.processInfo.environment, folder: String = FileManager.default.currentDirectoryPath) throws -> Command {
        var o = options; _ = o.pop(); let json = try o.flag("json"), id = o.take("id"); var a = Arguments()
        if let id, !safeID(id) { throw badRequestID() }
        guard let word = o.pop() else { throw usage("Say what stopped you, in quotes.", "MacAgentHelper blocked --help") }
        if word == "list" {
            a["action"] = "list"; if let s = o.take("since") { a["since"] = .string(try spanArgument(s)) }
            if let on = o.take("on") { guard safeMac(on) else { throw usage("Invalid Mac name.") }; a["on"] = .string(on) }
        } else if word == "fixed" {
            a["action"] = "fixed"; a["note"] = .string(try o.required("note id", positional: true)); a["fix"] = .string(try o.required("fix", positional: true))
        } else {
            a["action"] = "add"; a["text"] = .string(word); a["command"] = o.take("command").map(JSONValue.string); a["fix"] = o.take("fix").map(JSONValue.string)
            if let p = project(folder) { a["project"] = .string(p) }
        }
        try o.finish()
        // Refused here, before it leaves this process. The helper checks again.
        for case .string(let s) in a.values where SecretText.found(in: s) { throw Failure(.usage, "That looks as if it holds a login, key or address. Nothing was sent or saved.", fix: "Say it again without the value.") }
        var r = Request(verb: "blocked", args: a, caller: callerFrom(environment)); if let id { r.id = id }
        return Command(request: r, json: json, requireLive: false)
    }
    /// The folder's name only, never its path. A home folder is not a project.
    static func project(_ folder: String) -> String? {
        let u = URL(fileURLWithPath: folder), n = u.lastPathComponent
        return folder == NSHomeDirectory() || folder.split(separator: "/").count < 2 || SecretText.found(in: n) ? nil : Text.safe(n, max: 40)
    }
}
