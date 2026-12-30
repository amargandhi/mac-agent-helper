import Foundation
import HelperCore

/// Evidence for a single button press. Fleet revisions also change for unrelated
/// activity, and a provider can leave one window out of a newer answer.
struct UsageRefresh {
    enum Result: Equatable {
        case updated, partial, unchanged, partialUnchanged, unavailable, failed, waiting

        var words: String {
            switch self {
            case .updated: say("UsageRefresh.updated")
            case .partial: say("UsageRefresh.partial")
            case .unchanged: say("UsageRefresh.unchanged")
            case .partialUnchanged: say("UsageRefresh.partialUnchanged")
            case .unavailable: say("UsageRefresh.unavailable")
            case .failed: say("UsageRefresh.failed")
            case .waiting: say("UsageRefresh.waiting")
            }
        }
    }

    private struct Meter: Hashable {
        let account: String
        let window: String
    }

    private let started: Date
    private var previous: [Meter: Date] = [:]

    init(_ fleet: FleetSnapshot?, at start: Date = Date()) {
        started = start
        for account in fleet?.accounts ?? [] {
            for window in account.limits.value ?? [] {
                guard let date = window.readAt ?? account.limits.at else { continue }
                let key = Meter(account: account.id, window: window.id)
                previous[key] = max(previous[key] ?? date, date)
            }
        }
    }

    /// Compare the readings the app can actually show, including a real 0%.
    /// Neither a changed percentage nor a successful request proves a new reading.
    func result(_ outcome: Outcome, fleet: FleetSnapshot?, at now: Date = Date()) -> Result {
        guard outcome == .complete || outcome == .partial, let fleet else { return .failed }
        var partial = outcome == .partial || fleet.macs.contains { $0.state != .live || $0.accountsUnread == true }
        var current = false, advanced = false, unchanged = false
        var remaining = previous
        for account in fleet.accounts {
            guard account.limits.state == .live, let date = account.limits.at,
                  let windows = account.limits.value, !windows.isEmpty else { partial = true; continue }
            for window in windows {
                guard window.isCurrent(at: now), let used = window.usedPercent, (0...100).contains(used) else {
                    partial = true
                    continue
                }
                current = true
                let key = Meter(account: account.id, window: window.id)
                remaining.removeValue(forKey: key)
                if previous[key].map({ date > $0 }) ?? (date >= started) { advanced = true }
                else { unchanged = true }
            }
        }
        guard current else { return .unavailable }
        if !remaining.isEmpty { partial = true }
        guard advanced else { return partial ? .partialUnchanged : .unchanged }
        return partial || unchanged ? .partial : .updated
    }
}
