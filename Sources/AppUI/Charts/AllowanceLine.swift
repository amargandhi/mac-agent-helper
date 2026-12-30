import SwiftUI
import HelperCore

/// One limit as a line from its start to its reset, in shares of both. The page's rows, its large line and its small ones are all made from this.
struct AllowanceLine: Equatable {
    var points: [UnitPoint2] = [], forecast: UnitPoint2?, used: Double?, elapsed = 0.0, hue = Hue.plain
    var from = Date.distantPast, resets = Date.distantPast, now = Date.distantPast, isFiveHour = false, isOld = false
    /// A menu replay only needs two different reading times. Forecasts still need a representative span.
    static func canReplay(_ points: [UnitPoint2]) -> Bool {
        guard let first = points.first, let last = points.last else { return false }
        return last.x > first.x
    }
    var isEnough: Bool { !isExcerpt && points.count >= 3 && (points.last?.x ?? 0) - (points.first?.x ?? 0) >= 0.1 }
    /// `step`: readings nearer than this are one place on the line, and the later one counts.
    init?(_ a: Allowance, step: Double = 0.008) {
        guard a.length > 0 else { return nil }
        used = a.used.map { $0 / 100 }; elapsed = a.elapsed; hue = a.hue; from = a.from; resets = a.resets; now = a.now; isFiveHour = a.kind == .fiveHour; isOld = a.isOld
        points = Self.smooth(a.points.compactMap { r in r.value.flatMap { v in r.at >= a.from && r.at <= a.now ? .init(x: min(1, max(0, r.at.timeIntervalSince(a.from) / a.length)), y: min(1, max(0, v / 100))) : nil } }, step: step)
        // A forecast needs a pace, and enough of the period behind it.
        guard isEnough, !a.isOld, !a.isAllUsed, !a.isCapped, a.rate != nil else { return }
        if let t = a.allUsedAt, t < a.resets { forecast = .init(x: max(points.last!.x, t.timeIntervalSince(a.from) / a.length), y: 1) } else { forecast = a.lost.map { .init(x: 1, y: 1 - $0 / 100) } }
    }
    /// A few minutes in a week otherwise occupy less than a pixel. In the
    /// enlarged history both axis labels and replay times use the observed span.
    func menuHistory(_ a: Allowance) -> Self {
        guard !isEnough, let first = points.first, let last = points.last, first.x < last.x else { return self }
        var copy = self
        guard let begin = a.points.first(where: { $0.at >= from && $0.value != nil })?.at,
              let end = a.points.last(where: { $0.at <= now && $0.value != nil })?.at else { return self }
        copy.from = begin; copy.resets = end
        let span = copy.resets.timeIntervalSince(copy.from)
        guard span > 0 else { return self }
        copy.points = Self.smooth(a.points.compactMap { p in
            guard let v = p.value, v.isFinite, p.at >= copy.from, p.at <= copy.resets else { return nil }
            return UnitPoint2(x: p.at.timeIntervalSince(copy.from) / span, y: min(1, max(0, v / 100)))
        }, step: 0.008)
        copy.isExcerpt = true
        return copy
    }
    private(set) var isExcerpt = false

    /// The provider tells whole percents, so a day of work comes as a stair. Each step that was short is one reading in its middle, a long rest keeps both its ends, and the first and the last are always there.
    static func smooth(_ all: [UnitPoint2], step: Double) -> [UnitPoint2] {
        guard all.count > 2 else { return all }
        var out = [all[0]], i = 0
        while i < all.count {
            var j = i; while j + 1 < all.count, abs(all[j + 1].y - all[i].y) < 0.0005 { j += 1 }
            let a = all[i].x, b = all[j].x
            for q in b - a > 0.05 ? [all[i], all[j]] : [UnitPoint2(x: (a + b) / 2, y: all[i].y)] where q.x - out[out.count - 1].x >= step { out.append(q) }
            i = j + 1
        }
        let last = all[all.count - 1]; if out.count > 1, last.x - out[out.count - 1].x < step { out.removeLast() }
        if last.x > out[out.count - 1].x { out.append(last) }; return out
    }
    func date(_ x: Double) -> Date { from.addingTimeInterval(x * resets.timeIntervalSince(from)) }
    /// Five hours are told by the clock, a week by its day.
    func when(_ d: Date) -> String { isFiveHour ? PanelWords.clock(d) : PanelWords.when(d, now: now) }
    /// The day alone, for a row. Today, and for five hours, it is the time.
    func day(_ d: Date) -> String { isFiveHour || Calendar.current.isDate(d, inSameDayAs: now) ? PanelWords.clock(d) : d.formatted(Date.FormatStyle(locale: F.locale).weekday(.abbreviated)) }
    /// Both ends of the axis in one form: two times, or two days with their dates. The hour of a reset is in the words of the card.
    var began: String { isFiveHour ? PanelWords.clock(from) : Figures.weekday(from) }
    var ends: String { isFiveHour ? PanelWords.clock(resets) : Figures.weekday(resets) }
}
/// The same line without a word, for a row. Every one has the same frame: the top is used up, the right edge is the reset. So nine of them compare at a glance.
/// Too few readings for a line are their last one alone, at its time and its height in the same frame, and what was never read has nothing at all.
struct LimitSpark: View {
    let line: AllowanceLine?; var height: CGFloat = 34, isLeft = false
    private static let weight: CGFloat = 1.75
    @Environment(\.displayScale) private var scale
    /// What is left falls towards nothing, as in the large line.
    private func up(_ p: UnitPoint2) -> UnitPoint2 { isLeft ? .init(x: p.x, y: 1 - p.y) : p }
    /// What stands for a limit in a row.
    enum Form: Equatable { case line, dot, nothing }
    static func form(_ l: AllowanceLine?) -> Form { l.map { $0.isEnough ? .line : $0.used == nil ? .nothing : .dot } ?? .nothing }
    var body: some View {
        ZStack { switch Self.form(line) {
        case .line: frame; marks(line!)
        case .dot: frame; GeometryReader { g in dot(line!, up(line!.points.last ?? .init(x: line!.elapsed, y: line!.used ?? 0)), g.size) }.opacity(line!.isOld ? 0.45 : 1)
        case .nothing: Color.clear
        } }.frame(height: height).accessibilityHidden(true)
    }
    /// Nothing used and all of it as hairlines, and a small tick where the limit starts again.
    private var frame: some View {
        GeometryReader { g in let one = 1 / scale
            ForEach([0.0, 1], id: \.self) { y in Rectangle().frame(width: g.size.width, height: one).offset(y: PlotRules.top(y, in: g.size.height, scale: scale)) }
            Rectangle().frame(width: one, height: 5).offset(x: g.size.width - one, y: g.size.height - 5)
        }.foregroundStyle(.primary.opacity(0.1))
    }
    private func marks(_ l: AllowanceLine) -> some View {
        let c = l.hue.solid, points = l.points.map(up), end = points.last ?? .init(x: 0, y: 0), w = Self.weight
        return GeometryReader { g in ZStack {
            if let f = l.forecast { Runs(runs: [[end, up(f)]]).stroke(c, style: .init(lineWidth: w, lineCap: .round, dash: [0.5, w * 2.4])) }
            SmoothLine(points).stroke(c, style: .init(lineWidth: w, lineCap: .round, lineJoin: .round))
            dot(l, end, g.size)
        } }.opacity(l.isOld ? 0.45 : 1).moves(value: l.points)
    }
    private func dot(_ l: AllowanceLine, _ p: UnitPoint2, _ z: CGSize) -> some View { Circle().fill(l.hue.solid).stroke(Look.ground, lineWidth: 1.5).frame(width: Self.weight * 3.4, height: Self.weight * 3.4).position(x: p.x * z.width, y: (1 - p.y) * z.height) }
}
