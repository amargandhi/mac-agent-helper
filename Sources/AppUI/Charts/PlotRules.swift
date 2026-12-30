import SwiftUI

/// One level of a plot: how high, 0 to 1, and what it stands for.
struct PlotMark: Equatable { var y: Double, text = "" }
/// The levels of every chart: one pixel of the screen each and never less, on a whole pixel, with their values in the gutter at the left, each ending at the same place beside the plot. A line without a value is no use, and a value without its line neither.
struct PlotRules: View {
    let marks: [PlotMark]; var gutter: CGFloat = 0
    @Environment(\.displayScale) private var scale
    var body: some View {
        GeometryReader { g in ForEach(marks.indices, id: \.self) { k in
            let m = marks[k], y = Self.top(m.y, in: g.size.height, scale: scale)
            Rectangle().fill(m.y == 0 ? ChartInk.aim.opacity(0.4) : ChartInk.rest).frame(width: g.size.width, height: 1 / scale).offset(y: y)
            if !m.text.isEmpty { Text(m.text).font(ChartType.axis).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize().frame(width: max(0, gutter - 8), height: 14, alignment: .trailing).offset(x: -gutter, y: y + 0.5 / scale - 7) }
        } }.accessibilityHidden(true)
    }
    /// The upper edge of a rule, on a pixel and inside the plot.
    static func top(_ y: Double, in h: CGFloat, scale: CGFloat) -> CGFloat { min((h * scale).rounded(.down) - 1, max(0, (h * (1 - y) * scale - 0.5).rounded())) / scale }
    /// Room for the widest value, and a little air before the plot.
    static func gutter(_ marks: [PlotMark]) -> CGFloat { (marks.map { ChartType.width($0.text, size: 11) }.max() ?? 0) + 8 }
}
/// The dot at the end of a line, one for each, all of them at the end of the time. Ends that meet lie in each other: the lowest is the small dot on top, and each one over it a wider ring round it. So none is hidden, and none seems to have a later reading.
struct EndDot: View {
    /// `ring`: how many lie on top of it.
    let colour: Color, ring: Int; var isOpen = false, size: CGFloat = 8
    /// Nearer than this one end covers the other, and only then the lower one is drawn wider. Those that only touch keep their size: a wide dot looks like a large amount.
    static let near: CGFloat = 4
    var body: some View {
        let d = Self.size(ring, of: size)
        ZStack { Circle().fill(Look.ground).frame(width: d + 2, height: d + 2); if isOpen, ring == 0 { Circle().strokeBorder(colour, lineWidth: 2).frame(width: d, height: d) } else { Circle().fill(colour).frame(width: d, height: d) } }
    }
    /// Two points of its colour and one of the ground round the one before.
    static func size(_ ring: Int, of d: CGFloat = 8) -> CGFloat { d + CGFloat(min(3, ring)) * 6 }
    /// For each end how many of those it meets lie on top of it: those lower down, and of two at one height the later one. nil: it has no end.
    static func rings(_ y: [CGFloat?]) -> [Int] {
        let order = y.indices.filter { y[$0] != nil }.sorted { (y[$0]!, $0) > (y[$1]!, $1) }; var out = y.map { _ in 0 }
        for (k, i) in order.enumerated().dropFirst() where abs(y[order[k - 1]]! - y[i]!) < near { out[i] = out[order[k - 1]] + 1 }
        return out
    }
    /// From the widest to the smallest, so that the small one is on top.
    static func order(_ rings: [Int]) -> [Int] { rings.indices.sorted { (rings[$1], $0) < (rings[$0], $1) } }
    /// The names begin here, clear of the widest dot, each with a dot of its colour before it. So no thread has to lead from one to the other.
    static let lead: CGFloat = 14, mark: CGFloat = 6
}

/// The names beside a plot. At rest each stands where `rest` says. In a replay each is at the height of its own dot, or as near as the others let it, and none of them moves sideways.
/// Only the place of a name moves. The name and its figure are one thing, so the figure changes at once and never fades into the next one.
struct RidingNames<Name: View>: View {
    let replay: Replay, rest: [CGFloat], heads: [ReplayHead], height: CGFloat
    @ViewBuilder let name: (Int) -> Name
    static var gap: CGFloat { 20 }
    var body: some View {
        if replay.isOn {
            let courses = heads.map(\.course), orders = Self.orders(courses, in: height)
            // Ten places a second are enough for words; between two of them the screen fills in.
            TimelineView(.animation(minimumInterval: 0.1, paused: replay.phase != .playing)) { _ in
                let _ = replay.at, x = replay.share, order = Self.order(orders, at: x), y = Self.places(courses, at: x, in: height, order: order)
                ZStack(alignment: .topLeading) { ForEach(y.indices.map { Place(line: $0, rank: order.firstIndex(of: $0)!) }, id: \.self) { p in
                    // Two that change places are at their new ones at once. They never go through each other.
                    name(p.line).transaction { $0.animation = nil }.contentTransition(.identity).offset(y: y[p.line]).animation(replay.phase == .playing ? .linear(duration: 0.1) : nil, value: y[p.line]).transition(.identity)
                } }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        } else { ZStack(alignment: .topLeading) { ForEach(rest.indices, id: \.self) { name($0).offset(y: rest[$0]) } }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
    }
    private struct Place: Hashable { var line: Int, rank: Int }
    /// Before its first reading a line waits at the foot, and in a silence its name stays where its dot was last.
    private static func want(_ c: [ReplayHead.Course], at x: Double, in h: CGFloat) -> [CGFloat] { c.map { c in (1 - CGFloat(c.y(at: x) ?? c.head.runs.last { ($0.first?.x ?? 2) <= x }?.last?.y ?? 0)) * h } }
    static func places(_ c: [ReplayHead.Course], at x: Double, in h: CGFloat, order: [Int]? = nil) -> [CGFloat] { RunningChart.spread(want(c, at: x, in: h), gap: gap, in: h, order: order) }
    /// Who stands over whom, and from when. It starts as it ends, and two change places only when one is clearly over the other: lines that run together do not make their names jump.
    static func orders(_ c: [ReplayHead.Course], in h: CGFloat) -> [(from: Double, order: [Int])] {
        let last = want(c, at: 1, in: h); var o = c.indices.sorted { (last[$0], $0) < (last[$1], $1) }, out = [(from: 0.0, order: o)]
        for k in 1...240 {
            let x = Double(k) / 240, y = want(c, at: x, in: h), old = o; var isDone = false
            while !isDone { isDone = true; for i in o.indices.dropLast() where y[o[i]] > y[o[i + 1]] + (k == 240 ? 0 : 5) { o.swapAt(i, i + 1); isDone = false } }
            if o != old { out.append((x, o)) }
        }
        return out
    }
    static func order(_ all: [(from: Double, order: [Int])], at x: Double) -> [Int] { all.last { $0.from <= x + 1e-9 }?.order ?? all[0].order }
}
