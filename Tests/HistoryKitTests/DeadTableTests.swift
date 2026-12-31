import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// The table of ratings was made and never written.
struct DeadTableTests {
    private func tables(_ db: Database) async throws -> Int64 {
        try #require(try await db.run("SELECT count(*) n FROM sqlite_master WHERE name='history_verdicts'").first?["n"]?.int)
    }

    @Test func aNewStoreHasNoTableOfRatings() async throws {
        let f = try Fixture()
        try await f.engine.prepare()
        #expect(try await tables(f.context.db) == 0)
    }

    @Test func theEmptyTableOfAnOlderHelperGoes() async throws {
        let f = try Fixture(), db = f.context.db
        try await db.run("CREATE TABLE history_verdicts(run TEXT PRIMARY KEY,value TEXT,relay TEXT)")
        try await f.engine.prepare()
        #expect(try await tables(db) == 0)
        // The helper before comes back: it makes the table again, and this one takes it away again.
        try await db.run("CREATE TABLE IF NOT EXISTS history_verdicts(run TEXT PRIMARY KEY,value TEXT,relay TEXT)")
        let again = HistoryEngine(f.context, roots: [f.directory], rest: 0)
        try await again.prepare()
        #expect(try await tables(db) == 0)
    }

    @Test func ratingsAnEarlierBuildSavedStay() async throws {
        let f = try Fixture(), db = f.context.db
        try await db.run("CREATE TABLE history_verdicts(run TEXT PRIMARY KEY,value TEXT,relay TEXT)")
        try await db.run("INSERT INTO history_verdicts VALUES('s','accepted',NULL)")
        try await f.engine.prepare()
        #expect(try await db.run("SELECT value FROM history_verdicts WHERE run='s'").first?["value"]?.string == "accepted")
    }
}
