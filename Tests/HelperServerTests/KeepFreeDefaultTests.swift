import Foundation
import HelperCore
import Testing
@testable import HelperServer

/// 1.0.1 keeps 5 GB free by default, not 15. A Mac nobody set moves once; one somebody set keeps its value.
@Suite struct KeepFreeDefaultTests {
    private func rig(stored: Double?, chosen: Bool) async throws -> (ConfigStore, Database, SetupStore, URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ahk-" + UUID().uuidString.prefix(8)); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let c = try ConfigStore(url: folder.appending(path: "config.json")); try await c.update { $0.macID = "pro"; $0.macTitle = "Pro"; if let stored { $0.defaultKeepFreeGB = stored } }
        let db = try Database(path: folder.appending(path: "h.sqlite").path), store = SetupStore(db); try await store.prepare(existing: true)
        if chosen { try await db.run("INSERT INTO setup_mark VALUES(?,?,?,?)", [.text(KeepFreeDefault.field), .int(1), .text("owner"), .real(1)]) }
        return (c, db, store, folder)
    }

    @Test func newDefaultIsFive() {
        #expect(Config(macID: "mini", macTitle: "Mini").defaultKeepFreeGB == 5)
        #expect(SetupFields.byID[KeepFreeDefault.field]?.fallback == 5)
    }

    @Test func nineGBFreeWithNoSettingIsAboveTheFloor() {
        let floor = Int64(Config(macID: "air", macTitle: "Air").defaultKeepFreeGB * 1e9)
        let d = DriveInfo(id: "int", name: "Macintosh HD", kind: .internal, mountPath: "/", totalBytes: 250_000_000_000, freeBytes: 9_000_000_000, keepFreeBytes: floor)
        #expect(d.spareBytes > 0)
    }

    @Test func oldUnchosenFifteenMovesOnce() async throws {
        let (c, db, store, folder) = try await rig(stored: 15, chosen: false); defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try await KeepFreeDefault.settle(c, db, store: store))
        #expect(await c.value.defaultKeepFreeGB == 5)
        try await c.update { $0.defaultKeepFreeGB = 15 }          // set later another way: never undone again
        #expect(try await !KeepFreeDefault.settle(c, db, store: store))
        #expect(await c.value.defaultKeepFreeGB == 15)
    }

    @Test func aChosenValueIsKept() async throws {
        for v in [15.0, 20, 5, 0] {
            let (c, db, store, folder) = try await rig(stored: v, chosen: true); defer { try? FileManager.default.removeItem(at: folder) }
            #expect(try await !KeepFreeDefault.settle(c, db, store: store))
            #expect(await c.value.defaultKeepFreeGB == v)
        }
    }

    @Test func anUnchosenOtherValueIsKept() async throws {
        let (c, db, store, folder) = try await rig(stored: 12, chosen: false); defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try await !KeepFreeDefault.settle(c, db, store: store))
        #expect(await c.value.defaultKeepFreeGB == 12)
    }
}
