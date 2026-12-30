import Foundation
import HelperCore

/// Own threads for answers and for background work, so a service that blocks its thread cannot starve the other lane.
/// Each thread is a serial queue: those get one from macOS also when all 64 that concurrent queues share are stuck. A job goes to one that is free, and to a new one when none is.
final class LaneExecutor: TaskExecutor, @unchecked Sendable {
    /// Threads of one lane, and how many more it may get for jobs that nobody waits for any longer. All lanes together stay under the 512 that macOS allows.
    static let most = 48, mostLost = 64
    private let label: String, qos: DispatchQoS, lock = NSLock()
    private var free: [DispatchQueue] = [], made = 0, lost = 0, waiting: [UnownedJob] = []
    init(_ label: String, qos: DispatchQoS) { self.label = label; self.qos = qos }
    private var room: Int { Self.most + min(lost, Self.mostLost) }

    func enqueue(_ job: consuming ExecutorJob) {
        let j = UnownedJob(job)
        let q: DispatchQueue? = lock.withLock {
            if let q = free.popLast() { return q }
            if made < room { made += 1; return DispatchQueue(label: label, qos: qos) }
            waiting.insert(j, at: waiting.firstIndex { $0.priority < j.priority } ?? waiting.count); return nil      // what matters more goes first
        }
        if let q { run(j, on: q) }
    }
    private func run(_ j: UnownedJob, on q: DispatchQueue) { let me = asUnownedTaskExecutor(); q.async { [self] in j.runSynchronously(on: me); next(q) } }
    private func next(_ q: DispatchQueue) {
        let j: UnownedJob? = lock.withLock {
            if !waiting.isEmpty { return waiting.removeFirst() }
            if made > room { made -= 1 } else { free.append(q) }
            return nil
        }
        if let j { run(j, on: q) }
    }
    /// The time of a job is up and it goes on. It may hold its thread for good, so the lane gets another one until it ends. That way a slow service does not use up what the others need.
    func leave() {
        let j: (UnownedJob, DispatchQueue)? = lock.withLock {
            lost += 1; guard !waiting.isEmpty, made < room else { return nil }
            made += 1; return (waiting.removeFirst(), DispatchQueue(label: label, qos: qos))
        }
        if let (j, q) = j { run(j, on: q) }
    }
    func back() { lock.withLock { lost -= 1 } }
}
enum Lanes {
    static let answer = LaneExecutor("com.agenthelper.answer", qos: .userInitiated)
    /// macOS goes by the rank of the task, not by that of the queue. So the jobs of the clock ask for `.utility`, and what a person asked for keeps the person's rank.
    static let work = LaneExecutor("com.agenthelper.work", qos: .utility)
    /// Short looks at this Mac and the others, which have a few seconds each. On `work` a busy Mac may not even start one in that time, and
    /// would then be called one that does not answer, just when somebody wants to know how busy it is.
    static let look = LaneExecutor("com.agenthelper.look", qos: .userInitiated)
}

struct DeadlinePassed: Error {}

private final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock(); private var c: CheckedContinuation<T, Error>?, timer: UInt64?, isLate = false, isOver = false
    init(_ c: CheckedContinuation<T, Error>) { self.c = c }
    private func finish(_ r: Result<T, Error>) { lock.lock(); let k = c, t = timer; c = nil; timer = nil; lock.unlock(); if let t { Deadlines.shared.cancel(t) }; k?.resume(with: r) }
    /// The work is over, in time or not.
    func done(_ r: Result<T, Error>, on lane: LaneExecutor) { let late = lock.withLock { isOver = true; return isLate }; if late { lane.back() }; finish(r) }
    /// Taken down as soon as there is an answer, so a finished question does not wake the Mac later.
    func deadline(_ seconds: Double, slack: Double, on lane: LaneExecutor, _ e: Error) {
        let t = Deadlines.shared.after(seconds, slack: slack, asleep: true) { [self] in
            if lock.withLock({ isLate = !isOver; return isLate }) { lane.leave() }; finish(.failure(e))
        }
        lock.lock(); let waiting = c != nil; if waiting { timer = t }; lock.unlock(); if !waiting { Deadlines.shared.cancel(t) }
    }
}

/// Waits at most `seconds`, time asleep included, so an answer from before a sleep is not taken for one from now. The work itself is not killed: it finishes in its own time and its late result is dropped.
/// `ends`: only for a question that changes nothing. It is told to end when its time is up or its caller has gone, so nobody computes for nobody.
func within<T: Sendable>(_ seconds: Double, on lane: LaneExecutor = Lanes.answer, ends: Bool = false, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
    guard ends else { return try await waiting(seconds, on: lane, op) }
    let work = Task(executorPreference: lane) { try await op() }; defer { work.cancel() }
    return try await withTaskCancellationHandler { try await waiting(seconds, on: lane) { try await work.value } } onCancel: { work.cancel() }
}
private func waiting<T: Sendable>(_ seconds: Double, on lane: LaneExecutor, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { c in
        let once = Once(c), end = ContinuousClock.now.advanced(by: .seconds(seconds))
        // A short look has a few seconds. It keeps an ordinary rank also when a job of the clock asks for it.
        Task(executorPreference: lane, priority: lane === Lanes.look ? max(Task.currentPriority, .medium) : nil) { do { let v = try await op(); once.done(ContinuousClock.now < end ? .success(v) : .failure(DeadlinePassed()), on: lane) } catch { once.done(.failure(error), on: lane) } }
        once.deadline(seconds, slack: min(0.5, seconds * 0.05), on: lane, DeadlinePassed())
    }
}

/// A lost question may still hold a thread, even after its replacement has answered.
final class InFlight: @unchecked Sendable {
    private struct Question { let ticket: Int, at: Date, until: ContinuousClock.Instant? }
    private let lock = NSLock(), minimum: Double, now: @Sendable () -> ContinuousClock.Instant
    private var names: [String: [Question]] = [:], next = 0
    init(minimum: Double = 120, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) { self.minimum = minimum; self.now = now }

    func begin(_ n: String) -> Bool {
        lock.withLock {
            guard names[n] == nil else { return false }
            names[n] = [Question(ticket: 0, at: Date(), until: nil)]; return true
        }
    }
    func end(_ n: String) { end(n, 0) }
    func begin(_ n: String, after limit: Double) -> Int? {
        lock.withLock {
            let t = now()
            if let open = names[n] { guard open.count < 3, let until = open.last?.until, t > until else { return nil } }
            next += 1
            names[n, default: []].append(Question(ticket: next, at: Date(), until: t + .seconds(max(minimum, 6 * limit))))
            return next
        }
    }
    @discardableResult func end(_ n: String, _ ticket: Int) -> Bool {
        lock.withLock {
            guard let i = names[n]?.firstIndex(where: { $0.ticket == ticket }), let q = names[n]?.remove(at: i) else { return false }
            if names[n]?.isEmpty == true { names[n] = nil }
            return q.until.map { now() <= $0 } ?? true
        }
    }
    func since(_ n: String) -> Date? { lock.withLock { names[n]?.first?.at } }
    var lost: [String: Int] {
        lock.withLock {
            let t = now()
            return names.compactMapValues { open in
                let count = open.filter { q in q.until.map { t > $0 } ?? false }.count
                return count > 0 ? count : nil
            }
        }
    }
}

/// The same question asked again while it is being answered gets that answer. Many agents that ask at one moment cost as much as one.
final class SameQuestion: @unchecked Sendable {
    private let lock = NSLock(); private var open: [String: Task<Answer, Error>] = [:]
    func answer(_ key: String, _ op: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        let t = lock.withLock {
            if let t = open[key] { return t }
            let t = Task(executorPreference: Lanes.answer) { [self] in defer { lock.withLock { open[key] = nil } }; return try await op() }
            open[key] = t; return t
        }
        return try await t.value
    }
}

/// One look at a drive at a time. Whoever asks the same meanwhile gets that answer, so a drive that hangs holds one thread, and not one for each question.
final class SameLook: @unchecked Sendable {
    private struct Waiter {
        let answer: CheckedContinuation<Bool?, Never>, end: ContinuousClock.Instant, timer: UInt64
    }
    private final class Look { var waiting: [Int: Waiter] = [:], late = false }
    private let lock = NSLock(); private var open: [String: Look] = [:], next = 0
    /// nil: no answer in time.
    func ask(_ key: String, _ seconds: Double, _ look: @escaping @Sendable () -> Bool) async -> Bool? {
        await withCheckedContinuation { c in
            let start = lock.withLock {
                let first = open[key] == nil, job = open[key] ?? Look()
                if first { open[key] = job }
                next += 1
                let id = next, end = ContinuousClock.now.advanced(by: .seconds(seconds))
                let timer = Deadlines.shared.after(seconds, slack: min(0.5, seconds * 0.05), asleep: true) { [self] in expire(key, id) }
                job.waiting[id] = Waiter(answer: c, end: end, timer: timer)
                return first
            }
            if start {
                Task.detached(executorPreference: Lanes.look, priority: max(Task.currentPriority, .medium)) { [self] in finish(key, look()) }
            }
        }
    }
    private func expire(_ key: String, _ id: Int) {
        let waiter = lock.withLock { () -> Waiter? in
            guard let job = open[key], let waiter = job.waiting.removeValue(forKey: id) else { return nil }
            if !job.late { job.late = true; Lanes.look.leave() }
            return waiter
        }
        waiter?.answer.resume(returning: nil)
    }
    private func finish(_ key: String, _ value: Bool) {
        guard let job = lock.withLock({ open.removeValue(forKey: key) }) else { return }
        if job.late { Lanes.look.back() }
        let now = ContinuousClock.now
        for w in job.waiting.values {
            Deadlines.shared.cancel(w.timer)
            w.answer.resume(returning: now < w.end ? value : nil)
        }
    }
}
