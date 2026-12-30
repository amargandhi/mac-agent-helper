import Foundation
import HelperCore

/// Day numbers already follow the answer's local midnights. A short or long Sunday still takes one place.
struct ActivityGrid: Equatable {
    struct Label: Equatable { let name: String, x: CGFloat }
    enum Arrow { case left, right, up, down }
    let length: Int, offset: Int
    private(set) var skipped = 0
    let weekdays: [String]
    private let months: [Month]
    private struct Month: Equatable { let n: Int, name: String, partial: Bool }

    init(_ year: UsageYear, calendar: Calendar = .current, locale: Locale = Figures.locale) {
        var c = year.calendar; c.firstWeekday = calendar.firstWeekday
        self.init(from: year.from, length: year.length, months: year.months, calendar: c, locale: locale)
    }

    init(from: Date, length: Int, months: [UsageYear.Month] = [], calendar c: Calendar, locale: Locale = Figures.locale) {
        self.length = length
        let start = (c.component(.weekday, from: from) - c.firstWeekday + 7) % 7
        offset = start
        let style = Date.FormatStyle(locale: locale, calendar: c, timeZone: c.timeZone)
        weekdays = [1, 3, 5].map { row in
            let d = c.date(byAdding: .day, value: row - start, to: from) ?? from
            return d.formatted(style.weekday(.abbreviated))
        }
        self.months = months.map { m in
            Month(n: m.from, name: m.start.formatted(style.month(.abbreviated)), partial: c.component(.day, from: m.start) != 1)
        }
    }

    var columns: Int { (length + offset + 6) / 7 - skipped }
    var first: Int { max(0, skipped * 7 - offset) }
    func column(_ n: Int) -> Int { (n + offset) / 7 - skipped }
    func row(_ n: Int) -> Int { (n + offset) % 7 }
    func last(columns count: Int) -> Self {
        var copy = self; copy.skipped += max(0, columns - max(1, count)); return copy
    }
    func move(_ n: Int, _ arrow: Arrow) -> Int {
        let step = switch arrow { case .left: -7; case .right: 7; case .up: -1; case .down: 1 }
        return min(length - 1, max(first, n + step))
    }

    struct Fit: Equatable {
        let grid: ActivityGrid, left: CGFloat, side: CGFloat, gap: CGFloat
        let top: CGFloat = 19
        var pitch: CGFloat { side + gap }
        var height: CGFloat { top + 7 * pitch - gap }
        var width: CGFloat { left + CGFloat(grid.columns) * pitch - gap }

        init(_ whole: ActivityGrid, width: CGFloat, compact: Bool = false) {
            let g = compact ? whole.last(columns: Int(min(26, max(13, (width + 3) / 13)))) : whole
            let margin = compact ? 0 : (g.weekdays.map { F.width($0) }.max() ?? 0) + 7
            grid = g; left = margin
            let count = CGFloat(max(1, g.columns)), space = width - margin
            let wide = (space + 3) / count - 3
            // Between the two spacings, keep the smaller gap until a full 10 points fits with 3.
            gap = wide >= 10 ? 3 : 2
            side = wide >= 10 ? min(13, wide) : max(0, min(9.99, (space + 2) / count - 2))
        }
        func rect(_ n: Int) -> CGRect {
            CGRect(x: left + CGFloat(grid.column(n)) * pitch, y: top + CGFloat(grid.row(n)) * pitch, width: side, height: side)
        }
        func day(at point: CGPoint) -> Int? {
            // Half of each gap belongs to the square beside it, so the words do not blink on the way from one to the next.
            let x = point.x - left + gap / 2, y = point.y - top + gap / 2
            guard side > 0, x >= 0, x < CGFloat(grid.columns) * pitch, y >= 0, y < 7 * pitch else { return nil }
            let col = Int(x / pitch), row = Int(y / pitch)
            let n = (col + grid.skipped) * 7 + row - grid.offset
            guard n >= grid.first, n < grid.length else { return nil }
            return n
        }
        var labels: [Label] {
            var out: [Label] = [], end = left
            for (i, month) in grid.months.enumerated() {
                let x = left + CGFloat(grid.column(month.n)) * pitch, right = x + F.width(month.name)
                guard x >= end, right <= width else { continue }
                if month.partial, i + 1 < grid.months.count, right + 4 > left + CGFloat(grid.column(grid.months[i + 1].n)) * pitch { continue }
                out.append(Label(name: month.name, x: x)); end = right + 4
            }
            return out
        }
    }
}
