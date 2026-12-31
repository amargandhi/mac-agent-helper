import HelperCollection
import HelperOperations
import Foundation
import HelperCore

/// The one cache every answer is read from. The scheduler fills it; nothing here waits on a caller.
actor Hub {
    let readings: MachineReadings
    let maintenance: Maintenance
    private let awakeBeat: AwakeBeating?
    let peerSync: PeerMonitoring
    let mailService: MailboxPresence?
    let runFacts: (any RunFacting)?
    let ctx: HelperContext, needs: NeedStore, requests: RequestLog
    let macID: String, source: String      // `source` is this installation, whatever the Mac is called
    let inflight: InFlight
    nonisolated let standing: Standing
    let localLive: LiveFeed
    var remoteLive: [String: RemoteLive] = [:]
    private var freeSet: [String: TimeInterval] = [:]

    struct Cell<T: Sendable>: Sendable {
        var value: T?; var at: Date?; var why: String?
        mutating func set(_ v: T) { value = v; at = Date(); why = nil }
        /// Read lately, and the last try gave an answer. After a failed one the value is dated at once: it may have changed since.
        func fresh(_ limit: TimeInterval) -> Bool { why == nil && at.map { (0..<limit).contains(Date().timeIntervalSince($0)) } ?? false }
    }
    /// Everything in `me` and `fleet` tells `changes` when it is written. Waits, the icon's signal and "nothing changed" rely on it.
    nonisolated let changes = Changes(), beatEnd = BeatEnd()
    private var measuredHost = Cell<HostStats>() { didSet { changes.bump(.host) } }
    /// Both snapshots and the separate "can" check read this. Keep measured pressure and other
    /// warnings, but don't offer room for another job when the list of agents is incomplete.
    var host: Cell<HostStats> {
        guard let since = agentGap, measuredHost.value?.readings?.room?.answer == .yes else { return measuredHost }
        var reading = measuredHost
        reading.value?.readings?.room = Room(answer: .unknown, reasons: [.init(what: "agents", text: "the agents at work here could not be read", said: Said("room.agents.unread"))], since: since)
        return reading
    }
    private(set) var awakeScan = Cell<AgentScan>()
    private(set) var agents = Cell<[AgentRun]>() { didSet { changes.bump(.agents) } }
    private(set) var drives = Cell<[DriveInfo]>() { didSet { changes.bump(.drives) } }
    private(set) var network = Cell<NetworkInfo>() { didSet { changes.bump(.other) } }
    private(set) var condition = Cell<MacCondition>() { didSet { if oldValue.value != condition.value { changes.bump(.other) } } }
    private(set) var awake = Cell<AwakeStatus>() { didSet { changes.bump(.awake) } }
    private(set) var storage = Cell<StorageStatus>() { didSet {
        let oldNeeds = oldValue.value?.stores.contains { $0.phase == .needsAttention } ?? false
        let newNeeds = storage.value?.stores.contains { $0.phase == .needsAttention } ?? false
        changes.bump(oldNeeds != newNeeds || !moving.isEmpty ? .storage : .other)
    } }
    private(set) var backup = Cell<BackupStatus>() { didSet { changes.bump(.other) } }
    private(set) var proxy = Cell<ProxyStatus>() { didSet { changes.bump(.other) } }
    private(set) var sync = Cell<SyncStatus>() { didSet { changes.bump(.sync) } }
    private(set) var accounts = Cell<[AccountUsage]>() { didSet { changes.bump(.accounts) } }
    private(set) var peers = Cell<[MacSnapshot]>() { didSet { changes.bump(.peers) } }
    var ownLife: MacLife?, lives: [String: MacLife] = [:], words: [String: Int64] = [:], said: Int64 = 0
    var mails: [String: MailSeen] = [:] { didSet { changes.bump(.peers) } }     // notes from iCloud Drive, by peer id
    var retryPeers: Task<Void, Never>?, lastLife: Int64?
    var picture: Glance?, toldLimits: [String: LimitNews]?, spoken: [Date] = [], speaks: Set<String> = [], lookedAt: Date?
    private(set) var roundLive: Set<String> = []     // a direct question can change peers.value between rounds
    private(set) var roundAt: Date?
    var here: HereUntil? { didSet { changes.bump(.other) } }              // somebody's word that this Mac stays
    var tailnet: Tailnet? { didSet { changes.bump(.other) } }             // Tailscale here
    func agePeers(by seconds: Double) {
        roundAt?.addTimeInterval(-seconds); peers.at?.addTimeInterval(-seconds)
        for id in heard.keys { heard[id]?.at.addTimeInterval(-seconds) }
    }
    var can: [CanCheck]? { didSet { changes.bump(.other) } }              // what works on this Mac
    var github: [CanCheck]? { didSet { changes.bump(.other) } }           // whether the logins for GitHub work here. No account's or repository's name
    var blocked: [BlockedGroup]? { didSet { changes.bump(.other) } }      // what stopped agents this week
    nonisolated let works = CanWatch(), blockedStore: BlockedStore, reviewStore: ReviewStore
    nonisolated let desk = SetupDesk(), setupStore: SetupStore
    private(set) var setup: SetupGlance? { didSet { changes.bump(oldValue?.asked == setup?.asked ? .other : .needs) } }
    private(set) var everyDrive: [DriveInfo] = []; private var watched: JSONValue?      // every drive, also those the owner chose not to watch
    func setSetup(_ g: SetupGlance, watch: JSONValue?) {
        if setup != g { setup = g }
        guard watched != watch else { return }
        watched = watch; knownDrives = nil; if drives.at != nil { drives.value = everyDrive.filter(isWatched) }        // a drive nobody watches was not disconnected
    }
    /// The internal disk and any drive the app itself uses are always watched.
    private func isWatched(_ d: DriveInfo) -> Bool {
        d.kind == .internal || DriveWatch(watched, roots: config.roots).has(d.id, at: d.mountPath)
    }
    nonisolated let links: LinkLog; private var link: Connection?
    private var tests: [SpeedResult] = [] { didSet { changes.bump(.other) } }
    private var identity: (model: String, os: String)?, modelCode: String?, hardware: MacSpec?, knownSpecs: [String: MacSpec] = [:]
    private(set) var tools: [ToolVersion]? { didSet { changes.bump(.other) } }      // agent apps, commands and Xcode here
    private var cadenceChanged: (@Sendable () -> Void)?
    func onCadenceChange(_ f: @escaping @Sendable () -> Void) { cadenceChanged = f }
    /// Only config fields that affect `IconSignal` or `wait limit` wake `.config` waiters; unchanged polls still bump `.other` for snapshot marks.
    private static func configAffectsWaiters(_ a: Config, _ b: Config) -> Bool {
        a.peers != b.peers || a.accountNames != b.accountNames || a.notify != b.notify || a.notifyTarget != b.notifyTarget || a.notifySound != b.notifySound || a.noticeChoice != b.noticeChoice
    }
    private var config: Config { didSet {
        changes.bump(Self.configAffectsWaiters(oldValue, config) ? .config : .other)
        if config.refreshSeconds != oldValue.refreshSeconds || config.usageMinutes != oldValue.usageMinutes { cadenceChanged?() }
        if config.peers != oldValue.peers {
            for peer in oldValue.peers where !config.peers.contains(peer) { endLive(peer.id) }
        }
    } }
    private var openNeeds: [NeedStore.Row] = [] { didSet { changes.bump(.needs) } }
    private var list: (at: Date?, isGood: Bool, change: Int) = (nil, false, Int(Date().timeIntervalSince1970))      // the last read of `openNeeds`. Starts at the clock, so it also grows over a restart
    /// Which installation answered on each route. A different one there is a stranger until the owner sets the route up again.
    private struct Known: Codable { var source: String, hosts: [String] }
    private var sources: [String: Known] = [:], strangers: Set<String> = []
    private var recent: [EventItem] = [] { didSet { changes.bump(.other) } }
    private var moving: [String: StoreStatus] = [:] { didSet { changes.bump(.storage) } }           // live progress, newer than storage.status()
    private var progressNote: [String: String] = [:] { didSet { changes.bump([.sync, .other]) } }          // "sync" / "backup" progress lines
    private(set) var driveNames: [String: String] = [:]       // every drive ever seen, so a rule can name one that is away
    private(set) var workEnded: Date?                         // the last time agents here went quiet, so their chats can be synced soon
    private var farHolds: [String: String] = [:]              // hold id -> the Mac it was taken on
    private var farHoldEnds: [String: ContinuousClock.Instant] = [:]        // when that can be forgotten. This only says where to ask; it never makes a hold longer
    private var knownAgents: [String: AgentRun]?, knownDrives: [String: DriveInfo]?, knownPeers: [String: Bool] = [:], knownLimits: [String: Double] = [:]
    private var peerUsageAt: [String: Date] = [:]
    var recorder = Recorder(), clocks: @Sendable () -> Moment = { Moment.now() }      // readings that wait for the next save, and the clocks they are measured by
    private var isResumed = false, lastLook: Date?, saveTurn: Task<Bool, Never>?, measured: (at: Date, over: TimeInterval)?
    var noticeWatch = NoticeWatch(), noticeDue: [String] = []       // HubNotices.swift
    private var askedAt: TimeInterval?, appLook: TimeInterval?, wake: (@Sendable () -> Void)?
    var whenBack: (@Sendable (BackAgain) -> Void)?
    var roomNow: RoomNow?                                          // the span of `room_span` that goes on now

    init(ctx: HelperContext, services: Services, inflight: InFlight = InFlight()) async throws {
        self.inflight = inflight; standing = Standing(inflight)
        self.ctx = ctx
        readings = MachineReadings(mac: services.mac, usage: services.usage)
        maintenance = Maintenance(power: services.power, storage: services.storage, backup: services.backup,
                                  proxy: services.proxy, copies: services.copies)
        awakeBeat = services.power as? AwakeBeating
        peerSync = services.sync
        mailService = services.mailbox
        runFacts = services.history as? any RunFacting
        let c = await ctx.config.value
        localLive = LiveFeed(c.macID); config = c; macID = c.macID; source = try await NeedStore.installation(ctx.db); needs = NeedStore(db: ctx.db, mac: c.macID, source: source); requests = RequestLog(db: ctx.db); blockedStore = BlockedStore(db: ctx.db, mac: c.macID); setupStore = SetupStore(ctx.db); reviewStore = ReviewStore(db: ctx.db); links = LinkLog(db: ctx.db, mac: c.macID)
        try await needs.prepare(); try await requests.prepare(); try await blockedStore.prepare(); try await reviewStore.prepare(); let used = try await !ctx.db.run("SELECT 1 FROM sample LIMIT 1").isEmpty; try await setupStore.prepare(existing: c.startedNew != true || used); if try await KeepFreeDefault.settle(ctx.config, ctx.db, store: setupStore) { config = await ctx.config.value }; watched = try await setupStore.choices()["drives.watch"]
        try await ctx.db.run("CREATE TABLE IF NOT EXISTS server_drive(id TEXT PRIMARY KEY, name TEXT NOT NULL, label TEXT, mac TEXT NOT NULL, seen REAL NOT NULL, spare REAL)")
        try await links.prepare(); tests = try await links.lastTests()
        for r in try await ctx.db.run("SELECT id,name,label FROM server_drive") { if let id = r["id"]?.string { driveNames[id] = r["label"]?.string ?? r["name"]?.string } }
        try await ctx.db.transaction { try LimitLog.prepare($0); try GapLog.prepare($0) }
        try await loadLives(); try await loadHere(); noticeWatch = NoticeWatch(try await Self.keptNotices(ctx.db))
        openNeeds = try await needs.open(); list.at = Date(); list.isGood = true; sources = try await ctx.db.get("need.sources").map { try Wire.decoder().decode([String: Known].self, from: Data($0.utf8)) } ?? [:]; recent = try await ctx.db.events(from: Date().addingTimeInterval(-86400), limit: 60)
    }

    // MARK: Asking services
    /// nil = no answer in time, or the last question is still open.
    func ask<T: Sendable>(_ name: String, _ seconds: Double, _ op: @escaping @Sendable () async -> T) async -> T? {
        guard let ticket = inflight.begin(name, after: seconds) else { return nil }
        let standing = standing
        standing.asked(name, ticket)
        let f = inflight          // what may take longer than half a minute is work, and gives way
        return try? await within(seconds, on: seconds > 30 ? Lanes.work : Lanes.look) {
            defer { standing.answered(name, ticket) }
            let v = await op(); guard f.end(name, ticket) else { throw DeadlinePassed() }; return v
        }
    }
    private func stuck(_ name: String) -> String { inflight.since(name).map { "No answer since \(Say.clock($0))." } ?? "No answer in time." }

    func refreshHost() async { let s = readings.mac; await (s as? LifeWatching)?.lookAwake()
        if let v = await ask("host", 6, { await s.host() }) { measuredHost.set(v)
            measured = await (s as? RateMeasuring)?.measured() } else { measuredHost.why = stuck("host") }
        if identity == nil { identity = await ask("identity", 6) { await s.identity() }; modelCode = await ask("model", 6) { await s.modelCode() } ?? nil
            if let h = await ask("hardware", 6, { await s.hardware() }) ?? nil { var x = MacSpec(mac: macID, from: Date()); x.modelCode = modelCode; x.chip = h.chip; x.cores = h.cores; x.memoryBytes = h.memoryBytes; x.os = h.os; hardware = x }; changes.bump(.other) } }
    /// Only pair results obtained in this round. A failed or skipped scan leaves a gap.
    func recordLook(since start: Date) async {
        let h = measuredHost.fresh(75) && (measuredHost.at ?? .distantPast) >= start ? measuredHost.value : nil
        let a = agents.fresh(75) && (agents.at ?? .distantPast) >= start ? agents.value : nil
        await localLive.record(LivePoint(at: h?.readings?.at ?? start, cpu: h?.knownCPU, memory: h?.knownMemoryUsed,
                                         gpu: h?.readings?.gpuPercent, working: a?.count(where: \.isWorking)))
    }
    func refreshTools() async { let s = readings.mac; if let v = await ask("tools", 75, { await s.tools() }), let v, v != tools { tools = v } }
    func refreshNetwork() async {
        let mac = readings.mac
        if let v = await ask("network", 8, { await mac.network() }) {
            network.set(MachineReadings.network(v, last: link))
        } else { network.why = stuck("network") }
    }
    /// Another way of being connected, just now: shown at once, and written down by the next `record`.
    func connected(_ c: Connection) async {
        if link?.isSame(as: c) == true { return }; var c = c; c.since = link == nil ? nil : Date(); link = c; await refreshNetwork()      // the first one after a start may be as old as the Mac
    }
    /// Read again when macOS says that something changed, and once in five minutes in case a message was missed.
    func refreshCondition() async {
        guard let w = maintenance.conditions else { return }
        guard var c = await ask("condition", 8, { await w.condition() }) else { condition.why = stuck("condition"); return }
        if recorder.holds("power/\(macID)") { await saveForReading() }      // since when is told from what was written
        do { c.since = try await links.note(c) } catch { await db("condition") { _ in throw error } }
        condition.set(c)
    }
    func loadTests() async { if let t = try? await links.lastTests() { tests = t } }
    private var agentTurn: Task<Void, Never>?
    private var agentGap: Date?
    /// Only used to detect a confirmed transition to quiet, never to claim that work is still running.
    private var workSeen = false
    private func missingAgents(_ why: String, scan: AgentScan? = nil) async {
        if agentGap == nil { agentGap = Date(); changes.bump(.host) }
        if scan == nil { awakeScan.why = why }
        let observed = scan.flatMap { MachineReadings.agents($0, previous: agents.value) }
        agents = Cell(value: observed ?? agents.value, at: agents.at, why: why)
        if observed != nil { await noticeAgents(complete: false) }
    }
    func refreshAgents() async {
        // An idle sleep question must hear the answer to a look already under way.
        if let agentTurn { await agentTurn.value; return }
        let turn = Task { await readAgents() }; agentTurn = turn
        await turn.value; agentTurn = nil
    }
    private func readAgents() async {
        let s = readings.mac
        guard let got = await ask("agents", 10, { await s.agents() }) else { await missingAgents(stuck("agents")); return }
        guard let scan = got else { await missingAgents("macOS did not give the list of programs."); return }
        awakeScan.set(scan)
        let working = scan.runs.contains(where: \.needsTheMac)
        if !scan.complete {
            if working { workSeen = true }
            await missingAgents("The list of active agents is incomplete.", scan: scan)
            return
        }
        if agentGap != nil { agentGap = nil; changes.bump(.host) }
        if workSeen, !working { workEnded = Date() }
        workSeen = working
        let v = scan.runs
        agents.set(v)
        let now = Dictionary(v.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if let old = knownAgents {
            for a in v where old[a.id] == nil { await log("agent", "\(Say.agent(a)) started.", said: Say.said("started", a)) }
            for a in old.values where now[a.id] == nil { await log("agent", "\(Say.agent(a)) stopped.", said: Say.said("stopped", a)) }
        }
        knownAgents = now; await noticeAgents(complete: true)
        await speak()
    }
    /// Free space from a live look, for the figures everywhere else. Only what a person would see change, and not each time a drive that is written to loses a little.
    func freeNow(_ mac: String, _ list: [LiveDetail.Drive]) {
        let now = clocks().all; guard freeSet[mac].map({ now - $0 >= 10 }) ?? true else { return }
        let free = Dictionary(list.map { ($0.id, $0.free) }) { a, _ in a }
        func newer(_ all: [DriveInfo]) -> [DriveInfo]? { MachineReadings.updatedDrives(all, free: free) }
        if mac == macID { guard let v = drives.value.flatMap(newer) else { return }; drives.value = v }
        else { guard let i = peers.value?.firstIndex(where: { $0.id == mac && $0.state == .live }), let v = newer(peers.value![i].drives) else { return }; peers.value![i].drives = v }
        freeSet[mac] = now
    }
    func refreshDrives() async {
        let s = readings.mac
        guard let got = await ask("drives", 10, { await s.drives() }) else { drives.why = stuck("drives"); return }
        guard let all = got else { drives.why = "macOS did not give the list of drives."; return }
        everyDrive = all; let v = all.filter(isWatched)
        drives.set(v)
        let now = Dictionary(v.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if let old = knownDrives {
            for d in v where old[d.id] == nil { await log("drive", "\(Say.drive(d)) connected.", said: Said("event.drive.on", .text(Text.safe(d.label ?? d.name, max: 40)))) }
            for d in old.values where now[d.id] == nil { await log("drive", "\(Say.drive(d)) disconnected.", said: Said("event.drive.off", .text(Text.safe(d.label ?? d.name, max: 40)))) }
        }
        knownDrives = now
        await remember(v.map { ($0, macID) }, own: true)
        await settleNeeds(.drive); await noticeDrives(all)
    }
    /// What was seen of the drives here, or of those on the other Macs, and what of it is on the disk already.
    private struct DriveLog: Sendable {
        struct Line: Equatable, Sendable { var name: String, label: String?, mac: String }
        var seen: [String: (line: Line, spare: Double, at: Double)] = [:], saved: [String: Line] = [:], savedAt: TimeInterval?
    }
    private var driveLogs: [Bool: DriveLog] = [:]      // true: here
    static let driveSave: TimeInterval = 600
    /// One that did not say how full it is may not be answering at all, so it does not count as seen.
    /// A look that found the same is kept in memory. It goes to the disk when a drive came, went or changed, every ten minutes, and before a sleep or a stop.
    private func remember(_ every: [(drive: DriveInfo, mac: String)], own: Bool) async {
        let all = every.filter { $0.drive.spaceKnown != false }, now = Date().timeIntervalSince1970; var log = driveLogs[own] ?? DriveLog(), there: Set<String> = []
        for (d, mac) in all {
            driveNames[d.id] = d.label ?? d.name; there.insert(d.id)
            log.seen[d.id] = (.init(name: d.name, label: d.label, mac: mac), Double(d.spareBytes) / 1e9, now)
        }
        driveLogs[own] = log
        let isDue = log.savedAt.map { !(0..<Self.driveSave).contains(clocks().all - $0) } ?? true
        if isDue || Set(log.saved.keys) != there || there.contains(where: { log.seen[$0]?.line != log.saved[$0] }) { await saveDrives(own, there) }
    }
    /// `there`: those that are attached now. One that went is written once more, with when it was last seen, and is let go then.
    private func saveDrives(_ own: Bool, _ there: Set<String>? = nil) async {
        guard let all = driveLogs[own]?.seen, !all.isEmpty else { return }
        let saved = await db("drive") { try await $0.transaction { t in for (id, d) in all {
            try t.run("INSERT INTO server_drive VALUES(?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,label=COALESCE(excluded.label,label),mac=excluded.mac,seen=excluded.seen,spare=excluded.spare", [.text(id), .text(d.line.name), d.line.label.map { .text($0) } ?? .null, .text(d.line.mac), .real(d.at), .real(d.spare)]) } } }
        guard saved, var log = driveLogs[own] else { return }
        if let there { log.seen = log.seen.filter { there.contains($0.key) || $0.value.at > all[$0.key]?.at ?? 0 } }
        log.saved = all.filter { log.seen[$0.key] != nil }.mapValues(\.line); log.savedAt = clocks().all; driveLogs[own] = log
    }
    func refreshAwake(tick: Bool = false) async {
        // One at a time, and each caller gets a reading taken after it asked.
        let before = awakeTurn, t = Task { await before?.value; await readAwake(tick: tick) }; awakeTurn = t; await t.value
    }
    private var awakeTurn: Task<Void, Never>?
    private func readAwake(tick: Bool) async {
        await feedAwake()
        // The list may be incomplete. Only the positive evidence in the latest scan counts here.
        let s = maintenance, busy = awakeScan.fresh(75) && awakeScan.value?.runs.contains(where: \.needsTheMac) == true
        // Said inside the question: a tick tells each end once, and one that comes late is still told.
        let tell: @Sendable ([Hold]) async -> Void = { for h in $0 { await self.log("hold", "Hold \(h.id) by \(Say.tool(h.by)) ended.", said: Said("event.hold.over", Say.doer(h.by))) } }
        if tick, let both = awakeBeat {
            if let v = await ask("power-tick", 8, { let b = await both.beat(agentsBusy: busy); await tell(b.ended); return b.status }) { awake.set(v); await noticePause(); return }
        } else if tick { _ = await ask("power-tick", 8) { await tell(await s.expireHolds(busy: busy)) } }
        if let v = await ask("awake", 6, { await s.awakeStatus() }) { awake.set(v); await noticePause() } else { awake.why = stuck("awake") }
    }
    func refreshStorage(tick: Bool = false) async {
        let s = maintenance
        if tick { _ = await ask("storage-tick", 60) { for e in await s.reconcileStorage() { await self.log(e) } } }
        if let v = await ask("storage", 15, { await s.storageStatus() }) { storage.set(v); await settleNeeds(.move) } else { storage.why = stuck("storage") }
    }
    private(set) var oldBackup: BackupStatus?               // the older backup, once copies of agent history took over
    func refreshBackup() async {
        let s = maintenance
        if s.hasCopies, let v = try? await setupStore.choices(), case let plan = HistoryPlan(v), plan.chosen {
            if oldBackup == nil, config.libraryRootID != nil { oldBackup = await ask("backup-status", 10, { await s.backupStatus() }) }
            if let st = await ask("copies-status", 10, { await s.copiesStatus() }), let st { backup.set(Maintenance.backup(st, on: plan.on, paused: (try? await ctx.db.get("history.paused")) == "1")) } else { backup.why = stuck("copies-status") }; return
        }
        if var v = await ask("backup-status", 10, { await s.backupStatus() }) {
            // Nobody has chosen to save chats, so there is nowhere to save them. That is a choice not made yet, not a fault.
            if config.libraryRootID == nil, v.destination == nil, v.lastFinished == nil { v.health = .unknown; v.message = BackupStatus.never }
            backup.set(v)
        } else { backup.why = stuck("backup-status") }
    }
    func refreshProxy(check: Bool = false) async {
        let s = maintenance, before = proxy.value?.state
        guard let v = await ask("vpn", 12, { await s.vpnStatus(check: check) }) else { proxy.why = stuck("vpn"); return }
        proxy.set(v)
        if let before, before != v.state, v.state == .on || v.state == .off || v.state == .failed { await log("vpn", v.vpn?.outage.map { "\($0.title). \($0.body)" } ?? v.vpn?.said ?? "VPN: \(v.state.rawValue).") }
    }
    func refreshSync() async { let s = peerSync; if let v = await ask("sync-status", 8, { await s.status() }) { sync.set(v) } else { sync.why = stuck("sync-status") } }
    private var manualUsage: Task<Void, Never>?
    /// All windows share one refresh, including the wait for any earlier account read.
    /// A slow provider can finish after the button stops waiting. Its answer still reaches the cache.
    func refreshUsageNow(wait seconds: Double = 20) async throws {
        let before = accounts.at
        let task: Task<Void, Never>
        if let manualUsage { task = manualUsage }
        else {
            task = Task {
                defer { self.manualUsage = nil }
                async let local: Void = self.refreshAccounts(fresh: true)
                _ = await self.askNow(self.config.peers.map(\.id), preferDirect: true)
                await local
            }
            manualUsage = task
        }
        do { try await within(seconds, on: Lanes.look) { await task.value } }
        catch {
            let why = "The usage refresh did not finish in time."
            if manualUsage == task, accounts.at == before { accounts.why = why }
            throw Failure(.stale, why, fix: "Check the last reading and try again shortly.", retry: "safe")
        }
        if let why = accounts.why { throw Failure(.stale, why, fix: "Try refreshing usage again shortly.", retry: "safe") }
    }

    private var allowances: [ProviderAllowance] = []
    private var allowanceTurn: Task<Void, Never>?

    // A sleeping CLI must not delay other accounts or the regular collection loop.
    private func refreshAllowances(fresh: Bool) async {
        if allowanceTurn == nil {
            allowanceTurn = Task {
                let next = await readings.allowances(fresh: fresh)
                if allowances != next { allowances = next; changes.bump(.accounts) }
                allowanceTurn = nil
            }
        }
        if fresh { await allowanceTurn?.value }
    }

    private var accountsTurn: Task<Void, Never>?
    /// One after another, so a list that was read before a check ended is never put down after the one that followed it.
    func refreshAccounts(fresh: Bool = false) async {
        let before = accountsTurn, t = Task { await before?.value; await self.readAccounts(fresh: fresh) }
        accountsTurn = t; await t.value; if accountsTurn == t { accountsTurn = nil }
    }
    /// A check can take longer than the question that started it. Waits and the panel hear of it when it ends, not at the next round.
    func followAccounts() async {
        await PaceCache.shared.follow(self, db: ctx.db)
        await readings.whenChecked { [weak self] in await self?.refreshAccounts() }
    }
    func reloadForecasts() async {
        // Keep today's account names and limits even if the refresh times out.
        accounts.value = accounts.value?.map { var a = $0; a.forecasts = []; a.paces = nil; return a }
        await refreshAccounts()
    }
    private func readAccounts(fresh: Bool) async {
        let s = readings
        async let extra: Void = refreshAllowances(fresh: fresh)
        guard let v = await ask("usage", 90, { await s.accounts(fresh: fresh) }) else { accounts.why = stuck("usage"); return }
        accounts.set(await shaded(v)); await noteLimits(); await settleNeeds(.account); await noticeAccounts(); await speakOfLimits()
        await extra
    }
    private var shades: [String: AccountShade]?
    /// Each account of this Mac with the step of colour it was given. A new one takes the next that no account of its maker has on any Mac, once the other Macs have been heard of.
    private func shaded(_ list: [AccountUsage]) async -> [AccountUsage] {
        if shades == nil { shades = (try? await ctx.db.get("account.shades")).flatMap { $0 }.flatMap { try? Wire.decoder().decode([String: AccountShade].self, from: Data($0.utf8)) } ?? [:] }
        var mine = list.map { var a = $0; a.shade = shades?[a.id]; return a }
        guard peers.value != nil || config.peers.isEmpty, mine.contains(where: { $0.shade == nil && !Accounts.isBlank($0) }) else { return mine }
        let all = Accounts.merge([(macID, true, mine)] + (peers.value ?? []).filter { $0.id != macID }.map { ($0.id, $0.state == .live, $0.accounts) }, names: [:]), steps = AccountShade.steps(all), now = Date()
        for i in mine.indices where mine[i].shade == nil && !Accounts.isBlank(mine[i]) {
            guard let row = all.first(where: { $0.id == mine[i].id || $0.idsOn?[macID]?.contains(mine[i].id) == true }) else { continue }
            mine[i].shade = row.shade ?? steps[row.id].map { AccountShade(step: $0, at: now) }; shades?[mine[i].id] = mine[i].shade
        }
        if let d = try? Wire.encoder().encode(shades) { try? await ctx.db.set("account.shades", String(decoding: d, as: UTF8.self)) }
        return mine
    }
    private var activeRound: Int?
    /// One unresponsive Mac must not hold back a good answer from another. A change word,
    /// command or replacement while waiting still wins over this round.
    private func earlyPeer(_ m: MacSnapshot, at received: Date, spec: PeerSpec, began: Date, question n: Int) async {
        func current() -> Bool { activeRound == n && accepts(m.id, n) && config.peers.contains(spec) }
        guard m.state == .live, current() else { return }
        await readLives([m], began: began, question: n)
        guard current() else { return }
        await meet([m])
        guard current() else { return }
        recordReply(m.id, m.state, question: n, began: began, at: received)
        let answer = sinceAct(m, began: began)
        if let i = peers.value?.firstIndex(where: { $0.id == m.id }) { peers.value![i] = answer }
        else { peers.value = (peers.value ?? []) + [answer] }
    }

    func refreshPeers(reusingRecent: Bool = false) async {
        let s = peerSync, began = Date()
        // Another round is under way, as after one change on several Macs. That one brings the answer: nobody is silent because of this one.
        if let open = inflight.since("peers"), began.timeIntervalSince(open) < 25 { return }
        let listed = config.peers
        // An explicit or event-driven read just paid for this Mac. Only the automatic round
        // can share it. Never give that answer a new timestamp or skip the next round too.
        let recent = Set(listed.filter { p in
            guard reusingRecent, let h = heard[p.id], h.direct, h.reusable,
                  h.at > (roundAt ?? .distantPast), (0..<Self.justHeard).contains(began.timeIntervalSince(h.at)) else { return false }
            return peers.value?.contains { $0.id == p.id && $0.state == .live } == true
        })
        roundAt = began; asks += 1; let n = asks
        activeRound = n
        defer { if activeRound == n { activeRound = nil } }
        guard let replies = await ask("peers", 25, { [weak self] in
            await s.round(excluding: recent, deadline: 15) { [weak self] reply in
                guard let spec = listed.first(where: { $0.id == reply.mac.id }) else { return }
                await self?.earlyPeer(reply.mac, at: reply.at, spec: spec, began: began, question: n)
            }
        }) else {
            peers.why = stuck("peers")
            for id in heard.keys where accepts(id, n) && !recent.contains(where: { $0.id == id }) { heard[id] = nil }
            return
        }
        var v = replies.map(\.mac)
        if listed != config.peers {
            v.removeAll { m in !listed.contains { $0.id == m.id && config.peers.contains($0) } }
        }
        await readLives(v, began: began, question: n); await meet(v.filter { accepts($0.id, n) })
        // A round can omit a Mac altogether. Keep its reading, but only a later answer can keep it live.
        let there = peers.value ?? []; var judged: Set<String> = []      // whom this round says something of
        v = v.compactMap { m in
            guard accepts(m.id, n) else {
                if heard[m.id]?.question == n, heard[m.id]?.reusable == true { judged.insert(m.id) }
                return there.first { $0.id == m.id }
            }
            judged.insert(m.id)
            let at = replies.first(where: { $0.mac.id == m.id })?.at ?? began
            recordReply(m.id, m.state, question: n, began: began, at: at)
            return sinceAct(m, began: began)
        }
        for var old in there where !v.contains(where: { $0.id == old.id }) && config.peers.contains(where: { $0.id == old.id }) {
            if accepts(old.id, n), recent.contains(where: { $0.id == old.id && config.peers.contains($0) }), heard[old.id]?.reusable == true {
                judged.insert(old.id)
            } else if accepts(old.id, n) {
                heard[old.id] = nil; judged.insert(old.id)
                if old.state == .live || old.isPartlyOld { old.state = .lastKnown; old.why = "It did not answer just now."; old.way = nil }
            }
            v.append(old)
        }
        // A skipped Mac should not jump to the end of the list.
        if !recent.isEmpty {
            let order = config.peers.map(\.id)
            v.sort { (order.firstIndex(of: $0.id) ?? order.count) < (order.firstIndex(of: $1.id) ?? order.count) }
        }
        peers.set(v)
        roundLive = Set(v.filter { $0.state == .live }.map(\.id))
        await readings.heard(livePeers)
        for m in v {
            if lives[m.id] != nil { knownPeers[m.id] = false; continue }
            // A word or a broken link came meanwhile, and the check of it is still under way. That is neither a stop nor a return.
            guard judged.contains(m.id) else { continue }
            let live = m.state == .live
            if let was = knownPeers[m.id], was != live { await log("mac", live ? "\(Text.safe(m.title, max: 30)) is replying again." : "\(Text.safe(m.title, max: 30)) has stopped replying.", said: Said(live ? "event.mac.back" : "event.mac.gone"), mac: m.id) }
            knownPeers[m.id] = live
        }
        await remember(v.filter { $0.state == .live }.flatMap { m in m.drives.filter { $0.kind != .internal }.map { ($0, m.id) } }, own: false)
        await noteLimits(); await settleNeeds(.mac); await settleNeeds(.account); await noticeMacs(); await noticeAccounts()
    }
    /// Asks these Macs at this moment, for somebody who will only take a current answer. One heard from a few seconds ago is not asked again.
    /// Returns those that did not answer. The round of every minute stays as it is. `after`: only the answer to a question later than that one will do.
    /// A manual refresh asks past a background round, but still shares a recent direct reply.
    func askNow(_ ids: [String], within seconds: Double = 6, after: Int = 0, preferDirect: Bool = false) async -> Set<String> {
        let now = Date(), due = Set(ids).filter { id in
            guard let h = heard[id], h.reusable, !preferDirect || h.direct else { return true }
            return !(0..<Self.justHeard).contains(now.timeIntervalSince(h.at))
        }
        guard !due.isEmpty else { return [] }
        let got = await withTaskGroup(of: (String, Question, Reply).self) { g in
            for id in due { g.addTask { let q = await self.question(id, seconds, after: after); return (id, q, await q.answer.value) } }
            var out: [String: (q: Question, reply: Reply)] = [:]; for await (id, q, reply) in g { if asking[id]?.n == q.n { asking[id] = nil }; out[id] = (q, reply) }; return out
        }
        // A word or a newer answer can arrive at any suspension point.
        for a in got.values { if let m = a.reply.m { await readLives([m], began: a.q.began, question: a.q.n) } }
        await meet(got.filter { accepts($0.key, $0.value.q.n) }.compactMap(\.value.reply.m))
        var list = peers.value ?? [], hasNews = false
        for (id, a) in got where accepts(id, a.q.n) && config.peers.contains(where: { $0.id == id }) {
            recordReply(id, a.reply.m?.state, question: a.q.n, began: a.q.began, at: a.reply.at, direct: true)
            guard let m = a.reply.m.map({ sinceAct($0, began: a.q.began) }) else { if let i = list.firstIndex(where: { $0.id == id }), list[i].state == .live || list[i].isPartlyOld { list[i].state = .lastKnown; list[i].why = "It did not answer just now."; list[i].way = nil }; continue }
            if m.state == .live { hasNews = true }
            if let i = list.firstIndex(where: { $0.id == id }) { list[i] = m } else { list.append(m) }
        }
        list = list.filter { m in config.peers.contains { $0.id == m.id } }; peers.value = list
        // Its limits count here as they do after a round: for whoever waits for room, and for what this Mac need not ask itself.
        if hasNews { await readings.heard(livePeers); await noteLimits(); await settleNeeds(.account); await noticeAccounts() }
        return due.subtracting(livePeers.filter { heard[$0.id]?.reusable == true }.map(\.id))
    }
    /// Questions to the other Macs are numbered, as the time of day can be put back. `shownOf`: the one whose answer is shown of each Mac.
    private struct Reply: Sendable { var m: MacSnapshot?, at: Date }
    private struct Question: Sendable { var n: Int, began: Date, answer: Task<Reply, Never> }
    private var asking: [String: Question] = [:], shownOf: [String: Int] = [:]; private(set) var asks = 0
    /// One question at a time to each Mac. Whoever comes meanwhile waits for the same answer.
    private func question(_ id: String, _ seconds: Double, after: Int) async -> Question {
        while let q = asking[id] { if q.n > after && accepts(id, q.n) { return q }; _ = await q.answer.value; if asking[id]?.n == q.n { asking[id] = nil } }
        asks += 1; let s = peerSync, q = Question(n: asks, began: Date(), answer: Task { Reply(m: await self.ask("peer " + id, seconds + 1, { await s.snapshot(of: id, deadline: seconds) }) ?? nil, at: Date()) })
        asking[id] = q; return q
    }
    /// A word or a broken link supersedes even an answer still on its way.
    func accepts(_ id: String, _ n: Int) -> Bool { n > (shownOf[id] ?? 0) }
    func lost(_ id: String) async {
        guard lives[id] == nil else { return }
        shownOf[id] = asks; heard[id] = nil; changes.bump(.peers)
        _ = await askNow([id], after: asks)
    }
    /// The check started on loss may still be in flight. It cannot tell us what changed on return.
    func rejoined(_ id: String) async {
        guard lives[id] == nil else { return }
        shownOf[id] = asks; heard[id]?.reusable = false
        _ = await askNow([id], after: asks)
    }
    func forgetBeforeWake() {
        heard.removeAll()
        for p in config.peers { shownOf[p.id] = asks }
    }
    static let justHeard: TimeInterval = 10
    // Date each reply here. A hold or a word can end ten-second reuse without ageing the whole reading.
    private var heard: [String: (at: Date, reusable: Bool, question: Int, direct: Bool)] = [:]
    private func recordReply(_ id: String, _ state: Freshness?, question n: Int, began: Date, at: Date, direct: Bool = false) {
        guard state == .live else { heard[id] = nil; return }
        shownOf[id] = n
        heard[id] = lives[id] == nil ? (at, !isFromBefore(id, began), n, direct) : nil
    }
    func lastReply(_ m: MacSnapshot, now: Date = Date()) -> Date? {
        guard m.state == .live, lives[m.id] == nil, let at = heard[m.id]?.at, (0..<240).contains(now.timeIntervalSince(at)) else { return nil }
        return at
    }
    var livePeers: [MacSnapshot] { (peers.value ?? []).filter { lastReply($0) != nil } }
    func forgetHeard() { for id in heard.keys { heard[id]?.reusable = false } }    // for tests
    private var awakeActs: [String: Date] = [:]    // when somebody here last changed what keeps each Mac awake
    /// A hold was taken, renewed or given back there, so what is known of its holds here is from before. Only an answer to a question asked later counts.
    func changedAwake(on id: String) {
        awakeActs[id] = Date(); heard[id]?.reusable = false
        if let i = peers.value?.firstIndex(where: { $0.id == id }) { peers.value![i] = sinceAct(peers.value![i], began: .distantPast) }
    }
    /// What a Mac answered to an act is newer than the picture of it here.
    func learned(_ id: String, awake: AwakeReport? = nil, vpn: VPNReport? = nil) {
        if let awake { learntAwake[id] = (Date(), awake) }; if let vpn { learntVPN[id] = (Date(), vpn) }
        if let i = peers.value?.firstIndex(where: { $0.id == id }) { peers.value![i] = sinceAct(peers.value![i], began: .distantPast) }
    }
    /// Kept because a round that was under way during the act comes in after it, with what was before.
    private var learntAwake: [String: (at: Date, report: AwakeReport)] = [:], learntVPN: [String: (at: Date, report: VPNReport)] = [:]
    private func isFromBefore(_ id: String, _ began: Date) -> Bool { awakeActs[id].map { began <= $0 } ?? false }
    private func sinceAct(_ m: MacSnapshot, began: Date) -> MacSnapshot {
        var m = m; if let v = learntVPN[m.id], began <= v.at { m.proxy?.vpn = v.report } else { learntVPN[m.id] = nil }
        if let a = learntAwake[m.id], began <= a.at, awakeActs[m.id].map({ $0 <= a.at }) ?? true { m.awake?.report = a.report; m.awake?.mode = a.report.mode; return m }
        learntAwake[m.id] = nil; guard isFromBefore(m.id, began), m.awake?.report != nil else { return m }
        m.awake!.report!.listRead = false; return m
    }
    func forgetReply(_ id: String, through n: Int? = nil) {
        if let n { shownOf[id] = n }
        // Only a Mac that went away can come back. A word that something changed there is not a return.
        if lives[id] != nil { heard[id] = nil; knownPeers[id] = false } else { heard[id]?.reusable = false }
    }
    func refreshConfig() async {
        let new = await ctx.config.value, isNew = (new.notify, new.notifyTarget, new.notifySound) != (config.notify, config.notifyTarget, config.notifySound) || new.noticeChoice != config.noticeChoice; if isNew { list.change += 1 }
        if new.peers != config.peers {
            for p in config.peers where !new.peers.contains(where: { $0.id == p.id && $0.uuid == p.uuid && $0.hosts == p.hosts }) {
                shownOf[p.id] = asks; heard[p.id] = nil; changes.bump(.peers)
            }
        }
        config = new; forgetFarHolds(); if isNew { await noticed { _ in } }
    }
    func forgetPeer(_ id: String) { endLive(id); heard[id] = nil; shownOf[id] = asks; awakeActs[id] = nil; learntAwake[id] = nil; learntVPN[id] = nil; peers.value?.removeAll { $0.id == id }; knownPeers[id] = nil; farHolds = farHolds.filter { $0.value != id } }
    /// A minute more than was asked for, because the answer took time to come back.
    func tookFarHold(_ id: String, on peer: String, for seconds: Double) { rememberFarHold(id, on: peer); farHoldEnds[id] = .now + .seconds(seconds + 60) }
    func endedFarHold(_ id: String, on peer: String) { if farHolds[id] == peer { farHolds[id] = nil; farHoldEnds[id] = nil } }
    func forgetFarHolds(at now: ContinuousClock.Instant = .now) { for (id, end) in farHoldEnds where end <= now { farHolds[id] = nil; farHoldEnds[id] = nil } }
    var farHoldCount: Int { farHolds.count }
    func currentConfig() -> Config { config }

    // MARK: Events
    /// `said`: the same as facts, for a person. docs/CONTRACT.md, "Sentences in other languages".
    func log(_ kind: String, _ text: String, said: Said? = nil, mac: String? = nil) async { await log(EventItem(mac: mac ?? macID, kind: kind, text: text, said: said)) }
    func log(_ e: EventItem) async { recent.insert(e, at: 0); if recent.count > 60 { recent.removeLast(recent.count - 60) }; await db("event") { try await $0.log(e) } }
    private var dbTrouble: Date?
    /// A failed write must not stop the helper, but it is not hidden: it goes to the log file.
    @discardableResult func db(_ what: String, _ f: @Sendable (Database) async throws -> Void) async -> Bool {
        do { try await f(ctx.db); return true } catch { if dbTrouble.map({ Date().timeIntervalSince($0) > 300 }) ?? true { dbTrouble = Date(); FileHandle.standardError.write(Data("Could not save \(what): \(error)\n".utf8)) }; return false }
    }
    private func noteLimits() async {
        for a in mergedAccounts() where a.limits.state == .live { for w in a.limits.value ?? [] {
            guard let p = w.usedPercent, w.isCurrent() else { continue }
            let k = a.id + "/" + w.id
            if let was = knownLimits[k] { for line in [95.0, 80.0] where was < line && p >= line { await log("limit", "\(a.provider.title) \(Say.name(w.title, max: 40)) is \(Int(p))% used.", said: Said(w.id == "5h" ? "event.limit.hours" : w.id == "week" ? "event.limit.week" : "event.limit.other", .text(a.id), .percent(Double(Int(p))))); break } }
            knownLimits[k] = p
        } }
    }

    // MARK: Requests
    /// A failed read keeps the old list and says so. It is never taken for an empty one.
    func reloadNeeds() async {
        let before = list.change; needReads += 1
        do { let n = try await needs.open(); if n.map(\.item) != openNeeds.map(\.item) || !list.isGood { list.change += 1 }; list.at = Date(); list.isGood = true; openNeeds = n }
        catch { if list.isGood { list.change += 1 }; list.isGood = false; changes.bump(.needs); FileHandle.standardError.write(Data("Could not read the requests: \(error)\n".utf8)) }
        if list.change != before { await speak() }
    }
    func needDesk() -> NeedDesk {
        let state: Freshness = list.isGood && list.at.map { Date().timeIntervalSince($0) < 75 } == true ? .live : list.at == nil ? .unknown : .lastKnown
        let sees = livePeers.filter { !strangers.contains($0.id) }.compactMap(\.desk?.source).sorted()
        var d = NeedDesk(source: source, state: state, at: list.at, change: list.change, on: config.notify, target: config.notifyTarget, sound: config.notifySound ?? false, sees: sees)
        d.kinds = config.noticeChoice.kinds.map(\.rawValue).sorted(); d.news = noticeWatch.news(at: Date()); d.told = noticeWatch.told; return d
    }
    /// Notes who answers on each route.
    private func meet(_ all: [MacSnapshot]) async {
        var now = sources.filter { p, _ in config.peers.contains { $0.id == p } }; strangers = strangers.filter { now[$0] != nil }
        for m in all where m.state == .live { guard let s = m.desk?.source, let hosts = config.peers.first(where: { $0.id == m.id })?.hosts else { continue }
            if let k = now[m.id], k.source != s, k.hosts == hosts { strangers.insert(m.id) } else { strangers.remove(m.id); now[m.id] = Known(source: s, hosts: hosts) } }
        guard now.mapValues(\.source) != sources.mapValues(\.source) || now.mapValues(\.hosts) != sources.mapValues(\.hosts) else { return }
        sources = now; let json = String(decoding: Wire.bytes(now), as: UTF8.self); await db("which Mac is which") { try await $0.set("need.sources", json) }
    }
    func source(of peer: String) -> String? { sources[peer]?.source }
    func isStranger(_ peer: String) -> Bool { strangers.contains(peer) }

    private(set) var needReads = 0
    static let needsRead: TimeInterval = 40      // with a beat of 15 seconds the list is never more than 60 old, and counts as current for 75
    /// Clears what a newer good reading shows to be settled, once, snoozed or not. Nothing else clears a request by itself.
    private func settleNeeds(_ kind: NeedStore.Condition.Kind) async {
        var cleared = false
        for r in openNeeds { guard let c = r.condition, c.kind == kind, isMet(c, since: r.item.createdAt) else { continue }; cleared = true
            do { if case .now = try await needs.clear(r.item.id, why: "met", reading: r.item.text) { await log("need", "Item cleared · \(Router.met(c.kind)) · \(r.item.id)", said: Said("event.need.cleared")) } } catch { FileHandle.standardError.write(Data("Could not clear a request: \(error)\n".utf8)) } }
        // Four kinds ask in one beat, and the list says how old it is. One read is enough for all of them.
        if cleared || !list.isGood || list.at.map({ !(0..<Self.needsRead).contains(Date().timeIntervalSince($0)) }) ?? true { await reloadNeeds() }
    }
    /// An allowance beside the ordinary one, or a figure from an earlier answer, says nothing about room now.
    private func windows(_ id: String) -> [LimitWindow]? { mergedAccounts().first { $0.id == id }.flatMap { a in a.limits.state == .live ? a.limits.value?.filter { $0.extra != true && $0.isCurrent() } : nil }.flatMap { $0.isEmpty ? nil : $0 } }
    func isMet(_ c: NeedStore.Condition, since: Date) -> Bool {
        switch c.kind {
        case .drive: return drives.why == nil && drives.fresh(75) && drives.at.map { $0 > since } == true && everyDrive.contains { $0.id == c.id && $0.kind != .network && $0.mountPath != nil && $0.spaceKnown != false }
        case .mac: return peers.value?.contains { $0.desk?.source == c.id && !strangers.contains($0.id) && (lastReply($0) ?? .distantPast) > since } == true
        case .account:
            return mergedAccounts().contains { $0.id == c.id && $0.limits.at.map { $0 > since } == true && $0.hasRoom(below: 90) }
        case .move: return storage.at.map { $0 > since } == true && storage.value?.stores.contains { $0.id == c.id && (c.place == nil ? $0.phase == .original : $0.phase == .switched && $0.rootID == c.place) } == true
        }
    }
    /// Seen not to be so, by a reading that is current now. A missing reading is not that.
    func isUnmet(_ c: NeedStore.Condition) -> Bool {
        switch c.kind {
        case .drive: return drives.why == nil && drives.fresh(75) && !everyDrive.contains { $0.id == c.id }
        case .mac: return peers.why == nil && peers.fresh(240) && !livePeers.contains { $0.desk?.source == c.id }
        case .account: return windows(c.id)?.contains { ($0.usedPercent ?? 0) >= 90 && !$0.resetPassed() } == true || (windows(c.id) != nil && mergedAccounts().contains { $0.id == c.id && !$0.mayWork && $0.ordinaryUsageAllowed == false })
        case .move: return true
        }
    }
    /// The same for every request that waits for the same thing, on whichever Mac.
    func cause(_ c: NeedStore.Condition) -> String {
        switch c.kind { case .drive: "drive/\(source)/\(c.id)"; case .mac: "mac/\(c.id)"; case .move: "move/\(source)/\(c.id)"
        case .account: "account/\(c.id)/" + (windows(c.id) ?? []).map(\.id).sorted().joined(separator: ",") }
    }

    /// The agent row of a process this helper saw asking.
    func session(_ pid: Int32?) -> String? { pid.flatMap { p in agents.value?.first { $0.pid == p }?.id } }

    // One item for each store, whatever went wrong and however often.
    private func mover(_ store: String) -> NeedStore.Asker { .init(key: "helper/\(store)", isCertain: true, by: NeedItem.helper, via: nil, claimed: false) }
    func moveFailed(_ store: String, to root: String?, _ why: String) async {
        do { _ = try await needs.raise(.init(text: "Moving \(store) did not finish. \(Text.safe(why, max: 50))", asker: mover(store), ref: store, condition: .init(kind: .move, id: store, place: root)), limit: nil) }
        catch { FileHandle.standardError.write(Data("Could not save a failed move: \(error)\n".utf8)) }
        await reloadNeeds()
    }
    func moveSettled(_ store: String) async { for r in openNeeds where r.run == mover(store).key { if (try? await needs.clear(r.item.id, why: "met")) != nil { await log("need", "Item cleared · \(Router.met(.move)) · \(r.item.id)", said: Said("event.need.cleared")) } }; await reloadNeeds() }

    /// Something this Mac already has under that id: a drive, a Mac or an account.
    func knows(_ ref: String) -> Bool { macs().contains { $0.id == ref || $0.drives.contains { $0.id == ref } } || mergedAccounts().contains { $0.id == ref } }

    // MARK: Holds on other Macs. PowerKit knows whose each one here is
    func rememberFarHold(_ id: String, on peer: String) { farHolds[id] = peer }
    func farHold(_ id: String) -> [String] { farHolds[id].map { [$0] } ?? (peers.value ?? []).filter { $0.awake?.holds.contains { $0.id == id } == true }.map(\.id) }

    // MARK: Progress of long jobs
    // Progress lines arrive on their own tasks. One that lands after the end must not bring the job back to life.
    private var movable: Set<String> = []
    func beginMoving(_ id: String) { movable.insert(id) }
    func setMoving(_ s: StoreStatus) { if movable.contains(s.id) { moving[s.id] = s } }
    func endMoving(_ id: String) { movable.remove(id); moving[id] = nil }
    func progress(_ job: String, _ line: String) { if progressNote[job] != nil { note(job, line) } }
    /// Marks the job as started, or says it already was. One step, so two callers cannot both start it.
    func begin(_ job: String) -> Bool { guard progressNote[job] == nil else { return false }; note(job, "Starting."); return true }

    // MARK: One sync at a time
    enum SyncStart: Sendable { case now, after, running }
    private var syncIsFull = false, fullSyncNext = false
    /// One step, so two requests at once cannot both start one, and a full sync is never dropped because an ordinary one was running.
    func reserveSync(force: Bool) -> SyncStart {
        if begin("sync") { syncIsFull = force; return .now }
        guard force, !syncIsFull, !fullSyncNext else { return .running }
        fullSyncNext = true; return .after
    }
    /// True: a full one was asked for meanwhile, and the place is kept for it.
    func releaseSync() -> Bool {
        if fullSyncNext { fullSyncNext = false; syncIsFull = true; note("sync", "Starting."); return true }
        syncIsFull = false; note("sync", nil); return false
    }

    // MARK: What the owner asked another Mac to do, so that Mac can check
    private var asked: [String: (mark: String, at: Date)] = [:]
    func vouch(_ id: String, mark: String) { asked = asked.filter { Date().timeIntervalSince($0.value.at) < 120 }; asked[id] = (mark, Date()) }
    func vouched(_ id: String) -> String? { asked[id].flatMap { Date().timeIntervalSince($0.at) < 120 ? $0.mark : nil } }
    func isMoving(_ id: String) -> Bool { moving[id] != nil }
    var isMovingAny: Bool { !movable.isEmpty }
    var update: UpdateGlance?          // which version answers here, and what is known of newer ones. See UpdateRequests.swift
    func note(_ job: String, _ line: String?) {
        let was = progressNote[job] != nil; progressNote[job] = line.map { Text.safe($0, max: 120) }
        if was != (line != nil), job == "backup" || job == "sync" { Task { await refreshAwake() } }      // a rule may wait for it, and a short one fits between two rounds
    }
    func running(_ job: String) -> Bool { progressNote[job] != nil }

    // MARK: The picture
    /// `all`: the Macs, already dated. A Mac that has not answered lately must not stay live in here alone.
    func mergedAccounts(_ all: [MacSnapshot]? = nil) -> [AccountUsage] {
        let lists = [(macID, accounts.fresh(Self.accountsFresh), accounts.value ?? [])] + (all ?? macs()).filter { $0.id != macID }.map { ($0.id, $0.state == .live, $0.accounts) }
        return Accounts.merge(lists, names: config.accountNames)
    }
    static let accountsFresh: TimeInterval = 600         // asked for every minute, or every three while the owner is away
    /// Files are being copied or moved, so the helper is left to finish.
    func isCopying() -> Bool {
        !progressNote.isEmpty || !moving.isEmpty || sync.value?.running == true || backup.value?.running == true || storage.value?.stores.contains { $0.phase == .copying || $0.phase == .verifying } == true
    }
    func canRestart() -> Bool {
        guard progressNote.isEmpty, moving.isEmpty, sync.fresh(90), sync.value?.running == false,
              backup.fresh(90), backup.value?.running == false, storage.fresh(90),
              storage.value?.stores.contains(where: { $0.phase == .copying || $0.phase == .verifying }) == false,
              awake.fresh(90), let a = awake.value, a.report?.state != .unknown,
              !(a.report?.mac ?? a.awake), a.report?.display != true, proxy.fresh(90), let p = proxy.value,
              p.state == .off || p.state == .notConfigured else { return false }
        guard let v = p.vpn else { return true }
        return !v.on && !v.listening && (v.state == .off || v.state == .notSetUp) && v.desktop?.on.isEmpty != false
    }
    func me() -> MacSnapshot {
        let host = self.host
        let core: [(String, Bool, String?)] = [("load", host.fresh(75), host.why), ("agents", agents.fresh(75), agents.why), ("drives", drives.fresh(75), drives.why)]
        let old = core.filter { !$0.1 }
        // Without even one complete list there is no last known count for the facts file.
        let unknown = agents.at == nil && (agentGap != nil || (host.at == nil && drives.at == nil))
        let state: Freshness = old.isEmpty ? .live : unknown ? .unknown : .lastKnown
        var st = storage.value; if var s = st { for (id, m) in moving { if let i = s.stores.firstIndex(where: { $0.id == id }) { s.stores[i] = m } }; st = s }
        var sy = sync.value; if let n = progressNote["sync"], sy != nil { sy!.running = true; sy!.message = n }
        var ba = backup.value; if let n = progressNote["backup"], ba != nil { ba!.running = true; ba!.message = n }
        var m = MacSnapshot(id: macID, title: config.macTitle, model: identity?.model ?? "", osVersion: identity?.os ?? "", appVersion: HelperServer.version, takenAt: [host.at, agents.at, drives.at].compactMap { $0 }.min() ?? Date(), state: state, why: old.isEmpty ? nil : MacSnapshot.notLately + old.map(\.0).joined(separator: ", ") + ". " + (old.first?.2 ?? "Still starting."), host: host.value, agents: agents.value ?? [], drives: drives.value ?? [], network: network.value, awake: awake.value, storage: st, backup: ba, proxy: proxy.value, sync: sy, accounts: accounts.fresh(Self.accountsFresh) ? accounts.value ?? [] : Accounts.dated(accounts.value ?? [], why: accounts.why ?? "Accounts were not checked lately."), needs: openNeeds.map(\.item))
        m.here = hereNow(); m.tailnet = tailnet
        if var u = update { u.busy = updateBusy(); m.update = u }; m.life = ownLife; m.still = standing.standing()
        if let since = agentGap, m.still?.contains(where: { $0.part == "agents" }) != true {
            m.still = (m.still ?? []) + [StandsStill(part: "agents", upTo: agents.at, since: since)]
        }
        if awake.value != nil, !awake.fresh(90), m.still?.contains(where: { $0.part == "awake" }) != true { m.still = (m.still ?? []) + [StandsStill(part: "awake", upTo: awake.at)] }
        m.allowances = allowances.isEmpty ? nil : allowances
        m.can = can.map { $0 + canFromReadings() }; m.blocked = blocked; m.setup = setup; m.desk = needDesk(); m.modelCode = modelCode; m.tools = tools; m.spec = hardware; m.speeds = tests.isEmpty ? nil : tests; m.condition = condition.value; m.accountsUnread = accounts.at == nil ? true : nil; return m
    }
    func fleet() -> FleetSnapshot {
        let all = macs()
        return FleetSnapshot(me: macID, macs: all, accounts: mergedAccounts(all), needs: Self.needs(all), events: recent)
    }
    private var drawn: (fleet: FleetSnapshot, stamp: UInt64, at: ContinuousClock.Instant, until: Date)?
    private(set) var drawings = 0
    /// `fleet()` for the jobs of one beat, which all look within the same moment. It is worked out again once anything in it was written or a reading in it has grown old, and after a second in any case.
    func pictureOfBeat() -> FleetSnapshot {
        let stamp = changes.stamp(.all), now = ContinuousClock.now
        if let d = drawn, d.stamp == stamp, now - d.at < .seconds(1), Date() < d.until { return d.fleet }
        let until = nextStale(), f = fleet(); drawings += 1; drawn = (f, stamp, now, until); return f
    }
    /// Every open request once: two routes to one Mac give one, and this Mac's own list and a current one come first.
    private static func needs(_ all: [MacSnapshot]) -> [NeedItem] {
        var seen: Set<String> = []; let rest = all.dropFirst()
        return (all.prefix(1) + rest.filter { $0.needsState == .live } + rest.filter { $0.needsState != .live }).flatMap(\.needs).filter { $0.clearedAt == nil && seen.insert($0.key).inserted }
    }
    /// Limits are no newer than the Mac or the list they came with.
    private static func aged(_ list: [AccountUsage], current: Bool) -> [AccountUsage] { current ? list : list.map { var a = $0; if a.limits.state == .live { a.limits.state = .lastKnown }; a.forecasts = []; return a } }
    /// This Mac first, then the others with what is known of them.
    private func macs() -> [MacSnapshot] {
        let mine = me(); var others = (peers.value ?? []).filter { $0.id != macID }
        for i in others.indices where others[i].state == .live && lastReply(others[i]) == nil { others[i].state = .lastKnown; others[i].way = nil; others[i].why = peers.why ?? "Not asked lately." }
        for p in config.peers where !others.contains(where: { $0.id == p.id }) { others.append(MacSnapshot(id: p.id, title: p.title, takenAt: .distantPast, state: .unknown, why: "It has not replied yet.")) }
        for i in others.indices { applyLife(&others[i]); others[i].accounts = Self.aged(others[i].accounts, current: others[i].state == .live) }
        // A note is only a second way: it stands beside what was last known, and never makes a Mac live.
        for i in others.indices { others[i].mail = others[i].state == .live ? nil : mails[others[i].id].flatMap { $0.note.at > others[i].takenAt ? $0 : nil } }
        // A list is only as current as the contact it came by.
        for i in others.indices where others[i].desk != nil && (others[i].state != .live || strangers.contains(others[i].id)) { others[i].desk!.state = strangers.contains(others[i].id) || others[i].desk!.at == nil ? .unknown : .lastKnown }
        return [mine] + others
    }
    // The mark of the last picture sent, so that "has anything changed" costs nothing until something is written or a reading grows old.
    private var marks: [String: (rev: String, stamp: UInt64, until: Date)] = [:]
    func isStill(_ scope: String, _ rev: String) -> Bool { marks[scope].map { $0.rev == rev && $0.stamp == changes.stamp(.all) && Date() < $0.until } ?? false }
    /// The picture with what `keep` needs. Fifteen seconds at most, whatever else happens.
    func stamped() -> (fleet: FleetSnapshot, stamp: UInt64, until: Date) { (fleet(), changes.stamp(.all), min(nextStale(), Date().addingTimeInterval(15))) }
    /// Local-only picture for `snapshot { scope: "me", since }`, avoiding peer assembly, merged accounts, needs and events.
    func stampedMe() -> (me: MacSnapshot, stamp: UInt64, until: Date) { (me(), changes.stamp(.all), min(nextStale(), Date().addingTimeInterval(15))) }
    func keep(_ scope: String, _ rev: String, stamp: UInt64, until: Date) { marks[scope] = (rev, stamp, until) }
    /// When the next reading that still counts as live stops doing so.
    private func nextStale() -> Date {
        let local = [(measuredHost.at, 75.0), (agents.at, 75), (drives.at, 75), (awake.at, 90), (list.at, 75), (accounts.at, Self.accountsFresh)].compactMap { at, s in at?.addingTimeInterval(s) }
        let replies = heard.values.map { $0.at.addingTimeInterval(240) }
        let limits = ((accounts.value ?? []) + (peers.value ?? []).flatMap(\.accounts)).flatMap { $0.limits.value ?? [] }.compactMap(\.resetsAt)
        return (local + replies + limits + [here?.until].compactMap { $0 }).filter { $0 > Date() }.min() ?? .distantFuture
    }
    /// Only deadlines that can change `IconSignal` (local core freshness, local needs list freshness, peer reply freshness).
    private func nextIconStale(now: Date) -> Date {
        let local = [(measuredHost.at, 75.0), (agents.at, 75), (drives.at, 75), (list.at, 75)].compactMap { at, s in at?.addingTimeInterval(s) }
        let replies = heard.values.map { $0.at.addingTimeInterval(240) }
        return (local + replies).filter { $0 > now }.min() ?? .distantFuture
    }

    static let iconParts: Changes.Part = [.host, .agents, .drives, .peers, .storage, .needs, .config]
    /// What the menu bar icon shows, and when it could change without anything being written: a reading grows old, or a snooze ends.
    func icon() -> (signal: IconSignal, until: Date) {
        let f = pictureOfBeat(), all = f.macs, now = Date(), l = RequestList(FleetSnapshot(me: macID, macs: all, accounts: [], needs: f.needs, events: []), now: now), open = l.pending + l.snoozed
        var signal = IconSignal(macs: all.map { .init(id: $0.id, state: $0.state, busy: $0.agents.contains(where: \.isWorking)) }, storage: all[0].storage?.stores.contains { $0.phase == .needsAttention } ?? false, needs: l.pending.map(\.id).sorted() + (setup?.asked.map { ["setup/" + $0.id] } ?? []))
        let (notices, ready) = noticeSignal(); signal.notices = notices
        return (signal, min(nextIconStale(now: now), open.compactMap(\.snoozedUntil).filter { $0 > now }.min() ?? .distantFuture, ready ?? .distantFuture))
    }
    /// Events made of our own words and measured facts. The others can carry what an agent, the owner or a failed program said.
    private static let plainEvents: Set = ["agent", "drive", "mac", "limit", "hold", "vpn", "setting"]
    /// For sandboxed readers: no emails, reasons, exit address, or anything an agent wrote.
    func facts() -> FleetSnapshot { Self.forAnyReader(fleet()) }
    static func forAnyReader(_ f: FleetSnapshot) -> FleetSnapshot {
        var f = f
        /// An address can turn up in any name a provider sends, whole or in part of it.
        func bare(_ s: String) -> String { s.contains("@") ? s.split(separator: " ").filter { !$0.contains("@") }.joined(separator: " ") : s }
        func clean(_ a: AccountUsage) -> AccountUsage {
            var a = a; a.email = nil; a.organisation = a.organisation.map(bare).flatMap { $0.isEmpty ? nil : $0 }; a.plan = a.plan.map(bare).flatMap { $0.isEmpty ? nil : $0 }
            a.displayName = bare(a.displayName); if a.displayName.isEmpty { a.displayName = a.provider.title }; return a
        }
        func clean(_ n: NeedItem) -> NeedItem { var n = n; n.text = ""; n.ref = nil; n.kind = nil; n.source = nil; n.to = nil; n.cause = nil; n.agentRun = nil; n.by = n.knownAuthor; return n }
        // Only the owner's own label for a drive goes out. What a drive is for can be anyone's words.
        let theirs = f.macs.flatMap(\.drives).filter { $0.labelBy != "owner" }.compactMap(\.label)
        func shown(_ e: EventItem) -> Bool {
            if !plainEvents.contains(e.kind) || e.text.hasPrefix("Owner's words:") { return false }
            return e.kind != "drive" || !e.text.contains(" named drive ") && !theirs.contains(where: { e.text.contains(Say.quote($0, max: 40)) })
        }
        f.accounts = f.accounts.map(clean); f.needs = f.needs.map(clean); f.events = f.events.filter(shown).map { var e = $0; e.text = bare(e.text); e.said = nil; return e }
        for i in f.macs.indices {
            for j in f.macs[i].drives.indices { f.macs[i].drives[j].purpose = nil; if f.macs[i].drives[j].labelBy != "owner" { f.macs[i].drives[j].label = nil; f.macs[i].drives[j].labelBy = nil } }
            f.macs[i].allowances = nil
            f.macs[i].accounts = f.macs[i].accounts.map(clean); f.macs[i].needs = f.macs[i].needs.map(clean); f.macs[i].proxy = f.macs[i].proxy?.withoutAddresses()
            f.macs[i].tailnet = f.macs[i].tailnet?.bare; f.macs[i].setup = nil; f.macs[i].speeds = nil; f.macs[i].blocked = nil; if let d = f.macs[i].desk { f.macs[i].desk = NeedDesk(source: "", state: d.state, at: d.at) }; f.macs[i].host?.readings?.others = nil; f.macs[i].host?.readings?.leftBehind = nil   // names of the owner's programs
            if let h = f.macs[i].awake?.holds { f.macs[i].awake!.holds = h.map { var h = $0; h.reason = ""; return h } }
            f.macs[i].awake?.otherHolders = []
            if let r = f.macs[i].awake?.report { f.macs[i].awake!.report = r.redacted }
        }
        return f
    }
    func seenDrives() async throws -> [(id: String, name: String, label: String?, mac: String, seen: Date, spareGB: Double)] {
        let rows = try await ctx.db.run("SELECT * FROM server_drive ORDER BY seen DESC LIMIT 200"), logs = Array(driveLogs.values)
        return rows.map { r in
            let id = r["id"]?.string ?? "", old = r["seen"]?.double ?? 0, n = logs.compactMap { $0.seen[id] }.max { $0.at < $1.at }.flatMap { $0.at >= old ? $0 : nil }
            return (id: id, name: n?.line.name ?? r["name"]?.string ?? "", label: n?.line.label ?? r["label"]?.string, mac: n?.line.mac ?? r["mac"]?.string ?? "",
                    seen: Date(timeIntervalSince1970: n?.at ?? old), spareGB: n?.spare ?? r["spare"]?.double ?? 0)
        }.sorted { $0.seen > $1.seen }
    }

    // MARK: Samples
    static func level(_ m: MacSnapshot) -> Double {
        if m.state != .live { return 0 }
        if m.storage?.stores.contains(where: { $0.health == .problem || $0.phase == .needsAttention }) == true { return 4 }
        if m.needsState == .live, m.needs.contains(where: { $0.isDue() }) { return 3 }
        return m.agents.contains(where: \.isWorking) ? 2 : 1
    }
    /// Looks and saves, for whoever needs it written now.
    func record() async { await look(); await save() }
    /// One beat of the scheduler: looks, and saves when it is time. A failed save is tried again when its cause can have passed.
    /// Nobody waits for the save: while a disk is slow the looks go on in memory.
    func beat() async { await look(); if recorder.saving == nil, recorder.isSaveDue(clocks().all, resting: isResting()) { Task(executorPreference: Lanes.work) { await self.save() } } }
    /// Takes down what is news since the last look. Nothing is written here. A long silence (sleep, restart, a new time on the clock) is a gap in every series, with its reason.
    func look() async {
        await resume()
        let host = measuredHost
        let t = clocks(), now = t.wall, f = pictureOfBeat(), all = Self.series(f), due = recorder.begin(t, series: all)
        recorder.part("host", failed: host.why != nil, at: now); recorder.part("agents", failed: agents.why != nil, at: now); recorder.part("drives", failed: drives.why != nil, at: now); recorder.part("network", failed: network.why != nil, at: now)
        for m in f.macs {
            let live = m.state == .live, mine = m.id == macID, src = mine ? "macos" : "peer"
            let busy: Double? = live && !(mine && agents.why != nil) ? Double(m.agents.filter(\.isWorking).count) : nil, awake: Double? = live && Say.holdsCurrent(m, local: mine, now: now) ? m.awake.flatMap { $0.awake ? 1 : $0.report.map { $0.others == nil || $0.state == .unknown } == true ? nil : 0 } : nil      // not known is a gap, never a zero
            for (k, v) in [("state/\(m.id)", mine && !live ? nil : Self.level(m)), ("agents/\(m.id)", busy), ("awake/\(m.id)", awake)] { recorder.put(k, v, at: now, src: src) }
            if due { for d in m.drives { recorder.put("disk/\(m.id)/\(d.id)", live && !(mine && drives.why != nil) ? d.knownSpare.map { Double($0) / 1e9 } : nil, at: now, src: src, step: 0.1) } }
            // Written only when they change. A Mac that does not answer has neither.
            let net = live && !(mine && network.why != nil)
            for (name, v) in [("power/\(m.id)", live ? m.host?.knownOnBattery.map { $0 ? 1.0 : 0 } : nil), ("net/\(m.id)", net ? NetSeries.value(m.network) : nil), ("signal/\(m.id)", net ? NetSeries.signal(m.network) : nil), ("link/\(m.id)", net ? NetSeries.link(m.network) : nil)] { recorder.put(name, v, at: now, src: src, still: .infinity, firstUnknown: false) }
            // On this Mac each look at the counters is counted once, over the time it was measured. Of another Mac only the figure of its last look is known.
            let cpu = live ? m.host?.knownCPU : nil, rows = RoomSeries.rows(m) ?? [], rates: Set = ["pcores/\(m.id)", "swap/\(m.id)"]
            if mine {
                if host.at != lastLook || cpu == nil {
                    let over = measured.flatMap { x in host.at.map { abs($0.timeIntervalSince(x.at)) < 10 } == true ? x.over : nil }, at = over == nil ? now : measured!.at
                    recorder.rate("cpu/\(m.id)", cpu, at: at, over: over, src: src, step: 2)
                    for r in rows where rates.contains(r.name) { recorder.rate(r.name, r.value, at: at, over: over, src: src, step: r.step, firstUnknown: false) }
                    lastLook = host.at
                }
                if due { for n in ["cpu/\(m.id)"] + rates.sorted() { recorder.close(n) } }
            } else if due { recorder.put("cpu/\(m.id)", cpu?.rounded(), at: now, src: src, step: 2); for r in rows where rates.contains(r.name) { recorder.put(r.name, r.value, at: now, src: src, step: r.step, still: RoomSeries.still, firstUnknown: false) } }
            // Heat and room are steps, so a change counts at once, and so does a reading that stops or starts, or passes a warning line. The percentages are looked at once a minute.
            for r in rows where !rates.contains(r.name) && (due || r.name.hasPrefix("heat/") || r.name.hasPrefix("room/") || recorder.isTurn(r.name, r.value)) { recorder.put(r.name, r.value, at: now, src: src, step: r.step, still: RoomSeries.still, firstUnknown: false) }
        }
        // Usage read on this Mac is recorded by the usage service; here only what another Mac read.
        let mine = Dictionary((accounts.value ?? []).filter { $0.limits.source != "peer" }.map { ($0.id, $0.limits.at ?? .distantPast) }, uniquingKeysWith: max)
        for a in f.accounts { guard let at = a.limits.at, at > (mine[a.id] ?? .distantPast), at > (peerUsageAt[a.id] ?? now.addingTimeInterval(-3600)) else { continue }
            peerUsageAt[a.id] = at; recorder.add(.init(account: a.id, windows: (a.limits.value ?? []).filter { $0.readAt == nil }, at: at, plan: a.plan)); for p in Self.points(a) { recorder.add(.init(series: "usage/\(a.id)/\(p.id)", value: p.value, at: at, src: "peer")) } }
        // What each Mac is, only when that changed. An older version tells its model and macOS only.
        for m in f.macs where m.state == .live || m.id == macID { var x = MacSpec(mac: m.id, from: .distantPast); x.modelCode = m.spec?.modelCode ?? m.modelCode; x.chip = m.spec?.chip.map { Text.safe($0, max: 60) }; x.cores = m.spec?.cores; x.memoryBytes = m.spec?.memoryBytes; x.os = m.spec?.os ?? (m.osVersion.isEmpty ? nil : m.osVersion)
            if x != knownSpecs[m.id], x.modelCode != nil || x.chip != nil || x.os != nil { recorder.add(x, at: now); knownSpecs[m.id] = x } }
        recorder.bound()
        await noteRoom(f, now)
    }
    private static func series(_ f: FleetSnapshot) -> [String] { f.macs.flatMap { m in (["agents", "cpu", "awake", "state", "power", "net"] + NetSeries.more + (m.host?.readings == nil ? [] : RoomSeries.names)).map { "\($0)/\(m.id)" } + m.drives.map { "disk/\(m.id)/\($0.id)" } } }
    /// Once after a start: nothing is known from when the last helper last looked. A record that cannot be read is asked again on the next beat.
    private func resume() async {
        guard !isResumed else { return }; let id = macID
        guard let (mark, state) = try? await ctx.db.reading({ d in (try d.get("readings.seen").flatMap(Double.init), try d.run("SELECT MAX(at) AS at FROM sample WHERE series=?", [.text("state/\(id)")]).first?["at"]?.double) }), !isResumed else { return }
        isResumed = true; let t = clocks(), now = t.wall.timeIntervalSince1970
        // An older helper leaves no mark, and wrote once a minute.
        let old = max(mark ?? 0, state.map { $0 + (mark == nil ? 60 : 0) } ?? 0); guard old > 0 else { return }
        let isBack = old > now + (mark == nil ? 65 : 5); guard isBack || now - old > (mark == nil ? 120 : 30) else { return }
        recorder.gap(from: Date(timeIntervalSince1970: old), to: t.wall, isBack ? .clock : now - t.all > old ? .off : .helper, Self.series(fleet()))
    }
    /// One write for everything that waits, gaps too. It leaves the memory only once the database has it. One at a time, and never while another is on its way.
    @discardableResult func save() async -> Bool {
        while let t = saveTurn { let ok = await t.value; if !ok || recorder.waiting.isEmpty { return ok } }
        guard let b = recorder.take() else { return true }
        let t = Task(executorPreference: Lanes.work) { await self.write(b) }; saveTurn = t; return await t.value
    }
    private func write(_ b: Recorder.Batch) async -> Bool {
        var trouble: SaveTrouble?; let before = recorder.trouble
        do {
            try await ctx.db.transaction { d in
                for x in b.rows {
                    // What another Mac read may have been saved before a restart.
                    if x.src == "peer", x.series.hasPrefix("usage/"), try !d.run("SELECT 1 FROM sample WHERE series=? AND at=? AND src='peer' LIMIT 1", [.text(x.series), .real(x.at.timeIntervalSince1970)]).isEmpty { continue }
                    // These say nothing until they change, so a gap in one that was never read is no news.
                    if x.src == "gap", (["power", "net"] + NetSeries.more).contains(where: { x.series.hasPrefix($0 + "/") }), try d.run("SELECT value FROM sample WHERE series=? ORDER BY at DESC,rowid DESC LIMIT 1", [.text(x.series)]).first?["value"]?.double == nil { continue }
                    try d.record(x.series, x.value, at: x.at, src: x.src)
                }
                for x in b.limits { try LimitLog.note(x.account, x.windows, at: x.at, plan: x.plan, d) }; for x in b.specs { try LimitLog.note(x.spec, at: x.at, d) }; for g in b.gaps { try GapLog.add(g, d) }
                if let s = b.seen { try d.set("readings.seen", String(s.timeIntervalSince1970)) }
            }
        } catch { trouble = .of(error); if trouble != before { FileHandle.standardError.write(Data("Could not save samples (\(trouble!.rawValue)): \(error)\n".utf8)) } }
        recorder.ended(trouble, now: clocks().all); saveTurn = nil; return trouble == nil
    }
    /// Before an answer that is looked up in the database. When it cannot be written now, the answer has what was written before.
    func saveForReading() async { if !recorder.waiting.isEmpty || recorder.saving != nil, recorder.mayTry(clocks().all) { await save() } }
    /// Before a sleep and on a clean stop. It is tried however the last save went, and given `seconds` at most, because macOS and the owner wait for it.
    func settle(within seconds: Double = 8) async { recorder.settle(); _ = try? await within(seconds) { await self.save(); await self.saveDrives(true); await self.saveDrives(false) } }
    /// One series from the database and what is still in memory.
    func points(_ name: String, from: Date, to: Date) async throws -> [SeriesPoint] {
        let tail = recorder.tail(name, from: from, to: to); return Recorder.joined(try await ctx.db.points(name, from: from, to: to), tail)
    }
    func gaps(from: Date, to: Date) async throws -> [ReadingGap] {
        let new = recorder.gaps.filter { $0.to >= from && $0.from <= to }, old = try await ctx.db.reading { try GapLog.all(from: from, to: to, $0) }; return old + new.filter { !old.contains($0) }
    }

    // MARK: How often to look
    /// Nobody works, waits or looks here, so once a minute is enough. Anything that is not known is not rest.
    func isResting() -> Bool {
        let t = clocks().all
        guard agents.fresh(75), agents.value?.contains(where: \.needsTheMac) == false, host.fresh(75), host.value?.busyWord == "quiet" else { return false }
        if let w = workEnded, (0..<120).contains(Date().timeIntervalSince(w)) { return false }      // its chats still go out
        return movable.isEmpty && progressNote.isEmpty && awake.value?.holds.isEmpty == true && (askedAt.map { t - $0 >= 120 } ?? true)
    }
    func onWake(_ f: @escaping @Sendable () -> Void) { wake = f }
    /// Told when this Mac wakes or joins another network, before anything else is done about it.
    func onBack(_ f: @escaping @Sendable (BackAgain) -> Void) { whenBack = f }
    /// Somebody asked something here, so for two minutes this Mac is looked at as when agents work. The app's own look once a minute, with nothing open, is not somebody.
    func asked(_ verb: String, byApp: Bool) {
        let t = clocks().all, was = isResting()
        if byApp, verb == "snapshot" { let before = appLook; appLook = t; if before.map({ t - $0 < 20 }) != true { return } } else if byApp, ["notices", "icon", "config", "setup-scan", "provider-status"].contains(verb) { return }
        askedAt = t; if was { wake?() }
    }
    /// What a graph gets from one reading. A limit it left out is a gap, never its older figure at the new time.
    static func points(_ a: AccountUsage) -> [(id: String, value: Double?)] { (a.limits.value ?? []).map { ($0.id, $0.readAt == nil ? $0.usedPercent : nil) } }
    /// Everything for 14 days, then the last reading of each hour, and where a gap began and ended. A gap is never filled in.
    func thin() async throws {
        await saveForReading()
        let old = Date().addingTimeInterval(-14 * 86400).timeIntervalSince1970
        try await ctx.db.transaction { try Self.thinSamples(before: old, $0) }
        try await requests.prune(); try await blockedStore.prune(); try await reviewStore.prune(); try await links.prune()
        await backUp()
    }
    /// The same as going through every reading older than `old` each time, but only from where the last pass ended: from the hour of its mark in
    /// `kv.samples.thinned`, or from the hour of the oldest reading added since, if that is earlier (one that was put back, or one another Mac read).
    /// So the work grows with what came in since, not with all that was ever kept.
    ///
    /// Why that is the same: a reading is taken away only when it says what the one before it said (a gap or not) and is not the last of its hour,
    /// so what is left keeps every change and the last of each hour, and a second pass over it takes nothing more. Before the window nothing
    /// changed, so nothing there would go. In it, the last reading before it says what the first one in it follows; it is in an earlier hour and is never taken.
    /// The mark keeps the newest row too. If that row is not there as it was (the file was put back, or rows were numbered again), every
    /// reading is gone through once more. The only other writer that takes readings away, `tokens/…` from history, keeps one row an hour, which is never taken.
    static func thinSamples(before old: Double, _ d: isolated Database) throws {
        let key = "samples.thinned"
        var from: Double?
        if let m = try d.get(key)?.split(separator: ";", maxSplits: 4, omittingEmptySubsequences: false), m.count == 5, let to = Double(m[0]), let id = Int64(m[1]), let at = Double(m[2]),
           let top = try d.run("SELECT at, series, value IS NULL gap FROM sample WHERE rowid=?", [.int(id)]).first,
           top["at"]?.double == at, top["series"]?.string == String(m[4]), top["gap"]?.int.map(String.init) == String(m[3]) {
            let added = try d.run("SELECT min(at) at FROM sample WHERE rowid>?", [.int(id)]).first?["at"]?.double
            from = (min(to, added ?? to) / 3600).rounded(.down) * 3600
        }
        let thinned = "SELECT id FROM (SELECT id, at, value IS NULL AS gap, lag(value IS NULL) OVER (PARTITION BY series ORDER BY at,id) AS before, row_number() OVER (PARTITION BY series, CAST(at/3600 AS INTEGER) ORDER BY at DESC,id DESC) AS n FROM w) WHERE gap=before AND n>1"
        if let from {
            // Each series from the index, its readings in the window, and the one just before it.
            try d.run("""
                WITH RECURSIVE s(x) AS (SELECT min(series) FROM sample UNION ALL SELECT (SELECT min(series) FROM sample WHERE series>s.x) FROM s WHERE s.x IS NOT NULL),
                w(id, series, at, value) AS (SELECT rowid, series, at, value FROM sample WHERE series IN (SELECT x FROM s) AND at>=?1 AND at<?2
                  UNION ALL SELECT p.rowid, p.series, p.at, p.value FROM s CROSS JOIN sample p WHERE p.rowid=(SELECT rowid FROM sample WHERE series=s.x AND at<?1 ORDER BY at DESC,rowid DESC LIMIT 1))
                DELETE FROM sample WHERE rowid IN (\(thinned) AND at>=?1)
                """, [.real(from), .real(old)])
        } else {
            try d.run("WITH w(id, series, at, value) AS (SELECT rowid, series, at, value FROM sample WHERE at<?) DELETE FROM sample WHERE rowid IN (\(thinned))", [.real(old)])
        }
        if let top = try d.run("SELECT rowid id, at, series, value IS NULL gap FROM sample ORDER BY rowid DESC LIMIT 1").first, let id = top["id"]?.int, let at = top["at"]?.double, let series = top["series"]?.string {
            try d.set(key, "\(old);\(id);\(at);\(top["gap"]?.int ?? 0);\(series)")
        } else { try d.run("DELETE FROM kv WHERE k=?", [.text(key)]) }
    }
    /// A small checked copy a day of what no chat file can give back, beside the database. Read over a connection of its own, so nobody waits for it.
    func backUp() async {
        guard let path = try? await ctx.db.run("PRAGMA database_list").first(where: { $0["name"]?.string == "main" })?["file"]?.string, !path.isEmpty else { return }
        let file = URL(fileURLWithPath: path), settings = file.deletingLastPathComponent().appending(path: Paths.config.lastPathComponent)
        do { try await Task.detached(priority: .background) { _ = try DatabaseCare.backUp(file, settings: FileManager.default.fileExists(atPath: settings.path) ? settings : nil) }.value }
        catch is DatabaseCare.Damaged { ctx.db.damage.found(11) }        // the daily look at every page also finds what nobody has read yet. 11: damaged
        catch { FileHandle.standardError.write(Data("\(Date().ISO8601Format()) no backup of the database: \(error)\n".utf8)) }
    }
}
