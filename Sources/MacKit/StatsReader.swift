import Darwin
import Foundation
import HelperCore

/// Reads the sensors when somebody asks, and does nothing at all in between. Each part has the pace at which it changes, and is not read when nobody sees it:
/// the list of programs is most of the cost of a look. The way to the sensors is opened by the first question and closed by the next ordinary look after the last one.
actor StatsReader: LiveStatsReading {
    /// Counters at one moment. A rate needs two of them. The programs have their own two, further apart, and the cores with them.
    struct Counters: Sendable {
        var sinceStart = 0.0, awake = 0.0, cores: [[UInt32]]?, disks: Disks?, programs: [ProcKey: Use]?
        typealias Disks = [UInt64: DiskPair]
        /// Seconds on a core since it began, its own name, and the program it belongs to.
        struct Use: Sendable, Equatable { var cpu: Double, name: String, family: String, head: Int32 }
    }
    /// More than this between two looks and a rate would tell of the past.
    static let longest = 12.0, longestPrograms = 20.0, moment = Duration.milliseconds(300), rest = 30.0
    private let open: @Sendable () -> PrivateSensors, count: @Sendable () -> Counters, countPrograms: @Sendable () -> Counters, clock: @Sendable () -> Double
    private var sensors: PrivateSensors?, last: Counters?, lastPrograms: Counters?, looking: Task<LiveStats, Never>?
    /// All that is known, each part with its moment, and when it was read by the clock that nobody sets.
    private var kept: LiveStats?, sensorsRead: Double?, programsRead: Double?, usedAt = -Double.infinity
    private(set) var looks = 0, sensorLooks = 0, programLooks = 0
    init(open: @escaping @Sendable () -> PrivateSensors = { PrivateSensors() }, count: @escaping @Sendable () -> Counters = { StatsReader.counters() }, programs: @escaping @Sendable () -> Counters = { StatsReader.programCounters() }, clock: @escaping @Sendable () -> Double = { Sensors.sinceStart() }) {
        self.open = open; self.count = count; countPrograms = programs; self.clock = clock
    }
    var isOpen: Bool { sensors != nil }

    /// Two who ask at the same moment share one look.
    func liveStats(_ look: LiveLook, every: Int, at: Double) async -> LiveStats {
        if let looking { return await looking.value }
        let t = Task { await self.read(look, every: Double(every), at: at) }; looking = t
        let v = await t.value; looking = nil; return v
    }
    /// A look can come a little early, and must not wait a whole turn for that.
    private static func isDue(_ read: Double?, _ now: Double, _ every: Double, _ looks: Int) -> Bool { read.map { now - $0 >= every * Double(looks) - 0.5 || now < $0 } ?? true }
    private func read(_ look: LiveLook, every: Double, at: Double) async -> LiveStats {
        let time = clock(), wantsPrograms = look.contains(.programs) && (kept?.programsAt == nil || Self.isDue(programsRead, time, every, LiveStats.programLooks))
        var now = count(), all = wantsPrograms ? countPrograms() : nil
        // With nothing recent to compare with, a moment is measured, so that the first answer is whole.
        let isFirst = !Self.follows(now, last), isFirstPrograms = all.map { !Self.follows($0, lastPrograms, within: Self.longestPrograms) } ?? false
        if isFirst || isFirstPrograms {
            if isFirst { last = now }; if isFirstPrograms { lastPrograms = all }
            try? await Task.sleep(for: Self.moment); now = count(); if wantsPrograms { all = countPrograms() }
        }
        looks += 1; usedAt = time
        var s = Self.quick(now, after: last, at: at); last = now
        Self.facts(&s, at: at, before: kept)
        if kept?.sensorsAt == nil || Self.isDue(sensorsRead, time, every, LiveStats.sensorLooks) {
            let eye = sensors ?? open(); sensors = eye; sensorLooks += 1; sensorsRead = time
            Self.sensors(&s, eye.look(), at: at)
        }
        if let all { Self.busiest(&s, all, after: lastPrograms, at: at, name: ProcInfo.name); lastPrograms = all; programsRead = time; programLooks += 1 }
        if kept == nil { kept = s } else { kept?.take(s) }
        if !look.contains(.programs) { kept?.drop(.programs) }          // the next who sees them gets new ones
        return kept ?? s
    }

    /// For the ordinary look of every beat: the temperature somebody who watches has just read, or with `always` one question of its own. It also closes what nobody uses any more.
    func temperature(always: Bool) -> Double? {
        let now = clock()
        if let at = sensorsRead, now >= at, now - at < Self.longest, let k = kept, k.sensorsAt != nil { return k.celsius(.cpu)?.rounded() }
        if now - usedAt > Self.rest || now < usedAt { last = nil; lastPrograms = nil; kept = nil; sensorsRead = nil; programsRead = nil; if !always { sensors = nil } }
        guard always else { return nil }
        let eye = sensors ?? open(); sensors = eye; return eye.processor()?.rounded()
    }

    // MARK: Sums
    static func follows(_ now: Counters, _ old: Counters?, within: Double = longest) -> Bool {
        guard let old else { return false }
        let up = now.awake - old.awake; return up > 0.2 && up < within && now.sinceStart - old.sinceStart - up < 1
    }
    private static func note(_ s: inout LiveStats, _ all: [(LiveStats.Reading, Bool)]) { s.unread += all.filter(\.1).map(\.0.rawValue) }

    /// What changes with every reading: the cores, the memory in use and the drives.
    static func quick(_ now: Counters, after old: Counters?, at: Double, kinds: [Bool]? = Sensors.clusters, memory: Sensors.Memory? = Sensors.memory()) -> LiveStats {
        var s = LiveStats(at: Date(timeIntervalSince1970: at)); s.at = at
        if let m = memory { s.memoryBytes = Int64(m.usedPercent / 100 * Double(ProcessInfo.processInfo.physicalMemory)); s.compressedBytes = m.compressed }
        if let old, follows(now, old) {
            let over = now.awake - old.awake
            if let a = old.cores, let b = now.cores, a.count == b.count {
                let each = zip(a, b).map { HostReader.percent(from: [$0], to: [$1]) }
                if each.allSatisfy({ $0 != nil }) { s.cores = each.map { Int($0!.rounded()) } }
                if let kinds, kinds.count == b.count {
                    func of(_ k: Bool) -> Int? { let i = kinds.indices.filter { kinds[$0] == k }; return HostReader.percent(from: i.map { a[$0] }, to: i.map { b[$0] }).map { Int($0.rounded()) } }
                    s.performance = of(true); s.efficiency = of(false)
                }
            }
            if let a = old.disks, let b = now.disks, let rates = diskRates(from: a, to: b, over: over) {
                s.diskRead = rates.read; s.diskWrite = rates.written
            }
        }
        note(&s, [(.cores, s.cores == nil), (.memory, s.memoryBytes == nil), (.drives, s.diskRead == nil || s.diskWrite == nil)]); return s
    }
    /// A drive joining or leaving starts a new baseline. Only a complete interval describes the whole Mac.
    private static func diskRates(from a: Counters.Disks, to b: Counters.Disks, over: Double) -> (read: Int, written: Int)? {
        guard !a.isEmpty, a.count == b.count else { return nil }
        var read = 0.0, written = 0.0
        for (id, now) in b {
            guard let old = a[id], let delta = now.change(from: old) else { return nil }
            read += Double(delta.read); written += Double(delta.written)
        }
        guard let r = Int(exactly: (read / over).rounded()), let w = Int(exactly: (written / over).rounded()) else { return nil }
        return (r, w)
    }
    /// What seldom changes. It costs nothing to read, and is only said again when it is another.
    static func facts(_ s: inout LiveStats, at: Double, before: LiveStats?, kinds: [Bool]? = Sensors.clusters) {
        var f = LiveStats(at: Date()); f.factsAt = at; f.performanceCores = kinds
        f.heat = Sensors.heatWord(ProcessInfo.processInfo.thermalState)
        let p = HostReader.pressure(); f.pressure = p == "unknown" ? nil : p
        f.memoryTotal = Int64(clamping: ProcessInfo.processInfo.physicalMemory)
        var swap = xsw_usage(), n = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &n, nil, 0) == 0 { f.swapBytes = Int64(clamping: swap.xsu_used) }
        if let b = before, b.factsAt != nil, b.performanceCores == f.performanceCores, b.heat == f.heat, b.pressure == f.pressure, b.memoryTotal == f.memoryTotal, b.swapBytes == f.swapBytes { return }
        s.factsAt = at; s.performanceCores = f.performanceCores; s.heat = f.heat; s.pressure = f.pressure; s.memoryTotal = f.memoryTotal; s.swapBytes = f.swapBytes
        note(&s, [(.pressure, s.pressure == nil), (.swap, s.swapBytes == nil), (.heat, s.heat == nil)])
    }
    /// One that has no battery lacks nothing.
    static func sensors(_ s: inout LiveStats, _ eye: PrivateSensors.Look, at: Double, hasBattery: @autoclosure () -> Bool? = HostReader.battery().map { $0.percent != nil }) {
        s.sensorsAt = at
        s.temperatures = [(LiveStats.Temperature.Part.cpu, eye.cpu), (.gpu, eye.gpu), (.ssd, eye.ssd), (.battery, eye.battery)].compactMap { p, c in c.map { .init(p, $0) } }
        if s.temperatures?.isEmpty == true { s.temperatures = nil }
        s.fans = eye.fans; s.watts = eye.watts
        note(&s, [(.cpu, eye.cpu == nil), (.gpu, eye.gpu == nil), (.ssd, eye.ssd == nil), (.battery, eye.battery == nil && hasBattery() != false), (.fans, s.fans == nil), (.watts, s.watts == nil)])
    }
    static func busiest(_ s: inout LiveStats, _ now: Counters, after old: Counters?, at: Double, name: (Int32) -> String? = { _ in nil }) {
        s.programsAt = at
        if let old, follows(now, old, within: longestPrograms), let a = old.programs, let b = now.programs {
            let (top, sum) = programs(a, b, over: now.awake - old.awake, name: name); s.programs = top
            // The cores count all of it. What is left belongs to macOS and to other users.
            if let c = old.cores, let d = now.cores, c.count == d.count {
                let busy = zip(c, d).map { HostReader.percent(from: [$0], to: [$1]) }
                if busy.allSatisfy({ $0 != nil }) { s.others = max(0, Int((busy.reduce(0) { $0 + $1! } - sum).rounded())) }
            }
        }
        note(&s, [(.programs, s.programs == nil)])
    }
    /// The largest families of programs, and what all the programs that can be measured use together. `name` finds the whole name, only for the few that are shown.
    static func programs(_ a: [ProcKey: Counters.Use], _ b: [ProcKey: Counters.Use], over: Double, name: (Int32) -> String?) -> (top: [LiveStats.Program], sum: Double) {
        struct Part {
            var cpu = 0.0, best = 0.0, pid: Int32 = 0
            mutating func add(_ share: Double, from process: Int32) {
                cpu += share
                if share > best { best = share; pid = process }
            }
        }
        struct Family {
            var name: String, head: Int32, cpu = 0.0, parts: [String: Part] = [:]
            mutating func add(_ share: Double, to part: String, from pid: Int32) {
                cpu += share
                parts[part, default: Part()].add(share, from: pid)
            }
        }
        var all: [String: Family] = [:], sum = 0.0
        for (k, v) in b {
            // One that began since then started from nothing. One that is new here and older has no past to compare with.
            guard let was = a[k]?.cpu ?? (Date().timeIntervalSince(k.started) <= over + 1 ? 0 : nil), v.cpu > was else { continue }
            let share = (v.cpu - was) / over * 100; sum += share
            // Mutate in place. Copying a family out first copies its whole parts table on each update.
            all[v.family, default: Family(name: v.family, head: v.head)].add(share, to: v.name, from: k.pid)
        }
        let top = all.values.filter { $0.cpu >= 1 }.sorted { ($0.cpu, $1.name) > ($1.cpu, $0.name) }.prefix(LiveStats.mostPrograms)
        return (top.map { f in
            let most = f.parts.max { ($0.value.cpu, $1.key) < ($1.value.cpu, $0.key) }, whole = f.head > 0 ? name(f.head) ?? f.name : f.name
            let part = most.map { m in m.value.pid == f.head ? whole : name(m.value.pid) ?? m.key } ?? ""
            return .init(name: whole, mostly: part.isEmpty || part.hasPrefix(whole) || whole.hasPrefix(part) ? nil : part, cpu: Int(f.cpu.rounded()))
        }, sum)
    }

    // MARK: Counters
    static func counters() -> Counters {
        var c = Counters(); (c.sinceStart, c.awake) = Sensors.clocks(); c.cores = Sensors.cores(); c.disks = Sensors.disks(by: { $0 }, reading: DiskPair.bytes); return c
    }
    static func programCounters() -> Counters {
        var c = Counters(); (c.sinceStart, c.awake) = Sensors.clocks(); c.cores = Sensors.cores()
        if let list = ProcessTable.list() { c.programs = programUses(list, user: getuid(), read: ProcInfo.use) }
        return c
    }

    /// Only parents are needed here. Use one PID index and find the family only for a measured process.
    static func programUses(_ list: [Proc], user: UInt32, read: (Int32) -> ProcUse?) -> [ProcKey: Counters.Use] {
        let byPID = Dictionary(list.lazy.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        func member(_ p: Proc) -> Crowd.Member { .init(pid: p.pid, parent: p.parent, name: p.name) }
        var heads = Crowd.Heads(), use: [ProcKey: Counters.Use] = [:]
        for p in byPID.values where p.uid == user {
            guard let u = read(p.pid) else { continue }
            let f = heads.top(member(p)) { byPID[$0].map(member) }
            use[p.key] = .init(cpu: u.cpu, name: Text.safe(p.name, max: 32), family: f.name, head: f.head)
        }
        return use
    }
}

extension MacEngine: LiveStatsReading {
    public func liveStats(_ look: LiveLook, every: Int, at: Double) async -> LiveStats { await stats.liveStats(look, every: every, at: at) }
}
