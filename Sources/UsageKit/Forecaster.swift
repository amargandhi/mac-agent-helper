import Foundation
import HelperCore

/// Says when a window runs out at the recent rate, as a range, plus how use compares with time gone.
enum Forecaster {
    static func forecast(_ w: LimitWindow, points: [SeriesPoint], readAt: Date) -> Forecast? {
        guard let used = w.usedPercent, !w.resetPassed(at: readAt) else { return nil }
        if used >= 100 { return .init(windowID: w.id, earliest: nil, latest: nil, note: "Used up until it resets.") }
        let pace = paceNote(w, at: readAt)
        guard let r = range(w, used: used, points: points, readAt: readAt) else { return pace.map { .init(windowID: w.id, earliest: nil, latest: nil, note: $0) } }
        let lead = r.latest == nil ? "At the recent rate this could run out before it resets." : "At the recent rate this runs out before it resets."
        return .init(windowID: w.id, earliest: r.earliest, latest: r.latest, note: [lead, pace].compactMap { $0 }.joined(separator: " "))
    }

    /// nil when there are too few readings, use is flat, or it lasts to the reset.
    static func range(_ w: LimitWindow, used: Double, points: [SeriesPoint], readAt: Date) -> (earliest: Date, latest: Date?)? {
        // Without the time of the reset nobody can say what comes first.
        guard let reset = w.resetsAt, reset > readAt else { return nil }
        var from = readAt.addingTimeInterval(-90 * 60)
        if let d = w.durationSeconds { from = max(from, reset.addingTimeInterval(-d)) }
        var run: [(t: Double, v: Double)] = []
        for p in points where p.at >= from && p.at <= readAt.addingTimeInterval(1) {
            // A failed reading ends a run: what happened meanwhile is not known.
            guard let v = p.value else { run = []; continue }
            if let last = run.last, v < last.v - 1.5 || p.at.timeIntervalSince1970 - last.t > 3600 { run = [] }       // the meter was reset part-way
            run.append((p.at.timeIntervalSince1970, v))
        }
        guard run.count >= 3, let a = run.first, let b = run.last, b.t - a.t >= 25 * 60, b.v > a.v else { return nil }
        // Whole-number meters can be a point out over the span; exact ones by a tenth.
        let slack = run.allSatisfy { $0.v == $0.v.rounded() } ? 1.0 : 0.1
        let span = b.t - a.t, middle = (b.v - a.v) / span
        let half = run.first { $0.t >= a.t + span / 2 } ?? a
        var rates = [(b.v - a.v - slack) / span, (b.v - a.v + slack) / span]
        if half.t > a.t && b.t > half.t { rates += [(half.v - a.v) / (half.t - a.t), (b.v - half.v) / (b.t - half.t)] }
        let left = 100 - used
        func runsOut(_ rate: Double) -> Date { readAt.addingTimeInterval(left / rate) }
        if runsOut(middle) >= reset { return nil }
        let slow = rates.min()!, fast = rates.max()!
        var latest = slow > 0 ? runsOut(slow) : nil
        if let l = latest, l >= reset { latest = nil }
        return (runsOut(fast), latest)
    }

    static func paceNote(_ w: LimitWindow, at: Date) -> String? {
        guard let used = w.usedPercent, let gone = w.elapsedPercent(at: at), gone >= 2 else { return nil }
        let figures = "\(Int(used.rounded()))% used with \(Int(gone.rounded()))% of the time gone."
        if used > gone + 10 { return "Faster than an even pace: " + figures }
        if used < gone - 10 { return "Slower than an even pace: " + figures }
        return "About an even pace: " + figures
    }
}
