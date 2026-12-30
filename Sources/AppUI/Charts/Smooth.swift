import Accelerate
import SwiftUI

/// The one curve of every chart: a monotone cubic (Steffen 1990). It goes through each reading, never past one, and never down between two readings of a running total, also when their times are uneven.
enum Mono {
    static func tangents(_ p: [UnitPoint2]) -> [Double] {
        let n = p.count; guard n > 1 else { return n == 1 ? [0] : [] }
        let h = (0..<n - 1).map { p[$0 + 1].x - p[$0].x }, s = h.indices.map { h[$0] > 0 ? (p[$0 + 1].y - p[$0].y) / h[$0] : 0 }
        guard n > 2 else { return [s[0], s[0]] }
        var m = [Double](repeating: 0, count: n)
        for i in 1..<n - 1 where s[i - 1] * s[i] > 0 {
            let mean = (s[i - 1] * h[i] + s[i] * h[i - 1]) / (h[i - 1] + h[i])
            m[i] = (s[i] > 0 ? 1 : -1) * 2 * min(abs(s[i - 1]), abs(s[i]), abs(mean) / 2)
        }
        func end(_ s: Double, _ next: Double) -> Double { let e = (3 * s - next) / 2; return e * s <= 0 ? 0 : abs(e) > 2 * abs(s) ? 2 * s : e }
        m[0] = end(s[0], s[1]); m[n - 1] = end(s[n - 2], s[n - 3]); return m
    }
    static func value(_ p: [UnitPoint2], _ m: [Double], at x: Double) -> Double {
        guard let f = p.first, let l = p.last else { return 0 }
        if x <= f.x { return f.y }; if x >= l.x { return l.y }
        var lo = 0, hi = p.count - 1; while hi - lo > 1 { let k = (lo + hi) / 2; if p[k].x <= x { lo = k } else { hi = k } }
        let h = p[hi].x - p[lo].x; guard h > 0 else { return p[hi].y }
        let t = (x - p[lo].x) / h, u = 1 - t
        return (1 + 2 * t) * u * u * p[lo].y + t * u * u * h * m[lo] + t * t * (3 - 2 * t) * p[hi].y + t * t * (t - 1) * h * m[hi]
    }
}

/// Heights that move together when a chart changes its range or its measure.
struct Heights: VectorArithmetic { var v: [Double]
    static var zero: Self { .init(v: []) }
    static func + (a: Self, b: Self) -> Self { a.v.isEmpty ? b : b.v.isEmpty ? a : .init(v: zip(a.v, b.v).map(+)) }
    static func - (a: Self, b: Self) -> Self { b.v.isEmpty ? a : a.v.isEmpty ? .init(v: b.v.map { -$0 }) : .init(v: zip(a.v, b.v).map(-)) }
    // An animation does these for every line in every frame, so they are done in place: a new list each time was the most costly part of a filter's change.
    static func += (a: inout Self, b: Self) { guard !b.v.isEmpty else { return }; guard a.v.count == b.v.count else { a = a + b; return }; let n = vDSP_Length(b.v.count); a.v.withUnsafeMutableBufferPointer { x in b.v.withUnsafeBufferPointer { y in vDSP_vaddD(x.baseAddress!, 1, y.baseAddress!, 1, x.baseAddress!, 1, n) } } }
    static func -= (a: inout Self, b: Self) { guard !b.v.isEmpty else { return }; guard a.v.count == b.v.count else { a = a - b; return }; let n = vDSP_Length(b.v.count); a.v.withUnsafeMutableBufferPointer { x in b.v.withUnsafeBufferPointer { y in vDSP_vsubD(y.baseAddress!, 1, x.baseAddress!, 1, x.baseAddress!, 1, n) } } }
    mutating func scale(by k: Double) { guard !v.isEmpty else { return }; var k = k; let n = vDSP_Length(v.count); v.withUnsafeMutableBufferPointer { x in vDSP_vsmulD(x.baseAddress!, 1, &k, x.baseAddress!, 1, n) } }
    var magnitudeSquared: Double { v.reduce(0) { $0 + $1 * $1 } }
}
/// A smooth line through readings in shares of the plot, y upwards. `isArea` fills it down to zero. Given new readings inside an animation it bends to them, and at rest it goes through every one of them exactly.
struct SmoothLine: Shape {
    private var x0: Double, x1: Double, y: Heights
    private let rest: Heights, points: [UnitPoint2], tangents: [Double], levels: [CountLevel]
    let isArea: Bool
    static let places = 201
    /// The most a step is rounded at its two corners.
    static let corner: CGFloat = 1.5
    init(_ p: [UnitPoint2], isArea: Bool = false) {
        self.isArea = isArea; x0 = p.first?.x ?? 0; x1 = p.last?.x ?? 0; points = p; levels = []
        guard p.count > 1 else { y = .init(v: []); rest = y; tangents = []; return }
        let m = Mono.tangents(p), a = x0, w = x1 - x0; tangents = m; y = .init(v: (0..<Self.places).map { Mono.value(p, m, at: a + w * Double($0) / Double(Self.places - 1)) }); rest = y
    }
    /// A count: level while nothing changed, and straight up or down where it did. A slope would say that there were two and a half.
    init(levels l: [CountLevel], top: Double, isArea: Bool = false) {
        self.isArea = isArea; x0 = l.first?.from ?? 0; x1 = l.last?.to ?? 0; points = []; tangents = []; levels = l.map { .init(from: $0.from, to: $0.to, value: min(1, $0.value / top)) }
        guard let last = levels.last else { y = .init(v: []); rest = y; return }
        let a = x0, w = x1 - x0, all = levels; y = .init(v: (0..<Self.places).map { k in let x = a + w * Double(k) / Double(Self.places - 1); return (all.first { x < $0.to } ?? last).value }); rest = y
    }
    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, Heights> { get { .init(.init(x0, x1), y) } set { x0 = newValue.first.first; x1 = newValue.first.second; y = newValue.second } }
    func path(in r: CGRect) -> Path {
        Path { p in
            let n = y.v.count; guard n > 1 else { return }
            func place(_ x: Double, _ y: Double) -> CGPoint { .init(x: r.minX + x * r.width, y: r.maxY - y * r.height) }
            if y == rest, points.count > 1 {
                p.move(to: place(points[0].x, points[0].y))
                for (i, q) in zip(points, points.dropFirst()).enumerated() { let h = (q.1.x - q.0.x) / 3; p.addCurve(to: place(q.1.x, q.1.y), control1: place(q.0.x + h, q.0.y + h * tangents[i]), control2: place(q.1.x - h, q.1.y - h * tangents[i + 1])) }
            } else if y == rest, let first = levels.first {
                p.move(to: place(first.from, first.value))
                for (a, b) in zip(levels, levels.dropFirst()) {
                    let c = place(b.from, 0).x, ya = place(0, a.value).y, yb = place(0, b.value).y, e = min(Self.corner, abs(yb - ya) / 2, (c - place(a.from, 0).x) / 2, (place(b.to, 0).x - c) / 2), up = yb > ya ? e : -e
                    p.addLine(to: .init(x: c - e, y: ya)); p.addQuadCurve(to: .init(x: c, y: ya + up), control: .init(x: c, y: ya)); p.addLine(to: .init(x: c, y: yb - up)); p.addQuadCurve(to: .init(x: c + e, y: yb), control: .init(x: c, y: yb))
                }
                p.addLine(to: place(x1, levels[levels.count - 1].value))
            } else { for k in 0..<n { let q = place(x0 + (x1 - x0) * Double(k) / Double(n - 1), y.v[k]); if k == 0 { p.move(to: q) } else { p.addLine(to: q) } } }
            if isArea { p.addLine(to: .init(x: r.minX + x1 * r.width, y: r.maxY)); p.addLine(to: .init(x: r.minX + x0 * r.width, y: r.maxY)); p.closeSubpath() }
        }
    }
}
/// How many there were for a while. From and to are shares of the period.
struct CountLevel: Equatable { var from: Double, to: Double, value: Double }
/// A line in a row: 60 by 18, no axes, its last reading marked.
struct TinyLine: View {
    let points: [UnitPoint2], colour: Color
    var body: some View {
        SmoothLine(points).stroke(colour, style: .init(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            .overlay { GeometryReader { g in if let e = points.last { Circle().fill(colour).frame(width: 4, height: 4).position(x: e.x * g.size.width, y: (1 - e.y) * g.size.height) } } }
            .padding(2).frame(width: 60, height: 18).moves(value: points).accessibilityHidden(true)
    }
}
/// Which charts have already uncovered since the window was opened, so that each does it once.
@MainActor public enum ChartOpening {
    private static var drawn: Set<String> = []
    static func isFirst(_ id: String) -> Bool { drawn.insert(id).inserted }
    static func was(_ id: String) -> Bool { drawn.contains(id) }
    public static func windowOpens() { drawn = [] }
    /// How many are uncovering now. A picture is taken when there are none.
    public internal(set) static var running = 0
    /// The lines of Settings come in once for each opening of its window.
    public static func settingsOpens() { Arrivals.windowOpens() }
}
/// Uncovers from the start to now, once for each opening of the window. For a plot without names or a forecast; one that has them stands in `Opens`.
struct Uncovers: ViewModifier {
    let id: String
    func body(content: Content) -> some View { Opens(id: id) { o in content.modifier(Uncovered(o: o)) } }
}
extension EnvironmentValues {
    /// In a place that is still shut, made before it is asked for so that it opens without a stop.
    @Entry var isBuiltAhead = false
}
/// How far a plot has been drawn since it opened. One value for all of it, so nothing waits in a place that the line has not reached.
struct Opening: Equatable {
    var share = 1.0
    /// The line is there: its end, its name and what may still come fade in now.
    var isThere = true
}
/// One clock for a whole plot: its lines, their heads and what comes after them. With Reduce Motion everything is simply there.
struct Opens<Content: View>: View {
    let id: String
    @ViewBuilder let content: (Opening) -> Content
    @State private var now = Opening()
    @Environment(\.accessibilityReduceMotion) private var isStill
    @Environment(\.isBuiltAhead) private var isAhead
    var body: some View {
        content(now).onAppear { if !isAhead { begin() } else if !ChartOpening.was(id), !isStill { now = .init(share: 0, isThere: false) } }      // built before anybody sees it: it stands at its start, and its clock waits
            .onChange(of: isAhead) { if !isAhead { begin() } }
    }
    private func begin() {
        guard ChartOpening.isFirst(id), !isStill else { if now.share == 0 { now = .init() }; return }
        now = .init(share: 0, isThere: false); ChartOpening.running += 1
        withAnimation(Motion.draw, completionCriteria: .logicallyComplete) { now.share = 1 } completion: { ChartOpening.running -= 1; withAnimation(Motion.fade) { now.isThere = true } }
    }
}
/// The lines and their areas under one edge, which is where their heads are. `to`: how far along the plot the lines go.
struct Uncovered: ViewModifier {
    let o: Opening; var to = 1.0
    func body(content: Content) -> some View { content.mask { Edge(share: o.share, to: to) } }
    private struct Edge: Shape {
        var share: Double, to: Double
        var animatableData: Double { get { share } set { share = newValue } }
        /// Past the last point there is room for a round end.
        func path(in r: CGRect) -> Path { Path(CGRect(x: r.minX - 8, y: r.minY - 8, width: 8 + max(0, share) * to * r.width + (share >= 0.999 ? (1 - to) * r.width + 8 : 0), height: r.height + 16)) }
    }
}
/// The end of each line while it is being drawn: a dot that rides at its head.
struct Riding: View, Animatable {
    var share: Double; let to: Double, heads: [ReplayHead.Course], size: CGFloat
    init(o: Opening, to: Double = 1, heads: [ReplayHead], size: CGFloat = 8) { share = o.share; self.to = to; self.heads = heads.map(\.course); self.size = size }
    nonisolated var animatableData: Double { get { share } set { share = newValue } }
    var body: some View {
        GeometryReader { g in let x = min(1, max(0, share)) * to
            ForEach(heads.indices, id: \.self) { k in if let y = heads[k].y(at: x) { Circle().fill(heads[k].head.colour).padding(1.5).background(Look.ground, in: .circle).frame(width: size + 3, height: size + 3).position(x: min(x, heads[k].head.runs.last?.last?.x ?? x) * g.size.width, y: (1 - y) * g.size.height) } }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
/// Something that stands on a line: it is there from the moment the head of the line passes it.
struct Reached: ViewModifier, Animatable {
    var share: Double; let x: Double
    nonisolated var animatableData: Double { get { share } set { share = newValue } }
    func body(content: Content) -> some View { content.opacity(share >= min(0.999, x) ? 1 : 0) }
}
extension View {
    func isReached(_ o: Opening, at x: Double) -> some View { modifier(Reached(share: o.share, x: x)) }
    /// What stands at the end of a line, or comes after it.
    func follows(_ o: Opening) -> some View { opacity(o.isThere ? 1 : 0) }
    /// The dot at the end, where the riding one has arrived. One is gone in the moment the other is there, so it never pales.
    func takesOver(_ o: Opening) -> some View { opacity(o.isThere ? 1 : 0).animation(nil, value: o.isThere) }
}
