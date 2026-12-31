import Foundation
import HelperCore

/// Only periodic upkeep and status reads. Commands such as move, restore and VPN configuration
/// remain with the request handler after its permission checks.
package struct Maintenance: Sendable {
    private let power: PowerMaintenance
    private let storage: StorageMaintenance
    private let backup: BackupReading
    private let proxy: ProxyReading
    private let copies: CopyStatusReading?

    package init(power: PowerMaintenance, storage: StorageMaintenance, backup: BackupReading, proxy: ProxyReading, copies: CopyStatusReading?) {
        self.power = power
        self.storage = storage
        self.backup = backup
        self.proxy = proxy
        self.copies = copies
    }

    package var conditions: ConditionWatching? { power as? ConditionWatching }
    package var needsFeed: Bool { power is AwakeService }
    package func feed(_ value: AwakeFeed) async { await (power as? AwakeService)?.feed(value) }
    package func awakeChanges() async -> AsyncStream<Void>? { await (power as? AwakeService)?.changes() }
    package var sleep: SleepKeeping? { power as? SleepKeeping }
    package func expireHolds(busy: Bool) async -> [Hold] { await power.tick(agentsBusy: busy) }
    package func awakeStatus() async -> AwakeStatus { await power.status() }
    package func reconcileStorage() async -> [EventItem] { await storage.tick() }
    package func storageStatus() async -> StorageStatus { await storage.status() }
    package func vpnStatus(check: Bool) async -> ProxyStatus { await proxy.status(check: check) }
    package var hasCopies: Bool { copies != nil }
    package func copiesStatus() async -> CopiesStatus? { await copies?.status() }
    package func backupStatus() async -> BackupStatus { await backup.status() }

    /// How the copies look to screens and Macs that only know the older backup.
    package static func backup(_ s: CopiesStatus, on: Bool, paused: Bool) -> BackupStatus {
        let n = s.counts, rows = Provider.allCases.compactMap { p -> BackupSource? in
            guard s.kinds.contains(where: { $0.provider == p && $0.kept }) else { return nil }
            let k = s.byProvider[p.rawValue]; return BackupSource(id: p.rawValue, title: p.title, found: (k?.saved ?? 0) + (k?.left ?? 0), saved: k?.saved ?? 0, skipped: 0, oldestUnprotected: (k?.left ?? 0) > 0 ? s.gap?.from : nil, verifiedTo: s.lastChecked, error: s.problems.first { $0.provider == p }?.text) }
        let second = s.backup?.secondCopyIssue
        let health: Health
        if !on || paused { health = .unknown }
        else if !s.problems.isEmpty || second?.health == .problem { health = .problem }
        else if s.waitingFor != nil || s.failed || n.uncopied > 0 { health = .warning }
        else { health = second?.health ?? (s.lastChecked == nil ? .unknown : .ok) }
        let bad = s.problems.first?.text ?? s.waitingFor?.text ?? second?.message
        var out = BackupStatus(running: s.progress != nil, destination: s.place.map { "\($0.title)" }, lastFinished: s.lastChecked, sources: rows, health: health,
                            message: !on ? BackupStatus.stoppedWords : paused ? BackupStatus.pausedWords : bad ?? (n.items == 0 ? (s.lastChecked == nil ? "Nothing saved yet." : "No chats found yet.") : "\(n.items == 1 ? "1 saved file" : "\(n.items) saved files") checked."))
        out.move = (s.move ?? s.backup?.move).map { var m = $0; m.paused = on && paused ? true : nil; return m }
        return out
    }
}

extension BackupState {
    /// Required integer fields can contain earlier totals or defaults when a read fails.
    package var countsUnavailable: Bool { problems.contains { $0.id == "counts" || $0.id == "state" } }

    /// The same assessment for the older snapshot and the detailed history report.
    package var secondCopyIssue: (state: String, health: Health, message: String)? {
        if let problem = problems.first(where: { $0.id != "behind" }) {
            return ("incomplete", .problem, problem.text)
        }
        if let wait = waitingFor { return ("waiting", .warning, wait.text) }
        if let problem = problems.first { return ("incomplete", .warning, problem.text) }
        if behind > 0 || counts.uncopied > 0 { return ("incomplete", .warning, "Some files still need a second copy.") }
        if lastChecked == nil { return ("waiting", .unknown, "The second copy has not been checked yet.") }
        return nil
    }
}
