import Foundation

/// A question to macOS that can take for ever, such as those to its Wi-Fi service. It is asked on a thread of its own, never twice at once,
/// and after `most` seconds we go on without the answer. What it says later counts then, and `changed` says so.
public final class LateAnswer<Value: Equatable & Sendable>: @unchecked Sendable {
    public var changed: (@Sendable (Value?) -> Void)?
    private let lock = NSCondition(), most: TimeInterval, keeps: TimeInterval, read: @Sendable () -> Value?; private var asking = false, gave: Value??, last: (value: Value?, at: Date)?
    public init(most: TimeInterval = 1, keeps: TimeInterval = 60, read: @escaping @Sendable () -> Value?) { self.most = most; self.keeps = keeps; self.read = read }

    /// nil: there is none, or nobody knows it now. While the question is open, the answer before it counts for `keeps` seconds.
    public func now() -> Value? {
        lock.lock(); defer { lock.unlock() }
        if !asking {
            asking = true; gave = nil
            Thread.detachNewThread { [self, read] in
                let v = read(); lock.lock(); let news = gave.map { $0 != v } ?? false, tell = changed; last = (v, Date()); asking = false; lock.broadcast(); lock.unlock(); if news { tell?(v) }
            }
            let end = Date() + most; while asking, lock.wait(until: end) {}      // only the first question waits
        }
        let v = last.flatMap { !asking || Date().timeIntervalSince($0.at) < keeps ? $0.value : nil }
        if asking { gave = .some(v) }      // somebody went on with this
        return v
    }
}
