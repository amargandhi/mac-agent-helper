import Foundation
import HelperCore

/// A pull lease. Each renewal can take at most one sample. Nothing is scheduled for expiry.
struct LiveLease {
    private(set) var until: ContinuousClock.Instant?
    private var last: ContinuousClock.Instant?
    func active(_ now: ContinuousClock.Instant) -> Bool { until.map { now < $0 } ?? false }
    /// When the next sample may be taken. nil: now.
    func due(_ now: ContinuousClock.Instant, every: Int) -> ContinuousClock.Instant? {
        guard active(now), let next = last.map({ $0 + .milliseconds(every * 1000 - 125) }), next > now else { return nil }
        return next
    }
    mutating func renew(_ now: ContinuousClock.Instant, every: Int) -> Bool {
        if !active(now) { last = nil }
        until = now + .seconds(every + 2)
        guard due(now, every: every) == nil else { return false }
        last = now
        return true
    }
    /// Nobody asks any more, so the ordinary readings go on being kept.
    mutating func end() { until = nil }
}

/// What a reader wants. `next` waits for something newer than its cursor, `kept` takes what is there at once, and `now` wants a reading from now.
enum LiveAsk: Sendable { case now, kept, next }

extension LiveWindow {
    /// The part that a reader has not got yet, as an answer.
    func answer(after: Double?, whole: Bool = false, late: Bool, step: Int, problem: Failure?, retry: ContinuousClock.Instant?, src: String, look: LiveLook = [], watch: ((_ room: Int) -> WatchPart)? = nil, noWatch: Bool = false) throws -> Answer {
        let time = Date().timeIntervalSince1970
        var part = since(whole ? nil : after, now: time, fresh: look.contains(.fresh))
        part.keep(look)          // somebody else asked for the rest
        if whole, after != nil { part.reset = true }
        part.retryAfter = retry.map { max(1, min(64, Int(($0 - ContinuousClock.now).components.seconds) + 1)) }
        // A delta can be empty even with a current sample. An expired window carries only its last timestamp.
        guard let at = part.lastKnownAt ?? cursor else {
            var error = problem ?? Failure(src == "peer" ? .peerDown : .failed, "No live readings came back.", fix: "Check the helper version and try again.", retry: "safe")
            error.retryAfter = part.retryAfter
            throw error
        }
        let age = time - at
        part.stale = late || age > Double(step * 2 + 2) || age < -2
        part.every = step
        // The readings go first. What Watch adds takes what is left, and the rest of it comes with the next answer.
        if noWatch { part.noWatch = true }
        if let watch { part.watch = watch(min(24_000, max(3000, Self.maxBytes - 4500 - part.points.count * 135))) }
        var bytes = try Wire.encoder().encode(part)
        if bytes.count > Self.maxBytes, let watch { part.watch = watch(1000); bytes = try Wire.encoder().encode(part) }
        guard bytes.count <= LiveWindow.maxBytes else { throw Failure(.failed, "Too much live data.", fix: "Try again later.") }
        let fact = Fact(what: "live", id: mac, state: part.stale ? .lastKnown : .live, ageSeconds: Int(exactly: max(0, age.rounded(.down))), src: src)
        return Answer(req: "", outcome: part.stale ? .partial : .complete, facts: [fact], raw: bytes)
    }
}

/// Who looks at what, and until when. Each question lengthens it, and it only runs out: nothing is scheduled for its end. Whoever gave a name can also say that it stops,
/// which ends its own part only. All who gave none are one.
struct LookLease {
    /// What time it is, for tests: a lease that runs out is seen without waiting for it.
    typealias Clock = @Sendable () -> ContinuousClock.Instant
    var clock: Clock = { .now }
    private struct Looker {
        var sensors, programs, watch: ContinuousClock.Instant?, end: ContinuousClock.Instant
        init(_ end: ContinuousClock.Instant) { self.end = end }
    }
    private var by: [String: Looker] = [:]
    static let most = 64
    mutating func renew(_ l: LiveLook, for d: Duration, who: String = "", any: Duration? = nil) {
        let now = clock(); by = by.filter { $0.value.end > now }
        // Too many names: they share the one without.
        let k = by[who] == nil && by.count >= Self.most ? "" : who; var o = by[k] ?? Looker(now)
        o.end = max(o.end, now + (any ?? d)); if l.contains(.sensors) { o.sensors = now + d }; if l.contains([.sensors, .programs]) { o.programs = now + d }; if l.contains(.watch) { o.watch = now + d }; by[k] = o
    }
    mutating func stop(_ who: String) { by[who] = nil }
    func has(_ who: String) -> Bool { by[who].map { $0.end > clock() } ?? false }
    /// Until when somebody still looks. nil: nobody does.
    var until: ContinuousClock.Instant? { by.values.map(\.end).max().flatMap { $0 > clock() ? $0 : nil } }
    var look: LiveLook {
        let now = clock(); var l: LiveLook = []
        for o in by.values { if let t = o.sensors, now < t { l.insert(.sensors); if let p = o.programs, now < p { l.insert(.programs) } }; if let t = o.watch, now < t { l.insert(.watch) } }
        return l
    }
}
extension LiveWindow {
    /// Only what is looked at. What nobody sees any more is let go.
    mutating func keep(_ l: LiveLook) { if !l.contains(.sensors) { dropSensors() } else if !l.contains(.programs) { stats?.drop(.programs) } }
}

/// This Mac's own readings, one feed for the app, MacAgentHelper and the other Macs.
actor LiveFeed {
    private var ring: LiveWindow, lease = LiveLease(), pending: Task<Void, Never>?, failed: Failure?
    private let patience: Double
    private var looks = LookLease(); private var now: ContinuousClock.Instant { looks.clock() }
    /// What Watch shows. Both are there only while somebody watches.
    private var book: WatchBook?, desk: WatchDesk?, bell: UInt64?, place: Double?
    /// How many readings were taken, for tests and measuring.
    private(set) var samples = 0
    var look: LiveLook { looks.look }
    var isWatched: Bool { book != nil || desk != nil }
    init(_ id: String, patience: Double = 1.5, clock: @escaping LookLease.Clock = { .now }) { ring = LiveWindow(mac: id); self.patience = patience; looks.clock = clock }
    func record(_ p: LivePoint) {
        ring.keep(look)
        guard ring.points.isEmpty || !lease.active(now) else { return }
        // An ordinary reading counts the agents and does not name them. The names of an earlier look are not those of now.
        ring.add(p, detail: ring.detail == nil ? nil : LiveDetail(nil, connection: nil))
    }

    func read(after: Double?, every: Int, ask: LiveAsk = .now, look: LiveLook = [], who: String = "", mark: String? = nil, titles: Bool = false, fetch: @escaping @Sendable () async throws -> LiveWindow) async throws -> Answer {
        try Task.checkCancellation()
        looks.renew(look, for: .seconds(every + 2), who: who); if look.contains(.watch) { setBell() }
        let hasMore = look.contains(.watch) && ask != .now && book?.hasNews(mark) == true
        // Everybody who waits is woken by the same reading. Nobody waits longer than until one is due.
        if ask == .next, !hasMore, let after, ring.cursor.map({ $0 <= after + 0.0005 }) ?? true, let due = lease.due(now, every: every) {
            try await Task.sleep(until: due, tolerance: .milliseconds(100), clock: .continuous)
            // It stopped meanwhile, so nothing is read for it.
            guard who.isEmpty || looks.has(who) else { throw CancellationError() }
        }
        if ask == .kept || hasMore, ring.cursor != nil, !look.contains(.watch) || book != nil { return try answer(after, every, look, mark, titles) }
        // Who wants a reading from now gets the sensors with it, also when somebody who did not want them has just looked.
        let lacks = look.contains(.sensors) && ask == .now && (ring.lacks(look) || ring.stats.map { Date().timeIntervalSince1970 - $0.at > Double(every) } ?? true) || look.contains(.watch) && book == nil
        if pending == nil, lease.renew(now, every: every) || lacks {
            samples += 1
            // On a Mac that is very busy one look can take longer than a reader waits. It is finished all the same, and the next answer has it.
            pending = Task { [self] in
                do { var new = try await within(10, on: Lanes.look) { try await fetch() }; if let w = new.watch { new.watch = nil; take(w) }; ring.keep(self.look); ring.merge(new); failed = nil } catch { failed = error as? Failure; ring.stale = true }
                pending = nil; if !self.look.contains(.watch) { await letGo() }
            }
        }
        if let pending { _ = try? await within(patience, on: Lanes.look) { await pending.value }; try Task.checkCancellation() }
        return try answer(after, every, look, mark, titles)
    }
    private func answer(_ after: Double?, _ every: Int, _ look: LiveLook, _ mark: String?, _ titles: Bool) throws -> Answer {
        let b = look.contains(.watch) ? book : nil
        return try ring.answer(after: after, late: ring.stale, step: every, problem: failed, retry: nil, src: "macos", look: look, watch: b.map { b in { b.part(after: mark, room: $0, titles: titles) } })
    }

    /// Whoever has this name stops. What only it wanted ends now, and the others go on.
    func stop(_ who: String) async {
        looks.stop(who); if looks.until == nil { lease.end() }
        ring.keep(look); if !look.contains(.watch) { await letGo() }
    }
    /// The desk of whoever watches this Mac.
    func watchDesk(_ make: @Sendable () -> WatchDesk) -> WatchDesk? { guard look.contains(.watch) else { return nil }; if let desk { return desk }; let d = make(); desk = d; return d }
    private func take(_ w: WatchPart) {
        guard look.contains(.watch) else { return }
        // The clock was set, so the times that everybody has are not those of now.
        let t = LiveWindow.clocks(), now = t.wall - t.steady; if let place, abs(place - now) > 1.5 { book = nil }; place = now
        if book == nil { book = WatchBook(at: w.at) }; book!.put(w)
    }
    private func letGo() async { book = nil; place = nil; if let bell { Deadlines.shared.cancel(bell) }; bell = nil; if let d = desk { desk = nil; await d.end() } }
    /// A viewer that is gone without a word is found out by its lease. This looks only while somebody watches.
    private func setBell() {
        guard bell == nil else { return }
        bell = Deadlines.shared.after(5, slack: 1, asleep: true) { [weak self] in Task { await self?.rang() } }
    }
    func rang() async { bell = nil; if look.contains(.watch) { setBell() } else { ring.keep(look); if pending == nil { await letGo() } } }
}

/// Another Mac's readings, over one connection for everybody who looks from here. It opens with the first who asks and is closed when nobody has asked for a while.
actor RemoteLive {
    typealias Follow = @Sendable (_ after: Double?, _ take: @escaping @Sendable (LiveWindow) async -> Void) async throws -> Void
    /// Longer than the longest pause between two questions of one reader.
    static let lease = Duration.seconds(12), firstWait = 5.0, longest = 4.5, proven = Duration.seconds(10)
    static let pauses = [1.0, 2, 4, 8, 15]
    private var ring: LiveWindow, link: Task<Void, Never>?, number = 0, wanted: ContinuousClock.Instant?
    private var retry: ContinuousClock.Instant?, failures = 0, problem: Failure?, heard: ContinuousClock.Instant?, opened: ContinuousClock.Instant?
    private var farCursor: Double?, rebased = false
    /// Where the time of day stands against the steady clock, here and there, and the steady clocks against each other, by the quickest line so far.
    private var base: Double?, farBase: Double?, lag: Double?, last: (up: Double, here: Double)?
    private var follow: Follow?, waiting: [Int: CheckedContinuation<Void, Never>] = [:], timers: [Int: UInt64] = [:], tickets = 0
    private let clock: @Sendable () -> (wall: Double, steady: Double), onBack: @Sendable () async -> Void, onLost: @Sendable () async -> Void, onDrives: @Sendable ([LiveDetail.Drive]) async -> Void
    private var wasLost = false
    /// What Watch shows of that Mac, by this Mac's clock. `shift` is how far its times are moved, one figure for as long as its own book lasts. `coming`: a new book that is not all here yet.
    private var book: WatchBook?, shift = 0.0, coming: WatchPart?, bareWatch = 0, accounts: (at: ContinuousClock.Instant, names: [String: String])?
    private let account: (@Sendable (String) async -> String)?
    /// How often a connection was opened, for tests and measuring.
    private(set) var opens = 0
    init(_ id: String, account: (@Sendable (String) async -> String)? = nil, clock: @escaping @Sendable () -> (wall: Double, steady: Double) = LiveWindow.clocks, leases: @escaping LookLease.Clock = { .now }, onBack: @escaping @Sendable () async -> Void = {}, onLost: @escaping @Sendable () async -> Void = {}, onDrives: @escaping @Sendable ([LiveDetail.Drive]) async -> Void = { _ in }) { ring = LiveWindow(mac: id); self.account = account; self.clock = clock; self.onBack = onBack; self.onLost = onLost; self.onDrives = onDrives; looks.clock = leases }

    /// Longer than one question waits and the pause before the next.
    static let sensorLease = Duration.seconds(6)
    private var looks = LookLease(), bare = 0          // readings that came without the sensors although they were wanted
    private var now: ContinuousClock.Instant { looks.clock() }
    /// What that Mac is asked for. It says itself when a part is missing here, so that none is waited for that will not come again.
    var look: LiveLook { let l = looks.look; return ring.lacks(l) ? l.union(.fresh) : l }
    private var wantsSensors: Bool { looks.look.contains(.sensors) }
    private var wantsWatch: Bool { looks.look.contains(.watch) }
    var isOpen: Bool { link != nil }
    private var isCurrent: Bool { link != nil && heard != nil }

    func read(after: Double?, ask: LiveAsk = .now, look: LiveLook = [], who: String = "", mark: String? = nil, titles: Bool = false, follow: @escaping Follow) async throws -> Answer {
        try Task.checkCancellation()
        if look.contains(.sensors), !wantsSensors { bare = 0 }; if look.contains(.watch), !wantsWatch { bareWatch = 0 }
        looks.renew(look, for: Self.sensorLease, who: who, any: Self.lease)
        if look.contains(.sensors) { ring.noSensors = bare > 3 && ring.stats == nil ? true : nil }
        self.follow = follow; wanted = looks.until; start()
        let has = ring.cursor != nil || ring.lastKnownAt != nil
        switch ask {
        case .kept where has: break
        case .next: if !isNewer(than: after), !(look.contains(.watch) && book?.hasNews(mark) == true) { await news(Self.longest) }
        default: if !isCurrent, link != nil { await news(Self.firstWait) }
        }
        try Task.checkCancellation()
        guard who.isEmpty || looks.has(who) else { throw CancellationError() }          // it stopped meanwhile
        // A cursor from before this Mac's clock was set belongs to times that no longer exist.
        let lost = rebased && after.map { a in !ring.points.contains { abs($0.at - a) < 0.001 } } ?? false
        return try ring.answer(after: after, whole: lost, late: !isCurrent || ring.stale, step: ring.every, problem: problem, retry: link == nil ? retry : nil, src: "peer", look: look,
                               watch: look.contains(.watch) && book != nil ? { [book] in book!.part(after: mark, room: $0, titles: false) } : nil, noWatch: look.contains(.watch) && book == nil && bareWatch > 3)
    }
    /// It may answer again now: it said so, or the network here changed.
    func again() {
        retry = nil; failures = 0; close()
        start()
    }
    /// Nobody may look any more: it is off the list, or it said that it is going to sleep.
    func end() { let clock = looks.clock; wanted = nil; looks = LookLease(); looks.clock = clock; forget(); close(); wake() }
    /// Whoever has this name stops. The connection is closed now when nobody else looks, and stays for the others.
    func stop(_ who: String) {
        looks.stop(who); if !wantsWatch { forget() }
        ring.keep(looks.look)
        guard looks.until == nil else { wake(); return }
        wanted = nil; retry = nil; failures = 0; close(); wake()
    }
    private func forget() { book = nil; coming = nil; accounts = nil }

    private func isNewer(than after: Double?) -> Bool { guard let c = ring.cursor else { return false }; return after.map { c > $0 + 0.0005 } ?? true }
    private func start() {
        guard link == nil, let follow, let wanted, wanted > now, retry.map({ $0 <= .now }) ?? true else { return }
        number += 1; opens += 1; let mine = number, since = farCursor; heard = nil; retry = nil; opened = .now
        link = Task(executorPreference: Lanes.look, priority: .medium) { [weak self] in
            var why: Error?
            do { try await follow(since) { [weak self] in await self?.take($0, mine) } } catch { why = error }
            await self?.ended(why, mine)
        }
    }
    private func close() { number += 1; link?.cancel(); link = nil; heard = nil }
    private func take(_ w: LiveWindow, _ mine: Int) async {
        guard mine == number else { return }
        ring.keep(looks.look)
        guard let wanted, wanted > now else { forget(); close(); return }          // nobody looks any more
        let shift = place(w)
        if wantsWatch { await watched(w.watch, shift); guard mine == number else { return } } else { forget() }
        farCursor = w.cursor ?? farCursor
        var new = w.moved(by: shift); new.watch = nil; new.reset = nil; new.sentAt = nil; new.sentUp = nil; new.mac = ring.mac
        ring.merge(new)
        if new.stats != nil { bare = 0 } else if wantsSensors, !new.points.isEmpty { bare += 1 }
        heard = .now; problem = nil; wake()
        if wasLost { wasLost = false; Task { [onBack] in await onBack() } }
        if let d = ring.detail?.drives, !d.isEmpty { Task { [onDrives] in await onDrives(d) } }
    }
    private func watched(_ part: WatchPart?, _ now: Double) async {
        guard let part else { bareWatch += 1; return }
        bareWatch = 0
        // One line comes a little sooner than another. Only a clock that was set moves what is there, or everything would be news after each new connection.
        if part.whole == true, book == nil && coming == nil || abs(shift - now) > 1.5 { shift = now }
        var new = part.moved(by: shift)
        for i in new.agents.indices { new.agents[i].title = nil; if let id = new.agents[i].account { new.agents[i].account = await name(id) } }
        guard wantsWatch else { return }
        var next: WatchPart
        if new.whole == true { next = WatchPart(mark: "", at: new.at) } else if let coming { next = coming } else if let book { next = book.now } else { return }
        next.take(new); let isWhole = new.more == nil; next.more = nil
        // While it began anew over there, the rows that are here stay until all of the new ones are.
        if !isWhole, book != nil, new.whole == true || coming != nil { coming = next; return }
        coming = nil; if book == nil { book = WatchBook(at: next.at) }; book!.put(next)
    }
    private func name(_ id: String) async -> String {
        guard let account else { return id }
        if accounts.map({ $0.at + .seconds(60) < .now }) ?? true { accounts = (.now, [:]) }
        if let n = accounts?.names[id] { return n }; let n = await account(id); accounts?.names[id] = n; return n
    }
    /// How far its times are from this Mac's clock. A clock that is set, here or there, shows against the steady one. A line that was held up only shows as a longer way, and the shortest way counts:
    /// so what comes late is shown as old as it is, and never pushes the readings before it out of place.
    private func place(_ w: LiveWindow) -> Double {
        let t = clock(), now = t.wall - t.steady
        if let was = base, abs(now - was) > 1.5 {
            ring = ring.moved(by: now - was); rebased = true; base = now
            // The same agents at other times: a new book, so that everybody gets the whole of it.
            if let old = book { shift += now - was; let all = old.now.moved(by: now - was); book = WatchBook(at: all.at); book!.put(all) }
        } else if base == nil { base = now }
        guard let sent = w.sentAt else { return 0 }
        let up = w.sentUp ?? sent, way = t.steady - up
        // It was started anew, and its steady clock with it. No line is ever under way for a minute.
        if let last, up < last.up - 0.001 || lag.map({ way > $0 + 60 }) ?? false { lag = nil; farBase = nil }
        // Two clocks drift apart by seconds in a week, so the shortest way slowly loses its weight.
        if let l = lag, let last { lag = l + max(0, t.steady - last.here) * 0.0002 }
        if let l = lag, way < l {
            // The first line had been held up, and what came with it was put too late.
            if l - way > 1 { ring = ring.moved(by: way - l); rebased = true }
            lag = way
        } else if lag == nil { lag = way }
        last = (up, t.steady)
        if farBase.map({ abs($0 - (sent - up)) > 0.5 }) ?? true { farBase = sent - up }
        return base! + lag! - farBase!
    }
    private func ended(_ why: Error?, _ mine: Int) {
        guard mine == number else { return }
        // One that had worked is opened again at once. After that the pauses grow, but never so long that a Mac that came back stays unseen while somebody looks.
        let worked = heard != nil && opened.map { $0 + Self.proven < .now } ?? false; link = nil; heard = nil; ring.stale = true
        if !wasLost { wasLost = true; Task { [onLost] in await onLost() } }      // once, not again with each try
        problem = why as? Failure ?? Failure(.peerDown, "No live connection to that Mac.", retry: "safe")
        if worked { failures = 0 }
        let wait = problem?.retryAfter.map(Double.init) ?? (worked ? 0.2 : Self.pauses[min(failures, Self.pauses.count - 1)])
        failures += 1; retry = .now + .seconds(wait); wake()
    }
    private func wake() { for n in Array(waiting.keys) { leave(n) } }
    private func leave(_ n: Int) { if let t = timers.removeValue(forKey: n) { Deadlines.shared.cancel(t) }; waiting.removeValue(forKey: n)?.resume() }
    /// Until something comes, the connection ends, or the time is up.
    private func news(_ seconds: Double) async {
        tickets += 1; let n = tickets
        await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                if Task.isCancelled { c.resume(); return }
                waiting[n] = c
                // With a pause running, it is over within the wait, and the next question opens the connection.
                let left = link == nil ? retry.map { max(0.05, ContinuousClock.now.duration(to: $0) / .seconds(1)) } ?? seconds : seconds
                timers[n] = Deadlines.shared.after(min(seconds, left), slack: 0.05, asleep: true) { [weak self] in Task { await self?.leave(n) } }
            }
        } onCancel: { Task { await self.leave(n) } }
    }
}

extension Hub {
    func away(_ id: String) -> Bool { lives[id]?.isAway == true }
    func liveFeed(_ peer: String) -> RemoteLive {
        if let f = remoteLive[peer] { return f }
        // It answers again, so the rest of what is known about it is asked for too, and not only at the next round.
        let f = RemoteLive(peer, account: { [weak self] in await self?.accountName($0, on: peer) ?? $0 }, onBack: { [weak self] in await self?.rejoined(peer) }, onLost: { [weak self] in await self?.lost(peer) }, onDrives: { [weak self] in await self?.freeNow(peer, $0) }); remoteLive[peer] = f; return f
    }
    func endLive(_ peer: String, forGood: Bool = true) { guard let f = remoteLive[peer] else { return }; if forGood { remoteLive[peer] = nil }; Task { await f.end() } }
    func liveAgain(_ peer: String? = nil) { for (id, f) in remoteLive where peer.map({ $0 == id }) ?? true { Task { await f.again() } } }
    /// What this list calls an account that a Mac knows by `id`.
    func accountName(_ id: String, on mac: String) -> String { mergedAccounts().first { $0.id == id && $0.idsOn?[mac] == nil || $0.idsOn?[mac]?.contains(id) == true }?.id ?? id }
    func slower() -> Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState != .nominal || host.value?.knownOnBattery == true
    }
    /// Seconds between two live looks. One costs so little that a Mac which is only warm keeps the pace: it is warm because it works, and that is when somebody looks.
    /// `load`: programs that want a core, for each core there is. From two on, a look would take its turn from work that already waits.
    static func liveStep(heat: ProcessInfo.ThermalState, lowPower: Bool, battery: Bool, load: Double = 0) -> Int { lowPower || battery || load >= 2 || heat == .serious || heat == .critical ? 4 : 2 }
    func liveStep() -> Int { let i = ProcessInfo.processInfo; var load = 0.0; if getloadavg(&load, 1) != 1 { load = 0 }; return Self.liveStep(heat: i.thermalState, lowPower: i.isLowPowerModeEnabled, battery: host.value?.knownOnBattery == true, load: load / Double(max(1, i.activeProcessorCount))) }
    func liveSample(_ step: Int, watch extras: @Sendable () -> WatchExtras) async throws -> LiveWindow {
        guard let reader = readings.mac as? any LiveReading, StartLog.current?.off.contains(.readings) != true else { throw Failure(.failed, "Live readings are unavailable.") }
        let scan = StartLog.current?.off.contains(.agents) != true && agents.fresh(75)
        let (p, detail) = await reader.live(known: scan ? agents.value : nil, drives: drives.fresh(75) ? drives.value : nil)
        if let d = detail.drives { freeNow(macID, d) }
        var point = p; point.step = step
        var w = LiveWindow(mac: macID); w.add(point, detail: detail); w.every = step
        // By the time of the reading it came with, so that both are news together.
        let look = await localLive.look
        if look.contains(.sensors), let s = readings.mac as? any LiveStatsReading { let x = await s.liveStats(look.subtracting(.watch), every: step, at: point.at); w.take(x) }
        // A sensor reader can start the shared sample while another Mac watches. Use every viewer's lease
        // for the sample, and only the caller's choices for the answer. watchDesk checks again after the wait.
        let db = ctx.db, me = macID
        if look.contains(.watch), let desk = await localLive.watchDesk({ WatchDesk(db: db, mac: me) }) {
            let more = extras()
            var s = WatchDesk.Sources(); s.runs = detail.runs; s.agentsStamp = changes.stamp(.agents); s.needsStamp = changes.stamp(.needs)
            // The live look finds which programs work. Who waits and who went quiet is told by the ordinary one.
            if s.runs == nil, scan { s.runs = agents.value }
            if let c = readings.mac as? any OpenChats { s.chats = { await c.openChats() } }
            s.needs = { [weak self] in await self?.me().needs }; s.account = { [weak self] in await self?.accountName($0, on: me) ?? $0 }
            s.prices = more.prices; s.titles = more.titles; s.hurry = more.hurry; s.limits = more.limits
            w.watch = await desk.look(s)
        }
        return w
    }
}
/// What the router knows and the hub does not, for whoever watches.
struct WatchExtras: Sendable {
    var prices: @Sendable () async -> (any PriceBook)?, titles: (@Sendable ([String]) async -> [String: String])?, hurry: @Sendable () async -> Void, limits: (@Sendable (Date) async -> Void)?
}

extension Router {
    func live(_ args: Args, _ who: Who) async throws -> Answer {
        guard args.keys.allSatisfy({ ["on", "after", "wait", "sensors", "programs", "fresh", "watch", "viewer", "mark", "stop"].contains($0) }) else { throw Failure(.usage, "Use live with one Mac and an optional cursor.") }
        let after = try args.num("after", accepting: { $0 >= 0 }), ask: LiveAsk = switch try args.flag("wait") { case true: .next; case false: .kept; case nil: .now }
        let look = LiveLook(words: try ["sensors", "programs", "fresh", "watch"].filter { try args.flag($0) == true })
        guard look.isDisjoint(with: [.programs, .fresh]) || look.contains(.sensors) else { throw Failure(.usage, "programs and fresh go with sensors.") }
        let viewer = try args.text("viewer", max: 40) ?? "", mark = try args.text("mark", max: 60)
        guard viewer.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }) else { throw Failure(.usage, "viewer is a short word of letters, digits and -.") }
        if try args.flag("stop") == true {
            guard !viewer.isEmpty else { throw Failure(.usage, "Say with viewer who stops.") }
            // Nothing is opened to say so, and one that is gone has stopped already.
            if let name = try Self.macName(args, "on"), name != hub.macID {
                let peers = await ctx.config.value.peers, id = peers.contains { $0.id == name } ? name : try await resolveMac(name); if id != hub.macID { await hub.remoteLive[id]?.stop(viewer); return Answer(req: "") }
            }
            await hub.localLive.stop(viewer); return Answer(req: "")
        }
        if let name = try Self.macName(args, "on") {
            guard name != "all", who.viaPeer == nil else { throw Failure(.usage, "Ask one Mac directly.") }
            let config = await ctx.config.value
            let id: String
            if name == hub.macID || config.peers.contains(where: { $0.id == name }) { id = name }
            else { id = try await resolveMac(name) }
            if id != hub.macID {
                guard config.peers.contains(where: { $0.id == id }), await !hub.isStranger(id) else { throw Failure(.peerDown, "Check this Mac in Settings.") }
                // Its word that it sleeps, or its removal here, can come while the answer is on its way. Asked again after the wait.
                let uuid = config.peers.first { $0.id == id }?.uuid
                func isThere() async throws {
                    guard let now = await ctx.config.value.peers.first(where: { $0.id == id }), uuid == nil || now.uuid == uuid else { throw Failure(.peerDown, "Check this Mac in Settings.") }
                    guard await !hub.away(id) else { throw Failure(.peerDown, "That Mac is away.", fix: "Try again when it returns.", retry: "safe") }
                }
                try await isThere()
                guard let sync = s.sync as? any LiveFollowing else { throw Failure(.failed, "Live readings are unavailable.") }
                let feed = await hub.liveFeed(id)
                let answer = try await feed.read(after: after, ask: ask, look: look, who: viewer, mark: mark) { try await sync.follow(peer: id, after: $0, look: { [weak feed] in await feed?.look ?? [] }, take: $1) }
                try await isThere(); return answer
            }
        }
        // A whole look costs a few thousandths of a second, so another Mac gets them as often as a window here.
        let step = await hub.liveStep()
        return try await hub.localLive.read(after: after, every: step, ask: ask, look: look, who: viewer, mark: mark, titles: who.mayReadTitles) {
            try await self.hub.liveSample(step) { self.watchExtras() }
        }
    }
    private func watchExtras() -> WatchExtras {
        let catalogue = catalogue, history = s.history, limits = s.usage as? any LimitWatching
        return WatchExtras(prices: { CataloguePrices(await catalogue.value) }, titles: (history as? any RunFacting).map { h in { runs in
            var q = RunQuery(from: .distantPast, to: Date(timeIntervalSinceNow: 86400), subagents: true, limit: 200); q.runs = runs; var ask = RunFactAsk(); ask.titles = true; let with = ask
            return (try? await within(5, ends: true) { try await h.runFacts(q, with).titles })?.filter { !SecretText.found(in: $0.value) } ?? [:]
        } }, hurry: { await (history as? any ChatWatching)?.readWaiting(isOnShow: true) }, limits: limits.map { l in { await l.watch(until: $0) } })
    }
}
