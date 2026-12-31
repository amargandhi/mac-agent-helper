import HelperOperations
import Foundation
import HelperCore
import IOKit.ps

/// One beat for every job. Each job is a task of its own, so a stuck service delays only itself.
final class Scheduler: @unchecked Sendable {
    private let hub: Hub, router: Router, history: HistoryIndexing, shared: SharedChatSearching?, copies: CopyStatusReading?, facts: URL, news = MacNews(), lock = NSLock()
    private struct Job {
        let name: String, most: Double, part: StartLog.Part?, body: @Sendable () async -> Standing.End
    }
    private struct Run: Hashable { let job: Int, number: Int }
    private var loops: [Task<Void, Never>] = [], beat = Beat(), work: [Job] = [], record = -1
    private var running: [Run: (at: Standing.Instant, task: Task<Void, Never>)] = [:]
    private var sleeper: Task<Void, Never>?, isHurried = false, hurried = -Double.infinity, stopped = false, watching = false
    private let starts: StartLog?, restart: @Sendable (String) -> Void
    private let hasLink: Bool        // linking through iCloud has its own round, and its states in facts.json
    private var place: OwnPlace, folder: OwnFolder?, pulse: Pulse?, probe: Task<Void, Never>?, lastProbe: Standing.Instant?
    init(hub: Hub, router: Router, services: Services, facts: URL, starts: StartLog? = .current, place: OwnPlace = OwnPlace(), folder: OwnFolder? = HelperLock.own, restart: @escaping @Sendable (String) -> Void = { _ in }) {
        self.place = place; self.folder = folder
        self.hub = hub; self.router = router; self.history = services.history; self.shared = services.shared; self.copies = services.copies; self.facts = facts; self.starts = starts; self.restart = restart; hasLink = services.link != nil
        hub.standing.watch(starts, counts: history is UsageCounting)
    }

    private var nextStops = ContinuousClock.now
    private func readStopsIfDue() async {
        guard let h = history as? any WindowReading, .now >= lock.withLock({ nextStops }), await h.readStops(deadline: 60) else { return }
        lock.withLock { nextStops = .now + .seconds(1800) }
    }
    func start() {
        let hub = hub
        // How old each of these may get is what `reading` and `me` count as live: 75 seconds for the first three, 90 to 150 for the rest.
        every("host", 15, slows: 3, isLook: true) { await hub.refreshHost(); return .well }
        every("agents", 15, slows: 2, isLook: true) { await hub.refreshAgents(); return .well }
        every("drives", 15, slows: 2, isLook: true) { await hub.refreshDrives(); return .well }
        every("network", 30, slows: 2) { await hub.refreshNetwork(); return .well }
        every("tailnet", 60, slows: 3) { await hub.refreshTailnet(); return .well }
        every("condition", 300, slows: 2) { await hub.refreshCondition(); return .well }
        every("awake", 15) { await hub.refreshAwake(tick: true); return .well }
        every("storage", 30) { await hub.refreshStorage(tick: true); return .well }
        every("small", 15) { await hub.refreshConfig(); await hub.refreshSync(); await hub.refreshBackup(); await hub.refreshProxy(); return .well }
        every("peers", 60, slows: 3) { await hub.refreshPeersIfDue(); return .well }
        every("mailbox", 15, after: 20, slows: 3) { await hub.beatMail(); return .well }
        every("setup", 60, slows: 3) { [router] in await router.refreshSetup(); return .well }
        if hasLink { every("link", 60, after: 10) { [router] in await router.linkRound(); return .well } }        // and after a wake or a move: HelperServer.start
        every("accounts", 60, slows: 3) { await hub.refreshAccounts(); return .well }          // the usage service decides when to really ask
        record = every("record", 15, after: 6, most: 120) { [weak self] in await self?.recordFacts(); return .well }
        every("thin", 6 * 3600, after: 300, most: 1800) {
            do { try await hub.thin(); return .well }
            catch { await hub.log("helper", "Old readings could not be thinned: \(error)"); return .unchanged }
        }
        every("sync", 30, after: 25) { [weak self] in await self?.syncIfDue(); return .well }
        every("copies", 60, after: 75) { [weak self] in await self?.copiesIfDue(); return .well }
        every("carry", 60, after: 105) { [weak self] in await self?.carryIfDue(); return .well }
        every("index", 300, after: 60, most: 420) { [weak self] in await self?.indexIfDue() ?? .skipped }
        every("shared", 300, after: 150, slows: 3, most: 300) { [weak self] in await self?.readShared() ?? .skipped }
        every("usage", 300, after: 30, slows: 3, most: 600) { [router, weak self] in
            let end = await router.countUsage(); await self?.readStopsIfDue(); return end
        }
        every("usage-peers", 300, after: 150, slows: 3, most: 1800) { [router] in await router.fetchUsage(); return .well }
        every("changes", 3 * 3600, after: 1500, slows: 3, most: 1800) { [router] in await router.noteChanges(); return .well }
        every("tools", 300, after: 45, slows: 3, most: 400) { [router] in await router.noteTools(); return .well }
        Task(priority: .utility) { [router] in await router.showGitHub() }      // what is known from before this start
        every("github", 3600, after: 600, slows: 3, most: 600) { [router] in await router.lookAtGitHub(); return .well }      // asks once a day at most
        every("icons", 900, after: 40, most: 600) { [router] in await router.fetchIcons(); return .well }
        every("prices", 900, after: 120, slows: 3, most: 600) { [router] in await router.checkPricesIfDue(); await router.checkOutagesIfDue(); return .well }
        every("place", 60) { [weak self] in await self?.lookAtPlace(); return .well }
        every("updates", 60, after: 15, slows: 3, most: 1800) { [router] in await router.updateBeat(); return .well }
        pulse = Pulse()
        news.start { [weak self] in self?.hurry() }
        lock.withLock {
            loops.append(Task(executorPreference: Lanes.work) { [weak self] in
                await hub.onWake { [weak self] in self?.hurry() }
                await hub.onCadenceChange { [weak self] in self?.reschedule() }
                while !Task.isCancelled, let self { await round(); await pause() }
            })
        }
    }
    func stop() {
        pulse?.stop(); news.stop()
        // The next helper goes by this date to know since when nobody was here. The file itself can be up to a minute old.
        utimes(facts.path, nil)
        let all = lock.withLock {
            stopped = true
            let a = loops + running.values.map(\.task) + [sleeper, probe].compactMap { $0 }
            loops = []; running = [:]; return a
        }
        all.forEach { $0.cancel() }
    }

    @discardableResult func every(_ name: String, _ seconds: Double, after: Double = 0, slows: Double = 1, isLook: Bool = false, most: Double? = nil, _ job: @escaping @Sendable () async -> Standing.End) -> Int {
        let part: StartLog.Part? = switch name {
        case "host", "drives", "network", "condition": .readings
        case "agents": .agents
        case "index", "shared", "usage": .chats
        case "accounts": .accounts
        case "peers", "sync", "usage-peers": .macs
        case "storage": .storage
        case "copies": .copies
        case "awake": .awake
        case "setup", "tools", "icons", "prices", "changes", "updates", "github": .extras
        default: nil
        }
        work.append(Job(name: name, most: most ?? max(300, seconds * 10), part: part, body: job))
        return beat.add(seconds, first: Moment.now().all + after, slows: slows, isLook: isLook)
    }
    private var catchingUp = false, changed = false
    private var lastPrices: Int?, lastLimits: Int?
    /// Only with the lock held.
    private func catchUpWithOldChats() {
        guard let h = history as? CatchingUp else { return }
        let readings = RunSurroundings(db: router.ctx.db, mac: hub.macID)
        loops.append(Task(priority: .background) { [weak self, starts] in
            try? await Task.sleep(for: .seconds(40))
            while !Task.isCancelled {
                let share = Self.share()
                if share > 0, await h.backlog()?.isLeft == true, !Task.isCancelled {
                    self?.setCatchingUp(true)
                    let more = if let starts { await starts.during(.chats) { await h.catchUp(readings, share: share, slice: 60) } } else { await h.catchUp(readings, share: share, slice: 60) }
                    self?.setCatchingUp(false)
                    if more { try? await Task.sleep(for: .seconds(1)); continue }
                }
                try? await Task.sleep(for: .seconds(300), tolerance: .seconds(60))
            }
        })
    }
    private func setCatchingUp(_ on: Bool) { lock.withLock { catchingUp = on } }
    /// How much of one core old chats may take. 0: they wait. A busy Mac is no reason: at background rank everything else goes first.
    static func share(battery: Bool, thermal: ProcessInfo.ThermalState, lowPower: Bool, percent: Int? = nil) -> Double {
        if lowPower || thermal == .serious || thermal == .critical || battery && (percent ?? 100) < 30 { return 0 }
        return (battery ? 0.1 : 0.25) / (thermal == .fair ? 2 : 1)
    }
    private static func share() -> Double {
        let info = ProcessInfo.processInfo, power = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        let source = IOPSGetProvidingPowerSourceType(power)?.takeUnretainedValue() as String?
        let parts = (power.flatMap { IOPSCopyPowerSourcesList($0)?.takeRetainedValue() } as? [CFTypeRef] ?? []).compactMap { IOPSGetPowerSourceDescription(power, $0)?.takeUnretainedValue() as? [String: Any] }
        let inside = parts.first { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }
        return share(battery: source == kIOPSBatteryPowerValue, thermal: info.thermalState, lowPower: info.isLowPowerModeEnabled, percent: inside?[kIOPSCurrentCapacityKey] as? Int)
    }
    static func waitToIndex(catchingUp: Bool, backlog: Bool, share: Double) -> Bool {
        catchingUp || backlog && share > 0
    }

    func round(_ now: Standing.Instant = .now) async {
        let late = lock.withLock { () -> [(String, Duration, Task<Void, Never>)] in
            guard !stopped else { return [] }
            if !watching, let h = history as? ChatWatching, starts?.off.contains(.chats) != true {
                watching = true
                if let t = follow("watchChats", priority: .utility, { [starts] in
                    if let starts { await starts.during(.chats) { await h.watchChats() } } else { await h.watchChats() }
                }) { loops.append(t) }
                catchUpWithOldChats()
            }
            return running.compactMap { run, active in
                let i = run.job, j = beat.jobs[i], age = now - active.at
                guard j.isRunning, j.run == run.number, age > .seconds(work[i].most) else { return nil }
                beat.leave(i)
                hub.standing.ended(work[i].name, .timeout, left: beat.jobs[i].left, now: now)
                return (work[i].name, age, active.task)
            }
        }
        for (name, age, task) in late {
            task.cancel()
            FileHandle.standardError.write(Data("\(Date().ISO8601Format()) \(name) \(age.components.seconds)s\n".utf8))
        }
        // Several messages come at once when a drive is connected.
        if lock.withLock({ isHurried }) { let last = lock.withLock { hurried }; try? await Task.sleep(for: .seconds(max(0.3, last + 3 - Moment.now().all)), tolerance: .milliseconds(200)); lock.withLock { hurried = Moment.now().all } }
        lock.withLock { changed = false }
        let heavy = await Self.isHeavy(hub), slow = await hub.slower(), config = await hub.currentConfig()
        let resting = await hub.isResting() && router.waits.isEmpty
        let began = max(now, SuspendingClock.now), start = Date()
        let (looks, last, sampled) = lock.withLock { () -> ([Task<Void, Never>], Bool, Bool) in
            guard !stopped else { return ([], false, false) }
            let time = Moment.now().all
            for i in work.indices {
                let name = work[i].name
                if let interval = Self.cadence(name, config, slow: heavy || slow) { beat.interval(i, interval) }
                if name == "accounts" {
                    if let lastLimits, config.usageMinutes < lastLimits { beat.reconsider(i, time) }
                    lastLimits = config.usageMinutes
                }
                if name == "prices" {
                    let days = config.interval(.prices)
                    if let lastPrices, days < lastPrices { beat.reconsider(i, time) }
                    lastPrices = days
                }
            }
            if isHurried { beat.hurry(time) }
            let due = beat.due(time, heavy: heavy, resting: resting); isHurried = false
            let looks = due.filter { $0 != record }.compactMap { i -> Task<Void, Never>? in
                let t = begin(i, began); return beat.jobs[i].isLook ? t : nil
            }
            return (looks, due.contains(record), due.contains { work[$0].name == "host" })
        }
        if !looks.isEmpty { _ = try? await within(12, on: Lanes.work) { for t in looks { await t.value } } }
        if Task.isCancelled { return }
        if sampled { await hub.recordLook(since: start) }
        lock.withLock {
            guard !stopped else { return }
            if last { _ = begin(record, .now) }
            guard let pulse else { return }
            pulse.push()
            let finished = SuspendingClock.now
            guard probe == nil, lastProbe.map({ finished - $0 >= .seconds(60) }) ?? true else { return }
            lastProbe = finished
            probe = Task(executorPreference: Lanes.answer) { [weak self, hub, db = router.ctx.db] in
                defer { self?.finishProbe() }
                _ = await hub.isResting()
                do { try await db.run("SELECT 1"); pulse.push(answered: true) }
                catch { FileHandle.standardError.write(Data("pulse.query.failed\n".utf8)) }
            }
        }
    }
    /// What a Mac knows of another one's tokens is as old as that Mac's last count and its own last question together. At the automatic pace both stay inside
    /// `UsageCoverage.Mac.delay`, also when both Macs are slowed. A longer pace is the owner's own choice.
    static let slowTokens = 510
    /// Bound slowing by the freshness windows for load, peers and token counts.
    static func cadence(_ job: String, _ c: Config, slow: Bool) -> Double? {
        let factor = slow ? 3 : 1
        switch job {
        case "host", "agents", "drives":
            return Double(min(57, c.interval(.local) * (slow && job != "host" ? 2 : factor)))
        case "network": return Double(min(60, max(30, c.interval(.local)) * (slow ? 2 : 1)))
        case "peers": return Double(min(180, c.interval(.peers) * factor))
        case "usage", "usage-peers": let pace = c.interval(.chats); return Double(min(pace <= RefreshKind.chats.automatic ? slowTokens : 900, pace * factor))
        case "tools": return Double(c.interval(.versions) * factor)
        case "accounts": return Double(60 * factor)    // UsageKit applies usageMinutes and provider back-off
        case "prices": return Double(900 * factor)     // PriceLists applies the selected days
        default: return nil
        }
    }
    private func reschedule() { lock.withLock { changed = true; sleeper?.cancel() } }
    private func finishProbe() { lock.withLock { probe = nil } }
    private func pause() async {
        let resting = await hub.isResting(), quiet = resting && router.waits.isEmpty
        let sleep = lock.withLock { () -> Task<Void, Never>? in
            guard !stopped, !isHurried, !changed else { return nil }; let p = beat.pause(Moment.now().all, resting: quiet)
            let t = Task(executorPreference: Lanes.work) { _ = try? await Task.sleep(for: .seconds(p.seconds), tolerance: .seconds(p.slack), clock: .continuous) }; sleeper = t; return t
        }
        await withTaskCancellationHandler { await sleep?.value } onCancel: { sleep?.cancel() }
    }
    private func begin(_ i: Int, _ now: Standing.Instant) -> Task<Void, Never> {
        let job = work[i], run = Run(job: i, number: beat.jobs[i].run)
        let t = Task(executorPreference: Lanes.work, priority: beat.jobs[i].isLook ? nil : .utility) { [weak self, starts] in
            let result: Standing.End
            if let part = job.part, let starts {
                result = starts.off.contains(part) ? .skipped : await starts.during(part, job.body)
            } else { result = await job.body() }
            self?.end(run, result)
        }
        running[run] = (now, t); return t
    }
    private func end(_ run: Run, _ result: Standing.End) {
        lock.withLock {
            guard let active = running.removeValue(forKey: run) else { return }
            let i = run.job, j = beat.jobs[i], current = j.isRunning && j.run == run.number
            if current { beat.ended(i) } else { beat.returned(i) }
            let end: Standing.End = SuspendingClock.now - active.at > .seconds(work[i].most) ? .timeout : result
            hub.standing.ended(work[i].name, current ? end : .skipped, left: beat.jobs[i].left)
        }
    }
    /// Something happened, or somebody asks: the looks are made now, and the beat goes on from there.
    func hurry() { lock.withLock { beat.hurry(Moment.now().all); isHurried = true; sleeper?.cancel() } }
    static func isHeavy(_ hub: Hub) async -> Bool { let h = await hub.host; return h.fresh(75) && h.value?.loadIsHeavy == true }      // an old reading holds up nothing. By the load alone, sooner than the Mac is called overloaded: the app's own work is the first to wait

    /// When this job could first have been done with this place. Kept, so a restart does not start the wait again.
    private func since(_ job: String, _ place: [String]) async -> Date? {
        let db = router.ctx.db, k = "due.\(job)", mark = Text.shortHash(place.joined(separator: "\n")), now = Date().timeIntervalSince1970
        if let p = try? await db.get(k)?.split(separator: " "), p.count == 2, p[0] == mark, let t = Double(p[1]), t <= now { return Date(timeIntervalSince1970: t) }
        do { try await db.set(k, "\(mark) \(now)") } catch { return nil }; return Date(timeIntervalSince1970: now)
    }
    private var lastSyncTry: Date?, lastIndex: Date?, lastCopyTry: Date?, lastCopyLook: Date?, lastCarryTry: Date?, lastCarryLook: Date?

    /// The look, facts.json and the icon share one picture of the beat, and what stands still is part of it. So that is noted first.
    func recordFacts() async {
        await noteCount()
        await hub.beat()
        guard !Task.isCancelled else { return }
        await Self.writeFacts(await hub.pictureOfBeat(), links: await router.linkFacts(), to: facts, clean: Router.shownToAgents(await router.ctx.config.value.hiddenProviders)); hub.beatEnd.say()
        await restartIfNeeded()
    }
    /// How far the tokens are counted is only said while the count stands still. In an ordinary beat nobody asks for it.
    private func noteCount() async {
        guard history is UsageCounting, hub.standing.needsCoverage() else { return }
        do {
            let saved = try await router.ctx.db.get("usage_coverage")
            let coverage = try saved.map { try Wire.decoder().decode(UsageCoverage.Mac.self, from: Data($0.utf8)) }
            hub.standing.counted(to: coverage?.to)
        } catch { hub.standing.counted(to: nil); FileHandle.standardError.write(Data("usage.coverage.failed\n".utf8)) }
    }

    func restartIfNeeded(_ now: Standing.Instant = .now, at date: Date = Date()) async {
        await hub.standing.restartIfNeeded(now, at: date, db: router.ctx.db, safe: { [self] in
            guard !Task.isCancelled, await hub.canRestart(), await !router.moves.busy else { return false }
            // Thinning also makes a copy of the database.
            guard lock.withLock({ !stopped && !running.keys.contains { work[$0.job].name == "thin" } }) else { return false }
            if let copies {
                let state = await copies.status()
                // When the copy engine cannot initialise, its empty report is not evidence of idleness.
                guard !(state.kinds.isEmpty && state.problems.contains { $0.id == "counts" }),
                      state.move == nil, state.progress == nil,
                      state.job?.state != "running", state.job?.state != "accepted" else { return false }
            }
            guard await !router.moves.busy, await hub.canRestart() else { return false }
            return lock.withLock { !stopped && !running.keys.contains { work[$0.job].name == "thin" } }
        }, restart: restart)
    }

    /// The ordinary end puts back everything this helper holds, once nothing is being moved. macOS starts the program that is in its place now, if there is one.
    func lookAtPlace() async {
        let seen = lock.withLock { place }.ask()        // every round and a change of the settings need the lock, so it is not held while a drive is asked
        let inside = lock.withLock { folder }?.ask() ?? .unknown
        let (now, lost) = lock.withLock { (place.note(seen), folder?.note(inside) ?? false) }
        guard now != .same || lost, await !hub.isCopying(), await !router.moves.busy else { return }
        restart(now == .gone ? "app.gone" : now == .same ? "folder.gone" : "app.replaced")
    }

    private func copiesIfDue() async {
        let (last, look) = lock.withLock { (lastCopyTry, lastCopyLook) }
        let r = await router.copyIfDue(lastTry: last, lastLook: look)
        lock.withLock {
            guard !Task.isCancelled else { return }
            if r.tried { lastCopyTry = Date() }; if r.looked { lastCopyLook = Date() }
        }
    }

    private func carryIfDue() async {
        let (last, look) = lock.withLock { (lastCarryTry, lastCarryLook) }, r = await router.carryIfDue(lastTry: last, lastLook: look)
        lock.withLock { guard !Task.isCancelled else { return }; if r.tried { lastCarryTry = Date() }; if r.looked { lastCarryLook = Date() } }
    }

    private func syncIfDue() async {
        let c = await hub.currentConfig(); guard c.syncEnabled, !c.peers.isEmpty || c.libraryRootID != nil, await !router.moves.busy else { return }   // not while files are being moved
        let started = await hub.sync.value?.lastStarted
        let ended = await hub.workEnded
        let heavy = await Self.isHeavy(hub)
        let first = await since("sync", [c.libraryRootID ?? ""] + c.peers.map(\.id))
        guard SyncSchedule.shouldRun(started: started, tried: lock.withLock { lastSyncTry }, workEnded: ended,
                                     every: Double(c.syncMinutes) * 60, heavy: heavy, since: first) else { return }
        guard !Task.isCancelled else { return }
        lock.withLock { lastSyncTry = Date() }; let r = router; Task(executorPreference: Lanes.work) { await r.runSync(force: false) }
    }
    /// Hourly when quiet; the first pass repeats until every chat was looked at. What changes in between is read by itself. It works about a twentieth of the time, so a long
    /// pass is light, and what it has read is kept: after a restart only sizes and dates are compared.
    @discardableResult func indexIfDue() async -> Standing.End {
        let quiet = await hub.host.value?.busyWord == "quiet", since = lock.withLock { lastIndex }.map { Date().timeIntervalSince($0) }.flatMap { $0 < 0 ? nil : $0 } ?? .infinity
        guard since >= 3600, quiet || since >= 4 * 3600 else { return .skipped }
        // The first look goes ahead on a busy Mac too, unless its memory is short: until it is through, every answer from the chats is called partial. It works at background rank, and little of the time.
        if await Self.isHeavy(hub) { let isShort = await hub.host.value?.memoryPressure == "critical"; if since < .infinity || isShort { return .skipped } }
        let h = history, share = Self.share()
        let backlog = share > 0 ? await (h as? CatchingUp)?.backlog()?.isLeft == true : false
        if Self.waitToIndex(catchingUp: lock.withLock({ catchingUp }), backlog: backlog, share: share) { return .skipped }
        do {
            let n = try await within(280, on: Lanes.work) { await h.index(deadline: 240) }
            let done = await (h as? PastSearching)?.passDone() == true, seen = await (h as? PastSearching)?.everyChatSeen() != false      // 0 can also mean that nothing could be saved
            lock.withLock {
                guard !Task.isCancelled else { return }
                if n == 0 && seen || done || lastIndex != nil { lastIndex = Date() } else { passes += 1; if passes >= 200 { lastIndex = Date() } }
            }
            return .well
        } catch {
            await hub.log("helper", "The history index did not finish in time.")
            return .timeout
        }
    }
    private var passes = 0
    /// The shared chats of the other Macs, so that they can be found while one is away. What may no longer be searched goes, however busy this Mac is.
    func readShared() async -> Standing.End {
        guard let shared else { return .unchanged }
        if await Self.isHeavy(hub) { await shared.settle(); return .skipped }
        await shared.index(deadline: 120); return .well
    }
}

extension Scheduler {
    /// facts.json with `links` beside the fleet: linking through iCloud in states and counts. See Router.linkFacts.
    /// `d` is one JSON object as `Wire.encoder()` writes it. Something that cannot be read stays as it was.
    static func withLinks(_ d: Data, _ links: JSONValue?) -> Data {
        guard let links, let last = d.lastIndex(of: 125), let add = try? Wire.encoder().encode(links) else { return d }
        let isEmpty = d[d.startIndex..<last].last(where: { ![32, 10, 13, 9].contains($0) }) == 123
        var out = Data(d[d.startIndex..<last]); out.append(contentsOf: Array((isEmpty ? "\"links\":" : ",\"links\":").utf8)); out.append(add); out.append(contentsOf: d[last...]); return out
    }
}
