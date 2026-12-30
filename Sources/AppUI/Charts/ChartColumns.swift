import Accessibility
import SwiftUI

/// A figure for each day, week or period, against its aim. What needs the person hangs under the line, so an empty lower half is the aim.
struct ColumnModel: Equatable {
    struct Part: Equatable { var value: Double, mark: Mark, hue: Hue }
    struct Column: Equatable, Identifiable {
        var id: Int, label: String, title: String, up: [Part] = [], down: [Part] = [], figure: String? = nil
        var isUnread = false            // nothing was read: a dashed place, not an empty one
        var isPart = false              // more may have happened than was read, or the day is not over
        var say = ""
    }
    struct Aim: Equatable { var low: Double, label: String }
    var columns: [Column] = [], top = 1.0, down = 0.0, aim: Aim?, axis: [(Double, String)] = [], upName: String?, downName: String?
    static func == (a: Self, b: Self) -> Bool { a.columns == b.columns && a.top == b.top && a.down == b.down && a.aim == b.aim }
    func index(_ x: Double) -> Int { min(columns.count - 1, max(0, Int(x * Double(columns.count)))) }
    var stops: [Double] { columns.indices.map { (Double($0) + 0.5) / Double(max(1, columns.count)) } }
    func say(_ x: Double) -> String { columns.isEmpty ? "" : columns[index(x)].say }
}
struct ColumnChart: View {
    let model: ColumnModel, cursor: ChartCursor, height: CGFloat, question: String, finding: String; var sayRange: ((ClosedRange<Double>) -> String)?, wide: CGFloat = 46
    var body: some View {
        let m = model, n = Double(max(1, m.columns.count))
        HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 4) {
                ZStack { ReplayPlot(cursor: cursor, way: .rise(m.columns.count), label: { m.columns[m.index($0)].label }) { ColumnMarks(m: m, wide: wide).equatable() }; ColumnCursor(count: m.columns.count, cursor: cursor) }.frame(height: height)
                    .modifier(ChartInput(cursor: cursor, stops: m.stops, marks: m.stops, question: question, finding: finding, say: m.say, sayRange: sayRange, track: .init(columns: m.columns.count))).zIndex(1)
                    .accessibilityChartDescriptor(ColumnSound(m: m, question: question, finding: finding))
                GeometryReader { g in
                    let slot = g.size.width / n, every = max(1, Int((((m.columns.map { F.width($0.label) }.max() ?? 0) + 10) / slot).rounded(.up)))
                    ForEach(m.columns) { c in
                        let x = (Double(c.id) + 0.5) * slot
                        if (m.columns.count - 1 - c.id) % every == 0 { Text(c.label).fixedSize().clearsHead(cursor).position(x: min(g.size.width - F.width(c.label) / 2, max(F.width(c.label) / 2, x)), y: 8) }
                    }
                }.frame(height: 16).headRoom().accessibilityHidden(true)
            }
            ChartGutter(height: height, items: m.aim.map { [(($0.low + m.down) / (m.top + m.down), $0.label)] } ?? [], axis: m.axis.map { (($0.0 + m.down) / (m.top + m.down), $0.1) })
        }.font(PanelLook.note).foregroundStyle(PanelLook.quiet).monospacedDigit()
    }
}
private struct ColumnMarks: View, Equatable {
    let m: ColumnModel, wide: CGFloat
    var body: some View {
        GeometryReader { g in
            let n = Double(max(1, m.columns.count)), slot = g.size.width / n, w = min(wide, max(2, slot - max(2, slot * 0.28))) / g.size.width, whole = m.top + m.down, base = m.down / whole
            let mid = { (i: Int) -> Double in (Double(i) + 0.5) / n }
            let marks = Self.boxes(m, w, base, whole, mid)
            ZStack(alignment: .topLeading) {
                ChartInk.ground
                Rules(across: m.axis.filter { $0.0 > 0 }.map { base + $0.0 / whole }).stroke(ChartInk.rest, lineWidth: 0.5)
                ForEach(marks.indices, id: \.self) { i in
                    let k = marks[i]
                    if k.mark == .unknown { Stripes(boxes: k.boxes, step: 4).stroke(ChartInk.hatch, lineWidth: 1); Boxes(boxes: k.boxes).stroke(ChartInk.hatch, lineWidth: 1) }
                    else if k.mark == .lost { let b = k.boxes.map { $0.inset(1 / g.size.width, 0.75 / g.size.height) }; Boxes(boxes: b).fill(ChartInk.ground); Boxes(boxes: b).stroke(k.hue.solid, lineWidth: 1.5) }
                    else { MarkFill(mark: k.mark, hue: k.hue, boxes: k.boxes) }
                }
                let unread = m.columns.filter(\.isUnread).map { UnitBox(x0: mid($0.id) - w / 2, x1: mid($0.id) + w / 2, y0: base, y1: 1) }
                Stripes(boxes: unread).stroke(ChartInk.hatch.opacity(0.6), lineWidth: 1)
                if let a = m.aim { Rules(across: [base + a.low / whole]).stroke(ChartInk.aim, style: .init(lineWidth: 1, dash: [4, 3])) }
                Rules(across: [base]).stroke(ChartInk.aim, lineWidth: 1)
                if slot > 34 { ForEach(m.columns) { c in if let f = c.figure {
                    let up = c.isUnread ? 0 : c.up.reduce(0) { $0 + $1.value }, at = g.size.height * (1 - base - up / whole) - 9
                    Text(f).font(PanelLook.strong).foregroundStyle(c.isUnread ? PanelLook.quiet : .primary).monospacedDigit().fixedSize().position(x: mid(c.id) * g.size.width, y: c.isUnread ? g.size.height * (1 - base) - 12 : max(8, at))
                } } }
            }
        }.clipShape(.rect(cornerRadius: 4)).accessibilityHidden(true)
    }
    struct Group { var mark: Mark, hue: Hue, boxes: [UnitBox] }
    /// One shape for each kind of mark, however many columns there are.
    static func boxes(_ m: ColumnModel, _ w: Double, _ base: Double, _ whole: Double, _ mid: (Int) -> Double) -> [Group] {
        var out: [Group] = []; let gap = 0.008
        func add(_ p: ColumnModel.Part, _ b: UnitBox) { if let i = out.firstIndex(where: { $0.mark == p.mark && $0.hue == p.hue }) { out[i].boxes.append(b) } else { out.append(.init(mark: p.mark, hue: p.hue, boxes: [b])) } }
        for c in m.columns where !c.isUnread {
            var y = base; for p in c.up where p.value > 0 { let h = max(0.008, p.value / whole); add(p, .init(x0: mid(c.id) - w / 2, x1: mid(c.id) + w / 2, y0: y + (y > base ? gap : 0), y1: y + h)); y += h }
            y = base; for p in c.down where p.value > 0 { let h = p.value / whole; add(p, .init(x0: mid(c.id) - w / 2, x1: mid(c.id) + w / 2, y0: y - h, y1: y - (y < base ? gap : 0))); y -= h }
        }
        return out
    }
}
private struct ColumnCursor: View {
    let count: Int, cursor: ChartCursor
    var body: some View { GeometryReader { g in
        let slot = g.size.width / Double(max(1, count)), i = { (x: Double) -> Int in min(count - 1, max(0, Int(x * Double(count)))) }
        if let r = cursor.range { Rectangle().fill(ChartInk.aim.opacity(0.18)).frame(width: slot * Double(i(r.upperBound) - i(r.lowerBound) + 1)).offset(x: slot * Double(i(r.lowerBound))) }
        else if let x = cursor.pointed, count > 0 { Rectangle().fill(ChartInk.aim.opacity(0.18)).frame(width: slot).offset(x: slot * Double(i(x))) }
    }.allowsHitTesting(false) }
}
private struct ColumnSound: AXChartDescriptorRepresentable {
    let m: ColumnModel, question: String, finding: String
    func makeChartDescriptor() -> AXChartDescriptor {
        .init(title: question, summary: finding, xAxis: AXCategoricalDataAxisDescriptor(title: "", categoryOrder: m.columns.map(\.title)), yAxis: AXNumericDataAxisDescriptor(title: question, range: -m.down...max(1, m.top), gridlinePositions: []) { "\(Int($0))" },
              // A place that was not read is left out of the sound. It is not a zero.
              series: [.init(name: m.upName ?? question, isContinuous: false, dataPoints: m.columns.filter { !$0.isUnread }.map { c in .init(x: c.title, y: c.up.reduce(0) { $0 + $1.value }) })] + (m.down > 0 ? [.init(name: m.downName ?? "", isContinuous: false, dataPoints: m.columns.filter { !$0.isUnread }.map { c in .init(x: c.title, y: -c.down.reduce(0) { $0 + $1.value }) })] : []))
    }
}
