import Foundation
import HelperCore

/// One line of readings along a period, as steps. A value stands until the next reading, for a few minutes at most, so a silence stays a gap.
struct MacTrace: Equatable {
    struct Spot: Equatable { var x: Double, y: Double }      // x is the share of the period, y the reading itself
    var runs: [[Spot]]
    var isEmpty: Bool { runs.isEmpty }

    /// `hold` is how long this kind of reading stays true without another. `fall` breaks the line where a limit started again.
    static func runs(_ all: [SeriesPoint], from: Date, to: Date, hold: TimeInterval = 360, fall: Double? = nil) -> [[Spot]] {
        let length = to.timeIntervalSince(from); guard length > 0 else { return [] }
        var p = all.filter { $0.at <= to }.sorted { $0.at < $1.at }
        // The reading before the left edge still stands at the edge, if it is recent enough.
        let first = p.firstIndex { $0.at > from } ?? p.count
        if first > 0, p[first - 1].value != nil, from.timeIntervalSince(p[first - 1].at) < hold { p = Array(p[(first - 1)...]) } else { p = Array(p[first...]) }
        var out: [[Spot]] = [], run: [Spot] = []
        func x(_ d: Date) -> Double { min(1, max(0, d.timeIntervalSince(from) / length)) }
        func end() { if run.count > 1 { out.append(run) }; run = [] }
        for (i, q) in p.enumerated() {
            guard let v = q.value, v.isFinite else { end(); continue }
            if let fall, let l = run.last, l.y - v > fall { end() }
            if let l = run.last, l.y != v { run.append(.init(x: l.x, y: v)) } else if run.isEmpty { run.append(.init(x: x(q.at), y: v)) }
            let next = i + 1 < p.count ? p[i + 1].at : to, stands = min(next, q.at.addingTimeInterval(hold))
            if run.count > 1, run[run.count - 2].y == v { run[run.count - 1].x = x(stands) } else { run.append(.init(x: x(stands), y: v)) }
            if next.timeIntervalSince(q.at) > hold { end() }
        }
        end(); return out
    }
    private func run(at x: Double) -> [Spot]? {
        // Many runs and one pointer: halve the list instead of walking it.
        var a = 0, b = runs.count; while a < b { let m = (a + b) / 2; if runs[m][runs[m].count - 1].x < x { a = m + 1 } else { b = m } }
        return a < runs.count && runs[a][0].x <= x ? runs[a] : nil
    }
    func value(at x: Double) -> Double? { run(at: x).flatMap { r in var a = 0, b = r.count; while a < b { let m = (a + b) / 2; if r[m].x <= x { a = m + 1 } else { b = m } }; return a > 0 ? r[a - 1].y : nil } }
    /// Level stretches and the silences between them, oldest first. What the table lists and what the arrow keys step through.
    struct Stretch: Equatable { var from: Double, to: Double, y: Double? }
    var stretches: [Stretch] {
        var out: [Stretch] = [], at = 0.0
        for r in runs {
            if r[0].x > at { out.append(.init(from: at, to: r[0].x, y: nil)) }
            for (a, b) in zip(r, r.dropFirst()) where b.x > a.x { if let l = out.last, l.y == a.y, l.to == a.x { out[out.count - 1].to = b.x } else { out.append(.init(from: a.x, to: b.x, y: a.y)) } }
            at = r[r.count - 1].x
        }
        if at < 1 { out.append(.init(from: at, to: 1, y: nil)) }
        return out
    }
}

enum TimeGraph {
    struct Tick: Equatable, Identifiable { var id: Double, label: String }
    struct Row: Equatable, Identifiable { var id: Double, time: String, value: String, isGap: Bool }

    /// The top of an axis with four equal steps, each a round number.
    static func niceTop(_ v: Double) -> Double {
        var p = 1.0
        while p < 1e12 { if let s = [1, 1.5, 2, 2.5, 5].first(where: { $0 * p * 4 >= v }) { return s * p * 4 }; p *= 10 }
        return v
    }
    /// Choose round wall-clock marks, then position them by elapsed time. On a clock
    /// change, four hours from midnight need not be four o'clock.
    static func clockMarks(_ from: Date, _ to: Date, calendar c: Calendar) -> [Date] {
        let length = to.timeIntervalSince(from)
        guard length > 0, length <= 90_000 else { return [] }
        let minutes = [1, 2, 5, 10, 15, 30, 60, 120].first { length <= Double($0 * 60 * 6) } ?? 240
        let unit: Calendar.Component = minutes < 60 ? .minute : .hour
        let every = minutes < 60 ? minutes : minutes / 60
        guard var d = c.dateInterval(of: unit, for: from)?.start else { return [] }
        var marks: [Date] = []
        while d <= to {
            let offset = c.component(unit, from: d) % every
            if d >= from, offset == 0 { marks.append(d) }
            // Check each actual hour, including both occurrences when the clock goes back.
            let step = unit == .hour ? 1 : every - offset
            guard let next = c.date(byAdding: unit, value: step, to: d), next > d else { break }
            d = next
        }
        return marks
    }

    static func ticks(_ from: Date, _ to: Date) -> [Tick] {
        let c = Calendar.current, length = to.timeIntervalSince(from)
        guard length > 0 else { return [] }
        var out: [Tick] = []
        func add(_ d: Date, _ label: @autoclosure () -> String) {
            let x = d.timeIntervalSince(from) / length
            if x > 0.03, x < 0.96 { out.append(.init(id: x, label: label())) }
        }
        if length <= 90_000 {
            for d in clockMarks(from, to, calendar: c) { add(d, PanelWords.clock(d)) }
        } else {
            var d = c.startOfDay(for: from)
            while d <= to {
                add(d, d.formatted(.dateTime.weekday(.abbreviated).day().locale(Figures.locale)))
                guard let next = c.date(byAdding: .day, value: 1, to: d), next > d else { break }
                d = next
            }
        }
        return out
    }
}
