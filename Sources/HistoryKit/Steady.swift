import Foundation
import HelperCore

/// Reads chats on threads of its own. A drive that stops answering never lets go of such a thread, so it may cost one thread and one file, but never the
/// count or the watch that asked, and with them every later one. One timer looks after all that is asked, and only runs while something is.
final class Steady: @unchecked Sendable {
    struct Stuck: Error {}
    private final class Threads: TaskExecutor {
        let clock = DispatchQueue(label: "com.agenthelper.reading", qos: .utility)      // serial, so it gets a thread also when all that queues share are stuck
        func enqueue(_ job: consuming ExecutorJob) { let j = UnownedJob(job), e = asUnownedTaskExecutor(); OwnThread.run { j.runSynchronously(on: e) } }
    }
    private struct Kept<T>: @unchecked Sendable { let value: T }
    private struct Asked { let since: Double, give: @Sendable (Error) -> Void }
    private let limit: Double, threads = Threads(), lock = NSLock(), first: (@Sendable () -> Void)?
    private var waiting: [Int: Asked] = [:], last = 0, timer: DispatchSourceTimer?, lost = 0
    /// How often something was given up on, since the helper started.
    var gaveUp: Int { lock.withLock { lost } }
    /// `first` runs before each job: a test plays a drive with it that stops answering.
    init(limit: Double = 120, first: (@Sendable () -> Void)? = nil) { self.limit = limit; self.first = first }

    /// The answer, or `Stuck` after the limit. What comes later is thrown away, and nothing the job touched may be used again.
    func run<T>(_ job: @escaping () throws -> T) async throws -> T {
        nonisolated(unsafe) let job = job; let n = lock.withLock { last += 1; return last }, box = Box()
        let out: Kept<T> = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                begin(n) { c.resume(throwing: $0) }
                box.set(Task.detached(executorPreference: threads, priority: Task.currentPriority) { [self] in
                    let r = Result { Kept(value: try autoreleasepool { first?(); return try job() }) }; if end(n) { c.resume(with: r) }
                })
            }
        } onCancel: { box.cancel() }
        return out.value
    }
    /// The job is told when whoever asked no longer wants it, also when that comes before it began.
    private final class Box: @unchecked Sendable {
        private let lock = NSLock(); private var task: Task<Void, Never>?, off = false
        func set(_ t: Task<Void, Never>) { lock.withLock { task = t; return off } ? t.cancel() : () }
        func cancel() { lock.withLock { off = true; return task }?.cancel() }
    }
    private func begin(_ n: Int, _ give: @escaping @Sendable (Error) -> Void) { lock.withLock {
        waiting[n] = Asked(since: ProcessInfo.processInfo.systemUptime, give: give); guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: threads.clock), s = max(0.05, limit / 4)
        t.schedule(deadline: .now() + s, repeating: s, leeway: .milliseconds(Int(s * 200))); t.setEventHandler { [weak self] in self?.look() }; timer = t; t.resume()
    } }
    /// False when it was given up on before.
    private func end(_ n: Int) -> Bool { lock.withLock { waiting.removeValue(forKey: n) != nil } }
    private func look() {
        let now = ProcessInfo.processInfo.systemUptime, late = lock.withLock { () -> [Asked] in
            let l = waiting.filter { now - $0.value.since >= limit }; for k in l.keys { waiting[k] = nil }; lost += l.count
            if waiting.isEmpty { timer?.cancel(); timer = nil }; return Array(l.values)
        }
        for a in late { a.give(Stuck()) }
    }
}
