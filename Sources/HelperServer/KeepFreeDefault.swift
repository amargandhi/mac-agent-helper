import Foundation
import HelperCore

/// 1.0.0 started every Mac at 15 GB to keep free, and wrote that into config.json. 1.0.1 starts at 5 (the owner, 30 Dec 2026: "change that to 5gb so its easier for others").
/// A Mac still at the old 15 that nobody chose moves to the new start once. One that somebody set, to any value, keeps it.
enum KeepFreeDefault {
    static let old = 15.0, doneKey = "drives.keep_free_default"
    static let field = "drives.keep_free_gb"

    /// Once per Mac, before anything reads the settings. Returns whether it changed the value.
    @discardableResult static func settle(_ config: ConfigStore, _ db: Database, store: SetupStore) async throws -> Bool {
        guard try await db.get(doneKey) == nil else { return false }
        let chosen = try await store.marks()[field] != nil
        let moved = try await config.edit { c -> Bool in
            guard !chosen, c.defaultKeepFreeGB == old else { return false }
            c.defaultKeepFreeGB = Config(macID: "", macTitle: "").defaultKeepFreeGB; return true
        }
        try await db.set(doneKey, moved ? "moved" : "kept"); return moved
    }
}
