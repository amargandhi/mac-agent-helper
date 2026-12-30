import Foundation

/// Says when a part of the hub's cache was written, so nothing has to look at it on a timer.
/// Take a stamp first, then look, then wait for a change after that stamp: a change in between is never missed.
final class Changes: @unchecked Sendable {
    struct Part: OptionSet, Sendable {
        let rawValue: Int
        static let host = Part(rawValue: 1), agents = Part(rawValue: 2), drives = Part(rawValue: 4), awake = Part(rawValue: 8), storage = Part(rawValue: 16), sync = Part(rawValue: 32)
        static let accounts = Part(rawValue: 64), peers = Part(rawValue: 128), needs = Part(rawValue: 256), config = Part(rawValue: 512), other = Part(rawValue: 1024), all = Part(rawValue: 2047)
    }
    private struct Waiter { var parts: Part, go: CheckedContinuation<Void, Error>, timer: DispatchSourceTimer }
    private let lock = NSLock(), q = DispatchQueue(label: "com.agenthelper.changes", qos: .utility)
    private var counts = [UInt64](repeating: 0, count: 11), waiting: [Int: Waiter] = [:], last = 0

    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    private func sum(_ p: Part) -> UInt64 { counts.indices.reduce(0) { p.rawValue & (1 << $1) != 0 ? $0 + counts[$1] : $0 } }
    /// Only grows, and grows whenever one of these parts is written.
    func stamp(_ p: Part) -> UInt64 { locked { sum(p) } }
    var waiters: Int { locked { waiting.count } }

    func bump(_ p: Part) {
        let ready = locked { for i in counts.indices where p.rawValue & (1 << i) != 0 { counts[i] += 1 }
            let hit = waiting.filter { !$0.value.parts.isDisjoint(with: p) }; for k in hit.keys { waiting[k] = nil }; return Array(hit.values) }
        for w in ready { w.timer.cancel(); w.go.resume() }
    }
    /// Returns at the first change to `parts` since `stamp`, or after `seconds`. Throws only when the task is cancelled.
    func next(_ parts: Part, after stamp: UInt64, within seconds: Double) async throws {
        let id = locked { last += 1; return last }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                let t = DispatchSource.makeTimerSource(queue: q); t.schedule(wallDeadline: .now() + max(0, seconds), leeway: .milliseconds(Int(min(500, max(0, seconds) * 50))))
                t.setEventHandler { [weak self] in self?.end(id, nil) }
                let now: Result<Void, Error>? = locked { if Task.isCancelled { return .failure(CancellationError()) }; if sum(parts) != stamp { return .success(()) }; waiting[id] = Waiter(parts: parts, go: c, timer: t); return nil }
                t.resume(); if let now { t.cancel(); c.resume(with: now) }
            }
        } onCancel: { end(id, CancellationError()) }
    }
    private func end(_ id: Int, _ e: Error?) {
        guard let w = locked({ waiting.removeValue(forKey: id) }) else { return }
        w.timer.cancel(); if let e { w.go.resume(throwing: e) } else { w.go.resume() }
    }
}
