import Foundation
@testable import HelperServer
import HelperCore

/// Everything the fakes answer with, changeable during a test.
final class World: @unchecked Sendable {
    var beforeDrives: (@Sendable () async -> Void)?, silence: String?
    private let lock = NSLock()
    private var _drives: [DriveInfo], _holds: [String: Hold] = [:], _acts: [String] = [], _peers: [MacSnapshot] = [], _accounts: [AccountUsage] = [], _busyAgents: [AgentRun] = [], _mode: AwakeMode = .auto
    var over: Double?                                  // how long the last rates were measured
    var load = 1.0, reads = false, heat: String?        // `reads`: this Mac also says how hot it is
    var ended: [Hold] = [], news: [EventItem] = [], tickDelay = 0.0      // what the next tick says, once
    func late() async { if tickDelay > 0 { try? await Task.sleep(for: .seconds(tickDelay)) } }
    let git = StandGit()                               // what git and gh would say
    var stores: [StoreStatus] = []                     // beside the usual one
    var pressure = "normal"                            // of memory, as macOS calls it
    var hostDelay = 0.0, moveSeconds = 0.0, storageDelay = 0.0, peerTimesOut = false
    private var _turn = QOS_CLASS_UNSPECIFIED; var turn: qos_class_t { get { sync { _turn } } set { sync { _turn = newValue } } }        // how soon macOS gave the last look at the drives a turn
    private var _vpnHeld = false; var vpnHeld: Bool { get { sync { _vpnHeld } } set { sync { _vpnHeld = newValue } } }        // switching the VPN takes until this is let go
    private var _syncState = SyncStatus(running: false, lastStarted: nil, lastFinished: nil, lastForced: nil, perPeer: [], message: "")
    var syncState: SyncStatus { get { sync { _syncState } } set { sync { _syncState = newValue } } }
    private var _syncReads = 0; var syncReads: Int { get { sync { _syncReads } } set { sync { _syncReads = newValue } } }      // each one tells the other Macs what changed
    var link: (@Sendable (Request) async -> Answer)?   // joins this helper to another one, as MacAgentHelper raw over SSH does
    var linkTo: (@Sendable (String, Request) async throws -> Answer)?   // the same with several, by the id of the one that is called
    var peersNow: (@Sendable () async -> [MacSnapshot])?                // each round its own, so two at once cannot mix
    var onCall: (@Sendable (String) -> Void)?, snapshotDelay = 0.0
    enum LifeCall: Equatable, Sendable { case moved, tell(LifeWord), rest(String, Bool), snapshots }
    private var calls: [LifeCall] = []
    var lifeCalls: [LifeCall] { sync { calls } }
    func record(_ call: LifeCall) { sync { calls.append(call) } }
    var onRound: (@Sendable (Set<PeerSpec>, @escaping @Sendable (MacSnapshot) async -> Void) async -> [MacSnapshot])?
    var onSnapshots: (@Sendable () async -> Void)?
    private var _replaced: [[PeerSpec]] = []; var replaced: [[PeerSpec]] { get { sync { _replaced } } set { sync { _replaced = newValue } } }      // each whole list put in place
    var scan: AgentScan? { get { sync { _scan } } set { sync { _scan = newValue } } }        // instead of `agents`
    var noList: Bool { get { sync { _noList } } set { sync { _noList = newValue } } }        // macOS does not give the lists
    private var _scan: AgentScan?, _noList = false
    init() { _drives = [World.drive("int", "Macintosh HD", .internal, free: 40)] }
    func sync<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    var drives: [DriveInfo] { get { sync { _drives } } set { sync { _drives = newValue } } }
    var holds: [String: Hold] { get { sync { _holds } } set { sync { _holds = newValue } } }
    private var _kept: String?; var kept: String? { get { sync { _kept } } set { sync { _kept = newValue } } }        // the set-aside original the storage shows
    private var _tools: [ToolVersion]?; var tools: [ToolVersion]? { get { sync { _tools } } set { sync { _tools = newValue } } }
    private var _whose: [String: String] = [:]; var whose: [String: String] { get { sync { _whose } } set { sync { _whose = newValue } } }      // hold id -> who took it
    var peers: [MacSnapshot] { get { sync { _peers } } set { sync { _peers = newValue } } }
    var accounts: [AccountUsage] { get { sync { _accounts } } set { sync { _accounts = newValue } } }
    var agents: [AgentRun] { get { sync { _busyAgents } } set { sync { _busyAgents = newValue } } }
    private var _checked: (@Sendable () async -> Void)?; var checked: (@Sendable () async -> Void)? { get { sync { _checked } } set { sync { _checked = newValue } } }      // told when a check in the background ends
    private var _way: Connection?, _speed = SpeedFigures(down: 50_000_000, up: 10_000_000, roundTripMs: 20, usedBytes: 700_000_000), _speedDelay = 0.0        // how it is connected, and what the next test measures
    var way: Connection? { get { sync { _way } } set { sync { _way = newValue } } }; var speed: SpeedFigures { get { sync { _speed } } set { sync { _speed = newValue } } }; var speedDelay: Double { get { sync { _speedDelay } } set { sync { _speedDelay = newValue } } }
    private var _condition = MacCondition(); var condition: MacCondition { get { sync { _condition } } set { sync { _condition = newValue } } }; let conditions = AsyncStream.makeStream(of: Void.self)
    private var _port: String? = "en0"; var port: String? { get { sync { _port } } set { sync { _port = newValue } } }        // the one a test to another Mac goes through
    private var _routes: [MacRoute] = [], _there: Connection.Kind?, _sshBusy = 0.95, _routeCalls: [String] = []
    var routes: [MacRoute] { get { sync { _routes } } set { sync { _routes = newValue } } }
    var there: Connection.Kind? { get { sync { _there } } set { sync { _there = newValue } } }
    var sshBusy: Double { get { sync { _sshBusy } } set { sync { _sshBusy = newValue } } }
    var routeCalls: [String] { sync { _routeCalls } }
    func routes(to peer: String, now: Bool) -> [MacRoute] { sync { _routeCalls.append("\(peer) \(now)"); return _routes } }
    private var _tunnel = false; var tunnel: Bool { get { sync { _tunnel } } set { sync { _tunnel = newValue } } }        // a tunnel with an address is there
    private var _shared = false; var shared: Bool { get { sync { _shared } } set { sync { _shared = newValue } } }        // other work on the same SSH connection
    let ways = AsyncStream.makeStream(of: Connection.self)
    func test(_ what: String) async -> SpeedFigures { did(what); if speedDelay > 0 { try? await Task.sleep(for: .seconds(speedDelay)) }; return speed }
    var mode: AwakeMode { get { sync { _mode } } set { sync { _mode = newValue } } }
    var acts: [String] { sync { _acts } }
    func did(_ s: String) { sync { _acts.append(s) } }
    static func drive(_ id: String, _ name: String, _ k: DriveInfo.Kind, free: Double) -> DriveInfo { DriveInfo(id: id, name: name, kind: k, mountPath: k == .internal ? "/" : "/Volumes/\(name)", totalBytes: 500_000_000_000, freeBytes: Int64(free * 1e9), keepFreeBytes: 15_000_000_000) }
}
struct FakeUsage: UsageService {
    func importOldReadings() async throws -> [OldReadingCount] {
        w.did("limit-import-old")
        return [OldReadingCount(source: "codexbar"), OldReadingCount(source: "claude_app")]
    }
    let w: World; func whenChecked(_ f: @escaping @Sendable () async -> Void) async { w.checked = f }; func accounts(fresh: Bool) async -> [AccountUsage] { w.accounts }; func rename(_ a: String, to n: String) async throws { w.did("rename") } }
struct FakeMac: MacService, LifeWatching { let w: World
    func followLife(leaving: @escaping @Sendable (MacLife) async -> Void, back: @escaping @Sendable (BackAgain) async -> Void) async {}
    func ending() async -> MacLife? { nil }
    func lookAwake() async {}
    func tools() async -> [ToolVersion]? { w.tools }
    func host() async -> HostStats { if w.hostDelay > 0 { try? await Task.sleep(for: .seconds(w.hostDelay)) }; var h = HostStats(cpuPercent: 10, load1: w.load, cores: 10, memoryUsedPercent: 40, memoryPressure: w.pressure, onBattery: false, batteryPercent: nil, ownerIdleSeconds: 1); if w.reads { var r = MacReadings(room: Room(answer: .yes, reasons: [], since: Date())); r.heat = w.heat; h.readings = r }; return h }
    func agents() async -> AgentScan? { w.noList ? nil : w.scan ?? AgentScan(runs: w.agents) }; func drives() async -> [DriveInfo]? { await w.beforeDrives?(); w.turn = qos_class_self(); return w.noList ? nil : w.drives }
    func network() async -> NetworkInfo { var n = NetworkInfo(online: true, interface: "Wi-Fi", vpnActive: w.tunnel, unasReachable: true); n.connection = w.way; return n }
    func identity() async -> (model: String, os: String) { ("Mac", "27") }; func modelCode() async -> String? { "Mac16,10" }; func recentRefusals(minutes: Int) async -> [EventItem] { [] } }
struct FakePower: PowerService, ConditionWatching { let w: World
    func condition() async -> MacCondition { w.condition }
    func conditions() async -> AsyncStream<Void> { w.conditions.stream }
    func status() async -> AwakeStatus {
        let mode = w.mode, holds = Array(w.holds.values), awake = !holds.isEmpty && mode != .off
        var status = AwakeStatus(mode: mode, modeUntil: nil, holds: holds, otherHolders: [], awake: awake, note: nil)
        let reasons = holds.map { AwakeReason(id: $0.id, kind: "request", title: $0.reason, quoted: !$0.reason.isEmpty, by: $0.by, proof: $0.proof, until: $0.until, display: false, state: awake ? .active : .off) }
        status.report = AwakeReport(at: .now, state: awake ? .active : mode == .off ? .off : .idle, word: "", until: nil, mac: awake, display: false, mode: mode, pause: nil, rulesPaused: false, reasons: reasons, others: [], rules: [], settings: .init(), preset: nil, hasBattery: false)
        return status
    }
    func setMode(_ m: AwakeMode, until: Date?) async throws { w.mode = m }
    func holdOwner(_ id: String) async -> String? { w.holds[id].map { _ in w.whose[id] ?? "" } }
    func hold(id: String, reason: String, by: String, who: String, proof: String, pid: Int32?, until: Date, agent: Int32?) async throws -> Hold { let id = w.holds.values.first { w.whose[$0.id] == who && $0.reason == reason }?.id ?? id; w.did("hold \(id)"); w.whose[id] = who; let h = Hold(id: id, reason: reason, by: by, proof: proof, pid: pid, startedAt: Date(), until: until); w.holds[id] = h; return h }
    func release(_ id: String) async throws -> Hold { w.did("release \(id)"); guard let h = w.holds[id] else { throw Failure(.notFound, "none") }; w.holds[id] = nil; return h }
    func tick(agentsBusy: Bool) async -> [Hold] { await w.late(); return w.sync { let e = w.ended; w.ended = []; return e } } }
struct FakeStorage: StorageService { let w: World
    func one(_ p: StorePhase, _ x: Double?) -> StoreStatus { StoreStatus(spec: StoreSpec(id: "claude-projects", tool: .claude, title: "Claude chats", path: "/x"), phase: p, rootID: p == .switched ? "ssd" : nil, resolvedPath: "/x", bytes: 1_000_000_000, files: 3, keptOriginal: w.kept, progress: x, health: .ok, message: "") }
    func status() async -> StorageStatus { if w.storageDelay > 0 { try? await Task.sleep(for: .seconds(w.storageDelay)) }; return StorageStatus(roots: [], stores: [one(.original, nil)] + w.stores) }
    func addRoot(_ r: StorageRoot) async throws -> StorageRoot { w.did("root \(r.id)"); return r }; func removeRoot(_ id: String) async throws {}
    func plan(store: String, to rootID: String?) async throws -> StorePlan { StorePlan(store: store, from: "/x", to: "/y", bytes: 1_000_000_000, files: 3, freeAtTarget: 9_000_000_000, openFiles: 1, blockers: rootID == "full" ? ["Not enough space."] : [], warnings: []) }
    func move(store: String, to rootID: String?, progress: @escaping @Sendable (StoreStatus) -> Void) async throws -> StoreStatus { w.did("move \(store)"); progress(one(.copying, 0.4)); try await Task.sleep(for: .seconds(w.moveSeconds)); return one(.switched, nil) }
    func deleteKeptOriginal(store: String, path: String) async throws -> Int64 { guard path == w.kept else { throw Failure(.notMet, "another one") }; w.did("delete"); w.kept = nil; return 1 }; func tick() async -> [EventItem] { await w.late(); return w.sync { let e = w.news; w.news = []; return e } } }
struct FakeSync: SyncService { let w: World
    func moved() async { w.record(.moved) }
    func tell(_ w: LifeWord, within seconds: Double) async -> Set<String> { self.w.record(.tell(w)); return [] }
    func rest(_ id: String, _ resting: Bool) async { w.record(.rest(id, resting)) }
    func status() async -> SyncStatus { w.syncReads += 1; return w.syncState }
    func addPeer(_ p: PeerSpec, _ how: PeerAdd) async throws -> PeerCheck { w.did("add \(p.hosts.joined(separator: ",")) \(how.replacing ?? "new") \(how.saves)"); return PeerCheck(peer: p, isNew: how.replacing == nil) }; func removePeer(_ id: String) async throws { w.did("remove \(id)") }
    func replacePeers(_ list: [PeerSpec]) async throws { w.did("replace"); w.replaced.append(list) }; func forgetRemoved() async throws {}; func settling(_ change: String, _ on: Bool) async { w.did("settling \(on)") }
    func round(excluding: Set<PeerSpec>, deadline: TimeInterval, early: @escaping @Sendable (PeerArrival) async -> Void) async -> [PeerArrival] {
        if let onRound = w.onRound { return await onRound(excluding) { await early(PeerArrival($0)) }.map { PeerArrival($0) } }
        return await snapshots(live: true, deadline: deadline).map { PeerArrival($0) }
    }
    func snapshots(live: Bool, deadline: TimeInterval) async -> [MacSnapshot] { if live { w.record(.snapshots); await w.onSnapshots?(); if let now = w.peersNow { return await now() } }; if w.snapshotDelay > 0 { try? await Task.sleep(for: .seconds(w.snapshotDelay)) }; return w.peers }
    func call(peer: String, verb: String, args: [String: JSONValue], caller: Caller, timeout: TimeInterval) async throws -> Answer {
        w.onCall?(peer)
        if let to = w.linkTo { return try await to(peer, Request(verb: verb, args: args, caller: caller)) }
        if let link = w.link { var c = caller; c.viaPeer = "x"; c.proof = "claimed"; return await link(Request(verb: verb, args: args, caller: c)) }
        w.did("call \(peer) \(verb) \(args["request_id"]?.string ?? args["id"]?.string ?? "")")
        if w.peerTimesOut, verb != "show" { throw Failure(.unconfirmed, "mini did not reply in time.", retry: "look_up_first") }
        return Answer(req: "far", text: "Done on \(peer).") }
    func sync(force: Bool, progress: @escaping @Sendable (String) -> Void) async throws -> SyncStatus { w.did("sync \(force)"); return await status() }
    func discover() async -> [PeerSpec] { [] } }
struct FakeBackup: BackupService { let w: World; func status() async -> BackupStatus { BackupStatus(running: false, destination: nil, lastFinished: nil, sources: [], health: .unknown, message: "") }; func backup(progress: @escaping @Sendable (String) -> Void) async throws -> BackupStatus { w.did("backup"); return await status() }; func restore(_ id: String, to f: URL) async throws -> URL { f } }
struct FakeHistory: HistoryService { let w: World
    func index(deadline: TimeInterval) async -> Int { 0 }; func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }; func runs(from: Date, limit: Int) async throws -> [RunRecord] { [] }
    func claim(run: String, outcome: String, text: String) async throws { w.did("claim \(run) \(outcome)") }
    func week(ending: Date) async throws -> WeekReview { WeekReview(from: ending, to: ending, runs: 0, ownerPrompts: 0, tokensOut: 0, byModel: [:], byProject: [:], verdicts: [:], notes: []) } }
struct FakeProxy: ProxyService { let w: World; func status(check: Bool) async -> ProxyStatus { ProxyStatus(state: .off, provider: nil, domains: [], exitIP: "203.0.113.9", checkedAt: nil, blockIfDown: true, covers: [], message: "") }
    func configure(_ change: @escaping @Sendable (inout ProxyConfig) throws -> Void) async throws -> ProxyStatus { var c = ProxyConfig(); try change(&c); w.did("vpn configure"); return await status(check: false) }; func importSecret(from f: URL) async throws -> String { "x.conf" }
    func importSecret(_ data: Data, kind: String) async throws -> String { w.did("vpn import \(data.count) \(kind)"); return "x.conf" }
    func set(on: Bool) async throws -> ProxyStatus { while w.vpnHeld { try? await Task.sleep(for: .milliseconds(10)) }; w.did("vpn \(on)"); return await status(check: false) } }
struct FakePeers: PeerIdentifying { let info: PeerInfo; func identify(fd: Int32) -> PeerInfo? { info } }

struct Rig {
    let services: Services
    let w = World(), folder: URL, ctx: HelperContext, server: HelperServer
    var hub: Hub { server.hub }
    static let agent = PeerInfo(pid: 50, agent: "claude", agentPid: 40), app = PeerInfo(pid: 60, isApp: true), far = PeerInfo(pid: 70, overSSH: true)
    var socket: String { folder.appending(path: "s").path }
    init(peer: PeerInfo = Rig.agent, power: PowerService? = nil, history: HistoryService? = nil, uuid: String? = nil, mailbox: MailboxService? = nil, shared: SharedChatSearching? = nil, updates: ((URL) -> Updates)? = nil, link: LinkService? = nil) async throws {
        folder = URL(fileURLWithPath: "/tmp/ahs-" + UUID().uuidString.prefix(8)); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let c = try ConfigStore(url: folder.appending(path: "config.json"))
        try await c.update { $0.startedNew = nil; $0.macID = "pro"; $0.macTitle = "Pro"; $0.peers = [PeerSpec(id: "mini", title: "Mini", hosts: ["mini"], uuid: uuid)] }
        ctx = HelperContext(config: c, db: try Database(path: folder.appending(path: "h.sqlite").path))
        var s = Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: power ?? FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: history ?? FakeHistory(w: w), proxy: FakeProxy(w: w), mailbox: mailbox)
        s.shared = shared; s.link = link; services = s
        server = try await HelperServer(ctx, services: s, socket: folder.appending(path: "s").path, facts: folder.appending(path: "facts.json"), peers: FakePeers(info: peer), updates: updates?(folder))
    }
    func fill() async { await hub.refreshHost(); await hub.refreshAgents(); await hub.refreshDrives(); await hub.refreshAwake(); await hub.refreshStorage(); await hub.refreshPeers(); await hub.refreshAccounts(); await hub.refreshProxy() }
    func ask(_ verb: String, _ args: [String: JSONValue] = [:], id: String = "r_" + UUID().uuidString.prefix(6), as p: PeerInfo = Rig.agent, run: String? = "s1", via: String? = nil) async -> Answer {
        await server.router.answer(Request(id: id, verb: verb, args: args, caller: Caller(agent: "claude", run: run, pid: 1, viaPeer: via)), peer: p)
    }
    func done() { server.stop(); try? FileManager.default.removeItem(at: folder) }
}
final class Counter: @unchecked Sendable { private let lock = NSLock(); private var n = 0; var count: Int { lock.withLock { n } }; func add() { lock.withLock { n += 1 } } }
/// Waits for something to become true, up to a minute, so a busy Mac does not fail a test.
func soon(_ f: () async throws -> Bool) async throws -> Bool { for _ in 0..<1200 { if try await f() { return true }; try await Task.sleep(for: .milliseconds(50)) }; return try await f() }

extension FakeMac: ConnectionWatching, SpeedTesting {
    func connections() async -> AsyncStream<Connection> { w.ways.stream }
    func connection(through port: String) async -> Connection? { port == "bridge0" ? Connection(.thunderbolt) : w.way }
    func internetSpeed() async throws -> LinkResult { LinkResult(figures: await w.test("test internet"), port: w.port) }
    func driveSpeed(folder: URL, bytes: Int64, seconds: Double) async throws -> SpeedFigures { await w.test("test drive \(folder.path) \(bytes)") }
}
extension FakeSync: LinkTesting {
    func silence(of peer: String) async -> String? { w.silence }
    func routes(to peer: String, now: Bool) async -> [MacRoute] { w.routes(to: peer, now: now) }
    func linkSpeed(peer: String, bytes: Int64, seconds: Double) async throws -> LinkResult {
        var r = await test("test mac \(peer) \(bytes)"); r.overTailscale = w.routes.contains { $0.inUse && $0.kind == .tailscale }; return r
    }
    func linkSpeed(peer: String, over kind: MacRoute.Kind, bytes: Int64, seconds: Double) async throws -> LinkResult {
        await test("test mac \(peer) over \(kind.rawValue) \(bytes)")
    }
    private func test(_ what: String) async -> LinkResult {
        LinkResult(figures: await w.test(what), sshBusy: w.sshBusy, port: w.port, shared: w.shared, there: w.there)
    }
}
