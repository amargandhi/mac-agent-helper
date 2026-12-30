import Foundation
import HelperCore

/// A Mac full of working agents stands at a high load for hours, much of it only waiting for the disk. So load never holds up or ends a save. It makes it slow: one thing at a time, at low priority, with a rest in between.
enum Pace {
    static func isBusy() -> Bool { var load = 0.0; return getloadavg(&load, 1) == 1 && load > Double(ProcessInfo.processInfo.activeProcessorCount) * 2 }
    /// Only when macOS says it has to cool down at once. What a person asked for, and what may soon be deleted, goes on even then.
    static func isHot() -> Bool { ProcessInfo.processInfo.thermalState == .critical }
    /// How many files go at once. A network share is waited for, file by file, and that takes nothing from this Mac: so more of them are on their way there, also while it is busy.
    static func lanes(_ to: StorageRoot.Kind?, isBusy: Bool, isHot: Bool, usual: Int) -> Int { isHot ? 1 : to == .network ? (isBusy ? 4 : 8) : isBusy ? 1 : usual }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var last = ContinuousClock.now
    /// Called between any two pieces of work. On a busy Mac about half of the time is rest, however small the pieces are.
    static func rest(_ isBusy: () -> Bool = Pace.isBusy) {
        guard lock.withLock({ let t = ContinuousClock.now; guard t - last > .milliseconds(100) else { return false }; last = t; return true }), isBusy() else { return }
        usleep(50_000)
    }
}
