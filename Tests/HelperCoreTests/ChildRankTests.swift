import Foundation
import Synchronization
import Testing
@testable import HelperCore

/// A program that only background work needs is started at the rank of background work. What somebody waits for keeps the ordinary one.
@Suite struct ChildRankTests {
    /// What macOS says of the program itself: about 31 is the ordinary rank, about 20 that of background work.
    private static let words = ["-c", "/bin/ps -o pri= -p $$; true"]
    private final class Said: Sendable { let it = Mutex<(rank: Int, isQuiet: Bool)?>(nil) }
    /// Waiting for a task raises it to the rank of whoever waits. So nobody waits for this one, and it leaves its answer in a box.
    private func rank(_ p: TaskPriority, _ ask: @escaping @Sendable () async -> String) async throws -> (rank: Int, isQuiet: Bool) {
        let box = Said(); Task.detached(priority: p) { let isQuiet = ChildRank.isQuiet, n = Int(await ask().trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1; box.it.withLock { $0 = (n, isQuiet) } }
        while true { if let x = box.it.withLock({ $0 }) { return x }; try await Task.sleep(for: .milliseconds(20)) }
    }
    @Test func aProgramHasTheRankOfWhoAsks() async throws {
        let shell: @Sendable () async -> String = { await Shell.run("/bin/sh", Self.words).out }, left: @Sendable () async -> String = { Abandon.run("/bin/sh", Self.words, limit: 20).out }
        for ask in [shell, left] {
            let quiet = try await rank(.utility, ask), background = try await rank(.background, ask), usual = try await rank(.userInitiated, ask)
            #expect(quiet.isQuiet && background.isQuiet && !usual.isQuiet)
            #expect((1...22).contains(quiet.rank) && (1...22).contains(background.rank) && usual.rank > 24, "\(quiet) \(background) \(usual)")
        }
    }
}
