import Foundation
@testable import HelperCore
import Testing
@testable import ProxyKit

/// Proxy wait bells cancel their deadlines whenever woken early, replaced, or cancelled so no stray timers wake the helper.
struct RestProxyTests {
    private func until(_ clock: Deadlines, count: Int) async throws {
        for _ in 0..<200 { if clock.waitingCount == count { return }; try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func bellLeavesNoDeadlineBehindWhenRungCancelledOrReplaced() async throws {
        let clock = Deadlines(), bell = Bell(clock: clock)

        // Rung early: deadline is cancelled immediately.
        for _ in 0..<10 {
            let t = Task { await bell.wait(3600) }
            try await until(clock, count: 1)
            bell.ring()
            await t.value
        }
        #expect(clock.waitingCount == 0)

        // Cancelled while waiting: deadline is cancelled immediately.
        let cancelled = Task { await bell.wait(3600) }
        try await until(clock, count: 1)
        cancelled.cancel()
        await cancelled.value
        #expect(clock.waitingCount == 0)

        // Replaced by a newer waiter: old deadline is cancelled and only the new one remains until rung.
        let first = Task { await bell.wait(3600) }
        try await until(clock, count: 1)
        let second = Task { await bell.wait(3600) }
        await first.value
        try await until(clock, count: 1)
        #expect(clock.waitingCount == 1)
        bell.ring()
        await second.value
        #expect(clock.waitingCount == 0)

        // Real timeout still wakes promptly and leaves no timer behind.
        let started = Date()
        await bell.wait(0.1)
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(clock.waitingCount == 0)
    }
}
