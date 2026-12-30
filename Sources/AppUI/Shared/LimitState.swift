import Foundation
import HelperCore

extension LimitWindow {
    /// The two limits everybody has by a key, any other by the name its provider gives it.
    var words: String { switch id { case "5h": DashWords.fiveHours; case "week": DashWords.week; default: Text.safe(title, max: 40) } }
    /// The same in a word or two, beside a figure in a row. A limit of one model is called by that model.
    var short: String {
        if let m = Self.only(id) { return Text.safe(m.prefix(1).uppercased() + m.dropFirst(), max: 10) }
        let d = durationSeconds ?? 0
        return id == "5h" || abs(d - 18_000) < 1_800 ? say("Panel.limit.short.five") : id == "week" || abs(d - 604_800) < 60_480 ? say("Panel.limit.short.week") : Text.safe(title, max: 10)
    }
    /// Points used beyond the share of the window gone. nil when either is unknown.
    func ahead(at now: Date = Date()) -> Double? { guard !resetPassed(at: now), let u = usedPercent, let e = elapsedPercent(at: now) else { return nil }; return u - e }
    var isWeek: Bool { (durationSeconds ?? 0) >= 6 * 86400 || id.hasPrefix("week") }
}
extension AccountUsage {
    var stale: Bool { limits.state != .live }
    var fiveHour: LimitWindow? { let w = limits.value ?? []; return w.first { $0.id == "5h" } ?? w.first { !$0.isWeek } }
    var week: LimitWindow? { let w = limits.value ?? []; return w.first { $0.id == "week" } ?? w.first(where: \.isWeek) }
}
