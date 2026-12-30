import Foundation
import Testing
import HelperCore
@testable import MacKit

@Suite struct DriveTurnTests {
    /// The drive hung and its caller has had an answer. The place is free again only once the call has come back, and nothing more is written or read then.
    @Test func theOneThatHangsKeepsItsPlaceAndDoesNoMore() async throws {
        let turn = try #require(DriveTurn()); #expect(DriveTurn() == nil)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }
        await #expect(throws: Failure.self) { try await MacEngine.driveTest(folder: folder, bytes: 8 << 20, seconds: 1) }
        turn.isLate = true
        let r = try? DriveTest.run(folder: folder, bytes: 64 << 20, seconds: 5, now: turn.now); #expect(r?.usedBytes ?? 0 == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        // It hung in the middle of writing: what was written is not brought to the drive or read back any more.
        turn.isLate = false; final class Calls: @unchecked Sendable { var n = 0 }; let asked = Calls()
        #expect(throws: Failure.self) { try DriveTest.run(folder: folder, bytes: 64 << 20, seconds: 60) { asked.n += 1; if asked.n == 3 { turn.isLate = true }; return turn.now() } }
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path); #expect(asked.n == 4 && left.isEmpty)
        turn.end(); let next = try #require(DriveTurn()); next.end()
    }
}
