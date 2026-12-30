import Foundation
import Synchronization
import Testing
@testable import HelperCore
@testable import HelperServer

@Suite struct DamageFoundTests {
    /// A damaged page that nobody has read says nothing. The daily copy reads every page, and what it finds must lead to a repair now and not at the next start by chance.
    @Test func theDailyCopyTellsOfDamageNobodyHasRead() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let file = r.folder.appending(path: "h.sqlite"), told = Mutex<Int32?>(nil), db = await r.hub.ctx.db
        db.damage.whenFound { c in told.withLock { $0 = c } }
        try await db.run("CREATE TABLE cold(id INTEGER PRIMARY KEY, body BLOB)")
        try await db.run("WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<2000) INSERT INTO cold SELECT x,zeroblob(900) FROM n")
        try await db.run("PRAGMA wal_checkpoint(TRUNCATE)")
        let size = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int), h = try FileHandle(forWritingTo: file)
        for page in (size / 4096 - 40)..<(size / 4096 - 30) { try h.seek(toOffset: UInt64(page * 4096)); try h.write(contentsOf: Data(repeating: 0x99, count: 4096)) }
        try h.close()
        #expect(told.withLock { $0 } == nil)
        try await r.hub.thin()
        #expect(told.withLock { $0 } == 11)
        #expect(!FileManager.default.fileExists(atPath: file.path + ".backup"), "a copy of a damaged file must not take the place of a sound one")
    }
}
