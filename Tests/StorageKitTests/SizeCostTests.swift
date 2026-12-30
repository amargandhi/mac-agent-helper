import Foundation
import Testing
@testable import StorageKit

/// The sizes under Storage are asked for every half minute. Going through a folder is not.
@Suite(.serialized) struct SizeCostTests {
    @Test func aLargeFolderIsCountedLessOften() {
        #expect(StorageEngine.pause(afterCounting: 0) == 600 && StorageEngine.pause(afterCounting: 0.02) == 600)
        #expect(abs(StorageEngine.pause(afterCounting: 0.1) - 2000) < 1 && StorageEngine.pause(afterCounting: 5) == 3600)
    }
    @Test func aFolderIsGoneThroughOnlyWhenItsSizeIsOld() async throws {
        let b = try await Bench(), e = b.engine
        let first = try #require(await e.status().stores.first { $0.id == store }), all = await e.counts; #expect(first.files > 0 && first.bytes > 0 && all > 0)
        try Data("another".utf8).write(to: URL(fileURLWithPath: b.projects + "/one/new.jsonl"))
        for _ in 0..<20 { _ = await e.status() }; #expect(await e.counts == all)
        // A folder that took long is left alone after eleven minutes, and counted after an hour.
        await e.pretend(store, pause: 3600, age: 660); _ = await e.status(); #expect(await e.counts == all)
        await e.pretend(store, pause: 3600, age: 3700); _ = await e.status()
        for _ in 0..<200 where await e.counts == all { try await Task.sleep(for: .milliseconds(20)) }; #expect(await e.counts == all + 1)
        for _ in 0..<200 where await e.state(first.spec).files == first.files { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await e.status().stores.first { $0.id == store }?.files == first.files + 1)
    }
}
private extension StorageEngine { func pretend(_ id: String, pause: TimeInterval, age: TimeInterval) { countPause[id] = pause; states[id]?.countedAt = Date().addingTimeInterval(-age) } }
