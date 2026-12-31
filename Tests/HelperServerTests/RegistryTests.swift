import Foundation
import Testing
@testable import HelperCore
@testable import HelperServer

struct RegistryTests {
    /// A command that came later is in no frozen list, so it needs only its row.
    @Test func routingMatchesTheOriginalLists() {
        func original(_ names: Set<String>) -> Set<String> { names.intersection(Self.names) }
        #expect(original(Router.reads) == FrozenRouter.reads)
        #expect(original(Router.looksBack) == FrozenRouter.looksBack)
        #expect(original(Router.chatless) == FrozenRouter.chatless)
        #expect(original(Router.everywhere) == FrozenRouter.everywhere)
        #expect(original(Router.slow) == FrozenRouter.slow)
        #expect(original(Verbs.countsPeerInterest) == FrozenRouter.someone)
        #expect(original(Verbs.slowPeerReads) == FrozenRouter.slowPeerReads)
        #expect(original(Verbs.omitPeerData) == FrozenRouter.omitPeerData)
    }

    @Test func deadlinesMatchForBothCallers() async throws {
        let rig = try await Rig()
        defer { rig.done() }
        let original = FrozenRouter()
        let caller = Caller(agent: "test", pid: 1)
        let destinations: [JSONValue?] = [nil, "mini", .array(["mini", "air"]), .null]
        let timeouts: [JSONValue?] = [nil, -1, 1, 23.5, 170, 180, "unknown"]
        for name in Self.names {
            for peer in [Rig.app, Rig.agent] {
                for on in destinations {
                    for seconds in timeouts {
                        var request = Request(id: "test", verb: name, caller: caller)
                        request.args["on"] = on
                        request.args["timeout_s"] = seconds
                        let expected = original.expectedDeadline(request, peer)
                        #expect(rig.server.router.deadline(request, peer) == expected, "\(name)")
                    }
                }
            }
        }
    }

    @Test func accessMatchesEveryOriginalVerbAndAction() {
        #expect(AccessTable.verbs.intersection(Self.names) == FrozenAccess.verbs)
        #expect(AccessTable.ownerVerbs.intersection(Self.names) == FrozenAccess.ownerVerbs)
        for name in Self.names {
            for args in FrozenAccess.variants {
                let expected = FrozenAccess.rule(name, args)
                #expect(AccessTable.rule(name, args) == expected, "\(name) \(args)")
            }
        }
    }

    @Test func eachNameOccursOnce() {
        var names = Set<String>()
        for verb in Verbs.all {
            let inserted = names.insert(verb.name).inserted
            #expect(inserted, "\(verb.name) occurs twice in Verbs.all")
        }
    }

    @Test func dispatchAndRowsAgree() throws {
        let dispatch = try DispatchCases()
        for name in dispatch.missing(in: Verbs.all) {
            Issue.record("\(name) is missing from the registry or its dispatch switch, add one row to Verbs.all")
        }
    }

    @Test func removingARowTurnsTheCheckRed() throws {
        let dispatch = try DispatchCases()
        let fewer = Verbs.all.filter { $0.name != "show" }
        #expect(dispatch.missing(in: fewer) == ["show"])
    }

    /// Every name there was at b02ccda6, and one that was not.
    private static let names = FrozenRouter.reads
        .union(FrozenAccess.verbs)
        .union(["history-find", "here-set", "unknown-verb"])
}

/// Only labels at the indentation of the outer switch belong to the dispatch.
private struct DispatchCases {
    let reads: Set<String>
    let acts: Set<String>

    init() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources/HelperServer")
        func cases(_ file: String, _ function: String) throws -> Set<String> {
            let source = try String(contentsOf: folder.appending(path: file), encoding: .utf8)
            let lines = source.components(separatedBy: "\n")
            let start = try #require(lines.firstIndex { $0.hasPrefix("    func \(function)(") })
            let body = lines[start...].prefix { $0 != "    }" }
            let opening = try #require(body.firstIndex(of: "        switch verb {"))
            let closing = try #require(body[opening...].firstIndex(of: "        }"))
            let dispatch = body[opening..<closing]
            var names = Set<String>()
            for line in dispatch where line.hasPrefix("        case ") {
                let label = line.prefix { $0 != ":" }
                for part in label.split(separator: ",") {
                    let name = try #require(part.split(separator: "\"", omittingEmptySubsequences: false).dropFirst().first)
                    names.insert(String(name))
                }
            }
            if function == "read" {
                // Live returns before the switch. The default branch gives the configuration.
                if body[..<opening].contains(where: { $0.contains(#"if verb == "live" { return try await live("#) }) {
                    names.insert("live")
                }
                let fallback = try #require(dispatch.firstIndex(of: "        default:"))
                if dispatch[fallback...].contains(where: { $0.contains("Wire.value(await ctx.config.value)") }) {
                    names.insert("config")
                }
            }
            return names
        }
        reads = try cases("Reads.swift", "read")
        acts = try cases("Acts.swift", "perform")
    }

    func missing(in rows: [Verb]) -> Set<String> {
        let known = Set(rows.map(\.name)).union(AccessTable.verbs)
        let unlisted = reads.union(acts).subtracting(known)
        let unhandled = Set(rows.filter(\.isRead).map(\.name)).subtracting(reads)
        return unlisted.union(unhandled)
    }
}

/// Frozen from b02ccda6.
private struct FrozenRouter {
    static let reads: Set = ["provider-status", "live", "now", "show", "snapshot", "series", "fit", "find", "wait", "runs", "week", "config", "icon", "history", "usage", "usage-year", "usage-page", "limit-periods", "limit-facts", "capacity", "run-facts", "run-summary", "run-line", "run-words", "run-page", "setup-scan", "changes", "switch", "can", "setup", "awake", "vpn-state", "vpn-apps", "fleet-settings", "open-account", "review", "reviews", "before", "export", "speed", "projects", "organise-page", "carry", "github", "look"]
    static let looksBack: Set = ["show", "review", "limit-periods", "limit-facts", "capacity", "export", "run-facts", "run-summary", "week", "look"]
    static let chatless: Set = ["provider-status", "live", "config", "icon", "setup-scan", "setup", "can", "awake", "vpn-state", "vpn-apps", "fleet-settings", "speed", "carry"]
    static let everywhere: Set = ["backup", "sync", "vpn", "hold", "mailbox", "awake-set", "awake-mode"]
    static let slow: Set = ["sync", "backup", "storage-plan", "storage-move", "storage-delete-original", "peer-add", "peer-discover", "vpn", "vpn-import", "restore", "setup-set", "history-set", "export-file", "review-save", "speed-test", "carry-set", "update"]
    static let someone: Set = ["wait", "now", "show", "fit"]
    static let slowPeerReads: Set = ["setup-scan", "switch"]
    static let omitPeerData: Set = ["usage", "usage-year", "runs", "week", "find", "run-facts", "snapshot", "series", "config", "icon", "usage-page", "run-summary", "run-page"]

    func expectedDeadline(_ request: Request, _ peer: PeerInfo) -> Double {
        deadline(request, peer)
    }

    private func deadline(_ r: Request, _ peer: PeerInfo) -> Double {
        // Another Mac needs longer. Both figures stay under what the app (20 s) and MacAgentHelper (30 s) wait.
        let asked = r.args["timeout_s"]?.double ?? (peer.isApp && Self.slow.contains(r.verb) ? 170 : (r.args["on"] ?? .null) != .null ? (peer.isApp ? 18 : 27) : 8)
        return min(170, max(1, asked))
    }
}

/// Frozen from HelperCore/SetupAccess.swift at b02ccda6.
private enum FrozenAccess {
    typealias Rule = AccessTable.Rule
    typealias Need = AccessTable.Need

    static let variants: [[String: JSONValue]] = {
        var variants: [[String: JSONValue]] = [
            [:], ["action": "unknown"], ["action": .null], ["action": "check"], ["action": "status"],
            ["block_if_down": .null], ["block_if_down": false], ["block_if_down": true, "action": "status"],
            ["libraryRootID": .null], ["libraryRootID": "test"],
            ["force": "true"], ["force": "false"], ["force": true], ["force": false],
            ["from": "/x/helper.sqlite"], ["from": .null],
            ["action": "name", "kind": "drive"], ["action": "name", "kind": "project"],
            ["action": "name", "kind": "chat"], ["action": "name", "kind": "other"]
        ]
        let actions = rows.keys.compactMap { $0.split(separator: " ", maxSplits: 1).dropFirst().first }
        for action in Set(actions).sorted() {
            variants.append(["action": .string(String(action))])
        }
        return variants
    }()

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
        if verb == "limit-import-old", args["from"] != nil, args["from"] != .null { return rows["limit-import-old from"] }
        if verb == "organise", args["action"] == "name", args["kind"] == "drive" { return rows["organise name drive"] }
        if verb == "organise", args["action"] == "name", args["kind"] == "project" || args["kind"] == "chat" { return rows["organise"] }
        let action = args["action"]?.string.map { Text.safe($0, max: 200) } ?? ["vpn": "status", "catalogue": "show", "blocked": "list", "mailbox": "show", "update": "check"][verb]
        return action.flatMap { rows["\(verb) \($0)"] } ?? rows[verb]
    }
}
