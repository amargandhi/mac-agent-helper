import SwiftUI
import HelperCore

/// Made-up settings for pictures and tests. Never used by the running app.
@MainActor struct SettingsPreview {
    var taught = Taught(madeUp: []), login = SystemSettings.Login.on, alerts = SystemSettings.Alerts.on, access: NoticeAccess?, helperBlocked = false
    var config: Config?, report: SetupReport?, found: [PeerSpec]?, prices: Prices?, live: [String: JSONValue] = [:]
    func answer(_ verb: String, _ args: [String: JSONValue]) -> Answer {
        if verb == "fleet-settings" || (verb == "awake" || verb == "vpn-state") && args["on"] != nil {
            var data = live[SettingsStore.reportKey(verb, args)]
            if verb == "fleet-settings", args["choices"] == true, case .object(var o)? = data {
                o["choices"] = live["awake@mini"]?["choices"]; data = .object(o)
            }
            return Answer(req: "preview", data: data)
        }
        if verb == "vpn" || verb == "awake-set", args["on"] == "all" || args["on"]?.items.isEmpty == false {
            return Self.combined(verb == "vpn" ? .vpn : .awake)
        }
        return (args["what"]?.string.flatMap { live[verb + "/" + $0] } ?? live[verb]).map { Answer(req: "preview", data: $0) } ?? PreviewData.answer(verb, args) ?? Answer(req: "preview")
    }

    static let mini = PeerSpec(id: "mini", title: "mini", hosts: ["mini.local", "mini"], modelCode: "Mac16,10"), air = PeerSpec(id: "air", title: "Air", hosts: ["air.local"], syncChats: false)
    static var ready: SettingsPreview {
        var c = Config(macID: "pro", macTitle: "Pro"); c.peers = [mini, air]; c.accountNames = ["claude/a": "Studio", "codex/a": "Work"]; c.libraryRootID = "unas"; c.setupDone = true
        c.proxy.enabled = true; c.proxy.kind = "wireguard"; c.proxy.secretFile = "surfshark-uk.conf"; c.extraClaudeConfigDirs = ["/Users/me/.claude-studio"]
        let change = SetupChange(id: "s_1", at: Date().addingTimeInterval(-3000), by: "claude", person: false, run: nil, what: "setup", fields: [.init("history.every_h", before: 6, after: 12)], undo: "MacAgentHelper setup undo s_1")
        let undone = SetupChange(id: "s_0", at: Date().addingTimeInterval(-90000), by: "codex", person: false, run: nil, what: "setup", fields: [.init("awake.mode", before: "auto", after: "on")], undone: true)
        let new = Prices(checkedAt: Date().addingTimeInterval(-20000), changed: 0, waiting: [.init(id: "p1", provider: .claude, name: "Claude Example 9", now: PriceSaid.words(ModelPrice(from: Day("2026-10-01")!, rates: TokenRates(4, 20), source: "", checked: Day("2026-10-01")!)), new: PriceSaid.words(ModelPrice(from: Day("2026-12-20")!, rates: TokenRates(14, 70), source: "", checked: Day("2026-12-20")!)), source: "Two public price lists", from: PriceSaid.day(ModelPrice(from: Day("2026-12-20")!, rates: TokenRates(14, 70), source: "", checked: Day("2026-12-20")!)), hasBegun: true), .init(id: "p2", provider: .codex, name: "Codex Example 9", now: PriceSaid.words(ModelPrice(from: Day("2026-10-01")!, rates: TokenRates(4, 20), source: "", checked: Day("2026-10-01")!)), new: PriceSaid.words(ModelPrice(from: Day("2027-01-15")!, rates: TokenRates(14, 70), source: "", checked: Day("2027-01-15")!)), source: "Two public price lists", from: PriceSaid.day(ModelPrice(from: Day("2027-01-15")!, rates: TokenRates(14, 70), source: "", checked: Day("2027-01-15")!)))])
        return SettingsPreview(taught: Taught(madeUp: pieces(first: false), copies: true), config: c, report: report(c, level: .today, changes: [change, undone]), prices: new, live: ["history": history, "history/cleared": cleared([]), "history/clear": Wire.value(clearing()), "history/move": Wire.value(moving()), "awake": awake, "vpn-state": vpn, "mailbox": mailbox(.ready), "carry": carry(.sending)].merging(fleetReports) { $1 })
    }
    /// Codex, Grok Build and GitHub Copilot hidden (accounts.shown).
    static var hiding: SettingsPreview { var p = ready; p.config?.hiddenProviders = ["codex", "grok", "copilot"]; p.report = report(p.config!, level: .today); return p }
    static var first: SettingsPreview {
        let c = Config(macID: "pro", macTitle: "Pro")
        return SettingsPreview(taught: Taught(madeUp: pieces(first: true)), login: .off, alerts: .notAsked, config: c, report: report(c, level: .tasks), found: [mini, air], live: ["vpn-state": noVPN, "mailbox": mailbox(.off, macs: false), "carry": carry(.off, macs: false)])
    }
    /// A Mac that had the app before there were levels: its agents may do what they could until now.
    static var upgraded: SettingsPreview { var p = first; p.found = nil; p.report = report(Config(macID: "pro", macTitle: "Pro"), level: .today); return p }
    /// The app is on all three Macs now, and nothing is chosen yet.
    static var three: SettingsPreview {
        var p = first, c = Config(macID: "pro", macTitle: "Pro"); c.peers = [mini, air]; p.config = c; p.found = nil; p.report = report(c, level: .tasks)
        return p
    }
    /// What the other two say of themselves.
    static func far(_ on: [String] = ["mini", "air"]) -> [String: SetupReport] {
        Dictionary(uniqueKeysWithValues: on.map { id in
            var r = report(Config(macID: id, macTitle: id), level: .tasks); r.mac = id
            if let i = r.fields.firstIndex(where: { $0.id == "history.place" }) { r.fields[i].choices = (id == "mini" ? [SetupChoice("/Volumes/Archive/AgentHelper", "New folder on UNAS", note: "network, 11.2 TB free"), SetupChoice("/Volumes/Archive/AgentHistory", "New folder on Archive", note: "external, 1.5 TB free")] : []) + [SetupChoice("/Users/me/Library/AgentHelper/AgentHistory", "This Mac, AgentHistory", note: "Same disk as your chats")] }
            return (id, r)
        })
    }
    /// An agent half-way through.
    static var agent: SettingsPreview {
        var p = first, c = Config(macID: "pro", macTitle: "Pro"); c.peers = [mini]; c.libraryRootID = "unas"
        p.config = c; p.report = report(c, level: .manage, progress: SetupProgress(agent: "claude", run: nil, step: "Choosing where copies are kept", startedAt: Date().addingTimeInterval(-60), at: Date(), done: ["macs.others", "history.place"], left: [SetupNeed("vpn.file", "person", "Add your VPN provider’s file. It holds a key.", how: "The main window → VPN")]))
        return p
    }
    /// Finished by an agent, with one part the person chose.
    static var agentChose: SettingsPreview {
        var p = ready
        for i in p.report!.fields.indices {
            let id = p.report!.fields[i].id
            if ["drives.watch", "history.place", "history.every_h"].contains(id) { p.report!.fields[i].by = .agent; p.report!.fields[i].byName = "claude"; p.report!.fields[i].at = Date().addingTimeInterval(-86400) }
            if ["history.on", "setup.done"].contains(id) { p.report!.fields[i].by = .person; p.report!.fields[i].value = true }
        }
        return p
    }
    /// The same, with something that did not work.
    static var agentFailed: SettingsPreview {
        var p = agent; p.report?.progress?.failed = [SetupFailed("history.place", "/Volumes/Shuttle/AgentHelper", why: "“Shuttle” isn’t connected.")]; p.report?.progress?.done = ["macs.others"]; p.report?.progress?.finishedAt = Date(); return p
    }
    /// Codex may only run tasks here, so it asks for one yes.
    static var asked: SettingsPreview {
        var p = first; p.report?.asked = SetupRequest(by: "codex", run: nil, fields: [.init("history.on", before: false, after: true), .init("history.place", before: nil, after: "/Volumes/Shuttle/AgentHelper"), .init("history.every_h", before: 6, after: 24)], same: [], each: true); return p
    }
    /// Notifications are wanted, and macOS does not let them through.
    static var silenced: SettingsPreview { var p = ready; p.alerts = .off; p.access = NoticeAccess(isAllowed: false); return p }
    /// Chats are shared with the mini, and no folder was chosen for them.
    static var sharing: SettingsPreview { var p = shares(["mini"]); p.config?.libraryRootID = nil; return p }
    /// Sharing is on, for these Macs.
    static func shares(_ ids: Set<String>) -> SettingsPreview {
        var p = ready
        func put(_ id: String, _ v: JSONValue) { if let i = p.report?.fields.firstIndex(where: { $0.id == id }) { p.report!.fields[i].value = v; p.report!.fields[i].by = .person; p.report!.fields[i].at = Date().addingTimeInterval(-86400) } }
        put(SettingsStore.sharing, true); put(SettingsStore.others, .array((p.config?.peers ?? []).map { SettingsStore.entry($0, copies: ids.contains($0.id)) })); return p
    }
    static func pieces(first: Bool) -> [AgentPiece] {
        let home = URL(filePath: "/Users/me")
        func piece(_ k: AgentPiece.Kind, _ t: [Provider], _ path: String, _ s: AgentPiece.State) -> AgentPiece { AgentPiece(kind: k, tools: t, text: "For Mac load, usage limits, disk space, drives or keeping awake during long jobs, start with `MacAgentHelper show`.", place: home.appending(path: path), target: home.appending(path: path), state: first ? .missing : s) }
        return [piece(.skill, [.claude], ".claude/skills/check", .installed), piece(.skill, [.codex], ".codex/skills/check", .old), piece(.rulesLine, [.claude, .codex], "notes/AGENTS.md", .installed), piece(.codexRules, [.codex], ".codex/rules/MacAgentHelper.rules", .missing), piece(.startHook, [.codex], ".codex/hooks.json", .missing)]
    }
    static func report(_ c: Config, level: AgentAccess, progress: SetupProgress? = nil, changes: [SetupChange] = []) -> SetupReport {
        let used = c.libraryRootID != nil
        func value(_ s: SetupSpec) -> JSONValue? {
            switch s.id {
            case "macs.name": .string(c.macTitle)
            case "macs.others": .array(c.peers.map { .object(["id": .string($0.id), "title": .string($0.title), "shareChats": .bool($0.syncChats)]) })
            case "history.place": c.libraryRootID.map(JSONValue.string)
            case "vpn.on": .bool(c.proxy.enabled)
            case "vpn.kind": .string(c.proxy.kind)
            case "vpn.file": c.proxy.secretFile.map(JSONValue.string)
            case "access.level": .string(level.rawValue)
            case "notify.on": .bool(used)
            case "accounts.shown": .array(Provider.allCases.filter { !(c.hiddenProviders ?? []).contains($0.rawValue) }.map { .string($0.rawValue) })
            default: s.fallback
            }
        }
        func choices(_ s: SetupSpec) -> [SetupChoice]? {
            switch s.id {
            case "drives.watch": (s.choices ?? []) + [.init("d1", "Work SSD", note: "external, 424 GB free"), .init("net:unas/drive", "UNAS", note: "network, 11.2 TB free")]
            case "history.place": used ? [.init("unas", "UNAS", note: "network, /Volumes/Archive/AgentHelper"), .init("ssd", "Work SSD", note: "external, /Volumes/Shuttle/AgentHelper")] : [.init("/Volumes/Archive/AgentHelper", "New folder on UNAS", note: "network, 11.2 TB free"), .init("/Volumes/Shuttle/AgentHelper", "New folder on Work SSD", note: "external, 424 GB free"), .init("/Users/me/Library/AgentHelper/AgentHistory", "This Mac, AgentHistory", note: "Same disk as your chats")]
            case "notify.target": (s.choices ?? []) + c.peers.map { .init(.string($0.id), $0.title) }
            default: s.choices
            }
        }
        let fields = SetupFields.all.map { s in SetupField(s, value: value(s), choices: choices(s), by: .default, byName: nil, at: nil, level: s.level.rawValue, mayChange: true, missing: []) }
        var r = SetupReport(mac: "pro", title: c.macTitle, access: .init(level, by: .default, byName: nil, at: nil), fields: fields, left: progress?.left ?? [], next: nil, progress: progress, changes: changes)
        let now = Date(); r.chats = ["pro": ChatsFound(count: 412, oldest: now.addingTimeInterval(-29 * 86400)), "mini": ChatsFound(count: 96, oldest: now.addingTimeInterval(-61 * 86400))]; return r.inWords()
    }

    /// The notes in iCloud Drive: one has come, one waits for the two Macs to meet.
    static func mailbox(_ s: MailboxReport.State, macs: Bool = true) -> JSONValue {
        let seen = MailSeen(note: MailNote(at: Date().addingTimeInterval(-900)), arrived: Date().addingTimeInterval(-600))
        return Wire.value(MailboxReport(on: s != .off, state: s, everyMac: true, wrote: s == .off ? nil : Date().addingTimeInterval(-300), macs: !macs ? [] : [.init(id: "mini", title: "mini", state: s == .ready ? .ready : .waiting, seen: s == .ready ? seen : nil), .init(id: "air", title: "Air", state: .needsKey, seen: nil)]))
    }
    /// Saved chats on their way home through the mini.
    static func carry(_ s: CarryState, _ wait: CarryWait? = nil, macs: Bool = true) -> JSONValue {
        var plan = CarryPlan(), st = CarryStatus(); plan.on = s != .off; plan.through = s == .off ? nil : "mini"
        if s == .sending { st.progress = CarryProgress(files: 412, ofFiles: 960, bytes: 1_300_000_000, ofBytes: 3_100_000_000) }
        let mini = CarryMac(id: "mini", title: "mini"), guest = CarryGuest(id: "air", title: "Air", on: true, lastAt: Date().addingTimeInterval(-5400), placed: CarryCount(files: 212, bytes: 640_000_000))
        return Wire.value(CarryReport(mac: "pro", plan: plan, state: s, text: "", through: s == .off ? nil : mini, choices: macs ? [mini, CarryMac(id: "air", title: "Air")] : [], waitingFor: wait.map { HistoryWait($0.rawValue, "") }, status: st, guests: s == .off ? [] : [guest]))
    }
    /// Nobody has added a file yet.
    static var noVPN: JSONValue {
        guard case .object(var v) = vpn, case .object(var c)? = v["choices"], case .array(let apps)? = c["apps"] else { return .null }
        c["active"] = false; c["sites"] = .array([]); c["apps"] = .array(apps.map { a in guard case .object(var o) = a else { return a }; o["through"] = false; o["state"] = "off"; return .object(o) })
        for (k, x) in ["on": false, "proven": false, "state": "not_set_up", "word": "Not set up", "note": "", "exit": .null, "file": .null, "by": "chosen", "traffic": .null, "choices": .object(c)] as [String: JSONValue] { v[k] = x }
        return .object(v)
    }
    /// On, and macOS has not yet been told that browsers may ask.
    static var asksVPN: SettingsPreview {
        var p = ready; guard case .object(var v)? = p.live["vpn-state"], case .object(var c)? = v["choices"] else { return p }
        c["setting"] = "ask"; v["choices"] = .object(c); p.live["vpn-state"] = .object(v); return p
    }

    private static func ago(_ minutes: Double) -> JSONValue { Wire.value(Date().addingTimeInterval(-minutes * 60)) }
    static var history: JSONValue {
        func kind(_ p: String, _ k: String, _ t: String, _ n: Double) -> JSONValue { ["provider": .string(p), "kind": .string(k), "title": .string(t), "can": true, "kept": true, "found": .number(n)] }
        return ["on": true, "paused": false, "state": "checked", "message": "6630 files saved.", "kinds": [kind("claude", "chats", "Chats", 4812), kind("claude", "subagents", "Subagents", 960), kind("codex", "chats", "Chats", 1730), kind("antigravity", "chats", "Chats", 88)],
            "counts": ["items": 6630, "versions": 7012, "waiting": 0, "uncopied": 3, "gone": 41, "bytes": 24_000_000_000], "lastChecked": ago(170), "next": ago(-190), "leftOut": [["why": "private", "text": "Skipped 2 files that may contain private details.", "count": 2]], "earlier": "Chats saved earlier stay in “Archive”."]
    }
    /// What was cleared: some to put back, some on their way out.
    static func cleared(_ l: [ClearedHistory]) -> JSONValue { ["cleared": Wire.value(l), "records": .array([])] }
    static var held: [ClearedHistory] {
        let now = Date(); return [ClearedHistory(id: "x_2", place: "unas", title: "UNAS", at: now.addingTimeInterval(-86400), until: now.addingTimeInterval(29 * 86400), state: "held", chats: 41, files: 96, bytes: 1_200_000_000), ClearedHistory(id: "x_1", place: "unas", title: "UNAS", at: now.addingTimeInterval(-31 * 86400), until: now, state: "deleting", chats: 7, files: 9, bytes: 88_000_000)]
    }
    static func clearing(lastOnes: Bool = false) -> ClearPlan {
        var c = ClearChoice(); c.lastOnes = lastOnes; var p = ClearPlan(place: "unas", title: "UNAS", choice: c); p.goes.chats = 1204; p.goes.files = 3310; p.goes.bytes = 9_400_000_000; p.from = Date().addingTimeInterval(-300 * 86400); p.to = Date().addingTimeInterval(-90 * 86400)
        p.last.chats = 41; p.last.files = 60; p.last.bytes = 310_000_000; p.mark = "m"; return p
    }
    static func moving(_ problem: String? = nil) -> KeptMovePlan {
        var p = KeptMovePlan(from: "/Volumes/Archive/AgentHelper", to: "/Volumes/Shuttle/AgentHelper", fromTitle: "UNAS", toTitle: "Work SSD"); p.files = 6630; p.bytes = 24_000_000_000; p.free = problem == "full" ? 16_000_000_000 : 424_000_000_000; p.keepFree = 15_000_000_000; p.seconds = 760; p.problem = problem; p.others = problem == nil ? ["mini"] : []; return p
    }
    /// The copies are on their way to another folder, and some old ones are about to go.
    static var changing: SettingsPreview {
        var p = ready; guard case .object(var h)? = p.live["history"] else { return p }
        h["state"] = "moving"; h["message"] = "Changing folder · 1,204 of 6,630 checked."; h["move"] = ["id": "m_1", "from": "unas", "to": "ssd", "done": 1204, "of": 6630, "message": "Changing folder · 1,204 of 6,630 checked."]
        h["expiry"] = ["days": 90, "count": 41, "from": ago(-1500), "due": 12, "bytes": 2_100_000_000]; p.live["history"] = .object(h); return p
    }
    static var awake: JSONValue {
        let ssd: JSONValue = ["id": "drive:d1", "kind": "drive", "title": "Work SSD", "match": "yes"], power: JSONValue = ["id": "power:ac", "kind": "power", "title": "On mains power", "match": "yes"], screen: JSONValue = ["id": "screen:external", "kind": "screen", "title": "External screen", "match": "no"]
        let work: JSONValue = ["kind": "agent", "tool": "codex", "since": ago(105), "busy": true]
        let slept: JSONValue = [
            ["id": "sleep_2", "at": ago(82), "until": ago(64), "why": "lid", "work": [work], "held": true, "mains": false, "percent": 57],
            ["id": "sleep_1", "at": ago(720), "until": ago(270), "why": "idle", "work": [], "held": false, "mains": true, "percent": 100]
        ]
        let settings: JSONValue = ["display": false, "battery": 20, "low_power": true, "notify": false, "duration": 3600, "shortcuts": [:], "drives": ["d1"],
            "after": 600, "answer": 3600, "quiet": 14400, "commands": true, "remote": true, "builds": true, "strong": true, "mains_only": false, "disks": false]
        return ["at": ago(0), "changes": [], "state": "active", "word": "3 reasons", "mac": true, "display": false, "mode": "auto", "rulesPaused": false, "hasBattery": true,
            "slept": slept, "screen": ["want": "off", "on": false, "off_after": 600], "lid": ["closed": false, "display": false, "disabled": false, "needs": "administrator"],
            "reasons": [["id": "auto", "kind": "automatic", "title": "Codex working", "said": Wire.value(Said("awake.work.agents", .text("Codex"))), "by": "codex", "proof": "process", "quoted": false, "display": false, "state": "active", "can": ["pause"]], ["id": "h_1", "kind": "request", "title": "iOS build", "by": "claude", "proof": "claimed", "quoted": true, "display": false, "until": ago(-75), "state": "active", "can": ["extend", "end"]], ["id": "r_1", "kind": "rule", "title": "Backup drive", "by": "owner", "proof": "owner", "quoted": true, "display": false, "state": "active", "can": ["pause"]]],
            "others": [["id": "833/display", "name": "Music", "pid": 833, "display": false]],
            "rules": [["id": "r_1", "name": "Backup drive", "when": [ssd, power], "state": "active", "by": "owner", "at": ago(900)], ["id": "r_2", "name": "Desk", "when": [screen], "display": true, "state": "waiting", "by": "owner", "at": ago(800)]],
            "settings": settings, "drives": [["id": "d1", "title": "Work SSD", "state": "on"]],
            "choices": [["id": "drive:d1", "kind": "drive", "title": "Work SSD", "now": "yes"], ["id": "agent:any", "kind": "agent", "title": "Any agent working", "now": "yes"], ["id": "power:ac", "kind": "power", "title": "On mains power", "now": "yes"], ["id": "net:", "kind": "network", "title": "One Wi-Fi network", "now": "unknown", "asks": "location"]]]
    }
    /// Only Claude goes through, which is what most people want of it.
    private static var choices: JSONValue {
        func one(_ id: String, _ t: String, _ kind: String, _ on: Bool, _ path: String?, command: Bool = false, _ state: String = "off") -> JSONValue { ["id": .string(id), "title": .string(t), "kind": .string(kind), "through": .bool(on), "start": command ? "command" : "app", "path": path.map(JSONValue.string) ?? .null, "state": .string(state), "last": state == "through" ? ["vendor": "anthropic", "route": "vpn", "at": ago(4), "count": 14, "bytes": 51234] : .null] }
        return ["active": true, "setting": "ready", "more": 12, "sites": [["id": "claude.ai", "through": true], ["id": "claude.com", "through": true], ["id": "anthropic.com", "through": true]],
                "apps": [one("claude", "Claude Code", "agent", true, nil, command: true, "through"), one("claude-app", "Claude app", "agent", true, nil, "through"), one("codex", "Codex", "agent", false, nil, command: true), one("com.apple.Safari", "Safari", "browser", true, "/System/Cryptexes/App/System/Applications/Safari.app", "waiting")]]
    }
    static var vpn: JSONValue {
        func app(_ id: String, _ t: String, _ chosen: Bool, _ state: String, _ covers: String, may: Bool = true, last: JSONValue = .null) -> JSONValue { ["id": .string(id), "title": .string(t), "mayChoose": .bool(may), "chosen": .bool(chosen), "state": .string(state), "covers": .string(covers), "leaves": "Sessions that were already open.", "source": "https://example.com", "last": last] }
        return ["on": true, "proven": true, "traffic": ["now": "vpn", "text": "Through the VPN"], "listening": true, "checks": [], "state": "on", "scope": "Covers Codex and Claude Code only.", "word": "On", "note": "United States · 192.0.2.8 · 14:05", "by": "chosen", "ifDown": "stop", "file": ["provider": "Surfshark", "code": "US", "country": "United States"], "choices": choices,
            "apps": [app("codex", "Codex", true, "through", "Codex started with the VPN, and the commands it runs.", last: ["vendor": "openai", "route": "vpn", "at": ago(4), "count": 14, "bytes": 51234]), app("claude", "Claude Code", true, "waiting", "Claude Code started with the VPN, and the commands it runs."), app("t3", "T3 Code", false, "off", "Agents that T3 Code starts on this Mac."), app("claude-app", "Claude app", false, "off", "Through the macOS proxy setting.", may: false)],
            "vendors": [["id": "openai", "title": "OpenAI", "chosen": true], ["id": "anthropic", "title": "Anthropic", "chosen": true], ["id": "google", "title": "Google", "chosen": false]],
            "exit": ["address": "192.0.2.8", "country": "United States", "code": "US", "at": ago(3), "same": false], "engine": ["state": "ready", "name": "WireGuard engine"],
            "terms": ["text": "A VPN does not change the makers’ rules on supported countries and accounts.", "links": [["title": "OpenAI countries", "url": "https://example.com/openai"], ["title": "Anthropic countries", "url": "https://example.com/anthropic"]]]]
    }
}
extension JSONValue: ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral {
    public init(dictionaryLiteral e: (String, JSONValue)...) { self = .object(Dictionary(e) { $1 }) }
    public init(arrayLiteral e: JSONValue...) { self = .array(e) }
}
