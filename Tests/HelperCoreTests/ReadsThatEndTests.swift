import Foundation
import Testing
@testable import HelperCore

@Suite struct ReadsThatEndTests {
    static let endless = "WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<2000000000) SELECT max(x) AS m FROM n"

    @Test(.timeLimit(.minutes(1))) func aReadEndsWithItsCaller() async throws {
        let db = try Database(path: ":memory:"), t = ContinuousClock.now
        let asked = Task { try await db.run(Self.endless) }
        try await Task.sleep(for: .milliseconds(100)); asked.cancel()
        await #expect(throws: CancellationError.self) { try await asked.value }
        #expect(ContinuousClock.now - t < .seconds(10))
        // and the connection is as good as new
        #expect(try await db.run("SELECT 7 AS x").first?["x"]?.int == 7)
    }

    @Test(.timeLimit(.minutes(1))) func readsOfThoseWhoHaveGoneDoNotStart() async throws {
        let db = try Database(path: ":memory:")
        let asked = (0..<50).map { _ in Task { try await db.run(Self.endless) } }
        for t in asked { t.cancel() }
        for t in asked { await #expect(throws: CancellationError.self) { try await t.value } }
    }

    /// A write that has begun is finished, and what is read in the middle of it too.
    @Test func aWriteIsNeverCutShort() async throws {
        let db = try Database(path: ":memory:"); try await db.run("CREATE TABLE a(x)")
        let write = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await db.run("INSERT INTO a VALUES(1)")
            try await db.transaction { d in
                try d.run("INSERT INTO a SELECT 2"); let n = try d.run("SELECT count(*) AS n FROM a").first?["n"]?.int ?? 0; try d.run("INSERT INTO a VALUES(?)", [.int(n)])
            }
        }
        try await write.value
        #expect(try await db.run("SELECT count(*) AS n FROM a").first?["n"]?.int == 3)
    }
}
