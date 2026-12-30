import Foundation
import HelperCore

package enum SyncSchedule {
    /// A completed chat can bring the next sync forward only while the Mac has room.
    package static func shouldRun(started: Date?, tried: Date?, workEnded: Date?, every: TimeInterval,
                                  heavy: Bool, since: Date?, now: Date = Date()) -> Bool {
        let last = [started, tried].compactMap { $0 }.filter { $0 <= now }.max()
        if due(last: last, every: every, heavy: heavy, since: since, now: now) { return true }
        guard !heavy, let workEnded, let last else { return false }
        return workEnded > last && now.timeIntervalSince(workEnded) > 15 && now.timeIntervalSince(last) > 60
    }

    /// Due by the clock; under heavy load it may wait up to three times as long, never for ever. `since`: when the first one could have been done.
    /// A date still to come is from a clock that was put back, and says nothing.
    package static func due(last: Date?, every s: TimeInterval, heavy: Bool, since: Date? = nil, now: Date = Date()) -> Bool {
        guard let last, last <= now else { return !heavy || since.map { now.timeIntervalSince($0) >= s * 3 } ?? false }; return now.timeIntervalSince(last) >= s * (heavy ? 3 : 1)
    }
}
