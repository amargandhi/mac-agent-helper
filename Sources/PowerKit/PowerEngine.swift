import Foundation
import HelperCore

/// Keeps this Mac awake while there is a reason to, and says who else is doing so.
public actor PowerEngine: PowerService, AwakeService, AwakeBeating, SleepKeeping {
    let config: ConfigStore, awake: AwakeStore, watch: AwakeWatching, clock: @Sendable () -> Date, steady: @Sendable () -> Double, boot: String, label: String      // label: only for tests, to tell this engine’s claims from another’s
    private let store: HoldStore; let conditionWatch: ConditionWatch
    private(set) var items: [String: AwakeLogic.Item] = [:]     // sessions and requests
    var logic = AwakeLogic()
    private(set) var last = AwakeLogic.Outcome()
    private var held: [String: Held] = [:]                      // reason id -> the real claims with macOS
    private var world = AwakeWorld(), automatic = false, extras: Set<Assertion.Kind> = []
    private var sleeps: [AwakeSlept] = [], sleeping: AwakeSlept?, sleptAt = 0.0, sleepProblem: String?
    private var exits: [String: [DispatchSourceProcess]] = [:], undeleted: [AwakeLogic.Item] = [], ended: [Hold] = [], keepsDrives = false, loaded = false, fed = false
    private(set) var trouble: String?, refused: [String: String] = [:]
    private(set) var dark: Set<String> = []                          // macOS refused only the display for these
    private var interruption: AwakeInterruption?, keptPause = AwakeStore.Paused(), damaged = 0, recent: [AwakeChange] = []
    private var offers: (all: [AwakeChoice], moved: Int, at: Double)?
    private var alarm: (at: Double, id: UInt64)?, listeners: [UUID: AsyncStream<Void>.Continuation] = [:], told = 0

    private var facts = SteadyFacts(), known: Config?, minding: UInt64 = 0, turns = 0, stirred = false, tidied = false
    let reader = WorldReader(); var mac: MacClaims { watch.mac }
    private(set) lazy var spare = SpareClaims(mac)
    /// A thread of its own, so jobs that hang elsewhere in the helper cannot hold up a renewal.
    nonisolated let own = DispatchSerialQueue(label: "agenthelper.awake", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { own.asUnownedSerialExecutor() }

    public init(_ context: HelperContext) { self.init(context, watch: AwakeWatch()) }
    init(_ context: HelperContext, watch: AwakeWatching, boot: String = ProcessLook.bootID(), clock: (@Sendable () -> Date)? = nil, steady: (@Sendable () -> Double)? = nil, label: String = "", conditions: ConditionWatch = ConditionWatch()) {
        self.label = label; conditionWatch = conditions
        // A made-up clock in a test moves both, unless it says otherwise.
        if let steady { self.steady = steady } else if let clock { self.steady = { clock().timeIntervalSince1970 } } else { self.steady = { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 } }
        let clock = clock ?? { Date() }
        config = context.config; store = HoldStore(db: context.db); awake = AwakeStore(db: context.db); self.watch = watch; self.boot = boot; self.clock = clock
    }

    // MARK: One at a time
    // An actor lets another call in at every wait. A renewal and a release of the same request must not mix, so each waits for the one before.
    private var occupied = false, queue: [CheckedContinuation<Void, Never>] = []
    func turn<T: Sendable>(_ f: () async throws -> T) async rethrows -> T {
        if occupied { await withCheckedContinuation { queue.append($0) } } else { occupied = true }
        turns += 1; mind(turns, 5)
        defer { mac.cancel(minding); if queue.isEmpty { occupied = false } else { queue.removeFirst().resume() } }
        return try await f()
    }
    /// Something may have changed: look again.
    func look() async { await turn { await refresh() } }
    /// For messages from macOS and for the alarm: a hundred of them at once need one look.
    private func stir() async { guard !stirred else { return }; stirred = true; await turn { stirred = false; await refresh() } }
    /// The database or the settings do not answer. The claims must not run out meanwhile and new work must be held, so it is decided beside that turn with what is known, until it goes on.
    private func mind(_ n: Int, _ seconds: Double) { minding = mac.after(seconds) { [weak self] in self?.atOnce { $0.overdue(n) } } }
    private func overdue(_ n: Int) { guard occupied, turns == n else { return }; if let known { decide(known) }; mind(n, 15) }
    private nonisolated func atOnce(_ f: @escaping @Sendable (isolated PowerEngine) -> Void) { own.async { self.assumeIsolated(f) } }

    // MARK: PowerService
    public func status() async -> AwakeStatus { await turn { await readStatus() } }
    public func setMode(_ m: AwakeMode, until: Date?) async throws { try await turn { try await changeMode(m, until: until) } }
    public func hold(id: String, reason: String, by: String, who: String, proof: String, pid: Int32?, until: Date, agent: Int32?) async throws -> Hold { try await turn { try await take(id: id, reason: reason, by: by, who: who, proof: proof, pid: pid, until: until, agent: agent) } }
    public func release(_ id: String) async throws -> Hold { try await turn { try await letGo(id) } }
    public func tick(agentsBusy: Bool) async -> [Hold] { await turn { await expire(agentsBusy) } }
    /// The tick and the status that follows it, in one turn: nobody can change anything in between, so one look serves both.
    public func beat(agentsBusy: Bool) async -> (ended: [Hold], status: AwakeStatus) { await turn { let over = await expire(agentsBusy); return (over, await readStatus(again: false)) } }
    private func expire(_ agentsBusy: Bool) async -> [Hold] {
        conditionWatch.beat()
        if !fed, agentsBusy || logic.agentsReadAt != nil { logic.feed(agentsBusy ? ["agents"] : [], readAt: clock()) }
        await refresh(); defer { ended = [] }; return ended
    }
    public func act(_ a: AwakeAct, by who: AwakeWho) async throws -> AwakeDone { try await turn { try await carryOut(a, who) } }
    public func report() async -> AwakeReport { await turn { await readReport() } }

    private func readStatus(again: Bool = true) async -> AwakeStatus {
        if again { await refresh() }
        let c = await config.value, claims = confirmed(), r = await picture(c, claims)
        let requests = items.values.filter(\.isRequest).map(Self.hold).sorted { $0.startedAt < $1.startedAt }
        var s = AwakeStatus(mode: c.awakeMode, modeUntil: c.awakeMode == .timed ? c.awakeUntil : nil, holds: requests, otherHolders: claims.map { OtherHolders.names($0.others) } ?? [], awake: r.mac || r.others?.isEmpty == false, note: r.note)
        s.report = r; return s
    }
    func changeMode(_ m: AwakeMode, until: Date?) async throws {
        if m == .timed, (until ?? .distantPast) <= clock() { throw Failure(.usage, "A timed mode needs an end time in the future. The mode was not changed.") }
        try await config.update { $0.awakeMode = m; $0.awakeUntil = m == .timed ? until : nil }
        await refresh()
        if let t = trouble ?? refused.values.first, m != .off { throw Failure(.failed, "The mode was saved, but there is a problem. " + t, retry: "safe") }
    }
    private func take(id: String, reason: String, by: String, who: String, proof: String, pid: Int32?, until: Date, agent: Int32?) async throws -> Hold {
        await refresh()
        guard until > clock() else { throw Failure(.usage, "The end time has already passed. No request added.") }
        let id = items[id] == nil ? same(who, reason) ?? id : id      // two first requests at the same moment make one hold
        let old = items[id]; var pid = pid, pidStarted: Double?
        if let p = pid {
            let life = ProcessLook.life(p); guard case .running(let s) = life else { throw Failure(.notMet, life == .gone ? "Process \(p) is not running. No request added." : "Couldn’t check process \(p). No request added.", fix: "Give the number of a running process, or leave it out.") }
            pidStarted = s
        } else { pid = old?.pid; pidStarted = old?.pidStarted }     // renewed without naming the job again: it is still that job
        let a = Self.agent(agent) ?? (old?.agentPid, old?.agentStarted)
        // The same id again changes that hold. It never makes a second one. What a person paused stays paused.
        let runs = steady() + until.timeIntervalSince(clock())
        try await put(AwakeLogic.Item(id: id, isRequest: true, reason: Text.safe(reason), by: Text.safe(by, max: 40), who: who, proof: proof, person: proof == "owner", startedAt: old?.startedAt ?? clock(), until: until, display: old?.display, paused: old?.paused ?? false, pid: pid, pidStarted: pidStarted, agentPid: a.0, agentStarted: a.1, boot: boot, runsOut: runs))
        // Its process may have ended, or its time may have run out, while it was being saved.
        guard let i = items[id], i.isRequest else { if old == nil { ended.removeAll { $0.id == id } }; throw Failure(.notMet, "The request ended before this Mac could be kept awake. Nothing is held for it.", fix: "Check the process and the time, then ask again.") }
        ended.removeAll { $0.id == id }      // it goes on, so its end is not reported
        return Self.hold(i)
    }
    /// The agent that asks, if it is a process on this Mac that can be watched.
    static func agent(_ pid: Int32?) -> (Int32?, Double?)? { if let pid, case .running(let s) = ProcessLook.life(pid) { (pid, s) } else { nil } }
    public func holdOwner(_ id: String) async -> String? { await turn { await refresh(); return items[id].flatMap { $0.isRequest ? $0.who : nil } } }
    private func same(_ who: String, _ reason: String) -> String? { let r = Text.safe(reason); return who.isEmpty ? nil : items.values.first { $0.isRequest && $0.who == who && $0.reason == r }?.id }
    private func letGo(_ id: String) async throws -> Hold {
        await refresh()
        guard let i = items[id], i.isRequest else { throw Failure(.notFound, "There is no hold called \(Text.safe(id, max: 40)). It may have ended already. Nothing was changed.") }
        try await remove(i); await refresh(); return Self.hold(i)
    }

    // MARK: Sessions and requests
    /// Saves it and takes it. If macOS refuses, it is as if it had never been asked.
    func put(_ i: AwakeLogic.Item) async throws {
        let old = items[i.id]; try await write(i); items[i.id] = i; undeleted.removeAll { $0.id == i.id }; wait(for: i)
        await refresh()
        guard let why = refused[i.id] else { return }
        if let old { items[i.id] = old; try await write(old) } else { try await remove(i) }
        await refresh(); throw Failure(.failed, why + " Nothing was started.", fix: "Try again.", retry: "safe")
    }
    private func write(_ i: AwakeLogic.Item) async throws { if i.isRequest { try await store.save(HoldStore.Saved(hold: Self.hold(i), who: i.who, pidStarted: i.pidStarted, boot: i.boot, agentPid: i.agentPid, agentStarted: i.agentStarted, paused: i.paused, display: i.display, runsOut: i.runsOut)) } else { try await awake.save(i) } }
    func remove(_ i: AwakeLogic.Item) async throws { if i.isRequest { try await store.delete(i.id) } else { try await awake.delete(i.id) }; drop(i.id) }
    private func drop(_ id: String) { items[id] = nil; held[id] = nil; exits.removeValue(forKey: id)?.forEach { $0.cancel() } }
    private static func hold(_ i: AwakeLogic.Item) -> Hold { Hold(id: i.id, reason: i.reason, by: i.by, proof: i.proof, pid: i.pid, startedAt: i.startedAt, until: i.until ?? .distantFuture) }

    /// Lets go the moment the process ends, without waiting for the next round.
    private func wait(for i: AwakeLogic.Item) {
        exits.removeValue(forKey: i.id)?.forEach { $0.cancel() }
        exits[i.id] = Set([i.pid, i.agentPid].compactMap { $0 }).map { pid in
            let s = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility)), look: @Sendable () -> Void = { [weak self] in Task { await self?.stir() } }
            s.setEventHandler(handler: look); s.setRegistrationHandler(handler: look); s.resume(); return s      // looked at once more when the watch is in place: it may have ended just before
        }
    }

    // MARK: Keeping things true
    private func load() async {
        guard !loaded else { return }
        do {
            try await store.prepare(); try await awake.prepare()
            let holds = try await store.all(), (sessions, unread) = try await awake.sessions(), p = try await awake.paused(boot: boot), seen = try await awake.changes()
            guard !loaded else { return }   // another caller finished first
            for s in holds { items[s.hold.id] = AwakeLogic.Item(id: s.hold.id, isRequest: true, reason: s.hold.reason, by: s.hold.by, who: s.who, proof: s.hold.proof, person: s.hold.proof == "owner", startedAt: s.hold.startedAt, until: s.hold.until, display: s.display, paused: s.paused, pid: s.hold.pid, pidStarted: s.pidStarted, agentPid: s.agentPid, agentStarted: s.agentStarted, boot: s.boot, runsOut: s.runsOut) }
            for s in sessions { items[s.id] = s; if let f = s.jobFile, let c = s.condition { watch.remember(job: String(c.dropFirst(4)), file: f) } }
            for i in items.values where i.boot == boot { wait(for: i) }
            logic.autoPaused = p.auto; logic.rulesOff = p.rules; logic.hot = p.hot; logic.lowBattery = p.low; keptPause = p; damaged = unread; recent = seen.map(\.shown); loaded = true
            do {
                let saved = try await awake.automatic(boot: boot)
                automatic = !saved.isEmpty
                if automatic { logic.signs.seed(saved, at: clock()) }
            } catch { trouble = "Couldn't read whether work was keeping this Mac awake before. Check Keep awake." }
            do { sleeps = try await awake.sleeps() } catch { sleepProblem = "Couldn't read the sleep record. Nothing else is affected." }
            let news: @Sendable () -> Void = { [weak self] in Task { await self?.stir() } }; reader.changed = news; watch.start(news)
        } catch { trouble = "Saved requests unavailable. Check what’s keeping this Mac awake. (\(error))" }
    }
    /// Reads what matters, decides, and makes the claims with macOS match. Everything from the reading on happens in one step.
    func refresh() async {
        trouble = nil; if known == nil { known = await config.value }; await load()
        var c = await config.value; let timer = c.awakeUntil
        if c.awakeMode == .timed, let timer { c.awakeUntil = facts.end("timer", timer, now: clock(), up: steady()) }
        if c.awakeMode == .timed, (c.awakeUntil ?? .distantPast) <= clock() {
            do { let old = timer; c = try await config.update { if $0.awakeMode == .timed, $0.awakeUntil == old { $0.awakeMode = .auto; $0.awakeUntil = nil } } } catch { trouble = "Timer ended. Couldn’t save Automatic mode. Check Keep awake." ; c.awakeMode = .auto }
        }
        known = c; let now = decide(c); await save(now)
    }
    /// Everything from the reading on, in one step that waits for nobody.
    @discardableResult private func decide(_ c: Config) -> Date {
        // Somebody set the clock: a length of time still lasts as long as it was meant to.
        // Read first, then look at the clock: a slow reading must not make a time that is up look as if it were not.
        let kept = c.awake ?? AwakeKept(), read = reader.read(watch, Set((items.values.compactMap(\.condition) + kept.rules.flatMap(\.when)).compactMap { try? AwakeCondition($0) })), now = clock(), up = steady()
        var world = read; world.power = facts.power(read.power, up: up)
        for (id, i) in items { if let r = i.runsOut, let u = i.until { let real = now.addingTimeInterval(r - up); if abs(real.timeIntervalSince(u)) > 2 { items[id]!.until = real } } else if let u = i.until { items[id]!.until = facts.end(id, u, now: now, up: up) } }
        let list = items.values.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
        self.world = world; logic.clockMoved(now, by: facts.moved(now, up: up))
        last = logic.step(mode: c.awakeMode, timer: c.awakeUntil, kept: kept, items: list, world: world, boot: boot, now: now, up: up, started: ProcessLook.life)
        if last.unchecked, trouble == nil { trouble = "Couldn’t check a job’s process. Its request still has its time limit." }
        take(last.wants, now)
        if !kept.settings.drives.isEmpty || keepsDrives { keepsDrives = !kept.settings.drives.isEmpty; watch.keep(drives: held.isEmpty ? [] : kept.settings.drives) }
        if !tidied, world.drives != nil { tidied = true; if held.isEmpty, !kept.settings.drives.isEmpty { watch.tidy(drives: kept.settings.drives) } }
        // One interruption lasts until everything is held again, so it is one notification.
        let why = last.reasons.contains { $0.state == .limited } ? last.pause?.why : refused.isEmpty ? nil : "refused"
        if let why, interruption != nil { interruption!.why = why } else if why != interruption?.why { interruption = facts.interrupted(why, was: interruption, now: now, up: up) }
        setAlarm(now)
        let gone = last.ended.compactMap { items[$0] }; for i in gone { drop(i.id); undeleted.append(i); ended.append(Self.hold(i)) }
        let mark = Self.mark(last, c, kept, interruption?.id, refused.keys.sorted()); if mark != told { told = mark; for l in listeners.values { l.yield() } }
        return now
    }
    private func save(_ now: Date) async {
        // Only saving is left. A failure here is said, and tried again on the next round. One started again under the same id has replaced the old row.
        for i in undeleted where items[i.id] == nil { do { try await i.isRequest ? store.delete(i.id) : awake.delete(i.id); undeleted.removeAll { $0.id == i.id } } catch { trouble = "Request ended. Couldn’t update the saved list." } }
        let active = held["auto"]?[.system]?.isLive == true
        if loaded, active != automatic {
            do { try await awake.save(work: active ? logic.signs.count(now).all : [], boot: boot); automatic = active }
            catch { trouble = "Work is keeping this Mac awake, but this couldn't be saved. Check Keep awake after a restart." }
        }
        let p = AwakeStore.Paused(auto: logic.autoPaused, rules: logic.rulesOff, boot: boot, hot: logic.hot, low: logic.lowBattery)
        if loaded, p != keptPause { do { try await awake.save(p); keptPause = p } catch { trouble = "Paused, but not saved. After a restart it carries on." } }
    }
    private static func mark(_ o: AwakeLogic.Outcome, _ c: Config, _ k: AwakeKept, _ interruption: String?, _ refused: [String]) -> Int {
        var h = Hasher(); h.combine(interruption); h.combine(refused); h.combine(o.reasons); h.combine(o.rules); h.combine(o.pause?.why); h.combine(c.awakeMode); h.combine(k.settings); h.combine(k.rulesPaused); return h.finalize()
    }
    private func take(_ wants: [AwakeLogic.Want], _ now: Date) {
        refused = [:]; dark = []; extras = []
        let settings = logic.signs.settings, mains = world.power?.mains
        for w in wants {
            let name = label + w.shown
            // An overdue look can extend the after-time. Only the next good look can end it.
            let seconds = w.id == "auto" ? Assertion.longest : min(Assertion.longest, w.until?.timeIntervalSince(now) ?? Assertion.longest)
            var claims = held[w.id] ?? [:]
            for kind in Assertion.Kind.allCases {
                let want = switch kind {
                case .system: true
                case .display: w.display
                case .network: settings.strong && mains != false
                case .disk: settings.disks && mains == true
                }
                guard want, kind == .system || claims[.system] != nil else { claims[kind] = nil; continue }
                if claims[kind]?.serves(seconds, name) == true { continue }
                // Take the replacement before dropping the old one, for every kind.
                do { claims[kind] = try Assertion(reason: name, seconds: seconds, kind: kind, mac: mac) }
                catch {
                    if claims[kind]?.isLive != true { claims[kind] = nil }
                    switch kind {
                    case .system: refused[w.id] = (error as? Failure)?.message ?? error.localizedDescription
                    case .display: dark.insert(w.id)
                    case .network, .disk: extras.insert(kind)
                    }
                }
            }
            held[w.id] = claims.isEmpty ? nil : claims
        }
        let ids = Set(wants.map(\.id)); held = held.filter { ids.contains($0.key) }
    }
    /// Wakes for the next moment something is due: an end time, a schedule, the end of a pause, or a renewal.
    private func setAlarm(_ now: Date) {
        let up = mac.steady(), renew = held.values.flatMap { $0.values.map(\.ends) }.map { $0 - 235 }.filter { $0 > up }.min()
        // A timed claim that already covers the whole request needs no spare.
        // In particular it must not bring forward the renewal of every longer claim.
        var spares: [SpareClaims.One] = [], firstEnd: Double?
        for w in last.wants {
            let until = w.id == "auto" ? nil : w.until.map { up + $0.timeIntervalSince(now) }
            for (kind, claim) in held[w.id] ?? [:] where (until ?? .infinity) > claim.ends + 0.001 {
                spares.append(.init(reason: label + w.shown, kind: kind, until: until))
                firstEnd = min(firstEnd ?? claim.ends, claim.ends)
            }
        }
        spare.looked(spares, ends: firstEnd, now: up)
        // Refused by macOS: asked again soon, and not only with the next round.
        guard let at = [last.next.map { up + $0.timeIntervalSince(now) }, renew, refused.isEmpty ? nil : up + 5].compactMap({ $0 }).min() else { if let alarm { mac.cancel(alarm.id) }; alarm = nil; return }
        if let a = alarm, abs(a.at - at) < 0.05, a.at > up { return }
        if let alarm { mac.cancel(alarm.id) }
        alarm = (at, mac.after(max(0.02, at - up + 0.02)) { [weak self] in self?.atOnce { $0.ring() } })
    }
    private func ring() { alarm = nil; Task { await stir() } }

    // MARK: Sleep
    public func mayRefuseSleep() async -> Bool {
        await turn {
            await refresh()
            guard !last.wants.isEmpty else { return false }
            _ = confirmed(); return true
        }
    }
    public func asleep(lid: Bool, asked: Bool, at: Date) async {
        await turn {
            guard sleeping == nil else { return }
            await load()
            let (power, heat) = watch.sleepReading(), limit = (await config.value.awake ?? AwakeKept()).settings.battery
            let why: AwakeSlept.Why
            // With another display and mains macOS does not sleep for a closed lid, so something else was the reason.
            if lid, !(power?.mains == true && watch.lidNow()?.display == true) { why = .lid }
            else if logic.hot || heat == .serious || heat == .critical { why = .heat }
            else if power?.mains != true, let n = power?.percent, n < 5 || n <= (limit ?? 0) { why = .battery }
            else { why = asked ? .idle : .chosen }
            let mine = mac.read()?.mine
            let active = held.values.contains { claims in claims.values.contains { mine?.contains($0.id) ?? $0.isLive } }
            // A process or a copy that somebody asked us to wait for is work too. A plain timer says nothing about work.
            let jobs = last.reasons.filter { [.active, .limited].contains($0.state) }.compactMap { items[$0.id] }.filter { $0.pid != nil || $0.condition.map { $0.hasPrefix("pid:") || $0.hasPrefix("job:") } == true }.map { AwakeWork(kind: .command, since: $0.startedAt) }
            let row = AwakeSlept(id: UUID().uuidString, at: at, why: why, work: logic.signs.work + jobs, held: active, mains: power?.mains, percent: power?.percent)
            sleeping = row; sleptAt = ProcessInfo.processInfo.systemUptime; await record(row)
        }
    }
    public func awoke(at: Date) async {
        await turn {
            await load()
            logic.signs.woke(at: at, slept: sleeping?.at)
            let row = sleeping; sleeping = nil
            await refresh(); _ = confirmed()
            if var row { row.until = at; row.ran = min(max(0, ProcessInfo.processInfo.systemUptime - sleptAt), max(0, at.timeIntervalSince(row.at))); await record(row) }
        }
    }
    private func record(_ row: AwakeSlept) async {
        sleeps.removeAll { $0.id == row.id }; sleeps.insert(row, at: 0)
        sleeps.sort { $0.at > $1.at }; sleeps = Array(sleeps.prefix(10))
        do { try await awake.save(row); sleepProblem = nil }
        catch { sleepProblem = "Couldn't record a sleep for this Mac. Nothing else is affected." }
    }
    private func risks(_ s: AwakeSettings, _ on: [AwakeReason]) -> [String] {
        var codes: [String] = []
        if world.power?.battery == true, world.power?.mains == false { codes.append(s.battery == nil ? "battery_empty" : "battery") }
        if let lid = world.lid, !lid.disabled {
            if world.power?.mains == false { codes.append("lid_battery") }
            else if world.power?.mains == true, !lid.display { codes.append("lid_mains") }
        }
        codes += ["heat", "sleep_menu", "logout"]
        if s.lowPower { codes.append("low_power") }
        if s.mainsOnly, world.power?.battery == true, world.power?.mains == true { codes.append("unplugged") }
        if on.count == 1, on.first?.id == "auto", logic.signs.count(clock()).quiet { codes.append("quiet") }
        return codes
    }

    // MARK: AwakeService
    /// Waits for no turn: whoever feeds must not stand still because the database does.
    public func feed(_ f: AwakeFeed) async {
        fed = true; let now = clock()
        if let at = f.readAt, at <= now, f.working != nil || !f.work.isEmpty {
            logic.clockMoved(now, by: facts.moved(now, up: steady())); logic.feed(f.working ?? [], readAt: at, work: f.work, complete: f.complete && f.working != nil)
        }
        watch.feed(f)
    }
    func readReport() async -> AwakeReport { await refresh(); let c = await config.value; return await picture(c, confirmed()) }
    public func choices() async -> [AwakeChoice] { await choices(fresh: true) }
    /// A network name or a device may come without a word while no rule waits for one, so no list is kept for longer than a minute.
    public func choices(fresh: Bool) async -> [AwakeChoice] {
        let moved = watch.moved, up = steady()
        if fresh || offers.map({ $0.moved != moved || !(0..<60).contains(up - $0.at) }) != false { offers = (watch.choices().sorted { ($0.kind, $0.title, $0.id) < ($1.kind, $1.title, $1.id) }, moved, up) }
        else { offers!.all = watch.again(offers!.all) }
        let now = clock(), tools = logic.tools(now), known = logic.agentsReadAt.map { (0..<WorkSigns.blind).contains(now.timeIntervalSince($0)) } ?? false
        return ["any", "claude", "codex", "antigravity"].map { t in AwakeChoice(id: "agent:" + t, kind: "agent", title: AwakeLogic.title(.agent(t), AwakeWorld()), now: (t == "any" ? !tools.isEmpty : tools.contains(t)) ? .yes : known ? .no : .unknown) }
            + offers!.all
    }
    public func processes(named q: String) async -> [AwakeChoice] { watch.processes(named: q) }
    public func transfers(in folder: URL) async -> [AwakeChoice] { await watch.transfers(in: folder) }
    public func changes() async -> AsyncStream<Void> {
        let id = UUID(); return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { c in listeners[id] = c; c.onTermination = { [weak self] _ in Task { await self?.forget(id) } } }
    }
    private func forget(_ id: UUID) { listeners[id] = nil }
    func saw(_ c: [AwakeChange]) { recent = c }

    /// What macOS lists. A claim of ours that has gone, after a wake for example, is taken once more and looked for again.
    private func confirmed() -> OtherHolders.Read? {
        guard let r = mac.read() else { return nil }; let ids = Set(r.mine); var lost = false
        for (id, claims) in held {
            for (kind, claim) in claims where !ids.contains(claim.id) { held[id]?[kind] = nil; lost = true }
        }
        guard lost else { return r }
        take(last.wants, clock()); setAlarm(clock())
        guard let checked = mac.read() else { return nil }
        for claims in held.values {
            for (kind, claim) in claims where (kind == .network || kind == .disk) && !checked.mine.contains(claim.id) { extras.insert(kind) }
        }
        return checked
    }
    private var extraProblem: String? {
        var words: [String] = []
        if extras.contains(.network) { words.append("macOS didn't confirm continuing work with the screen off after choosing Sleep. This Mac is still kept awake.") }
        if extras.contains(.disk) { words.append("macOS didn't confirm keeping disks awake. This Mac is still kept awake.") }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }
    private func picture(_ c: Config, _ claims: OtherHolders.Read?) async -> AwakeReport {
        let kept = c.awake ?? AwakeKept(), ids = claims?.mine ?? []
        var reasons = last.reasons
        // A reason counts only when macOS lists our claim for it.
        for n in reasons.indices where reasons[n].state == .active && !(claims != nil && held[reasons[n].id]?[.system].map { ids.contains($0.id) } == true) { reasons[n].state = .unconfirmed }
        for n in reasons.indices where reasons[n].display && reasons[n].state == .active && held[reasons[n].id]?[.display].map({ ids.contains($0.id) }) != true { reasons[n].display = false }
        var rules = last.rules; for n in rules.indices where rules[n].state == .active && reasons.contains(where: { $0.id == rules[n].id && $0.state == .unconfirmed }) { rules[n].state = .unknown }
        let on = reasons.filter { $0.state == .active }, shown = c.awakeMode == .timed ? .auto : c.awakeMode
        var (state, word, until) = AwakeLogic.word(reasons, mode: shown, limited: last.pause != nil, others: claims?.others)
        if !loaded, on.isEmpty, state != .off, state != .other { (state, word, until) = (.unknown, "Unknown", nil) }
        let given = trouble ?? refused.values.sorted().first ?? extraProblem ?? sleepProblem
        let problem: (text: String, code: String)? = claims == nil ? ("Couldn’t ask macOS what keeps this Mac awake. Check again.", "unasked") : reasons.contains { $0.state == .unconfirmed } ? ("macOS did not confirm every request. Try again.", "unconfirmed") : !dark.isEmpty ? ("macOS refused to keep the display on. The Mac itself stays awake.", "display") : nil
        var power = on.isEmpty ? MacPower.idle : .read()
        if let p = world.power {
            power.hasBattery = p.battery; power.onBattery = p.battery && p.mains == false; power.percent = p.percent
        }
        if world.lid?.disabled == true { power.lidSleeps = false }
        let requests = items.count
        var out = AwakeReport(at: Date(), state: state, word: word, until: until, mac: !on.isEmpty, display: on.contains(where: \.display), mode: shown, pause: last.pause, rulesPaused: kept.rulesPaused, reasons: reasons, others: claims?.others, rules: rules, settings: kept.settings,
                           preset: items.values.first(where: \.preset)?.id, hasBattery: power.hasBattery, note: Self.note(mode: c.awakeMode, holds: requests, ours: !on.isEmpty, others: claims.map { OtherHolders.names($0.others) }, power: power, trouble: trouble ?? refused.values.sorted().first, pause: reasons.contains { $0.state == .limited } ? last.pause : nil),
                           problem: given ?? problem?.text, interruption: interruption, changes: recent)
        out.work = logic.signs.report(at: clock()); out.slept = loaded && (sleepProblem == nil || !sleeps.isEmpty) ? sleeps : nil; out.lid = world.lid
        out.screen = AwakeScreen(want: kept.settings.screen, on: out.display, offAfter: watch.screenOffAfter())
        out.risks = on.isEmpty ? [] : risks(kept.settings, on)
        if given == nil { out.problemSaid = problem.map { Said("awake.problem.\($0.code)") } }
        if !kept.settings.drives.isEmpty { out.drives = kept.settings.drives.map(watch.drive) }
        if damaged > 0 { out.note = [out.note, damaged == 1 ? "One saved request could not be read, so it was set aside." : "\(damaged) saved requests could not be read, so they were set aside."].compactMap { $0 }.joined(separator: " ") }
        if given == nil {
            out.noteSaid = Self.noteSaid(mode: c.awakeMode, holds: requests, ours: !on.isEmpty, others: claims?.others.isEmpty, power: power) + (damaged > 0 ? [Said("awake.note.setAside", .count(damaged))] : [])
        }
        if !loaded { out.listRead = false }; return out
    }
    /// The same as `note`, as codes. `others`: nil when macOS did not say, true when no other app holds this Mac awake.
    static func noteSaid(mode: AwakeMode, holds: Int, ours: Bool, others: Bool?, power: MacPower) -> [Said] {
        var out: [Said] = []
        if mode == .off { out.append(holds == 0 ? Said("awake.note.off") : Said("awake.note.offHeld", .count(holds))) }
        if others == nil { out.append(Said("awake.note.othersUnknown")) } else if !ours, others == false { out.append(Said("awake.note.othersOnly")) }
        if ours, let w = power.warningSaid { out.append(w) }
        return out
    }
    static func note(mode: AwakeMode, holds: Int, ours: Bool, others: [String]?, power: MacPower, trouble: String?, pause: AwakePause? = nil) -> String? {
        var parts: [String] = []
        if let trouble { parts.append(trouble) }
        if mode == .off { parts.append(holds == 0 ? "Keep awake is off." : "Keep awake is off, so \(holds == 1 ? "1 hold is" : "\(holds) holds are") listed but not in force.") }
        if let pause { parts.append("Paused: \(pause.word). \(pause.clears)") }
        if others == nil { parts.append("Could not read which other apps keep this Mac awake.") }
        else if !ours, let others, !others.isEmpty { parts.append("Mac Agent Helper is not keeping it awake. Other apps are.") }
        if ours, let w = power.warning { parts.append(w) }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
