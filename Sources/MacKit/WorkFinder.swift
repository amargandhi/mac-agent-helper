import Foundation
import HelperCore

/// Only kernel names and parentage. A remote job need not have an agent on this Mac.
struct WorkFinder: Sendable {
    private static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "dash", "ksh", "tcsh"]
    private static let builders: Set<String> = ["swift-build", "swift-package", "swift-test", "xcodebuild", "xctest", "cargo", "make", "gmake", "ninja", "cmake", "ffmpeg", "HandBrakeCLI"]
    private static let ours = Set(["agent-helperd", "agentbar", "MacAgentHelper"].map { String($0.prefix(16)) })
    private static func shell(_ name: String) -> Bool { shells.contains(name.hasPrefix("-") ? String(name.dropFirst()) : name) }
    private static func ssh(_ name: String) -> Bool { name == "sshd" || name == "sshd-session" }

    private var previous: [ProcKey: ProcUse] = [:], members: [ProcKey: Set<ProcKey>] = [:]
    private var last: (at: Date, awake: Double)?

    mutating func look(_ t: ProcessTable, agents: Set<Int32>, tools: [Int32: String], use: (Int32) -> ProcUse?, at: Date, awake: Double, me: uid_t) -> [AwakeWork] {
        var next: [ProcKey: ProcUse] = [:], trees: [ProcKey: Set<ProcKey>] = [:], asked: Set<Int32> = []
        var signs: [(Int32, AwakeWork)] = [], taken: Set<Int32> = []
        let gap = last.map { awake - $0.awake } ?? 0
        func old(_ p: Proc) -> Bool { at.timeIntervalSince(p.started) >= 20 }
        // An agent elsewhere sends many short commands, so these count sooner. The copying of our own sync is rsync: only a long one is work.
        func arrived(_ p: Proc) -> Bool { at.timeIntervalSince(p.started) >= (p.name == "rsync" ? 20 : 5) }
        // Stop at another agent. Its own commands are looked at separately.
        func tree(_ p: Proc) -> [Proc] {
            var seen: Set<Int32> = [p.pid], all = [p], i = 0
            while i < all.count {
                for id in t.children[all[i].pid] ?? [] where !agents.contains(id) && seen.insert(id).inserted {
                    if let child = t.byPID[id] { all.append(child) }
                }
                i += 1
            }
            return all
        }
        func busy(_ all: [Proc], _ root: ProcKey) -> Bool {
            let keys = Set(all.map(\.key)); trees[root] = keys
            var own = 0.0, ended = 0.0
            for k in keys {
                if asked.insert(k.pid).inserted { next[k] = use(k.pid) }
                guard let n = next[k] else { continue }
                if let p = previous[k] { own += max(0, n.cpu - p.cpu); ended += max(0, n.ended - p.ended) }
                else if let last, k.started >= last.at { own += n.cpu; ended += n.ended }
            }
            guard gap > 0, let before = members[root] else { return false }
            // A reaped child's whole lifetime moves to its parent. Count only the new part.
            for k in before where !keys.contains(k) && t.byPID[k.pid]?.key != k {
                if let p = previous[k] { ended -= p.cpu + p.ended }
            }
            return own + max(0, ended) >= gap * 0.2
        }
        func add(_ p: Proc, _ kind: AwakeWork.Kind, _ all: [Proc], name: String, tool: String? = nil, detached: Bool = false) {
            let active = busy(all, p.key)
            if detached && !active { return }
            signs.append((p.pid, AwakeWork(kind: kind, tool: tool, name: name, since: p.started, busy: active)))
            taken.formUnion(all.map(\.pid))
        }

        var servers: [Int32] = [], builds: [Proc] = [], detached: [Proc] = []
        for p in t.byPID.values {
            if Self.ssh(p.name) { servers.append(p.pid); continue }
            if agents.contains(p.pid) { continue }
            if agents.contains(p.parent), Self.shell(p.name), let parent = t.byPID[p.parent], p.started.timeIntervalSince(parent.started) >= 30 {
                let all = tree(p)
                if let child = all.first(where: { !Self.shell($0.name) }) { add(p, .command, all, name: child.name, tool: tools[p.parent]) }
            }
            guard p.uid == me, old(p) else { continue }
            if p.parent == 1, Self.shell(p.name) { detached.append(p) }
            if Self.builders.contains(p.name) || p.name.hasPrefix("swiftpm-testing") { builds.append(p) }
        }
        // Walk through login shells until the first real program on each branch.
        var visited: Set<Int32> = []
        for server in servers where !t.ancestors(of: server).contains(where: { agents.contains($0) || servers.contains($0) }) {
            var queue = t.children[server] ?? []
            while let id = queue.popLast() {
                guard visited.insert(id).inserted, !agents.contains(id), let p = t.byPID[id] else { continue }
                if Self.ssh(p.name) || Self.shell(p.name) || p.name == "login" || Self.ours.contains(p.name) || !arrived(p) { queue += t.children[id] ?? []; continue }
                add(p, .remote, tree(p), name: p.name)
            }
        }
        // Many short commands can all start and end between two looks. What they used stays with the connection that ran them.
        var passed = 0.0
        for id in servers {
            guard let s = t.byPID[id], s.uid == me, let n = use(id) else { continue }
            next[s.key] = n
            if let p = previous[s.key] { passed += max(0, n.ended - p.ended) }
        }
        if gap > 0, passed >= max(1, gap * 0.1), !signs.contains(where: { $0.1.kind == .remote }) {
            signs.append((0, AwakeWork(kind: .remote, since: at.addingTimeInterval(-gap), busy: true)))
        }
        let roots = Set(builds.map(\.pid))
        for p in builds where !taken.contains(p.pid) && !t.ancestors(of: p.pid).contains(where: roots.contains) {
            add(p, .build, tree(p), name: p.name)
        }
        for p in detached {
            let all = tree(p)
            if let child = all.first(where: { !Self.shell($0.name) && !taken.contains($0.pid) }) { add(p, .command, all, name: child.name, detached: true) }
        }
        previous = next; members = trees; last = (at, awake)
        return signs.sorted { $0.0 < $1.0 }.map(\.1)
    }
}
