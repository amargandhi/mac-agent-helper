import Foundation
import Synchronization

/// The one drive test that may be at work. A drive that hangs keeps it until its call comes back, however long ago its caller had an answer.
final class DriveTurn: Sendable {
    private static let taken = Mutex(false)
    private let late = Atomic(false)
    /// nil: another one is still at work.
    init?() { guard Self.taken.withLock({ if $0 { return false }; $0 = true; return true }) else { return nil } }
    func end() { Self.taken.withLock { $0 = false } }
    /// Nobody waits for the result any more.
    var isLate: Bool { get { late.load(ordering: .relaxed) } set { late.store(newValue, ordering: .relaxed) } }
    /// The clock of the test. Once it is late no time is left, so what follows the call that hung is passed over.
    @Sendable func now() -> Double { isLate ? .infinity : Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }
}
