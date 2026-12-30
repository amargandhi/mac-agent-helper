import Foundation
import Testing
import HelperCore
@testable import StorageKit

/// Run against a real network drive with AH_TEST_DRIVE.
@Suite(.timeLimit(.minutes(1)), .enabled(if: ProcessInfo.processInfo.environment["AH_TEST_DRIVE"] != nil)) struct NetworkPlaceTests {
    @Test func aDriveWithoutSafeRenameHoldsCopiesButNeverLiveChats() async throws {
        let b = try await Bench(files: 5), before = try b.contents(b.projects), folder = try #require(b.real) + "/probe"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let place = try await b.root()                                             // accepted as a place for copies
        guard try Probe.test(folder, names: []) == [Probe.noSafeRename] else { return }   // this drive can rename safely
        await #expect(throws: Failure.self) { try await b.engine.move(store: store, to: place) { _ in } }
        let after = try b.contents(b.projects)
        #expect(FS.lstat(b.projects)?.kind == .dir && after == before)
        #expect(await b.context.config.value.roots.contains { $0.id == place })
    }
}
