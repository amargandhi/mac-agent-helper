import Foundation
import HelperCore

/// `awake` and `awake-set`. PowerKit decides and holds. This says who asks, turns the request into one act, and puts the answer in words.
extension Router {
    private func keeper() throws -> AwakeService { guard let a = s.power as? AwakeService else { throw Failure(.failed, "This helper cannot keep sessions and rules. Nothing was done.", fix: "Install the current version.") }; return a }

    func awake(_ args: Args) async throws -> Answer {
        if let k = args.keys.sorted().first(where: { !["choices", "have", "sleeps", "find", "folder", "on"].contains($0) }) { throw Failure(.usage, "\(Say.quote(k, max: 30)) does not go with awake.", fix: "MacAgentHelper awake --help") }
        let k = try keeper()
        if args["folder"] != nil {
            let f = try args.exact("folder"); guard f.hasPrefix("/") else { throw Failure(.usage, "Give the full path of a folder.") }
            // A drive that does not answer costs this one question a few seconds, and nobody else anything.
            guard Self.asking.begin(f) else { throw Failure(.notMet, "That folder has not answered the last question yet.", fix: "Check the drive, or choose a timer.") }
            let found: [AwakeChoice]?
            do { found = try await within(4, on: Lanes.look) { defer { Self.asking.end(f) }; var dir: ObjCBool = false; guard FileManager.default.fileExists(atPath: f, isDirectory: &dir), dir.boolValue else { return nil }; return await k.transfers(in: URL(fileURLWithPath: f, isDirectory: true)) } } catch is DeadlinePassed { throw Failure(.notMet, "That folder did not answer in time.", fix: "Check the drive, or choose a timer.") }
            guard let found else { throw Failure(.notFound, "That folder was not found.", fix: "Give the full path of a folder.") }
            return Self.list(found, "No copy or download there reports its progress to macOS. Choose a timer.")
        }
        await hub.feedAwake()
        if let q = try args.text("find", max: 80) { return Self.list(await k.processes(named: q), "No running process matches \(Say.quote(q)).") }
        // Who has the list already gets it again only when it changed. A page asks every few seconds, and the list is most of the answer.
        let have = try args.text("have", max: 40), wants = try args.flag("choices") == true
        if have != nil, !wants { throw Failure(.usage, "have goes with choices.", fix: "MacAgentHelper awake --help") }
        var r = await k.report(); let list = wants ? await k.choices(fresh: have == nil) : nil; r.choicesMark = list.map(AwakeChoice.mark)
        let choices = r.choicesMark == have ? nil : list; r.choices = choices
        let sleeps = try args.flag("sleeps") == true
        let lines = sleeps ? Say.sleeps(r) : choices.map { $0.map(Self.line) } ?? Say.keeping(r)
        let bad = r.state == .unknown || r.problem != nil || r.others == nil
        return Answer(req: "", outcome: bad ? .partial : .complete, text: Say.fit(lines, tokens: choices == nil && !sleeps ? 500 : 900, more: "Use --json for all of it."), facts: [Fact(what: "awake", id: hub.macID, state: .live, health: r.problem == nil ? .ok : .warning, ageSeconds: 0, src: "macos", values: ["state": .string(r.state.rawValue), "mode": .string(r.mode.rawValue), "reasons": .number(Double(r.reasons.filter { $0.state == .active }.count))])], data: Wire.value(r))
    }
    private static let asking = InFlight()
    private static func line(_ c: AwakeChoice) -> String { "\(c.id)  \(Say.quote(c.title, max: 60)), \(["yes": "matches now", "no": "does not match now"][c.now.rawValue] ?? "not known now")" + (c.note.map { ". " + Text.safe($0, max: 120) } ?? "") }
    private static func list(_ c: [AwakeChoice], _ none: String) -> Answer { Answer(req: "", text: c.isEmpty ? none : Say.fit(c.map(line), tokens: 600, more: "Use --json for all of it."), data: Wire.value(c)) }

    func awakeSet(_ id: String, _ args: Args, _ who: Who, _ title: String) async throws -> Answer {
        let k = try keeper(), action = try args.need("action", max: 20), target = try args.text("id", max: 40)
        guard let holder = who.holder ?? (action == "start" ? nil : who.key) else { throw Self.unknownRun(title) }
        // An id from another Mac goes there, as release does.
        if let t = target, !who.stays, !["auto", "timer", "rules"].contains(t), await hub.awake.value?.report.map({ r in r.reasons.contains { $0.id == t } || r.rules.contains { $0.id == t } || r.changes.contains { $0.id == t } }) != true, let m = try Self.onlyOne(await hub.farAwake(t), t) { return try await forward(id, "awake-set", args, who, to: m) }
        await hub.feedAwake()
        var may = who.owner; if !may { may = try await hub.setupStore.access() >= .manage }
        let done = try await k.act(try Self.act(action, args), by: AwakeWho(key: holder, by: who.agent, proof: who.proof, person: who.owner, manage: may, pid: who.agentPid))
        await hub.refreshConfig(); await hub.refreshAwake()
        var now = await hub.awake.value?.report; if now == nil { now = await k.report() }; let r = now!
        if let w = Self.told[action] { await hub.log("hold", "\(Say.tool(who.agent))\(who.viaPeer.map { " on \($0)" } ?? "") \(w) on \(title).", said: Said("event.awake.changed", Say.doer(who.owner ? "owner" : who.agent))) }
        var data: [String: JSONValue] = ["awake": Wire.value(r)]; data["id"] = done.id.map(JSONValue.string); data["change"] = done.change.map(JSONValue.string); data["undid"] = done.undid.map(JSONValue.string)
        let next = action == "start" ? done.id.map { "MacAgentHelper awake end \($0)" } : done.change.map { "MacAgentHelper awake undo \($0)" }
        return Answer(req: id, outcome: done.partial || r.problem != nil ? .partial : .complete, text: "\(title): \(done.text)" + (done.id.map { ["start", "rule-add"].contains(action) ? " Id \($0)." : "" } ?? "") + (r.problem.map { done.text.contains($0) ? "" : " " + Text.safe($0, max: 200) } ?? ""), data: .object(data), next: next.map { [$0] } ?? [])
    }
    /// For the list of what happened: never a name or a reason somebody wrote.
    private static let told = ["saver": "started the screen saver", "lock": "locked the screen", "start": "started a Keep awake session", "edit": "changed a Keep awake session", "extend": "extended a Keep awake session", "end": "ended a Keep awake session", "pause": "paused Keep awake", "resume": "resumed Keep awake", "mode": "changed the Keep awake mode",
                               "rule-add": "added a Keep awake rule", "rule-edit": "changed a Keep awake rule", "rule-remove": "removed a Keep awake rule", "set": "changed a Keep awake setting", "shortcut": "changed a Keep awake shortcut", "undo": "undid a Keep awake change"]
    /// What each action takes. Anything else is refused, so a wrong word is never quietly ignored.
    private static let time: Set = ["for_s", "until", "until_local", "indefinite", "while", "preset", "reason", "display"]
    private static let takes: [String: Set<String>] = ["saver": [], "lock": [], "start": time, "edit": time.union(["id"]), "extend": ["id", "for_s"], "end": ["id"], "pause": ["id"], "resume": ["id"], "mode": ["mode"], "rule-add": ["name", "when", "display"], "rule-edit": ["id", "name", "when", "display"], "rule-remove": ["id"], "set": ["name", "value"], "shortcut": ["name", "value"], "toggle": ["what"], "undo": ["id"]]

    /// 11:00 means eleven o’clock where the Mac is, not where the question was asked.
    static func localTime(_ a: Args, now: Date = Date(), calendar: Calendar = .current) throws -> Date? {
        guard let t = try a.text("until_local", max: 5) else { return nil }; guard a["until"] == nil else { throw Failure(.usage, "Give one end time. Nothing was started.") }
        let p = t.split(separator: ":"); guard t.count == 5, p.count == 2, let h = Int(p[0]), let m = Int(p[1]), (0..<24).contains(h), (0..<60).contains(m), let d = calendar.nextDate(after: now, matching: DateComponents(hour: h, minute: m, second: 0), matchingPolicy: .nextTime) else { throw Failure(.usage, "until_local is a time such as 23:30. Nothing was started.") }
        return d
    }
    static func act(_ action: String, _ a: Args) throws -> AwakeAct {
        guard let known = takes[action] else { throw Failure(.usage, "There is no Keep awake action called \(Say.quote(action, max: 30)). Nothing was done.", fix: "MacAgentHelper awake --help") }
        if let k = a.keys.sorted().first(where: { !known.contains($0) && !["action", "on"].contains($0) }) { throw Failure(.usage, "\(Say.quote(k, max: 30)) does not go with \(action). Nothing was done.", fix: "MacAgentHelper awake --help") }
        func display() throws -> AwakeStart.Display? { a["display"] == nil ? nil : try a.flag("display").map { $0 ? .on : .off } ?? .asSet }
        func start() throws -> AwakeStart {
            var s = AwakeStart(); s.seconds = try a.num("for_s"); s.until = try a.date("until") ?? Self.localTime(a); s.indefinite = try a.flag("indefinite") ?? false; s.condition = a["while"] == nil ? nil : try a.need("while", max: 300); s.preset = try a.flag("preset") ?? false
            s.reason = a["reason"] == nil || a["reason"] == .null ? nil : try a.whole("reason", most: 80, "Nothing was changed."); s.display = try display(); return s
        }
        func when() throws -> [String]? { try a.list("when") }
        switch action {
        case "saver": return .saver
        case "lock": return .lock
        case "start": return .start(try start())
        case "edit": return .edit(try a.need("id", max: 40), try start())
        case "extend": guard let n = try a.num("for_s") else { throw Failure(.usage, "Say how much longer. Nothing was changed.", fix: "MacAgentHelper awake extend ID --for 30m") }; return .extend(try a.need("id", max: 40), seconds: n)
        case "end": return .end(try a.need("id", max: 40))
        case "pause": return .pause(try a.need("id", max: 40))
        case "resume": return .resume(try a.need("id", max: 40))
        case "mode": guard let m = AwakeMode(rawValue: try a.need("mode")) else { throw Failure(.usage, "mode is auto, on or off. Nothing was changed.") }; return .mode(m)
        case "rule-add": return .ruleAdd(name: try a.need("name", max: 60), when: try when() ?? [], display: try a.flag("display"))
        case "rule-edit": guard a["name"] != nil || a["when"] != nil || a["display"] != nil else { throw Failure(.usage, "Say what to change. Nothing was changed.") }; return .ruleEdit(try a.need("id", max: 40), name: try a.text("name", max: 60), when: try when(), display: try display())
        case "rule-remove": return .ruleRemove(try a.need("id", max: 40))
        case "set": guard let v = a["value"] else { throw Failure(.usage, "value is missing. Nothing was changed.") }; return .set(try a.need("name", max: 20).replacingOccurrences(of: "-", with: "_"), v)
        case "shortcut": guard a["value"] != nil else { throw Failure(.usage, "value is missing. Use none to clear it. Nothing was changed.") }; let v = try a.text("value", max: 40); return .shortcut(try a.need("name", max: 20), v == "none" ? nil : v)
        case "toggle": return .toggle(try a.need("what", max: 20))
        default: return .undo(try a.changeID("MacAgentHelper awake"))
        }
    }
}

extension Hub {
    /// Tells PowerKit what the rest of the helper has read. Old readings go with their time, so they are never taken for fresh ones.
    func feedAwake() async {
        guard maintenance.needsFeed else { return }
        let scan = awakeScan.value, working = scan.map { Set($0.runs.filter(\.needsTheMac).map(\.tool)) }
        var work = scan?.work ?? []
        if let scan, let at = awakeScan.at {
            let waiting = Set(scan.runs.filter { $0.load?.waiting == true }.map(\.tool))
            work += waiting.sorted().map { AwakeWork(kind: .answer, tool: $0, since: at) }
        }
        var jobs: [AwakeFeed.Job] = []; if isMovingAny { jobs.append(.init(id: "move", title: "Moving files")) }; if running("backup") { jobs.append(.init(id: "backup", title: "Saving chats")) }; if running("sync") { jobs.append(.init(id: "sync", title: "Sync")) }
        var names = driveNames; for d in everyDrive { names[d.id] = d.label ?? d.name }
        var feed = AwakeFeed(working: working, readAt: awakeScan.at, drives: drives.at == nil || drives.why != nil ? nil : everyDrive, drivesAt: drives.at, jobs: jobs, driveNames: names, work: work)
        feed.complete = scan?.complete ?? false; await maintenance.feed(feed)
    }
    /// Keeps the picture true the moment something starts, ends or stops matching, instead of at the next round.
    func followAwake() async {
        guard let changes = await maintenance.awakeChanges() else { return }
        for await _ in changes { if Task.isCancelled { return }; await refreshAwake() }
    }
    func farAwake(_ id: String) -> [String] { (peers.value ?? []).filter { m in m.awake?.report.map { r in r.reasons.contains { $0.id == id } || r.rules.contains { $0.id == id } || r.changes.contains { $0.id == id } } == true }.map(\.id) }
}

extension Say {
    private static func title(_ r: AwakeReason) -> String { r.quoted ? quote(r.title) : r.title }
    private static func how(_ r: AwakeReason) -> String { (r.until.map { " until \(clock($0))" } ?? "") + (r.while.map { w in r.quoted ? " while \(quote(w.title, max: 60))" : "" } ?? "") }
    /// One line, for `now`. Nil from an older version.
    static func awake(_ r: AwakeReport) -> String {
        let on = r.reasons.filter { $0.state == .active }
        if r.mode == .off { return "Awake: turned off by the owner" + (r.reasons.isEmpty ? "" : ", so \(n(r.reasons.count, "request")) \(r.reasons.count == 1 ? "is" : "are") saved but not in force") + ". " + rest(r) }
        if let p = r.pause, r.reasons.contains(where: { $0.state == .limited }) { return "Awake: paused, \(p.word). \(p.clears)" + " " + rest(r) }
        if !on.isEmpty { return "Awake: " + (on.count == 1 ? title(on[0]) + how(on[0]) : "\(on.count) reasons, " + on.prefix(3).map(title).joined(separator: ", ")) + "." + (r.display ? " The display stays on too." : "") }
        if let o = r.others, !o.isEmpty { return "Awake: \(names(o)) is keeping it awake." }
        return r.state == .unknown ? "Awake: unknown. " + (r.problem ?? "") : "Awake: no hold. This Mac may sleep when idle."
    }
    /// What is true when we hold nothing.
    static func rest(_ r: AwakeReport) -> String { r.others.map { $0.isEmpty ? "This Mac may sleep." : "Another app keeps this Mac awake." } ?? "Whether another app keeps it awake is unknown." }
    /// Whether a listed hold really keeps the Mac awake. Nothing to add when it does, or when an older version did not say.
    static func force(_ h: Hold, _ r: AwakeReport?) -> String {
        guard let r else { return "" }; guard let x = r.reasons.first(where: { $0.id == h.id }) else { return " It is not confirmed." }
        return x.state == .active ? "" : " Not in force: \(state(x))."
    }
    private static func names(_ o: [AwakeOther]) -> String { Set(o.map(\.name)).sorted().prefix(4).map { quote($0, max: 40) }.joined(separator: ", ") }

    private static func keepingNow(_ r: AwakeReport) -> String {
        let on = r.reasons.filter { $0.state == .active }
        if r.mac {
            let names = on.map { x in let t = x.id == "always" ? "the Always setting" : title(x) + how(x); return t.hasPrefix("A ") ? "a " + t.dropFirst(2) : t }
            var by = names.isEmpty ? "Mac Agent Helper" : names.count > 3 ? "\(names.count) requests" : names.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
            if on.count == 1, let first = on.first, first.id == "auto", first.until == nil, first.said?.code == "awake.work.agents" || first.said == nil && first.title.hasSuffix(" working") {
                let seconds = r.settings.after, length: String
                if let h = Int(exactly: seconds / 3600) { length = n(h, "hour") }
                else if let m = Int(exactly: seconds / 60) { length = n(m, "minute") }
                else { length = "\(seconds.formatted()) seconds" }
                by += ", until \(length) after it ends"
            }
            let risks = (r.risks ?? []).compactMap { code -> String? in
                switch code {
                case "battery": r.settings.battery.map { "the battery falls to \($0)%" }
                case "battery_empty": "the battery runs out"
                case "lid_battery": "the lid is closed on battery"
                case "lid_mains": "the lid is closed without another display"
                case "heat": "it gets too hot"
                case "sleep_menu": "you choose Sleep"
                case "logout": "you log out"
                case "low_power": "Low Power Mode turns on"
                case "unplugged": "you unplug it"
                case "quiet": "a quiet command reaches its time limit"
                default: nil
                }
            }
            return "Awake: yes, by \(by)." + (risks.isEmpty ? "" : " It could still sleep if: " + risks.joined(separator: ", ") + ".")
        }
        if let o = r.others, !o.isEmpty {
            let other = o.count == 1 ? "another app" : "other apps"
            let ours = r.reasons.contains { $0.state == .unconfirmed } ? "Mac Agent Helper could not confirm its requests." : "Mac Agent Helper has no active requests."
            return "Awake: yes, by \(other) (\(names(o))). " + ours
        }
        if r.others == nil || r.state == .unknown || r.reasons.contains(where: { $0.state == .unconfirmed }) { return "Awake: unknown. Cannot tell right now whether this Mac is kept awake. Try again in a moment." }
        if r.mode == .off { return "Awake: no. Keep awake is off, so this Mac may sleep." }
        if let pause = r.pause { return "Awake: no. \(pause.word). \(pause.clears)" }
        if r.work?.isEmpty == true && r.reasons.isEmpty { return "Awake: no. Nothing is at work, so this Mac may sleep." }
        return "Awake: no. Nothing is keeping this Mac awake."
    }
    private static func job(_ w: AwakeWork, past: Bool) -> String {
        let agent = w.tool.map { tool($0) } ?? "an agent"
        switch w.kind {
        case .agent: return agent + (past ? " worked" : " working")
        case .answer: return agent + (past ? " waited for an answer" : " waiting for an answer")
        case .remote: return past ? "a command from another Mac ran" : "a command from another Mac"
        case .build: return past ? "a build ran" : "a build"
        case .command:
            let command = w.tool == nil ? "a command left running" : "a command \(agent) left running"
            return command + (past ? " ran" : "")
        }
    }
    private static func sleepLine(_ s: AwakeSlept) -> String {
        let when = clock(s.at) + (s.until.map { " to " + clock($0) } ?? "")
        guard let first = s.work.first else { return when + ", nothing was at work." }
        let more = s.work.count > 1 ? " " + "and \(n(s.work.count - 1, "other job")) ran" : ""
        let ran = s.ran.map { $0 >= 60 ? " " + "It kept running for \($0 >= 3600 ? n(Int($0 / 3600), "hour") + " " : "")\(n(Int($0) % 3600 / 60, "minute")) of that time with the screen off." : "" } ?? ""
        return when + ", while " + job(first, past: true) + more + ": " + s.why.rawValue + "." + ran
    }
    static func sleeps(_ r: AwakeReport) -> [String] {
        guard let list = r.slept else { return ["The sleep record is unavailable."] }
        return list.isEmpty ? ["No sleeps recorded."] : list.map(sleepLine)
    }

    /// `MacAgentHelper awake`.
    static func keeping(_ r: AwakeReport) -> [String] {
        let mode = ["auto": "Automatic", "on": "Always", "off": "Off"][r.mode.rawValue] ?? r.mode.rawValue
        var l = [keepingNow(r), "Keep awake: \(mode)." + (r.mode == .off ? " Requests are saved but do not keep this Mac awake." : r.mac ? " This Mac stays awake" + (r.display ? ", and so does its display." : ". The display may turn off.") : r.others?.isEmpty == false ? " Another app keeps this Mac awake." : r.others == nil ? "" : " This Mac may sleep.")]
        if let p = r.problem { l.append("Problem: " + Text.safe(p, max: 240)) }
        if let p = r.pause { l.append("Limit: \(p.word). \(p.clears)") }
        l += r.reasons.map { x in "  \(x.id)  \(title(x))\(how(x))" + (["session", "request"].contains(x.kind) ? ", \(x.proof == "claimed" ? "reported by" : "by") \(tool(x.by))" : "") + (x.display ? ", with the display" : "") + (x.state == .active ? "" : " · " + state(x)) }
        if let o = r.others { if !o.isEmpty { l.append("Other apps, which only they can end: " + names(o) + ".") } } else { l.append("Other apps: unknown.") }
        if !r.rules.isEmpty { l.append(r.rulesPaused ? "Rules, all paused:" : "Rules:"); l += r.rules.map { x in "  \(x.id)  \(quote(x.name)) when " + x.when.map { quote($0.title, max: 60) + ($0.match == .yes ? "" : $0.match == .no ? " (not now)" : " (not known: \(Text.safe($0.note ?? "no reading", max: 80)))") }.joined(separator: " and ") + " · \(x.state.rawValue)" } }
        let s = r.settings; l.append("Limits: " + (r.hasBattery ? s.mainsOnly ? "stops when unplugged" + ", " : s.battery.map { "stops at \($0)% on battery, " } ?? "no battery limit, " : "") + "too hot" + (s.lowPower ? ", Low Power Mode" : "") + ". Display: \(s.display ? "stays on" : "may turn off").")
        if let n = r.note, r.problem == nil, r.pause == nil, r.mode != .off { l.append(Text.safe(n, max: 240)) }
        if let s = r.screen {
            let off = switch s.offAfter { case nil: ""; case 0?: " macOS is set to leave it on."; case let t?: " " + "macOS turns it off after \(n(Int(t / 60), "minute")) of inactivity." }
            l.append("Screen: " + (s.want == .on ? "stays on while this Mac is kept awake." : s.want == .work ? "stays on while agents work, then may turn off." : "may turn off.") + " Agents go on working with it off." + (s.on ? "" : off))
        }
        if let work = r.work, !work.isEmpty {
            // Six commands from one Mac are one line, with each program once.
            var order: [String] = [], named: [String: [String]] = [:]
            for w in work { let j = job(w, past: false); if named[j] == nil { order.append(j) }; named[j, default: []] += w.name.map { [quote($0, max: 32)] } ?? [] }
            let words = order.map { j in let all = Array(Set(named[j] ?? [])).sorted(); return j + (all.isEmpty ? "" : " (" + all.prefix(6).joined(separator: ", ") + (all.count > 6 ? " " + "and \(all.count - 6) more" : "") + ")") }
            l.append("At work now: " + words.joined(separator: ", ") + ".")
        }
        if let last = r.slept?.first { l.append("Last sleep: " + sleepLine(last)) }
        return l
    }
    private static func state(_ x: AwakeReason) -> String { switch x.state { case .active: "active"; case .paused: "paused"; case .waiting: "not held: " + Text.safe(x.while?.note ?? "its condition is not known now", max: 100); case .limited: "stopped by a limit"; case .off: "saved, not in force"; case .unconfirmed: "macOS did not confirm it" } }
}
