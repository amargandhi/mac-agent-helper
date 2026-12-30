import Foundation
import HelperCore

/// The snapshot supplies the current reading. History is only needed for the open graph.
enum AllowanceFacts {
    static func allowance(_ w: LimitWindow, of a: AccountUsage, hue: Hue, now: Date, down: Bool) -> Allowance? {
        guard let reset = w.resetsAt, reset > now else { return nil }
        let duration = w.durationSeconds ?? (w.id == "5h" ? 18000 : w.isWeek ? 604800 : 0)
        guard duration.isFinite, duration > 0 else { return nil }
        // Round up so the chart still includes a point just read. Check every date against the exact time.
        let minute = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 60).rounded(.up) * 60)
        var it = Allowance(account: Text.safe(a.displayName, max: 320), hue: hue, provider: a.provider,
                           kind: w.isWeek ? .week : .fiveHour, from: reset.addingTimeInterval(-duration), resets: reset, now: min(minute, reset))
        it.fits = a.limits.value?.contains { $0.id == "5h" } == true ? .unknown : .free
        guard let used = w.usedPercent, used.isFinite, let read = w.readAt ?? a.limits.at,
              read >= it.from, read <= now else { return it }
        // A retained reading can already be stale before the chart's normal grace period ends.
        if down || a.stale || w.readAt != nil {
            guard read < now else { return it }
            it.hold = min(it.hold, it.now.timeIntervalSince(read).nextDown)
        }
        it.points = [.init(at: read, value: min(100, max(0, used)))]
        guard !down, !a.stale, w.readAt == nil, let pace = a.paces?.first(where: { $0.windowID == w.id }) else { return it }
        if let cap = pace.cappedBy { it.cappedUntil = a.paces?.first { $0.windowID == cap }?.resetsAt }
        if it.cappedUntil == nil { it.pace = pace }
        // What was used since the provider's last figure is part of the line, so the figure in words is the one that is drawn.
        if let u = pace.usedNow, pace.at > read, pace.at <= now, u >= used { it.points.append(.init(at: pace.at, value: min(100, u))) }
        return it
    }

    static func history(_ allowance: Allowance, points: [SeriesPoint]) -> Allowance {
        var it = allowance
        guard let read = it.points.first?.at else { return it }
        let earlier = points.filter { $0.at >= it.from && $0.at < read }
        it.points = earlier + it.points
        return it
    }

    /// For a list whose rows show one limit each: by the very time each row shows, soonest first. What is all used comes after, then old readings, then none.
    static func asShown(_ accounts: [PanelPicture.Account]) -> [PanelPicture.Account] {
        func rank(_ a: PanelPicture.Account) -> (Int, Date) {
            guard let m = a.shown ?? a.tightest ?? a.meters.first, let u = m.used else { return (3, .distantFuture) }
            return a.isOld ? (2, m.to ?? .distantFuture) : (u >= 100 ? 1 : 0, m.to ?? .distantFuture)
        }
        return accounts.enumerated().map { (rank($0.element), $0.offset, $0.element) }.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }.map(\.2)
    }
    /// For the page of accounts, which shows the week of each. What ends first is first; what is all used and what is not known come after.
    static func ordered(_ accounts: [PanelPicture.Account]) -> [PanelPicture.Account] {
        func rank(_ a: PanelPicture.Account) -> (Int, Date) {
            if let week = a.meters.first(where: { $0.id == "week" })?.allowance { return (week.isAllUsed ? 1 : week.isOld ? 2 : 0, week.resets) }
            if let five = a.meters.first(where: { $0.id == "5h" })?.allowance {
                return (five.isOld ? 2 : five.isAllUsed ? 1 : 0, five.resets)
            }
            return (2, .distantFuture)
        }
        return accounts.sorted { rank($0) < rank($1) }
    }
}
