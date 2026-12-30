import Synchronization

/// Last failed writes and counts on this helper. Never wait on the affected database to report a failure.
public final class SaveHealth: Sendable {
    public enum Part: String, CaseIterable, Sendable {
        case history, recentChats, usageCount, recentUsage, accountLimits
    }

    private let pending = Mutex<Set<Part>>([])

    public func set(_ part: Part, failed: Bool) {
        pending.withLock {
            if failed { $0.insert(part) } else { $0.remove(part) }
        }
    }

    public var failures: Set<Part> { pending.withLock { $0 } }
}
