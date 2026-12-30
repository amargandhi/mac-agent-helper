import Foundation
import HelperCore

/// Decide when to check a destination or retry a transfer without touching the drive.
package enum BackupSchedule {
    package static func check(_ status: CopiesStatus, lastLook: Date?, now: Date = Date()) -> (look: Bool, away: Bool) {
        let away = ["drive", "move"].contains(status.waitingFor?.what) || status.counts.waiting > 0
            || ["drive", "move"].contains(status.backup?.waitingFor?.what) || status.originals?.waitingFor == "away"
        return (away || lastLook.map { now.timeIntervalSince($0) > 600 } ?? true, away)
    }

    package static func needsRetry(_ status: CopiesStatus) -> Bool {
        if status.failed || status.job?.state == "interrupted" { return true }
        guard let backup = status.backup, !["drive", "move"].contains(backup.waitingFor?.what) else { return false }
        // Status reads retry missing counts themselves. A failed count calls for no file transfers.
        return backup.waitingFor != nil || backup.behind > 0 || backup.problems.contains { $0.id != "counts" }
    }

    package static func checkCarry(_ status: CarryStatus, saved: Date, lastLook: Date?, now: Date = Date()) -> Bool {
        guard let lastLook, status.left != nil else { return true }
        return saved > lastLook || now.timeIntervalSince(lastLook) > 600
    }

    /// A fresh request can shorten the wait for another Mac. Files already held there
    /// wait ten minutes for its drive, even if somebody asks again.
    package static func carryDue(_ status: CarryStatus, asked: Bool, lastTry: Date?, now: Date = Date()) -> Bool {
        let since = lastTry.map { now.timeIntervalSince($0) } ?? .infinity
        guard (status.left?.files ?? 0) > 0 else { return status.held.files > 0 && since > 600 }
        if status.wait?.isMoment ?? true { return since > 0 }
        return since > (asked ? 60 : 300)
    }
}
