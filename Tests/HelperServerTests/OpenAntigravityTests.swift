import Foundation
import HelperCore
import SQLite3
import Testing
@testable import HelperServer

struct OpenAntigravityTests {
    /// Its transcripts name no folder. The database beside them does.
    @Test func itsLatestProjectsAreOffered() async throws {
        let home = URL(fileURLWithPath: FileManager.default.temporaryDirectory.appending(path: "ag-" + UUID().uuidString).path), fm = FileManager.default; defer { try? fm.removeItem(at: home) }
        let root = home.appending(path: ".gemini/antigravity-cli"), chats = root.appending(path: "conversations"); try fm.createDirectory(at: chats, withIntermediateDirectories: true)
        let db = try Database(path: home.appending(path: "t.sqlite").path); try await db.run("CREATE TABLE history_runs(path TEXT,tool TEXT,last_seen REAL)")
        for (i, name) in ["Documents/Pond", "Documents/Red barn", "gone"].enumerated() {
            let link = Array(("file:///made/up/" + name.replacingOccurrences(of: " ", with: "%20")).utf8), n = link.count, blob: [UInt8] = [10] + size(n + 1 + size(n).count) + [10] + size(n) + link
            var p: OpaquePointer?, s: OpaquePointer?; #expect(sqlite3_open(chats.appending(path: "c\(i).db").path, &p) == SQLITE_OK); defer { sqlite3_exec(p, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil); sqlite3_close(p); for e in ["-wal", "-shm"] { try? fm.removeItem(atPath: chats.path + "/c\(i).db" + e) } }
            sqlite3_exec(p, "PRAGMA journal_mode=WAL; CREATE TABLE trajectory_metadata_blob(id text,data blob)", nil, nil, nil); sqlite3_prepare_v2(p, "INSERT INTO trajectory_metadata_blob VALUES('main',?)", -1, &s, nil)
            blob.withUnsafeBytes { _ = sqlite3_bind_blob(s, 1, $0.baseAddress, Int32($0.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }; #expect(sqlite3_step(s) == SQLITE_DONE); sqlite3_finalize(s)
            try await db.run("INSERT INTO history_runs VALUES(?,'antigravity',?)", [.text(root.path + "/brain/c\(i)/.system_generated/logs/transcript_full.jsonl"), .real(Double(1000 + i))])
        }
        let r = await OpenProjects.recent(.antigravity, folder: home.path + "/.gemini", db: db, home: "/made/up")
        #expect(r.map(\.path) == ["/made/up/Documents/Red barn", "/made/up/Documents/Pond"] && r.allSatisfy { $0.chats == true })
    }
    private func size(_ n: Int) -> [UInt8] { n < 128 ? [UInt8(n)] : [UInt8(n & 127 | 128), UInt8(n >> 7)] }
}
