import Foundation
import HelperCore

/// Adds up what each agent and everything it started is using, and remembers who started what,
/// so a program can still be traced after its agent has ended. Pure apart from its memory of earlier looks.
struct AgentMeter: Sendable {
    /// One agent's whole tree. Another agent inside it is counted on its own, so nothing is counted twice.
    struct Tree: Sendable, Equatable {
        var cpu = 0.0                    // percent of one core
        var started = 0.0                // the part used by what the agent started, not by the agent itself
        var memory: Int64?; var disk: Double?; var gpu: Double?
        var processes = 1; var mostly: String?
        var known = true                 // false: some CPU counters were unreadable, so a small figure says nothing
        var unread = 0                   // programs below the agent whose counters are closed to us, such as top or sudo: left out of the figures, and said so
    }
    struct Look: Sendable {
        var at: Date; var awake: TimeInterval; var table: ProcessTable; var use: [Int32: ProcUse]; var gpu: PrivateGPU.Times?
        var listed: Date?                // just before macOS was asked for the table. The counters can come a second or more later on a busy Mac
        var ended: Set<Int32> = []       // in the table, but gone and cleared away before their counters were read
        var unread: Set<Int32> = []      // still there, but macOS keeps their counters from us: another user's, or setuid like top and sudo
    }
    struct Result: Sendable { var trees: [Int32: Tree]; var leftBehind: [Orphan]; var others: [ProgramUse] }
    struct Orphan: Sendable { var proc: Proc; var tool: String; var project: String?; var ended: Date; var cpu: Double; var memory: Int64? }

    private struct Origin: Sendable { var root: ProcKey; var tool: String }
    private struct Sum { var cpu = 0.0, memory: Int64 = 0, count = 0; mutating func add(_ c: Double, _ m: Int64) { cpu += c; memory += m; count += 1 } }
    private var last: Look?, members: [ProcKey: Set<ProcKey>] = [:]
    private var origins: [ProcKey: Origin] = [:], ended: [ProcKey: Date] = [:], projects: [ProcKey: String] = [:], ambiguous: Set<ProcKey> = []

    /// The projects of every chat one agent process carries now. When they differ, or change later, nobody can say which chat started a program,
    /// so none is named.
    mutating func remember(projects names: [String?], of root: ProcKey) {
        let known = Set(names.compactMap { $0 }), old = projects[root]
        if names.count > 1 && (Set(names).count > 1 || known.isEmpty) || known.contains(where: { old != nil && old != $0 }) { ambiguous.insert(root) }
        projects[root] = ambiguous.contains(root) ? nil : known.first ?? old
    }

    /// Which processes belong to each agent: everything below it, plus what it started that has since moved away from it.
    private func membership(_ t: ProcessTable, _ roots: [ProcKey: String]) -> [ProcKey: Set<ProcKey>] {
        let rootIDs = Set(roots.keys.map(\.pid)); var out: [ProcKey: Set<ProcKey>] = [:]
        // Sorted by agent once, not gone through again for every one.
        var kept: [ProcKey: [Int32]] = [:]; for (k, o) in origins where t.byPID[k.pid]?.started == k.started && !rootIDs.contains(k.pid) { kept[o.root, default: []].append(k.pid) }
        for r in roots.keys {
            let mine = kept[r] ?? []; var seen = Set(mine), queue = mine + [r.pid]; seen.insert(r.pid)
            while let p = queue.popLast() { for c in t.children[p] ?? [] where !rootIDs.contains(c) && seen.insert(c).inserted { queue.append(c) } }
            out[r] = Set(seen.compactMap { t.byPID[$0]?.key })
        }
        return out
    }

    /// nil when there is nothing recent to compare with. `least` stops two looks close together from replacing a good reading.
    mutating func measure(_ now: Look, roots: [ProcKey: String], least: TimeInterval = 1, name: (Proc) -> String) -> Result? {
        func live(_ k: ProcKey) -> Bool { now.table.byPID[k.pid]?.started == k.started && !now.ended.contains(k.pid) }
        // One that has just ended still says whose its own children are. It does no work itself, so nothing is missing without it.
        var trees = membership(now.table, roots)
        for (r, m) in trees { for k in m where k != r { origins[k] = Origin(root: r, tool: roots[r] ?? "") } }
        origins = origins.filter { live($0.key) }
        if !now.ended.isEmpty { trees = trees.mapValues { $0.filter { !now.ended.contains($0.pid) } } }
        let wanted = Set(origins.values.map(\.root))
        ended = ended.filter { wanted.contains($0.key) }; projects = projects.filter { live($0.key) || wanted.contains($0.key) }; ambiguous = ambiguous.filter { live($0) || wanted.contains($0) }
        for r in wanted where !live(r) && ended[r] == nil { ended[r] = now.at }

        let gap = last.map { now.awake - $0.awake } ?? .infinity, slept = last.map { now.at.timeIntervalSince($0.at) - gap > 10 } ?? true
        let before = last, was = members, tooSoon = gap < least
        if !tooSoon { last = now; members = trees }
        guard let before, gap <= 120, gap >= 0, !slept else { last = now; members = trees; return nil }
        let t = max(gap, 0.05)

        /// Counters at the last look. A process newer than that look started from nothing; one that was simply not seen has no past to compare with.
        func past(_ k: ProcKey) -> ProcUse? {
            if before.table.byPID[k.pid]?.started == k.started { return before.use[k.pid] }
            return now.at.timeIntervalSince(k.started) <= t + 1 || before.listed.map({ k.started >= $0 }) == true ? ProcUse(cpu: 0, ended: 0, memory: 0, disk: 0) : nil
        }
        func own(_ k: ProcKey) -> Double { guard let n = now.use[k.pid], let p = past(k) else { return 0 }; return max(0, n.cpu - p.cpu) / t * 100 }
        func graphics(_ ks: Set<ProcKey>) -> Double? {
            guard let a = before.gpu, let b = now.gpu else { return nil }
            var sum = 0.0
            for k in ks {
                guard !b.unread.contains(k.pid) else { return nil }
                let same = before.table.byPID[k.pid]?.started == k.started, old = same ? a.used[k.pid] : nil
                guard let n = b.used[k.pid] else { if old != nil { return nil }; continue }       // it was measured before and now is not
                guard !(same && a.unread.contains(k.pid)), same || k.started >= before.at.addingTimeInterval(-1), n >= old ?? 0 else { return nil }
                sum += Double(n - (old ?? 0))
            }
            return min(100, sum / 1e9 / t * 100).rounded()
        }
        func memory(_ ks: some Collection<ProcKey>) -> Int64? { let v = ks.compactMap { now.use[$0.pid]?.memory }; return v.isEmpty ? nil : ReadingsMaker.coarse(v.reduce(0, +)) }

        // When a program ends, macOS adds everything it ever used to its parent. What had already been counted must not count again, so it is
        // taken off that parent: the nearest one above it that is still there.
        var prior: [ProcKey: Double] = [:], blind: Set<ProcKey> = []
        for k in Set(was.values.joined()) where !live(k) {
            guard let to = before.table.ancestors(of: k.pid).lazy.compactMap({ before.table.byPID[$0]?.key }).first(where: live) else { continue }
            // One we could never read leaves its whole time with its parent at once. That one look is not known; the looks before and after are.
            guard let p = before.use[k.pid] else { if before.unread.contains(k.pid) { blind.insert(to) }; continue }
            prior[to, default: 0] += p.cpu + p.ended
        }
        var out: [Int32: Tree] = [:]
        for (r, m) in trees {
            var x = Tree()
            // Short jobs such as compilers come and go between looks. When one ends, its time moves to its parent, so the sum still shows it.
            var sum = 0.0, bytes: Int64? = 0, disk: Double? = 0
            for k in m {
                if blind.contains(k) { x.known = false }
                // A closed program below the agent hides only its own part. The agent itself closed hides everything.
                guard let n = now.use[k.pid] else { if k != r && now.unread.contains(k.pid) { x.unread += 1 } else { x.known = false; bytes = nil; disk = nil }; continue }
                bytes = bytes.map { $0 + n.memory }
                guard let p = past(k) else { x.known = false; disk = nil; continue }
                if n.cpu < p.cpu || n.ended < p.ended { x.known = false }
                sum += max(0, n.cpu - p.cpu) + max(0, n.ended - p.ended - (prior[k] ?? 0))
                disk = n.disk >= p.disk ? disk.map { $0 + Double(n.disk - p.disk) } : nil
            }
            x.cpu = sum / t * 100; x.started = max(0, x.cpu - own(r))
            x.memory = bytes.map(ReadingsMaker.coarse); x.gpu = graphics(m); x.processes = m.count
            x.disk = disk.map { ($0 / t / 1e6).rounded() * 1e6 }
            var by: [String: (cpu: Double, mem: Int64)] = [:]
            for k in m where k != r { if let p = now.table.byPID[k.pid] { let n = name(p); by[n, default: (0, 0)].cpu += own(k); by[n]!.mem += now.use[k.pid]?.memory ?? 0 } }
            let top = by.keys.sorted().max { Self.weight(by[$0]!.cpu, by[$0]!.mem) < Self.weight(by[$1]!.cpu, by[$1]!.mem) }
            if let top, let v = by[top], v.cpu >= 10 || v.mem >= 500_000_000 { x.mostly = top }
            out[r.pid] = x
        }

        var orphans: [Orphan] = [], claimed = trees.values.reduce(into: Set<ProcKey>()) { $0.formUnion($1) }
        for (k, o) in origins where !claimed.contains(k) {
            guard let end = ended[o.root], let p = now.table.byPID[k.pid] else { continue }
            orphans.append(.init(proc: p, tool: o.tool, project: projects[o.root], ended: end, cpu: own(k).rounded(), memory: memory([k])))
        }
        claimed.formUnion(orphans.map(\.proc.key))
        // Added up by name. Only the few that are shown are then gone through one by one.
        var sums: [String: Sum] = [:], named: [(name: String, key: ProcKey)] = []; sums.reserveCapacity(256); named.reserveCapacity(now.use.count)
        for p in now.table.byPID.values { if let u = now.use[p.pid], !claimed.contains(p.key) { let n = name(p); named.append((n, p.key)); sums[n, default: Sum()].add(own(p.key), u.memory) } }
        var others: [ProgramUse] = []
        for (n, s) in sums {
            var u = ProgramUse(name: n, cpuPercent: s.cpu.rounded(), memoryBytes: ReadingsMaker.coarse(s.memory), gpuPercent: nil)
            u.processes = s.count
            if u.cpuPercent >= 20 || (u.memoryBytes ?? 0) >= 2_000_000_000 { others.append(u) }
        }
        others.sort { Self.weight($0.cpuPercent, $0.memoryBytes ?? 0) > Self.weight($1.cpuPercent, $1.memoryBytes ?? 0) }
        others = Array(others.prefix(3))
        for i in others.indices { let n = others[i].name; others[i].gpuPercent = graphics(Set(named.lazy.filter { $0.name == n }.map(\.key))) }
        return Result(trees: out, leftBehind: orphans.sorted { ($0.memory ?? 0) > ($1.memory ?? 0) }, others: others)
    }
    /// One full core counts the same as 4 GB of memory, only to put the biggest first.
    static func weight(_ cpu: Double, _ memory: Int64) -> Double { cpu / 100 + Double(memory) / 4e9 }
}

/// Sorting left-over programs into kinds, and leaving out the ones too small to matter.
enum Leftovers {
    private static let builds: Set<String> = ["xcodebuild", "swift-build", "swift-test", "swift-frontend", "swiftc", "clang", "cargo", "rustc", "ninja", "make", "cmake", "gradle", "tsc", "esbuild", "webpack", "XCBBuildService", "SWBBuildService"]
    static func kind(name: String, path: String, ports: [Int]) -> String {
        if name == "launchd_sim" || name == "Simulator" || path.contains("/CoreSimulator/") { return "simulator" }
        return builds.contains(name) ? "build" : ports.isEmpty ? "program" : "server"
    }
    static let least: TimeInterval = 120
    static func matters(cpu: Double, memory: Int64?, ports: [Int], ended: Date, now: Date) -> Bool {
        now.timeIntervalSince(ended) >= least && (cpu >= 5 || (memory ?? 0) >= 100_000_000 || !ports.isEmpty)
    }
}
/// How long an agent has been mid-turn with nothing to show for it. Only a sign: a long wait for another computer looks the same.
struct QuietWatch: Sendable {
    private var active: [String: Date] = [:]
    static let least: TimeInterval = 600
    mutating func quiet(_ id: String, midTurn: Bool, wrote: Date?, started: Double?, waiting: Bool, now: Date) -> Double? {
        guard midTurn, !waiting, let started else { active[id] = now; return nil }
        if started >= 2 || active[id] == nil { active[id] = now }
        let since = max(active[id] ?? now, wrote ?? .distantPast), q = now.timeIntervalSince(since)
        return q >= Self.least ? (q / 60).rounded(.down) * 60 : nil
    }
    mutating func keep(_ ids: Set<String>) { active = active.filter { ids.contains($0.key) } }
}
/// How often to look closely. With no agent working and nothing new, every third time is enough.
struct Pace: Sendable {
    private var calm = 0, last: Date?, known: Set<ProcKey> = []
    static let slow: TimeInterval = 40
    /// `candidates` are every program that could be an agent. A new or missing one means look now.
    func mayWait(_ now: Date, candidates: Set<ProcKey>) -> Bool {
        guard calm >= 3, let last, now >= last else { return false }
        return now.timeIntervalSince(last) < Self.slow && candidates == known
    }
    mutating func looked(_ now: Date, candidates: Set<ProcKey>, busy: Bool) { calm = busy || candidates != known ? 0 : calm + 1; known = candidates; last = now }
}
