import Foundation

/// Attribution at the provider's reading, never the forecast. All shares are percentage
/// points of the whole limit. The three breakdowns describe the same work.
public struct LimitShare: Codable, Hashable, Sendable {
    public enum Why: String, Codable, Sendable {
        case oldReading, macAway, countBehind, unknownAccount, noPrice, changed, notLearned, withinDoubt, unavailable
    }
    public struct Rise: Codable, Hashable, Sendable {
        public var from, to: Date, points: Double
        package init(from: Date, to: Date, points: Double) { self.from = from; self.to = to; self.points = points }
    }
    public struct Part: Codable, Hashable, Sendable {
        public var name: String, points: Capacity.Range
    }
    public var why: Why?
    public var from, readAt: Date?
    public var used: Double?, cleanWindows: Int?
    public var fullWork, explained, other: Capacity.Range?
    public var byMac, byProject, byModel: [Part]?
    public var quietRises: [Rise]?
    public var cleanPairs: Int?, otherMinimum: Double?
    public var hasOther: Bool { other != nil || (otherMinimum ?? 0) > 0 }

    /// A period containing only part of a week needs its own observed rise.
    package func evidence(from start: Date, to end: Date) -> LimitShare? {
        guard hasOther else { return nil }
        if let from, let readAt, from >= start, readAt <= end { return self }
        let inside = quietRises?.filter { $0.from >= start && $0.to <= end } ?? []
        guard let first = inside.first, let last = inside.last else { return nil }
        var part = LimitShare(why: .notLearned)
        part.from = first.from; part.readAt = last.to
        part.include(inside)
        return part
    }

    /// Disjoint intervals. Allow one point of rounding at each end, even
    /// where two intervals touch. A lower bound supplies no central estimate.
    package mutating func include(_ rises: [Rise]) {
        quietRises = rises
        let minimum = rises.reduce(0) { $0 + max(0, $1.points - 2) }
        guard minimum > 0 else { return }
        otherMinimum = minimum
        if let fit = other, fit.middle >= minimum {
            other?.low = max(fit.low, minimum)
        } else {
            other = nil
            if (explained?.middle ?? 0) + minimum > (used ?? 0) {
                explained = nil; byMac = nil; byProject = nil; byModel = nil
            }
        }
        why = nil
    }
    public init(why: Why) { self.why = why }

    package struct Work: Sendable {
        package var mac: String, project: String, model: String, weight: Double
        package init(mac: String, project: String, model: String, weight: Double) {
            self.mac = mac; self.project = project; self.model = model; self.weight = weight
        }
    }
}

extension WindowMath {
    /// The caller has checked the account, plan, length and coverage of each finished window.
    /// Only independently checked, disjoint pairs may come from the open week.
    package static func share(account: String, from: Date, readAt: Date, used: Double, samples: [WindowSample],
                              work: [LimitShare.Work], pairs: [WindowSample] = []) -> LimitShare {
        var result = LimitShare(why: .notLearned)
        result.from = from; result.readAt = readAt; result.used = used
        let own = samples.filter { $0.account == account && $0.resetsAt <= from && $0.isClean && $0.size.isFinite && $0.size > 0 }
        result.cleanWindows = own.count
        let short = pairs.filter { $0.account == account && $0.hitAt <= readAt && $0.isClean && $0.size.isFinite && $0.size > 0 }
        result.cleanPairs = short.count
        let evidence = own + short
        guard let fit = size(evidence, account: account), fit.low > 0, fit.high.isFinite else { return result }
        // Keep even the outer observations in the doubt. A recent change of size is
        // indistinguishable from a change in how many requests were counted.
        // Pairs span at least 14 points. Widen their scale by the full
        // two-point reading error in either direction, even for longer pairs.
        let low = min(fit.low, own.map(\.size).min() ?? fit.low, (short.map(\.size).min() ?? .infinity) * 14 / 16)
        let high = max(fit.high, own.map(\.size).max() ?? fit.high, (short.map(\.size).max() ?? 0) * 14 / 12)
        result.fullWork = .init(middle: fit.work, low: low, high: high)
        guard high <= low * 1.5 else { return result }
        let total = work.reduce(0) { $0 + $1.weight }
        guard total.isFinite, total >= 0, (0...100).contains(used) else { return result }
        guard used == 100 || 100 * total / high <= used + 2 else { result.why = .withinDoubt; return result }
        func points(_ weight: Double) -> Capacity.Range {
            .init(middle: min(used, 100 * weight / fit.work), low: min(used, 100 * weight / high), high: min(used, 100 * weight / low))
        }
        // A clipped figure (including 100%) can only reduce the attributed work.
        // Never scale the requests up to fill the unexplained part.
        let known = points(total)
        func parts(_ key: KeyPath<LimitShare.Work, String>) -> [LimitShare.Part] {
            var sums: [String: Double] = [:]
            for item in work { sums[item[keyPath: key], default: 0] += item.weight }
            return sums.map { name, weight in
                let fraction = total > 0 ? weight / total : 0
                return LimitShare.Part(name: name, points: .init(middle: known.middle * fraction, low: known.low * fraction, high: known.high * fraction))
            }.sorted { $0.points.middle == $1.points.middle ? $0.name < $1.name : $0.points.middle > $1.points.middle }
        }
        result.explained = known
        result.byMac = parts(\.mac); result.byProject = parts(\.project); result.byModel = parts(\.model)
        // Allow one point for each end of a rounded provider reading.
        let rest = used - known.middle, least = used - known.high - 2
        if rest == 0 { result.why = nil; return result }
        guard least > 1 else { result.why = .withinDoubt; return result }
        result.why = nil
        result.other = .init(middle: rest, low: least, high: min(used, used - known.low + 2))
        return result
    }
}
