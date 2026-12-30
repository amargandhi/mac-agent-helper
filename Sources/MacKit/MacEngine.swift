import Foundation
import HelperCore
import Network

/// Everything Mac Agent Helper knows about the Mac it runs on.
public actor MacEngine: MacService, RateMeasuring, LifeWatching, OpenChats {
    private let sleepWatch = SleepWatch(capabilities: { SleepWatch.capabilities() }, lidClosed: { SleepWatch.lidClosed() }, place: { SleepWatch.place() })
    public func askBeforeSleep(_ keep: @escaping @Sendable () async -> Bool) async { sleepWatch.askBeforeSleep(keep) }
    public func followLife(leaving: @escaping @Sendable (MacLife) async -> Void, back: @escaping @Sendable (BackAgain) async -> Void) async { sleepWatch.follow(leaving: leaving, back: back); sleepWatch.start() }
    public func ending() async -> MacLife? { sleepWatch.ending() }
    public func lookAwake() async { sleepWatch.lookNow() }
    private let context: HelperContext
    private var scanner = AgentScanner()
    private var scanning: Task<AgentScan?, Never>?, looking: Task<HostStats, Never>?
    let link: LinkWatcher; private let watcher: PathWatcher, space = SpaceProbe()
    private var volumes = VolumeBook()
    private let crowd = FileGate(), closer = FileGate()

    public init(_ context: HelperContext) {
        self.context = context; let l = LinkWatcher(), sleep = sleepWatch; link = l
        watcher = PathWatcher { p in l.path(p); sleep.path(online: p.status == .satisfied) }
    }

    private var quick: RawLook?, traffic: (port: String, down: UInt64, up: UInt64)?
    private var active = LiveProcesses()
    let stats = StatsReader()
    private var maker = ReadingsMaker(), judge = RoomJudge(), trend = DiskTrend(), last: RawLook?, latest: HostStats?

    /// Two askers close together get the same answer, and no counter is read for the second. A rate over a moment says nothing anyway.
    /// The clock used here goes on during sleep, so an answer from before a sleep is never given after it.
    public func host() async -> HostStats {
        if let looking { return await looking.value }
        if let latest, let last, Sensors.sinceStart() - last.sinceStart < 3 { return latest }
        let t = Task { await self.look() }; looking = t
        let v = await t.value; looking = nil; return v
    }
    private var measuring: (at: Date, over: TimeInterval)?
    public func measured() async -> (at: Date, over: TimeInterval)? { measuring }
    private func look() async -> HostStats {
        // The first look, or the first after a sleep or a long gap, has nothing recent to compare the processor with, so a moment is measured.
        var from = Sensors.clocks(), before = last?.cores, probe = RawLook(); (probe.sinceStart, probe.awake) = from
        if let last, probe.follows(sinceStart: last.sinceStart, awake: last.awake) { from = (last.sinceStart, last.awake) }
        else { before = Sensors.cores(); try? await Task.sleep(for: .milliseconds(250)) }
        let raw = Sensors.look()
        let isOne = before != nil && raw.follows(sinceStart: from.sinceStart, awake: from.awake); measuring = isOne ? (raw.at, raw.awake - from.awake) : nil
        var s = take(raw, before: isOne ? before : nil, idle: HostReader.idle())
        // Only while somebody watches the sensors, or when the menu bar shows it.
        // The row in the menu bar is the same on every Mac, so its own choice says whether each one reads it: no setting to keep in step.
        let isShown = await context.catalogue.value.panel.menuStrip.items.contains { $0.kind == .temperature }, always = await context.config.value.readsTemperature == true || isShown
        if let c = await stats.temperature(always: always) { s.readings?.temperatureC = c; latest = s }
        // So busy that the look at the programs does not come back: name what is busy anyway, from the few calls that still answer.
        if s.isOverloaded || s.loadIsHeavy, scanner.extra.map({ Date().timeIntervalSince($0.at) > 60 }) ?? true, let found = await busiest() {
            s.readings?.others = found; s.readings?.leftBehind = nil; if s.readings?.unread.contains("programs") == false { s.readings?.unread.append("programs") }; latest = s
        }
        return s
    }
    private func busiest() async -> [ProgramUse]? {
        guard let (all, started) = await crowd.run(1, { Crowd.look() }) ?? nil else { return nil }
        let m = await closer.run(2) { Crowd.measure(all) }
        return Crowd.families(all, cpu: m.flatMap { $0.cpu.isEmpty ? nil : $0.cpu }, platform: m?.platform, simulatorStarted: started)
    }
    func take(_ raw: RawLook, before: [[UInt32]]?, idle: Double?) -> HostStats {
        var s = HostReader.stats(raw, before: before, idle: idle)
        s.readings = readings(raw, cores: s.cores, whole: s.knownCPU); last = raw; latest = s; return s
    }
    private func readings(_ raw: RawLook, cores: Int, whole: Double?) -> MacReadings {
        var (r, slept) = maker.make(raw)
        if slept { judge.forget() }
        r.diskFullAt = trend.fullAt(now: raw.at); r.diskWatched = trend.isKnown(now: raw.at)
        let extra = scanner.extra.flatMap { raw.at.timeIntervalSince($0.at) < 120 ? $0 : nil }; r.simulatorStartedAt = extra?.simulatorStartedAt
        r.room = judge.judge(r, raw, cores: cores, whole: whole, every: last.map { raw.at.timeIntervalSince($0.at) } ?? 15)
        // From the last look at the programs, if there was one lately.
        if let x = extra { r.simulators = x.simulators; r.leftBehind = x.leftBehind; r.others = x.others } else { r.unread.append("programs") }
        return r
    }
    public func agents() async -> AgentScan? {
        if let scanning { return await scanning.value }   // two askers at once share one look
        let t = Task { await self.scan() }; scanning = t
        let v = await t.value; scanning = nil; return v
    }
    private func scan() async -> AgentScan? {
        let extra = await context.config.value.extraClaudeConfigDirs
        let homes = ([NSHomeDirectory() + "/.claude"] + extra.map { ($0 as NSString).expandingTildeInPath }).map { URL(filePath: $0, directoryHint: .isDirectory) }     // said to be folders, so nobody has to look: one can be on a drive that hangs
        var s = scanner; guard let found = await s.scan(claudeHomes: homes) else { return nil }
        scanner = s; return found
    }
    /// From the last look at the agents. Nothing is read for it.
    public func openChats() async -> [String: String] { scanner.chats }
    /// nil when macOS did not give the list of drives.
    public func drives() async -> [DriveInfo]? {
        let c = await context.config.value
        guard var all = DriveReader.mounts() else { return nil }
        // Those on a network apart, so a server that hangs does not take the local ones with it.
        // One that nobody watches is not touched: it keeps its place in the list, with how full it is not known.
        volumes.note(all, now: Date()); let watch = await self.watch(c)
        let shown = all.indices.filter { DriveReader.isShown(all[$0]) }.filter { i in
            let m = all[i]; if DriveReader.mayAsk(m, watch, { volumes.of($0) }) { return true }; all[i].known = false; return false
        }, far = shown.filter { DriveReader.networkTypes.contains(all[$0].type) }, near = shown.filter { !DriveReader.networkTypes.contains(all[$0].type) }
        let probe = space, nearby = near.map { all[$0] }, shares = far.map { all[$0] }
        async let a = probe.refresh(nearby, timeout: 2); async let b = Self.refresh(shares, probe)
        for (i, m) in zip(near, await a) { all[i] = m }; for (i, m) in zip(far, await b) { all[i] = m }
        let list = DriveReader.drives(all, labels: c.driveLabels, defaultFloorGB: c.defaultKeepFreeGB) { volumes.of($0) }
        // A new minimum moves the free space above it without anything being written, so that starts afresh too.
        if let d = list.startupDisk, d.spaceKnown != false { trend.add(d.spareBytes, disk: "\(d.id) \(d.keepFreeBytes)") }
        return list
    }
    /// A choice that cannot be read asks nobody but the drives in use.
    private func watch(_ c: Config) async -> DriveWatch { do { return DriveWatch(try await SetupChoices(context.db).value("drives.watch"), roots: c.roots) } catch { return DriveWatch("none", roots: c.roots) } }
    /// Each share on its own thread: one that hangs must not hide the next.
    private static func refresh(_ far: [Mount], _ probe: SpaceProbe) async -> [Mount] {
        guard !far.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, Mount).self) { g in
            for (i, m) in far.enumerated() { g.addTask { (i, await probe.refresh([m], timeout: 2)[0]) } }
            var out = far; for await (i, m) in g { out[i] = m }; return out
        }
    }
    public func network() async -> NetworkInfo {
        let path = await watcher.current()
        var n = NetworkInfo(online: path.status == .satisfied, interface: NetworkReader.interfaceName(path), vpnActive: NetworkReader.vpnInterface() != nil, unasReachable: await storageAnswers())
        n.connection = link.current; return n
    }
    /// nil when no network drive is mounted or set up here, or when nobody can say.
    private func storageAnswers() async -> Bool? {
        guard let mounts = DriveReader.mounts() else { return nil }
        // An open port is not a working share: the server can answer while the mount is stuck. macOS can also refuse this
        // helper the local network while the share works. So a mounted share decides, and the port is only asked when none is.
        let c = await context.config.value, watch = await self.watch(c)
        let folders = mounts.filter { $0.type == "smbfs" && !$0.hidden && watch.has(DriveReader.networkID($0), at: $0.path) }.map(\.path)
        if !folders.isEmpty { return await Self.opens(folders) }
        var servers = Set<String>()
        for r in c.roots where r.kind == .network {
            if let id = r.driveID, id.hasPrefix("net:"), let s = id.dropFirst(4).split(separator: "/").first { servers.insert(s.lowercased()) }
        }
        guard !servers.isEmpty else { return nil }
        return await Self.anyAnswers(servers) { NetworkReader.answers($0, timeout: 1.8) }
    }
    /// Looking up a name can hang for longer than any deadline. While one does, that server is not asked again, and nobody claims it is away.
    static func anyAnswers(_ servers: Set<String>, _ ask: @escaping @Sendable (String) -> Bool) async -> Bool? {
        await withTaskGroup(of: Bool?.self) { g -> Bool? in
            for s in servers {
                g.addTask { let k = "port 445 " + s; guard ShareProbe.begin(k) else { return nil }; return await withDeadline(2) { defer { ShareProbe.end(k) }; return ask(s) } }
            }
            var unknown = false
            for await a in g { if a == true { g.cancelAll(); return true }; if a == nil { unknown = true } }
            return unknown ? nil : false
        }
    }
    private static func opens(_ folders: [String]) async -> Bool? {
        var refused = false
        for f in folders {
            // An open can wait for ever on a macOS question or a dead share. Never have more than one waiting per folder.
            // One that macOS refused is left alone for a while. Asking every half minute changes nothing.
            guard !ShareProbe.wasRefused(f), ShareProbe.begin(f) else { refused = true; continue }
            let code: Int32? = await withDeadline(2) { defer { ShareProbe.end(f) }; guard let d = opendir(f) else { return errno }; defer { closedir(d) }; errno = 0; return readdir(d) == nil ? errno : 0 }
            if code == 0 { return true }
            if code == EPERM || code == EACCES { ShareProbe.refuse(f) }; if code == nil || code == EPERM || code == EACCES { refused = true }
        }
        return refused ? nil : false
    }
    public func identity() async -> (model: String, os: String) { HostReader.identity() }
    public func modelCode() async -> String? { HostReader.modelCode() }
    private let toolBook = ToolBook()
    public func tools() async -> [ToolVersion]? { await toolBook.tools() }
    public func hardware() async -> (chip: String?, cores: Int?, memoryBytes: Int64?, os: String?)? { HostReader.hardware() }
    public func recentRefusals(minutes: Int) async -> [EventItem] { await Refusals.read(minutes: minutes, mac: context.config.value.macID) }
}

/// Which shares have an open still waiting.
enum ShareProbe {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var waiting: Set<String> = [], refused: [String: Date] = [:]
    static let rest: TimeInterval = 600
    static func refuse(_ path: String, at: Date = Date()) { lock.withLock { refused[path] = at } }
    static func wasRefused(_ path: String, now: Date = Date()) -> Bool { lock.withLock { refused[path].map { (0..<rest).contains(now.timeIntervalSince($0)) } ?? false } }
    static func begin(_ path: String) -> Bool { lock.withLock { waiting.insert(path).inserted } }
    static func end(_ path: String) { _ = lock.withLock { waiting.remove(path) } }
}

extension MacEngine: LiveReading {
    /// Separate baselines: a two-second look must never change the usual room or swap measurements.
    public func live(known: [AgentRun]?, drives: [DriveInfo]?) async -> (LivePoint, LiveDetail) {
        let path = await watcher.current()
        var raw = RawLook()
        (raw.sinceStart, raw.awake) = Sensors.clocks()
        raw.cores = Sensors.cores()
        let before = (quick?.sinceStart ?? -1) > (last?.sinceStart ?? -1) ? quick : last
        let measured = before.flatMap { old -> Double? in
            guard raw.follows(sinceStart: old.sinceStart, awake: old.awake), let a = old.cores, let b = raw.cores else { return nil }
            return HostReader.percent(from: a, to: b)
        }
        let cpu: Double? = measured ?? latest.flatMap { s in
            guard let at = s.readings?.at, (0...2).contains(raw.at.timeIntervalSince(at)) else { return nil }
            return s.knownCPU
        }
        let over = raw.sinceStart - (quick?.sinceStart ?? -100)
        let runs: [AgentRun]?
        if let known, let table = ProcessTable.read() {
            var finder = scanner
            let before = scanner.extra?.at
            let candidates = await finder.liveRuns(known, table)
            if scanning == nil, scanner.extra?.at == before { scanner.reusePrograms(finder) }
            runs = active.read(candidates, table, over: over)
        } else { runs = nil }
        var p = LivePoint(at: raw.at, cpu: cpu, memory: Sensors.memory()?.usedPercent, gpu: PrivateGPU.whole()?.percent, working: runs?.count(where: \.isWorking))
        if path.status == .satisfied, let port = path.availableInterfaces.first(where: { [.wiredEthernet, .wifi, .cellular].contains($0.type) })?.name,
           let count = LinkLook.counters(port) {
            if let old = traffic, old.port == port, (1...12).contains(over), count.down >= old.down, count.up >= old.up {
                func rate(_ n: UInt64) -> Int? { Int(exactly: (Double(n) / over).rounded()) }
                p.down = rate(count.down - old.down); p.up = rate(count.up - old.up)
            }
            traffic = (port, count.down, count.up)
        } else { traffic = nil }
        quick = raw
        return (p, LiveDetail(runs, connection: link.current, drives: drives.flatMap(Self.free)))
    }
    /// What macOS has in memory about the drives that said how full they are. None is woken, and one on the network is left to the ordinary look.
    static func free(_ drives: [DriveInfo]) -> [LiveDetail.Drive]? {
        guard let mounts = DriveReader.mounts() else { return nil }
        let now = Dictionary(mounts.map { ($0.path, $0.free) }) { a, _ in a }
        return drives.lazy.filter { $0.kind != .network && $0.knownFree != nil }.prefix(8).compactMap { d in
            // The startup disk is shown as one, and its files are on this volume.
            d.mountPath.flatMap { now[$0 == "/" ? "/System/Volumes/Data" : $0] }.map { .init(id: d.id, free: $0) }
        }
    }
}

/// Follow just the agent trees between full scans. A silent CPU does not mean a chat has ended.
private struct LiveProcesses {
    var cpu: [ProcKey: Double] = [:]
    mutating func read(_ known: [AgentRun]?, _ table: ProcessTable, over: Double) -> [AgentRun]? {
        guard let known, !known.isEmpty else { cpu = [:]; return known }
        let groups = Dictionary(grouping: known, by: \.pid)
        var next: [ProcKey: Double] = [:], out: [AgentRun] = []
        for var a in known {
            guard let root = table.byPID[a.pid], root.started == a.startedAt else { continue }
            // Never attribute one shared process to several chats.
            if groups[a.pid]?.count == 1, next.count < 128 {
                var best = 0.0, total = 0.0, name: String?
                for pid in ([a.pid] + table.descendants(of: a.pid)).prefix(128 - next.count) {
                    guard let p = table.byPID[pid], p.uid == getuid(), let u = ProcInfo.use(pid) else { continue }
                    next[p.key] = u.cpu
                    guard let was = cpu[p.key], (1...12).contains(over), u.cpu >= was else { continue }
                    let share = (u.cpu - was) * 100 / over
                    total += share
                    if pid != a.pid, share > best { best = share; name = p.name }
                }
                if AgentRules.busy(lastWrite: nil, started: a.startedAt, treeCPU: total, now: Date()) { a.busy = true; a.load?.quietSeconds = nil }
                if (1...12).contains(over) { a.load?.mostly = name }
            }
            out.append(a)
        }
        cpu = next
        return out
    }
}
