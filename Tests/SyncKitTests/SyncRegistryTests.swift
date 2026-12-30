import HelperCore
import Testing
@testable import SyncKit

struct SyncRegistryTests {
    @Test func syncKeepsItsOwnReadAndBackgroundLists() {
        #expect(SyncEngine.reads.isSuperset(of: FrozenSync.reads))
        #expect(Verbs.byItself.intersection(FrozenSync.reads) == FrozenSync.byItself)
        // A read that came later is added by its row. An act never is.
        #expect(SyncEngine.reads.intersection(AccessTable.verbs) == ["storage-plan"])
        #expect(Verbs.byItself.isSubset(of: Verbs.reads))
    }
}

/// Frozen from SyncKit/SyncEngine.swift at b02ccda6.
private enum FrozenSync {
    static let reads: Set<String> = ["provider-status", "live", "now", "show", "snapshot", "series", "fit", "find", "runs", "week", "config", "storage-plan", "can",
                                              "wait", "usage", "usage-year", "usage-page", "limit-periods", "limit-facts", "capacity", "run-facts", "run-summary", "run-line", "run-words", "run-page", "setup-scan", "changes", "switch", "icon", "setup", "awake", "vpn-state", "history", "history-find", "open-account", "speed", "projects", "organise-page", "carry", "vpn-apps", "fleet-settings", "review", "reviews", "before", "export", "github", "look"]     // HelperServer's Router.reads
    static let byItself: Set = ["before", "changes", "github", "usage-page", "limit-periods", "limit-facts", "capacity", "run-page", "organise-page", "icon"]
}
