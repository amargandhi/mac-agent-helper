import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct JoinBatchTests {
    /// Thousands of old chats are joined in large groups while each is quick, and in small ones as soon as the database is held for long.
    @Test func groupsGrowOnlyWhileTheyAreQuick() {
        func groups(_ runs: Int, _ each: Double) -> [Int] {
            var left = runs, size = 20, all: [Int] = []
            while left > 0 { let n = min(size, left); all.append(n); left -= n; size = HistoryEngine.together(after: size, Double(n) * each) }
            return all
        }
        #expect(groups(1000, 0.0001) == [20, 40, 80, 160, 160, 160, 160, 160, 60])
        #expect(groups(1000, 0.01).allSatisfy { $0 == 20 })
        // One millisecond each: none holds the database for longer than a twentieth of a second.
        #expect(groups(1000, 0.001).allSatisfy { $0 <= 40 })
        #expect(HistoryEngine.together(after: 160, 3) == 80)
        #expect(HistoryEngine.together(after: 20, 3) == 20)
    }
    /// However many go in together, each run says the same as when it is joined by itself.
    @Test func aGroupSaysTheSameAsOneByOne() async throws {
        var said: [[String]] = []
        for apart in [true, false] {
            let m = try await UsageMac(), made = try await MadeUse(m), start = 1_777_629_600.0
            try await made.store.change { db in for i in 0..<700 { try made.add(Int64(i) &* 6364136223846793005, start + Double(i % 13) * 61 + Double(i), run: "run\(i % 230)", folder: "f\(i % 7)", account: "a\(i % 3)", tokens: Int64(i), db) } }
            let runs = try await m.context.db.run("SELECT run FROM run_dirty ORDER BY run").compactMap { $0["run"]?.int }; #expect(runs.count == 230)
            if apart { let c = await m.engine.usageCounter(); for r in runs { _ = try await m.engine.join(c, until: ProcessInfo.processInfo.systemUptime + 20, rest: 0, waiting: false, only: [r], at: start + 9000) } }
            #expect(await !m.engine.joinRuns(nil, deadline: 60, rest: 0, at: start + 9000)); #expect(try await m.context.db.run("SELECT 1 x FROM run_dirty").isEmpty)
            // `id` only numbers the rows in the order they were first saved.
            said.append(try await m.context.db.run("SELECT n.text name,f.* FROM run_fact f JOIN usage_name n ON n.id=f.run ORDER BY f.run").map { r in r.filter { $0.key != "id" }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ") }); #expect(said.last?.count == 230)
        }
        #expect(said[0] == said[1])
    }
}
