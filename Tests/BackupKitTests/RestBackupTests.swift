import Foundation
@testable import HelperCore
import Testing
@testable import BackupKit

/// Drive-follow and reachability checks cancel their deadlines as soon as they finish, leaving no stray wake-up timers behind.
struct RestBackupTests {
    @Test func copyDriveNowAndAnswersLeaveNoDeadlineBehind() async throws {
        let clock = Deadlines()
        for i in 0..<20 {
            let got = await CopyDrive.now(within: 3600, on: clock) { "/Volumes/SSD/copy-\(i)" }
            #expect(got == "/Volumes/SSD/copy-\(i)")
        }
        #expect(clock.waitingCount == 0)

        let fastRoot = StorageRoot(id: "ssd", title: "SSD", kind: .external, driveID: "u1", path: "/Volumes/fast-\(UUID().uuidString)")
        for _ in 0..<20 {
            #expect(await CopyDrive.answers(fastRoot, within: 3600, on: clock) { true })
        }
        #expect(clock.waitingCount == 0)

        // Hanging work still times out promptly and does not block the caller.
        let gate1 = DispatchSemaphore(value: 0); defer { gate1.signal() }
        let t1 = Date()
        #expect(await CopyDrive.now(within: 0.1, on: clock) { gate1.wait(); return "/Volumes/SSD/late" } == nil)
        #expect(Date().timeIntervalSince(t1) < 5)

        let gate2 = DispatchSemaphore(value: 0); defer { gate2.signal() }
        let hangRoot = StorageRoot(id: "nas", title: "NAS", kind: .network, driveID: "net:nas/share", path: "/Volumes/hang-\(UUID().uuidString)")
        let t2 = Date()
        #expect(await CopyDrive.answers(hangRoot, within: 0.1, on: clock) { gate2.wait(); return true } == false)
        #expect(Date().timeIntervalSince(t2) < 5)
    }
}
