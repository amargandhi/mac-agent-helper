import SwiftUI
import HelperCore

/// One allowance from its last reset to its next. The question it answers: will it all be used before it is lost?
/// All used is the aim, early or not. What deserves a look is what will be lost, by when, and whether it can still be used.
struct Allowance: Equatable, Identifiable {
    /// Can the rest still be used, when a 5-hour allowance stands in between? Worked out from how much of the week one full 5-hour allowance uses, as a range.
    enum Fits: Equatable { case yes(need: Int, fit: Int), tight(need: Int, fit: Int), no(lost: Double), unknown, free }
    enum Kind: Equatable { case fiveHour, week }
    struct Other: Equatable { var account: String, left: Double, resets: Date }
    var id: String { account + (kind == .week ? "w" : "h") }
    var account = "", hue = Hue.plain, provider = Provider.claude, kind = Kind.week, from = Date.distantPast, resets = Date.distantPast, now = Date.distantPast
    var points: [SeriesPoint] = [], hold: TimeInterval = 3960
    /// The helper's one answer about the pace. Every pace, loss and forecast here is read from it; the app works out none. nil: a helper that does not send it yet.
    var pace: LimitPace?
    /// Agents working on this account, and whether a Mac has room for one more. nil: not known, and then not said.
    var agents: Int?, fits = Fits.unknown, started: TimeInterval?, macsHaveRoom: Bool?, other: Other?

    var used: Double? { points.last { $0.value != nil && $0.at <= now }?.value ?? nil }
    var readAt: Date? { points.last { $0.value != nil && $0.at <= now }?.at }
    var left: Double { 100 - (used ?? 0) }
    var isOld: Bool { readAt.map { now.timeIntervalSince($0) > hold } ?? true }
    var isAllUsed: Bool { (used ?? 0) >= 99.5 && !isOld }
    /// Another limit of the account is all used and comes back later, so nothing of this one can be used, and nothing is said about its pace.
    var cappedUntil: Date?
    var isCapped: Bool { cappedUntil != nil && !isAllUsed }
    var length: TimeInterval { resets.timeIntervalSince(from) }
    var hours: Double { max(1 / 60, resets.timeIntervalSince(now) / 3600) }
    var elapsed: Double { min(1, max(0, now.timeIntervalSince(from) / length)) }
    /// Whether the pace of the last minutes decides, or the usual one. The helper says which.
    var isLive: Bool { pace?.basis == .live }
    var rate: Double? { pace?.pace }
    var need: Double { pace?.needed ?? left / hours }
    var allUsedSince: Date? { guard isAllUsed else { return nil }; var at: Date?; for p in points.reversed() { guard let v = p.value else { continue }; if v >= 99.5 { at = p.at } else { break } }; return at }
    /// When it is all used at this pace, and the earliest and latest that the helper's range allows.
    var allUsedAt: Date? { isAllUsed ? nil : pace?.allUsedAt }
    var allUsedRange: ClosedRange<Date>? {
        guard let at = allUsedAt, let p = pace else { return nil }
        func t(_ r: Double?) -> Date? { r.flatMap { $0 > 0 ? p.at.addingTimeInterval(min(left / $0, 9999) * 3600) : nil } }
        return min(at, t(p.paceHigh) ?? at)...max(at, t(p.paceLow) ?? resets)
    }
    /// What will be lost at the reset if the pace stays, low to high.
    var lostRange: ClosedRange<Double>? { guard let p = pace, let mid = p.leftAtReset else { return nil }; let low = min(mid, p.leftLow ?? mid); return low...max(low, p.leftHigh ?? mid) }
    /// Lost whatever the pace: more is left than every 5-hour allowance until the reset can hold.
    var must: Double { if case .no(let l) = fits, !isAllUsed { l } else { 0 } }
    var lost: Double? { if isAllUsed || isCapped { return 0 }; return pace?.leftAtReset.map { max(must, $0) } ?? (must > 0 ? must : nil) }
    enum Case { case none, old, used, few, early, onTrack, lost, tooLate }
    var situation: Case {
        if used == nil { return .none }; if isOld { return .old }; if isAllUsed { return .used }; if case .no(let l) = fits, l >= 3 { return .tooLate }; guard rate != nil, let l = lost else { return .few }
        if l >= 3 { return .lost }; guard let a = allUsedAt else { return .onTrack }
        return resets.timeIntervalSince(a) > max(600, length * 0.02) ? .early : .onTrack
    }
    private func t(_ d: Date) -> String { F.when(d, now) }
    var limitName: String { W.t(kind == .week ? "limit.week" : "limit.five") }
    private var base: [String: String] { ["account": account, "limit": limitName, "left": F.percent(left), "used": F.percent(used ?? 0), "reset": t(resets), "lost": F.percent(lost ?? 0), "span": F.span(resets.timeIntervalSince(now))] }
    var needWords: (key: String, rate: Double) { hours >= 30 ? ("day", need * 24) : ("hour", need) }
    /// Whether the rest of the week still fits into the 5-hour allowances before the reset.
    private var canWords: String? {
        func v(_ a: Int, _ b: Int) -> [String: String] { ["need": F.number(Double(a)), "fit": F.number(Double(b))] }
        return switch fits { case .yes(let a, let b): W.t("runway.can.yes", v(a, b)); case .tight(let a, let b): W.t("runway.can.tight", v(a, b)); case .no: nil; case .unknown: W.t("runway.can.unknown"); case .free: W.t("runway.can.free") }
    }
    var finding: Finding {
        var v = base; v["when"] = t(allUsedAt ?? resets); if let r = allUsedRange { v["from"] = t(r.lowerBound); v["to"] = t(min(r.upperBound, resets)) }
        v["rate"] = F.percent(needWords.rate); v["read"] = readAt.map(t)
        let next = other.map { W.t("runway.other", ["account": $0.account, "left": F.percent($0.left), "reset": t($0.resets)]) }, open = other.map { W.t("runway.button", ["account": $0.account]) }
        let under = W.t("runway.under.\(needWords.key)", v), can = kind == .fiveHour ? nil : canWords
        switch situation {
        case .none: return .init(title: W.t("runway.title.none"), under: W.t("runway.under.plain", v), sign: .unknown)
        case .old: return .init(title: W.t("runway.title.old", v), under: W.t("runway.under.plain", v), sign: .unknown)
        case .used: if let f = allUsedSince { v["when"] = t(f); v["span"] = F.span(resets.timeIntervalSince(f)) }; return .init(title: W.t("runway.title.used", v), under: W.t("runway.under.used", v), sign: .allUsed, hue: hue, advice: next, button: open)
        case .few: return .init(title: W.t("runway.title.few", v), under: under, advice: can)
        case .early: return .init(title: W.t("runway.title.early", v), under: W.t("runway.under.early", v), advice: next, button: open)
        case .onTrack: return .init(title: W.t("runway.title.ontrack", v), under: under)
        case .lost: return .init(title: W.t("runway.title.lost", v), under: under, sign: .useBy, advice: can)
        case .tooLate: v["lost"] = F.percent(must); return .init(title: W.t("runway.title.toolate", v), under: under, sign: .useBy)
        }
    }
    /// The few words beside a bar, in the menu and in lists.
    var words: String {
        var v = base; switch situation {
        case .none: return W.t("row.unknown"); case .old: v["read"] = readAt.map(t); return W.t("row.old", v); case .used: return W.t("row.used", v)
        case _ where isCapped: v["reset"] = cappedUntil.map(t); return W.t("row.capped", v)
        case .early: v["when"] = allUsedAt.map(t); return W.t("row.early", v); case .lost, .tooLate: return W.t("row.lost", v); case .few, .onTrack: return W.t("row.left", v) }
    }
    var spoken: String { situation == .none ? "\(account), \(W.t("row.unknown"))" : W.t("row.speak", base) + " " + words }
    /// The menu's two lines near a reset, in Neon's order: outcome, what is left and the time, then the paces, then only what changes a decision.
    var paceLines: (key: String, head: String, line: String) {
        let mid = rate
        var v = base; v["now"] = mid.map(F.percent); v["need"] = F.percent(need); let n = agents.flatMap { $0 > 0 ? $0 : nil }; v["agents"] = n.map { W.n("pace.agents", $0) }; v["rate"] = F.percent(need * 24); v["ago"] = started.map { F.span($0) }; v["in"] = allUsedAt.map { F.span($0.timeIntervalSince(now)) }
        func two(_ k: String, _ line: String? = nil) -> (key: String, head: String, line: String) { (k, W.t("pace.\(k).head", v), W.t("pace.\(line ?? k).line", v)) }
        if isAllUsed { return two("e") }; if must >= 1 { v["lost"] = F.percent(must); return two("g") }
        guard rate != nil else { return two("f") }; if !isLive { return two((lost ?? 0) >= 3 ? "i" : "h") }
        if pace?.code == .idle { return two("d") }
        // Without the number of agents the line speaks of the pace alone, and without an answer about the Macs it says nothing about them.
        if (lost ?? 0) >= 1 { return switch (macsHaveRoom, n) { case (true?, _?): two("a"); case (false?, _?): two("a", "a.full"); case (nil, _?): two("a", "b"); case (true?, nil): two("a", "a.plain"); case (false?, nil): two("a", "a.full.plain"); case (nil, nil): two("a", "c") } }
        return situation == .early ? two("b", n == nil ? "c" : nil) : two("c")
    }
}
