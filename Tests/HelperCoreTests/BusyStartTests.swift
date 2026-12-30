import Foundation
import SQLite3
import Testing
@testable import HelperCore

/// Another program can hold the file for a moment, such as a backup or a test. The helper waits for it instead of leaving.
@Suite struct BusyStartTests {
    @Test func openingWaitsForWhoeverHoldsTheFile() async throws {
        let d = FileManager.default.temporaryDirectory.appending(path: "busy-" + UUID().uuidString); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: d) }
        let path = d.appending(path: "a.sqlite").path; do { let first = try Database(path: path); try await first.set("a", "1") }
        // No other connection is open, so taking the file out of WAL and holding it stops every reader too.
        var db: OpaquePointer?; #expect(sqlite3_open(path, &db) == SQLITE_OK); #expect(sqlite3_exec(db, "PRAGMA journal_mode=DELETE; BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK)
        nonisolated(unsafe) let held = db; let end = Task.detached { try? await Task.sleep(for: .milliseconds(700)); sqlite3_exec(held, "COMMIT", nil, nil, nil); sqlite3_close(held) }
        let began = Date(), late = try Database(path: path); #expect(Date().timeIntervalSince(began) > 0.3); #expect(try await late.get("a") == "1"); await end.value
    }
}
