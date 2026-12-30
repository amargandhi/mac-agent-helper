import Foundation
import Testing
@testable import SyncKit

/// The threads that queues share are all stuck, as after many looks at a drive that hangs. Copying still gives up in time, and still copies elsewhere.
@Suite struct StuckDriveTests {
    @Test func aTimeLimitHoldsWithNoSharedThreadLeft() async {
        await #expect(processExitsWith: .success) {
            StuckPool.endBy(60); #expect(await StuckPool.fill() >= 64); let t = ContinuousClock.now
            for _ in 0..<70 { Task { _ = await within(900) { StuckPool.hang() } } }
            #expect(await within(0.3) { StuckPool.hang() } == nil); #expect(ContinuousClock.now - t < .seconds(10))
            let a = try await blocking(limit: 10) { 5 }; #expect(a == 5)
        }
    }
}
