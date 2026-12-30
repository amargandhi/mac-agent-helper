import Foundation
import Synchronization

/// For a test in a program of its own: takes every thread that macOS shares among the queues of a program, for good.
enum StuckPool {
    private static let held = Atomic(0), never = DispatchSemaphore(value: 0)
    static func hang() { never.wait() }
    /// The program ends by itself, so a deadline that never passes is a failure and not a test that stands still.
    static func endBy(_ seconds: UInt32) { Thread.detachNewThread { sleep(seconds); FileHandle.standardError.write(Data("stood still\n".utf8)); exit(3) } }
    /// `Task.sleep` would not come back here.
    static func pause(_ seconds: UInt32) async { await withCheckedContinuation { c in Thread.detachNewThread { sleep(seconds); c.resume() } } }
    /// How many threads it got. Watched from a thread of its own, until there are no more.
    static func fill() async -> Int {
        let q = DispatchQueue(label: "stuck", attributes: .concurrent); for _ in 0..<200 { q.async { held.add(1, ordering: .relaxed); hang() } }
        await withCheckedContinuation { c in Thread.detachNewThread { var n = -1; while held.load(ordering: .relaxed) != n || n < 64 { n = held.load(ordering: .relaxed); usleep(700_000) }; c.resume() } }
        return held.load(ordering: .relaxed)
    }
}
