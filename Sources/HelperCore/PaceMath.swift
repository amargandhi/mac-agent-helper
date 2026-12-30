import Foundation

public enum PaceMath {
    public static func work(_ f: PaceFacts, now: Date = Date()) -> LimitPace {
        var p = LimitPace(windowID: f.windowID, code: .unknown, at: now)
        p.readAt = f.readAt; p.resetsAt = f.resetsAt
        if let turn = f.turnsAt, let by = valid(f.turnsBy), by > 0, let reset = f.resetsAt, now < turn, turn < reset {
            p.turnsAt = turn; p.turnsBy = by
        }
        func unknown(_ why: LimitPace.Why) -> LimitPace { p.why = why; return p }
        guard let used = valid(f.used), let read = f.readAt else { return unknown(.noReading) }
        if used >= 100, f.resetsAt.map({ $0 > now }) ?? true {
            p.code = .usedUp; p.usedNow = 100; p.left = 0; p.leftAtReset = 0; return p
        }
        guard let reset = f.resetsAt else {
            p.usedNow = used; p.left = max(0, 100 - used); return unknown(.noReset)
        }
        guard reset > now else { return unknown(.oldReading) }
        let seconds = reset.timeIntervalSince(now), h = seconds / 3600, age = now.timeIntervalSince(read)
        let w = h <= 1 ? 1 : (1 + 3 * (1 - exp(-(h - 1) / 3))) / h
        let basis: LimitPace.Basis = w >= 0.5 ? .live : .usual
        let live: Double?, usedNow: Double, idle: Bool
        var settles: Date?
        if let t = f.tokens {
            p.source = .tokens
            guard age <= 6 * 3600 else { return unknown(.oldReading) }
            guard let since = valid(t.sinceReading) else { return unknown(.noReading) }
            usedNow = min(99.9, used + since)
            if seconds <= 22 * 60 { live = valid(t.last15) }
            else if seconds <= 45 * 60 || t.last5 > 3 * t.last60 { live = valid(t.last30) }
            else { live = valid(t.last60) }
            let last = t.lastAt.map { now.timeIntervalSince($0) }
            if let began = t.beganAt, now.timeIntervalSince(began) < 900, let last, last < 600 {
                settles = began.addingTimeInterval(900)
            }
            idle = f.agentsWorking == 0 && (last.map { $0 > 600 } ?? true)
        } else {
            p.source = .readings; usedNow = used
            live = age <= 1800 ? rate(f.readings, at: read) : nil
            idle = f.agentsWorking == 0 && live == 0
        }

        let left = 100 - usedNow
        p.usedNow = usedNow; p.left = left; p.needed = valid(left / h); p.basis = basis
        if basis == .live && live == nil { return unknown(f.noTokens ?? (age > 1800 ? .oldReading : .notLearned)) }
        let usual = valid(f.usual)
        if usual == nil && h > 3 { return unknown(.tooFar) }
        if basis == .live, let settles { p.code = .settling; p.settlesAt = settles; return p }
        if basis == .live && idle {
            p.code = .idle; p.pace = 0; p.leftAtReset = left; return p          // no range: work can start at any moment
        }
        // No request, and nobody can say that nothing works: chats may have stopped being counted. Seen on real readings.
        if basis == .live, p.source == .tokens, live == 0 { return unknown(.noTokens) }

        let first: Double
        if let live, settles == nil { first = usual.map { w * live + (1 - w) * $0 } ?? live }
        else if let usual { first = usual }
        else { return unknown(.notLearned) }
        // Percentages alone show work late, and in steps. On real readings the narrower range held only half the time.
        let (lo, hi) = range(h), alone = p.source == .readings, short = (f.length ?? .infinity) <= 6 * 3600
        let spread = alone ? nil : f.spread
        let h1 = p.turnsAt.map { $0.timeIntervalSince(now) / 3600 } ?? h
        let k = p.turnsBy.map { (h1 + $0 * (h - h1)) / h } ?? 1
        // needed stays left / h and times stays needed / pace, using the average over both parts.
        let pace = first * k, low = first * (alone ? lo / 4 : lo) * (spread?.lowerBound ?? 1) * k
        let high = (first * (alone ? 1.2 * hi : hi) * (spread?.upperBound ?? 1) + (alone ? short ? 2 : 0.5 : 0.3) / h) * k
        guard low >= 0, low.isFinite, high.isFinite, pace.isFinite else { return unknown(.notLearned) }
        p.pace = pace; p.paceLow = low; p.paceHigh = high
        p.leftAtReset = max(0, left - pace * h)
        p.leftLow = max(0, left - high * h); p.leftHigh = max(0, left - low * h)
        if pace > 0 {
            if pace * h >= left {
                if let turn = p.turnsAt, let by = p.turnsBy, left > first * h1 {
                    p.allUsedAt = min(reset, turn.addingTimeInterval((left - first * h1) / first / by * 3600))
                } else { p.allUsedAt = now.addingTimeInterval(left / first * 3600) }
            }
            if let needed = p.needed { p.times = valid(needed / pace) }
        }
        if low * h >= left { p.code = .willUse }
        else if high * h < left { p.code = .willNotUse }
        else { p.code = pace * h >= 0.9 * left ? .onPace : .short }
        if p.source == .tokens && h <= 3 { p.confidence = p.code == .willUse || p.code == .willNotUse ? .good : .fair }
        else { p.confidence = .low }
        return p
    }

    /// `extra`: windows with an allowance of their own. They say nothing about ordinary work, and ordinary ones nothing about them.
    public static func capped(_ all: [LimitPace], extra: Set<String> = []) -> [LimitPace] {
        let caps = all.compactMap { p -> (id: String, reset: Date)? in
            // A used-up limit for one model stops that model only.
            guard p.code == .usedUp, !extra.contains(p.windowID), LimitWindow.only(p.windowID) == nil, let reset = p.resetsAt else { return nil }
            return (p.windowID, reset)
        }
        let latest = caps.max { $0.reset < $1.reset }
        return all.map { entry in
            var p = entry
            p.cappedBy = nil
            if p.code != .usedUp, !extra.contains(p.windowID), let latest, latest.reset > p.at { p.cappedBy = latest.id }
            return p
        }
    }

    private static func valid(_ n: Double?) -> Double? {
        guard let n, n.isFinite, n >= 0 else { return nil }
        return n
    }

    // Walk backwards so a gap or a reset ends the run immediately.
    private static func rate(_ points: [SeriesPoint], at read: Date) -> Double? {
        var oldest: (Date, Double)?, newest: (Date, Double)?
        for point in points.reversed() where point.at <= read {
            guard read.timeIntervalSince(point.at) <= 4500, let value = valid(point.value) else { break }
            if let oldest, value - oldest.1 > 1.5 { break }
            oldest = (point.at, value)
            if newest == nil { newest = oldest }
        }
        guard let (start, a) = oldest, let (end, b) = newest else { return nil }
        let span = end.timeIntervalSince(start)
        return span >= 1500 ? valid(max(0, b - a) / (span / 3600)) : nil
    }

    private static let knots: [(h: Double, lo: Double, hi: Double)] = [
        (0.25, 0.05, 2.9), (0.5, 0.2, 2.8), (1, 0.2, 2.8), (3, 0.2, 3),
        (12, 0.05, 2.8), (24, 0.2, 2.6), (48, 0.3, 2.9)
    ]
    private static func range(_ h: Double) -> (Double, Double) {
        var a = knots[0]
        for b in knots.dropFirst() {
            if h <= b.h {
                let t = max(0, (h - a.h) / (b.h - a.h))
                return (a.lo + t * (b.lo - a.lo), a.hi + t * (b.hi - a.hi))
            }
            a = b
        }
        return (a.lo, a.hi)
    }
}
