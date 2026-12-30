import Accessibility
import SwiftUI
import HelperCore

/// A value along a period, with where it is going. For an allowance, one measure of a Mac, and the space on a drive.
struct LineModel: Equatable {
    struct Aim: Equatable { var y: Double, label: String, isDashed = false }
    struct Usual: Equatable { var x: Double, low: Double, high: Double }
    /// Worked out, never read. Drawn pale and dotted, so nobody takes it for a reading.
    struct Ahead: Equatable { var y0: Double, hitsAt: ClosedRange<Double>?, y1: Double, ends: ClosedRange<Double>?, label: String, mid: Double? = nil }      // mid: where the dotted line goes, a time with `hitsAt`, a value with `ends`. nil: half way
    var from = Date.distantPast, to = Date.distantPast, bottom = 0.0, top = 100.0, hue = Hue.plain
    var trace = MacTrace(runs: []), gaps: [ClosedRange<Double>] = []
    var aims: [Aim] = [], usual: [Usual] = [], usualLabel = "", ahead: Ahead?
    var need: (y: Double, label: String)?                              // the dashed line from now to the top at the reset: the pace that uses it all
    var lost: (y0: Double, y1: Double, label: String)?                 // an empty outline at the reset: what is gone then
    var calm: (from: Double, label: String)?                           // all used, and waiting for the reset
    var below = false, isFilled = true                                 // below: the space under the first aim is a fault, for a drive only
    var now = 1.0, nowLabel = "", axis: [(Double, String)] = [], ticks: [TimeGraph.Tick] = [], flag: (x: Double, label: String)?
    var unit: (Double) -> String = F.percent, sayAt: (String, String) -> String = { W.t("runway.speak.point", ["time": $0, "used": $1]) }, sayBetween: (String, String, String, String) -> String = { W.t("runway.speak.range", ["from": $0, "to": $1, "a": $2, "b": $3]) }
    static func == (a: Self, b: Self) -> Bool {
        a.from == b.from && a.to == b.to && a.bottom == b.bottom && a.top == b.top && a.trace == b.trace && a.gaps == b.gaps && a.aims == b.aims && a.usual == b.usual && a.ahead == b.ahead && a.now == b.now && a.nowLabel == b.nowLabel && a.hue == b.hue && a.need?.y == b.need?.y && a.lost?.y0 == b.lost?.y0 && a.calm?.from == b.calm?.from
    }
    /// Where the line ends now: the dot, the figure beside it and both paths ahead start here. nil when nothing was read lately.
    var last: Double? { (trace.runs.last?.last).flatMap { now - $0.x < 0.01 ? $0.y : nil } }
    func h(_ v: Double) -> Double { min(1, max(0, (v - bottom) / (top - bottom))) }
    func moment(_ x: Double) -> Date { from.addingTimeInterval(x * to.timeIntervalSince(from)) }
    func time(_ x: Double) -> String { F.when(moment(x), to) }
    var stops: [Double] { trace.stretches.filter { $0.from <= now }.map { $0.from == 0 ? 0 : min(1, $0.from + 1e-9) } }
    /// From the first reading to the last. A silence in between passes at the same pace, empty.
    var track: ReplayTrack? { .init(stops: trace.stretches.flatMap { [$0.from, $0.to] }, to: now, fills: true) }
    func say(_ x: Double) -> String { x > now ? W.t("runway.speak.future", ["time": time(x)]) : trace.value(at: x).map { sayAt(time(x), unit($0)) } ?? "\(time(x)) · \(W.t("runway.label.noreading"))" }
    func sayRange(_ r: ClosedRange<Double>) -> String {
        let b = min(r.upperBound, now); guard let a = trace.value(at: r.lowerBound), let z = trace.value(at: b) else { return W.t("runway.label.noreading") }
        let hours = moment(b).timeIntervalSince(moment(r.lowerBound)) / 3600, by = z - a; guard hours > 0.01 else { return sayBetween(time(r.lowerBound), time(b), unit(a), unit(z)) }
        let v = ["span": F.span(hours * 3600), "change": unit(abs(by)), "rate": unit(abs(by) / hours)]      // what the reader would else work out alone
        return sayBetween(time(r.lowerBound), time(b), unit(a), unit(z)) + " " + W.t(unit(abs(by)) == unit(0) ? "range.same" : by > 0 ? "range.up" : "range.down", v)
    }
}
struct LineChart: View {
    let model: LineModel, cursor: ChartCursor, height: CGFloat, question: String, finding: String; var isSmall = false
    var body: some View {
        let m = model
        HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 4) {
                ZStack { ReplayPlot(cursor: cursor, heads: { [.init(runs: m.trace.runs.map { $0.map { .init(x: $0.x, y: m.h($0.y)) } }, colour: m.hue.solid, isSmooth: false, stays: false)] }, label: m.time) { LineMarks(m: m, isSmall: isSmall).equatable() }; LineCursor(m: m, cursor: cursor) }.frame(height: height)
                    .modifier(ChartInput(cursor: cursor, stops: m.stops, marks: m.ticks.map(\.id), question: question, finding: finding, say: m.say, sayRange: m.sayRange, track: m.track)).zIndex(1)
                    .accessibilityChartDescriptor(LineSound(m: m, question: question, finding: finding))
                ChartTimes(ticks: m.ticks, cursor: cursor, flag: m.flag, from: isSmall ? m.time(0) : nil, to: isSmall ? m.time(1) : nil)
            }
            if !isSmall { ChartGutter(height: height, items: m.aims.filter { !$0.label.isEmpty }.map { (m.h($0.y), $0.label) } + (m.lost.map { [(m.h(($0.y0 + $0.y1) / 2), $0.label)] } ?? []), axis: m.axis.map { (m.h($0.0), $0.1) }) }
        }
    }
}
/// Names of the lines beside the plot, where nothing runs through them. As wide as its longest word, in any language. A name pushes out the plain figures it would touch.
struct ChartGutter: View {
    let height: CGFloat, items: [(y: Double, text: String)], axis: [(y: Double, text: String)]
    private var rows: [(y: CGFloat, text: String, strong: Bool)] {
        var out: [(y: CGFloat, text: String, strong: Bool)] = []
        for i in items.sorted(by: { $0.y > $1.y }) { let y = height * (1 - i.y); out.append((max(y, (out.last?.y ?? -99) + 15), i.text, true)) }
        for a in axis { let y = height * (1 - a.y); if out.allSatisfy({ abs($0.y - y) >= 15 }) { out.append((y, a.text, false)) } }
        return out
    }
    static func width(_ t: [String]) -> CGFloat { (t.map { F.width($0) }.max() ?? 0).rounded(.up) + 3 }
    var body: some View {
        let r = rows
        ZStack(alignment: .topLeading) { ForEach(r.indices, id: \.self) { i in Text(r[i].text).foregroundStyle(r[i].strong ? AnyShapeStyle(.primary) : AnyShapeStyle(PanelLook.quiet)).fixedSize().frame(height: 16).offset(y: r[i].y - 8) } }
            .font(PanelLook.note).monospacedDigit().frame(width: Self.width((items + axis).map(\.text)), height: height, alignment: .topLeading).accessibilityHidden(true)
    }
}
private struct LineMarks: View, Equatable {
    let m: LineModel, isSmall: Bool
    var body: some View {
        let runs = m.trace.runs.map { $0.map { UnitPoint2(x: $0.x, y: m.h($0.y)) } }, zero = m.h(m.bottom), keep = m.h(m.aims.first?.y ?? m.bottom), ink = m.hue.solid
        ZStack {
            ChartInk.ground
            Rules(across: m.axis.map { m.h($0.0) }, up: m.ticks.map(\.id)).stroke(ChartInk.rest, lineWidth: 0.5)
            if m.below { Boxes(boxes: [.init(x0: 0, x1: 1, y0: 0, y1: keep)]).fill(ChartInk.fault.opacity(0.16)) }
            if !m.usual.isEmpty { Runs(runs: [m.usual.map { .init(x: $0.x, y: m.h($0.high)) } + m.usual.reversed().map { .init(x: $0.x, y: m.h($0.low)) }], floor: nil).fill(ChartInk.aim.opacity(0.18)) }
            if let c = m.calm { Boxes(boxes: [.init(x0: c.from, x1: 1)]).fill(ink.opacity(0.1)); Runs(runs: [[.init(x: c.from, y: 1), .init(x: 1, y: 1)]]).stroke(ink.opacity(0.75), lineWidth: 4) }
            ForEach(m.aims.indices, id: \.self) { i in Rules(across: [m.h(m.aims[i].y)]).stroke(m.below ? ChartInk.fault : ChartInk.aim, style: .init(lineWidth: 1, dash: m.aims[i].isDashed ? [4, 3] : [])) }
            if let n = m.need { Runs(runs: [[.init(x: m.now, y: m.h(n.y)), .init(x: 1, y: 1)]]).stroke(ChartInk.aim, style: .init(lineWidth: 1.25, dash: [5, 3])) }
            if let a = m.ahead {
                let start = UnitPoint2(x: m.now, y: m.h(a.y0))
                let far: [UnitPoint2] = a.hitsAt.map { [.init(x: $0.lowerBound, y: m.h(a.y1)), .init(x: $0.upperBound, y: m.h(a.y1))] } ?? a.ends.map { [.init(x: 1, y: m.h($0.upperBound)), .init(x: 1, y: m.h($0.lowerBound))] } ?? []
                Runs(runs: [[start] + far], floor: nil).fill(ink.opacity(0.2))
                if far.count == 2 { Runs(runs: [[start, .init(x: a.hitsAt == nil ? 1 : a.mid ?? (far[0].x + far[1].x) / 2, y: a.hitsAt == nil ? a.mid.map(m.h) ?? (far[0].y + far[1].y) / 2 : far[0].y)]]).stroke(ink, style: .init(lineWidth: 2, lineCap: .round, dash: [0.5, 5])) }
            }
            if m.isFilled { Runs(runs: runs, floor: zero).fill(ink.opacity(0.2)) }
            Runs(runs: runs).stroke(ink, style: .init(lineWidth: 2.25, lineCap: .butt, lineJoin: .round))
            GeometryReader { g in
                if let l = m.lost { let y0 = g.size.height * (1 - m.h(l.y1)), y1 = g.size.height * (1 - m.h(l.y0)), w: CGFloat = isSmall ? 7 : 11; RoundedRectangle(cornerRadius: 2).fill(ChartInk.ground).strokeBorder(ink, lineWidth: 1.5).frame(width: w, height: max(3, y1 - y0)).position(x: g.size.width - w / 2 - 0.5, y: (y0 + y1) / 2) }
                labels(g.size)
            }
        }
        .clipShape(.rect(cornerRadius: 4)).accessibilityHidden(true)
    }
    /// Words go where nothing else is drawn: each tries its places in turn and is left out when none is free. Its width is measured, so it works in every script.
    private func places(_ s: CGSize, _ last: Double?) -> [(text: String, at: CGPoint, isStrong: Bool)] {
        var out: [(text: String, at: CGPoint, isStrong: Bool)] = [], taken: [CGRect] = []
        let py = { (v: Double) -> CGFloat in s.height * (1 - m.h(v)) }, dot = last.map { CGPoint(x: m.now * s.width, y: py($0)) }
        if let l = m.lost { taken.append(.init(x: s.width - 14, y: py(l.y1), width: 14, height: py(l.y0) - py(l.y1))) }
        func ends(_ a: LineModel.Ahead) -> [(x: Double, y: CGFloat)] {
            if let h = a.hitsAt { return [(h.lowerBound, py(a.y1)), (h.upperBound, py(a.y1))] }; if let e = a.ends { return [(1, py(e.lowerBound)), (1, py(e.upperBound))] }; return []
        }
        func lines(_ x: Double) -> [CGFloat] {
            var y: [CGFloat] = []; if x <= m.now, let v = m.trace.value(at: x) { y.append(py(v)) }
            if let l = last, x > m.now {
                if let n = m.need { y.append(py(n.y) + (0 - py(n.y)) * (x - m.now) / max(0.001, 1 - m.now)) }
                if let a = m.ahead { for e in ends(a) where x <= e.x { y.append(py(l) + (e.y - py(l)) * (x - m.now) / max(0.001, e.x - m.now)) } }
            }
            return y
        }
        func put(_ text: String, _ tries: (CGFloat) -> [CGPoint], strong: Bool = false, must: Bool = false) {
            guard !text.isEmpty else { return }; let w = F.width(text, strong: strong) + 8, all = tries(w)
            func box(_ p: CGPoint) -> CGRect { .init(x: p.x - w / 2, y: p.y - 8, width: w, height: 16) }
            func free(_ p: CGPoint) -> Bool {
                let b = box(p); guard b.minX >= 1, b.maxX <= s.width - 1, b.minY >= 1, b.maxY <= s.height - 1, !taken.contains(where: { $0.intersects(b.insetBy(dx: -3, dy: -1)) }) else { return false }
                if let d = dot, b.insetBy(dx: -6, dy: -6).contains(d) { return false }
                return !stride(from: 0.0, through: 1, by: 0.125).contains { k in lines((b.minX + b.width * k) / s.width).contains { $0 > b.minY - 1 && $0 < b.maxY + 1 } }
            }
            guard let p = all.first(where: free) ?? (must ? all.first.map { .init(x: min(s.width - w / 2 - 1, max(w / 2 + 1, $0.x)), y: min(s.height - 9, max(9, $0.y))) } : nil) else { return }; taken.append(box(p)); out.append((text, p, strong))
        }
        if let d = dot, !m.nowLabel.isEmpty { put(m.nowLabel, { w in [(-1, -13), (-1, -24), (1, 16), (-1, 18), (1, -16), (-1, 34), (-1, -40)].map { .init(x: d.x + $0.0 * (w / 2 + 6), y: d.y + $0.1) } }, strong: true, must: true) }
        for g in m.gaps where (g.upperBound - g.lowerBound) * s.width > F.width(W.t("runway.label.noreading")) + 12 { put(W.t("runway.label.noreading"), { _ in [0.5, 0.25, 0.75].map { .init(x: (g.lowerBound + g.upperBound) / 2 * s.width, y: s.height * $0) } }) }
        if let c = m.calm { let x = (max(c.from, m.now) + 1) / 2 * s.width; put(c.label, { _ in [0.5, 0.66, 0.8, 0.35, 0.2].map { .init(x: x, y: s.height * $0) } }) }
        // The two paths from now each carry their name, on the side away from the other.
        let needIsAbove = m.ahead?.hitsAt == nil
        if let n = m.need {
            let y0 = py(n.y), wide = max(1, (1 - m.now) * s.width), sides: [CGFloat] = needIsAbove ? [-1, 1] : [1, -1]
            put(n.label, { w in
                var t: [CGPoint] = []; let rise = y0 / wide * (w / 2)
                for k in [0.55, 0.45, 0.65, 0.35, 0.75] as [CGFloat] { let x = (m.now + (1 - m.now) * k) * s.width, y = y0 * (1 - k); for d in sides { t.append(CGPoint(x: x, y: y + d * (rise + 12))) } }
                return t
            })
        }
        if let a = m.ahead, let l = last {
            let e = ends(a), c = CGFloat(max(1, e.count)), y0 = py(l), y1 = e.map(\.y).reduce(0, +) / c, x1 = e.map(\.x).reduce(0, +) / c, spread: CGFloat = e.count == 2 ? abs(e[0].y - e[1].y) / 2 : 0
            let wide = max(1, (x1 - m.now) * s.width), sides: [CGFloat] = needIsAbove ? [1, -1] : [-1, 1]
            put(a.label, { w in
                var t: [CGPoint] = []; let slope = abs(y0 - y1) / wide * (w / 2)
                for k in [0.6, 0.5, 0.7, 0.4, 0.8] as [CGFloat] { let x = (m.now + (x1 - m.now) * k) * s.width, y = y0 + (y1 - y0) * k, off = slope + spread * k + 12; for d in sides { t.append(CGPoint(x: x, y: y + d * off)) } }
                return t
            })
        }
        if let u = m.usual.first(where: { $0.x >= 0.02 }), !m.usualLabel.isEmpty { put(m.usualLabel, { _ in m.usual.filter { $0.x > 0.03 && $0.x < 0.97 }.flatMap { q in [.init(x: q.x * s.width, y: py(q.low) - 9), .init(x: q.x * s.width, y: py(q.high) + 9), .init(x: q.x * s.width, y: py(q.low) + 10)] } + [.init(x: 30, y: py(u.low) + 11)] }) }
        return out
    }
    @ViewBuilder private func labels(_ s: CGSize) -> some View {
        let last = m.last
        if !isSmall { let p = places(s, last); ForEach(p.indices, id: \.self) { i in Text(p[i].text).onPlot(p[i].isStrong ? .primary : PanelLook.quiet).fontWeight(p[i].isStrong ? .semibold : .regular).position(p[i].at) } }
        if let v = last { let d: CGFloat = isSmall ? 8 : 11
            Circle().fill(m.hue.solid).stroke(ChartInk.ground, lineWidth: 2).frame(width: d, height: d).position(x: min(s.width - 5, max(5, m.now * s.width)), y: min(s.height - 5, max(5, s.height * (1 - m.h(v)))))
        }
    }
}
private struct LineCursor: View {
    let m: LineModel, cursor: ChartCursor
    var body: some View {
        GeometryReader { g in
            if let r = cursor.range { Rectangle().fill(ChartInk.aim.opacity(0.2)).frame(width: (r.upperBound - r.lowerBound) * g.size.width).position(x: (r.lowerBound + r.upperBound) / 2 * g.size.width, y: g.size.height / 2); spot(r.lowerBound, g.size); spot(r.upperBound, g.size) }
            else if let x = cursor.pointed { spot(x, g.size) }
        }.allowsHitTesting(false)
    }
    @ViewBuilder private func spot(_ x: Double, _ s: CGSize) -> some View {
        Rectangle().fill(ChartInk.aim).frame(width: 1).position(x: x * s.width, y: s.height / 2)
        if x <= m.now, let v = m.trace.value(at: x) { Circle().fill(.primary).stroke(ChartInk.ground, lineWidth: 2).frame(width: 9, height: 9).position(x: x * s.width, y: s.height * (1 - m.h(v))) }
    }
}
/// Times under a chart. A flag, such as when it is all used, takes the place of the times it would touch. Fewer times when the words are wide.
struct ChartTimes: View {
    let ticks: [TimeGraph.Tick]; var cursor: ChartCursor?, flag: (x: Double, label: String)?, from: String?, to: String?
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, fw = flag.map { F.width($0.label, strong: true) } ?? 0, f = flag.map { min(w - fw / 2, max(fw / 2, $0.x * w)) }
            if let from, let to {
                if f.map({ $0 - fw / 2 > F.width(from) + 8 }) ?? true { Text(from).fixedSize().clearsHead(cursor).frame(maxWidth: .infinity, alignment: .leading) }
                if f.map({ $0 + fw / 2 < w - F.width(to) - 8 }) ?? true { Text(to).fixedSize().clearsHead(cursor).frame(maxWidth: .infinity, alignment: .trailing) }
            } else {
                let near = ticks.count > 1 ? (ticks[1].id - ticks[0].id) * w : w, wide = ticks.map { F.width($0.label) }.max() ?? 0, every = max(1, Int(((wide + 10) / max(1, near)).rounded(.up)))
                ForEach(ticks.enumerated().filter { ($0.offset - ticks.count + 1) % every == 0 }.map(\.element)) { t in let k = F.width(t.label) / 2, x = min(w - k, max(k, t.id * w)); if f.map({ abs($0 - x) > fw / 2 + k + 6 }) ?? true { Text(t.label).fixedSize().clearsHead(cursor).position(x: x, y: 8) } }
            }
            if let f, let l = flag?.label { Text(l).foregroundStyle(.primary).fontWeight(.semibold).fixedSize().clearsHead(cursor).position(x: f, y: 8) }
        }
        .font(PanelLook.note).foregroundStyle(PanelLook.quiet).monospacedDigit().frame(height: 16).headRoom().accessibilityHidden(true)
    }
}
private struct LineSound: AXChartDescriptorRepresentable {
    let m: LineModel, question: String, finding: String
    func makeChartDescriptor() -> AXChartDescriptor {
        .init(title: question, summary: finding, xAxis: AXNumericDataAxisDescriptor(title: "", range: 0...1, gridlinePositions: m.ticks.map(\.id)) { m.time($0) },
              yAxis: AXNumericDataAxisDescriptor(title: question, range: m.bottom...max(m.bottom + 1, m.top), gridlinePositions: m.aims.map(\.y)) { m.unit($0) },
              series: m.trace.runs.enumerated().map { i, r in .init(name: question, isContinuous: true, dataPoints: r.map { .init(x: $0.x, y: $0.y) }) })
    }
}
/// Hours and days under a time axis, in the language on screen. For a month, one in seven.
enum ChartTicks {
    static func at(_ from: Date, _ to: Date) -> [TimeGraph.Tick] {
        let t = TimeGraph.ticks(from, to), length = to.timeIntervalSince(from), every = t.count > 9 ? Int((Double(t.count) / 5).rounded(.up)) : 1
        return t.enumerated().filter { every == 1 || (t.count - 1 - $0.offset) % every == every / 2 }.map { _, k in let d = from.addingTimeInterval(k.id * length); return .init(id: k.id, label: length < 90000 ? F.clock(d) : length < 9 * 86400 ? F.day(d) : F.date(d)) }
    }
}
