import HelperCore

/// Inputs available to the collector. It cannot change power, storage, VPN or backup settings.
package struct MachineReadings: Sendable {
    package let mac: MacService
    private let usage: UsageReading

    package init(mac: MacService, usage: UsageReading) {
        self.mac = mac
        self.usage = usage
    }

    package func accounts(fresh: Bool) async -> [AccountUsage] { await usage.accounts(fresh: fresh) }
    package func allowances(fresh: Bool) async -> [ProviderAllowance] { await usage.allowances(fresh: fresh) }
    package func whenChecked(_ notify: @escaping @Sendable () async -> Void) async { await usage.whenChecked(notify) }
    package func heard(_ peers: [MacSnapshot]) async { await usage.heard(peers.filter { $0.state == .live }) }

    /// An incomplete scan can add evidence of work, never a new timestamp for the list.
    /// With no positive evidence, leave the last dated list alone.
    package static func agents(_ scan: AgentScan, previous: [AgentRun]?) -> [AgentRun]? {
        if scan.complete { return scan.runs }
        guard scan.runs.contains(where: \.busy) else { return nil }
        guard let previous, !previous.isEmpty else { return scan.runs }
        let seen = Set(scan.runs.map(\.id))
        var runs = scan.runs
        for var old in previous where !seen.contains(old.id) {
            // The snapshot remains dated. Don't attach an old wait, quiet interval or load to this scan.
            old.busy = false
            old.load = nil
            runs.append(old)
        }
        return runs
    }

    package static func network(_ reading: NetworkInfo, last: Connection?) -> NetworkInfo {
        var result = reading
        if let current = reading.connection, let last, last.isSame(as: current) {
            result.connection?.since = last.since
        }
        return result
    }

    /// Only significant changes from a live reading replace a drive's confirmed free space.
    package static func updatedDrives(_ drives: [DriveInfo], free: [String: Int64]) -> [DriveInfo]? {
        var result = drives, changed = false
        for (i, drive) in drives.enumerated() {
            guard let known = drive.knownFree, let bytes = free[drive.id],
                  abs(bytes - known) >= (min(bytes, known) < 10_000_000_000 ? 200_000_000 : 1_000_000_000) else { continue }
            result[i].freeBytes = bytes
            changed = true
        }
        return changed ? result : nil
    }
}
