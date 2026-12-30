import Foundation
import HelperCore

extension Options {
    mutating func storage(_ a: inout Arguments) throws {
        a["store"] = .string(try required("store", positional: true))
        a["root"] = .string(try take("to") ?? required("root", positional: true))
    }

    mutating func boolean(_ key: String) throws -> JSONValue? {
        guard let value = take(key) else { return nil }
        guard let b = Bool(value) else { throw usage("Use --\(key)=true or --\(key)=false.") }
        return .bool(b)
    }

    mutating func ownerArguments(_ verb: String, _ a: inout Arguments, _ now: Date) throws {
        switch verb {
        case "storage-root-add":
            a["title"] = .string(try required("title"))
            a["kind"] = .string(try choice("kind", ["local", "external", "network"], positional: false))
            a["drive_id"] = take("drive-id").map(JSONValue.string)
            a["path"] = .string(try required("path", positional: true))
        case "storage-move":
            try storage(&a)
        case "storage-delete-original":
            a["store"] = .string(try required("store", positional: true)); a["path"] = pop().map(JSONValue.string)
        case "peer-add":
            // With --edit ID it is a Mac on the list, and what is left out stays as it is. A new Mac's chats stay where they are until somebody says otherwise.
            a["id"] = take("edit").map(JSONValue.string); a["title"] = a["id"] == nil ? .string(try required("title", positional: true)) : (take("title") ?? pop()).map(JSONValue.string)
            a["hosts"] = try list("hosts"); guard a["hosts"] != nil || a["id"] != nil else { throw usage("Missing --hosts.") }
            a["sync_chats"] = try boolean("sync-chats"); if try flag("test-only") { a["test_only"] = true }
        case "peer-discover": break
        case "review-answer", "review-delete", "review-restore":
            if a["id"] == nil { a["id"] = .string(try required("review ID", positional: true)) }
            if verb == "review-answer", a["answer"] == nil { a["finding"] = .string(try required("finding", positional: true)); a["answer"] = .string(try choice("answer", ["agreed", "not-useful", "done", "none"])) }
        case "awake-mode":
            a["mode"] = .string(try choice("mode", AwakeMode.allCases.map(\.rawValue)))
            if let until = take("until") { a["until"] = .string(try isoTime(until, now: now, next: true)) }
        case "set":
            let key = try required("field", positional: true)
            let value = try required("value", positional: true)
            switch key {
            case "syncEnabled", "backupEnabled", "notify", "setupDone":
                guard let b = Bool(value) else { throw usage("Use true or false.") }
                a[key] = .bool(b)
            case "usageMinutes", "syncMinutes", "backupHours":
                a[key] = .number(Double(try positive(value)))
            case "defaultKeepFreeGB": a[key] = .number(try gigabytes(value))
            case "macTitle", "libraryRootID": a[key] = .string(value)
            case "awakeMode", "awakeUntil": throw usage("Keep awake has its own command. Nothing was sent.", "MacAgentHelper awake --help")
            case "macID": throw usage("This Mac's id never changes. Nothing was sent.", "Change its name: MacAgentHelper setup set macs.name=NAME")
            case "extraClaudeConfigDirs": a[key] = .array(value.components(separatedBy: ",").map(JSONValue.string))
            default: throw usage("Unknown setting.", "Choose a plain Config field.")
            }
        case "vpn-import":
            a["path"] = .string(try required("path", positional: true))
        case "storage-root-remove", "peer-remove", "clear-need", "snooze-need", "undo-need", "rename-account", "catalogue-accept":
            a["id"] = .string(try required("target", positional: true))
            switch verb {
            case "snooze-need": a["minutes"] = .number(Double(try positive(required("minutes", positional: true))))
            case "rename-account": a["name"] = .string(try required("name", positional: true))
            default: break
            }
        default: throw usage("Unknown owner command.")
        }
    }
}

func validateRaw(_ r: Request, owner: Bool) throws {
    // Who may do the rest is the helper's to say, at the level a person chose.
    // From another Mac "owner" is only a name here. The helper checks it with that Mac before it counts for anything.
    guard r.verb != "verdict" else { throw usage("Unknown command.") }
    let fromOwner = r.caller.viaPeer != nil && r.caller.agent == "owner"
    let passedOn = fromOwner && (["awake-mode", "awake-set", "clear-need", "snooze-need", "undo-need", "release", "hold", "here"].contains(r.verb) || r.verb == "catalogue" && ["set", "undo", "auto"].contains(r.args["action"]?.string))
    if !owner && (AccessTable.need(r.verb) == .person || r.caller.agent == "owner" && Command.ownerVerbs.contains(r.verb) && !passedOn || r.caller.agent == "owner" && r.caller.viaPeer == nil || r.args["owner"] == true) {
        throw Failure(.ownerOnly, "This request needs the owner.", fix: "Ask the owner to run this.")
    }
    if let peer = r.caller.viaPeer, !safeID(peer) { throw usage("Invalid peer id.") }
    if r.verb == "report" { try refuseSecrets(r.args["text"]?.string) }
    try refuseSecrets(r.args["owner_said"]?.string)
    if r.verb == "vpn" { try validateVPN(r.args) }
}
