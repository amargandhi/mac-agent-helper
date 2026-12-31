import Foundation
import HelperCore

/// The VPN for agents' traffic on this Mac: its ports, the way out, the macOS proxy file and the proof.
public actor ProxyEngine: ProxyService {
    /// What tests replace. Nothing here is used by a real helper in any other form.
    struct Parts: Sendable {
        var keys = Keys(keeper: Keychain()), desktop: any DesktopProxying = MacDesktop(), engine = EngineBuild.bundled, sites = CheckSites()
        var journal = ChildJournal(file: Paths.secrets.appending(path: ".vpn-program.json")), dial: Dial = { try Socket.dial($0) }
        var net: any NetWatching = MacNet(), calm = 2.0, spacing = 20.0, tidy = 25.0, unused = 1800.0, pace = 1.0, finder = AppFinder(), trial: (@Sendable (WireGuardFile) -> any VPNExit)? = nil, asker: @Sendable (Socket) -> String? = { $0.program.flatMap(Asker.bundle) }, open = OpenApps()       // trial: another way out for trying a file. seconds: quiet before a new link, between two of them, between two looks at the settings, and how long an added key waits to be chosen. pace: 1, or less to make a program's restarts quicker
        /// When the helper before this one was last here. It writes this file at least once a minute, and dates it when it stops. Nil: nobody knows.
        var lastHere: @Sendable () -> Date? = { (try? FileManager.default.attributesOfItem(atPath: Paths.facts.path))?[.modificationDate] as? Date }
    }
    /// When the helper before this one was last here. Read before this one says that it is here.
    private let gone: Date
    private let store: ConfigStore, parts: Parts, gate = Gate(), checker: Checker, bell = Bell()
    private var ports: [Listener] = [], way: (any VPNExit)?, watcher: Task<Void, Never>?
    private var portTrouble: Failure?, deskTrouble: Failure?, trouble: Failure?, desktopFor = 0, links = 0, desktop: VPNReport.Desktop?, seenExit: VPNReport.Exit?, checks: [VPNReport.Check] = [], outage: VPNReport.Outage?, wasUp = false, everUp = false, forgot = 0, provenAt: Date?
    private let hosts = Hosts(); private var tidied = Date.distantPast, place = "", woke = false, freshened = Date.distantPast, soon: Task<Void, Never>?
    private var problem: Failure? { portTrouble ?? deskTrouble ?? trouble }
    private var fresh: (name: String, at: Date)?, started = false, stopped = false, desktopLeft = false, asking = false, changing = false, waiting: [CheckedContinuation<Void, Never>] = []
    private var found: (apps: [FoundApp], at: Date) = ([], .distantPast)

    /// Nothing starts until `start`, so that a helper that cannot run does not leave anything pointing at it.
    public init(_ context: HelperContext) { self.init(context, parts: Parts()) }
    /// For a helper that cannot start: puts back what the last one left, without its settings or its database.
    public static func recover() async throws { let p = Parts(); p.journal.endLeftBehind(); try await p.desktop.restore() }
    init(_ context: HelperContext, parts: Parts) {
        gone = parts.lastHere() ?? .distantPast; store = context.config; self.parts = parts; checker = Checker(gate: gate, sites: parts.sites)
        gate.changed = { [bell] in bell.ring() }
        // Every connection takes two files, and a background job starts with room for only 256.
        var r = rlimit(); if getrlimit(RLIMIT_NOFILE, &r) == 0, r.rlim_cur < 4096 { r.rlim_cur = min(4096, r.rlim_max); setrlimit(RLIMIT_NOFILE, &r) }
    }
    // One change at a time, from the first step to the last.
    private func enter() async { if changing { await withCheckedContinuation { waiting.append($0) } } else { changing = true } }
    private func open() throws { if stopped { throw Failure(.appDown, "The helper is stopping. Nothing was changed.", retry: "safe") } }
    private func leave() { if waiting.isEmpty { changing = false } else { waiting.removeFirst().resume() } }

    // MARK: What the helper asks for
    public func importSecret(from file: URL) async throws -> String { try await keep(parts.keys.add(file)) }
    /// The file's bytes, as the app read them after the person chose it. `kind`: the extension of its name.
    public func importSecret(_ data: Data, kind: String) async throws -> String { try await keep(parts.keys.add(data, kind: kind)) }
    private func keep(_ name: String) async -> String {
        let used = await store.value.proxy.secretFile
        // Only a person can add a key, so this is where older ones nobody uses are cleared away.
        for old in parts.keys.keeper.names where old != name && old != used { parts.keys.keeper.remove(old) }
        fresh = (name, Date()); return name
    }

    @discardableResult public func start() async -> ProxyStatus {
        await enter(); defer { leave() }
        if stopped { stopped = false; started = false }           // only this opens it again
        await begin(); return await report()
    }
    private func begin() async {
        guard !started else { return }
        started = true
        // First whatever a crash or a restart left behind.
        parts.journal.endLeftBehind()
        parts.net.start { [weak self] w in Task { await self?.moved(woke: w) } }
        await apply(await store.value)
        gate.missed(ports.isEmpty ? [] : parts.open.all().filter { $0.since >= gone })
    }
    @discardableResult public func stop() async -> ProxyStatus {
        stopped = true                                            // before waiting: a change behind this one must not start anything
        await enter(); defer { leave() }
        started = true; parts.net.stop(); soon?.cancel()
        halt(); gate.start(.init()); ports.forEach { $0.stop() }; ports = []; portTrouble = nil; trouble = nil; deskTrouble = nil
        do { try await parts.desktop.restore(); desktopLeft = false } catch ProxyError.turnedDown { desktopLeft = true } catch { deskTrouble = Self.failure(error) }
        return await report()
    }
    /// For tests: ends as a crash would. The ports close with the process, and nothing else is put right.
    func abandon() { parts.net.stop(); soon?.cancel(); watcher?.cancel(); watcher = nil; stopped = true; ports.forEach { $0.stop() }; ports = [] }
    public func status(check: Bool) async -> ProxyStatus {
        if !started, !stopped { await start() }
        await keepUp()
        if check, gate.state.on { await proveAll() }
        return await report()
    }
    /// Another network, an edited list of Macs, or something that could not be put back before.
    private func keepUp() async {
        guard !changing, !stopped else { return }; await enter(); defer { leave() }
        let all = await store.value, c = all.proxy
        if c.kind == "ssh", c.enabled { let h = Self.hosts(c, all.peers); if h != hosts.now { await apply(all); return } }
        guard Date().timeIntervalSince(tidied) > parts.tidy else { return }; tidied = Date()
        if let f = fresh, c.secretFile == f.name || Date().timeIntervalSince(f.at) > parts.unused { fresh = nil; if c.secretFile != f.name { parts.keys.keeper.remove(f.name) } }
        // A port that was taken is free now.
        if portTrouble != nil, missing(c).allSatisfy({ (try? Socket.listener($0.0)) != nil }) { await apply(all); return }
        // Another program had the desktop port when the helper started. macOS still asks at the old address, so it is taken back once it is free.
        if gate.tellsApart, let d = ports.first(where: { $0.app == nil }), Int(d.port) != c.localPort, (try? Socket.listener(UInt16(c.localPort))) != nil { desktopFor = 0; await apply(all); return }
        if gate.state.on, gate.asksDesktop { await point() }
        else if desktopLeft { do { try await parts.desktop.restore(); desktopLeft = false; deskTrouble = nil; desktop = nil } catch {} }
    }

    // MARK: A yes or no for each app and website
    private func apps(fresh: Bool = false) async -> [FoundApp] {
        if fresh || Date().timeIntervalSince(found.at) > 900 { let f = parts.finder; found = (await Task.detached(priority: .utility) { f.look() }.value, Date()); gate.know(browsers: Self.browsers(found.apps), others: Self.others(found.apps)) }; return found.apps
    }
    private static func browsers(_ a: [FoundApp]) -> Set<String> { Set(a.filter { $0.kind == .browser }.map(\.id)) }
    private static func others(_ a: [FoundApp]) -> Set<String> { Set(a.filter { $0.kind == .other }.map(\.id)) }
    public func choose(_ change: VPNChange) async throws -> ProxyStatus {
        let here = await apps(fresh: true), c = await store.value.proxy, known = Set(here.map(\.id)).union(VPNApp.allCases.map(\.id)).union(c.through ?? []).union(c.without ?? [])
        if let odd = change.apps.keys.sorted().first(where: { !known.contains($0) }) { throw Failure(.notFound, "\(Text.safe(odd, max: 60)) was not found on this Mac. Nothing was changed.", fix: "MacAgentHelper vpn apps --all") }
        var sites: [String: Bool] = [:]
        for (s, on) in change.sites { guard let t = SiteName.tidy(s) else { throw Failure(.usage, "\(Text.safe(s, max: 60)) is not a website’s name. Nothing was changed.", fix: "Use a name such as claude.ai.") }; sites[t] = on }
        guard change.only || !change.apps.isEmpty || !sites.isEmpty || !change.providers.isEmpty else { throw Failure(.usage, "No known target matched that name. Nothing was changed.", fix: "MacAgentHelper vpn apps") }
        let tidy = VPNChange(apps: change.apps, sites: sites, providers: change.providers, only: change.only), browsers = Self.browsers(here)
        return try await configure { tidy.apply(to: &$0, browsers: browsers) }
    }
    public func choices(all: Bool) async -> VPNChoices { _ = await apps(fresh: true); return await choices(await store.value.proxy, all: all) }
    private func choices(_ c: ProxyConfig, all: Bool = false) async -> VPNChoices {
        let here = await apps(), on = gate.state.on, through = Set(c.through ?? []), without = Set(c.without ?? []), web = c.web ?? []
        func one(_ a: FoundApp) -> VPNChoices.App {
            let yes = c.isChosen ? a.kind == .browser ? !without.contains(a.id) : through.contains(a.id) : c.kind != "none" && VPNApp(rawValue: a.id).map { v in c.routesByApp ? c.apps?.contains(v.id) == true : v.vendors.contains { VPNVendor.chosen(in: c.domains).contains($0) } } ?? (a.kind == .browser && !c.routesByApp)
            let last = c.isChosen ? gate.last(a.id) : VPNApp(rawValue: a.id).flatMap { gate.last($0.takesVariables ? $0.id : nil) }
            return .init(id: a.id, title: a.title, kind: a.kind, through: yes, start: a.command ? "command" : "app", path: a.path, state: !on || !yes ? "off" : last.map { ["vpn": "through", "direct": "direct"][$0.route.rawValue] ?? "stopped" } ?? "waiting", last: last)
        }
        // One that was chosen stays on the list when its app has gone.
        let gone = (c.through ?? []).filter { id in !here.contains { $0.id == id } }.map { FoundApp(id: $0, title: VPNApp(rawValue: $0)?.title ?? Text.safe($0, max: 60), kind: VPNApp(rawValue: $0) == nil ? .other : .agent, path: nil, command: VPNApp(rawValue: $0)?.takesVariables == true) }
        let every = (here + gone).map(one), short = every.filter { all || $0.kind != .other || $0.through }
        let sites = c.isChosen ? web : c.kind == "none" || c.routesByApp ? [] : c.domains, offered = VPNChoices.offered.filter { !sites.contains($0) }
        let need = on && gate.asksDesktop, ready = desktop.map { d in !d.on.isEmpty && !d.left.contains { $0.why.hasPrefix(Self.needs) } } == true
        var out = VPNChoices(active: c.isChosen, apps: short, sites: sites.map { .init($0, through: true) } + offered.map { .init($0, through: false) }, setting: need ? (ready ? .ready : .ask) : desktopLeft ? .left : .off, more: every.count - short.count)
        let pro = Self.providers(c); out.providers = VPNVendor.allCases.map { .init($0, through: pro.contains($0)) }; return out
    }
    /// The providers whose sites go through, in every way of choosing.
    static func providers(_ c: ProxyConfig) -> [VPNVendor] { c.isChosen ? c.chosenProviders : c.kind == "none" ? [] : c.routesByApp ? VPNVendor.allCases : VPNVendor.chosen(in: c.domains)
    }
    private static let needs = "Needs permission"
    /// Only a person comes here: macOS shows its own question for an administrator.
    public func allowSites(_ yes: Bool) async throws -> ProxyStatus {
        func target() throws -> String? {
            guard yes else { guard !gate.state.on || !gate.asksDesktop else { throw Failure(.notMet, "The VPN is on and needs this setting. Nothing was changed.", fix: "Turn the VPN off first.") }; return nil }
            guard gate.state.on, gate.asksDesktop else { throw Failure(.notMet, "Nothing chosen needs this now. Nothing was changed.", fix: "Turn the VPN on first.") }
            guard let to = pacURL else { throw problem ?? Failure(.failed, "The VPN’s port is not open. Nothing was changed.", fix: "MacAgentHelper vpn show") }; return to
        }
        guard !asking else { throw Failure(.notMet, "macOS is already asking for an administrator.", fix: "Answer its window.") }
        asking = true; defer { asking = false }
        do {
            // Its window can stay open for as long as the person likes, and the VPN can be turned off meanwhile. So nothing is held up by it, and everything is looked at again after it.
            await enter(); let first: String?; do { try open(); await begin(); first = try target() } catch { leave(); throw error }; leave()
            let may = try await parts.desktop.asked(for: first)
            await enter(); defer { leave() }; try open()
            if let to = try target() { desktop = try await may.install(to, ask: true); deskTrouble = nil } else { try await may.restore(ask: true); desktopLeft = false; deskTrouble = nil; desktop = nil }
        } catch ProxyError.turnedDown { throw Failure(.notMet, "macOS did not get an administrator’s yes, so its network setting was not changed.", fix: yes ? "Try again. Until then browsers go direct." : "Try again. Nothing goes through the VPN.") }
        return await report()
    }

    // MARK: Trying a file, and a look at every choice
    /// Its own way out, for a moment. No app is sent that way, and nothing that is in use changes.
    public func tryFile(_ name: String) async -> VPNFileCheck {
        guard let f = try? parts.keys.wireguard(name) else { return .init(name: name, file: .init(provider: "Login", code: nil), answer: .unchecked, exit: nil, text: "The file was added. It was not tried.") }
        func say(_ a: VPNFileCheck.Answer, _ e: VPNReport.Exit?, _ t: String) -> VPNFileCheck { .init(name: name, file: f.from, answer: a, exit: e, text: t) }
        guard parts.trial != nil || parts.engine.report.state == "ready" else { return say(.unchecked, nil, "The file was added. " + (parts.engine.report.note ?? "It was not tried.")) }
        let sites = VPNVendor.openai.sites + VPNVendor.anthropic.sites, g = Gate(), keys = parts.keys, look = Checker(gate: g, sites: parts.sites)
        var plan = Gate.Plan(); plan.on = true; plan.sites = (try? SplitRules(sites)) ?? .none; g.start(plan)
        let way = parts.trial?(f) ?? ChildExit.wireguard(parts.engine, sites: sites, journal: ChildJournal(file: parts.journal.file.deletingLastPathComponent().appending(path: ".vpn-try.json")), pace: parts.pace) { try keys.wireguard(name) }
        way.start {}; g.use(way); defer { way.stop() }
        let end = Date() + 25 * parts.pace; var seen: Sighting?
        while seen == nil, way.fault == nil, Date() < end {
            guard way.ready else { try? await Task.sleep(for: .milliseconds(100)); continue }
            for u in parts.sites.exit { let s = await look.see(u, as: nil, force: true); if s.route == .vpn, s.address != nil { seen = s; break } }
            if seen == nil { try? await Task.sleep(for: .milliseconds(300)) }
        }
        if let s = seen {
            let e = VPNReport.Exit(address: s.address, code: s.code, at: Date(), same: Checker.same(s.address, await look.own()))
            guard let same = e.same else { return say(.unchecked, e, "The file was added. The server answered, but there was no direct address to compare with its exit.") }
            if same { return say(.silent, e, "The file was added, but its address is this Mac’s own.") }
            return say(.works, e, "The file works. It leaves from \(e.country ?? "a country it did not name").")
        }
        if way.fault != nil { return say(.refused, nil, way.fault?.message ?? "The file was not accepted.") }
        return say(.silent, nil, "The file was added, but its server did not answer. It may have ended. Download a new one if this goes on.")
    }
    public func test() async -> VPNTest {
        _ = await status(check: true); let all = await store.value, c = all.proxy, list = await choices(c), on = gate.state.on, exit = seenExit, here = await checker.here()
        let web = list.apps.first { $0.kind == .browser && $0.through }?.id, open = list.setting == .ready
        func place(_ code: String?) -> String { VPNReport.Exit.country(code).map { "from \($0)" } ?? "from a country it did not name" }
        func row(_ id: String, _ title: String, _ kind: String, _ should: VPNRoute, _ s: Sighting, _ asks: Bool, _ how: String) -> VPNTest.Row {
            let ok = should == .vpn && on && !asks ? false : s.matches(should, exit: exit)
            let went = switch s.route {
            case .vpn where ok != true: "used the VPN proxy, but the exit could not be confirmed"
            case .vpn: "leaves through the VPN, \(place(s.code ?? exit?.code))"
            case .direct: "goes direct, \(place(s.code))"
            case .stopped: "waits, because the VPN is not connected. Nothing leaves"
            case .failed: "did not answer"
            }
            let t = should == .vpn && on && !asks ? "goes direct: macOS does not ask this app about websites yet" : went
            return .init(id: id, title: title, kind: kind, should: should, route: should == .vpn && on && !asks ? .direct : s.route, code: s.code ?? (s.route == .vpn ? exit?.code : nil), ok: ok, text: "\(title)\(how) \(t).")
        }
        let apps = list.apps.filter { $0.through && $0.kind == .agent }.compactMap { a in VPNApp(rawValue: a.id).map { ($0, a) } }, sites = list.sites.filter(\.through).map(\.id), rows = await withTaskGroup(of: (Int, VPNTest.Row).self) { g in
            // By destination: an app whose providers are none of the chosen ones goes direct, and is looked at for that.
            for (i, (a, _)) in apps.enumerated() { let pro = c.chosenProviders, v = a.vendors.first(where: pro.contains) ?? a.vendors[0]; g.addTask { [checker, parts] in
                let s = await checker.see(parts.sites.vendor(v), as: a.takesVariables ? a : nil, bundle: a.takesVariables ? nil : a.bundles.first)
                return (i, row(a.id, a.title, "app", on && pro.contains(v) ? .vpn : .direct, s, a.takesVariables || open, a.takesVariables ? ", started with the VPN," : ""))
            } }
            for (i, n) in sites.enumerated() { g.addTask { [checker, parts] in (100 + i, row(n, n, "site", on && web != nil ? .vpn : .direct, await checker.see(parts.sites.web(n), as: nil, bundle: web), open, " in a browser")) } }
            var out: [(Int, VPNTest.Row)] = []; for await x in g { out.append(x) }; return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let rest = VPNTest.Row(id: "rest", title: "Everything else", kind: "rest", should: .direct, route: here == nil ? .failed : .direct, code: here, ok: here == nil ? nil : true, text: here == nil ? "Everything else could not be checked." : "Everything else goes direct, \(place(here)).")
        let every = rows + [rest]
        let ok = (!on || exit?.same == false) && every.allSatisfy { $0.ok == true }
        return VPNTest(ok: ok, rows: every, here: here, vpn: on ? exit?.code : nil)
    }
    private static func hosts(_ c: ProxyConfig, _ peers: [PeerSpec]) -> [String] { let h = peers.first { $0.id == c.endpoint }?.hosts ?? []; return h.allSatisfy(isHost) ? h : [] }
    /// `change` gets the settings as they are when its turn comes, so two requests at once both count.
    public func configure(_ change: @escaping @Sendable (inout ProxyConfig) throws -> Void) async throws -> ProxyStatus {
        await enter(); defer { leave() }
        try open(); await begin()
        let all = await store.value, was = all.proxy; var next = was
        if next.by == nil { next.by = was.routesByApp ? "apps" : "vendors" }      // the default follows the kind, so it is settled before the kind changes
        try change(&next)
        if next.secretFile != was.secretFile, next.fileFrom == was.fileFrom { next.fileFrom = next.secretFile.flatMap { try? parts.keys.wireguard($0) }?.from.code }
        next.enabled = was.enabled && next.kind != "none"; next.title = Text.safe(next.title)
        if next.kind == "none" { next.endpoint = nil; next.secretFile = nil }
        try check(next, all.peers, whole: next.enabled)
        if (next.kind, next.endpoint, next.secretFile) != (was.kind, was.endpoint, was.secretFile), ["socks5", "http"].contains(next.kind), let f = next.secretFile, parts.keys.keeper.has(f), let at = next.endpoint.flatMap({ try? Destination(authority: $0) }) {
            do { _ = try parts.keys.login(f, for: at) } catch var e as Failure { e.message += " Nothing was changed."; throw e }
        }
        // A new name, or nothing new, must not cut anybody off.
        var renamed = was; renamed.title = next.title; if next.isChosen == was.isChosen, next.routesByApp == was.routesByApp { renamed.by = next.by }
        let same = renamed == next && problem == nil && !stopped
        if next != was { try await save(next) }
        if !same { await apply(await store.value, asked: true); if let p = problem { throw await goBack(to: was, p) } }
        return await report()
    }
    public func set(on: Bool) async throws -> ProxyStatus {
        await enter(); defer { leave() }
        try open(); await begin()
        let all = await store.value, was = all.proxy; var c = was; c.enabled = on
        if on { try check(c, all.peers, whole: true) }
        if on, was.enabled, problem == nil, gate.state.on { bell.ring() } else {
            try await save(c); await apply(await store.value, asked: true)
            if on, !was.enabled, let p = problem ?? way?.fault { throw await goBack(to: was, p) }
        }
        // Usually proven within a second or two. If not, the answer says it is still connecting.
        if on { for _ in 0..<40 where gate.state.health != .up && way?.fault == nil { try? await Task.sleep(for: .milliseconds(100)) } }
        return await report()
    }
    /// A change that did not work on this Mac leaves things as they were, and says so. The VPN's own server being away is not such a case.
    private func goBack(to was: ProxyConfig, _ p: Failure) async -> Failure {
        var f = p
        do { try await save(was); await apply(await store.value); guard problem == nil else { throw ProxyError.settings }; f.message += " Nothing was changed." }
        catch { f.message += " VPN change incomplete."; f.fix = "Check the main window → VPN before you connect." }
        return f
    }
    private func save(_ p: ProxyConfig) async throws {
        do { try await store.update { $0.proxy = p } } catch { throw Failure(.failed, "The VPN change was not saved, so nothing was changed.", fix: "Check the space on this Mac.") }
    }

    // MARK: Checking a set-up
    /// What is still missing before it can be turned on. Nil: nothing.
    private func todo(_ c: ProxyConfig, _ peers: [PeerSpec]) -> VPNReport.Todo? {
        switch c.kind {
        case "wireguard":
            let e = parts.engine.report; if e.state == "switched_off" { return .init("engine", "person", e.note ?? "") }      // before asking for a file that is of no use yet
            guard let f = c.secretFile else { return .init("file", "person", "Choose your VPN provider’s file.", button: "Choose file…") }
            guard parts.keys.keeper.has(f) else { return .init("key", "person", "Choose the VPN file again. Its key is no longer on this Mac.", button: "Choose file…") }
            if e.state != "ready" { return .init("engine", "person", e.note ?? "") }
        case "socks5", "http": if c.endpoint?.isEmpty != false { return .init("server", "agent", "Enter the proxy server and port.") }
        case "ssh": if !peers.contains(where: { $0.id == c.endpoint }) { return .init("server", "agent", "Choose the Mac to go through.") }
        default: return .init("kind", "agent", "Choose how this Mac reaches the VPN.")
        }
        if c.kind == "wireguard", EngineTalk.rules(Self.sites(c)) == nil { return .init("choice", "agent", "A WireGuard file allows 30 plain site names such as openai.com. Shorten the list.") }
        if c.isChosen { return (c.through ?? []).isEmpty && (c.web ?? []).isEmpty ? .init("choice", "agent", "Choose at least one app or website.") : nil }
        if c.routesByApp ? (c.apps ?? []).isEmpty : c.domains.isEmpty { return .init("choice", "agent", c.routesByApp ? "Choose at least one app." : "Choose at least one provider.") }
        return nil
    }
    private func check(_ c: ProxyConfig, _ peers: [PeerSpec], whole: Bool) throws {
        func no(_ m: String, _ fix: String) -> Failure { Failure(.usage, m + " Nothing was changed.", fix: fix) }
        guard ["none", "wireguard", "socks5", "http", "ssh"].contains(c.kind) else { throw no("That is not a kind of VPN.", "Choose wireguard, socks5, http, ssh or none.") }
        guard (1024...65000).contains(c.localPort) else { throw no("The local port is not usable.", "Choose one from 1024 to 65000.") }
        if c.isChosen, let odd = (c.web ?? []).first(where: { EngineTalk.rules([$0]) == nil }) { throw no("\(Text.safe(odd, max: 60)) is not a website’s name.", "Use a name such as claude.ai.") }
        if !c.domains.isEmpty, (try? SplitRules(c.domains)) == nil { throw no("A site is not a plain name.", "Use names such as openai.com.") }
        if let odd = (c.apps ?? []).first(where: { VPNApp(rawValue: $0)?.takesVariables != true }) { throw no("\(VPNApp(rawValue: odd)?.title ?? "That app") cannot be routed by app.", "Route by provider instead: MacAgentHelper vpn configure --by vendors") }
        if ["socks5", "http"].contains(c.kind), let e = c.endpoint, !e.isEmpty {
            guard let d = try? Destination(authority: e), !(d.isThisMac && (c.localPort...(c.localPort + VPNApp.routable.count)).contains(Int(d.port))) else { throw no("The server must be host:port.", "For example proxy.example.com:1080, with no user name.") }
        }
        if c.kind == "ssh", let p = peers.first(where: { $0.id == c.endpoint }), p.hosts.isEmpty || !p.hosts.allSatisfy(Self.isHost) { throw no("That Mac has no usable SSH name.", "MacAgentHelper show macs") }
        if let f = c.secretFile, !f.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) { throw no("That is not the name of an added file.", "MacAgentHelper vpn show") }
        if whole, let t = todo(c, peers) { throw Failure(.notMet, "The VPN was not turned on. \(t.what)", fix: t.id == "engine" ? "Use another kind until then: MacAgentHelper vpn configure --kind ssh --endpoint <Mac>" : t.who == "person" ? "Ask the owner: the main window → VPN." : "MacAgentHelper vpn configure --help") }
    }
    private static func isHost(_ h: String) -> Bool {
        let p = h.split(separator: "@", omittingEmptySubsequences: false)
        guard p.count <= 2, let name = p.last, (try? Destination(String(name), 22)) != nil else { return false }
        return p.count == 1 || !p[0].isEmpty && !p[0].hasPrefix("-") && p[0].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    // MARK: Doing it
    private func halt() {
        watcher?.cancel(); watcher = nil; way?.stop(); way = nil
        forget(); outage = nil; wasUp = false; everUp = false; provenAt = nil
    }
    /// `asked`: somebody waits for this change and hears of anything that stands in its way.
    private func apply(_ all: Config, asked: Bool = false) async {
        let c = all.proxy, on = c.enabled && c.kind != "none"
        halt(); portTrouble = nil; deskTrouble = nil; trouble = nil; tidied = Date()
        var plan = Gate.Plan(); plan.on = on; plan.direct = !c.blockIfDown; plan.apps = c.routesByApp ? Set((c.apps ?? []).compactMap(VPNApp.init)) : nil
        if c.isChosen { let here = await apps(); plan.chosen = .init(through: Set(c.through ?? []), without: Set(c.without ?? []), browsers: Self.browsers(here), others: Self.others(here), web: (try? SplitRules(c.web ?? [])) ?? .none, providers: Set(c.chosenProviders)) }
        // By app, all the makers' sites count: which one an app uses can change.
        let good = try? SplitRules(Self.sites(c))
        // A list we cannot read must not open the way for the sites that were on it.
        plan.sites = good ?? (try? SplitRules(Self.sites(c).filter { (try? SplitRules([$0])) != nil } + VPNVendor.allCases.flatMap(\.sites))) ?? .none
        gate.start(plan)                                    // from here chosen connections use the VPN or fail
        let old = listen(c, asked: asked)                    // the new ports first. The old ones close when nothing points at them any more
        if on, plan.apps == nil, gate.asksDesktop { await point(); desktopLeft = false } else {
            desktop = nil
            // When macOS wants an administrator, the setting stays until a person says yes. It then only sends the sites here, and they go direct.
            do { try await parts.desktop.restore(); desktopLeft = false } catch ProxyError.turnedDown { desktopLeft = true } catch { deskTrouble = Self.failure(error); desktopLeft = true }
        }
        old.forEach { $0.stop() }
        guard on else { return }
        do {
            if good == nil, !Self.sites(c).isEmpty { throw Failure(.usage, "The list of sites could not be read.", fix: "Choose the providers again in the main window → VPN.") }
            if let t = todo(c, all.peers) { throw Failure(.notMet, t.what) }; way = try makeWay(c, all.peers)
        } catch { trouble = Self.failure(error); gate.set(.down); return }
        place = parts.net.place; woke = false
        gate.use(way); way?.start { [bell] in bell.ring() }; watch()
    }
    private static func sites(_ c: ProxyConfig) -> [String] {
        if c.isChosen { var all = c.web ?? []; for v in (c.through ?? []).isEmpty ? [] : c.chosenProviders { all += v.sites.filter { !all.contains($0) } }; return all }
        guard c.routesByApp else { return c.domains }
        var all = VPNVendor.allCases.flatMap(\.sites); all += c.domains.filter { !all.contains($0) }; return all
    }
    private func makeWay(_ c: ProxyConfig, _ peers: [PeerSpec]) throws -> any VPNExit {
        switch c.kind {
        case "ssh": hosts.set(Self.hosts(c, peers)); return ChildExit.ssh(hosts: { [hosts] in hosts.now }, journal: parts.journal)
        case "wireguard":
            let keys = parts.keys, name = c.secretFile ?? "", allowed = Self.sites(c)
            return ChildExit.wireguard(parts.engine, sites: allowed, journal: parts.journal, pace: parts.pace) { try keys.wireguard(name) }
        default: let at = try Destination(authority: c.endpoint ?? ""); return ServerExit(at, http: c.kind == "http", login: try c.secretFile.map { try parts.keys.login($0, for: at) }, dial: parts.dial)
        }
    }
    /// Tells macOS to ask our proxy file which connections to send here. The address changes with the list, so no app goes on with an old one.
    /// With a yes or no for each app the address never changes: at each change of it macOS asks for an administrator.
    private var pacURL: String? { ports.first(where: { $0.app == nil }).map { "http://127.0.0.1:\($0.port)/proxy.pac" + (gate.tellsApart ? "" : "?\(EngineBuild.sum(Data(gate.pac(0).utf8)).prefix(8))") } }
    private func point() async {
        guard let to = pacURL else { return }
        do { desktop = try await parts.desktop.install(to); deskTrouble = nil } catch { deskTrouble = Self.failure(error) }
    }
    private func wanted(_ c: ProxyConfig) -> [(UInt16, VPNApp?)] {
        guard c.kind != "none", (1024...65000).contains(c.localPort) else { return [] }
        return [(UInt16(c.localPort), nil)] + VPNApp.routable.map { (UInt16($0.port(from: c.localPort)!), $0) }
    }
    private func missing(_ c: ProxyConfig) -> [(UInt16, VPNApp?)] { wanted(c).filter { w in !ports.contains { $0.app == w.1 && ($0.port == w.0 || w.1 == nil && desktopFor == c.localPort) } } }
    /// Opens what is needed and gives back what is not needed any more, still open.
    private func listen(_ c: ProxyConfig, asked: Bool) -> [Listener] {
        let want = wanted(c), new = missing(c), before = ports, desk = desktopFor; var old: [Listener] = []
        ports.removeAll { p in if want.contains(where: { w in w.1 == p.app }), !new.contains(where: { $0.1 == p.app }) { return false }; old.append(p); return true }
        if want.isEmpty, c.kind != "none" { portTrouble = Failure(.usage, "The local port is not usable.", fix: "Choose one from 1024 to 65000 in the main window → VPN.") }
        var tries = 10
        for (n, app) in new {
            // Connections that are just ending hold their port for a moment longer, so one that is taken gets half a second in all.
            func open(_ n: UInt16) -> Listener? { while true { if let l = try? Listener(port: n, app: app, gate: gate, dial: parts.dial, asker: parts.asker) { return l }; guard tries > 0 else { return nil }; tries -= 1; usleep(50_000) } }
            // macOS is told the desktop port, so after a restart any other will do. An app that is already running knows only its own.
            if let l = open(n) ?? (app == nil && !asked ? open(0) : nil) { ports.append(l); if app == nil { desktopFor = c.localPort } }
            else { portTrouble = Failure(.failed, "Another program uses port \(n), so \(app?.title ?? "desktop apps") cannot use the VPN.", fix: "Quit that program, then turn the VPN off and on.") }
        }
        // A change that cannot be made whole is not made: the old ports were never closed, so going back needs nothing opened.
        if asked, portTrouble != nil, !old.isEmpty { old = ports.filter { p in !before.contains { $0 === p } }; ports = before; desktopFor = desk }
        gate.own((ports + old).map(\.port)); return old
    }
    private static func failure(_ e: Error) -> Failure { (e as? Failure) ?? Failure(.failed, "The VPN could not be started.", retry: "safe") }

    // MARK: A new network
    private func moved(woke w: Bool) {
        guard way != nil, !stopped else { return }; woke = woke || w
        // A network that comes and goes gets one new link when it has been quiet for a moment, and never one straight after another.
        let wait = max(parts.calm, parts.spacing - Date().timeIntervalSince(freshened)); soon?.cancel()
        soon = Task { if (try? await Task.sleep(for: .seconds(wait))) != nil { await freshen() } }
    }
    private func freshen() async {
        await enter(); defer { leave() }; let now = parts.net.place
        guard let way, !stopped, !now.isEmpty, woke || now != place else { return }          // no network yet: it says when there is one
        place = now; woke = false; freshened = Date(); links += 1; forget(); wasUp = false
        gate.set(.connecting); way.refresh(); watcher?.cancel(); watch()
    }

    // MARK: Is it working
    /// Looks when it starts, when a connection fails and until it is back. Nothing runs while all is well.
    private func watch() {
        watcher = Task { [weak self, bell] in
            var pause = 1.0, misses = 0
            while !Task.isCancelled {
                guard let up = await self?.look(misses) else { return }
                if up { pause = 1; misses = 0; await bell.wait(await self?.nextCheck); try? await Task.sleep(for: .milliseconds(300)) } else { misses += 1; await bell.wait(pause); pause = min(30, pause * 2) }
            }
        }
    }
    /// Keep checking while a task has an open connection or made a request recently.
    private var nextCheck: Double? { gate.checkingTasks ? 60 : seenExit?.same == false ? nil : 300 }
    /// Nil when it was turned off meanwhile.
    private func look(_ misses: Int, manual: Bool = false) async -> Bool? {
        guard let way, !Task.isCancelled else { return nil }
        var observed: VPNReport.Exit?
        let link = links                      // the same way out gets a new link on another network, and what was seen over the old one says nothing about it
        if way.ready {
            let found: Sighting? = await withTaskGroup(of: Sighting.self) { g in
                for u in parts.sites.exit { g.addTask { [checker] in await checker.see(u, as: nil, force: true) } }
                var good: Sighting?; for await s in g { if s.route == .vpn, s.address != nil { good = s; g.cancelAll(); break } }; return good
            }
            guard self.way === way, links == link, !Task.isCancelled else { return nil }
            if let found {
                let own = await checker.own()
                guard self.way === way, links == link, !Task.isCancelled else { return nil }
                observed = VPNReport.Exit(address: found.address, code: found.code, at: Date(), same: Checker.same(found.address, own))
            }
        }
        if let exit = observed {
            // A direct reply can disappear even while the routed address stays the same.
            let changed = seenExit?.address != exit.address || seenExit?.same != exit.same
            if changed { forget() }
            seenExit = exit
            let first = changed || gate.state.health != .up || !wasUp || checks.contains { $0.seenBy == "vendor" && $0.route == .vpn && $0.address != exit.address }
            gate.set(.up, verifiedUS: exit.same == false && exit.code == "US"); outage = nil; wasUp = true; everUp = true; if exit.same == false { provenAt = exit.at }
            if first && !manual { Task { await self.proveVendors() } }
        } else {
            forget()
            // Only when the VPN itself is gone does a connection's way change. A check site that says nothing is not proof of that.
            if way.fault != nil || !way.ready && (wasUp || misses >= 1) || way.lost && misses >= 1 {
                gate.set(.down)
                if everUp, outage == nil { outage = .init(at: Date(), direct: !(await store.value.proxy.blockIfDown)) }
            }
        }
        return observed != nil
    }
    /// An old address must not look like the exit now, nor must a check that is still on its way.
    private func forget() { seenExit = nil; checks = []; forgot += 1; gate.set(gate.state.health) }
    private func proveAll() async {
        guard let way else { return }
        if await look(0, manual: true) == true, self.way === way { await proveVendors() }
    }
    /// The same path a real connection takes, for each chosen app and maker.
    private func proveVendors() async {
        guard let way, let exit = seenExit else { return }; let was = forgot
        let c = await store.value.proxy
        let mine = c.isChosen ? VPNApp.allCases.filter { c.through?.contains($0.id) == true } : [], chosen = c.isChosen ? VPNVendor.allCases : c.routesByApp ? VPNVendor.allCases : VPNVendor.chosen(in: c.domains), apps = c.routesByApp ? VPNApp.routable.filter { c.apps?.contains($0.id) == true } : VPNApp.routable
        let pro = c.chosenProviders, pairs: [(VPNApp?, VPNVendor)] = c.isChosen ? mine.flatMap { a in a.vendors.filter(pro.contains).map { (a, $0) } } : (c.routesByApp ? [] : chosen.map { (nil, $0) }) + apps.flatMap { a in a.vendors.filter(chosen.contains).map { (a, $0) } }
        let all = await withTaskGroup(of: (Int, VPNReport.Check).self) { g in
            for (i, (app, v)) in pairs.enumerated() { g.addTask { [checker, parts] in
                let s = await checker.see(parts.sites.vendor(v), as: app?.takesVariables == false ? nil : app, bundle: app?.takesVariables == false ? app?.bundles.first : nil), address = v.mirror == nil && s.route == .vpn ? exit.address : s.address
                return (i, .init(app: app?.id, vendor: v, route: s.route, through: s.route == .vpn && address != nil && address == exit.address && exit.same == false, address: address, code: v.mirror == nil ? exit.code : s.code, at: Date(), seenBy: v.mirror == nil ? "exit" : "vendor"))
            } }
            var out: [(Int, VPNReport.Check)] = []; for await x in g { out.append(x) }; return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        if self.way === way, forgot == was { checks = all }
    }

    // MARK: Saying it
    /// Chosen apps that were opened while the helper was away and have not come to us since. Chrome was seen to go direct like that for as long as it was watched.
    private func strays(_ c: VPNChoices) -> [String] {
        let open = gate.strays.isEmpty ? [] : gate.keepStrays(parts.open.isOpen)
        return c.apps.filter { a in a.through && open.contains { $0.id == a.id } }.map(\.title)
    }
    private func report() async -> ProxyStatus {
        let all = await store.value, c = all.proxy, need = todo(c, all.peers), choices = await choices(c), (health, on) = gate.state
        // Proven only by a check that came back from another address than this Mac's own.
        // Until macOS asks us about the chosen websites, browsers go round the VPN, however well it works. That earns no tick.
        let round = on && gate.asksDesktop && (pacURL.flatMap(parts.desktop.isTold) == false || desktop.map { d in d.on.isEmpty || d.left.contains { $0.why.hasPrefix(Self.needs) } } != false)
        let strays = on && gate.asksDesktop ? strays(choices) : []
        let again = strays.isEmpty ? nil : VPNReport.Todo("reopen", "person", "Quit and reopen \(strays.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))), which may still connect without the VPN.")
        let proven = on && problem == nil && health == .up && seenExit?.same == false && !round && strays.isEmpty
        let state: VPNReport.State = problem != nil ? .failed : !on ? (need == nil ? .off : .notSetUp) : way?.fault != nil && health != .up ? .failed : health == .up ? (proven ? .on : .unknown) : health == .connecting ? .connecting : c.blockIfDown ? .stopped : .direct
        let engine = c.kind == "wireguard" ? parts.engine.report : .init("not_needed")
        let clock = { (d: Date) in d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "en_GB"))) }
        let listening = c.kind != "none" && ports.count == 1 + VPNApp.routable.count
        let desk = c.routesByApp || !gate.asksDesktop || desktop?.on.isEmpty == false, blocked = c.blockIfDown && listening && desk && deskTrouble == nil, before = provenAt.map { " Last proven \(clock($0))." } ?? ""
        let traffic: VPNReport.Traffic = switch state {
        case .off, .notSetUp: .init("off", "VPN off")
        case .on: .init("vpn", "Proxy checked \(provenAt.map(clock) ?? "")")
        case .unknown: .init("unconfirmed", "Route unconfirmed")
        case .connecting: .init("waiting", "Connecting · selected sites wait" + (c.blockIfDown ? "" : ", and go direct if it fails"))
        case .direct: .init("direct", "VPN unavailable · selected sites go direct")
        case .stopped, .failed: blocked ? .init("blocked", "VPN unavailable · selected sites blocked") : !c.blockIfDown && health == .down ? .init("direct", "VPN unavailable · selected sites go direct") : .init("unconfirmed", c.blockIfDown ? "VPN failed · blocking unconfirmed" : "Route unconfirmed")
        }
        var note: String?
        switch state {
        case .failed: let f = problem ?? way?.fault; note = f.map { [$0.message, $0.fix.map { $0.hasSuffix(".") ? $0 : $0 + "." }, on && !blocked ? traffic.text + "." : nil].compactMap(\.self).joined(separator: " ") }
        case .on: note = seenExit.map { e in [e.country ?? "Country unknown", e.address, clock(e.at)].compactMap(\.self).joined(separator: " · ") }
        case .unknown: note = traffic.text + (round && seenExit?.same == false ? ". " + ((desktop?.left.first { $0.why.hasPrefix(Self.needs) } ?? desktop?.left.first)?.why ?? "Couldn’t check the proxy settings. Review Network settings.") : seenExit?.same == true ? ". Same address as without the VPN." : seenExit?.same == nil && seenExit != nil ? ". No direct address was available for comparison." : ".") + before
        case .connecting: note = traffic.text + "."
        case .stopped, .direct: note = traffic.text + "." + before
        case .off, .notSetUp: if c.kind == "wireguard", engine.state != "ready" { note = engine.note }
        }
        func app(_ a: VPNApp) -> VPNReport.App {
            let chosen = c.isChosen ? c.through?.contains(a.id) == true : c.routesByApp ? c.apps?.contains(a.id) == true : a.vendors.contains { VPNVendor.chosen(in: c.domains).contains($0) }
            let last = c.isChosen || a.takesVariables ? gate.last(a.id) : gate.last(nil).flatMap { l in l.vendor.map(a.vendors.contains) == true ? l : nil }
            let state = !on || !chosen ? "off" : last.map { ["vpn": "through", "direct": "direct"][$0.route.rawValue] ?? "stopped" } ?? "waiting"
            return .init(a, chosen: chosen, state: state, port: a.port(from: c.localPort), last: last)
        }
        let vendors = VPNVendor.allCases.map { v in VPNReport.Vendor(v, chosen: (c.isChosen ? c.chosenProviders : VPNVendor.chosen(in: c.domains)).contains(v)) }
        var r = VPNReport(on: c.enabled && c.kind != "none", proven: proven, checkedAt: provenAt, traffic: traffic, listening: listening, returned: gate.returned, state: state, note: note, todo: need ?? again, by: c.isChosen ? "chosen" : c.routesByApp ? "apps" : "vendors", ifDown: c.blockIfDown ? "stop" : "direct", apps: VPNApp.allCases.map(app), vendors: vendors, exit: seenExit, checks: checks, desktop: desktop, engine: engine, outage: outage)
        r.choices = choices; if c.kind == "wireguard", c.secretFile != nil { r.file = .init(provider: c.title.isEmpty ? "WireGuard" : Text.safe(c.title, max: 40), code: c.fileFrom) }; if c.kind == "ssh" { r.server = c.endpoint }
        var s = ProxyStatus(state: state.older, provider: c.kind == "none" ? nil : c.title.isEmpty ? Self.kinds[c.kind] : Text.safe(c.title), domains: c.isChosen ? c.web ?? [] : c.domains, exitIP: proven ? seenExit?.address : nil, checkedAt: provenAt, blockIfDown: c.blockIfDown,
                            covers: on ? r.apps.filter(\.chosen).map(\.title) : [], message: note ?? need?.what ?? "")
        s.vpn = r; s.takenAt = Date(); return s
    }
    private static let kinds = ["wireguard": "WireGuard", "socks5": "Proxy (SOCKS5)", "http": "Proxy (HTTP)", "ssh": "Through another Mac"]
}
/// The names of the Mac to go through, as they are now. Read by the tunnel's own queue before each start.
final class Hosts: @unchecked Sendable {
    private let lock = NSLock(); private var all: [String] = []
    var now: [String] { lock.lock(); defer { lock.unlock() }; return all }
    func set(_ h: [String]) { lock.lock(); all = h; lock.unlock() }
}
