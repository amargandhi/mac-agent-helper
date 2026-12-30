import Foundation
import HelperCore
import ReplayKit

/// What the usage graphs give to a replay: times from the first reading, counts and prices. No account, Mac or project goes with them.
/// A sample without a value is a time nobody knows of. The line is broken there and never carried across it.
enum UsageReplay {
    /// A quiet account is read about once an hour, so a longer silence is not known. The same time after which its figure is called old.
    static let hold: TimeInterval = Allowance().hold

    /// A selected graph needs the climb before a recorded reset, even on a cold open.
    /// Anchor the request to that reading so a clock tick never changes its identity.
    static func historyStart(from: Date, length: TimeInterval, reset: LimitReset?) -> Date {
        guard let reset, reset.readBefore < reset.observedAt, length.isFinite, length > 0 else { return from }
        return min(from, reset.observedAt.addingTimeInterval(-length))
    }

    /// The readings of one limit over one of its own lengths, up to now. So the end of the period before is in it for as long as it is recent, with its reset.
    /// Only a reset the helper wrote down is marked. A lower figure alone can be a correction, which only breaks the line.
    static func limit(_ readings: [SeriesPoint], gaps: [ReadingGap] = [], reset: LimitReset? = nil, length: TimeInterval, now: Date) throws -> ReplayCard {
        guard length.isFinite, length > 0 else { throw ReplayError.invalidData }
        let start = now.addingTimeInterval(-length)
        let reset = reset.flatMap { $0.readBefore < $0.observedAt && $0.observedAt > start && $0.observedAt <= now ? $0 : nil }
        var all = readings.filter { p in reset.map { p.at < $0.readBefore || p.at > $0.observedAt } ?? true }
        if let r = reset { all += [.init(at: r.readBefore, value: r.usedBefore), .init(at: r.observedAt, value: r.used)] }
        // By time, and those of one moment as they were given.
        let ordered = all.enumerated().filter { $0.element.at >= start && $0.element.at <= now }
            .sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)

        var samples: [ReplayCard.Sample] = [], first: Date?, last: (at: Date, used: Double)?, isBroken = false, hasGap = false
        for p in ordered {
            guard let used = p.value, used.isFinite, (0...100).contains(used) else { isBroken = last != nil; continue }
            let origin = first ?? p.at, isReset = p.at == reset?.observedAt
            if let last {
                guard p.at > last.at else { continue }
                // Use only rises within a period, so two equal readings with silence between them do say what was there.
                let isSilent = p.at.timeIntervalSince(last.at) > hold && used != last.used
                if isBroken || isSilent || (used < last.used && !isReset) || gaps.contains(where: { $0.from < p.at && $0.to > last.at }) {
                    samples.append(.init(seconds: middle(last.at, p.at).timeIntervalSince(origin))); hasGap = true
                }
            }
            samples.append(.init(seconds: p.at.timeIntervalSince(origin), used: used, reset: isReset))
            first = origin; last = (p.at, used); isBroken = false
        }
        guard samples.count(where: { $0.used != nil }) > 1, let end = samples.last?.seconds, end > 0 else { throw ReplayError.noData }
        return try ReplayCard(metric: .usage, samples: level(samples), partial: hasGap, duration: end)
    }

    /// One day or hour of a report. `value` is nil where nothing was counted, or where nothing has a price.
    struct Slot: Equatable { var from: Date, to: Date, value: Double? }

    /// What had been used by the end of each day or hour. It starts at nothing where the counting starts, and an uncounted one is a gap.
    static func totals(_ slots: [Slot], metric: ReplayMetric, tokens: Int? = nil, usd: Double? = nil, partial: Bool) throws -> ReplayCard {
        guard metric == .tokens || metric == .spend else { throw ReplayError.invalidData }
        guard let begin = slots.firstIndex(where: { $0.value != nil }), let finish = slots.lastIndex(where: { $0.value != nil }) else { throw ReplayError.noData }
        let origin = slots[begin].from
        func sample(_ seconds: Double, _ sum: Double) -> ReplayCard.Sample {
            metric == .tokens ? .init(seconds: seconds, tokens: Int(sum.rounded())) : .init(seconds: seconds, usd: sum)
        }
        var samples = [sample(0, 0)], sum = 0.0, isBroken = false
        for slot in slots[begin...finish] {
            guard let value = slot.value else { isBroken = true; continue }
            guard value.isFinite, value >= 0, sum + value < 9e15 else { throw ReplayError.invalidData }
            let a = slot.from.timeIntervalSince(origin), b = slot.to.timeIntervalSince(origin), before = samples[samples.count - 1].seconds
            if isBroken, a > before { samples += [.init(seconds: (before + a) / 2), sample(a, sum)] }
            sum += value; isBroken = false
            // An hour that has only begun ends where the last one did.
            if b <= samples[samples.count - 1].seconds { samples.removeLast(); samples.append(sample(max(a, before), sum)) } else { samples.append(sample(b, sum)) }
        }
        guard sum > 0, let end = samples.last?.seconds, end > 0 else { throw ReplayError.noData }
        return try ReplayCard(metric: metric, samples: samples, totalTokens: metric == .tokens ? Int(sum.rounded()) : tokens, estimatedUSD: usd,
                              partial: partial || slots.contains { $0.value == nil }, duration: end)
    }

    private static func middle(_ a: Date, _ b: Date) -> Date { a.addingTimeInterval(b.timeIntervalSince(a) / 2) }
    /// A week has thousands of readings and most repeat the last one. Between two equal ones the line is the same without them.
    private static func level(_ all: [ReplayCard.Sample]) -> [ReplayCard.Sample] {
        all.indices.filter { i in
            guard i > 0, i < all.count - 1, let used = all[i].used, !all[i].reset, !all[i + 1].reset else { return true }
            return all[i - 1].used != used || all[i + 1].used != used
        }.map { all[$0] }
    }
}
