import Foundation

/// What agents may do on this Mac. One choice, made by a person. Each level holds everything above it in this list.
public enum AgentAccess: String, Codable, Sendable, CaseIterable, Comparable {
    case read, tasks, today, manage
    public static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
    public var title: String { switch self { case .read: "Read only"; case .tasks: "Run tasks"; case .today: "Existing permissions"; case .manage: "Manage" } }
    public var what: String { switch self {
        case .read: "See Mac details and search history."
        case .tasks: "Also save chats, sync and keep awake."
        case .today: "What agents could do before there was a choice: run tasks, name drives, switch the VPN and edit the price list."
        case .manage: "Also change settings, storage and VPN. Settings shows which changes you can undo."
    } }
    /// `today` is only where an upgrade starts. Once a person has chosen, it is not offered again.
    public static func offered(now: AgentAccess) -> [AgentAccess] { allCases.filter { $0 != .today || now == .today } }
}

/// Who may do what: the one table. A verb that is not here cannot be done by anyone.
///
/// To add a verb, add one row. `"verb"` covers every use of it, and `"verb action"` covers one `action` and wins over it.
/// Use the lowest level that fits. Whatever can be undone is `.manage` at most.
/// `.person` is for what cannot be undone, or needs the owner. Then add the verb to `Router.perform`.
public enum AccessTable {
    public enum Need: Sendable, Equatable {
        case agent(AgentAccess)
        case words(AgentAccess)          // this level or more, on this Mac, and only when the agent passes on what the owner said
        case person
    }
    /// An app handover has no command equivalent, even in the owner's Terminal.
    public enum Rule: Sendable, Equatable {
        case command(Need), appOnly
        static func agent(_ level: AgentAccess) -> Self { .command(.agent(level)) }
        static func words(_ level: AgentAccess) -> Self { .command(.words(level)) }
        static let person: Rule = .command(.person)
    }
    private static let rows: [String: Rule] = [
        // Read only: looking, letting go of your own hold, a dry run. In set-up every field has its own level.
        "release": .agent(.read), "storage-plan": .agent(.read), "vpn status": .agent(.read), "vpn check": .agent(.read), "vpn test": .agent(.read), "vpn apps": .agent(.read), "blocked list": .agent(.read),
        "catalogue show": .agent(.read), "catalogue check": .agent(.read), "catalogue history": .agent(.read), "setup-set": .agent(.read), "history-set": .agent(.read), "chat-ended": .agent(.read),
        // Run tasks
        "hold": .agent(.tasks), "here": .agent(.tasks), "report": .agent(.tasks), "blocked": .agent(.tasks), "backup": .agent(.tasks), "carry-set send": .agent(.tasks), "carry-set stop": .agent(.tasks), "sync": .agent(.tasks), "speed-test": .agent(.tasks), "setup-set step": .agent(.tasks), "setup-set done": .agent(.tasks), "setup-set ask": .agent(.tasks), "setup-set decline": .agent(.tasks),
        "limit-import-old": .agent(.tasks), "limit-import-old from": .person, "review-save": .agent(.tasks), "export-file": .agent(.tasks),      // a new file with a name of its own, so nothing is lost
        "restore": .agent(.tasks),          // to a new folder only, so nothing is lost
        // Where chats are shown, and nothing else: no count changes, every one of them can be undone, and a person's choice stands. A name is as strict as it was before
        "organise": .agent(.tasks), "organise name": .agent(.manage), "organise name drive": .agent(.today),
        // Keep awake: PowerKit also checks whose session or rule it is
        "awake-set": .agent(.tasks), "awake-set end": .agent(.read), "awake-set mode": .agent(.manage), "awake-set set": .agent(.manage), "awake-set shortcut": .agent(.manage),
        "awake-set saver": .person, "awake-set lock": .person,      // the screen is the person's
        "vpn choose": .agent(.tasks),       // which apps and websites use the VPN. Listed with who did it, and can be undone
        // Existing permissions: what an upgraded Mac keeps until somebody chooses
        "label": .agent(.today), "vpn": .agent(.today), "catalogue": .agent(.today), "sync force": .agent(.today),
        // The iCloud mailbox: this Mac's state goes to the owner's iCloud Drive, so an agent needs the owner's words to turn it on
        "mailbox": .agent(.tasks), "mailbox show": .agent(.read), "mailbox new-key": .agent(.manage), "mailbox on": .words(.tasks),
        // New versions of the app. Asking is open to all; without the setting only a person's click installs, see Updates.swift
        "update": .agent(.read), "update install": .agent(.tasks), "update stop": .agent(.tasks), "update ready": .appOnly, "update begun": .appOnly,
        // Manage
        "set": .agent(.manage), "awake-mode": .agent(.manage), "rename-account": .agent(.manage), "peer-remove": .agent(.manage), "storage-root-remove": .agent(.manage),
        "history-set cancel": .agent(.manage), "history-set leave": .agent(.manage), "history-set move": .agent(.manage), "backup pause": .agent(.manage), "carry-set": .agent(.manage), "backup resume": .agent(.manage), "clear-need": .agent(.manage), "snooze-need": .agent(.manage), "undo-need": .agent(.manage), "catalogue auto": .agent(.manage),
        // With the owner's words
        "storage-move": .words(.today), "storage-root-add": .words(.today), "peer-add": .words(.today), "peer-discover": .words(.today), "set libraryRootID": .words(.today),
        "review-answer": .words(.tasks),    // what the person decided about a finding
        "link-remove": .words(.manage), "link-readd": .words(.manage),     // linking through iCloud: a person, or Manage with the owner's words
        "install": .words(.manage),         // puts the app on another Mac. The act only says whether the caller may, and adds that Mac once it is done
        // Only a person. Signing in and raising the level are not verbs at all
        // `vpn allow` and `restore`: macOS asks for an administrator
        "uninstall": .person,             // takes the app away. The act only says whether the caller may
        "vpn-import": .person, "vpn allow": .person, "vpn restore": .person, "storage-delete-original": .person, "catalogue-accept": .person, "vpn direct": .person, "setup-set approve": .person, "setup-set reach": .person, "history-set delete-expired": .person, "history-set clear": .person, "history-set put-back": .person, "history-set delete-now": .person, "history-set clear-records": .person, "review-delete": .person, "review-restore": .person
    ]
    public static let verbs: Set<String> = Set(rows.keys.map { String($0.prefix { $0 != " " }) })
    /// What agents could not do before there were levels.
    public static let ownerVerbs: Set<String> = verbs.filter {
        guard case .command(.agent(let level))? = rows[$0] else { return true }
        return level > .today
    }

    /// Command callers get no permission for an app-only action.
    public static func need(_ verb: String, _ args: [String: JSONValue] = [:]) -> Need? {
        guard case .command(let need)? = rule(verb, args) else { return nil }
        return need
    }
    public static func rule(_ verb: String, _ args: [String: JSONValue] = [:]) -> Rule? {
        guard verbs.contains(verb) else { return nil }
        func on(_ k: String) -> Bool? { args[k]?.bool ?? args[k]?.string.map { $0 == "true" } }
        // What is asked for, beyond the verb. The strictest one counts.
        if verb == "vpn", args["block_if_down"] != nil, args["block_if_down"] != .null { return rows["vpn direct"] }
        if verb == "set", args["libraryRootID"] != nil { return rows["set libraryRootID"] }
        if verb == "sync", on("force") == true { return rows["sync force"] }
        if verb == "limit-import-old", args["from"] != nil, args["from"] != .null { return rows["limit-import-old from"] }      // any file, so a person: found in review, a made-up file could fill the database
        if verb == "organise", args["action"] == "name", args["kind"] == "drive" { return rows["organise name drive"] }
        if verb == "organise", args["action"] == "name", args["kind"] == "project" || args["kind"] == "chat" { return rows["organise"] }
        let action = args["action"]?.string.map { Text.safe($0, max: 200) } ?? ["vpn": "status", "catalogue": "show", "blocked": "list", "mailbox": "show", "update": "check"][verb]
        return action.flatMap { rows["\(verb) \($0)"] } ?? rows[verb]
    }
}
