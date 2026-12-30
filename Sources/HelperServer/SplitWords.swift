import Foundation
import HelperCore

/// Every line `usage-split` says. Written by Neon: the project’s own notes.
enum SplitWords {
    static let noHistory = "This helper cannot read usage history."
    static let needAccount = "Name the account."
    static let noLimits = "No limits have been read for that account."
    static let noWindow = "That account has no limit with that name."
    static let tooLong = "That range is too long. Use 92 days or less."
    static let badStep = "--by takes hour or day."
    static let tooMany = "Too many hours to list. Use days."
    // %1$@ account, %2$@ limit, %3$@ the time, %4$@ points
    static let rose = "%1$@, %2$@, %3$@: the limit rose by %4$@ percentage points."
    static let noRise = "%1$@, %2$@, %3$@: the limit did not rise."
    static let notRead = "%1$@, %2$@, %3$@: the limit was not read in this time."
    // %1$@ Mac, %2$@ points
    static let mac = "%1$@: %2$@ percentage points of the limit."
    static let someMac = "Mac not known: %1$@ percentage points of the limit."
    static let unassigned = "Account not known: %1$@ percentage points of the limit."
    // %1$@ points, %2$@ low, %3$@ high
    static let other = "Elsewhere: %1$@ percentage points of the limit (%2$@ to %3$@)."
    static let otherAtLeast = "Elsewhere: at least %1$@ percentage points of the limit."
    static let otherUnknown = "Elsewhere: not known."
    static let why: [UsageSplit.Why: String] = [.noReading: "The limit was not read for part of this time.", .notLearned: "How much work 1% of this limit takes has not been learnt yet, so only use when no Mac made a request is counted as elsewhere.", .macsUnread: "Requests from some Macs have not been read yet, so what came from elsewhere is not known for all of this time.", .reset: "The limit reset while it was not being read, so part of the rise is not known.", .unpriced: "Some requests used models with no known price, so they could not be weighed."]
    // %1$@ the Macs
    static let unread = "Requests from %1$@ have not been read yet."
    static let missed = "Some chats on %1$@ could not be read. Any use in them is counted as elsewhere."

    // %1$@ account, %2$@ points elsewhere, %3$@ points it rose
    static let weekOther = "%1$@: %2$@ of %3$@ percentage points of the weekly limit came from elsewhere."
    static let weekNone = "%1$@: all %3$@ percentage points of the weekly limit were used on these Macs."
    static let weekAtLeast = "%1$@: at least %2$@ of %3$@ percentage points of the weekly limit came from elsewhere."
    static let weekUnknown = "%1$@: the weekly limit rose by %3$@ percentage points; how much came from elsewhere is not known."
    static func week(_ s: UsageSplit, account a: AccountUsage) -> String {
        let name = "\(a.provider.title) \(Say.quote(a.displayName, max: 40))", t = s.total, rose = points(t.rose ?? 0)
        if t.why == nil, let o = t.other { return o == 0 ? fill(weekNone, name, "0", rose) : fill(weekOther, name, points(o), rose) }
        if let low = t.why == .notLearned ? t.otherLow : t.other, low > 0 { return fill(weekAtLeast, name, points(low), rose) }
        return fill(weekUnknown, name, "", rose)
    }
    static func fill(_ s: String, _ v: String...) -> String {
        var out = s; for (i, x) in v.enumerated() { out = out.replacingOccurrences(of: "%\(i + 1)$@", with: x) }; return out
    }
    static func points(_ v: Double) -> String { String(format: "%.1f", v) }

    static func text(_ s: UsageSplit, account a: AccountUsage, window w: LimitWindow) -> String {
        let name = "\(a.provider.title) \(Say.quote(a.displayName, max: 40))", f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short
        let time = "\(f.string(from: s.from)) – \(f.string(from: s.to))"
        var lines: [String] = []
        guard let rose = s.total.rose else { return fill(notRead, name, Text.safe(w.title, max: 40), time) }
        lines.append(rose == 0 ? fill(noRise, name, Text.safe(w.title, max: 40), time) : fill(self.rose, name, Text.safe(w.title, max: 40), time, points(rose)))
        let titles = s.titles ?? [:]
        for (m, v) in (s.total.macs ?? [:]).sorted(by: { $0.value > $1.value }) where v > 0 {
            lines.append(m.isEmpty ? fill(someMac, points(v)) : fill(mac, Say.quote(titles[m] ?? m, max: 40), points(v)))
        }
        if let u = s.total.unassigned, u > 0 { lines.append(fill(unassigned, points(u))) }
        if s.total.why == nil, let o = s.total.other {
            lines.append(fill(other, points(o), points(s.total.otherLow ?? o), points(s.total.otherHigh ?? o)))
        } else if let low = s.total.otherLow, low > 0 {
            lines.append(fill(otherAtLeast, points(low)))
        } else if rose > 0 { lines.append(otherUnknown) }
        if let why = s.total.why, let line = self.why[why] { lines.append(line) }
        if let u = s.unread { lines.append(fill(unread, u.map { Say.quote(titles[$0] ?? $0, max: 40) }.joined(separator: ", "))) }
        if let m = s.missed { lines.append(fill(missed, m.map { Say.quote(titles[$0] ?? $0, max: 40) }.joined(separator: ", "))) }
        return lines.joined(separator: "\n")
    }
}
