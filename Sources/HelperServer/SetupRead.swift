import Foundation
import HelperCore

extension Router {
    // MARK: Reading
    func setup(_ args: Args, _ who: Who) async throws -> Answer {
        if let k = args.keys.sorted().first(where: { !["field", "on", "status", "window"].contains($0) }) { throw Failure(.usage, "\(Say.quote(k, max: 30)) does not go with setup.", fix: "MacAgentHelper setup --help") }
        // The app says what its set-up window shows with each reading, and null when it closes.
        if let w = args["window"] {
            guard who.app else { throw Failure(.ownerOnly, "Only the app says what its window shows.") }
            await hub.desk.shows(w == .null ? nil : try Wire.decode(SetupWindow.self, from: w))
        }
        let p = try await setupPicture(), r = p.report(for: who)
        if try args.flag("status") == true {
            let lines = [r.window.map(Self.words), r.progress.map(Self.words), r.asked.map(Self.words)].compactMap { $0 }; var d: [String: JSONValue] = if case .object(let o) = Wire.value(r.progress) { o } else { [:] }; d["asked"] = r.asked.map { Wire.value($0) }; d["window"] = r.window.map { Wire.value($0) }
            return Answer(req: "", text: lines.isEmpty ? "No agent is setting up this Mac now." : lines.joined(separator: "\n"), data: d.isEmpty ? .null : .object(d))
        }
        guard let name = try args.text("field", max: 60) else { return Answer(req: "", text: Self.short(p, r, here: who.isHere), data: Wire.value(r), next: [r.next].compactMap { $0 }) }
        let list = r.fields.filter { $0.id == name || $0.group == name || name == "refresh" && $0.id == "accounts.check_every_min" }
        guard !list.isEmpty else { throw Failure(.usage, "There is no set-up field or group called \(Say.quote(name, max: 40)).", fix: "Groups: \(SetupFields.groups.map(\.id).joined(separator: ", ")).") }
        return Answer(req: "", text: Say.fit(list.flatMap { Self.long($0, p.access, one: list.count == 1 || name == "refresh") }, tokens: 600, more: "MacAgentHelper setup FIELD, or --json."), data: Wire.value(list))
    }
    /// A value in one line. What a person or a drive wrote is quoted.
    static func show(_ v: JSONValue??) -> String {
        switch v ?? nil {
        case nil, .null?: return "none"
        case .bool(let b)?: return b ? "on" : "off"
        case .number(let n)?: return Int(exactly: n).map(String.init) ?? "\(n)"
        case .string(let s)?: return s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-:".contains($0)) } ? s : Say.quote(s, max: 160)
        case .array(let a)?: return a.isEmpty ? "none" : a.prefix(12).map { show($0["id"] ?? $0) }.joined(separator: ",") + (a.count > 12 ? " and \(a.count - 12) more" : "")
        case .object(let o)?: return o.isEmpty ? "none" : o.sorted { $0.key < $1.key }.prefix(8).map { "\(show(.string($0.key))): \(show($0.value))" }.joined(separator: ", ") + (o.count > 8 ? " and \(o.count - 8) more" : "")
        }
    }
    private static func found(_ c: ChatsFound, _ mac: String) -> String { "Read on \(Say.quote(mac, max: 30)): \(Say.n(c.count, "chat"))\(c.oldest.map { ", the oldest from \($0.formatted(.iso8601.year().month().day()))" } ?? "")" }
    private static func short(_ p: SetupPicture, _ r: SetupReport, here: Bool) -> String {
        let main = SetupFields.all.filter(\.main), open = Set(p.open.map(\.id))
        var lines = ["Set-up of \(Say.quote(p.config.macTitle, max: 30)): \(p.config.setupDone ? "finished" : open.isEmpty ? "every main choice is made" : "\(main.count - open.count) of \(main.count) main choices made"). Agents may: \(p.access.title.lowercased())."]
        if p.isNew, here { lines.append("This Mac is new. For this first set-up you may make the choices here, with --owner-said \"THEIR WORDS\". Only the owner can turn on sharing chats between Macs: suggest it with --ask. Start with MacAgentHelper setup guide.") }
        lines += r.window.map(words).map { [$0] } ?? []
        lines += [p.me].map { ($0.id, p.config.macTitle) }.filter { p.chats[$0.0] != nil }.map { found(p.chats[$0.0]!, $0.1) } + p.macs.dropFirst().compactMap { m in p.chats[m.id].map { found($0, m.title) } }
        lines += main.map { s in open.contains(s.id) ? "  \(s.id) not chosen\(p.value(s).map { ", now \(show($0))" } ?? ""). \(s.what)" : "  \(s.id) = \(show(p.value(s)))\(s.inUse ? "" : " (not in use yet)")" }
        lines += r.left.map { "\($0.who == "person" ? "Needs the owner" : "Still needed"): \($0.what)" }
        lines.append("Values: MacAgentHelper setup FIELD. Change several at once: MacAgentHelper setup set FIELD=VALUE …")
        return lines.joined(separator: "\n")
    }
    private static func long(_ f: SetupField, _ now: AgentAccess, one: Bool) -> [String] {
        let who = switch f.by { case .default: "default"; case .earlier: "set earlier"; case .person: "set by a person"; case .agent: "set by \(Say.tool(f.byName ?? "unknown"))" }
        var lines = ["\(f.id) = \(show(f.value)) (\(who))\(f.mayChange ? "" : f.level == "person" ? ". Only the owner \(f.id == "macs.share_chats" ? "turns it on, in the main window → Macs → Mac Group Settings" : "changes it, in Settings, General"). Suggest it with --ask" : f.needsWords && now >= .today ? ". Change it on that Mac itself" : ". Agents need \((AgentAccess(rawValue: f.level)?.title ?? f.level).lowercased()) access")\(one ? ". \(f.what)" : "")\(f.inUse ? "" : " (not in use yet)")"]
        if one {
            if let c = f.choices { lines += c.prefix(20).map { "  \(show($0.value))  \(Say.quote($0.title, max: 60))\($0.note.map { ", \(Text.safe($0, max: 160))" } ?? "")" }; if f.kind == .choices { lines.append("Several, with commas between.") } }
            if let a = f.min, let b = f.max { lines.append("From \(show(.number(a))) to \(show(.number(b)))\(f.unit.map { " \($0)" } ?? "").") }
            if f.kind == .map { lines.append("Set one with MacAgentHelper setup set '\(f.id).ID=NAME'") }
            if let n = f.note { lines.append(n) }
            lines += f.missing.map { "Missing: \($0.what)" }
        }
        return lines
    }
    static func words(_ p: SetupProgress) -> String {
        var l = ["\(Say.tool(p.agent)) \(p.stoppedAt != nil ? "was stopped by the owner" : p.finishedAt != nil ? "finished set-up" : "is setting up this Mac"), last heard \(Say.clock(p.at))."]
        if let s = p.step { l.append("Now: \(Say.quote(s))") }
        l.append("Done: \(p.done.isEmpty ? "nothing yet" : p.done.joined(separator: ", ")).")
        l += (p.failed ?? []).map { "Did not work: \($0.field). \($0.why)" } + p.left.map { "Needs the owner: \($0.what)" }
        return l.joined(separator: "\n")
    }
    static func words(_ c: SetupChange) -> String {
        "\(c.id) \(Say.clock(c.at)) \(Say.tool(c.by))\(c.askedBy.map { ", asked by \(Say.tool($0))" } ?? ""): \(c.undoes.map { "undid \($0), " } ?? (c.what == "setup" ? "" : c.what + " "))" + c.fields.map { line($0, was: ", was ") }.joined(separator: "; ") + (c.undone ? " (undone)" : c.undo.map { c.fields.isEmpty ? " Undo: \($0)" : "" } ?? "")
    }

    // MARK: Who may
    static let raise = "Only the owner can change it: Settings, Agents."
    /// The one check for every act. `Who` has already decided who is asking.
    func checkAccess(_ verb: String, _ args: Args, _ who: Who) async throws {
        // Before a saved answer is looked up: Terminal as the owner has the same name in the log as the app, and must not get the app's answer.
        if AccessTable.rule(verb, args) == .appOnly {
            guard who.app, who.isHere, args["on"] == nil else {
                throw Failure(.ownerOnly, "This can only be done on that Mac itself. Nothing was done.", fix: "Open Mac Agent Helper on that Mac to make this change.")
            }
            return
        }
        guard !who.owner else { return }
        if verb == "set", args["notify"] != nil { throw Self.onlyInTheApp("notify", "MacAgentHelper setup set notify.on=VALUE --ask") }
        let now = try await hub.setupStore.access()
        switch AccessTable.need(verb, args) {
        case .agent(let l)?: if l > now { throw Self.low(l, now) }
        case .words(let l)?: try await needWords(l, verb, args, who, now)
        case .person?, nil: throw Failure(.ownerOnly, "Only the owner can do this. Nothing was done.", fix: "Ask them to make the change in Mac Agent Helper.")
        }
    }
    private static func low(_ l: AgentAccess, _ now: AgentAccess) -> Failure { Failure(.ownerOnly, "\((l == .today ? .manage : l).title) access required. Agents on this Mac have \(now.title.lowercased()). Nothing was done.", fix: Self.raise) }
    /// `.words(l)`: this level or more, at this Mac, with the owner's words. `as`: the verb whose rule it is, for an act that does what that verb does.
    func needWords(_ l: AgentAccess, _ verb: String, _ args: Args, _ who: Who, _ level: AgentAccess? = nil, as rule: String? = nil) async throws {
        guard !who.owner else { return }
        let now: AgentAccess; if let level { now = level } else { now = try await hub.setupStore.access() }
        let isFirst = verb == "peer-discover" ? try await setupPicture().isNew : false        // looking for the other Macs is part of it
        guard now >= l || isFirst else { throw Self.low(l, now) }
        guard who.isHere else { throw Failure(.ownerOnly, "This can only be done on that Mac itself, not over SSH. Nothing was done.", fix: "Open Mac Agent Helper on that Mac to make this change.") }
        guard OwnerWords.mayRelay(rule ?? verb, args) else { throw Failure(.ownerOnly, "This needs the owner's words. Nothing was done.", fix: "If the owner asked for this, add --owner-said with their words. Change one thing at a time.") }   // relayed, and logged as such
    }

    // MARK: Writing down what other commands change
    private static let touches: [String: [String]] = ["label": ["drives.names"], "rename-account": ["accounts.names"], "awake-mode": ["awake.mode"], "awake-set": ["awake.mode", "awake.display", "awake.battery_min", "awake.low_power", "awake.notify", "awake.click_min"], "vpn": ["vpn.on", "vpn.kind", "vpn.server", "vpn.file", "vpn.by", "vpn.through", "vpn.sites", "vpn.browsers_off", "vpn.apps", "vpn.vendors", "vpn.if_down"], "catalogue": ["menubar.sections", "menubar.colours", "menubar.size", "menubar.icon", "menubar.only_when_needed", "prices.auto"], "peer-add": ["macs.others"], "install": ["macs.others"], "peer-remove": ["macs.others"], "link-remove": ["macs.others"],
        "set": ["macs.name", "macs.share_chats", "macs.share_every_min", "drives.keep_free_gb", "accounts.folders", "accounts.check_every_min", "notify.on", "notify.target", "setup.done"], "storage-root-add": [], "storage-root-remove": [], "storage-move": []]

    private static let keptAwake: Set = ["mode", "set", "shortcut", "rule-add", "rule-edit", "rule-remove", "pause", "resume", "toggle", "undo"]      // a session is not a choice that stays
    private static let graph = ["menubar.chart", "menubar.chart_period", "menubar.chart_by", "menubar.chart_macs"]
    /// Runs an older command and saves what it changed, so there is one list and one way back.
    func noting(_ verb: String, _ args: Args, _ who: Who, _ run: () async throws -> Answer) async throws -> Answer {
        guard try Self.macName(args, "on") != "all" else { return try await run() }       // each Mac notes its own, this one too: see onAll
        guard let ids = Self.touches[verb].map({ verb == "catalogue" ? $0 + Self.graph : $0 }), try await isHere(verb, args), AccessTable.need(verb, args) != .agent(.read), verb != "awake-set" || Self.keptAwake.contains(args["action"]?.string ?? "") else { return try await run() }
        // A place cannot be taken off the list while it is being chosen for copies.
        let hold = Set(ids + (verb.hasPrefix("storage-root") ? ["history.place"] : []))
        return hold.isEmpty ? try await noted(verb, ids, args, who, run) : try await holding(hold) { try await noted(verb, ids, args, who, run) }
    }
    /// This Mac may be named by its title too.
    private func isHere(_ verb: String, _ args: Args) async throws -> Bool {
        guard verb != "install", let on = try Self.macName(args, "on"), on != "all" else { return true }; return (try? await resolveMac(on)) == hub.macID
    }
    private func noted(_ verb: String, _ ids: [String], _ args: Args, _ who: Who, _ run: () async throws -> Answer) async throws -> Answer {
        let old = try await setupPicture(), a = try await run(); guard a.error == nil else { return a }
        do {
            let new = try await setupPicture()
            let parts = ids.compactMap { SetupFields.byID[$0] }.compactMap { s -> SetupChange.Part? in
                guard old.value(s) != new.value(s) else { return nil }
                guard s.kind == .map, case .object(let x)? = old.value(s), case .object(let y)? = new.value(s) else { return .init(s.id, before: old.value(s), after: new.value(s)) }
                let keys = Set(x.keys).union(y.keys).filter { x[$0] != y[$0] }; func only(_ o: [String: JSONValue]) -> JSONValue { .object(Dictionary(uniqueKeysWithValues: keys.map { ($0, o[$0] ?? .null) })) }
                return .init(s.id, before: only(x), after: only(y))
            }
            var c = SetupChange(by: who.author, person: who.owner, run: who.run, what: verb, fields: parts); c.undo = Self.wayBack(verb, args, a, old, new) ?? (parts.isEmpty ? nil : "MacAgentHelper setup undo \(c.id)")
            // Keep awake and the catalogue keep their own list. `setup undo` asks them to put it back.
            if let own = a.data?[verb == "awake-set" ? "change" : "id"]?.string, ["awake-set", "catalogue"].contains(verb) { c.service = verb; c.serviceID = own }
            if let was = a.data?[verb == "awake-set" ? "undid" : "undoes"]?.string { c.undoes = try await hub.setupStore.change(of: verb, was) }
            guard !parts.isEmpty || c.undo != nil else { return a }
            if c.service == nil, c.undo.map({ CommandName.starts($0, " setup undo") }) == false { c.fields = [] }      // this one has another way back, which puts back more than the fields say
            try await hub.setupStore.save(c, keep: [], touched: parts.map(\.field)); await hub.desk.made(Set(parts.map(\.field)))
        } catch { await hub.log("setting", "A change by \(verb) worked, but could not be added to the list of changes: \(Text.safe("\(error)", max: 80))") }
        await refreshSetup(); return a
    }
    private static func quoted(_ s: String) -> String { "'" + s.unicodeScalars.reduce(into: "") { $1 == "'" ? $0 += "'\\''" : $0.unicodeScalars.append($1) } + "'" }
    /// For changes that the fields do not describe in full.
    private static func wayBack(_ verb: String, _ args: Args, _ a: Answer, _ old: SetupPicture, _ new: SetupPicture) -> String? {
        switch verb {
        case "awake-set": return (a.data?["change"]?.string).map { "MacAgentHelper awake undo \($0)" }
        case "catalogue": return (a.data?["id"]?.string).map { "MacAgentHelper catalogue undo \($0)" }
        case "label":
            guard let id = new.config.driveLabels.first(where: { old.config.driveLabels[$0.key] != $0.value })?.key, let l = old.config.driveLabels[id], l.purpose != new.config.driveLabels[id]?.purpose || l.keepFreeGB != new.config.driveLabels[id]?.keepFreeGB else { return nil }
            return "MacAgentHelper label \(quoted(id)) --as \(quoted(l.label))" + (l.purpose.map { " --for \(quoted($0))" } ?? "") + (l.keepFreeGB.map { " --keep-free \($0)GB" } ?? "")
        case "vpn":
            let was = old.config.proxy.domains, now = new.config.proxy.domains; func rest(_ d: [String]) -> Set<String> { Set(d).subtracting(VPNVendor.chosen(in: d).flatMap(\.sites)) }
            return rest(was) == rest(now) ? nil : "MacAgentHelper vpn configure --domains \(was.joined(separator: ","))"
        case "storage-root-add":
            guard let id = a.data?["id"]?.string, !old.config.roots.contains(where: { $0.id == id }) else { return nil }; return "MacAgentHelper storage root-remove \(quoted(id))"
        case "storage-root-remove": return old.config.roots.first { r in !new.config.roots.contains { $0.id == r.id } }.map { "MacAgentHelper storage root-add \(quoted($0.path)) --title \(quoted($0.title)) --kind \($0.kind.rawValue)" }
        case "storage-move": return (args["store"]?.string).map { s in "MacAgentHelper storage move \(quoted(s)) \(quoted(old.me.storage?.stores.first { $0.id == s }?.rootID ?? "original"))" }
        default: return nil
        }
    }
}
