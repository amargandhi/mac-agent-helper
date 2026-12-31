import Foundation
import HelperCore

/// Finds the coding agents running on this Mac. Holds the last processor readings, so CPU is measured over the time between two looks.
struct AgentScanner: Sendable {
    private var workFinder = WorkFinder(), agentTools: [Int32: String] = [:]
    var home = NSHomeDirectory()
    private var meter = AgentMeter(), quiet = QuietWatch(), pace = Pace(), lastScan: AgentScan?
    /// Worked out once per process. Hundreds run at a time and few change. A process can turn into another program and keep its number and its
    /// start time, so this is only used again while the kernel's name for it is the same, and the path is read again now and then.
    private struct Program: Sendable {
        var path: String; var name: String; var kernelName: String; var due: Date; var kind: AgentRules.Kind?      // due: when the path is read again
        var shape: AgentRules.Shape??; var host: (name: String, line: [String])?; var round = 0      // line: what stood above it when the name was looked up
    }
    /// A wrapper can turn into the program it is for and keep its number, its start and its name. It does that in its first moments. So a path read in the first minute of a program, or when the program
    /// has just turned into another, is read again after forty seconds, and any other every ten minutes, spread out: all of them at every look of a quiet Mac were a fifth of that look.
    static let recheck: TimeInterval = 40, settled: TimeInterval = 600
    /// Where these keep their sessions, as their makers and readers of their files describe it.
    static let sessionFolders: [String: [(path: String, depth: Int)]] = ["grok": [("/.grok/sessions", 2), ("/.grok/agent-host/sessions", 1)], "devin": [("/.local/share/devin/cli", 0)]]
    private var unreadCandidates: Set<ProcKey> = []
    private var programs: [ProcKey: Program] = [:], rounds = 0, candidates: Set<ProcKey> = []        // candidates: those that could be an agent. A handful among hundreds
    /// What else the last look found out. nil until there have been two looks.
    private(set) var extra: Extra?
    struct Extra: Sendable { var at: Date; var simulators: Int, simulatorStartedAt: Date?; var leftBehind: [LeftBehind]; var others: [ProgramUse] }

    struct Found: Sendable { var proc: Proc; var tool: String; var shape: AgentRules.Shape }
    /// A run with what is needed to tell whether it is getting anywhere.
    struct Built: Sendable { var run: AgentRun; var midTurn = false; var wrote: Date?; var splits = true; var chat: String? }
    /// `AgentRun.id` to the chat it has open, by the tool's own name for it. An agent that is not in it has a chat that the last look could not tell.
    private(set) var chats: [String: String] = [:]

    /// Chats can live on a network drive. If it hangs, agents are judged by processor use alone.
    private let gate = FileGate(), looks = ChatLooks(), ports = FileGate(), commands = CommandGate()

    init() {}

    /// Keep the full scan's chat assignments, and catch new agent processes before the next one.
    /// The same rules exclude helper probes and nested copies. A new process still needs evidence of work.
    mutating func liveRuns(_ known: [AgentRun], _ table: ProcessTable, command: @escaping CommandGate.Ask = { ProcInfo.command($0, $1) }, ended: (ProcKey) -> Bool = ProcInfo.hasEnded) async -> [AgentRun]? {
        _ = notePrograms(Array(table.byPID.values), Date(), ended: ended)
        let complete = await noteCommands(within: 0.15, command, ended)
        // One that has ended says nothing about now. Counted here, it would hide that a new one was not looked at.
        var runs = known.filter { a in table.byPID[a.pid].map { $0.started == a.startedAt } ?? false }
        // Only the full scan can associate a server with a chat.
        for f in find(table) where f.shape == .session && !known.contains(where: { $0.pid == f.proc.pid && $0.startedAt == f.proc.started }) {
            var a = make(f, nil, base(f), project: nil, false).run
            a.load = AgentLoad()
            runs.append(a)
        }
        return (complete && lastScan?.complete != false) || runs.contains(where: \.isWorking) ? runs : nil
    }
    /// The normal scan owns chat state and measurement baselines. Only process identities can be shared.
    mutating func reusePrograms(_ other: AgentScanner) { programs = other.programs; candidates = other.candidates; unreadCandidates = other.unreadCandidates }

    /// nil when macOS did not give the list of programs. Nothing is changed then, so a later look goes on from the last good one.
    mutating func scan(claudeHomes: [URL], read: () -> [Proc]? = ProcessTable.list, command: @escaping CommandGate.Ask = { ProcInfo.command($0, $1) },
                       ended: (ProcKey) -> Bool = ProcInfo.hasEnded, counters ask: (Int32) -> ProcInfo.Counters = ProcInfo.counters) async -> AgentScan? {
        var listed = Date()
        guard let list = read() else { return nil }
        var candidates = notePrograms(list, Date(), ended: ended), table = ProcessTable(list)
        if extra != nil, unreadCandidates.isEmpty, var scan = lastScan, scan.complete, pace.mayWait(Date(), candidates: candidates),
           candidates.allSatisfy({ programs[$0]?.shape != nil }) {
            scan.work = work(table); return scan
        }
        var allRead = await noteCommands(command, ended)
        var found = find(table)
        var (usage, counters) = measure(table, &found, listed, least: 1, ask)
        // First look, or one after a sleep or a long gap: take two readings close together instead of guessing.
        if usage == nil {
            quiet = QuietWatch()          // time asleep, or not looked at, is not time without progress
            try? await Task.sleep(for: .milliseconds(400))
            listed = Date()
            guard let again = read() else { return nil }
            table = ProcessTable(again); candidates = notePrograms(again, Date(), ended: ended); allRead = await noteCommands(command, ended); found = find(table); (usage, counters) = measure(table, &found, listed, least: 0.2, ask)
        }
        agentTools = Dictionary(found.map { ($0.proc.pid, $0.tool) }, uniquingKeysWith: { a, _ in a })
        // The meter only reads our user. A remote job may run as somebody else.
        let signs = work(table, use: { counters[$0] ?? ProcInfo.use($0) })
        noteHosts(table, found)
        let me = self, f = found, t = table, u = usage?.trees ?? [:], now = Date()
        // Without the chats, only what the processor says is known. That can show an agent working, never that one is not.
        let (built, answered) = f.isEmpty ? ([], true) : await gate.run(3, { me.assemble(f, t, u, claudeHomes) }) ?? (withoutChats(f, t, u), false)
        // Missing counters can hide work below an agent, even when its own row says it is quiet.
        let complete = answered && allRead && f.allSatisfy { u[$0.proc.pid]?.known == true }
        if !complete { quiet = QuietWatch() }
        let old = complete ? [:] : Dictionary((lastScan?.runs ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var runs: [AgentRun] = []
        for b in built {
            var r = b.run
            if !complete, old[r.id]?.startedAt == r.startedAt { r.project = r.project ?? old[r.id]?.project }
            if complete, r.load != nil { r.load!.quietSeconds = quiet.quiet(r.id, midTurn: b.midTurn && b.splits, wrote: b.wrote, started: u[r.pid]?.started, waiting: r.load!.waiting == true || (r.load!.unread ?? 0) > 0, now: now) }      // work under a closed program cannot be seen, so it is never called quiet (found in review)
            runs.append(r)
        }
        if complete {
            let keys = Dictionary(found.map { ($0.proc.pid, $0.proc.key) }, uniquingKeysWith: { a, _ in a })
            for (pid, group) in Dictionary(grouping: runs, by: \.pid) { if let k = keys[pid] { meter.remember(projects: group.map(\.project), of: k) } }
            quiet.keep(Set(runs.map(\.id)))
        }
        if let usage { extra = await more(usage, table, now) }
        pace.looked(now, candidates: candidates, busy: !complete || runs.contains(where: \.busy))
        chats = Dictionary(built.compactMap { b in b.chat.map { (b.run.id, $0) } }) { a, _ in a }
        let scan = AgentScan(runs: runs, complete: complete, work: signs); lastScan = scan
        return scan
    }
    private mutating func work(_ t: ProcessTable, use: (Int32) -> ProcUse? = ProcInfo.use) -> [AwakeWork] {
        workFinder.look(t, agents: Set(agentTools.keys), tools: agentTools, use: use, at: Date(), awake: Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9, me: getuid())
    }
    private func more(_ u: AgentMeter.Result, _ t: ProcessTable, _ now: Date) async -> Extra {
        let old = u.leftBehind.prefix(40).filter { now.timeIntervalSince($0.ended) >= Leftovers.least }
        let open = old.isEmpty ? [] : await ports.run(1) { () -> [(AgentMeter.Orphan, [Int])] in
            var out: [(AgentMeter.Orphan, [Int])] = []
            for o in old where out.count < 8 { let p = ProcInfo.listeningPorts(o.proc.pid); if Leftovers.matters(cpu: o.cpu, memory: o.memory, ports: p, ended: o.ended, now: now) { out.append((o, p)) } }
            return out
        }
        let left: [LeftBehind] = open.map { $0.map { o, ports in
            let n = programName(o.proc)
            return LeftBehind(pid: o.proc.pid, name: n, kind: Leftovers.kind(name: n, path: programs[o.proc.key]?.path ?? "", ports: ports), tool: o.tool, project: o.project, startedAt: o.proc.started, agentEndedAt: o.ended, memoryBytes: o.memory, cpuPercent: o.cpu, ports: ports)
        } } ?? extra?.leftBehind ?? []
        let simulators = t.byPID.values.filter { $0.name == Family.simulatorRoot }
        return Extra(at: now, simulators: simulators.count, simulatorStartedAt: simulators.map(\.started).max(), leftBehind: left, others: u.others)
    }
    /// The app a program belongs to, else its own file name. Never its arguments.
    static func programName(path: String, fallback: String) -> String {
        guard !path.isEmpty else { return Text.safe(fallback, max: 32) }
        if path.contains("/claude/versions/") { return "claude" }
        // Compilers and simulators live inside Xcode.app, but their own names say more.
        let app = path.contains("/Contents/Developer/") ? nil : AgentRules.appName(in: path), name = app ?? (path as NSString).lastPathComponent
        return name.hasPrefix("com.apple.WebKit") ? "Web pages" : Text.safe(name, max: 32)
    }
    private func programName(_ p: Proc) -> String { programs[p.key]?.name ?? Text.safe(p.name, max: 32) }

    /// Notes each new process of this user, and returns the ones that could be an agent.
    mutating func notePrograms(_ list: [Proc], _ now: Date, path: (Int32) -> String? = ProcInfo.path, ended: (ProcKey) -> Bool = { _ in false }) -> Set<ProcKey> {
        let me = getuid(); var out: Set<ProcKey> = [], unread: Set<ProcKey> = [], seen = 0; rounds &+= 1
        for p in list where p.uid == me {
            let k = p.key; seen += 1
            // Nothing is worked out for a program that is as it was. Whoever asks for the look keeps the table from before until it is over, so the first line written here copies the table once.
            if let i = programs.index(forKey: k), !programs.values[i].path.isEmpty, programs.values[i].kernelName == p.name, case let left = programs.values[i].due.timeIntervalSince(now), left > 0, left <= Self.settled {
                programs.values[i].round = rounds; if programs.values[i].kind != nil { out.insert(k) }; continue
            }
            let had = programs[k], new = path(p.pid) ?? "", same = had.flatMap { $0.path == new && $0.kernelName == p.name ? $0 : nil }      // its name and kind follow from these two
            // A path failure must not make a previously classified agent disappear. Kernel names
            // also identify possible new agents, but are never enough to call one busy. One that has ended hides nothing.
            if new.isEmpty, had?.kind != nil || unreadCandidates.contains(k) || AgentRules.kind(path: "/" + p.name) != nil ||
                p.name.hasPrefix("codex-") || p.name.hasPrefix("language_server") || p.name.hasPrefix("agent-host-"), !ended(k) {
                unread.insert(k)
            }
            // Just started, or just turned into something else: it may do so again. The rest are spread out, so they do not all come round at once: those seen for the first time, and all of them after a sleep or when the clock was set.
            let isNew = now.timeIntervalSince(p.started) < 60 || had != nil && same == nil, wait = isNew ? Self.recheck : Self.settled
            let apart = had.map { x in let left = x.due.timeIntervalSince(now); return left < -60 || left > Self.settled } ?? true, due = now.addingTimeInterval(wait - (apart ? Double(p.pid % Int32(wait)) : 0))
            var x = Program(path: new, name: same?.name ?? Self.programName(path: new, fallback: p.name), kernelName: p.name, due: due, kind: same.map(\.kind) ?? AgentRules.kind(path: new), round: rounds)
            if x.kind == .languageServer { x.shape = .some(.server) }
            programs[k] = x; if x.kind != nil { out.insert(k) }
        }
        if programs.count != seen { programs = programs.filter { $0.value.round == rounds } }      // some have ended
        candidates = out; unreadCandidates = unread
        return out
    }
    /// How each program that could be an agent was started. Asked once each. false when macOS did not answer for all of them in time.
    private mutating func noteCommands(within seconds: Double = 1, _ ask: @escaping CommandGate.Ask, _ ended: (ProcKey) -> Bool) async -> Bool {
        let asks = candidates.compactMap { k in programs[k].flatMap { x in x.kind.flatMap { x.shape == nil ? (key: k, kind: $0) : nil } } }
        let found = await commands.read(asks, within: seconds, ask).found
        for (k, v) in found { programs[k]?.shape = v }
        // A timely nil is a failed read. Only .some(nil), or that it has ended since the list was made, rules out an agent.
        return unreadCandidates.isEmpty && asks.allSatisfy { a in found[a.key].flatMap { $0 } != nil || ended(a.key) }
    }
    mutating func find(_ table: ProcessTable, command: (Int32, AgentRules.Kind) -> AgentRules.Shape?? = { _, _ in nil }) -> [Found] {
        var out: [Found] = []
        for k in candidates { guard let x = programs[k], let kind = x.kind, let p = table.byPID[k.pid] else { continue }
            let shape: AgentRules.Shape??
            if let known = x.shape { shape = .some(known) } else { shape = command(k.pid, kind); programs[k]!.shape = shape }
            if let s = shape, let s { out.append(.init(proc: p, tool: kind.tool, shape: s)) }
        }
        // A session's own helper copies of the same tool belong to that session.
        let tools = Dictionary(out.map { ($0.proc.pid, $0.tool) }, uniquingKeysWith: { a, _ in a })
        // The helper's own limit checks start these tools too. They are not the owner's agents and must not keep the Mac awake.
        let mine = getpid()
        return out.filter { f in !table.ancestors(of: f.proc.pid).contains { $0 == mine || tools[$0] == f.tool } }.sorted { $0.proc.pid < $1.proc.pid }
    }
    /// The app each agent runs in. Looked up again when anything above it is another program or has gone, not only its own parent: an app can end while its shell or its node lives on.
    /// What is above it lies in the table already, so macOS is only asked when that has changed.
    private mutating func noteHosts(_ table: ProcessTable, _ found: [Found]) {
        for f in found {
            let above = table.ancestors(of: f.proc.pid), line = above.map { p in table.byPID[p].map { programs[$0.key]?.path ?? $0.name } ?? "" }
            guard programs[f.proc.key]?.host?.line != line else { continue }
            let paths = above.compactMap { p in table.byPID[p].flatMap { programs[$0.key]?.path } ?? ProcInfo.path(p) }
            programs[f.proc.key]?.host = (AgentRules.hostName(parentPaths: paths), line)
        }
    }

    /// Takes out of `found` the agents that have ended since the list was made.
    private mutating func measure(_ table: ProcessTable, _ found: inout [Found], _ listed: Date, least: TimeInterval, _ ask: (Int32) -> ProcInfo.Counters) -> (AgentMeter.Result?, [Int32: ProcUse]) {
        let me = getuid(), roots = Dictionary(found.map { ($0.proc.key, $0.tool) }, uniquingKeysWith: { a, _ in a }); var use: [Int32: ProcUse] = [:], ended: Set<Int32> = [], unread: Set<Int32> = []
        for p in table.byPID.values where p.uid == me {
            switch ask(p.pid) { case .read(let u): use[p.pid] = u; case .ended: ended.insert(p.pid); case .unread: unread.insert(p.pid) }
        }
        if !found.isEmpty {
            // Somebody else's program below an agent keeps its counters to itself. That it has ended it does not.
            for f in found { for p in table.descendants(of: f.proc.pid) where table.byPID[p]?.uid != me && !ended.contains(p) { switch ask(p) { case .ended: ended.insert(p); case .read(let u): use[p] = u; case .unread: unread.insert(p) } } }
            // What one that ended had used is with its parent now, which may have been read before that. So the parent is read once more.
            for p in Set(ended.compactMap { table.ancestors(of: $0).first { use[$0] != nil } }) { if case .read(let u) = ask(p) { use[p] = u } }
            // The meter still hears of such an agent, so what it leaves behind is not taken for another one's.
            found.removeAll { ended.contains($0.proc.pid) }
        }
        var look = AgentMeter.Look(at: Date(), awake: Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9, table: table, use: use, gpu: PrivateGPU.timeByProcess())
        look.listed = listed; look.ended = ended; look.unread = unread.subtracting(ended)
        let names = programs, devices = simulated(table)
        let result = meter.measure(look, roots: roots, least: least) { devices.name[$0.pid] ?? names[$0.key]?.name ?? Text.safe($0.name, max: 32) }.map { r in
            var r = r; for i in r.others.indices where r.others[i].name == devices.title { r.others[i].startedAt = devices.started }; return r
        }
        return (result, use)
    }
    /// Everything that belongs to running simulators, under one name. They are not below the agent that started them: macOS starts them itself.
    private func simulated(_ t: ProcessTable) -> (name: [Int32: String], title: String, started: Date?) {
        let roots = t.byPID.values.filter { $0.name == Family.simulatorRoot }; guard !roots.isEmpty else { return ([:], "", nil) }
        let inside = roots.flatMap { t.descendants(of: $0.pid) }
        let title = inside.lazy.compactMap { t.byPID[$0].flatMap { programs[$0.key]?.path }.flatMap(Family.simulator) }.first ?? Family.someSimulator
        var out = Dictionary((roots.map(\.pid) + inside).map { ($0, title) }, uniquingKeysWith: { a, _ in a })
        for p in t.byPID.values where out[p.pid] == nil && Family.simulatorHelpers.contains(p.name) { out[p.pid] = title }
        return (out, title, roots.map(\.started).max())
    }

    /// Processor use of an agent and everything below it. Another agent below it is shown on its own, but while it works this one is working too.
    private func whole(_ f: Found, _ table: ProcessTable, _ trees: [Int32: AgentMeter.Tree]) -> Double { ([f.proc.pid] + table.descendants(of: f.proc.pid)).reduce(0) { $0 + (trees[$1]?.cpu ?? 0) } }
    private func base(_ f: Found) -> String { "\(f.tool)-\(f.proc.pid)-\(Int(f.proc.started.timeIntervalSince1970))" }
    private func make(_ f: Found, _ own: AgentMeter.Tree?, _ id: String, project: String?, _ busy: Bool, first: Bool = true, midTurn: Bool = false, wrote: Date? = nil, waiting: Bool? = nil, splits: Bool = true) -> Built {
        let host = programs[f.proc.key]?.host?.name ?? "unknown"
        var r = AgentRun(id: id, pid: f.proc.pid, tool: f.tool, host: host, project: project, startedAt: f.proc.started, cpuPercent: first ? (own?.cpu ?? 0).rounded() : 0, busy: busy)
        r.product = AgentRules.product(tool: f.tool, host: host)
        if first, let own { r.load = AgentLoad(memoryBytes: own.memory, gpuPercent: own.gpu, diskBytesPerSecond: own.disk, processes: own.processes, mostly: own.mostly, waiting: waiting, unread: own.unread > 0 ? own.unread : nil) }
        return Built(run: r, midTurn: midTurn, wrote: wrote, splits: splits)
    }
    /// The chats did not answer in time. No folder or file is touched here, or this would wait for the same drive.
    private func withoutChats(_ found: [Found], _ table: ProcessTable, _ trees: [Int32: AgentMeter.Tree]) -> [Built] {
        found.compactMap { f in let busy = whole(f, table, trees) >= 40; return busy || f.shape == .session ? make(f, trees[f.proc.pid], base(f), project: nil, busy) : nil }
    }

    private static func sessionFiles(_ f: Found) -> ProcInfo.OpenFiles {
        ProcInfo.settled { f.tool == "codex" ? ProcInfo.openFiles(f.proc.key, containing: "/rollout-", ending: ".jsonl")
                                             : ProcInfo.openFiles(f.proc.key, containing: "/conversations/", ending: ".db", ".db-wal") }
    }

    /// The second value is false when something could not be read, so an agent that looks idle may not be.
    func assemble(_ found: [Found], _ table: ProcessTable, _ trees: [Int32: AgentMeter.Tree], _ homes: [URL], files: (Found) -> ProcInfo.OpenFiles = Self.sessionFiles) -> ([Built], Bool) {
        let now = Date(); var runs: [Built] = [], complete = true; var shown: Set<String> = []   // a chat open in two programs is one agent
        func unread() { complete = false }
        let notes = Dictionary(found.filter { $0.tool == "claude" }.compactMap { f in SessionFiles.claudeRecord(pid: f.proc.pid, started: f.proc.started, homes: homes, looks: looks, unread: unread).map { (f.proc.pid, $0) } }, uniquingKeysWith: { a, _ in a })
        let taken = Set(notes.values.compactMap(\.sessionId)); var rows: [String: Int] = [:]
        for f in found {
            let pid = f.proc.pid, own = trees[pid], tree = whole(f, table, trees), base = base(f)
            func run(_ id: String, _ cwd: String?, _ busy: Bool, first: Bool = true, midTurn: Bool = false, wrote: Date? = nil, waiting: Bool? = nil, splits: Bool = true, chat: String?) -> Built {
                let site = looks.site(cwd, home: home, now: now); var b = make(f, own, id, project: site.name, busy, first: first, midTurn: midTurn, wrote: wrote, waiting: waiting, splits: splits)
                b.run.checkout = site.checkout; b.chat = chat; return b
            }
            switch (f.tool, f.shape) {
            case ("claude", _):
                let rec = notes[pid], cwd = rec?.cwd ?? ProcInfo.workingDirectory(pid)
                if cwd == nil { unread() }
                let wrote = cwd.map { SessionFiles.claudeWrites(session: rec?.sessionId, told: rec?.statusAt, cwd: $0, homes: homes, looks: looks, taken: taken, now: now, unread: unread) } ?? (own: nil, children: nil)
                let busy = AgentRules.claudeBusy(status: rec?.status, statusAt: rec?.statusAt, own: wrote.own, children: wrote.children, started: f.proc.started, treeCPU: tree, now: now)
                let one = run(base, cwd, busy, midTurn: rec?.status == "busy", wrote: SessionFiles.later(wrote.own, wrote.children), waiting: AgentRules.claudeAsking(status: rec?.status, waitingFor: rec?.waitingFor), chat: rec?.sessionId)
                // Two programs with one chat are one agent.
                if let s = rec?.sessionId { if let i = rows[s] { runs[i] = Self.together(runs[i], one); continue }; rows[s] = runs.count }
                runs.append(one)
            case ("codex", let shape):
                let (all, read) = codexChats(files(f), now: now), chats = all.filter { shown.insert($0.path).inserted }; complete = complete && read
                if shape == .session {
                    let wrote = chats.compactMap(\.wrote).max()
                    let cwd = chats.first { !$0.head.isSubagent }?.head.cwd ?? ProcInfo.workingDirectory(pid)
                    runs.append(run(base, cwd, chats.contains(where: \.turnOpen) || AgentRules.busy(lastWrite: wrote, started: f.proc.started, treeCPU: tree, now: now),
                                    midTurn: chats.contains(where: \.turnOpen), wrote: wrote, chat: Self.only(chats)))
                } else {
                    runs += Self.serverRuns(chats, tree: tree, now: now).map { c in run(c.path.map { base + "-" + Text.shortHash(($0 as NSString).lastPathComponent) } ?? base, c.cwd, c.busy, first: c.first, midTurn: c.midTurn, wrote: c.wrote, splits: c.splits, chat: c.chat) }
                }
            case ("grok", _), ("devin", _):
                // Only a session the owner sees counts. A host or worker process says nothing about whether something runs here.
                guard f.shape == .session else { continue }
                // Dates only, never what is in the files. Which session file is whose is not known, so one that is being written keeps all of them working.
                let wrote = Self.sessionFolders[f.tool]!.compactMap { looks.newest(in: home + $0.path, depth: $0.depth, ending: [".jsonl", ".sqlite", ".sqlite-wal", ".db", ".db-wal"], now: now, unread: unread) }.max()
                runs.append(run(base, ProcInfo.workingDirectory(pid), AgentRules.busy(lastWrite: wrote.flatMap { $0 >= f.proc.started ? $0 : nil }, started: f.proc.started, treeCPU: tree, now: now), wrote: wrote, chat: nil))
            default:
                // SQLite's side file can be open without the database itself.
                let observed = files(f)
                if !observed.complete { unread() }
                let paths = Set(observed.paths)
                let mine = Set(paths.compactMap { path -> String? in
                    let db = path.hasSuffix("-wal") ? String(path.dropLast(4)) : path
                    return shown.insert(db).inserted ? db : nil
                })
                let chats = Self.databaseChats(mine, of: f.shape, now: now) { SessionFiles.databaseWrite($0, observed: paths, detached: observed.detachedWrites, unread: unread) }
                if f.shape == .session {
                    let wrote = chats.compactMap(\.wrote).max()
                    runs.append(run(base, ProcInfo.workingDirectory(pid), AgentRules.busy(lastWrite: wrote, started: f.proc.started, treeCPU: tree, now: now),
                                    midTurn: chats.contains(where: \.turnOpen), wrote: wrote, chat: Self.only(chats)))
                } else { runs += Self.serverRuns(chats, tree: tree, now: now).map { c in run(c.path.map { base + "-" + Text.shortHash(($0 as NSString).lastPathComponent) } ?? base, c.cwd, c.busy, first: c.first, midTurn: c.midTurn, wrote: c.wrote, splits: c.splits, chat: c.chat) } }
            }
        }
        return (runs, complete)
    }

    /// The first row, with what the second program of the same chat does added to it.
    static func together(_ a: Built, _ b: Built) -> Built {
        var a = a; a.run.busy = a.run.busy || b.run.busy; a.run.cpuPercent += b.run.cpuPercent; a.midTurn = a.midTurn || b.midTurn; a.wrote = SessionFiles.later(a.wrote, b.wrote)
        guard var x = a.run.load, let y = b.run.load else { a.run.load = a.run.load ?? b.run.load; return a }
        func sum<T: AdditiveArithmetic>(_ p: T?, _ q: T?) -> T? { p.flatMap { p in q.map { p + $0 } } ?? p ?? q }
        x.memoryBytes = sum(x.memoryBytes, y.memoryBytes); x.gpuPercent = sum(x.gpuPercent, y.gpuPercent); x.diskBytesPerSecond = sum(x.diskBytesPerSecond, y.diskBytesPerSecond); x.processes += y.processes; x.mostly = x.mostly ?? y.mostly; x.waiting = x.waiting == true && y.waiting == true
        a.run.load = x; return a
    }

    struct Chat { var path: String; var wrote: Date?; var head: SessionFiles.CodexHead; var turnOpen = false }
    /// The last written first. A server keeps hundreds of old chats open and shows none of them, so nothing is made of those, nor of one without a date. A session has all of its own.
    static func databaseChats(_ files: Set<String>, of shape: AgentRules.Shape, now: Date, wrote: (String) -> Date? = SessionFiles.databaseWrite) -> [Chat] {
        let since = shape == .session ? nil : now.addingTimeInterval(-AgentRules.stillOpen)
        let dated = files.compactMap { p -> (path: String, wrote: Date?)? in let w = wrote(p); return since.map { w ?? .distantPast > $0 } ?? true ? (p, w) : nil }
        return dated.sorted { let a = $0.wrote ?? .distantPast, b = $1.wrote ?? .distantPast; return a != b ? a > b : $0.path < $1.path }
            .map { Chat(path: $0.path, wrote: $0.wrote, head: .init(cwd: nil, isSubagent: false, id: String(($0.path as NSString).lastPathComponent.dropLast(3)))) }
    }
    private func codexChats(_ files: ProcInfo.OpenFiles, now: Date) -> ([Chat], complete: Bool) {
        var complete = files.complete
        let chats = files.paths.compactMap { p -> Chat? in
            guard let stamp = SessionFiles.Stamp(p) else { complete = false; return nil }; let w = stamp.wrote
            guard now.timeIntervalSince(w) < 12 * 3600 else { return nil }   // servers keep old chats loaded
            var open: Bool? = false; if now.timeIntervalSince(w) < AgentRules.stillOpen { open = looks.codexTurnOpen(p, observed: stamp); if open == nil { complete = false } }
            let head = looks.codexHead(p, file: stamp.id)
            if head == nil { complete = false }
            return Chat(path: p, wrote: w, head: head ?? .init(cwd: nil, isSubagent: false), turnOpen: open ?? false)
        }
        return (chats.sorted { ($0.wrote ?? .distantPast) > ($1.wrote ?? .distantPast) }, complete)
    }
    /// A session holds the files of its sub-agents too. With several chats of its own nobody can say which one is in front.
    static func only(_ chats: [Chat]) -> String? { let own = chats.filter { !$0.head.isSubagent }; return own.count == 1 ? own[0].head.id : nil }
    struct ServerRun: Equatable { var path: String?; var cwd: String?; var busy: Bool; var first: Bool; var midTurn: Bool; var wrote: Date?; var splits: Bool; var chat: String? = nil }
    /// One server can carry several chats. Each recent one is a run, and so is one that is quiet itself while a chat it started works.
    /// Work in a chat whose parent is not known is shown without a name, never given to another project. An empty server is not an agent.
    static func serverRuns(_ chats: [Chat], tree: Double, now: Date) -> [ServerRun] {
        func recent(_ c: Chat) -> Bool { now.timeIntervalSince(c.wrote ?? .distantPast) < AgentRules.stillOpen }
        let own = chats.filter { !$0.head.isSubagent }, working = chats.filter { $0.head.isSubagent && recent($0) && ($0.turnOpen || AgentRules.busy(lastWrite: $0.wrote, treeCPU: 0, now: now)) }
        let ids = Set(own.compactMap(\.head.id)), lost = working.filter { $0.head.parent.map { !ids.contains($0) } ?? true }
        let shown = own.filter { c in recent(c) || working.contains { $0.head.parent != nil && $0.head.parent == c.head.id } }
        var out = shown.enumerated().map { i, c in
            // The processor time cannot be split between chats, so it goes to the one written last.
            let mine = working.filter { $0.head.parent != nil && $0.head.parent == c.head.id }
            return ServerRun(path: c.path, cwd: c.head.cwd, busy: c.turnOpen || AgentRules.busy(lastWrite: c.wrote, treeCPU: i == 0 ? tree : 0, now: now) || !mine.isEmpty, first: i == 0,
                             midTurn: c.turnOpen && mine.isEmpty, wrote: c.wrote, splits: shown.count == 1 && lost.isEmpty, chat: c.head.id)
        }
        if !lost.isEmpty { out.append(.init(path: nil, cwd: nil, busy: true, first: out.isEmpty, midTurn: false, wrote: lost.compactMap(\.wrote).max(), splits: false)) }
        return out
    }
}
