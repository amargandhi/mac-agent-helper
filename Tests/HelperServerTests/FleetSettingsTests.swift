import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// Keep awake of a made-up Mac. It does what PowerKit does with a choice, and holds nothing.
private actor StandAwake: PowerService, AwakeService {
    var r: AwakeReport, acts: [(AwakeAct, AwakeWho)] = []; let offers: [AwakeChoice]
    init(battery: Bool, offers: [String]) { r = AwakeReport(at: .now, state: .idle, word: "Automatic", until: nil, mac: false, display: false, mode: .auto, pause: nil, rulesPaused: false, reasons: [], others: [], rules: [], settings: .init(), preset: nil, hasBattery: battery); r.screen = AwakeScreen(want: .off, on: false, offAfter: nil); self.offers = offers.map { AwakeChoice(id: $0, kind: String($0.prefix { $0 != ":" }), title: $0, now: .yes) } }
    /// As a version from before the screen's three choices: it neither says nor knows them.
    func becomeOlder() { r.screen = nil }
    func status() async -> AwakeStatus { var s = AwakeStatus(mode: r.mode, modeUntil: nil, holds: [], otherHolders: [], awake: r.mac, note: nil); s.report = r; return s }
    func setMode(_ m: AwakeMode, until: Date?) async throws { r.mode = m }
    func holdOwner(_ id: String) async -> String? { nil }
    func hold(id: String, reason: String, by: String, who: String, proof: String, pid: Int32?, until: Date, agent: Int32?) async throws -> Hold { throw Failure(.failed, "none") }
    func release(_ id: String) async throws -> Hold { throw Failure(.failed, "none") }
    func tick(agentsBusy: Bool) async -> [Hold] { [] }
    func report() async -> AwakeReport { r }; func feed(_ f: AwakeFeed) async {}
    func act(_ a: AwakeAct, by who: AwakeWho) async throws -> AwakeDone {
        acts.append((a, who))
        switch a {
        case .mode(let m): r.mode = m
        case .set(let n, _) where r.screen == nil && AwakeReport.workNames.contains(n): throw Failure(.usage, "Set display, battery, low-power, notify, duration or drives. Nothing was changed.")
        case .set(let n, let v): switch n { case "screen": r.settings.screen = .init(rawValue: v.string!)!; case "after": r.settings.after = v.double!; case "answer": r.settings.answer = v.double!; case "quiet": r.settings.quiet = v.double!
            case "commands": r.settings.commands = v.bool!; case "remote": r.settings.remote = v.bool!; case "builds": r.settings.builds = v.bool!; case "strong": r.settings.strong = v.bool!; case "mains_only": r.settings.mainsOnly = v.bool!; case "disks": r.settings.disks = v.bool!
            case "display": r.settings.screen = v.bool! ? .on : .off; case "battery": r.settings.battery = v.double.map(Int.init); case "low_power": r.settings.lowPower = v.bool!; default: break }
        case .start: r.reasons.append(AwakeReason(id: "s_\(r.reasons.count)", kind: "session", title: "Timer", by: who.person ? "owner" : who.by, proof: who.proof, display: false, state: .active))
        case .end("sessions"): r.reasons.removeAll { $0.by == "owner" }
        case .pause("rules"): r.rulesPaused = true
        case .resume("rules"): r.rulesPaused = false
        case .ruleAdd(let n, _, _): r.rules.append(AwakeRule(id: "r_\(r.rules.count)", name: n, when: [], display: nil, state: .waiting, by: who.by, at: .now))
        default: throw Failure(.notFound, "none")
        }
        return AwakeDone("Fine.")
    }
    func choices() async -> [AwakeChoice] { offers }; func processes(named q: String) async -> [AwakeChoice] { [] }; func transfers(in folder: URL) async -> [AwakeChoice] { [] }
    func changes() async -> AsyncStream<Void> { AsyncStream { _ in } }
}
/// A VPN that is only its settings. Nothing is ever connected.
private actor StandVPN: ProxyService {
    static let secrets = ["surfshark-uk-0451.conf", "cEtRiVaTeKeYoFaMaDeUpFiLe=", "203.0.113.77", "vpn-login-name"]
    var c = ProxyConfig(), key = StandVPN.secrets[1], isOlder = false; let installed: Set<String>
    /// As 1.0.0: no choice of providers.
    func older() { isOlder = true }
    init(file: Bool, installed: Set<String>) { self.installed = installed; if file { c.kind = "wireguard"; c.secretFile = Self.secrets[0]; c.title = "Surfshark"; c.fileFrom = "GB" }; c.by = "chosen"; c.through = ["claude"]; c.web = ["claude.ai"] }
    func status(check: Bool) async -> ProxyStatus {
        let bare = c.kind == "none"; var s = ProxyStatus(state: bare ? .notConfigured : c.enabled ? .on : .off, provider: bare ? nil : c.title, domains: c.web ?? [], exitIP: c.enabled ? Self.secrets[2] : nil, checkedAt: nil, blockIfDown: c.blockIfDown, covers: [], message: "")
        var v = VPNReport(on: c.enabled, proven: c.enabled, checkedAt: nil, traffic: .init(c.enabled ? "vpn" : "off", ""), listening: true, returned: nil, state: bare ? .notSetUp : c.enabled ? .on : .off, note: nil, todo: bare ? .init("kind", "agent", "Choose how this Mac reaches the VPN.") : nil, by: "chosen", ifDown: c.blockIfDown ? "stop" : "direct", apps: [], vendors: [], exit: c.enabled ? .init(address: Self.secrets[2], code: "GB", at: .now, same: false) : nil, checks: [], desktop: nil, engine: .init("ready"), outage: nil)
        v.choices = await choices(all: false); if c.secretFile != nil { v.file = .init(provider: c.title, code: c.fileFrom) }; if c.kind == "ssh" { v.server = c.endpoint }
        s.vpn = v; return s
    }
    func configure(_ change: @escaping @Sendable (inout ProxyConfig) throws -> Void) async throws -> ProxyStatus { let on = c.enabled; try change(&c); c.enabled = on; return await status(check: false) }
    func choose(_ change: VPNChange) async throws -> ProxyStatus {
        if let odd = change.apps.keys.first(where: { !installed.contains($0) }) { throw Failure(.notFound, "\(odd) was not found on this Mac. Nothing was changed.") }
        return try await configure { change.apply(to: &$0, browsers: []) }
    }
    func importSecret(from f: URL) async throws -> String { Self.secrets[0] }
    func set(on: Bool) async throws -> ProxyStatus { guard !on || c.kind != "none" else { throw Failure(.notMet, "Choose how this Mac reaches the VPN. Nothing was changed.") }; c.enabled = on; return await status(check: false) }
    func choices(all: Bool) async -> VPNChoices { let t = Set(c.through ?? []); var v = VPNChoices(active: true, apps: installed.sorted().map { .init(id: $0, title: $0, kind: .agent, through: t.contains($0), start: "app", path: "/Applications/\($0).app") }, sites: (c.web ?? []).map { .init($0, through: true) }, setting: .off, more: 0); if !isOlder { v.providers = VPNVendor.allCases.map { .init($0, through: c.chosenProviders.contains($0)) } }; return v }
}
/// Every word that went from one Mac to another, in both directions.
private final class Wire2: @unchecked Sendable { private let lock = NSLock(); private var all: [(to: String, verb: String, text: String)] = []
    func add(_ to: String, _ verb: String, _ v: some Encodable) { let t = (try? Wire.encoder().encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? ""; lock.withLock { all.append((to, verb, t)) } }
    var said: [(to: String, verb: String, text: String)] { lock.withLock { all } }; func clear() { lock.withLock { all = [] } } }

/// Three helpers in folders of their own, joined the way SSH joins them. Each asks the others back.
private final class Three: @unchecked Sendable {
    struct Mac { let id: String, w: World, folder: URL, ctx: HelperContext, server: HelperServer, awake: StandAwake, vpn: StandVPN }
    let macs: [Mac], wire = Wire2(); private let lock = NSLock(); private var _away: Set<String> = [], _asleep: Set<String> = [], _change: [String: @Sendable (Answer) -> Answer] = [:], _denies = false
    var away: Set<String> { get { lock.withLock { _away } } set { lock.withLock { _away = newValue } } }
    var asleep: Set<String> { get { lock.withLock { _asleep } } set { lock.withLock { _asleep = newValue } } }
    /// Answers of one Mac as another version of it would give them.
    var change: [String: @Sendable (Answer) -> Answer] { get { lock.withLock { _change } } set { lock.withLock { _change = newValue } } }
    var denies: Bool { get { lock.withLock { _denies } } set { lock.withLock { _denies = newValue } } }      // the first Mac says that nobody asked it
    subscript(id: String) -> Mac { macs.first { $0.id == id }! }
    static let ids = ["pro", "mini", "air"]

    static func uuid(_ id: String) -> String { "00000000-0000-4000-8000-00000000000\(ids.firstIndex(of: id)!)" }
    /// The last word of a Mac before it sleeps, and the first after.
    func says(_ id: String, _ s: MacLife.State, _ n: Int64) async throws { if s == .asleep { asleep.insert(id) } else { asleep.remove(id) }; try await self["pro"].server.hub.heard(LifeWord(n: n, state: s, because: s == .asleep ? .lid : nil, uuid: Self.uuid(id)), via: id) }

    /// A round of readings that began now. One that was under way is let finish first.
    func round() async { for _ in 0..<4 { await self["pro"].server.hub.refreshPeers(); try? await Task.sleep(for: .milliseconds(40)) } }

    init() async throws {
        var all: [Mac] = []
        for id in Self.ids {
            let w = World(), folder = URL(fileURLWithPath: "/tmp/ahf-" + UUID().uuidString.prefix(8)); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let c = try ConfigStore(url: folder.appending(path: "config.json")); try await c.update { $0.startedNew = nil; $0.macID = id; $0.macTitle = id.capitalized; $0.peers = Self.ids.filter { $0 != id }.map { PeerSpec(id: $0, title: $0.capitalized, hosts: [$0], uuid: Self.uuid($0)) } }
            let ctx = HelperContext(config: c, db: try Database(path: folder.appending(path: "h.sqlite").path)), awake = StandAwake(battery: id != "mini", offers: ["agent:any", "drive:\(id)", "power:ac", "net:"]), vpn = StandVPN(file: id != "air", installed: id == "mini" ? ["claude"] : ["claude", "codex"])
            let s = Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: awake, storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: FakeHistory(w: w), proxy: vpn, mailbox: nil)
            all.append(Mac(id: id, w: w, folder: folder, ctx: ctx, server: try await HelperServer(ctx, services: s, socket: folder.appending(path: "s").path, facts: folder.appending(path: "facts.json"), peers: FakePeers(info: Rig.agent)), awake: awake, vpn: vpn))
        }
        macs = all
        for m in macs {
            m.w.linkTo = { [unowned self] to, r in
                guard !away.contains(to), !asleep.contains(to) else { throw Failure(.peerDown, "\(to) did not answer. It may be asleep or on another network.", retry: "safe") }
                var r = r; r.caller.viaPeer = m.id; r.caller.proof = "claimed"; wire.add(to, r.verb, r)
                if denies, r.args["check"]?.string == "owner" { return Answer(req: r.id, outcome: .notDone, error: Failure(.notFound, "The owner did not ask for that from this Mac.")) }
                var a = await self[to].server.router.answer(r, peer: Rig.far); if let f = change[to] { a = f(a) }; wire.add(m.id, r.verb, a); return a
            }
            m.w.peersNow = { [unowned self] in await pictures(besides: m.id) }
        }
        for m in macs { await m.server.hub.refreshAwake(); await m.server.hub.refreshProxy() }; for m in macs { await m.server.hub.refreshPeers() }
    }
    private func pictures(besides me: String) async -> [MacSnapshot] {
        var out: [MacSnapshot] = []
        for m in macs where m.id != me { var s = await m.server.hub.me(); s.state = away.contains(m.id) || asleep.contains(m.id) ? .lastKnown : .live; if asleep.contains(m.id) { s.life = MacLife(state: .asleep, because: .lid, at: .now) }; out.append(s) }; return out
    }
    func ask(_ verb: String, _ args: [String: JSONValue], as p: PeerInfo = Rig.app, id: String = "r_" + UUID().uuidString.prefix(6)) async -> Answer { await self["pro"].server.router.answer(Request(id: id, verb: verb, args: args, caller: Caller(agent: "claude", run: "s1", pid: 1)), peer: p) }
    /// What a screen does: reads the settings, and sends the act of one with its new value.
    func settings(_ about: String, _ more: [String: JSONValue] = [:]) async throws -> FleetSettings { try Wire.decode(FleetSettings.self, from: #require(await ask("fleet-settings", ["about": .string(about)].merging(more) { $1 }).data)) }
    func press(_ id: String, _ new: JSONValue, on to: FleetTarget = .all, as p: PeerInfo = Rig.app) async throws -> FleetOutcome {
        let v = try #require(try await settings(id.hasPrefix("vpn") ? "vpn" : "awake")[id], "no \(id)"); return try #require(FleetOutcome(await ask(v.act.verb, v.act.args(new, on: to), as: p)))
    }
    func level(_ l: AgentAccess, on id: String) async { let a = await self[id].server.router.answer(Request(verb: "setup-set", args: ["action": "set", "values": .object(["access.level": .string(l.rawValue)])], caller: Caller(agent: "owner", pid: 1)), peer: Rig.app); #expect(a.error == nil, "\(a.text)") }
    func done() { for m in macs { m.w.linkTo = nil; m.w.peersNow = nil; m.server.stop(); try? FileManager.default.removeItem(at: m.folder) } }
}
private extension FleetOutcome { var results: [String: FleetResult] { Dictionary(uniqueKeysWithValues: macs.map { ($0.id, $0.result) }) } }

@Suite struct FleetSettingsTests {
    @Test func oneChangeForAllAndEachMacKnowsItsOwnerDidIt() async throws {
        let t = try await Three(); defer { t.done() }
        let a = try await t.press("awake.mode", "on"); #expect(a.results == ["pro": .done, "mini": .done, "air": .done], "\(a.macs)"); #expect(a.again.isEmpty)
        for m in t.macs { #expect(await m.awake.r.mode == .on, "\(m.id)"); #expect(await m.awake.acts.last?.1.person == true, "\(m.id)") }
        let v = try #require(a.settings?["awake.mode"]); #expect(v.state == .same && v.value == "on" && v.macs.map(\.mac) == ["pro", "mini", "air"])
        // Each one keeps its own list of changes, so each can be taken back there.
        for m in t.macs { #expect(try await m.server.hub.setupStore.history(limit: 5).allSatisfy(\.person)) }
        // The same choices for one, or for a few: answered in the same way.
        let b = try await t.press("awake.mode", "off", on: .macs(["air"])); #expect(b.results == ["air": .done]); #expect(b.settings?["awake.mode"]?.state == .mixed)
        let c = try await t.press("awake.display", true, on: .macs(["pro", "mini"])); #expect(c.results == ["pro": .done, "mini": .done]); #expect(await t["air"].awake.r.settings.display == false)
    }
    @Test func whereTheyDifferAndOneThatWasAway() async throws {
        let t = try await Three(); defer { t.done() }
        _ = try await t.press("awake.display", true, on: .macs(["mini"])); var s = try await t.settings("awake"); #expect(s["awake.display"]?.state == .mixed && s["awake.display"]?.value == nil && s["awake.display"]?.on == ["mini"])
        try await t.says("air", .asleep, 1); await t.round(); s = try await t.settings("awake"); #expect(s.macs.map(\.state) == [.ready, .ready, .asleep])
        let a = try await t.press("awake.display", true); #expect(a.results == ["pro": .done, "mini": .done, "air": .asleep], "\(a.macs)"); #expect(a.again == ["air"]); #expect(a.settings?["awake.display"]?.state == .mixed, "it still differs")
        // Nothing waits for it: it comes back as it was, until somebody asks again.
        try await t.says("air", .here, 2); await t.round(); #expect(await t["air"].awake.r.settings.display == false); #expect(await t["air"].awake.acts.isEmpty)
        let b = try await t.press("awake.display", true, on: .macs(a.again)); #expect(b.results == ["air": .done] && b.settings?["awake.display"]?.state == .same); #expect(await t["mini"].awake.acts.count == 2, "the others are not asked twice")
        t.away = ["mini"]; let c = try await t.press("awake.mode", "off"); #expect(c.results["mini"] == .away)
    }
    /// A round of readings that began before a change comes in after it. It must not bring the old state back.
    @Test func aLateReadingDoesNotUndoWhatWasLearnt() async throws {
        let t = try await Three(); defer { t.done() }; let old = await t["air"].server.hub.me(), hub = t["pro"].server.hub
        var before = old; before.state = .live; let picture = before; t["pro"].w.peersNow = { try? await Task.sleep(for: .milliseconds(300)); return [picture] }
        async let round: Void = hub.refreshPeers(); try await Task.sleep(for: .milliseconds(60)); _ = try await t.press("awake.mode", "on", on: .macs(["air"])); _ = try await t.press("vpn.block_if_down", false, on: .macs(["air"])); 
        // Two changes at once start two rounds. Nobody is called silent for that.
        #expect(try await t.settings("awake").macs.first { $0.id == "air" }?.state == .ready); await round
        #expect(try await t.settings("awake")["awake.mode"]?.macs.contains(.init("air", "on")) == true); #expect(try await t.settings("vpn")["vpn.block_if_down"]?.macs.contains(.init("air", false)) == true)
    }
    @Test func aMacWithoutABatteryIsLeftOut() async throws {
        let t = try await Three(); defer { t.done() }
        #expect(try await t.settings("awake")["awake.battery_min"]?.macs.map(\.mac) == ["pro", "air"])
        let a = try await t.press("awake.battery_min", 40); #expect(a.results == ["pro": .done, "mini": .noBattery, "air": .done] && a.settings?["awake.battery_min"]?.value == 40, "\(a.macs)"); #expect(await t["mini"].awake.acts.isEmpty)
        #expect(await t.ask("awake-set", ["action": "set", "name": "battery", "value": 40, "on": "all"]).outcome == .complete)
        let b = try await t.press("awake.battery_min", .null); #expect(b.settings?["awake.battery_min"]?.state == .same); #expect(await t["pro"].awake.r.settings.battery == nil)
    }
    /// Every choice of Keep awake can be made for all Macs at once. Drives and shortcuts belong to one.
    @Test func whatCountsAsWorkOnAll() async throws {
        var s = AwakeSettings(); s.after = 1; s.answer = 1; s.quiet = 1; s.commands = false; s.remote = false; s.builds = false; s.strong = false; s.mainsOnly = true; s.disks = true; s.drives = ["d"]; s.screen = .work
        guard case .object(let kept) = Wire.value(s) else { Issue.record("no settings"); return }
        let t = try await Three(); defer { t.done() }; var f = try await t.settings("awake"), names = Set(f.values.compactMap { $0.act.args["name"]?.string }); if names.remove("screen") != nil { names.insert("screen_work") }
        #expect(names == Set(kept.keys).subtracting(["drives", "shortcuts"]), "\(names.symmetricDifference(kept.keys))")
        #expect(f["awake.screen"]?.choices == ["off", "work", "on"] && f["awake.screen"]?.value == "off" && f["awake.after"]?.value == 600)
        let new: [(String, JSONValue)] = [("awake.screen", "work"), ("awake.after", 1200), ("awake.answer", 0), ("awake.quiet", 1800), ("awake.commands", false), ("awake.remote", false), ("awake.builds", false), ("awake.strong", false), ("awake.disks", true)]
        for (id, v) in new { let a = try await t.press(id, v); #expect(a.results == ["pro": .done, "mini": .done, "air": .done] && a.settings?[id]?.state == .same && a.settings?[id]?.value == v, "\(id) \(a.macs)") }
        for m in t.macs { let s = await m.awake.r.settings; #expect(s.screen == .work && s.after == 1200 && s.answer == 0 && s.quiet == 1800 && !s.commands && !s.remote && !s.builds && !s.strong && s.disks, "\(m.id)") }
        // The mini has no battery, so only on mains means nothing there, however it is written.
        #expect(f["awake.mains_only"]?.macs.map(\.mac) == ["pro", "air"]); #expect(try await t.press("awake.mains_only", true).results == ["pro": .done, "mini": .noBattery, "air": .done])
        #expect(FleetOutcome(await t.ask("awake-set", ["action": "set", "name": "mains-only", "value": false, "on": "all"]))?.results["mini"] == .noBattery)
        // The two words for a screen that stays on say the same.
        #expect(try await t.press("awake.screen", "on", on: .macs(["air"])).settings?["awake.display"]?.on == ["air"]); f = try await t.settings("awake"); #expect(f["awake.screen"]?.state == .mixed)
    }
    /// An earlier version has no such choices. What it does is not guessed, and a change there says why it did not happen.
    @Test func anEarlierVersionIsLeftOutOfTheNewChoices() async throws {
        let t = try await Three(); defer { t.done() }; await t["mini"].awake.becomeOlder(); await t["mini"].server.hub.refreshAwake(); await t.round()
        let f = try await t.settings("awake"); for id in ["awake.after", "awake.commands", "awake.strong", "awake.disks"] { #expect(f[id]?.macs.map(\.mac) == ["pro", "air"], "\(id)") }
        #expect(f["awake.screen"]?.macs.map(\.mac) == ["pro", "mini", "air"] && f["awake.duration"]?.macs.count == 3)
        let a = try await t.press("awake.after", 1200); #expect(a.results == ["pro": .done, "mini": .older, "air": .done], "\(a.macs)"); #expect(a.again.isEmpty)
        #expect(try await t.press("awake.display", true).results["mini"] == .done, "what it knows still works")
    }
    @Test func screenChoiceWorksAcrossVersions() async throws {
        let t = try await Three(); defer { t.done() }
        await t["mini"].awake.becomeOlder(); await t["mini"].server.hub.refreshAwake(); await t.round()
        let work = try await t.press("awake.screen", "work")
        #expect(work.results == ["pro": .done, "mini": .older, "air": .done])
        for want in [AwakeScreen.Want.on, .off] {
            let result = try await t.press("awake.screen", .string(want.rawValue))
            #expect(result.results == ["pro": .done, "mini": .done, "air": .done])
            for mac in t.macs {
                #expect(await mac.awake.r.settings.screen == want)
                #expect(await mac.awake.acts.last?.1.person == true)
            }
        }
    }
    @Test func outOfRangeSecondsAreUnknown() async throws {
        let t = try await Three(); defer { t.done() }
        var f = try await t.settings("awake")
        for id in ["awake.duration", "awake.after", "awake.answer", "awake.quiet"] {
            let i = try #require(f.values.firstIndex { $0.id == id })
            f.values[i].macs = [.init("mini", .number(Double.greatestFiniteMagnitude))]
            f.values[i].state = .same
            #expect(Say.fleet(f).contains(id + ": unknown."))
        }
    }
    @Test func allMacsRejectPaddedSingleMacChoices() async throws {
        let t = try await Three(); defer { t.done() }
        for command: [String: JSONValue] in [
            ["action": " set ", "name": " drives ", "value": .array([]), "on": "all"],
            ["action": " lock ", "on": "all"], ["action": " saver", "on": "all"]
        ] {
            let answer = await t.ask("awake-set", command)
            #expect(answer.error?.code == .usage)
        }
        for mac in t.macs { #expect(await mac.awake.acts.isEmpty) }
    }
    @Test func sessionsAndRulesOnAll() async throws {
        let t = try await Three(); defer { t.done() }
        let a = FleetOutcome(await t.ask("awake-set", ["action": "start", "for_s": 3600, "on": "all"])); #expect(a?.settings?["awake.sessions"]?.on == ["pro", "mini", "air"]); let e = try await t.press("awake.sessions", false); #expect(e.settings?["awake.sessions"]?.on == [])
        let asked = try await t.settings("awake", ["choices": true]), shared = try #require(asked.choices); #expect(shared.map(\.id) == ["agent:any", "power:ac"], "\(asked.macs.map { "\($0.id) \($0.state)" }) \(shared.map(\.id))")
        #expect(FleetOutcome(await t.ask("awake-set", ["action": "rule-add", "name": "Work", "when": .array(["agent:any"]), "on": "all"]))?.results.values.allSatisfy { $0 == .done } == true)
        let p = try await t.press("awake.rules_paused", true, on: .macs(["mini"])); #expect(p.settings?["awake.rules_paused"]?.state == .mixed); let back = try await t.press("awake.rules_paused", false); #expect(back.settings?["awake.rules_paused"]?.value == false, "\(back.macs) \(back.settings?.macs.map { "\($0.id) \($0.state)" } ?? []) \(String(describing: back.settings?["awake.rules_paused"]))")
        // What belongs to one Mac is not for all of them.
        for bad: [String: JSONValue] in [["action": "end", "id": "s_1"], ["action": "rule-remove", "id": "r_0"], ["action": "undo"], ["action": "set", "name": "drives", "value": .array(["d1"])], ["action": "shortcut", "name": "timer", "value": "ctrl+k"], ["action": "lock"], ["action": "saver"]] { #expect(await t.ask("awake-set", bad.merging(["on": "all"]) { $1 }).error?.code == .usage, "\(bad)") }
        for (verb, args) in [("label", ["drive": "int", "label": "x"]), ("clear-need", ["id": "n_1"])] as [(String, [String: JSONValue])] { #expect(await t.ask(verb, args.merging(["on": .array(["mini"])]) { $1 }).error?.code == .usage, "\(verb)") }
        #expect(await t.ask("awake-set", ["action": "mode", "mode": "off", "on": .array(["gone"]), "on_exact": true]).error?.code == .notFound); #expect(await t["pro"].awake.r.mode == .auto)
    }
    @Test func oneRefusesAndOneIsOlder() async throws {
        let t = try await Three(); defer { t.done() }
        // An older version does not know the word, or takes the owner for an agent. The rest goes on.
        t.change = ["mini": { a in Answer(req: a.req, outcome: .notDone, error: Failure(.usage, "There is no command called \"awake-set\". Nothing was done.")) }]
        let a = try await t.press("awake.mode", "on"); #expect(a.results == ["pro": .done, "mini": .older, "air": .done], "\(a.macs)")
        t.change = ["mini": { a in Answer(req: a.req, outcome: .notDone, error: Failure(.ownerOnly, "Manage access required. Agents on this Mac have run tasks. Nothing was done.")) }]
        #expect(try await t.press("vpn.on", true).results["mini"] == .older); t.change = [:]
        // It asks back and hears that nobody did it: refused, for the VPN too when agents may not do it there.
        await t.level(.tasks, on: "mini"); await t.level(.tasks, on: "air"); t.denies = true; let b = try await t.press("awake.mode", "off"); #expect(b.results == ["pro": .done, "mini": .refused, "air": .refused], "\(b.macs)")
        #expect(try await t.press("vpn.block_if_down", false).results["mini"] == .refused); #expect(await t["mini"].vpn.c.blockIfDown)
    }
    @Test func theVPNOnAll() async throws {
        let t = try await Three(); defer { t.done() }; for id in ["mini", "air"] { await t.level(.tasks, on: id) }       // the owner may, whatever agents may
        var s = try await t.settings("vpn"); #expect(s.macs.map(\.need) == [nil, nil, .file]); #expect(s["vpn.on"]?.macs.map(\.mac) == ["pro", "mini"])
        let on = try await t.press("vpn.on", true); #expect(on.results == ["pro": .done, "mini": .done, "air": .needsFile], "\(on.macs)"); #expect(on.settings?["vpn.on"]?.value == true)
        // What happens when it drops is for a person only, and it is the person who asks.
        #expect(try await t.press("vpn.block_if_down", false).results.values.allSatisfy { $0 == .done }); #expect(await t["air"].vpn.c.blockIfDown == false)
        let app = try await t.press("vpn.app/codex", true); #expect(app.results == ["pro": .done, "mini": .notInstalled, "air": .done] && app.settings?["vpn.app/codex"]?.state == .same, "\(app.macs)")
        _ = try await t.press("vpn.site/claude.ai", false, on: .macs(["pro"])); s = try await t.settings("vpn"); #expect(s["vpn.site/claude.ai"]?.state == .mixed && s["vpn.site/claude.ai"]?.on == ["mini", "air"])
        // Through another Mac, by its name. One with a file of its own keeps that, and none goes through itself.
        #expect(s["vpn.server"]?.macs.map(\.mac) == ["air"]); let way = try await t.press("vpn.server", "mini"); #expect(way.results == ["pro": .keepsFile, "mini": .itself, "air": .done], "\(way.macs)")
        #expect(await t["air"].vpn.c.endpoint == "mini"); #expect(await t["pro"].vpn.c.secretFile == StandVPN.secrets[0]); #expect(way.settings?["vpn.server"]?.value == "mini"); #expect(way.settings?.macs.allSatisfy { $0.need == nil } == true)
        #expect(try await t.press("vpn.on", false).settings?["vpn.on"]?.value == false)
    }
    /// By destination on every Mac at once. A Mac from before 1.0.1 has no such choice, so it is not shown for it.
    @Test func providersOnAll() async throws {
        let t = try await Three(); defer { t.done() }; for id in ["mini", "air"] { await t.level(.tasks, on: id) }; await t["air"].vpn.older(); await t["air"].server.hub.refreshProxy(); await t.round()
        let s = try await t.settings("vpn"), a = s["vpn.provider/anthropic"], gv = s["vpn.provider/google"]
        #expect(a?.macs.map(\.mac) == ["pro", "mini"], "\(String(describing: a?.macs.map(\.mac)))"); #expect(a?.value == true, "\(String(describing: a))"); #expect(gv?.value == false, "\(String(describing: gv))")
        let g = try await t.press("vpn.provider/google", true); #expect(g.results["pro"] == .done && g.results["mini"] == .done && g.settings?["vpn.provider/google"]?.value == true, "\(g.macs)")
        let mini = await t["mini"].vpn.c; #expect(mini.providers == ["anthropic", "google"] && mini.through == ["claude"])
    }
    /// Neither a key, a sign-in, a file, its name nor an address of the VPN is in anything one Mac says to another about a change, or in what is kept of it.
    @Test func noSecretOfTheVPNLeavesAMac() async throws {
        let t = try await Three(); defer { t.done() }; t.wire.clear()
        for (id, v) in [("vpn.on", true), ("vpn.block_if_down", true), ("vpn.app/claude", false), ("vpn.app/claude", true), ("vpn.site/claude.ai", true), ("vpn.server", "mini"), ("vpn.on", false)] as [(String, JSONValue)] { _ = try await t.press(id, v) }
        for bad: [String: JSONValue] in [["action": "configure", "secret_file": .string(StandVPN.secrets[0])], ["action": "allow"], ["action": "restore"]] { #expect(await t.ask("vpn", bad.merging(["on": "all"]) { $1 }).error?.code == .usage, "\(bad)") }
        #expect(await t.ask("vpn", ["action": "configure", "kind": "wireguard", "password": "x", "on": "all"]).error?.code == .usage); #expect(await t.ask("vpn-import", ["path": "/x.conf", "on": "all"]).error != nil)
        let asked = t.wire.said.filter { $0.verb == "vpn" }; #expect(asked.count > 10)
        // Requests carry only the choice. The address outside sites saw is in a Mac's own report, as in every picture it sends, and never in a request.
        for m in asked { for x in StandVPN.secrets where x != StandVPN.secrets[2] { #expect(!m.text.contains(x), "\(m.to) \(x)") } }
        for m in asked where m.text.contains("\"caller\"") { #expect(!m.text.contains(StandVPN.secrets[2]) && !m.text.contains("secret_file"), "\(m.text)") }
        let shown = String(decoding: try Wire.encoder().encode(try await t.settings("vpn")), as: UTF8.self); for x in StandVPN.secrets { #expect(!shown.contains(x), "\(x)") }
        for m in t.macs {
            let log = try await m.ctx.db.run("SELECT answer FROM server_request").compactMap { $0["answer"]?.string }.joined(), said = try await m.ctx.db.events(from: .distantPast).map(\.text).joined(separator: "\n")
            for x in [StandVPN.secrets[0], StandVPN.secrets[1], StandVPN.secrets[3]] { #expect(!log.contains(x) && !said.contains(x), "\(m.id) \(x)") }; #expect(!said.contains(StandVPN.secrets[2]))
        }
    }
    @Test func agentsMayDoNoMoreThanWithOneMac() async throws {
        let t = try await Three(); defer { t.done() }; await t.level(.tasks, on: "mini")
        await t.level(.manage, on: "pro"); let a = try await t.press("awake.mode", "off", as: Rig.agent); #expect(a.results["pro"] == .done && a.results["mini"] == .refused, "\(a.macs)")
        await t.level(.tasks, on: "pro"); #expect(await t.ask("awake-set", ["action": "mode", "mode": "on", "on": "all"], as: Rig.agent).error?.code == .ownerOnly); #expect(await t.ask("vpn", ["action": "on", "on": "all"], as: Rig.agent).error?.code == .ownerOnly)
        #expect(await t.ask("vpn", ["action": "configure", "block_if_down": false, "on": "all"], as: Rig.agent).error?.code == .ownerOnly); for m in t.macs { #expect(await m.vpn.c.blockIfDown); #expect(await !m.vpn.c.enabled) }
        // Saying owner is not enough, and what macOS asks an administrator for is not sent on at all.
        await t.level(.tasks, on: "air"); let liar = Caller(agent: "owner", run: "s9", pid: 1, proof: "owner", viaPeer: "pro", isApp: true)
        for args: [String: JSONValue] in [["action": "on"], ["action": "off"], ["action": "configure", "block_if_down": false], ["action": "configure", "kind": "none"], ["action": "allow"]] { let x = await t["air"].server.router.answer(Request(verb: "vpn", args: args, caller: liar), peer: Rig.far); #expect(x.error?.code == .ownerOnly, "\(args)") }
        #expect(!Who.isVouchable("vpn", ["action": "allow"]) && !Who.isVouchable("vpn", ["action": "restore"]) && !Who.isVouchable("vpn", ["action": "configure", "secret_file": "x"]) && !Who.isVouchable("vpn-import", ["path": "x"]))
    }
    /// It is read every few seconds while a page shows it, so it asks nobody and is small.
    @Test func whatOneReadCosts() async throws {
        let t = try await Three(); defer { t.done() }; t.wire.clear(); var size = 0; let began = ContinuousClock.now
        for _ in 0..<100 { for about in ["awake", "vpn"] { size = max(size, try Wire.encoder().encode(await t.ask("fleet-settings", ["about": .string(about)])).count) } }
        print("fleet-settings: \((ContinuousClock.now - began) / 200) each, at most \(size) bytes"); #expect(t.wire.said.isEmpty && size < 20_000)
    }
    @Test func inWords() async throws {
        let t = try await Three(); defer { t.done() }; _ = try await t.press("awake.display", true, on: .macs(["mini"])); t.away = ["air"]; await t.round()
        let a = await t.ask("fleet-settings", ["about": "awake"], as: Rig.agent); #expect(a.text.contains("awake.mode: auto.") && a.text.contains("awake.display: differs. Pro: off, Mini: on, Air: off.") && a.text.contains("Air: no answer. Last known"), "\(a.text)")
        #expect(await t.ask("fleet-settings", ["about": "vpn"], as: Rig.agent).text.contains("Air: needs a VPN file of its own")); #expect(t.wire.said.allSatisfy { $0.verb != "fleet-settings" }, "nobody is asked for it"); for bad: [String: JSONValue] in [[:], ["about": "x"], ["about": "vpn", "on": "mini"]] { #expect(await t.ask("fleet-settings", bad).error != nil, "\(bad)") }
    }
}
