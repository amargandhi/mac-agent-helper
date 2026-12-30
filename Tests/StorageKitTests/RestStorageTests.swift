import Foundation
@testable import HelperCore
import Testing
@testable import StorageKit

struct RestStorageTests {
    /// Each look at the drives left a deadline of eight seconds behind that woke the helper after every beat.
    @Test func workThatCameBackInTimeLeavesNoDeadlineBehind() async throws {
        let clock = Deadlines()
        for i in 0..<20 { #expect(await Work.timed(3600, on: clock) { i } == i) }; #expect(clock.waitingCount == 0)
        let gate = DispatchSemaphore(value: 0), at = Date(); #expect(await Work.timed(0.1, on: clock) { gate.wait(); return 1 } == nil, "work that hangs is still given up"); #expect(Date().timeIntervalSince(at) < 5); gate.signal()
    }
}
