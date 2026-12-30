import Darwin
import Foundation
import HelperCore

/// Families of programs: what the owner would name as the thing that is busy, not hundreds of small parts.
enum Family {
    static let simulatorRoot = "launchd_sim"
    /// "iOS Simulator" for everything one simulated device runs, from the path of any program in it. The device itself is not told apart.
    static func simulator(path: String) -> String? {
        guard let r = path.range(of: "/Runtimes/") else { return nil }
        let platform = path[r.upperBound...].prefix { $0.isLetter }
        return platform.isEmpty ? nil : "\(platform) Simulator"
    }
    static let someSimulator = "Simulator"
    /// The parts of the simulator that run outside a device.
    static let simulatorHelpers: Set<String> = ["Simulator", "com.apple.CoreSimulator.CoreSimulatorService", "com.apple.CoreSim", "SimulatorTrampoline", "SimStreamProcessorService", "SimRenderServer", "launchd_sim"]
}

/// A light look at every program, for when the Mac is so busy that the full one does not come back. It uses only short kernel calls, which went on
/// answering while `ps` hung: no arguments, no open files, no folders. `ps` asks each program for its arguments and waits when one cannot give them.
enum Crowd {
    struct Member: Sendable { var pid: Int32; var parent: Int32; var name: String }

    static func list() -> [Member]? {
        let n = proc_listallpids(nil, 0); guard n > 0 else { return nil }
        var pids = [Int32](repeating: 0, count: Int(n) + 256)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.stride)); guard got > 0 else { return nil }
        var s = proc_bsdshortinfo(); let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        return pids.prefix(Int(got)).compactMap { p in
            guard p > 0, proc_pidinfo(p, PROC_PIDT_SHORTBSDINFO, 0, &s, size) == size else { return nil }
            return Member(pid: p, parent: Int32(bitPattern: s.pbsi_ppid), name: withUnsafeBytes(of: s.pbsi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
        }
    }

    /// Each program goes with the one at the top of its line, below macOS itself, or with its simulator. `head` is that program, and 0 for a simulator.
    static func tops(_ all: [Member], simulator: String = Family.someSimulator) -> [Int32: (name: String, head: Int32)] {
        let by = Dictionary(all.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var heads = Heads()
        heads.known.reserveCapacity(all.count)
        for m in all { _ = heads.top(m, simulator: simulator) { by[$0] } }
        return heads.known
    }

    /// One sample only. Parents may belong to another user even when only our own programs are measured.
    struct Heads {
        var known: [Int32: (name: String, head: Int32)] = [:]
        private var line: [Int32] = []

        mutating func top(_ member: Member, simulator: String = Family.someSimulator, parent: (Int32) -> Member?) -> (name: String, head: Int32) {
            if let found = known[member.pid] { return found }
            line.removeAll(keepingCapacity: true)
            var at = member, top: (name: String, head: Int32)
            while true {
                line.append(at.pid)
                if Family.simulatorHelpers.contains(at.name) { top = (simulator, 0); break }
                if at.parent > 1, line.count < 64, let found = known[at.parent] { top = found; break }
                guard at.parent > 1, line.count < 64, let up = parent(at.parent), !line.contains(up.pid) else { top = (Text.safe(at.name, max: 32), at.pid); break }
                at = up
            }
            for p in line { known[p] = top }
            return top
        }
    }
    /// `cpu`: percent of one core for the programs that could be measured. nil when none could, and then the families are only counted.
    static func families(_ all: [Member], cpu: [Int32: Double]?, platform: String? = nil, simulatorStarted: Date? = nil) -> [ProgramUse] {
        let simulator = platform ?? Family.someSimulator, tops = tops(all, simulator: simulator)
        var out: [String: (cpu: Double, count: Int)] = [:]
        for m in all where m.pid > 1 { let f = tops[m.pid]?.name ?? ""; out[f, default: (0, 0)].cpu += cpu?[m.pid] ?? 0; out[f]!.count += 1 }
        let rows = out.map { name, v in
            var u = ProgramUse(name: name, cpuPercent: v.cpu.rounded(), memoryBytes: nil, gpuPercent: nil)
            u.processes = v.count; if cpu == nil { u.cpuKnown = false }
            if name == simulator { u.startedAt = simulatorStarted }; return u
        }
        // Without processor figures only a simulator can be named: hundreds of its programs at once are a sign of its own.
        return Array(rows.filter { cpu != nil ? $0.cpuPercent >= 20 : $0.name == simulator && ($0.processes ?? 0) >= 50 }.sorted { ($0.cpuPercent, $0.processes ?? 0, $1.name) > ($1.cpuPercent, $1.processes ?? 0, $0.name) }.prefix(3))
    }

    /// The list and when the newest simulator began. The calls that answered while others hung.
    static func look() -> (all: [Member], started: Date?)? {
        list().map { all in (all, all.filter { $0.name == Family.simulatorRoot }.compactMap { ProcInfo.started($0.pid) }.max()) }
    }
    /// What each used over a third of a second, in percent of a core, and what kind of simulator runs.
    static func measure(_ all: [Member]) -> (cpu: [Int32: Double], platform: String?) {
        func use() -> [Int32: Double] { var out: [Int32: Double] = [:]; for m in all { if let u = ProcInfo.use(m.pid) { out[m.pid] = u.cpu } }; return out }
        let start = DispatchTime.now(), a = use(); usleep(300_000)
        let b = use(), t = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
        var cpu: [Int32: Double] = [:]; for (p, v) in b { if let old = a[p], v >= old { cpu[p] = (v - old) / t * 100 } }
        let roots = Set(all.filter { $0.name == Family.simulatorRoot }.map(\.pid))
        return (cpu, all.lazy.filter { roots.contains($0.parent) }.prefix(12).compactMap { ProcInfo.path($0.pid).flatMap(Family.simulator) }.first)
    }
}

/// Reads how programs were started, off the caller's thread and with a limit. macOS can make this wait for as long as the program is stuck, which is
/// how `ps` hangs. One that did not answer is not asked again until it has.
final class CommandGate: @unchecked Sendable {
    typealias Ask = @Sendable (Int32, AgentRules.Kind) -> AgentRules.Shape??
    private let lock = NSLock(); private var waiting: Set<ProcKey> = []
    static let mostWaiting = 8
    var stuck: Int { lock.withLock { waiting.count } }
    /// The answers that came in time, and whether that was all of them.
    func read(_ asks: [(key: ProcKey, kind: AgentRules.Kind)], within seconds: TimeInterval, _ ask: @escaping Ask) async -> (found: [ProcKey: AgentRules.Shape??], all: Bool) {
        guard !asks.isEmpty else { return ([:], true) }
        let free = lock.withLock { waiting.count < Self.mostWaiting ? asks.filter { !waiting.contains($0.key) } : [] }, box = Box()
        if !free.isEmpty {
            _ = await withDeadline(seconds) { [self] in
                for a in free {
                    guard box.isOpen, lock.withLock({ waiting.insert(a.key).inserted }) else { continue }
                    let v = ask(a.key.pid, a.kind); lock.withLock { _ = waiting.remove(a.key) }; box.add(a.key, v)
                }
            }
        }
        let found = box.close(); return (found, found.count == asks.count)
    }
    private final class Box: @unchecked Sendable {
        private let lock = NSLock(); private var found: [ProcKey: AgentRules.Shape??] = [:], open = true
        var isOpen: Bool { lock.withLock { open } }
        func add(_ k: ProcKey, _ v: AgentRules.Shape??) { lock.withLock { if open { found[k] = .some(v) } } }
        func close() -> [ProcKey: AgentRules.Shape??] { lock.withLock { open = false; return found } }
    }
}
