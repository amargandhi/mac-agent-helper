import Foundation
import HelperCore

let projectsHelp = """
MacAgentHelper projects [--range 30d] [--account NAME] [--mac NAME]    tokens, estimate and time of each project, over all Macs
MacAgentHelper projects chats PROJECT [--range 30d] [--limit N]        the chats in one, most tokens first
MacAgentHelper projects unsorted [--folder NAME] [--limit 50] [--after MARK]    chats in no project, with folder, size and a guess, in portions
MacAgentHelper projects log                                            who changed what, and why
Change them. Each takes --why "FEW WORDS" and --dry-run, which only says what would move
  make NAME [--colour blue|#3B82F6] [--symbol hammer.fill] [--folders A,B] [--chats ID,ID]
  put CHAT [CHAT …] --into PROJECT    put --folders A,B --into PROJECT    put - --into PROJECT reads chat IDs from standard input
  put CHAT --out                      back to the folder it ran in
  rename PROJECT "NEW NAME"           look PROJECT [--colour C] [--symbol S]
  join PROJECT [PROJECT …] --into PROJECT        archive PROJECT        restore PROJECT
  rule folder|repo|title "TEXT" --into PROJECT   rule-end RULE          undo [ID]
  PROJECT is a name, an ID or a folder's name. A folder's name becomes a project when you change it.
  CHAT is a chat's ID, its first 8 characters or more, or the ID of a run in it.
A person's choice stays. Then comes an agent's, then a rule, then the folder the chat ran in. No token count changes, and undo takes one step back.
To sort many: projects unsorted --json, put the folders first, then single chats, then the next portion.
"""
let nameHelp = """
MacAgentHelper name account|mac|drive|project|chat WHICH "NEW NAME" [--why TEXT]    a name of your own, on every Mac at once
MacAgentHelper name account|drive|chat WHICH --first    its first name again
  WHICH is the name or ID it has now. MacAgentHelper projects undo takes the last change back.
"""

extension Options {
    private mutating func why(_ a: inout Arguments) throws {
        guard let w = take("why") else { return }; try refuseSecrets(w); guard w.count <= 120 else { throw usage("--why can have 120 characters at most. Nothing was changed.") }; a["why"] = .string(w)
    }
    mutating func projectsCommand(_ input: () throws -> Data) throws -> (verb: String, args: Arguments) {
        var a: Arguments = [:]; let word = pop() ?? "list"
        func portion() throws { if let n = take("limit") { a["limit"] = .number(Double(try positive(n, max: 500))) }; a["after"] = take("after").map(JSONValue.string); if try flag("no-titles") { a["titles"] = false } }
        func period() throws {
            if let r = take("range") { let names = UsageRange.allCases.filter { $0 != .custom && $0 != .reset }.map(\.rawValue); guard names.contains(r) else { throw usage("Unknown range.", "Choose \(names.joined(separator: ", ")).") }; a["range"] = .string(r) }
            for k in ["account", "mac"] { a[k] = take(k).map(JSONValue.string) }
        }
        switch word {
        case "list": a["what"] = "list"; try period(); return ("projects", a)
        case "chats": a["what"] = "chats"; a["project"] = .string(try required("project", positional: true)); try period(); try portion(); return ("projects", a)
        case "unsorted": a["what"] = "unsorted"; a["folder"] = take("folder").map(JSONValue.string); try portion(); return ("projects", a)
        case "log": a["what"] = "log"; try portion(); return ("projects", a)
        case "make":
            a["action"] = "make"; a["name"] = .string(try sentence("name")); a["folders"] = try list("folders"); a["chats"] = try list("chats"); a["colour"] = take("colour").map(JSONValue.string); a["symbol"] = take("symbol").map(JSONValue.string)
        case "look":
            a["action"] = "change"; a["project"] = .string(try required("project", positional: true)); a["colour"] = take("colour").map(JSONValue.string); a["symbol"] = take("symbol").map(JSONValue.string)
        case "rename": a["action"] = "change"; a["project"] = .string(try required("project", positional: true)); a["name"] = .string(try sentence("name"))
        case "join":
            a["action"] = "join"; let l = Array(words); words = []; guard !l.isEmpty else { throw usage("Missing project.") }; a["projects"] = .array(l.map(JSONValue.string)); a["into"] = .string(try required("into"))
        case "archive", "restore": a["action"] = "archive"; a["archived"] = .bool(word == "archive"); a["project"] = .string(try required("project", positional: true))
        case "put":
            a["action"] = "put"; var chats = Array(words); words = []
            if chats == ["-"] { chats = String(decoding: try input(), as: UTF8.self).split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init) }
            if case .array(let more)? = try list("chats") { chats += more.compactMap(\.string) }
            a["folders"] = try list("folders"); guard !chats.isEmpty || a["folders"] != nil else { throw usage("Say which chats, or --folders. Nothing was changed.") }; guard chats.count <= 2000 else { throw usage("2000 chats at most in one go. Nothing was changed.") }
            if !chats.isEmpty { a["chats"] = .array(chats.map(JSONValue.string)) }
            let out = try flag("out"), into = take("into"); guard out != (into != nil) else { throw usage("Use --into PROJECT or --out. Nothing was changed.") }; a["into"] = .string(into ?? "")
        case "rule": a["action"] = "rule"; a["kind"] = .string(try choice("kind", ["folder", "repo", "title"])); a["text"] = .string(try sentence("text")); a["into"] = .string(try required("into"))
        case "rule-end": a["action"] = "end_rule"; a["rule"] = .string(try required("rule", positional: true))
        case "undo": a["action"] = "undo"; a["id"] = try changeID().map(JSONValue.string)
        default: throw usage("Unknown action.", "MacAgentHelper projects --help")
        }
        try why(&a); try refuseSecrets(a["name"]?.string, a["text"]?.string)
        if try flag("dry-run") { a["what"] = "preview"; return ("projects", a) }
        return ("organise", a)
    }
    mutating func nameCommand() throws -> (verb: String, args: Arguments) {
        var a: Arguments = ["action": "name"]; a["kind"] = .string(try choice("kind", ["account", "mac", "drive", "project", "chat"])); a["id"] = .string(try required("which one", positional: true))
        a["name"] = .string(try flag("first") ? "" : try sentence("name")); try why(&a); try refuseSecrets(a["name"]?.string); return ("organise", a)
    }
}
