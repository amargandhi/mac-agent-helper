import Foundation
import Testing
import HelperCore
@testable import SyncKit

/// A figure from another Mac that cannot be true. It is counted with later, and one sum that overflows ends the helper: at every start, once the reading is saved.
@Suite struct FarNumbersTests {
    @Test(arguments: [false, true]) func aFigureThatCannotBeTrueIsCutDown(packed: Bool) async throws {
        let b = try await Bench(); defer { b.done() }
        var m = MacSnapshot(id: "far", title: "far"); m.drives = [DriveInfo(id: "d", name: "Disk", kind: .internal, mountPath: "/", totalBytes: 9_000_000_000_000_000_000, freeBytes: -9_000_000_000_000_000_000, keepFreeBytes: 9_000_000_000_000_000_000)]
        m.accounts = [AccountUsage(id: "claude/a", provider: .claude, email: nil, displayName: "Work", signedInOn: ["far"], limits: Reading([LimitWindow(id: "5h", title: "5 hours", usedPercent: 1e300, resetsAt: nil, durationSeconds: 18000)], state: .live, source: "x"))]
        try b.installAgentbar(.init(req: "r", data: packed ? SmallReply.pack(Wire.bytes(m)) : Wire.value(m)))
        let s = try #require(await b.engine.snapshots(live: true, deadline: Bench.answer).first); #expect(s.state == .live)
        let d = try #require(s.drives.first); #expect(!d.freeBytes.subtractingReportingOverflow(d.keepFreeBytes).overflow && !d.freeBytes.multipliedReportingOverflow(by: 1000).overflow)
        #expect(Int(exactly: try #require(s.accounts.first?.limits.value?.first?.usedPercent).rounded()) != nil)
        let kept = try #require(await b.engine.snapshots(live: false, deadline: 1).first?.drives.first); #expect(kept == d, "what is saved is what was cut down")
    }
    /// Why it is cut down: such a drive is read from an answer like any other, and the first look at its spare room ends the process.
    @Test func withoutThatTheFirstSumEndsTheProcess() async {
        await #expect(processExitsWith: .failure) {
            let d = DriveInfo(id: "d", name: "Disk", kind: .internal, mountPath: "/", totalBytes: 9_000_000_000_000_000_000, freeBytes: -9_000_000_000_000_000_000, keepFreeBytes: 9_000_000_000_000_000_000)
            guard let read = try? Wire.decode(DriveInfo.self, from: Wire.value(d)), read.freeBytes == d.freeBytes else { exit(0) }
            print(read.spareBytes)
        }
    }
}
