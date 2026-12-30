import Foundation
import HelperCore

/// What a person or an agent asks for. The server has already checked who it is and whether they may do this kind of thing.
extension PowerEngine {
    static let agentLongest: TimeInterval = 4 * 3600, longest: TimeInterval = 7 * 86400
    private static let nothing = "Nothing was changed.", keptTimer = "s_timer"

    func carryOut(_ a: AwakeAct, _ who: AwakeWho) async throws -> AwakeDone {
        await refresh()
        switch a {
        case .saver, .lock:
            guard who.person else { throw Failure(.ownerOnly, "Only a person can start the screen saver or lock the screen. \(Self.nothing)") }
            guard watch.screenSession else { throw Failure(.notMet, "No one is signed in on this Mac's screen. Sign in first.") }
            if case .saver = a { try await watch.saver(); return AwakeDone("The screen saver started.") }
            try await watch.lockScreen(); return AwakeDone("The screen is locked.")
        case .start(let s): return try await start(s, who)
        case .edit(let id, let s): return try await edit(try mine(id, who), s, who)
        case .extend(let id, let secs): return try await extend(id, secs, who)
        case .end(let id): return try await end(id, who)
        case .pause(let id): return try await pause(id, true, who)
        case .resume(let id): return try await pause(id, false, who)
        case .mode(let m):
            guard m != .timed else { throw Failure(.usage, "Mode is auto, on or off. Use start for a set time. \(Self.nothing)") }
            // An earlier version's timer shows as Automatic with a timer beside it. Choosing a mode keeps the timer: only Off holds it back.
            let c = await config.value; var timer: AwakeLogic.Item?
            if c.awakeMode == .timed, let u = c.awakeUntil, u > clock() { if m == .auto { let p = last.pause; return AwakeDone("Automatic. The timer goes on until \(Self.time(u))." + (p.map { " Paused · \($0.word). \($0.clears)" } ?? ""), partial: p != nil) }; timer = AwakeLogic.Item(id: Self.keptTimer, isRequest: false, reason: "", by: "owner", who: "owner", proof: "owner", person: true, startedAt: clock(), until: u, boot: boot, runsOut: steady() + u.timeIntervalSince(clock())) }
            if let timer { try await put(timer) }
            let change = try await change("Set Keep awake to \(m == .auto ? "Automatic" : m == .on ? "Always" : "Off")", who, ["mode"]) { _, _ in } andThen: { try await self.changeMode(m, until: nil) }
            if m != .off, let p = last.pause { return AwakeDone("Set to \(m == .on ? "Always" : "Automatic"). Paused · \(p.word). \(p.clears)", change: change, partial: true) }
            return AwakeDone(m == .off ? "Off. \(last.reasons.isEmpty ? "This Mac may sleep." : "Requests are saved but do not keep this Mac awake.")" : m == .on ? "Always on." : "Keep awake is set to Automatic. This Mac stays awake during work and for \(Self.length(c.awake?.settings.after ?? AwakeSettings().after)) afterwards.", change: change)
        case .ruleAdd(let name, let when, let display): return try await addRule(name, when, display, who)
        case .ruleEdit(let id, let name, let when, let display):
            let old = try await rule(id, who), n = try name.map(Self.name) ?? old.name, w = try when.map(conditions) ?? old.when
            var new = old; new.name = n; new.when = w; if let display { new.display = display == .asSet ? nil : display == .on }; let put = new
            let change = try await change("Changed a rule", who, ["rule." + id]) { k, _ in if let i = k.rules.firstIndex(where: { $0.id == id }) { k.rules[i] = put } }
            return AwakeDone("Rule saved. " + (await ruleWords(id)), id: id, change: change)
        case .ruleRemove(let id):
            _ = try await rule(id, who)
            return AwakeDone("Rule removed.", id: id, change: try await change("Removed a rule", who, ["rule." + id]) { k, _ in k.rules.removeAll { $0.id == id } })
        case .set(let name, let v): return try await set(name, v, who)
        case .shortcut(let name, let keys): return try await shortcut(name, keys, who)
        case .toggle(let what): return try await toggle(what, who)
        case .undo(let id): return try await undo(id, who)
        }
    }

    // MARK: Sessions
    private func start(_ s: AwakeStart, _ who: AwakeWho) async throws -> AwakeDone {
        let kept = await config.value.awake ?? AwakeKept(), now = clock()
        if s.preset { guard s.seconds == nil, s.until == nil, !s.indefinite, s.condition == nil else { throw Self.choose } }
        if s.preset, let old = items.values.first(where: \.preset) {      // asked for again: its time starts afresh
            var i = try mine(old.id, who); lasting(oneClick(kept, who), from: now, &i); i.paused = false; try set(s.display, on: &i); return try await put(i, "")
        }
        guard items.values.filter({ !$0.isRequest }).count < 60 else { throw Failure(.limit, "There are already 60 sessions. Nothing was started.", fix: "MacAgentHelper awake") }
        var i = AwakeLogic.Item(id: Self.id("s_"), isRequest: false, reason: Text.safe(s.reason ?? "", max: 80), by: Text.safe(who.by, max: 40), who: who.key, proof: who.proof, person: who.person, startedAt: now, boot: boot)
        if let a = Self.agent(who.pid) { i.agentPid = a.0; i.agentStarted = a.1 }
        // The same caller asking again for the same reason renews its session.
        if !who.person, !i.reason.isEmpty, let old = items.values.first(where: { !$0.isRequest && $0.who == who.key && $0.reason == i.reason }) { i.id = old.id; i.startedAt = old.startedAt }
        if s.preset { i.preset = true; lasting(oneClick(kept, who), from: now, &i) }
        else { guard try time(s, who, on: &i) else { throw Failure(.usage, "Say how long: a time, an end, until stopped, or while something is so. Nothing was started.", fix: "MacAgentHelper awake start --for 1h") } }
        try set(s.display, on: &i); return try await put(i, "")
    }
    private static let choose = Failure(.usage, "Choose one: one click, a length of time, an end time, until stopped, or while something is so. \(nothing)")
    /// An agent gets four hours at most, whatever one click means to the owner.
    private func oneClick(_ k: AwakeKept, _ who: AwakeWho) -> Double { who.person ? k.settings.duration : min(k.settings.duration, Self.agentLongest) }
    /// A length of time, counted on a clock nobody can set.
    private func lasting(_ seconds: Double, from now: Date, _ i: inout AwakeLogic.Item) { i.until = now.addingTimeInterval(seconds); i.runsOut = steady() + seconds; i.capped = nil }
    /// False when it says nothing about time.
    private func time(_ s: AwakeStart, _ who: AwakeWho, on i: inout AwakeLogic.Item, click: Double? = nil) throws -> Bool {
        let said = [s.preset, s.seconds != nil, s.until != nil, s.indefinite, s.condition != nil].filter { $0 }.count, now = clock()
        guard said > 0 else { return false }
        guard said == 1 else { throw Self.choose }
        i.runsOut = nil; i.capped = nil; i.condition = nil; i.pid = nil; i.pidStarted = nil; i.jobFile = nil; i.until = nil; i.preset = false
        if s.preset, let click { lasting(click, from: now, &i); return true }
        if s.indefinite { guard who.person else { throw Failure(.limit, "Choose up to 4 hours. Nothing was started.", fix: "MacAgentHelper awake start --for 4h --reason <text>, then extend it.") }; return true }
        if let t = s.condition {
            let c = try resolve(t); i.condition = c.id
            if case .pid(let p) = c { guard case .running(let s) = ProcessLook.life(p) else { throw Failure(.notMet, "Process ended. Choose another. Nothing was started.") }; i.pid = p; i.pidStarted = s }
            if case .job(let j) = c, c.isOnce { guard let f = watch.file(ofJob: j) else { throw Failure(.notMet, "Can’t see this transfer. Choose a timer. Nothing was started.", fix: "MacAgentHelper awake transfers --folder PATH") }; i.jobFile = f }
            ask([c])
            let m = logic.match(c.id, reader.read(watch, inUse.union([c])), now: now, pidStarted: i.pidStarted, started: ProcessLook.life)
            guard m.match == .yes else { throw Failure(.notMet, "\(Self.quote(m.title)) \(m.match == .no ? "does not match now" : "is not known now. \(m.note ?? "")") Nothing was started.".replacingOccurrences(of: "match now Nothing", with: "match now. Nothing"), fix: "Add a rule to wait for it.") }
            if !who.person { lasting(Self.agentLongest, from: now, &i) }; return true
        }
        let end = s.until ?? now.addingTimeInterval(s.seconds!)
        guard end > now.addingTimeInterval(1) else { throw Failure(.usage, "Choose a later time. Nothing was started.") }
        try within(end, who, from: now); i.until = end
        if let n = s.seconds { i.runsOut = steady() + n } else { i.capped = steady() + (who.person ? Self.longest : Self.agentLongest) }      // an end time stays that time, but never becomes more than somebody may have
        return true
    }
    private func within(_ end: Date, _ who: AwakeWho, from now: Date) throws {
        guard end.timeIntervalSince(now) <= (who.person ? Self.longest : Self.agentLongest) + 0.5 else { throw Failure(.limit, "\(who.person ? "Choose up to 7 days, or until stopped." : "Choose up to 4 hours.") \(Self.nothing)") }
    }
    private func set(_ d: AwakeStart.Display?, on i: inout AwakeLogic.Item) throws { if let d { i.display = d == .asSet ? nil : d == .on } }
    private func put(_ i: AwakeLogic.Item, _ lead: String) async throws -> AwakeDone { try await put(i); return await said(i.id, lead) }

    private func edit(_ old: AwakeLogic.Item, _ s: AwakeStart, _ who: AwakeWho) async throws -> AwakeDone {
        var i = old; let timed = try time(s, who, on: &i, click: oneClick(await config.value.awake ?? AwakeKept(), who))
        guard !i.isRequest || i.until != nil && i.condition == nil else { throw Failure(.usage, "A request needs an end time. \(Self.nothing)") }
        if i.isRequest, s.preset { throw Failure(.usage, "One click is for sessions. \(Self.nothing)", fix: "MacAgentHelper awake edit \(old.id) --for 1h") }
        guard timed || s.reason != nil || s.display != nil else { throw Failure(.usage, "Say what to change. \(Self.nothing)", fix: "MacAgentHelper awake edit \(old.id) --for 2h") }
        if i.isRequest { i.pid = old.pid; i.pidStarted = old.pidStarted }
        if let r = s.reason { i.reason = Text.safe(r) }; try set(s.display, on: &i); return try await put(i, "Saved. ")
    }
    private func extend(_ id: String, _ secs: Double, _ who: AwakeWho) async throws -> AwakeDone {
        guard secs >= 60, secs <= Self.longest else { throw Failure(.usage, "Add between 1 minute and 7 days. \(Self.nothing)") }
        if id == "timer" {
            let c = await config.value; guard c.awakeMode == .timed, let u = c.awakeUntil else { throw Self.ended }; try manage(who); let now = clock(), to = max(u, now).addingTimeInterval(secs); try within(to, who, from: now)
            try await changeMode(.timed, until: to); return await said(id, "")
        }
        var i = try mine(id, who); guard let u = i.until else { throw Failure(.usage, "That session has no end time. \(Self.nothing)") }
        guard i.condition == nil || who.person || u.timeIntervalSince(clock()) < Self.agentLongest else { throw Failure(.limit, "Choose up to 4 hours. \(Self.nothing)") }
        let now = clock(); i.until = max(u, now).addingTimeInterval(secs); try within(i.until!, who, from: now); if i.runsOut != nil { i.runsOut = steady() + i.until!.timeIntervalSince(now) } else if i.capped != nil { i.capped = steady() + (who.person ? Self.longest : Self.agentLongest) }; return try await put(i, "")
    }
    private func end(_ id: String, _ who: AwakeWho) async throws -> AwakeDone {
        if id == "timer" { guard await config.value.awakeMode == .timed else { throw Self.ended }; try manage(who); try await changeMode(.auto, until: nil); return AwakeDone(await endWords(), id: id) }
        if id == "sessions" {      // all that the caller started by hand. What somebody else holds stays
            let mine = items.values.filter { !$0.isRequest && (who.person ? $0.person : $0.who == who.key) }.map(\.id), timed = who.person ? await config.value.awakeMode == .timed : false
            guard timed || !mine.isEmpty else { return AwakeDone("Nothing was running. " + (await endWords())) }
            for i in mine { try await remove(try self.mine(i, who)) }; if timed { try await changeMode(.auto, until: nil) }
            await refresh(); return AwakeDone(await endWords())
        }
        if ["auto", "always"].contains(id) || id.hasPrefix("r_") { throw Failure(.usage, id.hasPrefix("r_") ? "A rule is paused or removed, not ended. \(Self.nothing)" : "That is the mode, not a session. \(Self.nothing)", fix: id.hasPrefix("r_") ? "MacAgentHelper awake pause \(Text.safe(id, max: 12))" : "MacAgentHelper awake mode auto|off") }
        try await remove(try mine(id, who)); await refresh(); return AwakeDone(await endWords(), id: id)
    }
    private static let ended = Failure(.notFound, "Request already ended. Check requests.", fix: "MacAgentHelper awake", retry: "safe")
    private func mine(_ id: String, _ who: AwakeWho) throws -> AwakeLogic.Item {
        guard let i = items[id] else { throw Self.ended }
        guard who.person || who.manage || !i.who.isEmpty && i.who == who.key else { throw Failure(.notYours, "Another run owns this request. \(Self.nothing)", fix: "Ask the owner.") }
        return i
    }
    private func manage(_ who: AwakeWho) throws { guard who.person || who.manage else { throw Failure(.ownerOnly, "Manage access required. \(Self.nothing)", fix: "Only the owner can change it: Settings, Agents.") } }

    // MARK: Pause
    private func pause(_ id: String, _ on: Bool, _ who: AwakeWho) async throws -> AwakeDone {
        if id == "rules" {
            try manage(who); let change = try await change(on ? "Paused all rules" : "Resumed all rules", who, ["rulesPaused"]) { k, _ in k.rulesPaused = on }
            return AwakeDone(on ? "Rules paused until you resume them." : "Rules resumed.", change: change)
        }
        if id == "auto" {
            try manage(who); guard last.reasons.contains(where: { $0.id == "auto" }) else { throw Failure(.notMet, "There is no active automatic request to pause. \(Self.nothing)", fix: "MacAgentHelper awake mode off") }
            logic.autoPaused = on; await refresh(); return AwakeDone(on ? "Automatic is paused until this work ends. " + (await endWords("Now")) : "Resumed.", id: id)
        }
        if id.hasPrefix("r_") {
            _ = try await rule(id, who); guard !on || last.reasons.contains(where: { $0.id == id }) else { throw Failure(.notMet, "That rule is not active now. \(Self.nothing)", fix: "MacAgentHelper awake pause rules, or MacAgentHelper awake rule remove \(Text.safe(id, max: 12))") }
            if on { logic.rulesOff.insert(id) } else { logic.rulesOff.remove(id) }; await refresh(); return AwakeDone(on ? "Paused until its conditions next stop matching." : "Resumed. " + (await ruleWords(id)), id: id)
        }
        var i = try mine(id, who); i.paused = on; try await put(i); return on ? AwakeDone("Paused. Its time keeps running. " + (await endWords("Now")), id: id) : await said(id, "")
    }

    // MARK: Rules
    private static func name(_ n: String) throws -> String { let t = Text.safe(n, max: 41); guard !t.isEmpty, t.count <= 40 else { throw Failure(.usage, "A rule’s name has 1 to 40 characters. \(nothing)") }; return t }
    private func conditions(_ list: [String]) throws -> [String] {
        guard (1...8).contains(list.count) else { throw Failure(.usage, "A rule has 1 to 8 conditions. \(Self.nothing)", fix: "MacAgentHelper awake choices") }
        let c = try list.map(resolve); if let o = c.first(where: \.isOnce) { throw Failure(.usage, "\(o.kind == "command" ? "A running process" : "One copy") will not come back, so it cannot be in a rule. \(Self.nothing)", fix: "MacAgentHelper awake start --while \(o.id)") }
        ask(c)
        return c.reduce(into: [String]()) { if !$0.contains($1.id) { $0.append($1.id) } }
    }
    /// macOS asks the owner once, and only when one of these was chosen.
    private func ask(_ c: [AwakeCondition]) { for x in c { switch x { case .wifiName: watch.askForLocation(); case .bluetooth: watch.askForBluetooth(); default: break } } }
    /// A name does as well as an id, when only one thing has it.
    private func resolve(_ text: String) throws -> AwakeCondition {
        // Chosen before macOS allows its name to be read: ask now, and choose again after that.
        if text == "net:" { watch.askForLocation(); throw Failure(.notMet, "Allow Location for Mac Agent Helper on this Mac, then choose the network. \(Self.nothing)", fix: "MacAgentHelper awake choices") }
        if text == "bt:" { watch.askForBluetooth(); throw Failure(.notMet, "Allow Bluetooth for Mac Agent Helper on this Mac, then choose the device. \(Self.nothing)", fix: "MacAgentHelper awake choices") }
        let c = try AwakeCondition(text); let v: String
        switch c { case .app(let x), .front(let x), .vpn(let x), .drive(let x), .job(let x), .output(let x), .usb(let x), .bluetooth(let x): v = x; default: return c }
        let start = String(c.id.prefix { $0 != ":" }) + ":", all = watch.choices().filter { $0.id.hasPrefix(start) }, low = v.lowercased()
        if all.contains(where: { $0.id == c.id }) || start == "job:" { return c }
        let near = all.filter { let t = $0.title.lowercased(); return $0.id.lowercased() == start + low || t == low || t == low + " open" || t == low + " in front" || t == "sound through " + low }
        if near.count > 1 { throw Failure(.ambiguous, "More than one is called \(Self.quote(v)). \(Self.nothing)", fix: "MacAgentHelper awake choices") }
        if let one = near.first { return try AwakeCondition(one.id) }
        if start == "vpn:" { throw Failure(.notFound, "VPN status unavailable. Choose another condition. \(Self.nothing)", fix: "MacAgentHelper awake choices") }
        if ["audio:", "usb:", "bt:"].contains(start) {
            // A device that is away can still be named by its number. A name needs it to be here.
            guard start == "usb:" && v.wholeMatch(of: #/[0-9a-f]{4}-[0-9a-f]{4}/#) != nil || start == "bt:" && v.wholeMatch(of: #/([0-9a-f]{2}-){5}[0-9a-f]{2}/#) != nil else { throw Failure(.notFound, "Can’t see \(Self.quote(v)) now. \(Self.nothing)", fix: "Connect it first. MacAgentHelper awake choices shows what is here.") }
            return c
        }
        if start != "drive:", !v.contains(".") { throw Failure(.notFound, "No open app is called \(Self.quote(v)). \(Self.nothing)", fix: "Open it first, or use its bundle ID.") }
        return c
    }
    private var inUse: Set<AwakeCondition> { Set((items.values.compactMap(\.condition) + last.rules.flatMap { $0.when.map(\.id) }).compactMap { try? AwakeCondition($0) }) }
    private func addRule(_ name: String, _ when: [String], _ display: Bool?, _ who: AwakeWho) async throws -> AwakeDone {
        let kept = await config.value.awake ?? AwakeKept(); guard kept.rules.count < 50 else { throw Failure(.limit, "There are already 50 rules. \(Self.nothing)") }
        let r = AwakeRuleSpec(id: Self.id("r_"), name: try Self.name(name), when: try conditions(when), display: display, by: Text.safe(who.by, max: 40), who: who.key, person: who.person, at: Self.whole(clock()))
        let change = try await change("Added a rule", who, ["rule." + r.id]) { k, _ in k.rules.append(r) }
        return AwakeDone("Rule added. " + (await ruleWords(r.id)), id: r.id, change: change)
    }
    private func rule(_ id: String, _ who: AwakeWho) async throws -> AwakeRuleSpec {
        guard let r = await config.value.awake?.rules.first(where: { $0.id == id }) else { throw Failure(.notFound, "There is no rule \(Text.safe(id, max: 12)). \(Self.nothing)", fix: "MacAgentHelper awake") }
        guard who.person || who.manage || r.who == who.key else { throw Failure(.notYours, "Somebody else made that rule. \(Self.nothing)", fix: "Ask the owner.") }
        return r
    }

    // MARK: Settings
    private func set(_ name: String, _ v: JSONValue, _ who: AwakeWho) async throws -> AwakeDone {
        if name == "lid" { throw Failure(.ownerOnly, "Keeping a closed Mac awake on battery needs administrator permission, so Mac Agent Helper does not do it.") }
        try manage(who); let what: String, f: @Sendable (inout AwakeKept) -> Void; var key = name
        func flag() throws -> Bool { guard let b = v.bool ?? v.string.flatMap({ ["on": true, "true": true, "off": false, "false": false][$0.lowercased()] }) else { throw Failure(.usage, "Use on or off. \(Self.nothing)") }; return b }
        switch name {
        case "after":
            guard let n = v.double, (60...7200).contains(n) else { throw Failure(.usage, "Choose between 1 minute and 2 hours after work ends. \(Self.nothing)") }
            what = "This Mac stays awake for \(Self.length(n)) after work ends."; f = { $0.settings.after = n }
        case "answer":
            guard let n = v.double, (0...14400).contains(n) else { throw Failure(.usage, "Choose up to 4 hours to wait for an answer, or off. \(Self.nothing)") }
            what = n == 0 ? "Waiting for an answer does not keep this Mac awake." : "An agent waiting for an answer keeps this Mac awake for up to \(Self.length(n))."; f = { $0.settings.answer = n }
        case "quiet":
            guard let n = v.double, (600...43200).contains(n) else { throw Failure(.usage, "Choose between 10 minutes and 12 hours for quiet commands. \(Self.nothing)") }
            what = "Quiet commands count as work for up to \(Self.length(n))."; f = { $0.settings.quiet = n }
        case "commands": let b = try flag(); what = b ? "Commands left running count as work." : "Commands left running no longer count as work."; f = { $0.settings.commands = b }
        case "remote": let b = try flag(); what = b ? "Commands from other Macs count as work." : "Commands from other Macs no longer count as work."; f = { $0.settings.remote = b }
        case "builds": let b = try flag(); what = b ? "Builds count as work." : "Builds no longer count as work on their own."; f = { $0.settings.builds = b }
        case "strong": let b = try flag(); what = b ? "When plugged in, Keep awake also asks macOS to keep this Mac awake with the screen off when you choose Sleep." : "Keep awake no longer asks macOS to keep this Mac awake with the screen off when you choose Sleep."; f = { $0.settings.strong = b }
        case "mains_only": let b = try flag(); what = b ? "Keep awake pauses on battery." : "Keep awake can run on battery."; f = { $0.settings.mainsOnly = b }
        case "disks": let b = try flag(); what = b ? "When plugged in, Keep awake also asks macOS to keep all disks awake." : "Keep awake no longer asks macOS to keep all disks awake."; f = { $0.settings.disks = b }
        case "display": let b = try flag(); what = b ? "The display stays on too." : "The display may turn off."; f = { $0.settings.screen = b ? .on : .off }; key = "screen"
        case "screen":
            guard let w = v.string?.lowercased(), let want = AwakeScreen.Want(rawValue: w) else { throw Failure(.usage, "Use off, work or on for the screen. \(Self.nothing)", fix: "MacAgentHelper awake set screen work") }
            what = want == .off ? "The screen can turn off. Agents keep working." : want == .work ? "The screen stays on while agents work, and can turn off \(Self.length(WorkSigns.screen)) afterwards." : "The screen stays on while this Mac is kept awake."
            f = { $0.settings.screen = want }
        case "low_power": let b = try flag(); what = b ? "Pauses in Low Power Mode." : "Carries on in Low Power Mode."; f = { $0.settings.lowPower = b }
        case "notify": let b = try flag(); what = b ? "You will be told when a session is interrupted." : "No notifications about interruptions."; f = { $0.settings.notify = b }
        case "battery":
            if v == .null || ["off", "none"].contains(v.string?.lowercased()) { what = "No battery limit."; f = { $0.settings.battery = nil }; break }
            guard let n = v.double ?? v.string.flatMap({ Double($0.replacingOccurrences(of: "%", with: "")) }), n == n.rounded(), AwakeSettings.batteryRange.contains(Int(exactly: n) ?? 0) else { throw Failure(.usage, "The battery limit is 5 to 95 percent, or off. \(Self.nothing)") }
            what = "Stops on battery at \(Int(n))%."; f = { $0.settings.battery = Int(n) }
        case "drives":
            let list = v == .null ? [] : v.list ?? [v]; guard list.count <= 8, list.allSatisfy({ $0.string != nil }) else { throw Failure(.usage, "Name up to 8 drives, or none. \(Self.nothing)") }
            let there = Set(watch.choices().map(\.id)), have = await config.value.awake?.settings.drives ?? []
            let ids = try list.map { x -> String in
                guard case .drive(let d) = try resolve("drive:" + x.string!), there.contains("drive:" + d) || have.contains(d) else { throw Failure(.notFound, "No drive is called \(Self.quote(x.string!)). \(Self.nothing)", fix: "MacAgentHelper show drives") }; return d
            }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            what = ids.isEmpty ? "Drives may go to sleep." : "\(ids.count == 1 ? "This drive stays" : "These drives stay") awake while Mac Agent Helper keeps the Mac awake. A small hidden file is written there every two minutes."; f = { $0.settings.drives = ids }
        case "duration":
            guard let n = v.double, n >= 60, n <= Self.longest else { throw Failure(.usage, "One click lasts between 1 minute and 7 days. \(Self.nothing)") }
            what = "One click keeps this Mac awake for \(Self.length(n))."; f = { $0.settings.duration = n.rounded() }
        default: throw Failure(.usage, "You can set after, answer, quiet, commands, remote, builds, strong, mains-only, disks, screen, display, battery, low-power, notify, duration or drives. \(Self.nothing)", fix: "MacAgentHelper awake --help")
        }
        return AwakeDone(what, change: try await change("Changed a setting", who, ["set." + key]) { k, _ in f(&k) })
    }
    private func shortcut(_ name: String, _ keys: String?, _ who: AwakeWho) async throws -> AwakeDone {
        try manage(who); guard AwakeSettings.shortcutNames.contains(name) else { throw Failure(.usage, "Shortcuts are timer, display and rules. \(Self.nothing)") }
        let s = try keys.map { try AwakeShortcut($0).text }, have = await config.value.awake?.settings.shortcuts ?? [:]
        if let s, have.contains(where: { $0.key != name && $0.value == s }) { throw Failure(.usage, "Shortcut taken. Choose another. \(Self.nothing)") }
        return AwakeDone(s.map { "Shortcut saved: \($0)." } ?? "Shortcut cleared.", change: try await change("Changed a shortcut", who, ["shortcut." + name]) { k, _ in k.settings.shortcuts[name] = s })
    }
    private func toggle(_ what: String, _ who: AwakeWho) async throws -> AwakeDone {
        let on = items.values.first(where: \.preset); var s = AwakeStart(); s.preset = true
        switch what {
        case "timer": if let on { return try await end(on.id, who) }; return try await start(s, who)
        case "display":
            guard let on else { s.display = .on; return try await start(s, who) }
            let usual = await config.value.awake?.settings.display ?? false; var i = try mine(on.id, who); let now = i.display ?? usual; i.display = !now; return try await put(i, now ? "The display may turn off. " : "The display stays on too. ")
        case "rules": return try await pause("rules", !(await config.value.awake?.rulesPaused ?? false), who)
        default: throw Failure(.usage, "Toggle timer, display or rules. \(Self.nothing)")
        }
    }

    // MARK: Changes that can be undone
    /// Saves the change to the choices and the way back together, or neither.
    private func change(_ what: String, _ who: AwakeWho, _ keys: [String], undoing: String? = nil, _ edit: @escaping @Sendable (inout AwakeKept, inout Config) throws -> Void, andThen: (() async throws -> Void)? = nil) async throws -> String? {
        let old = await config.value; var late: Failure?
        do { try await config.update { c in var k = c.awake ?? AwakeKept(); try edit(&k, &c); if k != (c.awake ?? AwakeKept()) { c.awake = k } } } catch let f as Failure { throw f } catch { throw Failure(.failed, "Couldn’t save changes. Try again.", retry: "safe") }
        do { try await andThen?() } catch let f as Failure { late = f }      // it may have been saved all the same, so it is still noted
        let new = await config.value, parts = keys.map { AwakeStore.Part(key: $0, before: Self.part($0, old), after: Self.part($0, new)) }.filter { $0.before != $0.after }
        guard !parts.isEmpty else { await refresh(); if let late { throw late }; return nil }
        let id = Self.id("a_")
        do { try await awake.add(.init(shown: AwakeChange(id: id, at: clock(), by: Text.safe(who.by, max: 40), person: who.person, what: what, undone: false), who: who.key, parts: parts), undoing: undoing) } catch {
            // Only what this changed, and only where nobody has changed it since.
            _ = try? await config.update { c in for p in parts where Self.part(p.key, c) == p.after { Self.put(p.key, p.before, &c) } }
            await refresh(); throw Failure(.failed, "Couldn’t save changes. Try again.", retry: "safe")
        }
        if let now = try? await awake.changes().map(\.shown) { saw(now) }
        await refresh(); if let late { throw late }; return id
    }
    private func undo(_ id: String?, _ who: AwakeWho) async throws -> AwakeDone {
        let all = try await awake.changes(limit: 50), may = { (c: AwakeStore.Change) in Self.mayUndo(c, who) }
        guard let c = id == nil ? all.first(where: { !$0.shown.undone && !$0.shown.what.hasPrefix("Undid") && may($0) }) : try await awake.change(id!) else { throw Failure(.notFound, "There is no change to undo. \(Self.nothing)", fix: "MacAgentHelper awake") }
        guard !c.shown.undone else { throw Failure(.usage, "That was already undone. \(Self.nothing)") }
        guard may(c) else { throw Failure(.ownerOnly, c.shown.person ? "The owner made that change, so only the owner can undo it. \(Self.nothing)" : c.who == who.key ? "Manage access required now. \(Self.nothing)" : "Another run made that change. \(Self.nothing)") }
        let now = await config.value; guard c.parts.allSatisfy({ Self.part($0.key, now) == $0.after }) else { throw Failure(.failed, "That changed again later. \(Self.nothing)", fix: "Undo the later change first.") }
        // Compared once more as it is written: somebody may have changed it a moment ago.
        let what = c.shown.what, new = try await change("Undid: \(what.prefix(1).lowercased() + what.dropFirst())", who, c.parts.map(\.key), undoing: c.shown.id) { k, conf in guard c.parts.allSatisfy({ Self.part($0.key, conf) == $0.after }) else { throw Failure(.failed, "That changed again later. \(Self.nothing)", fix: "Undo the later change first.") }; conf.awake = k; for p in c.parts { Self.put(p.key, p.before, &conf) }; k = conf.awake ?? AwakeKept() }
        if c.parts.contains(where: { $0.key == "mode" }), await config.value.awakeMode == .timed, let t = items[Self.keptTimer] { try await remove(t) }      // the timer is back where it was
        await refresh(); return AwakeDone("Undone.", change: new, undid: c.shown.id)
    }
    /// What somebody may undo is what they may still do now. An agent that only has the working level can take back its own rules, and nothing it once did with more.
    private static func mayUndo(_ c: AwakeStore.Change, _ who: AwakeWho) -> Bool {
        if who.person { return true }; if who.manage { return !c.shown.person }
        return c.who == who.key && !c.shown.person && !c.parts.isEmpty && c.parts.allSatisfy { p in
            let both = [p.before, p.after].compactMap { $0 }
            return p.key.hasPrefix("rule.") && !both.isEmpty && both.allSatisfy { v in (try? Wire.decode(AwakeRuleSpec.self, from: v)).map { !$0.person && $0.who == who.key && "rule." + $0.id == p.key } ?? false }
        }
    }
    /// One changeable thing, by name, so an undo puts back that and nothing else.
    static func part(_ key: String, _ c: Config) -> JSONValue? {
        let k = c.awake ?? AwakeKept(), s = k.settings
        switch key {
        case "mode": return .object(["mode": .string(c.awakeMode.rawValue), "until": c.awakeUntil.map { .number($0.timeIntervalSince1970.rounded()) } ?? .null])
        case "rulesPaused": return .bool(k.rulesPaused)
        case "set.after": return .number(s.after); case "set.answer": return .number(s.answer); case "set.quiet": return .number(s.quiet)
        case "set.commands": return .bool(s.commands); case "set.remote": return .bool(s.remote); case "set.builds": return .bool(s.builds)
        case "set.strong": return .bool(s.strong); case "set.mains_only": return .bool(s.mainsOnly); case "set.disks": return .bool(s.disks)
        case "set.screen": return .string(s.screen.rawValue); case "set.display": return .bool(s.display); case "set.low_power": return .bool(s.lowPower); case "set.notify": return .bool(s.notify)
        case "set.battery": return s.battery.map { .number(Double($0)) }; case "set.duration": return .number(s.duration); case "set.drives": return .array(s.drives.map(JSONValue.string))
        default:
            if key.hasPrefix("shortcut.") { return s.shortcuts[String(key.dropFirst(9))].map(JSONValue.string) }
            return k.rules.first { "rule." + $0.id == key }.map { Wire.value($0) }
        }
    }
    private static func put(_ key: String, _ v: JSONValue?, _ c: inout Config) {
        var k = c.awake ?? AwakeKept()
        switch key {
        case "mode":
            let until = v?["until"]?.double.map { Date(timeIntervalSince1970: $0) }; var m = v?["mode"]?.string.flatMap(AwakeMode.init) ?? .auto
            if m == .timed, until.map({ $0 <= Date() }) ?? true { m = .auto }; c.awakeMode = m; c.awakeUntil = m == .timed ? until : nil; return
        case "rulesPaused": k.rulesPaused = v?.bool ?? false
        case "set.after": k.settings.after = v?.double ?? AwakeSettings().after
        case "set.answer": k.settings.answer = v?.double ?? AwakeSettings().answer
        case "set.quiet": k.settings.quiet = v?.double ?? AwakeSettings().quiet
        case "set.commands": k.settings.commands = v?.bool ?? AwakeSettings().commands
        case "set.remote": k.settings.remote = v?.bool ?? AwakeSettings().remote
        case "set.builds": k.settings.builds = v?.bool ?? AwakeSettings().builds
        case "set.strong": k.settings.strong = v?.bool ?? AwakeSettings().strong
        case "set.mains_only": k.settings.mainsOnly = v?.bool ?? AwakeSettings().mainsOnly
        case "set.disks": k.settings.disks = v?.bool ?? AwakeSettings().disks
        case "set.screen": k.settings.screen = v?.string.flatMap(AwakeScreen.Want.init) ?? .off
        case "set.display": k.settings.display = v?.bool ?? false; case "set.low_power": k.settings.lowPower = v?.bool ?? false; case "set.notify": k.settings.notify = v?.bool ?? false
        case "set.battery": k.settings.battery = v?.double.map { Int($0) }; case "set.duration": k.settings.duration = v?.double ?? 3600; case "set.drives": k.settings.drives = v?.list?.compactMap(\.string) ?? []
        default:
            if key.hasPrefix("shortcut.") { k.settings.shortcuts[String(key.dropFirst(9))] = v?.string; break }
            let id = String(key.dropFirst(5)), r = v.flatMap { try? Wire.decode(AwakeRuleSpec.self, from: $0) }
            if let i = k.rules.firstIndex(where: { $0.id == id }) { if let r { k.rules[i] = r } else { k.rules.remove(at: i) } } else if let r { k.rules.append(r) }
        }
        c.awake = k
    }

    // MARK: Words
    private static func id(_ p: String) -> String { p + UUID().uuidString.prefix(6).lowercased() }
    private static func whole(_ d: Date) -> Date { Date(timeIntervalSince1970: d.timeIntervalSince1970.rounded(.down)) }
    static func quote(_ s: String) -> String { "“" + Text.safe(s, max: 60).replacingOccurrences(of: "“", with: "'").replacingOccurrences(of: "”", with: "'") + "”" }
    static func time(_ d: Date, now: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.dateFormat = Calendar.current.isDate(d, inSameDayAs: now) ? "HH:mm" : d.timeIntervalSince(now) < 6 * 86400 ? "EEE HH:mm" : "d MMM HH:mm"; return f.string(from: d)
    }
    static func length(_ s: Double) -> String {
        guard let m = Int(exactly: s / 60) else { return s == 1 ? "1 second" : "\(s.formatted(.number.locale(Locale(identifier: "en_GB")))) seconds" }
        if m == 1 { return "1 minute" }
        return m % 60 == 0 ? "\(m / 60) \(m == 60 ? "hour" : "hours")" : m < 60 ? "\(m) minutes" : "\(m / 60) h \(m % 60) min"
    }
    /// What is really so after asking macOS, not what was asked for.
    private func said(_ id: String, _ lead: String) async -> AwakeDone {
        let r = await readReport(); guard let x = r.reasons.first(where: { $0.id == id }) else { return AwakeDone(lead + "Request already ended. Check requests.", id: id, partial: true) }
        let how = x.while.map { (["command", "job"].contains($0.kind) ? "until \(Self.quote($0.title)) ends" : "while \(Self.quote($0.title)) matches") + (x.until.map { ", or \(Self.time($0)) at the latest" } ?? "") } ?? x.until.map { "until \(Self.time($0))" } ?? "until you stop it"
        switch x.state {
        case .active: return dark.contains(id) ? AwakeDone(lead + "Display may turn off. Keep awake remains active \(how). Try again.", id: id, partial: true) : AwakeDone(lead + "Active \(how)." + (r.note.map { " " + $0 } ?? ""), id: id)
        case .off: return AwakeDone(lead + "Off · Request saved. It does not keep this Mac awake until Keep awake is on.", id: id, partial: true)
        case .limited: return AwakeDone(lead + "Paused · \(r.pause?.word ?? "Limit reached"). Request saved. \(r.pause?.clears ?? "")", id: id, partial: true)
        case .paused: return AwakeDone(lead + "Paused.", id: id, partial: true)
        case .waiting: return AwakeDone(lead + "Saved, but not active. \(x.while?.note ?? "Its condition is not known now.")", id: id, partial: true)
        case .unconfirmed: return AwakeDone(lead + (r.problem ?? "macOS did not confirm it."), id: id, partial: true)
        }
    }
    private func endWords(_ lead: String = "Ended") async -> String {
        let r = await readReport(), n = r.reasons.filter { $0.state == .active }.count
        return n > 0 ? "\(lead) · \(n) reason\(n == 1 ? "" : "s") remain\(n == 1 ? "s" : "")." : r.others == nil ? "\(lead) · other apps unknown. Check again." : r.others!.isEmpty ? "\(lead) · this Mac may sleep." : "\(lead) · another app still keeps this Mac awake."
    }
    private func ruleWords(_ id: String) async -> String {
        guard let r = (await readReport()).rules.first(where: { $0.id == id }) else { return "" }
        switch r.state {
        case .active: return "It is keeping this Mac awake now."
        case .waiting: return "Waiting for \(r.when.filter { $0.match == .no }.map { Self.quote($0.title) }.joined(separator: " and "))."
        case .unknown: return "Not active: \(r.when.first { $0.match == .unknown }?.note ?? "a condition is not known.")"
        case .paused: return "Rules are paused."; case .limited: return "A limit stops it now."; case .off: return "Keep awake is off."
        }
    }
}
private extension JSONValue { var list: [JSONValue]? { if case .array(let a) = self { a } else { nil } } }
