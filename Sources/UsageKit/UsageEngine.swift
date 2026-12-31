import Foundation
import HelperCore

/// Every AI account seen on this Mac, and how much of its limits is used.
public actor UsageEngine: UsageService, LimitWatching, LimitWatchUse {
    private let context: HelperContext
    private let store: UsageStore
    private let makeProbes: @Sendable (Config) -> (probes: [any UsageProbe], samples: String?)
    private let clock: @Sendable () -> Date, pause: @Sendable (TimeInterval) async -> Void
    private static let sleep: @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0), tolerance: .seconds(min(5, $0 / 5))) }
    private var ready = false
    private var running: (id: UUID, fresh: Bool, task: Task<Void, Never>)?
    private var places: [String: Place] = [:]       // by probe slot
    // The last regular or targeted pass for each place, independent of sign-in discovery.
    private var checkedThrough: [String: Date] = [:]
    private var alarm: (at: Date, task: Task<Void, Never>)?       // the next reset that is due before the next beat
    private var calledAt: Date?, wokeAt: Date?, again: [String: Date] = [:]       // when to try a place once more whose first check after a sleep failed: the network can be a moment late
    private var checkedAt: Date?, told: (@Sendable () async -> Void)?
    private var storageProblem: String?            // about the notes of who was signed in where
    private var quiet: Set<String> = []            // accounts nobody used since their last reading: asked once an hour, and not overdue before
    private struct PeerKey: Hashable {
        let provider: Provider, id: String, native: String?
    }
    private struct PeerLimits {
        let at: Date, windows: [LimitWindow], forecasts: [Forecast]
        let permissionAt: Date?, allowed: Bool?, paid: Bool?
    }
    private var elsewhere: [PeerKey: PeerLimits] = [:]
    private var readThere: [PeerKey: Date] = [:]        // when a Mac that answers and is signed in to the account read it last
    /// Another Mac was told to leave an account alone. It holds here once, for the wait first heard: that Mac can go on being refused while this one would be answered.
    private struct Hold { let since: Date; var until: Date, heard: Date }
    private var refusedThere: [PeerKey: [String: Hold]] = [:]       // by the Mac that was told
    private var hasNews = false                         // the check that runs asked a program or changed something that `list` shows
    private var watchedUntil: Date?, watcher: Task<Void, Never>?
    private var answering: Set<PeerKey> = []
    /// Accounts whose last answer could not be saved.
    private var unsaved: [String: String] = [:] {
        didSet {
            if oldValue.isEmpty != unsaved.isEmpty { context.db.saving.set(.accountLimits, failed: !unsaved.isEmpty) }
        }
    }
    private var tried: [String: AccountRow] = [:]  // when they were asked, and how long the provider said to wait
    private var pending: [String: (who: Identity, limits: LimitsResult, at: Date)] = [:]      // and what it said, until it can be saved
    private var lastSure: [String: Date] = [:]      // when the account in a place was last confirmed, by probe slot
    /// What was counted since they were read, for the accounts signed in here. Looked up again only when a request, a stop or a reading is new.
    private var used: [String: WorkSince] = [:], usedFor = "", sizes: [String: Double] = [:], tables = WorkSince.Tables()
    private var askedBetween: [String: Date] = [:]  // the last look before its time, by probe slot
    private var lastUsed: (newest: Double, by: [String: Date])?
    private var lookedUntil: Date?, wanted: Set<String> = [], minutes = 15
    private let between: Bool                       // false only in the days of the tests: the rule without looks between two ordinary checks, to compare

    /// What was last found at one sign-in place.
    private struct Place { var provider: Provider; var account: String?; var note: String?; var show = false; var sure = true
        var said: String?                            // the id made from what the tool said, which two accounts can share
        var mark: String?; var at = Date.distantPast; var tries = 0     // the probe's mark when it last answered, when that was, and how often in a row it could not say
        var doubt = false                            // the sign-in changed and nothing has said since which account it is now
        var since: Date?                             // confirmed as this account, with this mark, ever since
        var now: @Sendable () -> String? = { nil }   // the mark as it is this moment
        var local: AccountRow? }                     // figures of a tool that does not say whose they are. Never saved, so they end with the helper

    private let allowanceCache = AllowanceCache()
    private let allowanceReader: AllowanceReader?
    public func allowances(fresh: Bool) async -> [ProviderAllowance] {
        guard let reader = allowanceReader else { return [] }
        let now = clock(), minutes = await context.config.value.usageMinutes
        return await allowanceCache.read(fresh: fresh, now: now, minutes: minutes) { await reader.read(now: now) }
    }

    public init(_ context: HelperContext) {
        allowanceReader = .local
        self.context = context; store = UsageStore(db: context.db); makeProbes = Self.realProbes; clock = { Date() }; pause = Self.sleep; between = true
    }

    init(_ context: HelperContext, probes: @escaping @Sendable (Config) -> [any UsageProbe], clock: @escaping @Sendable () -> Date, pause: (@Sendable (TimeInterval) async -> Void)? = nil, between: Bool = true) {
        allowanceReader = nil
        self.context = context; self.between = between; store = UsageStore(db: context.db); makeProbes = { (probes($0), nil) }; self.clock = clock; self.pause = pause ?? Self.sleep
    }

    private static let realProbes: @Sendable (Config) -> (probes: [any UsageProbe], samples: String?) = { c in
        let folders = SignInFolders(extraClaude: c.extraClaudeConfigDirs)
        let probes = ProviderProbes.probes(folders, c)
        return (probes, folders.samples)
    }

    // MARK: UsageService

    /// Answers at once from the last readings and checks in the background. The first call, and `fresh`, wait for the check, within reason.
    public func accounts(fresh: Bool) async -> [AccountUsage] {
        let first = checkedAt == nil
        let now = clock(), old = checkedAt.map { now.timeIntervalSince($0) } ?? .infinity
        called(now)
        var waiting = false
        if fresh || running != nil || old >= Self.lookEvery || old < 0 {
            let task = start(fresh: fresh)
            if fresh || first { await Self.wait(for: task, upTo: fresh ? 30 : 8) }
            waiting = fresh && running?.task == task
        }
        // What Codex wrote into its chats can answer without a program, so it is looked at before anything is started.
        await takeSeen(); startSoon(lookAgain.union(again.filter { $0.value <= now }.keys))
        let out = await list()
        await lookAtUse(seenRows)
        if running == nil { checkDue(seenRows) }
        // A timed-out check must not restore an older figure as live after the caller has stopped waiting.
        guard waiting else { return out }
        return out.map { account in
            guard account.limits.state == .live, (account.limits.at ?? .distantPast) < now else { return account }
            var old = account
            old.limits.state = .lastKnown
            old.limits.why = "The provider has not answered the latest check yet."
            old.forecasts = []
            return old
        }
    }

    /// The helper calls every few minutes at the latest. After a longer silence the Mac slept.
    private func called(_ now: Date) { if let calledAt, now.timeIntervalSince(calledAt) > 600 { wokeAt = now }; calledAt = now }

    /// Reuses the helper's own beat. A reset must not wait for the five-minute sign-in scan, start another account's program, or move the regular check back.
    private func checkDue(_ all: [AccountRow]) {
        let now = clock(), known = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        var due = Set<String>(), next: Date?
        for (slot, place) in places where place.sure || place.local != nil {
            guard let a = place.local ?? place.account.flatMap({ known[$0] }), let read = a.readAt else { continue }
            if isWatched(now), unsaved[a.id] == nil, let asked = a.askedAt, now.timeIntervalSince(asked) >= Schedule.watched(a.provider),
               checkedThrough[slot].map({ !(0..<Schedule.shortest / 2).contains(now.timeIntervalSince($0)) }) ?? true { due.insert(slot) }
            if isBehind(a, place, mark: place.provider == .claude ? place.now() : nil, now), askedBetween[slot].map({ !(0..<Schedule.watched(a.provider) - 10).contains(now.timeIntervalSince($0)) }) ?? true { askedBetween[slot] = now; due.insert(slot) }
            if Schedule.isLate(a, now: now), minutes <= 15, unsaved[a.id] == nil, a.failures == 0, a.notBefore == nil, held(a, now) == nil, (used[a.id]?.asked ?? 0) < Schedule.most(every: minutes), let asked = a.askedAt {
                let isAtWork = used[a.id]?.last.map { now.timeIntervalSince($0) <= WorkSince.still } == true, wait = isWatched(now) || isLooked(now) ? Schedule.watched(a.provider) : isAtWork ? Schedule.active : nil
                if let wait, now.timeIntervalSince(asked) >= wait, checkedThrough[slot].map({ !(0..<Schedule.shortest / 2).contains(now.timeIntervalSince($0)) }) ?? true { due.insert(slot) }
            }
            let later = isLater(a)
            for w in a.windows {
                guard let reset = w.resetsAt, read < reset + Schedule.shortest else { continue }
                let at = max(read, reset) + Schedule.shortest + (later ? Schedule.turn : 0)
                if now < at { next = min(next ?? at, at) } else if (checkedThrough[slot] ?? .distantPast) < at { due.insert(slot) }
            }
        }
        startSoon(due)
        ring(at: next, now)
    }
    /// A look the helper starts by itself for some places. Whatever wants it, one place gets no more than one in two seconds: what is left waits for the next beat.
    /// Nothing should ever want it sooner, so that is written to the log, once an hour at most.
    private func startSoon(_ slots: Set<String>) {
        guard running == nil, !slots.isEmpty else { return }
        let now = clock(), early = slots.filter { checkedThrough[$0].map { (0..<Self.floor).contains(now.timeIntervalSince($0)) } ?? false }
        if !early.isEmpty {
            heldBack += 1
            if saidHeldBack.map({ !(0..<3600).contains(now.timeIntervalSince($0)) }) ?? true {
                saidHeldBack = now; FileHandle.standardError.write(Data("Limits: a second look at \(early.sorted().joined(separator: ", ")) within \(Int(Self.floor)) s was held back.\n".utf8))
            }
        }
        let rest = slots.subtracting(early); if !rest.isEmpty { _ = start(fresh: false, only: rest) }
    }
    static let floor: TimeInterval = 2
    private(set) var heldBack = 0; private var saidHeldBack: Date?
    /// One wait for each reset, and only for one that would pass before the next beat. So a reset is looked at a minute after it, not up to a beat later.
    private func ring(at next: Date?, _ now: Date) {
        guard let next, next.timeIntervalSince(now) <= Self.beat else { alarm?.task.cancel(); alarm = nil; return }
        guard alarm?.at != next else { return }
        alarm?.task.cancel(); let wait = next.timeIntervalSince(now) + 0.5, pause = pause
        alarm = (next, Task { [weak self] in await pause(wait); if !Task.isCancelled { await self?.rang(next) } })
    }
    private func rang(_ at: Date) async {
        guard alarm?.at == at else { return }
        alarm = nil; called(clock())
        // A chat can settle the reset without a provider request. It is then the only
        // source that can wake the menu and tell the other Macs about the new window.
        if await takeSeen(), let told { Task { await told() } }
        if running == nil, let all = try? await rows() { checkDue(all) }
    }
    /// The longest from one call of the helper to the next.
    static let beat: TimeInterval = 200
    private func isLater(_ a: AccountRow) -> Bool { readThere[key(a)].map { $0 > a.readAt ?? .distantPast } ?? false }
    private func key(_ a: AccountRow) -> PeerKey { PeerKey(provider: a.provider, id: a.id, native: a.native) }

    // MARK: Used since it was read

    /// On every beat, and before a check. While nothing is new this asks for the newest request and the newest stop, and no more.
    private func lookAtUse(_ all: [AccountRow]) async {
        guard between else { return }
        let now = clock(), here = Set(places.values.filter { $0.sure && !$0.doubt }.compactMap(\.account))
        // A chat gives newer figures every few seconds. Nothing would be asked again before three minutes are over, so nothing is looked up for them.
        let mine = all.compactMap { a -> (row: AccountRow, read: Date)? in
            guard here.contains(a.id), let own = a.readAt, a.failures == 0 else { return nil }
            let read = max(own, newerPeer(a, now: now, forCheck: true)?.at ?? own)
            return a.source == SeenLimits.source && (0..<170).contains(now.timeIntervalSince(read)) ? nil : (a, read)
        }
        guard !mine.isEmpty, let newest = await newestUse(now) else { used = [:]; usedFor = ""; return }
        let key = "\(newest) " + mine.map { "\($0.row.id) \($0.read.timeIntervalSince1970) \($0.row.askedAt?.timeIntervalSince1970 ?? 0)" }.joined(separator: " ")
        guard key != usedFor else { return }
        let t = tables
        guard var found = try? await context.db.reading({ db in try mine.map { ($0.row.id, try WorkSince.of($0.row, read: $0.read, unnamed: true, t, now: now, db)) } }) else { used = [:]; usedFor = ""; return }
        for i in found.indices { if let size = found[i].1.size { sizes[found[i].0] = size } else { found[i].1.size = sizes[found[i].0] } }
        used = Dictionary(found, uniquingKeysWith: { a, _ in a }); usedFor = key
    }
    private func newestUse(_ now: Date) async -> [Double?]? {
        if !tables.requests || !tables.stops { tables = (try? await WorkSince.tables(context.db)) ?? tables }
        guard tables.requests else { return nil }
        return try? await WorkSince.newest(tables, now: now, context.db)
    }
    /// Whether enough was used since the last look to look again now. `mark`: what the sign-in's file says at this moment, where a changed one would start a program for the name alone.
    private func isBehind(_ a: AccountRow, _ place: Place?, mark: String?, _ now: Date) -> Bool {
        // An answer that could not be saved leaves the time of the one before. Then only the ordinary round asks, until one is saved.
        guard between, unsaved[a.id] == nil, let w = used[a.id], held(a, now) == nil else { return false }
        let isNamed = place.map { p in p.provider == .claude && p.mark != nil && mark != nil && p.mark != mark } ?? false
        return Schedule.isBehind(a, w, every: minutes, now: isLater(a) ? now - Schedule.turn : now, named: isNamed, looked: isWatched(now) || isLooked(now))
    }
    private func isLooked(_ now: Date) -> Bool { lookedUntil.map { now < $0 } ?? false }
    /// While a screen is open, what Codex wrote into its chats is taken over within ten seconds and not at the next beat. It starts no program.
    public func looked() async {
        let now = clock(); lookedUntil = now + 90
        guard seenAt.map({ !(0..<Self.watchEvery).contains(now.timeIntervalSince($0)) }) ?? true else { return }
        seenAt = now; if await takeSeen(), let told { Task { await told() } }
    }
    private var seenAt: Date?
    /// The newest request of each account in the last two hours. Asked for again only when there is a newer one.
    public func lastUse() async -> [String: Date] {
        let now = clock()
        guard let newest = await newestUse(now)?.first ?? nil else { return [:] }
        if let lastUsed, lastUsed.newest == newest { return lastUsed.by }
        guard let found = try? await context.db.run("""
            SELECT n.text id, max(r.at) at FROM usage_request r INDEXED BY usage_request_at JOIN usage_name n ON n.id=r.account WHERE r.at>? AND r.at<=? AND r.account<>0 GROUP BY r.account
            """, [.real(now.timeIntervalSince1970 - 7200), .real(now.timeIntervalSince1970)]) else { return [:] }
        var by = Dictionary(found.compactMap { r in r["id"]?.string.flatMap { id in r["at"]?.double.map { (id, Date(timeIntervalSince1970: $0)) } } }, uniquingKeysWith: max)
        // The counter can know an account by the name it had, or by the provider's own id.
        for a in seenRows { if let at = [a.said, a.native.map { "\(a.provider.rawValue)/\($0)" }].compactMap({ $0.flatMap { by[$0] } }).max() { by[a.id] = max(at, by[a.id] ?? at) } }
        lastUsed = (newest, by); return by
    }
    /// Asked by somebody who wants figures of now. The provider's waits, the turns between Macs and what the setting stands for in 24 hours hold, and an account nobody used since its reading is left alone, unless one of its limits was reset by now.
    public func askUsed() async -> Bool {
        let now = clock()
        // Count work against the reading we are about to show. A chat may already have answered the question.
        let changed = await takeSeen()
        guard let all = try? await rows() else { return false }
        await lookAtUse(all)
        let known = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        let eligible = places.filter { _, p in
            guard p.sure, let a = p.account.flatMap({ known[$0] }), unsaved[a.id] == nil, let w = used[a.id], held(a, now) == nil else { return false }
            // What it says is over, and the provider may have been late when it was asked. A minute between two questions is enough then.
            if a.failures == 0, a.refusals == 0, a.windows.contains(where: { $0.resetPassed(at: now) }) { return Schedule.due(a, fresh: true, every: minutes, now: now) }
            guard Schedule.isUsed(a, w, now: now) else { return false }
            return now.timeIntervalSince(max(a.askedAt ?? .distantPast, w.read)) >= Self.askedFor && Schedule.due(a, fresh: true, every: minutes, now: now)
        }.compactMapValues(\.account)
        // An unused account costs no allowance lookup. A change of sign-in during the lookup
        // cannot transfer a request for the old account to a new one.
        var slots = Set<String>()
        if !eligible.isEmpty {
            let ids = Set(eligible.values)
            do {
                let full = try await WorkSince.atAllowance(all.filter { ids.contains($0.id) }, every: minutes, now: now, context.db)
                for (slot, id) in eligible where !full.contains(id) && places[slot]?.account == id && places[slot]?.sure == true { slots.insert(slot) }
            } catch { storageProblem = "The daily limit on checks could not be read: \(error)" }
        }
        guard !slots.isEmpty else {
            // The caller refreshes the list itself only when a provider was asked.
            if changed, let told { await told() }
            return false
        }
        wanted.formUnion(slots); let before = running?.task
        let task = Task { await before?.value; await self.askWanted() }
        await Self.wait(for: task, upTo: 20); return true         // the command itself waits 45 s
    }
    /// Two who ask at the same time share one check. Another one that has begun meanwhile comes first.
    private func askWanted() async { for _ in 0..<3 where !wanted.isEmpty { await start(fresh: false, only: wanted).value }; wanted = [] }
    static let askedFor: TimeInterval = 180

    // MARK: Watching
    private func isWatched(_ now: Date) -> Bool { watchedUntil.map { now < $0 } ?? false }
    public func watch(until: Date) {
        guard until > clock() else { watchedUntil = nil; watcher?.cancel(); watcher = nil; return }
        watchedUntil = until; guard watcher == nil else { return }
        let pause = pause
        watcher = Task { [weak self] in while !Task.isCancelled { await pause(Self.watchEvery); guard await self?.lookWhileWatched() == true else { return } } }
    }
    static let watchEvery: TimeInterval = 10
    private func lookWhileWatched() async -> Bool {
        guard isWatched(clock()) else { watchedUntil = nil; watcher = nil; return false }
        if await takeSeen(), let told { await told() }
        return true
    }

    public func heard(_ macs: [MacSnapshot]) async {
        let now = clock()
        // A Mac that goes away no longer spares a check, but its last reading must not roll back to an older one.
        answering.removeAll(keepingCapacity: true); readThere.removeAll(keepingCapacity: true)
        refusedThere = refusedThere.compactMapValues { let kept = $0.filter { now < $0.value.until || now.timeIntervalSince($0.value.heard) < 86400 }; return kept.isEmpty ? nil : kept }
        elsewhere = elsewhere.filter { (0..<Schedule.sureEvery).contains(now.timeIntervalSince($0.value.at)) }
        var changed = false
        for mac in macs where mac.state == .live {
            for a in mac.accounts {
                noteTurn(a, of: mac.id, now)
                guard a.limits.source != "peer", a.limits.state == .live, a.limits.why == nil,
                      a.provider != .codex || a.native != nil, !a.id.contains("/unnamed-"),
                      let at = a.limits.at, (0..<Schedule.sureEvery).contains(now.timeIntervalSince(at)),
                      let windows = a.limits.value, windows.contains(where: { $0.usedPercent != nil && $0.isCurrent(at: now) }),
                      !windows.contains(where: { $0.resetPassed(at: now) }) else { continue }
                let key = PeerKey(provider: a.provider, id: a.id, native: a.native)
                if let previous = elsewhere[key]?.at, previous >= at {
                    if previous == at { answering.insert(key) }
                    continue
                }
                elsewhere[key] = PeerLimits(at: at, windows: windows, forecasts: a.forecasts,
                                            permissionAt: a.permissionAt ?? (a.ordinaryUsageAllowed == nil ? nil : at),
                                            allowed: a.ordinaryUsageAllowed, paid: a.paidAfterLimit)
                answering.insert(key)
                if shown.contains(where: { $0.id == a.id && $0.native == a.native && ($0.limits.at ?? .distantPast) < at }) { changed = true }
            }
        }
        if changed, let told { await told() }
    }

    /// Who read it last, and whether its provider would not be asked. A limit that has been reset since makes the reading old, not the Mac.
    private func noteTurn(_ a: AccountUsage, of mac: String, _ now: Date) {
        guard a.provider != .codex || a.native != nil, !a.id.contains("/unnamed-"), a.signedInOn.contains(mac) else { return }
        let key = PeerKey(provider: a.provider, id: a.id, native: a.native)
        if let wait = Refusal.wait(a.limits.why) { refusedThere[key, default: [:]][mac, default: Hold(since: now, until: now + wait, heard: now)].heard = now; return }
        guard a.limits.source != "peer", let at = a.limits.at, (0..<Schedule.sureEvery).contains(now.timeIntervalSince(at)),
              a.limits.state == .live || a.limits.value?.contains(where: { $0.resetPassed(at: now) }) == true else { return }
        readThere[key] = max(readThere[key] ?? .distantPast, at)
        // The provider answered a Mac after it had refused one, so nobody else need wait. Figures from a chat are no answer to a question.
        guard refusedThere[key] != nil, a.limits.source != SeenLimits.source, a.limits.state == .live else { return }
        for (m, hold) in refusedThere[key]! where hold.since < at { if m == mac { refusedThere[key]![m] = nil } else { refusedThere[key]![m]!.until = min(hold.until, now) } }
    }
    /// Until when this Mac leaves the account alone because another one was told to.
    private func held(_ a: AccountRow, _ now: Date) -> Date? { refusedThere[key(a)]?.values.map(\.until).filter { now < $0 }.max() }

    private func newerPeer(_ row: AccountRow, now: Date, forCheck: Bool = false) -> PeerLimits? {
        let key = PeerKey(provider: row.provider, id: row.id, native: row.native)
        guard !forCheck || answering.contains(key), let peer = elsewhere[key],
              let read = row.readAt, peer.at > read, (0..<Schedule.sureEvery).contains(now.timeIntervalSince(peer.at)),
              row.problem == nil, row.damaged == nil, unsaved[row.id] == nil, storageProblem == nil else { return nil }
        return peer
    }

    public func importOldReadings() async throws -> [OldReadingCount] {
        let home = ProcessInfo.processInfo.environment["AGENTHELPER_HOME"] == nil ? FileManager.default.homeDirectoryForCurrentUser : Paths.base
        return try await OldReadings.save(home: home, now: clock(), db: context.db)
    }

    public func importOldCopy(from path: String) async throws -> OldCopyCount {
        try await OldCopy.save(path: path, live: Paths.database, now: clock(), db: context.db)
    }

    public func rename(_ accountID: String, to name: String) async throws {
        let parts = accountID.split(separator: "/")
        guard parts.count == 2, Provider(rawValue: String(parts[0])) != nil else { throw Failure(.notFound, "There is no account with that id. Nothing was renamed.", fix: "Run: MacAgentHelper show usage") }
        let clean = Text.safe(name, max: 40)
        if !clean.isEmpty, await context.config.value.accountNames[accountID] == clean { return }
        if !clean.isEmpty, await context.config.value.accountNames.contains(where: { $0.key != accountID && $0.value.lowercased() == clean.lowercased() }) {
            throw Failure(.ambiguous, "Another account already has that name. Nothing was renamed.", fix: "Choose a different name.")
        }
        try await context.config.update { c in if clean.isEmpty { c.accountNames[accountID] = nil } else { c.accountNames[accountID] = clean } }
    }

    // MARK: Checking

    /// How often to look for a changed sign-in. Limits have their own, slower schedule.
    /// Each look starts the providers' own commands, about 0.3 s of processor time, so not more often than this.
    static let lookEvery: TimeInterval = 300

    /// Callers share one check. A fresh request joins a fresh check, or follows an ordinary one.
    private func start(fresh: Bool, only: Set<String>? = nil) -> Task<Void, Never> {
        if let r = running, r.fresh || !fresh { return r.task }
        let before = running?.task, id = UUID()
        let task = Task { await before?.value; await self.check(fresh: fresh, only: only); self.finished(id) }
        running = (id, fresh, task)
        return task
    }
    var isChecking: Bool { running != nil }
    public func whenChecked(_ tell: @escaping @Sendable () async -> Void) async { told = tell }
    // Never waited for: the one who is told asks this actor for the list, which can start the next check. So nobody is told of a check that found nothing to do.
    private func finished(_ id: UUID) { if running?.id == id { running = nil }; let news = hasNews; hasNews = false; if news, let told { Task { await told() } } }

    static func wait(for task: Task<Void, Never>, upTo seconds: TimeInterval, sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) async {
        let once = Once()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let late = Task { await sleep(seconds); if once.first() { c.resume() } }
            Task { await task.value; if once.first() { c.resume() }; late.cancel() }          // or it wakes this Mac up to half a minute later, for nothing
        }
    }

    private func check(fresh: Bool, only: Set<String>?) async {
        if let only {
            let config = await context.config.value
            for slot in only { checkedThrough[slot] = clock() }
            lookAgain.subtract(only)
            await checkProviders(makeProbes(config).probes.filter { only.contains($0.slot) }, fresh: false, minutes: config.usageMinutes, targeted: true)
            return
        }
        for slot in places.keys { checkedThrough[slot] = clock() }
        let problem = storageProblem, isFirst = checkedAt == nil
        defer { if isFirst || storageProblem != problem { hasNews = true } }
        do { try await prepare(); storageProblem = nil } catch { storageProblem = "Readings could not be saved: \(error)" }
        // An answer that could not be saved is saved as what it was then. Nobody is asked again for it.
        for (id, p) in pending { _ = await save(p.who, p.limits, as: id, at: p.at); if unsaved[id] == nil { hasNews = true } }
        if await takeSeen() { hasNews = true }
        lookAgain = []
        let config = await context.config.value
        let found = makeProbes(config)
        if let grants = found.samples {
            do {
                if ((try await context.db.get("usage_sample_grants")) ?? "") != grants {
                    try await context.db.set("usage_sample_grants", grants)
                }
            } catch { storageProblem = "Readings could not be saved: \(error)" }
        }
        await checkProviders(found.probes, fresh: fresh, minutes: config.usageMinutes)
        let live = Set(found.probes.map(\.slot))
        // A folder that is no longer looked at says nothing about who is signed in there.
        for slot in places.keys where !live.contains(slot) { await signIn(slot, nil, []); places[slot] = nil; hasNews = true }
        checkedAt = clock()
        do { try await sortOldFigures() } catch { storageProblem = "Codex's older figures could not be read: \(error)" }
    }
    private func checkProviders(_ probes: [any UsageProbe], fresh: Bool, minutes: Int, targeted: Bool = false) async {
        let groups = Dictionary(grouping: probes, by: \.provider)
        // Providers side by side; places of one provider in turn, so an account signed in twice is asked once.
        await withTaskGroup(of: Void.self) { g in
            for probes in groups.values { g.addTask { for p in probes { await self.check(p, fresh: fresh, minutes: minutes, targeted: targeted) } } }
        }
    }
    /// Codex's figures from older chats go to the account they are proved to be of: the one signed in there then, or the first one ever seen there,
    /// and only when the long limit resets at a moment this account's own answer gave. What nobody can prove within a day is kept as nobody's.
    private func sortOldFigures() async throws {
        let now = clock().timeIntervalSince1970
        try await context.db.transaction { db in
            for r in try db.run("SELECT * FROM limit_codex WHERE done=0 ORDER BY at LIMIT 2000") {
                guard let folder = r["folder"], let name = r["name"]?.string, let at = r["at"]?.double else { continue }
                func side(_ n: Int) -> [String: Any]? { r["used\(n)"]?.double.map { u in ["usedPercent": u, "windowDurationMins": r["minutes\(n)"]?.double as Any, "resetsAt": r["resets\(n)"]?.double as Any].compactMapValues { $0 is NSNull ? nil : ($0 as? Double) } } }
                var set: [String: Any] = [:]; set["primary"] = side(1); set["secondary"] = side(2); set["limitName"] = r["title"]?.string
                let windows = CodexProbe.windows([name: set]).filter { $0.usedPercent != nil }, long = windows.filter { ($0.durationSeconds ?? 0) >= 86400 }
                let who = try db.run("SELECT account,since FROM usage_signin WHERE folder=? AND (since<=? AND (until IS NULL OR until>=?) OR since=(SELECT min(since) FROM usage_signin WHERE folder=?) AND since>?) ORDER BY since LIMIT 1", [folder, .real(at), .real(at), folder, .real(at)]).first
                var proved: String?
                if let id = who?["account"]?.string, !long.isEmpty, try long.allSatisfy({ w in guard let x = w.resetsAt else { return false }
                    return try !db.run("SELECT 1 x FROM sample WHERE series=? AND abs(value-?)<=? LIMIT 1", [.text("resets/\(id)/\(w.id)"), .real(x.timeIntervalSince1970), .real(SeenLimits.sameReset)]).isEmpty }) { proved = id }
                guard proved != nil || now - at > 86400 else { continue }          // the account's own answer may still come
                try LimitLog.fill(proved ?? LimitLog.nobody, windows, at: Date(timeIntervalSince1970: at), db)
                try db.run("UPDATE limit_codex SET done=? WHERE folder=? AND name=? AND at=?", [.int(proved == nil ? 2 : 1), folder, .text(name), .real(at)])
            }
        }
    }

    private func check(_ probe: any UsageProbe, fresh: Bool, minutes: Int, targeted: Bool) async {
        let isWanted = wanted.remove(probe.slot) != nil; self.minutes = minutes
        // Without the saved delays every account would look new and be asked at once, and the answer could replace good figures. `list` says what is wrong.
        guard let rows = try? await rows() else { return }
        // Manual checks share the daily allowance with the other Macs. The activity cache has no
        // reason to change when yesterday's attempts expire or another Mac sends us samples alone.
        if !fresh { await lookAtUse(rows) }
        let now = clock()
        var waiting = Set<String>()
        if fresh {
            do { waiting = try await WorkSince.atAllowance(rows.filter { $0.provider == probe.provider }, every: minutes, now: now, context.db) }
            catch { storageProblem = "The daily limit on checks could not be read: \(error)"; return }
        }
        var known = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) }); let before = places[probe.slot]; known[probe.slot] = before?.local
        // What was asked but could not be saved is only known here. Without it a full drive would make every round ask again, also after a refusal.
        for (id, t) in tried where unsaved[id] != nil { var r = known[id] ?? t; r.askedAt = t.askedAt; r.refusals = t.refusals; r.failures = t.failures; if let wait = t.notBefore { r.notBefore = wait }; known[id] = r }
        let mark = probe.mark, retry = again.removeValue(forKey: probe.slot).map { $0 <= now } ?? false
        // Two accounts can go by the same name and email, and then only the answer about limits tells them apart.
        let others = Set(places.filter { $0.key != probe.slot }.compactMap(\.value.said)), twins = Dictionary(grouping: rows.filter { $0.native != nil }, by: { $0.said ?? $0.id }).filter { $0.value.count > 1 || others.contains($0.key) }
        let which: @Sendable (String) -> String = { said in before.flatMap { $0.said == said ? $0.account : nil } ?? rows.first { $0.said == said }?.id ?? said }
        // A new sign-in can be another workspace that goes by the same name and email. Only the limits say which it is.
        let doubt = probe.provider == .codex && before.map { $0.doubt || $0.mark != nil && mark != nil && $0.mark != mark } ?? false
        let work = fresh ? [:] : (try? await Schedule.work(Array(known.values), unnamed: probe.slot, provider: probe.provider, now: now, context.db)) ?? [:]
        for r in known.values where r.provider == probe.provider {
            let id = r.id
            if !fresh { if Schedule.isQuiet(r, work[id], now: now) { quiet.insert(id) } else { quiet.remove(id) } }
            // Only this Mac's tool can settle which of two workspaces is signed in here.
            var heard: Date?
            if !fresh, !doubt, twins[r.said ?? id] == nil, id != probe.slot,
               let other = newerPeer(r, now: now, forCheck: true),
               !other.windows.contains(where: { $0.resetPassed(at: now) }) { heard = other.at }
            let fast = work[id]?.isWorking == true ? await isFast(r, minutes, now) : false
            // A manual check can bring a healthy account forward. Failed checks keep their normal retry interval.
            if waiting.contains(id) { continue }
            let isDue = retry && r.failures == 1 || Schedule.due(r, fresh: fresh && r.failures == 0, every: minutes, now: now, work: work[id], heard: heard, later: isLater(r),
                                              fast: fast, watched: isWatched(now) || isLooked(now) && Schedule.isLate(r, now: now) && (used[id]?.asked ?? 0) < Schedule.most(every: minutes))
                || !fresh && !doubt && before?.account == id && (isWanted ? Schedule.due(r, fresh: true, every: minutes, now: now) : isBehind(r, before, mark: mark, now))
            if !isDue || held(r, now) != nil { waiting.insert(id) }
        }
        let refused = Set(known.values.filter { held($0, now) != nil }.map(\.id))
        let due: @Sendable (String) -> Bool = { [known, waiting] said in
            let id = which(said)
            if doubt, known[id]?.native != nil { return Schedule.mayProve(known[id], now: now) && !refused.contains(id) }
            if twins[said] != nil, before?.said != said || before?.sure == false { return Schedule.mayProve(known[id], now: now) && !refused.contains(id) }
            return !waiting.contains(which(said))
        }
        // It was only for this account's figures, and by now they are not wanted. Who is signed in is asked on the ordinary round, except for Codex:
        // its chats are followed only while the sign-in is the one that was confirmed, also when the file is gone and there is no mark.
        if targeted, !doubt, probe.provider != .codex || before?.mark == mark, let p = before, p.sure, let id = p.said ?? p.account ?? p.local?.id, !due(id) { return }
        // Nothing about the sign-in has changed and nothing is due, so the provider's program would only say the same again.
        if !fresh, let p = before, let mark, p.mark == mark {
            if p.sure, let id = p.account { if !due(p.said ?? id) { lastSure[probe.slot] = now; return } }
            else if !retry, (0..<Self.again(p, every: minutes)).contains(now.timeIntervalSince(p.at)) { return }
        }
        if !fresh, mark == nil, !doubt, let p = before, p.sure, let id = p.said ?? p.account ?? p.local?.id, (0..<probe.holds).contains(now.timeIntervalSince(p.at)), !due(id) { return }
        // While its account is in use the limits are asked for within ten minutes, and that says who it is as well. Until then a program for the name alone would only come on top.
        if !fresh, !targeted, !doubt, !retry, between, probe.provider == .claude, let p = before, p.sure, p.mark != nil, mark != nil, let id = p.account, let a = known[id], let w = used[id], held(a, now) == nil,
           Schedule.isWorking(a, w, every: minutes, now: now), !due(p.said ?? id), (0..<Schedule.named).contains(now.timeIntervalSince(p.at)) { return }
        hasNews = true
        let result = await probe.read(Ask(last: before?.said, due: due))
        if !retry, wokeAt.map({ (0..<120).contains(now.timeIntervalSince($0)) }) == true {
            if case .couldNotCheck = result.signIn { again[probe.slot] = now + Schedule.shortest } else if case .failed = result.limits { again[probe.slot] = now + Schedule.shortest }
        }
        // Claude Code writes the file the mark is made from whenever it answers. That is no new sign-in, or each check would start another program for it.
        let after = if case .account = result.signIn { probe.mark } else { mark }
        defer { places[probe.slot]?.mark = after; places[probe.slot]?.at = now; places[probe.slot]?.now = { probe.mark } }
        switch result.signIn {
        case .couldNotCheck(let why):
            // Not proof of signing out, so the account stays put, marked as unsure.
            var p = places[probe.slot] ?? Place(provider: probe.provider)
            p.note = why; p.sure = false; p.tries += 1; places[probe.slot] = p
            // Something about the sign-in did change, though. Until it is confirmed again, nobody can say whose work it is.
            if probe.provider == .codex, let old = p.mark, old != mark { places[probe.slot]?.doubt = true; await signIn(probe.slot, nil, rows) }
        case .signedOut(let why, let show):
            places[probe.slot] = Place(provider: probe.provider, account: nil, note: why, show: show)
            await signIn(probe.slot, nil, rows)
        case .unnamed(let why):
            let row = Schedule.after(before?.local ?? AccountRow(id: probe.slot, provider: probe.provider, firstSeen: now), result.limits, now: now)
            places[probe.slot] = Place(provider: probe.provider, account: nil, note: why, show: true, local: row)
            await signIn(probe.slot, nil, rows)
        case .account(let who):
            let ambiguous = twins[who.id] != nil && (before?.said != who.id || before?.sure == false)
            if probe.provider == .codex, doubt || ambiguous, who.organisationID == nil, known[which(who.id)]?.native != nil, !result.limits.saysWho {
                // Keep the wait after a refusal or a failure. Anonymous figures and permission cannot follow a switch.
                switch result.limits {
                case .refused, .failed: _ = await save(who, result.limits, as: which(who.id))
                default: break
                }
                var p = before ?? Place(provider: probe.provider)
                p.said = who.id; p.note = "The Codex sign-in changed. Codex has not said yet which account it is."; p.sure = false; p.doubt = true; p.tries += 1; places[probe.slot] = p
                await signIn(probe.slot, nil, rows); return
            }
            let id = await save(who, result.limits, as: which(who.id))
            let same = before.map { $0.account == id && $0.sure && $0.mark == mark } ?? false
            places[probe.slot] = Place(provider: probe.provider, account: id, said: who.id, since: same ? before?.since : now)
            await signIn(probe.slot, id, rows)
        }
    }

    /// How long to leave a place alone that has no account, while nothing there changes. One that could not be read is tried again
    /// soon, then less often.
    private static func again(_ p: Place, every minutes: Int) -> TimeInterval {
        p.sure ? max(lookEvery, Double(minutes) * 60) : min(3600, lookEvery * pow(2, Double(min(5, max(0, p.tries - 1))))) - 30
    }

    private func isFast(_ a: AccountRow, _ minutes: Int, _ now: Date) async -> Bool {
        guard let at = a.readAt else { return false }
        for w in a.windows where w.isShared {
            guard let points = try? await context.db.points(UsageStore.series(a.id, w.id), from: at.addingTimeInterval(-3600), to: at) else { continue }
            if Schedule.isFast(LimitBurn.work(w, readAt: at, points: points, now: now), every: minutes) { return true }
        }
        return false
    }

    /// Takes newer figures from Codex's own chats, when they are surely this account's. True when there were some.
    @discardableResult private func takeSeen() async -> Bool {
        let db = context.db, now = clock(); var took = false
        do {
            if !seenReady { seenReady = try await !db.run("SELECT 1 x FROM sqlite_master WHERE name='usage_seen_limit'").isEmpty }
            guard seenReady else { return false }
            for (slot, place) in places where place.provider == .codex && place.sure {
                guard let id = place.account, let since = place.since, let mark = place.mark, unsaved[id] == nil else { continue }
                // The sign-in has changed since it was confirmed, so what the chats say from here on could be someone else's.
                guard place.now() == mark else { lookAgain.insert(slot); continue }
                // Mostly nothing new was written, and then nothing is locked for it.
                guard let newest = try await db.run("SELECT max(at) at FROM usage_seen_limit WHERE folder=? AND name='codex' AND at<=?", [.text(slot), .real(now.timeIntervalSince1970)]).first?["at"]?.double, seenThrough[slot] != "\(newest) \(id)" else { continue }
                took = try await db.atomically { db in
                    guard let row = try UsageStore.one(id, db), let read = row.readAt else { return false }
                    let seen = try db.run("SELECT name,at,body FROM usage_seen_limit WHERE folder=? AND name='codex' AND at>? AND at>=? AND at<=?", [.text(slot), .real(read.timeIntervalSince1970), .real(since.timeIntervalSince1970), .real(now.timeIntervalSince1970)]).compactMap { r -> SeenLimits.Seen? in
                        guard let name = r["name"]?.string, let at = r["at"]?.double, let body = r["body"]?.string, let set = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else { return nil }
                        return .init(name: name, at: Date(timeIntervalSince1970: at), set: set)
                    }
                    guard let new = SeenLimits.add(seen, to: row, now: now), place.now() == mark else { return false }
                    try UsageStore.save(new.row, db)
                    for w in new.windows { try db.record(UsageStore.series(id, w.id), w.usedPercent, at: new.at, src: SeenLimits.source) }
                    try LimitLog.note(id, new.windows, at: new.at, plan: new.row.plan, own: true, db)
                    return true
                } || took
                seenThrough[slot] = "\(newest) \(id)"
            }
        } catch { storageProblem = "Codex's own figures could not be read: \(error)" }
        return took
    }
    private var seenReady = false, lookAgain: Set<String> = [], seenThrough: [String: String] = [:]

    /// Remembers which account each settings folder was signed in to and since when, so tokens can be given to the right one.
    /// One row for each change, never one for each check. After a change the old account ends where it was last confirmed:
    /// what ran between then and now could be either's, so it is nobody's.
    private func signIn(_ slot: String, _ account: String?, _ rows: [AccountRow]) async {
        guard slot != "claude:cowork" else { return }
        let db = context.db, now = clock()
        do {
            let open = try await db.run("SELECT rowid id,account,since,(SELECT at FROM usage_signin_seen s WHERE s.folder=usage_signin.folder AND s.account=usage_signin.account AND s.at>=since) confirmed FROM usage_signin WHERE folder=? AND until IS NULL", [.text(slot)]).first
            if account == nil ? open != nil : open?["account"]?.string != account {
                if let open, let id = open["id"], let old = open["account"]?.string, let since = open["since"]?.double {
                    // Since a restart nothing was confirmed yet. The account's last reading tells, unless it could have come from another folder.
                    let elsewhere = try await !db.run("SELECT 1 x FROM usage_signin WHERE account=? AND until IS NULL AND folder<>?", [.text(old), .text(slot)]).isEmpty
                    let last = lastSure[slot] ?? open["confirmed"]?.double.map { Date(timeIntervalSince1970: $0) } ?? (elsewhere ? nil : rows.first { $0.id == old }?.readAt)
                    try await db.run("UPDATE usage_signin SET until=? WHERE rowid=?", [.real(max(since, last?.timeIntervalSince1970 ?? since)), id])
                }
                if let account { try await db.run("INSERT INTO usage_signin VALUES(?,?,?,NULL)", [.text(slot), .text(account), .real(now.timeIntervalSince1970)]) }
            }
            if let account { try await db.run("INSERT OR REPLACE INTO usage_signin_seen VALUES(?,?,?)", [.text(slot), .text(account), .real(now.timeIntervalSince1970)]) }
            lastSure[slot] = account == nil ? nil : now
        } catch { storageProblem = "Readings could not be saved: \(error)" }
    }

    /// Saves an answer and its points together, and returns which account it was for. `id` is the best guess from the name and email;
    /// the provider's own id, which comes with the limits, has the last word: a new name keeps its account, and two that share a name stay two.
    /// `at`: when it was given, if it could not be saved then.
    private func save(_ who: Identity, _ limits: LimitsResult, as id: String, at: Date? = nil) async -> String {
        let now = at ?? clock(), had = tried[id]; var id = id
        do {
            try await context.db.transaction { db in
                var terms: Terms?
                switch limits { case .read(_, _, let t): terms = t; case .unavailable(_, let t): terms = t; default: break }
                let native = terms?.account.map { Text.shortHash("\(who.email ?? who.userID ?? "")|\($0)") }
                if let native {
                    let all = try db.run("SELECT a.id,t.native FROM usage_account a LEFT JOIN usage_terms t ON t.account=a.id WHERE a.provider=?", [.text(who.provider.rawValue)])
                    if let same = all.first(where: { $0["native"]?.string == native })?["id"]?.string { id = same }
                    else if let other = all.first(where: { $0["id"]?.string == id })?["native"]?.string, other != native { id = "\(who.provider.rawValue)/\(native)" }
                }
                // Read again here: a chat may have given newer figures while the provider was being asked.
                let old = try UsageStore.one(id, db)
                var row = old ?? AccountRow(id: id, provider: who.provider, firstSeen: now)
                row.email = who.email; row.organisation = who.organisation; row.said = who.id; row.native = native ?? row.native
                // Codex names the plan from its saved sign-in, which can be of before an upgrade or a downgrade. Its limits come with the plan of now, so that one
                // stays until the limits are read again.
                if let plan = terms?.plan { row.plan = plan } else if who.provider != .codex || terms != nil || row.plan == nil { row.plan = who.plan ?? row.plan }
                // Refusals and failures that could not be saved count as well.
                if at == nil, let had { row.refusals = had.refusals; row.failures = had.failures }
                row = Schedule.after(row, limits, now: now)
                if at != nil, let had { row.refusals = had.refusals; row.failures = had.failures; row.notBefore = had.notBefore }
                if row != old { try UsageStore.save(row, db) }
                if let c = terms?.credits { try LimitFacts.credits(id, available: c.available, listed: c.listed?.map { LimitCredit(id: $0.id, account: id, grantedAt: $0.granted, expiresAt: $0.expires, state: $0.state, firstSeenAt: now, lastSeenAt: now, source: "codex app-server") }, at: now, db) }
                func gap(_ w: LimitWindow, _ db: isolated Database) throws { try db.record(UsageStore.series(id, w.id), nil, at: now, src: "failed") }
                switch limits {
                case .read(_, let source, _):
                    for w in row.windows { if w.readAt == nil { try db.record(UsageStore.series(id, w.id), w.usedPercent, at: now, src: source) } else { try gap(w, db) } }
                    try LimitLog.note(id, row.windows.filter { $0.readAt == nil }, at: now, plan: row.plan, own: true, db)
                case .refused, .failed, .unavailable: for w in row.windows { try gap(w, db) }
                case .notAsked: break
                }
            }
            // Only a new answer about the limits replaces one that could not be saved. Who is signed in says nothing about them.
            if case .notAsked = limits {} else { unsaved[id] = nil; tried[id] = nil; pending[id] = nil }
        } catch {
            unsaved[id] = "The last check could not be saved: \(error)"
            guard at == nil else { return id }
            if case .notAsked = limits { return id }
            let old = (try? await rows())?.first { $0.id == id }
            tried[id] = Schedule.after(tried[id] ?? old ?? AccountRow(id: id, provider: who.provider, firstSeen: now), limits, now: now); pending[id] = (who, limits, now)
        }
        return id
    }

    private func prepare() async throws {
        guard !ready else { return }
        try await store.prepare(); try await context.db.transaction { try LimitLog.prepare($0) }
        try await context.db.run("CREATE TABLE IF NOT EXISTS usage_signin(folder TEXT NOT NULL, account TEXT NOT NULL, since REAL NOT NULL, until REAL)")
        // When it was last seen to be so, for the day the helper starts again and finds another account there. In a table of its own: older versions add to the one above by position.
        try await context.db.run("CREATE TABLE IF NOT EXISTS usage_signin_seen(folder TEXT PRIMARY KEY, account TEXT NOT NULL, at REAL NOT NULL)")
        // An older version gave Antigravity the address the Gemini command uses. Now its own command says whose it is, so what was put down before that goes, once.
        if try await context.db.get("usage_google") != "1" {
            try await context.db.run("DELETE FROM usage_signin WHERE folder=?", [.text(GoogleProbe.slot)]); try await context.db.run("DELETE FROM usage_account WHERE provider='antigravity'"); try await context.db.set("usage_google", "1")
        }
        ready = true
    }
    private func rows() async throws -> [AccountRow] { try await prepare(); return try await store.all() }

    // MARK: What callers see

    private var shown: [AccountUsage] = [], seenRows: [AccountRow] = []
    private func list() async -> [AccountUsage] {
        let config = await context.config.value, now = clock(), rows: [AccountRow]
        do { rows = try await self.rows() } catch {
            let why = "Saved readings could not be opened: \(error)"
            if shown.isEmpty { return [Provider.claude, .codex].map { .init(id: "\($0.rawValue)/unnamed-\(config.macID)", provider: $0, displayName: $0.title, limits: .unknown(why, source: $0.rawValue)) } }
            return shown.map { var a = $0; a.forecasts = []; if a.limits.state == .live { a.limits.state = .lastKnown }; a.limits.why = why; return a }
        }
        seenRows = rows; minutes = config.usageMinutes
        let names = Names.all(rows, owner: config.accountNames)
        var out: [AccountUsage] = []
        for var a in rows {
            let here = places.values.filter { $0.account == a.id }
            // Use the other Mac's figures only for this answer. Keep our own sign-in, name and history.
            let peer = here.isEmpty || here.contains(where: { !$0.sure || $0.doubt }) ? nil : newerPeer(a, now: now)
            if let peer {
                a.windows = Schedule.merge(a.windows, from: a.readAt, peer.windows, now: now)
                a.readAt = peer.at; a.source = "peer"; a.paid = peer.paid
                // Figures from a chat are not a new answer about permission to work.
                if let at = peer.permissionAt, at <= now {
                    if at > (a.permissionAt ?? .distantPast) { a.permissionAt = at; a.allowed = peer.allowed }
                    else if at == a.permissionAt, a.allowed != peer.allowed {
                        a.allowed = a.allowed == false || peer.allowed == false ? false : nil
                    }
                }
            }
            let limits = reading(a, here: here.first, provider: a.provider, minutes: config.usageMinutes, now: now)
            var forecasts: [Forecast] = []
            if limits.state == .live, let peer {
                forecasts = peer.forecasts.filter { ($0.latest ?? $0.earliest ?? .distantFuture) > now }
            } else if limits.state == .live, let at = a.readAt {
                for w in a.windows where w.readAt == nil {
                    let points = (try? await context.db.points(UsageStore.series(a.id, w.id), from: at.addingTimeInterval(-90 * 60), to: at.addingTimeInterval(1))) ?? []
                    if let f = Forecaster.forecast(w, points: points, readAt: at) { forecasts.append(f) }
                }
            }
            out.append(.init(id: a.id, provider: a.provider, email: a.email, organisation: a.organisation, plan: a.plan, displayName: names[a.id] ?? a.provider.title, signedInOn: here.isEmpty ? [] : [config.macID], limits: limits, forecasts: forecasts))
            out[out.count - 1].paidAfterLimit = a.paid; out[out.count - 1].ordinaryUsageAllowed = unsaved[a.id] == nil ? a.allowed : nil; out[out.count - 1].permissionAt = a.permissionAt; out[out.count - 1].native = a.native
        }
        // A saved login that no longer works is worth a line, even when the account behind it was never seen.
        for p in Provider.allCases where !rows.contains(where: { $0.provider == p }) {
            guard let place = places.values.first(where: { $0.provider == p && $0.account == nil && ($0.show || !$0.sure) }) else { continue }
            out.append(.init(id: "\(p.rawValue)/unnamed-\(config.macID)", provider: p, displayName: p.title, limits: place.local.flatMap { $0.readAt == nil ? nil : reading($0, here: place, provider: p, minutes: config.usageMinutes, now: now) } ?? .unknown(place.note ?? "Not known.", source: p.rawValue)))
        }
        shown = out
        return out
    }

    private func reading(_ a: AccountRow, here: Place?, provider: Provider, minutes: Int, now: Date) -> Reading<[LimitWindow]> {
        var why: [String] = []
        if let here { if !here.sure, let n = here.note { why.append(n) } }
        else if checkedAt == nil { why.append("Not checked yet since the helper started.") }
        else { why.append(places.values.first { $0.provider == provider && $0.account == nil && $0.note != nil }?.note ?? "Not signed in on this Mac now.") }
        if a.damaged != nil { why.append("Saved limits could not be read. Check this account again.") }
        if let p = a.problem { why.append(p) }
        if let s = unsaved[a.id] { why.append(s) }
        if a.problem != nil, let wait = a.refusals > 0 ? a.notBefore : a.failures > 1 ? a.askedAt?.addingTimeInterval(Schedule.gap(a, every: minutes)) : nil, wait > now { why.append("Next try in \(Int((wait.timeIntervalSince(now) / 60).rounded(.up))) min.") }
        guard let at = a.readAt, !a.windows.isEmpty else {
            return .unknown(why.isEmpty ? "No reading yet." : why.joined(separator: " "), source: a.source.isEmpty ? provider.rawValue : a.source)
        }
        let passed = a.windows.filter { $0.resetPassed(at: now) }.map(\.title)
        if !passed.isEmpty { why.append("Read before the last reset of: \(passed.joined(separator: "; ")). It should be reset by now; the old figure is kept until the next check.") }
        let late = now.timeIntervalSince(at) > (quiet.contains(a.id) ? max(Double(minutes) * 60, Schedule.quietEvery) : Double(minutes) * 60) + Self.lookEvery + 60
        if late || !passed.isEmpty, a.problem == nil, let until = held(a, now) { why.append("Another Mac was told to ask later, so this Mac waits too. Next try in \(Int((until.timeIntervalSince(now) / 60).rounded(.up))) min.") }
        if late && why.isEmpty { why.append("The last check is overdue.") }
        if let s = storageProblem { why.append(s) }
        return .init(a.windows, state: why.isEmpty || (why.count == 1 && storageProblem != nil) ? .live : .lastKnown, at: at, source: a.source, why: why.isEmpty ? nil : why.joined(separator: " "))
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock(); private var done = false
    func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
}
