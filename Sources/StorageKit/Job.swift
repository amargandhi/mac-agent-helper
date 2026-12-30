import Foundation
import HelperCore

/// Counts work, carries the stop flag, and lets a hung network drive be abandoned without blocking the helper.
final class Job: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false, claimed = false, _ended = false, _bytes: Int64 = 0, _files = 0, _last = Date()
    func check() throws { if lock.withLock({ stopped }) { throw CancellationError() } }
    func stop() { lock.withLock { stopped = true } }
    /// Changes what a tool sees, if nobody has given up on this job. Whoever comes first decides: once stopped, it can never start a change again.
    func change<T>(_ f: () throws -> T) throws -> T {
        try lock.withLock { if stopped { throw CancellationError() }; claimed = true }; defer { lock.withLock { claimed = false; _last = Date() } }; return try f()
    }
    /// Its thread may still be stuck in a call to a drive, but it cannot change a link or a folder's name any more.
    var harmless: Bool { lock.withLock { _ended || stopped && !claimed } }
    func moved(_ n: Int) { lock.withLock { _bytes += Int64(n); _last = Date() } }
    func did() { lock.withLock { _files += 1; _last = Date() } }
    /// False while a thread is still stuck in a call to a drive, even after we stopped waiting for it.
    var ended: Bool { get { lock.withLock { _ended } } set { lock.withLock { _ended = newValue } } }
    var bytes: Int64 { lock.withLock { _bytes } }
    var files: Int { lock.withLock { _files } }
    var quietFor: TimeInterval { lock.withLock { Date().timeIntervalSince(_last) } }
}

private final class Once<T>: @unchecked Sendable {
    private let lock = NSLock(); private var c: CheckedContinuation<T, Error>?
    init(_ c: CheckedContinuation<T, Error>) { self.c = c }
    func finish(_ r: Result<T, Error>) { let x = lock.withLock { defer { c = nil }; return c }; x?.resume(with: r) }
}

/// Blocking file work on ordinary threads, never on the helper's own async threads.
enum Work {

    static func block<T: Sendable>(_ job: Job = Job(), stall: TimeInterval = 60, _ f: @escaping @Sendable () throws -> T) async throws -> T {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let once = Once(c); nonisolated(unsafe) let done = DispatchWorkItem {}
                job.ended = false; Thread.detachNewThread { let r = Result { try f() }; job.ended = true; done.perform(); once.finish(r) }
                watch(job, stall, done, once)
            }
        } onCancel: { job.stop() }
    }
    private static func watch<T>(_ job: Job, _ stall: TimeInterval, _ done: DispatchWorkItem, _ once: Once<T>) {
        let timer = DispatchQueue(label: "agenthelper.storage.watch")
        func again() { timer.asyncAfter(deadline: .now() + min(5, stall)) {
            if done.wait(timeout: .now()) == .success { return }
            if job.quietFor > stall { job.stop(); once.finish(.failure(oops(.failed, "The drive stopped answering, so this was stopped.", fix: "Check the drive, then try again. It carries on where it stopped."))) } else { again() }
        } }
        again()
    }
    /// Answers nil if the work does not come back in time.
    static func timed<T: Sendable>(_ seconds: TimeInterval, on clock: Deadlines = .shared, _ f: @escaping @Sendable () -> T) async -> T? {
        try? await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
            // Called off with the answer, so work that came back in time wakes nobody later.
            let once = Once(c), late = clock.after(seconds) { once.finish(.failure(CancellationError())) }
            Thread.detachNewThread { let r = f(); clock.cancel(late); once.finish(.success(r)) }
        }
    }
    /// Runs `f` over the items on several threads. The first error stops the rest and is thrown.
    static func each<T>(_ items: [T], width: Int, job: Job, _ f: @escaping (T) throws -> Void) throws {
        let lock = NSLock(), g = DispatchGroup(); var next = 0, first: Error?
        for _ in 0..<min(width, max(1, items.count)) {
            g.enter()
            Thread.detachNewThread {
                defer { g.leave() }
                while true {
                    let i = lock.withLock { () -> Int? in guard first == nil, next < items.count else { return nil }; defer { next += 1 }; return next }
                    guard let i else { return }
                    do { try job.check(); try autoreleasepool { try f(items[i]) } } catch { lock.withLock { if first == nil { first = error } }; return }
                }
            }
        }
        g.wait(); if let first { throw first }
    }
}
