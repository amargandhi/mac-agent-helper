import Foundation
import HelperCore

final class Standing: @unchecked Sendable {
    typealias Instant = SuspendingClock.Instant
    enum End: Sendable { case well, timeout, unchanged, skipped }
    private struct Loop {
        var good: Instant?, at: Date?, failed: Instant?, since: Date?, left = 0
        var timedOut = false, lastOtherFailure: Instant?
    }
    private let lock = NSLock(), inflight: InFlight, began: Instant
    private var loops: [String: Loop] = [:], questions: [String: [Int: Instant]] = [:]
    private var starts: StartLog?, counts = false, coverage: Date?
    private var reservation: (id: UUID, until: ContinuousClock.Instant)?
    init(_ inflight: InFlight = InFlight(), now: Instant = .now) { self.inflight = inflight; began = now }

    func watch(_ starts: StartLog?, counts: Bool) { lock.withLock { self.starts = starts; self.counts = counts } }
    func counted(to date: Date?) { lock.withLock { coverage = date } }
    /// The tokens stand still, or will before the next beat is over: only then does anybody say how far they were counted.
    func needsCoverage(_ now: Instant = .now) -> Bool {
        lock.withLock {
            let usage = loops["usage"] ?? Loop()
            return counts && (usage.left > 0 || now - (usage.good ?? began) > .seconds(UsageCoverage.Mac.delay - 2 * Beat.rest))
        }
    }
    func asked(_ name: String, _ ticket: Int, now: Instant = .now) { lock.withLock { questions[name, default: [:]][ticket] = now } }
    func answered(_ name: String, _ ticket: Int) {
        lock.withLock { questions[name]?[ticket] = nil; if questions[name]?.isEmpty == true { questions[name] = nil } }
    }
    func ended(_ name: String, _ result: End, left: Int, now: Instant = .now) {
        lock.withLock {
            var l = loops[name] ?? Loop()
            if l.left == 0 && left > 0 { l.failed = nil; l.since = nil }
            l.left = left
            switch result {
            case .well: l = Loop(good: now, at: Date(), left: left); if name == "usage" { coverage = nil }      // how far it was the last time it stood still says nothing about the next time
            case .timeout, .unchanged:
                if l.failed == nil { l.failed = now; l.since = Date() }
                l.timedOut = result == .timeout
                if !l.timedOut { l.lastOtherFailure = now }
            case .skipped: break
            }
            loops[name] = l
        }
    }

    private func stalled(_ now: Instant, restart: Bool) -> [StandsStill] {
        lock.withLock {
            let lost = restart ? inflight.lost : [:], off = starts?.off ?? []
            var found: [String: StandsStill] = [:]
            for (name, l) in loops where l.left > 0 {
                guard let failed = l.failed, !restart || l.left >= 3 && now - failed >= .seconds(1800) else { continue }
                found[name] = StandsStill(part: name, upTo: l.at, since: l.since)
            }
            for (name, open) in questions {
                guard let first = open.values.min(), let since = inflight.since(name),
                      restart ? lost[name] == 3 && now - first >= .seconds(1800) : now - first > .seconds(300) else { continue }
                let part: String
                switch name {
                case "usage": part = "accounts"
                case "identity", "model", "hardware": part = "host"
                case "power-tick": part = "awake"
                case "storage-tick": part = "storage"
                case "vpn", "sync-status", "backup-status", "copies-status": part = "small"
                default: part = name.hasPrefix("peer ") ? "peers" : name
                }
                if found[part]?.since.map({ $0 <= since }) != true { found[part] = StandsStill(part: part, since: since) }
            }
            let usage = loops["usage"] ?? Loop(), elapsed = now - (usage.good ?? began)
            let timeouts = now - (usage.lastOtherFailure ?? usage.good ?? began)
            let stale = restart ? timeouts >= .seconds(3600) && usage.timedOut : elapsed > .seconds(UsageCoverage.Mac.delay)
            if found.removeValue(forKey: "usage") != nil || counts && !off.contains(.chats) && stale {
                found["tokens"] = StandsStill(part: "tokens", upTo: coverage, since: usage.since ?? usage.at)
            }
            if !restart { for p in off { found[p.id] = StandsStill(part: p.id, off: true) } }
            return found.values.sorted { $0.part < $1.part }
        }
    }
    func standing(_ now: Instant = .now) -> [StandsStill] { stalled(now, restart: false) }
    func mustRestart(_ now: Instant = .now) -> Bool { !stalled(now, restart: true).isEmpty }

    // The helper lock admits one process. A short lease also excludes overlapping
    // beats while they ask services for permission. A late answer cannot use a new lease.
    func restartIfNeeded(_ now: Instant, at date: Date, db: Database, safe: @Sendable () async -> Bool,
                         restart: @Sendable (String) -> Void) async {
        guard !Task.isCancelled, let cause = stalled(now, restart: true).first else { return }
        let id = UUID(), until = ContinuousClock.now + .seconds(60)
        guard lock.withLock({
            if let reservation, reservation.until > .now { return false }
            reservation = (id, until)
            return true
        }) else { return }
        defer { lock.withLock { if reservation?.id == id { reservation = nil } } }
        func stillStalled() -> Bool {
            !Task.isCancelled && ContinuousClock.now < until &&
                stalled(now, restart: true).contains { $0.part == cause.part && $0.since == cause.since }
        }

        do {
            let previous = try await db.get("server.restarted")
            if let previous {
                guard let stamp = Double(previous), stamp.isFinite, date.timeIntervalSince1970 - stamp >= 21600 else { return }
            }
            guard !Task.isCancelled, await safe(), stillStalled() else { return }
            let request = RestartRequest(id: id, stamp: String(date.timeIntervalSince1970), part: cause.part,
                                         minutes: max(1, Int(date.timeIntervalSince(cause.since ?? date) / 60)))
            let saved = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
            // Keep the legacy six-hour guard in the same commit as the request.
            // A crash, or a failed rollback, must err on the side of no further restart.
            let won = try await db.atomically { db in
                guard try db.get("server.restarted") == previous, !Task.isCancelled, ContinuousClock.now < until else { return false }
                try db.set("server.restarted", request.stamp)
                try db.set(RestartRequest.key, saved)
                return true
            }
            guard won else { return }
            guard !Task.isCancelled, await safe(), stillStalled() else {
                try await db.atomically { db in
                    guard try db.get(RestartRequest.key) == saved, try db.get("server.restarted") == request.stamp else { return }
                    try db.run("DELETE FROM kv WHERE k=?", [.text(RestartRequest.key)])
                    if let previous { try db.set("server.restarted", previous) }
                    else { try db.run("DELETE FROM kv WHERE k='server.restarted'") }
                }
                return
            }
            // No suspension (including logging) between the final checks and the stop.
            lock.withLock { starts?.requestedRestart(id) }
            restart("server.stalled")
        } catch is CancellationError { return }
        catch { FileHandle.standardError.write(Data("server.restart.failed\n".utf8)) }
    }
}

private struct RestartRequest: Codable, Sendable {
    static let key = "server.restart.request"
    let id: UUID, stamp: String, part: String, minutes: Int
}

extension HelperServer {
    /// Only the next answering helper can confirm a clean, requested exit.
    package func acknowledgeRestart(_ starts: StartLog) async {
        guard let id = starts.previousRestart else { return }
        do {
            let message: String? = try await router.ctx.db.atomically { db in
                guard let saved = try db.get(RestartRequest.key) else { return nil }
                let request = try JSONDecoder().decode(RestartRequest.self, from: Data(saved.utf8))
                guard request.id == id, try db.get("server.restarted") == request.stamp else { return nil }
                try db.run("DELETE FROM kv WHERE k=?", [.text(RestartRequest.key)])
                return StillWords.restarted(request.part, minutes: request.minutes)
            }
            if let message { await hub.log("helper", message) }
        } catch { FileHandle.standardError.write(Data("server.restart.acknowledge.failed\n".utf8)) }
    }
}

/// `priority`: work that nobody waits for asks for `.utility`. Without one it gets the rank of whoever starts it, which is that of a person's own programs.
func follow(_ name: String, available: Bool = true, delay: Double = 60, priority: TaskPriority? = nil, _ body: @escaping @Sendable () async -> Void) -> Task<Void, Never>? {
    guard available else { return nil }
    return Task(executorPreference: Lanes.work, priority: priority) {
        var wait = delay
        while !Task.isCancelled {
            let start = SuspendingClock.now
            await body()
            if Task.isCancelled { return }
            if SuspendingClock.now - start >= .seconds(3600) { wait = delay }
            FileHandle.standardError.write(Data("\(Date().ISO8601Format()) follower.ended \(name) \(wait)s\n".utf8))
            try? await Task.sleep(for: .seconds(wait), clock: .suspending)
            wait = min(3600, wait * 2)
        }
    }
}

final class Pulse: @unchecked Sendable {
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.agenthelper.pulse"))
    private let lock = NSLock(), round: Double, answer: Double, grace: Double, dead: @Sendable (String) -> Void
    private var due: [DispatchTime], warned = [false, false], stopped = false
    init(round: Double = 300, answer: Double = 900, grace: Double = 60, dead: @escaping @Sendable (String) -> Void = {
        FileHandle.standardError.write(Data("\(Date().ISO8601Format()) pulse.dead \($0)\n".utf8)); abort()
    }) {
        self.round = round; self.answer = answer; self.grace = grace; self.dead = dead
        due = [.now() + round, .now() + answer]
        timer.setEventHandler { [weak self] in self?.check() }
        timer.schedule(deadline: min(due[0], due[1])); timer.activate()
    }
    func push(answered: Bool = false) {
        lock.withLock {
            guard !stopped else { return }
            let i = answered ? 1 : 0
            due[i] = .now() + (answered ? answer : round); warned[i] = false
            timer.schedule(deadline: min(due[0], due[1]))
        }
    }
    private func check() {
        let reason: String? = lock.withLock {
            guard !stopped else { return nil }
            let now = DispatchTime.now()
            for i in due.indices where due[i] <= now {
                if warned[i] { stopped = true; timer.cancel(); return i == 0 ? "round" : "answer" }
                warned[i] = true; due[i] = now + grace
            }
            timer.schedule(deadline: min(due[0], due[1])); return nil
        }
        if let reason { dead(reason) }
    }
    func stop() { lock.withLock { stopped = true; timer.cancel() } }
}
