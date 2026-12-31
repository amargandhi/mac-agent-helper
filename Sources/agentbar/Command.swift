import Foundation
import HelperCore

typealias Arguments = [String: JSONValue]

struct Command {
    static let topics = "usage fleet macs apps drives network state setup blocked needs request storage sync backup vpn history holds change"
        .components(separatedBy: " ")
    /// Topics where an ID picks one row. The others are one per Mac.
    static let withIDs: Set = ["usage", "macs", "drives", "needs", "request", "storage", "history", "holds"]
    static let withPast: Set = ["usage", "macs", "drives", "needs", "history", "network", "state"]
    /// Not open to agents before a person chooses. The helper decides who may: this only shapes the command.
    static let ownerVerbs = AccessTable.ownerVerbs.subtracting(["install", "uninstall", "carry-set", "link-remove", "link-readd"]).sorted()        // the first two run the scripts in the app, so they are not one request. carry-set has words of its own, and the link verbs are in Links.swift
    static let verbs = Verbs.typed
        + ownerVerbs

    var request: Request
    var json: Bool
    var requireLive: Bool
    var liveSeconds: Int? = nil    // raw always makes just one request
    var looksOnce = false          // live --sensors: one reading, then it ends
    var follows = false            // for another Mac's helper, which reads until it hangs up

    static func parse(_ argv: [String], environment: [String: String] = ProcessInfo.processInfo.environment,
                      now: Date = Date(), input given: (() throws -> Data)? = nil,
                      isThisMac: (String) -> Bool = ThisMac.has) throws -> Self {
        let input = given ?? { try readInput(maxRequest) }
        var opts = try Options(argv)
        var verb = opts.pop() ?? "now"
        let json = try opts.flag("json")
        let live = try opts.flag("require-live")
        let peer = opts.take("peer")
        if let peer, !safeID(peer) { throw usage("Invalid peer id.") }
        let owner = try opts.flag("owner")
        var caller = callerFrom(environment)
        caller.viaPeer = peer
        if owner {
            guard caller.agent == "unknown", peer == nil else {
                throw Failure(.ownerOnly, "This terminal reports an agent session.", fix: "Use Mac Agent Helper, or a separate window of Terminal, iTerm or Ghostty.")
            }
            caller.agent = "owner"
        }
        let requestID = opts.take("id")
        if let requestID, !safeID(requestID) { throw badRequestID() }
        if verb == "raw" {
            let only = opts.take("only-on")
            try opts.finish()
            // The Mac that asks says which Mac it means. An address can lead to another one, and then nothing is read, asked or answered here.
            if let only, !isThisMac(only) { throw OtherMac() }
            let sent = try (given ?? { try readInput(maxRequest + 1) })()
            guard sent.count <= maxRequest || sent.count == maxRequest + 1 && sent.last == 10 else { throw usage("Input too large. Nothing was sent.") }
            guard var r = try? Wire.decoder().decode(Request.self, from: whole(sent)),
                  r.schema == Wire.schema, verbs.contains(r.verb) || r.verb == "icon" || r.verb == "peer-word" || ["mailbox-word", "sync-permission", "carry-in", "links"].contains(r.verb), safeID(r.id) else {
                throw usage("Expected one agentbar/1 Request on standard input.")
            }
            r.caller.isApp = false
            r.caller.proof = "claimed"
            r.caller.pid = ProcessInfo.processInfo.processIdentifier
            if let peer { r.caller.viaPeer = peer }
            // A forwarded act keeps the id it started with, so a lost reply can be looked up from either Mac.
            if let first = r.args["request_id"] {
                guard let id = first.string, safeID(id), requestID == nil || requestID == id else { throw badRequestID() }
                if r.caller.viaPeer != nil { r.id = id }
            }
            if let requestID { r.id = requestID }
            if owner {
                r.caller = caller
                r.args["owner"] = true
            }
            try validateRaw(r, owner: owner)
            if live { r.args["require_live"] = true }
            guard try Wire.encoder().encode(r).count <= maxRequest else { throw usage("Input too large. Nothing was sent.") }
            return Self(request: r, json: true, requireLive: r.args["require_live"]?.bool == true)
        }

        if verb == "follow" {
            guard peer != nil, !owner else { throw usage("Unknown command.", "MacAgentHelper live --mac NAME") }          // only another Mac's helper uses it
            var args = Arguments()
            if let t = opts.take("after") { guard let n = Double(t), n >= 0, n.isFinite else { throw usage("Invalid request.") }; args["after"] = .number(n) }
            try opts.finish(); caller.agent = "agent-helper"
            return Self(request: Request(verb: "live", args: args, caller: caller), json: true, requireLive: false, follows: true)
        }

        if verb == "storage" {
            let action = try opts.choice("action", ["show", "plan", "move", "root-add", "root-remove", "delete-original"])
            verb = "storage-" + action
        }
        var args = Arguments()
        if Options.setupVerbs.contains(verb) {
            if let c = try opts.setupCommand(verb, input) { verb = c.verb; args = c.args } else { verb = "setup-scan" }
        }
        if verb == "show", opts.words.first == "capacity" { _ = opts.pop(); verb = "capacity" }
        if verb == "usage", opts.words.first == "split" { _ = opts.pop(); verb = "usage-split" }
        if verb == "limits" { verb = try opts.limitsCommand() }
        if verb == "usage", opts.words.first == "year" { _ = opts.pop(); verb = "usage-year" }
        if verb == "awake" { (verb, args) = try opts.awakeCommand(now) }
        if verb == "here" { (verb, args) = try opts.hereCommand(now) }
        if verb == "speed" { (verb, args) = try opts.speedCommand() }
        if verb == "projects" { (verb, args) = try opts.projectsCommand(input) }
        if verb == "name" { (verb, args) = try opts.nameCommand() }
        if verb == "carry" { (verb, args) = try opts.carryCommand() }
        if verb == "job-card" { args = try opts.jobCardArguments() }
        if verb == "rules" { args = try opts.rulesArguments() }
        if verb == "outages" { args = try opts.outagesArguments() }
        if verb == "github" { (verb, args) = try opts.githubCommand() }
        if verb == "history" { (verb, args) = try opts.historyCommand(input) }
        if verb == "export" { (verb, args) = try opts.exportCommand() }
        if verb == "review" { (verb, args) = try opts.reviewCommand(input) }
        if verb == "find", try opts.flag("saved") { args = try opts.savedCommand() }
        if verb == "catalogue" {
            let action = try opts.choice("action", ["show", "check", "set", "undo", "history", "accept", "auto"])
            if action == "accept" { verb = "catalogue-accept" } else { args["action"] = .string(action) }
        }
        if owner { args["owner"] = true }
        var duration: Int?, once = false
        var on = opts.take("on")
        if verb == "live" {
            if let name = opts.take("mac") {
                guard on == nil else { throw usage("Choose one Mac.") }
                on = name
            }
            if try opts.flag("sensors") { args["sensors"] = true; args["programs"] = true; once = !opts.has("seconds") }
            guard let n = Int(opts.take("seconds") ?? "12"), (1...60).contains(n) else { throw usage("Use --seconds 1 to 60.") }
            duration = n
        }
        if verb == "limit-import-old", on != nil || peer != nil { throw usage(OldReadingText.local) }
        if let on, !safeMac(on) { throw usage("Invalid Mac name.", "MacAgentHelper show macs lists them.") }
        if live { args["require_live"] = true }
        if verb == "vpn", let show = try opts.vpnShow(on) {
            verb = show.verb
            args = show.args
        } else if verb == "storage-show" {
            verb = "show"
            args["topic"] = "storage"
        } else if verb == "show" {
            if let topic = opts.pop() {
                let topic = topic == "limits" ? "usage" : topic
                guard topics.contains(topic) else {
                    switch topic {
                    case "accounts": throw usage("Unknown topic.", "Accounts and their limits: MacAgentHelper show limits")
                    case "chats": throw usage("Unknown topic.", "To look in chats: MacAgentHelper find TEXT")
                    default: throw usage("Unknown topic.", closest(topic, in: topics).map { "Did you mean MacAgentHelper show \($0)?" } ?? "MacAgentHelper show --help lists them.")
                    }
                }
                args["topic"] = .string(topic)
                if let id = opts.pop() {
                    guard withIDs.contains(topic) else { throw usage("show \(topic) takes no ID.", "Use --on MAC for this topic.") }
                    if topic == "request", !safeID(id) { throw badRequestID() }
                    args["id"] = .string(id)
                } else if topic == "request" { throw usage("Missing request ID.", "MacAgentHelper show request ID, with the ID of the first request.") }
                if let t = opts.take("at") {
                    guard withPast.contains(topic) else { throw usage("There is no past reading of \(topic).", "--at goes with show, or show \(withPast.sorted().joined(separator: ", ")).") }
                    args["at"] = .string(try isoTime(t, now: now))
                }
                if topic == "change" {
                    guard let model = opts.take("model") else { throw Failure(.usage, ChangeWords.modelMissing) }
                    args["model"] = .string(model)
                    args["from_model"] = opts.take("from-model").map(JSONValue.string)
                    for key in ["since", "against"] {
                        guard let s = opts.take(key) else { continue }
                        guard let span = try? spanArgument(s) else { throw Failure(.usage, ChangeWords.span) }
                        args[key] = .string(span)
                    }
                } else if let s = opts.take("since") {
                    guard ["history", "network", "state"].contains(topic) else { throw usage("--since does not go with show \(topic).", "It goes with MacAgentHelper show history, show network, show state and MacAgentHelper blocked list. For one past moment use --at 03:00.") }
                    args["since"] = .string(try spanArgument(s))
                }
            } else {
                verb = "now"
                if let t = opts.take("at") { args["at"] = .string(try isoTime(t, now: now)) }
            }
            // One provider asked for by name: only that one, shown even when it is hidden (accounts.shown).
            if ["now", "usage", "fleet"].contains(args["topic"]?.string ?? "now"), let p = opts.take("provider") {
                guard Provider(rawValue: p) != nil else { throw usage("Unknown provider.", "Choose \(Provider.idList).") }
                args["provider"] = .string(p)
            }
        } else if ownerVerbs.contains(verb) {
            let words = owner ? nil : opts.take("owner-said")
            if let words { try refuseSecrets(words); args["owner_said"] = .string(words) }
            if !owner, AccessTable.need(verb) == .person { throw Failure(.ownerOnly, "This change needs the owner.", fix: "Ask the owner to do it in the Mac Agent Helper app.") }
            try opts.ownerArguments(verb, &args, now)
            if words != nil, !OwnerWords.mayRelay(verb, args) { throw usage("--owner-said does not go with this. Nothing was sent.", "Leave it out. Agents may do this at Manage.") }
        } else {
            try opts.arguments(verb, &args, now, json: json)
        }
        if let on {
            guard args["on"] == nil else { throw usage("Choose --on or --all.") }
            args[verb == "show" || verb == "runs" && args["all"] == true ? "mac" : "on"] = .string(on)
            try Fleet.aim(&verb, &args, on)
        }
        try opts.finish()
        if verb == "catalogue", args["action"] == "set" {
            let data = try (given ?? { try readInput(CatalogueRules.maxBytes) })()
            guard data.count <= CatalogueRules.maxBytes, let entries = try? Wire.decoder().decode(JSONValue.self, from: data) else {
                throw usage("Expected JSON on standard input, 256 KB at most.", "MacAgentHelper catalogue --help")
            }
            args["entries"] = entries
        }
        var request = Request(verb: verb, args: args, caller: caller)
        if let requestID { request.id = requestID }
        return Self(request: request, json: json, requireLive: live, liveSeconds: duration, looksOnce: once)
    }
}

let maxRequest = 1_048_576
/// Refused before it leaves this process. The helper checks again. The words themselves are never repeated.
func refuseSecrets(_ words: String?...) throws {
    for case let w? in words where SecretText.found(in: w) { throw Failure(.usage, "Nothing was saved. Remove any login, key or address.", fix: "Say it again without it.") }
}

extension Options {
    /// Nothing given means the latest change. An empty word is a mistake: a script's variable was empty.
    mutating func changeID() throws -> String? {
        guard let id = pop() else { return nil }
        guard safeID(id), id.utf8.count <= 40 else { throw usage("Invalid change ID. Nothing was changed.", "The history lists them: MacAgentHelper catalogue history, or MacAgentHelper setup history.") }
        return id
    }
    mutating func arguments(_ verb: String, _ a: inout Arguments, _ now: Date, json: Bool = false) throws {
        switch verb {
        case "restore": a["id"] = .string(try required("copy", positional: true)); a["folder"] = .string(try restoreFolder()); if let m = take("mac") { a["mac"] = .string(m) }
        case _ where Verbs.plainArguments.contains(verb): break
        case "usage": try usageArguments(&a, now)
        case "usage-year": try usageYearArguments(&a)
        case "limit-import-old":
            if let f = take("from") {
                let path = (f as NSString).expandingTildeInPath
                guard !f.isEmpty else { throw usage(OldCopyWords.needFile, OldCopyWords.needFileFix) }
                a["from"] = .string(path.hasPrefix("/") ? URL(fileURLWithPath: path).standardizedFileURL.path : URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)).standardizedFileURL.path)
            }
        case "usage-split": try splitArguments(&a, now)
        case "capacity":
            for (key, choices) in [("provider", Provider.allCases.map(\.rawValue)), ("speed", ["standard", "fast"]), ("kind", ["chat", "agent"]), ("effort", ["low", "medium", "high", "xhigh", "max"])] {
                if let x = take(key) { guard choices.contains(x) else { throw Failure(.usage, CapacityWords.wrong(key)) }; a[key] = .string(x) }
            }
            for key in ["account", "model"] { if let x = take(key) { guard !Text.safe(x).isEmpty else { throw Failure(.usage, CapacityWords.wrong(key)) }; a[key] = .string(x) } }
            if let x = take("jobs") { guard let n = Int(x), (1...10000).contains(n) else { throw Failure(.usage, CapacityWords.wrong("jobs")) }; a["jobs"] = .number(Double(n)) }
        case "limit-periods", "limit-facts": try limitPeriodArguments(&a)
        case "setup-scan", "changes", "switch": try newModelArguments(verb, &a, json: json)
        case "snapshot":
            let scope = take("scope") ?? pop() ?? "me"
            guard ["fleet", "me"].contains(scope) else { throw usage("Choose me or fleet.") }
            a["scope"] = .string(scope)
        case "series":
            if let names = try list("names") { a["names"] = names }
            else { a["prefix"] = .string(try required("prefix")) }
            a["from"] = .string(try isoTime(required("from"), now: now))
            a["to"] = .string(try take("to").map { try isoTime($0, now: now) } ?? ISO8601DateFormatter().string(from: now))
        case "fit":
            a["for"] = take("for").map(JSONValue.string)
            if let s = take("disk") { a["disk_gb"] = try diskSize(s) }
            a["drive"] = take("drive").map(JSONValue.string)
            if let r = take("repo") { guard let n = GitHubName.asked(r) else { throw usage("That is not a repository.", "MacAgentHelper fit --repo OWNER/REPO") }; a["repo"] = .string((n.host.map { $0 + "/" } ?? "") + n.name) }
            if let s = take("lasts") { a["lasts_s"] = .number(Double(try seconds(s))) }
        case "find":
            if a["saved"] == true { break }
            a["q"] = .string(try sentence("q"))
            if let n = take("limit") { a["limit"] = .number(Double(try positive(n))) }
        case "wait":
            a["what"] = .string(try choice("what", ["drive", "limit", "mac", "sync", "hold", "need"]))
            if a["what"] == "sync" { a["id"] = .string(pop() ?? "sync") }
            else { a["id"] = .string(try required("target", positional: true)) }
            a["up_to_s"] = .number(Double(try seconds(take("up-to") ?? "90s")))
        case "runs":
            try chatFilters(&a); if a["range"] == nil { a["days"] = .number(Double(try positive(take("days") ?? pop() ?? "7"))) }
            a["after"] = take("after").map(JSONValue.string)
        case "week":
            if let ending = take("ending") { a["ending"] = .string(try isoTime(ending, now: now)) }
        case "hold":
            let duration = try seconds(required("for"))
            if duration > 14400 && a["owner"] != true {
                throw Failure(.limit, "No hold started.", fix: "Use a duration of at most 4h.")
            }
            a["for_s"] = .number(Double(duration))
            a["reason"] = .string(try required("reason"))
            if let s = take("pid") {
                guard let n = try? positive(s, max: 9_999_999), n > 1 else { throw usage("No hold started.", "Use a whole process number from 2 to 9999999.") }
                a["pid"] = .number(Double(n))
            }
        case "here": break
        case "release":
            a["id"] = .string(try required("hold", positional: true))
        case "report":
            a["kind"] = .string(try choice("kind", ["done", "failed", "needs-owner"]))
            a["text"] = .string(try sentence("text"))
            a["ref"] = take("ref").map(JSONValue.string)
            try refuseSecrets(a["text"]?.string)
        case "label":
            a["drive"] = .string(try required("drive", positional: true))
            a["label"] = .string(try required("as"))
            a["purpose"] = take("for").map(JSONValue.string)
            if let s = take("keep-free") { a["keep_free_gb"] = .number(try gigabytes(s)) }
        case "backup":
            if try flag("all") { a["on"] = "all" }
            let p = try flag("pause"), r = try flag("resume"); guard !(p && r) else { throw usage("Use --pause or --resume, not both.") }; if p || r { a["action"] = .string(p ? "pause" : "resume") }
        case "sync":
            if try flag("force") { a["force"] = true }
        case "storage-plan":
            try storage(&a)
        case "catalogue":
            switch a["action"] {
            case "show": a["section"] = take("section").map(JSONValue.string)
            case "set": a["source"] = take("source").map(JSONValue.string)
            case "undo": a["id"] = try changeID().map(JSONValue.string)
            case "auto":
                a["value"] = .string(try choice("value", ["on", "off"]))
            default: break
            }
        case "vpn": try vpnArguments(&a)
        case "mailbox":
            let action = peek == nil ? "show" : try choice("action", ["show", "on", "off", "new-key"]); a["action"] = .string(action)
            if let said = take("owner-said") { guard action == "on" else { throw usage("--owner-said goes with mailbox on. Nothing was sent.") }; try refuseSecrets(said); a["owner_said"] = .string(said) }
            if try flag("all") { if action == "on" { a["every_mac"] = true } else if action == "off" { a["on"] = "all" } else { throw usage("--all goes with on or off. Nothing was changed.") } }
        default:
            if verb == "limits" { throw usage("Unknown command.", "MacAgentHelper show limits") }
            throw usage("Unknown command.", closest(verb, in: Command.verbs + ["storage", "raw", "access", "activity", "undo", "guide", "replay"]).map { "Did you mean MacAgentHelper \($0)?" } ?? "MacAgentHelper --help lists them.")
        }
    }
}
