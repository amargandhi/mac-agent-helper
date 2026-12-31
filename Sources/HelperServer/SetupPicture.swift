import Foundation
import HelperCore

/// One set-up change at a time, the Macs found by the last search, and what an agent is doing now.
actor SetupDesk {
    private var held: Set<String> = [], stops: [String: Date] = [:], patience = 5.0
    private(set) var found: [PeerSpec] = [], progress: SetupProgress?, shown: SetupWindow?
    func shows(_ w: SetupWindow?) { shown = w }
    private var chats: ChatsFound?, chatsAt = Date.distantPast
    /// How many chats this Mac has read. Counted again now and then, and sooner while somebody looks at set-up.
    func chats(_ db: Database, now: Date = Date()) async -> ChatsFound? {
        guard now.timeIntervalSince(chatsAt) > (window == nil ? 900 : 10) else { return chats }
        chatsAt = now; guard let r = try? await db.run("SELECT count(*) n, min(started) oldest FROM history_runs").first, let n = r["n"]?.int, n > 0 else { return chats }
        chats = ChatsFound(count: Int(n), oldest: r["oldest"]?.double.map(Date.init(timeIntervalSince1970:))); return chats
    }
    /// What reads a choice and then writes it holds that field until it has finished, so a failure never puts back over somebody else's change.
    func begin(_ fields: Set<String>) async throws {
        let end = ContinuousClock.now + .seconds(patience)
        while !held.isDisjoint(with: fields) {
            guard ContinuousClock.now < end else { throw Failure(.failed, "Another set-up change is being made. Nothing was changed.", fix: "Try again in a moment.", retry: "safe") }
            try await Task.sleep(for: .milliseconds(30))
        }
        held.formUnion(fields)
    }
    func end(_ fields: Set<String>) { held.subtract(fields) }
    func patience(_ s: Double) { patience = s }      // for tests
    /// Folders being tested now, and how long a test may hold up other choices.
    nonisolated let folders = InFlight(); private(set) var folderPatience = 10.0
    func folderPatience(_ s: Double) { folderPatience = s }      // for tests
    private(set) var checkoutPatience = 2.0; func checkoutPatience(_ s: Double) { checkoutPatience = s }
    func found(_ p: [PeerSpec]) { found = p }

    /// A new agent, or one that comes back after half an hour, starts a new list.
    /// A run that was stopped stays stopped: what was already on its way is only added.
    func note(agent: String, run: String?, step: String? = nil, done: [String] = [], undone: [String] = [], failed: [SetupFailed]? = nil, finished: Bool = false, now: Date = Date()) {
        var p = current(now) ?? SetupProgress(agent: agent, run: run, step: nil, startedAt: now, at: now)
        if p.agent != agent || p.run != run || p.finishedAt != nil && !finished || p.stoppedAt != nil && !isStopped(agent: agent, run: run, now: now) { p = SetupProgress(agent: agent, run: run, step: nil, startedAt: now, at: now) }
        p.at = now; if let step { p.step = step }; p.done.removeAll(where: undone.contains); for f in done where !p.done.contains(f) { p.done.append(f) }
        if let failed { p.failed = failed.isEmpty ? nil : failed }
        if finished { p.finishedAt = now; p.step = nil }; progress = p
    }
    /// What came of several at once. Trying again, or the owner doing it, carries on the list that is there: whose set-up it is does not change.
    func tried(_ names: [String], done: [String], failed: [SetupFailed], agent: String, run: String?, inPlace: Bool, now: Date = Date()) {
        // Another agent's list is not carried over: these would be tried again as if this one had asked for them.
        let ours = current(now).map { inPlace || $0.agent == agent && $0.run == run } ?? false, all = (ours ? current(now)?.failed ?? [] : []).filter { !names.contains($0.field) } + failed
        guard inPlace, var p = current(now) else { if !inPlace || !failed.isEmpty { note(agent: agent, run: run, done: done, failed: all, now: now) }; return }
        for f in done where !p.done.contains(f) { p.done.append(f) }; p.failed = all.isEmpty ? nil : all; p.at = now; progress = p
    }
    /// A choice that has been made since is not tried again.
    func made(_ names: Set<String>) { if let f = progress?.failed?.filter({ !names.contains($0.field) }) { progress?.failed = f.isEmpty ? nil : f } }
    /// The owner is finished with it. The list stays the agent's, with what did not work.
    func close(now: Date = Date()) { guard var p = current(now), p.finishedAt == nil, p.stoppedAt == nil else { return }; p.finishedAt = now; p.at = now; p.step = nil; progress = p }
    /// The set-up on somebody's screen. Without a run id, only its start tells two of one agent's apart. A date goes over the wire in whole seconds.
    struct Shown: Sendable { var agent: String, run: String?, startedAt: Date?
        func `is`(_ p: SetupProgress) -> Bool { p.agent == agent && p.run == run && startedAt.map { abs(p.startedAt.timeIntervalSince($0)) < 1 } ?? true } }
    private static func key(_ agent: String, _ run: String?) -> String { agent + "\u{1f}" + (run ?? "") }
    /// The owner stopped it: that run may not go on for an hour. What it has changed stays, and can be undone.
    func stop(_ only: Shown? = nil, now: Date = Date()) -> Bool { guard var p = current(now), only?.is(p) ?? true, p.finishedAt == nil, p.stoppedAt == nil else { return false }; p.stoppedAt = now; p.at = now; p.step = nil; progress = p; stops = stops.filter { now.timeIntervalSince($0.value) < 3600 }; stops[Self.key(p.agent, p.run)] = now; return true }
    func stop(agent: String, run: String?, now: Date = Date()) { stops[Self.key(agent, run)] = now }
    func isStopped(agent: String, run: String?, now: Date = Date()) -> Bool { stops[Self.key(agent, run)].map { now.timeIntervalSince($0) < 3600 } ?? false }
    /// Working: gone after half an hour of silence. Finished: kept for a day, so the owner can still see it.
    func current(_ now: Date = Date()) -> SetupProgress? {
        guard let p = progress else { return nil }
        return now.timeIntervalSince(p.at) < (p.finishedAt == nil && p.failed == nil ? 1800 : 86400) ? p : nil
    }
}

/// Everything the fields are read from, taken at one moment.
struct SetupPicture: Sendable {
    var mac: String, config: Config, panel: CataloguePanel, autoPrices: Bool, kept: [String: JSONValue], marks: [String: SetupStore.Mark], access: AgentAccess
    var me: MacSnapshot, macs: [MacSnapshot], accounts: [AccountUsage], drives: [(id: String, name: String, label: String?, kind: String, path: String?, free: Int64?)], found: [PeerSpec], progress: SetupProgress?, changes: [SetupChange], asked: SetupRequest? = nil, window: SetupWindow? = nil, chats: [String: ChatsFound] = [:]
    var sharing = ChatConsent.State()       // on: chats are really shared, not only chosen in an older version

    func value(_ p: PeerSpec) -> JSONValue { Self.value(p, sharing: sharing) }
    static func value(_ p: PeerSpec, sharing: ChatConsent.State) -> JSONValue { .object(["id": .string(p.id), "title": .string(p.title), "hosts": .array(p.hosts.map(JSONValue.string)), "shareChats": .bool(sharing.allows(p))]) }

    /// Fields whose value is kept nowhere else.
    static func isKept(_ s: SetupSpec) -> Bool { !s.inUse || ["drives.watch", "access.level"].contains(s.id) || s.group == "history" }

    /// Offer one unambiguous id per account. A saved name can predate the id it uses today.
    var accountKeys: [String: [String]] {
        let groups = Accounts.nameIDs(accounts)
        var keys: [String: [String]] = [:], seen = groups.shared
        for ids in groups.unique { if let id = ids.first { keys[id] = ids; seen.formUnion(ids) } }
        for id in config.accountNames.keys where !seen.contains(id) { keys[id] = [id] }
        return keys
    }
    var accountNames: [String: String] {
        guard !config.accountNames.isEmpty else { return [:] }
        return accountKeys.compactMapValues { ids in ids.lazy.compactMap { self.config.accountNames[$0] }.first }
    }

    func value(_ s: SetupSpec) -> JSONValue? {
        func names(_ d: [String: String]) -> JSONValue { .object(d.mapValues(JSONValue.string)) }
        let c = config
        if s.id == "macs.share_chats" { return .bool(sharing.on) }
        if let binding = s.config { return binding.get(c) }
        switch s.id {
        case "macs.others": return .array(c.peers.map { value($0) })
        case "drives.names": return names(c.driveLabels.mapValues(\.label).filter { !$0.value.isEmpty })
        case "accounts.names": return names(accountNames)
        case "accounts.folders": return .array(c.extraClaudeConfigDirs.map(JSONValue.string))
        case "vpn.on": return .bool(c.proxy.enabled)
        case "vpn.kind": return .string(c.proxy.kind)
        case "vpn.server": return c.proxy.endpoint.flatMap { $0.isEmpty ? nil : .string($0) }
        case "vpn.file": return c.proxy.secretFile.map(JSONValue.string)
        case "vpn.by": return c.proxy.isChosen ? "chosen" : c.proxy.routesByApp ? "apps" : "vendors"
        case "vpn.through": return .array((c.proxy.through ?? []).map(JSONValue.string))
        case "vpn.sites": return .array((c.proxy.web ?? []).map(JSONValue.string))
        case "vpn.browsers_off": return .array((c.proxy.without ?? []).map(JSONValue.string))
        case "vpn.apps": return c.proxy.apps.map { .array($0.map(JSONValue.string)) }
        case "vpn.vendors": return .array((c.proxy.isChosen ? c.proxy.chosenProviders : VPNVendor.chosen(in: c.proxy.domains)).map { .string($0.rawValue) })      // with a yes or no for each app: the providers that go through from every chosen app
        case "vpn.if_down": return c.proxy.blockIfDown ? "stop" : "direct"
        case "awake.mode": return c.awakeMode == .timed ? .string("until " + (c.awakeUntil ?? .distantPast).formatted(.iso8601)) : .string(c.awakeMode.rawValue)
        case "menubar.sections": return Wire.value(panel.sections)
        case "menubar.group": return .string(panel.group?.rawValue ?? "auto")
        case "menubar.colours": return names(panel.colours ?? [:])
        case "menubar.chart": return .string((panel.chart ?? .init()).kind.rawValue)
        case "menubar.chart_period": return .string((panel.chart ?? .init()).period.rawValue)
        case "menubar.chart_by": return .string((panel.chart ?? .init()).by.rawValue)
        case "menubar.chart_macs": return .string((panel.chart ?? .init()).macs.rawValue)
        case "menubar.size": return Wire.value(panel.size)
        case "menubar.icon": return Wire.value(panel.icon)
        case "menubar.only_when_needed": return Wire.value(panel.onlyWhenNeeded)
        case "prices.auto": return .bool(autoPrices)
        case "access.level": return .string(access.rawValue)
        default: return kept[s.id] ?? s.fallback
        }
    }

    /// What was really found on this Mac, or the fixed list.
    func choices(_ s: SetupSpec) -> [SetupChoice] {
        func drive(_ d: (id: String, name: String, label: String?, kind: String, path: String?, free: Int64?)) -> SetupChoice { .init(.string(d.id), Text.safe(d.label ?? d.name, max: 60), note: d.kind + (d.free.map { ", \(Text.bytes($0)) free" } ?? ", not connected")) }
        switch s.id {
        case "macs.others":
            let have = Set(config.peers.map(\.id))
            return config.peers.map { .init(.string($0.id), Text.safe($0.title, max: 40), note: "added") } + found.filter { !have.contains($0.id) }.map { .init(.string($0.id), Text.safe($0.title, max: 40), note: "found, answers as \($0.hosts.joined(separator: ", "))") }
        case "drives.watch": return (s.choices ?? []) + drives.filter { $0.kind != "internal" }.map(drive)
        case "drives.names": return drives.map(drive)
        case "accounts.names":
            let groups = Accounts.nameIDs(accounts), known = groups.shared.union(groups.unique.joined())
            let live: [SetupChoice] = zip(accounts, groups.unique).compactMap { a, ids in
                ids.first.map { SetupChoice(.string($0), Text.safe(a.displayName, max: 64), note: a.provider.title) }
            }
            return live + config.accountNames.filter { !known.contains($0.key) }.sorted { $0.key < $1.key }.map { .init(.string($0.key), Text.safe($0.value, max: 60), note: "seen before") }
        case "accounts.folders": return config.extraClaudeConfigDirs.map { .init(.string($0), Text.safe($0, max: 160)) }
        case "accounts.terminal": return (s.choices ?? []) + Terminals.found().map { .init(.string($0.word), Text.safe($0.title, max: 40)) }
        case "history.place":
            let used = config.roots.map(\.path)
            return config.roots.map { .init(.string($0.id), Text.safe($0.title, max: 40), note: "\($0.kind.rawValue), \(Text.safe($0.path, max: 160))") }
                + drives.compactMap { d in d.kind == "internal" ? nil : d.path.map { $0 + "/AgentHistory" }.flatMap { p in used.contains(p) ? nil : .init(.string(p), "New folder on \(Text.safe(d.label ?? d.name, max: 40))", note: "\(d.kind)" + (d.free.map { ", \(Text.bytes($0)) free" } ?? "")) } }
                + [Paths.base.appending(path: "AgentHistory").path].filter { !used.contains($0) }.map { .init(.string($0), "This Mac, AgentHistory", note: "Same disk as your chats") }
        case "access.level": return AgentAccess.offered(now: access).map { .init(.string($0.rawValue), $0.title, note: $0.what) }
        case "notify.target":
            // Only a Mac that reads this one itself and shows its notices there. The one chosen before stays on the list, marked.
            let fit = me.desk.map { d in macs.filter { $0.id != mac && $0.state == .live && $0.needsState == .live && $0.desk?.receives == true && $0.desk!.sees.contains(d.source) } } ?? []
            let gone = config.notifyTarget.flatMap { t in t == "local" || fit.contains { $0.desk?.source == t } ? nil : t }
            return (s.choices ?? []) + fit.map { .init(.string($0.desk!.source), Text.safe($0.title, max: 40)) } + (gone.map { [.init(.string($0), macs.first { m in m.desk?.source == gone }.map { Text.safe($0.title, max: 40) } ?? "Another Mac", note: "Destination unavailable · menu only")] } ?? [])
        case "vpn.through", "vpn.browsers_off":
            let browsers = s.id == "vpn.browsers_off", here = (me.proxy?.vpn?.choices?.apps ?? []).filter { ($0.kind == .browser) == browsers }, fixed = browsers ? [] : s.choices ?? []
            let more = here.filter { a in !fixed.contains { $0.value.string == a.id } }.map { SetupChoice(.string($0.id), Text.safe($0.title, max: 40), note: nil) }, known = Set((fixed + more).compactMap(\.value.string))
            return fixed + more + ((browsers ? config.proxy.without : config.proxy.through) ?? []).filter { !known.contains($0) }.map { .init(.string($0), Text.safe($0, max: 60), note: nil) }
        case "vpn.sites": return (s.choices ?? []) + (config.proxy.web ?? []).filter { !VPNChoices.offered.contains($0) }.map { .init(.string($0), Text.safe($0, max: 60), note: nil) }
        case "vpn.server": return config.peers.map { .init(.string($0.id), "Through \(Text.safe($0.title, max: 40))", note: "for kind ssh") }
        default: return s.choices ?? []
        }
    }

    func by(_ s: SetupSpec) -> SetupStore.Mark? {
        if let m = marks[s.id], s.id != "history.on" || kept[s.id] != nil { return m }
        return value(s) == s.fallback || s.id == "access.level" || s.id == "macs.name" || value(s) == nil ? nil : .init(by: .earlier, name: "", at: .distantPast)
    }
    func field(_ s: SetupSpec, for who: Who) -> SetupField {
        let m = by(s), list = choices(s), click = s.id == "macs.share_chats" && value(s) != true
        var f = SetupField(s, value: value(s), choices: list.isEmpty ? nil : list, by: m?.by ?? .default, byName: m.flatMap { $0.name.isEmpty ? nil : $0.name }, at: m.flatMap { $0.by == .earlier ? nil : $0.at }, level: s.askOnly || click ? "person" : s.level.rawValue, mayChange: who.owner || !click && (isOpenNow(s) && who.isHere || !s.askOnly && (s.words && access >= .today ? who.isHere : s.level <= access)), missing: missing(s))
        if isOpenNow(s), !click, s.level > access { f.needsWords = true }
        return f
    }

    /// Before this field can work.
    func missing(_ s: SetupSpec) -> [SetupNeed] {
        let p = config.proxy; var out: [SetupNeed] = []
        switch s.id {
        case "history.on": if kept["history.on"] == .bool(true), kept["history.place"] == nil { out.append(ask("history.place", "Choose a folder to save chats in.")) }
        case "vpn.on", "vpn.kind":
            if p.kind == "none" { if p.enabled { out.append(ask("vpn.kind", "Choose the kind of VPN.")) } }
            else if p.kind == "wireguard", let why = VPNFileKind.why { out.append(.init("vpn.on", "person", why, how: "MacAgentHelper vpn show")) }
            else if p.kind == "wireguard", p.secretFile == nil { out.append(.init("vpn.file", "person", "Add your VPN provider's file. It holds a key.", how: "The main window → VPN")) }
            else if p.kind != "wireguard", p.endpoint == nil { out.append(ask("vpn.server", "Name the VPN server.")) }
            else if s.id == "vpn.on", let e = me.proxy?.vpn?.engine, ["missing", "refused"].contains(e.state) { out.append(.init("vpn.on", "person", e.note ?? "The WireGuard engine is missing.", how: "MacAgentHelper vpn show")) }
            if s.id == "vpn.on", p.kind != "none", p.isChosen, (p.through ?? []).isEmpty, (p.web ?? []).isEmpty { out.append(ask("vpn.through", "Choose the apps for the VPN.")) }
            if s.id == "vpn.on", p.kind != "none", p.routesByApp, (p.apps ?? []).isEmpty { out.append(ask("vpn.apps", "Choose the apps for the VPN.")) }
        case "accounts.names":
            for a in Provider.allCases where me.accounts.contains(where: { $0.provider == a && $0.signInAgainOn?.contains(me.id) == true }) { out.append(.init(s.id, "person", "Sign in to \(a.title) again on this Mac.", how: "Open \(a.title)")) }
            if !accounts.isEmpty || me.state != .live { break }
            out.append(.init(s.id, "person", "Sign in to Claude, Codex or Antigravity on this Mac.", how: "Open the tool"))
        case "macs.others": for q in config.peers where macs.first(where: { $0.id == q.id })?.state ?? .unknown == .unknown { out.append(.init(s.id, "person", "\(Text.safe(q.title, max: 40)) has not replied yet. Turn on Remote Login there and open the app.", how: "System Settings on that Mac")) }
        default: break
        }
        return out
    }
    /// For an agent if the level allows it, otherwise for a person.
    private func ask(_ field: String, _ what: String) -> SetupNeed {
        let s = SetupFields.byID[field]!; return .init(field, s.level <= access || isOpenNow(s) ? "agent" : "person", what, how: "MacAgentHelper setup \(field)")
    }
    var left: [SetupNeed] {
        var out: [SetupNeed] = []; if let a = asked, a.isOpen { out.append(.init("asked", "person", "Review \(Say.n(a.fields.count, "choice")) from \(Say.tool(a.by)).", how: "MacAgentHelper setup status")) }
        for s in SetupFields.all { for n in missing(s) where !out.contains(where: { $0.field == n.field && $0.what == n.what }) { out.append(n) } }; return out
    }
    var open: [SetupSpec] { config.setupDone ? [] : SetupFields.all.filter { $0.main && by($0) == nil } }
    /// A field to look at next, never a value found outside.
    var next: String? {
        if progress?.failed != nil { return "MacAgentHelper setup retry" }
        if let n = left.first(where: { $0.who == "agent" }) { return "MacAgentHelper setup \(n.field)" }
        if let s = open.first(where: { ($0.level <= access || isOpenNow($0)) && (!$0.open || !choices($0).isEmpty) }) { return "MacAgentHelper setup \(s.id)" }
        return config.setupDone ? nil : access >= .manage || isNew ? "MacAgentHelper setup done" : nil
    }
    func report(for who: Who) -> SetupReport {
        let a = marks["access.level"]; var p = progress; p?.left = left.filter { $0.who == "person" }
        var r = SetupReport(mac: mac, title: config.macTitle, access: .init(access, by: a?.by ?? .default, byName: a?.name, at: a?.at), fields: SetupFields.all.map { field($0, for: who) }, left: left, next: next, progress: p, changes: Array(changes.prefix(20))); r.asked = asked; r.window = window; r.chats = chats.isEmpty ? nil : chats; return r
    }
}

extension Router {
    func setupPicture() async throws -> SetupPicture {
        let f = await hub.fleet(), c = await ctx.config.value, cat = await ctx.catalogue.value.panel, auto = await ctx.catalogue.auto.on, desk = hub.desk, store = hub.setupStore
        let changes = try await store.history()       // first: values read later than the newest change are refused, never taken for it
        var drives = await hub.everyDrive.map { (id: $0.id, name: $0.name, label: $0.label, kind: $0.kind.rawValue, path: $0.mountPath, free: $0.knownFree) }
        for d in try await hub.seenDrives() where d.mac == hub.macID && !drives.contains(where: { $0.id == d.id }) { drives.append((d.id, d.name, d.label, "drive", nil, nil)) }
        var chats = Dictionary(f.macs.dropFirst().compactMap { m in m.setup?.chats.map { (m.id, $0) } }, uniquingKeysWith: { a, _ in a }); chats[hub.macID] = await desk.chats(ctx.db)
        return SetupPicture(mac: hub.macID, config: c, panel: cat, autoPrices: auto, kept: try await store.choices(), marks: try await store.marks(), access: try await store.access(), me: f.macs[0], macs: f.macs, accounts: f.accounts, drives: drives, found: await desk.found, progress: await desk.current(), changes: changes, asked: try await store.asked()?.ask, window: await desk.window, chats: chats, sharing: try await sharing())
    }
    /// Lightweight picture for the periodic snapshot glance: omits 50-row history, 200-row seen drives, discovery list, peer chats and window checks that `SetupGlance` never uses.
    private func setupPictureForGlance() async throws -> SetupPicture {
        let f = await hub.pictureOfBeat(), c = await ctx.config.value, cat = await ctx.catalogue.value.panel, auto = await ctx.catalogue.auto.on, desk = hub.desk, store = hub.setupStore
        let kept = try await store.choices(), marks = try await store.marks()
        let access: AgentAccess
        if let raw = kept["access.level"] { access = raw.string.flatMap(AgentAccess.init) ?? .read }
        else { access = try await store.access() }
        let ownChats = await desk.chats(ctx.db), chats = ownChats.map { [hub.macID: $0] } ?? [:]
        return SetupPicture(mac: hub.macID, config: c, panel: cat, autoPrices: auto, kept: kept, marks: marks, access: access, me: f.macs[0], macs: f.macs, accounts: f.accounts, drives: [], found: [], progress: await desk.current(), changes: [], asked: try await store.asked()?.ask, window: nil, chats: chats, sharing: try await sharing())
    }
    func sharing() async throws -> ChatConsent.State { .init(on: await s.sync.copiesChats(), with: try await ChatConsent(ctx.db).macs()) }
    /// The short form for snapshots.
    func refreshSetup() async {
        do {
            let p = try await setupPictureForGlance(), left = p.left, main = SetupFields.all.filter(\.main); var going = p.progress; going?.left = left.filter { $0.who == "person" }
            let mine = try await hub.setupStore.history(limit: 10, agentsSince: Date().addingTimeInterval(-7 * 86400))
            var g = SetupGlance(access: p.access.rawValue, chosen: main.count - main.filter { p.by($0) == nil }.count, total: main.count, left: left, progress: going, agentChanges: mine, asked: p.asked.flatMap { $0.isOpen ? $0 : nil }); g.chats = p.chats[p.mac]; g.done = p.config.setupDone
            await hub.setSetup(g, watch: p.kept["drives.watch"])
        } catch { await hub.log("setting", "The set-up could not be read: \(Text.safe("\(error)", max: 100))") }
    }
}
