import Accessibility
import SwiftUI
import HelperCore

/// What every chart of the past starts with: its question, the answer, and one quiet line whose place the pointer's reading takes.
struct ChartHead: View {
    let question: String, answer: String, under: String; var reading: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(question).font(PanelLook.note).foregroundStyle(PanelLook.quiet)
            Text(answer).font(DashLook.title).accessibilityAddTraits(.isHeader)
            Text(reading ?? under).foregroundStyle(reading == nil ? PanelLook.quiet : .primary).monospacedDigit()
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
/// Holds a chart's place and draws it only while that place can be seen.
struct WhileSeen<Content: View>: View {
    let height: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var isSeen = false
    var body: some View { ZStack { if isSeen { content() } else { Color.clear } }.frame(height: height).onScrollVisibilityChange(threshold: 0.01) { isSeen = $0 } }
}
/// One form has one meaning in every chart: solid was used, pale is still to use, an empty outline was lost, stripes are not known, dots were read again, a line along the middle waits.
enum PastForm { case solid, pale, outline, stripes, again, waits, tick }
/// One box of a chart, in shares of the plot. `y` goes up.
struct PastBox: Equatable { var x0: Double, x1: Double, y0: Double, y1: Double, ink: Color, form = PastForm.solid }
/// All boxes of one look are one shape, so a chart of ninety days is a few views and not hundreds.
struct PastBoxes: View, Equatable {
    let boxes: [PastBox]
    private struct Look: Hashable { var ink: Color, form: PastForm }
    var body: some View {
        var looks: [Look] = []; for b in boxes { let l = Look(ink: b.ink, form: b.form); if !looks.contains(l) { looks.append(l) } }
        return ZStack { ForEach(looks, id: \.self) { l in part(l, boxes.filter { $0.ink == l.ink && $0.form == l.form }) } }.accessibilityHidden(true)
    }
    @ViewBuilder private func part(_ l: Look, _ b: [PastBox]) -> some View {
        switch l.form {
        case .solid: PastShape(boxes: b, form: .solid).fill(l.ink)
        case .pale: PastShape(boxes: b, form: .solid).fill(l.ink.opacity(ProviderInk.pale))
        case .outline: PastShape(boxes: b, form: .outline).stroke(l.ink, lineWidth: 1.25)
        case .stripes: PastShape(boxes: b, form: .stripes).stroke(l.ink, lineWidth: 1); PastShape(boxes: b, form: .outline).stroke(l.ink, lineWidth: 1)
        case .again: PastShape(boxes: b, form: .again).fill(l.ink); PastShape(boxes: b, form: .outline).stroke(l.ink.opacity(ProviderInk.pale), lineWidth: 1)
        case .waits: PastShape(boxes: b, form: .solid).fill(DashLook.track); PastShape(boxes: b, form: .waits).fill(l.ink)
        case .tick: PastShape(boxes: b, form: .tick).fill(l.ink)
        }
    }
}
private struct PastShape: Shape {
    let boxes: [PastBox], form: PastForm
    func path(in r: CGRect) -> Path {
        Path { p in for b in boxes {
            let q = CGRect(x: r.minX + b.x0 * r.width, y: r.maxY - b.y1 * r.height, width: max(1, (b.x1 - b.x0) * r.width), height: max(0, (b.y1 - b.y0) * r.height)); guard q.height > 0 || form == .tick else { continue }
            switch form {
            case .outline: p.addRect(q.insetBy(dx: min(0.6, q.width / 2), dy: min(0.6, q.height / 2)))
            case .stripes:
                var x = ((q.minX - q.height) / 5).rounded(.down) * 5
                while x < q.maxX { let a = max(0, (q.minX - x) / q.height), z = min(1, (q.maxX - x) / q.height); if a < z { p.move(to: .init(x: x + a * q.height, y: q.maxY - a * q.height)); p.addLine(to: .init(x: x + z * q.height, y: q.maxY - z * q.height)) }; x += 5 }
            case .again: var y = q.minY + 1; while y + 1.6 <= q.maxY { var x = q.minX + 1; while x + 1.6 <= q.maxX { p.addEllipse(in: .init(x: x, y: y, width: 1.6, height: 1.6)); x += 4 }; y += 3 }
            case .waits: p.addRect(.init(x: q.minX, y: q.midY - 1, width: q.width, height: 2))
            case .tick: p.addRect(.init(x: q.minX, y: r.maxY - b.y0 * r.height - 2, width: q.width, height: 2))
            default: p.addRect(q)
            }
        } }
    }
}
private struct PastRules: Shape { let at: [Double]
    func path(in r: CGRect) -> Path { Path { p in for y in at { let v = min(r.maxY - 0.5, max(r.minY + 0.5, r.maxY - y * r.height)); p.move(to: .init(x: r.minX, y: v)); p.addLine(to: .init(x: r.maxX, y: v)) } } } }
/// The name of one mark. Only marks that are in the picture have one.
struct PastKey: View {
    enum Mark { case solid, pale, outline, stripes, again, waits, half, dash }
    struct Item: Identifiable { var id: String, ink: Color, mark = Mark.solid }
    let items: [Item]
    var body: some View {
        if !items.isEmpty {
            Flow(gap: 14) { ForEach(items) { i in HStack(spacing: 5) { swatch(i).frame(width: 11, height: 11); Text(i.id) }.fixedSize() } }
                .font(PanelLook.note).foregroundStyle(PanelLook.quiet).accessibilityHidden(true)
        }
    }
    private func box(_ i: Item, _ f: PastForm) -> PastBoxes { PastBoxes(boxes: [.init(x0: 0, x1: 1, y0: 0, y1: 1, ink: i.ink, form: f)]) }
    @ViewBuilder private func swatch(_ i: Item) -> some View {
        switch i.mark {
        case .solid: box(i, .solid)
        case .pale: box(i, .pale)
        case .outline: box(i, .outline)
        case .stripes: box(i, .stripes)
        case .again: box(i, .again)
        case .waits: box(i, .waits)
        case .half: Rectangle().fill(i.ink).frame(height: 5.5).frame(maxHeight: .infinity, alignment: .bottom)
        case .dash: Rectangle().fill(i.ink).frame(height: 1.5)
        }
    }
}
/// Plain columns side by side, each `1` wide. The words, the pointer and the keyboard are the plot's own, as everywhere in the window.
struct PastColumns: View, Equatable {
    /// One piece of a column. `from` and `to` are in the measure's own unit, and below zero hangs under the line.
    struct Piece: Equatable, Identifiable { typealias Style = PastForm
        var id: Int, column: Int, from: Double, to: Double, ink: Color, style = Style.solid }
    let count: Int, bottom: Double, top: Double, lines: [Double], pieces: [Piece]
    var usual: Double? = nil
    var widest: CGFloat = 44
    nonisolated static func == (a: Self, b: Self) -> Bool { a.count == b.count && a.bottom == b.bottom && a.top == b.top && a.lines == b.lines && a.usual == b.usual && a.pieces == b.pieces }
    /// How much of its place a column leaves empty on each side.
    private func edge(_ width: CGFloat) -> Double { guard width > 0 else { return 0 }; let slot = Double(width) / Double(max(1, count)), w = max(2, min(Double(widest), slot - min(6, max(1.5, slot * 0.24)))); return max(0, (1 - w / slot) / 2) }
    private func up(_ v: Double) -> Double { top > bottom ? (min(top, max(bottom, v)) - bottom) / (top - bottom) : 0 }
    var body: some View {
        GeometryReader { g in
            let e = edge(g.size.width), n = Double(max(1, count))
            ZStack {
                DashLook.plot
                PastRules(at: lines.filter { $0 != 0 }.map(up)).stroke(DashLook.track, lineWidth: 0.75)
                PastBoxes(boxes: pieces.map { .init(x0: (Double($0.column) + e) / n, x1: (Double($0.column + 1) - e) / n, y0: up($0.from), y1: up($0.to), ink: $0.ink, form: $0.style) })
                if lines.contains(0) { PastRules(at: [up(0)]).stroke(DashLook.reference.opacity(0.7), lineWidth: 1) }
                if let usual { PastRules(at: [up(usual)]).stroke(DashLook.reference, style: .init(lineWidth: 1, dash: [4, 3])) }
            }
        }
        .clipShape(.rect(cornerRadius: 4)).accessibilityHidden(true)
    }
}
/// The column under the pointer, or the one that is kept.
struct PastCursor: View {
    let count: Int, cursor: GraphCursor; var marked: Int?
    var body: some View {
        if count > 0, let i = cursor.at.map({ PastCursor.index($0, count) }) ?? marked { GeometryReader { g in let w = g.size.width / Double(count); Rectangle().fill(DashLook.reference.opacity(0.16)).frame(width: w).offset(x: w * Double(i)) }.allowsHitTesting(false) }
    }
    static func index(_ x: Double, _ n: Int) -> Int { min(n - 1, max(0, Int(x * Double(n)))) }
    static func stops(_ n: Int) -> [Double] { (0..<n).map { (Double($0) + 0.5) / Double(n) } }
}
/// Columns for the ear: one tone each, with the answer as the summary, and gaps left out.
struct PastSound: AXChartDescriptorRepresentable {
    let title: String, answer: String, names: [String], values: [Double?], top: Double, say: (Double) -> String
    func makeChartDescriptor() -> AXChartDescriptor {
        .init(title: title, summary: answer, xAxis: AXCategoricalDataAxisDescriptor(title: DashWords.period, categoryOrder: names), yAxis: AXNumericDataAxisDescriptor(title: title, range: 0...max(1, top), gridlinePositions: [], valueDescriptionProvider: say),
              series: [.init(name: title, isContinuous: false, dataPoints: zip(names, values).compactMap { n, v in v.map { .init(x: n, y: $0) } })])
    }
}
