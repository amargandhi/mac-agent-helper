import AppKit
import SwiftUI
import HelperCore
import HelperFacts

/// What one lane draws. Two that are equal are the same picture, so nothing is drawn again.
struct WatchPlotPicture: Equatable {
    struct Line: Equatable { var reading: WatchReading, runs: [[WatchRules.Dot]] }
    struct Mark: Equatable { enum Kind { case began, ended, asks }; var at: Double, kind: Kind }
    var span: WatchSpan, top: Double, lines: [Line], marks: [Mark] = []
    /// The tokens of each ten seconds as they were counted, on the scale of the line, which is the mean of a minute.
    var bars: [WatchRules.Dot] = []
    /// When the picked agent worked. Its time stands out, and the lanes of the other Macs step back.
    var focus: ClosedRange<Double>?
    var isOld = false, isLoud = false
    @MainActor init(_ l: WatchLane, span: WatchSpan, top: Double, shown: [WatchReading], picked: WatchRow? = nil, isLoud: Bool = false) {
        self.span = span; self.top = top; isOld = !l.isLive; self.isLoud = isLoud
        // From a whole tenth of the ruler on, and one more before it, so what goes out at the left changes no line that is still there.
        let every = span.seconds / WatchPlotView.parts, first = ((span.start - 4) / every).rounded(.down) * every - every, long = WatchSpan(end: span.end, seconds: span.end - first), points = l.points.filter { $0.at >= first && $0.at <= span.end }
        lines = shown.filter(\.hasLine).compactMap { r in
            if r == .tokens { let d = WatchRules.rates(l, long); return d.isEmpty ? nil : Line(reading: r, runs: [d]) }
            let runs = WatchRules.runs(points, r); return runs.isEmpty ? nil : Line(reading: r, runs: runs)
        }
        if lines.contains(where: { $0.reading == .tokens }) { bars = WatchRules.bars(l, long) }
        marks = (l.part?.events ?? []).compactMap { e in
            guard e.at >= span.start, e.at <= span.end else { return nil }
            return switch e.what { case .began: Mark(at: e.at, kind: .began); case .ended: Mark(at: e.at, kind: .ended); case .asks: Mark(at: e.at, kind: .asks); default: nil }
        }
        if let p = picked, p.mac == l.id, let b = p.agent.began { let from = max(b, span.start), to = min(p.agent.ended ?? span.end, span.end); if to > from { focus = from...to } }
    }
    /// The height of a value in its band: tokens above, the shares of the Mac under them.
    func y(_ r: WatchReading, _ v: Double, _ h: CGFloat) -> CGFloat {
        let tall = lines.contains { $0.reading == .tokens }, both = lines.contains { $0.reading != .tokens }
        let upper = both ? Self.middle(h) : h - 2, band = r == .tokens ? CGRect(x: 0, y: 5, width: 1, height: upper - 5) : tall ? CGRect(x: 0, y: upper + 5, width: 1, height: h - upper - 8) : CGRect(x: 0, y: 5, width: 1, height: h - 8)
        return band.maxY - band.height * CGFloat(min(1, max(0, v / (r == .tokens ? top : 100))))
    }
    /// Where the column of ten seconds stands. The one that is still going on ends at the live edge.
    func column(_ b: WatchRules.Dot, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        let a = max(0, w * CGFloat(span.x(b.at))), z = min(w, w * CGFloat(span.x(b.at + WatchPart.step))), top = y(.tokens, b.value, h); return CGRect(x: a, y: top, width: max(1, z - a - 1), height: max(1, y(.tokens, 0, h) - top))
    }
    /// The dotted line between the two bands. It is where no tokens are used.
    static func middle(_ h: CGFloat) -> CGFloat { (h * 0.52).rounded() + 0.5 }
    func value(_ r: WatchReading, at t: Double) -> Double? {
        guard let l = lines.first(where: { $0.reading == r }) else { return nil }
        for run in l.runs { if let a = run.last(where: { $0.at <= t + 0.001 }), let z = run.last, t <= z.at + 4 { return r == .tokens ? run.first { $0.at >= t }.map { b in b.at > a.at ? a.value + (b.value - a.value) * (t - a.at) / (b.at - a.at) : b.value } ?? a.value : a.value } }
        return nil
    }
}

/// One stretch of the strip as it is drawn: the columns and lines in it, in the places of the strip. Two that are equal are the same picture.
struct WatchPiece: Equatable {
    struct Stroke: Equatable { var reading: WatchReading, x: [CGFloat], y: [CGFloat], slopes: [CGFloat], high: CGFloat }
    struct Column: Equatable { var frame: CGRect, isNew: Bool }
    var strokes: [Stroke] = [], columns: [Column] = []
}

/// The lines of one Mac on a strip that is as long as the ruler. When time goes on the strip goes to the left, and only the piece in which something is new is drawn: a tenth of the ruler, and not the whole of it.
/// What is longer ago is quieter by a veil in the colour of the page that stands still over it. The dots where the shared line crosses the lines are layers of their own, so looking back draws nothing.
final class WatchPlotView: WatchLeaf {
    var picture: WatchPlotPicture? { didSet { if picture != oldValue { show() } } }
    var cursor: Double? { didSet { if cursor != oldValue { place() } } }
    /// How the picture is got when the board has gone on. nil: somebody sets it.
    var source: () -> (picture: WatchPlotPicture, cursor: Double?, pulse: Double?)? = { nil }
    /// How often something of the lines was drawn, and how many pieces that were, for the tests and the measurements.
    private(set) var draws = 0, pieces = 0
    /// The strip is as many pieces as fit under the ruler, and the two at its ends.
    static let parts = 10.0
    var ring = WatchRing()
    private var dots: [WatchReading: CALayer] = [:]
    private let pane = CALayer(), dotted = CALayer(), strip = CALayer(), veil = CAGradientLayer(), focus = CALayer(), brink = CALayer(), grid = CALayer()
    private var there: [Int: (layer: CALayer, what: WatchPiece)] = [:], ticks: [Int: CALayer] = [:], marks: [String: CALayer] = [:]
    /// What all pieces have in common. Where it is another, all of them are drawn anew.
    private struct Paper: Equatable { var size: CGSize, seconds: Double, scale: CGFloat, look: NSAppearance.Name, isLoud: Bool, hasTokens: Bool, hasLoad: Bool }
    private var paper: Paper?, from = 0.0
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    override func follow() {
        guard let s = source() else { return }
        picture = s.picture; cursor = s.cursor; if ring.plays(s.cursor == nil ? s.pulse : nil, at: CACurrentMediaTime()) { ping() }
    }
    override func renew() { paper = nil; show() }

    private func show() {
        guard let p = picture, let host = layer, bounds.width > 20, bounds.height > 20 else { return }
        let w = bounds.width, h = bounds.height, s = scale, inks = WatchInks.of(self), every = p.span.seconds / Self.parts, wide = Double(w) / p.span.seconds
        let hasTokens = p.lines.contains { $0.reading == .tokens }, hasLoad = p.lines.contains { $0.reading != .tokens }, new = Paper(size: bounds.size, seconds: p.span.seconds, scale: s, look: inks.name, isLoud: p.isLoud, hasTokens: hasTokens, hasLoad: hasLoad)
        Self.still {
            if pane.superlayer == nil {
                pane.masksToBounds = true; host.addSublayer(pane); for l in [dotted, strip, veil, focus, brink, grid] { l.anchorPoint = .zero; pane.addSublayer(l) }
                veil.startPoint = .init(x: 0, y: 0.5); veil.endPoint = .init(x: 1, y: 0.5)
            }
            // The places on the strip are counted from a moment not long ago, so they stay small numbers.
            if new != paper || p.span.start < from || (p.span.start - from) * wide > 12_000 {
                paper = new; from = (p.span.start / every).rounded(.down) * every; for x in there.values { x.layer.removeFromSuperlayer() }; for x in ticks.values { x.removeFromSuperlayer() }; for x in marks.values { x.removeFromSuperlayer() }; there = [:]; ticks = [:]; marks = [:]
                pane.frame = bounds; veil.frame = .init(x: 0, y: 0, width: w / 2, height: h); veil.isHidden = p.isLoud; veil.colors = [inks.ground.copy(alpha: 0.58)!, inks.ground.copy(alpha: 0)!]
                dotted.isHidden = !(hasTokens && hasLoad); if !dotted.isHidden { line(across: w, inks, p.isLoud) }
            }
            func x(_ t: Double) -> CGFloat { CGFloat((t - from) * wide) }
            func whole(_ v: CGFloat) -> CGFloat { (v * s).rounded() / s }
            let left = whole(x(p.span.end) - w), at = CGPoint(x: -left, y: 0); strip.position = at; grid.position = at
            // Each column where it begins, also when that has gone out at the left. The one that is still going on ends at the live edge.
            let foot = p.y(.tokens, 0, h), columns = p.bars.map { b in let a = x(b.at), y = p.y(.tokens, b.value, h); return WatchPiece.Column(frame: .init(x: a, y: y, width: max(1, min(x(b.at + WatchPart.step), x(p.span.end)) - 1 - a), height: max(1, foot - y)), isNew: b.at + 2 * WatchPart.step > p.span.end && b == p.bars.last) }
            // The pieces that can be seen, and only those that are not yet as they should be.
            let first = Int(((p.span.start - from) / every).rounded(.down)), last = Int(((p.span.end - from) / every).rounded(.up)) - 1, curves = p.lines.reversed().flatMap { l in l.runs.map { curve(l.reading, $0, p, x, h) } }; var n = 0
            for (k, old) in there where k < first || k > last { old.layer.removeFromSuperlayer(); there[k] = nil }
            for k in first...max(first, last) {
                let a = whole(x(from + Double(k) * every)), z = whole(x(from + Double(k + 1) * every)); var what = WatchPiece()
                what.columns = columns.filter { $0.frame.maxX > a - 1 && $0.frame.minX < z + 1 }
                what.strokes = curves.compactMap { Self.cut($0, from: a - 4, to: z + 4) }
                if let old = there[k] { if old.what == what { continue } } else if what.strokes.isEmpty, what.columns.isEmpty { continue }
                let l = there[k]?.layer ?? { let l = CALayer(); l.anchorPoint = .zero; l.contentsGravity = .topLeft; strip.addSublayer(l); return l }()
                l.contentsScale = s; l.frame = .init(x: a, y: 0, width: z - a, height: h); n += 1
                l.contents = what.strokes.isEmpty && what.columns.isEmpty ? nil : WatchType.picture(.init(width: z - a, height: h), s) { c in c.translateBy(x: -a, y: 0); paint(what, p, h, inks, c) }
                there[k] = (l, what)
            }
            if n > 0 { draws += 1; pieces += n }
            // No group: the pieces do not lie over each other.
            let strength: Float = p.isOld ? 0.45 : 1; for x in there.values where x.layer.opacity != strength { x.layer.opacity = strength }
            focus.isHidden = p.focus == nil; brink.isHidden = p.focus == nil
            if let f = p.focus { let a = x(f.lowerBound) - left, z = x(f.upperBound) - left; focus.backgroundColor = inks.sea.copy(alpha: 0.10); focus.frame = .init(x: a, y: 0, width: z - a, height: h); brink.backgroundColor = inks.sea.copy(alpha: 0.7); brink.frame = .init(x: whole(a), y: 0, width: 1.5, height: h) }
            // The ruler goes on through the lane.
            let marked = Dictionary(p.span.ticks.map { (Int($0), $0) }) { a, _ in a }
            for (k, l) in ticks where marked[k] == nil { l.removeFromSuperlayer(); ticks[k] = nil }
            for (k, t) in marked where ticks[k] == nil { let l = CALayer(); l.anchorPoint = .zero; l.backgroundColor = inks.plain.copy(alpha: p.isLoud ? 0.3 : 0.07); l.frame = .init(x: whole(x(t)), y: 0, width: 1, height: h); grid.addSublayer(l); ticks[k] = l }
            let ground = hasTokens && hasLoad ? h * 0.52 : h, told = Dictionary(p.marks.map { ("\($0.kind) \($0.at)", $0) }) { a, _ in a }
            for (k, l) in marks where told[k] == nil { l.removeFromSuperlayer(); marks[k] = nil }
            for (k, m) in told where marks[k] == nil { let l = CALayer(), box = CGSize(width: 24, height: 22); l.anchorPoint = .zero; l.contentsScale = s; l.contents = WatchType.picture(box, s) { self.mark(m, at: 12, foot: 21, inks, $0) }; l.frame = .init(origin: .init(x: whole(x(m.at) - 12), y: whole(ground - 21)), size: box); grid.addSublayer(l); marks[k] = l }
        }
        place()
    }
    /// The points of a line on the strip. Tokens go through theirs in a curve, so each has its slope.
    private func curve(_ r: WatchReading, _ run: [WatchRules.Dot], _ p: WatchPlotPicture, _ x: (Double) -> CGFloat, _ h: CGFloat) -> WatchPiece.Stroke {
        let xs = run.map { x($0.at) }, ys = run.map { p.y(r, $0.value, h) }, base = p.y(r, 0, h), room = base - p.y(r, .infinity, h), step = max(1, room / 8)
        // The shade begins over the highest point. In steps, so that a line that breathes does not draw everything anew.
        let high = base - ((base - (ys.min() ?? base)) / step).rounded(.up) * step
        return .init(reading: r, x: xs, y: ys, slopes: r == .tokens ? Self.slopes(xs, ys) : [], high: high)
    }
    /// What of a line lies between two places, with a point on either side, so that the lines of two pieces meet.
    private static func cut(_ s: WatchPiece.Stroke, from a: CGFloat, to z: CGFloat) -> WatchPiece.Stroke? {
        guard let f = s.x.first, let l = s.x.last, f <= z, l >= a else { return nil }
        let i = s.x.lastIndex { $0 <= a } ?? 0, j = s.x.firstIndex { $0 >= z } ?? s.x.count - 1; guard i <= j else { return nil }
        return .init(reading: s.reading, x: Array(s.x[i...j]), y: Array(s.y[i...j]), slopes: s.slopes.isEmpty ? [] : Array(s.slopes[i...j]), high: s.high)
    }
    private func paint(_ what: WatchPiece, _ p: WatchPlotPicture, _ h: CGFloat, _ inks: WatchInks, _ c: CGContext) {
        for b in what.columns {
            let round = min(1.5, b.frame.width / 2, b.frame.height / 2); c.setFillColor(inks.sea.copy(alpha: b.isNew ? 0.6 : p.isLoud ? 0.5 : 0.28)!)
            c.addPath(CGPath(roundedRect: b.frame, cornerWidth: round, cornerHeight: round, transform: nil)); c.fillPath()
        }
        for l in what.strokes {
            guard let shade = inks.of(l.reading), let ax = l.x.first, let zx = l.x.last else { continue }
            if l.x.count == 1 { c.setFillColor(shade); c.fillEllipse(in: .init(x: ax - 1, y: l.y[0] - 1, width: 2, height: 2)); continue }
            let path = CGMutablePath(); path.move(to: .init(x: ax, y: l.y[0]))
            if l.slopes.isEmpty { for i in 1..<l.x.count { path.addLine(to: .init(x: l.x[i], y: l.y[i])) } } else { Self.smooth(path, l.x, l.y, l.slopes) }
            let base = p.y(l.reading, 0, h)
            if !p.isLoud, l.reading != .memory {
                let fill = path.mutableCopy()!; fill.addLine(to: .init(x: zx, y: base)); fill.addLine(to: .init(x: ax, y: base)); fill.closeSubpath(); c.saveGState(); c.addPath(fill); c.clip()
                if let g = CGGradient(colorsSpace: WatchType.space, colors: [shade.copy(alpha: l.reading == .tokens ? 0.34 : 0.15)!, shade.copy(alpha: 0.01)!] as CFArray, locations: [0, 1]) { c.drawLinearGradient(g, start: .init(x: 0, y: l.high), end: .init(x: 0, y: base), options: []) }
                c.restoreGState()
            }
            c.addPath(path); c.setStrokeColor(shade); c.setLineWidth(p.isLoud ? 2.4 : l.reading == .tokens ? 1.9 : 1.4); c.setLineJoin(.round); c.setLineCap(.round)
            // The dashes are counted along the strip, so they do not creep and go on from piece to piece.
            if l.reading == .memory { c.setLineDash(phase: ax.truncatingRemainder(dividingBy: 7), lengths: [4, 3]) }; c.strokePath(); c.setLineDash(phase: 0, lengths: [])
        }
    }
    /// The dotted line between the two bands. It lies under the veil and is not to be quieter there.
    private func line(across w: CGFloat, _ inks: WatchInks, _ isLoud: Bool) {
        let h = bounds.height, y = WatchPlotPicture.middle(h), full: CGFloat = isLoud ? 0.4 : 0.12
        dotted.contentsScale = scale; dotted.contentsGravity = .topLeft; dotted.frame = .init(x: 0, y: y - 0.5, width: w, height: 1)
        dotted.contents = WatchType.picture(.init(width: w, height: 1), scale) { c in for i in 0..<Int(w / 5) + 1 { let x = CGFloat(i) * 5, seen = isLoud ? 1 : 0.42 + 0.58 * min(1, x / (w / 2)); c.setFillColor(inks.plain.copy(alpha: min(1, full * inks.plain.alpha / seen))!); c.fill(CGRect(x: x, y: 0, width: 2, height: 1)) } }
    }
    /// A branch that opens, one that folds back into the line, and a question.
    private func mark(_ m: WatchPlotPicture.Mark, at x: CGFloat, foot: CGFloat, _ inks: WatchInks, _ c: CGContext) {
        let shade = m.kind == .asks ? inks.ask : m.kind == .began ? inks.sea : inks.memory, up: CGFloat = 13, y = foot - 1, s: CGFloat = m.kind == .ended ? -1 : 1
        c.setStrokeColor(shade); c.setFillColor(shade); c.setLineWidth(1.5); c.setLineCap(.round)
        c.move(to: .init(x: x - 9 * s, y: y)); c.addCurve(to: .init(x: x, y: y - up), control1: .init(x: x - 2 * s, y: y), control2: .init(x: x, y: y - 3)); c.strokePath()
        if m.kind == .ended { c.setLineWidth(1.5); c.strokeEllipse(in: .init(x: x - 2.5, y: y - up - 3.5, width: 5, height: 5)) } else { c.fillEllipse(in: .init(x: x - 3, y: y - up - 4, width: 6, height: 6)) }
    }
    /// A curve through all points that never goes over or under two neighbours, so it shows no peak that was not there.
    static func slopes(_ x: [CGFloat], _ y: [CGFloat]) -> [CGFloat] {
        let n = x.count; guard n > 2 else { return [CGFloat](repeating: n == 2 && x[1] > x[0] ? (y[1] - y[0]) / (x[1] - x[0]) : 0, count: n) }
        var slope = [CGFloat](repeating: 0, count: n - 1), m = [CGFloat](repeating: 0, count: n)
        for i in 0..<n - 1 { let d = x[i + 1] - x[i]; slope[i] = d > 0 ? (y[i + 1] - y[i]) / d : 0 }
        m[0] = slope[0]; m[n - 1] = slope[n - 2]
        for i in 1..<n - 1 { m[i] = slope[i - 1] * slope[i] <= 0 ? 0 : 2 * slope[i - 1] * slope[i] / (slope[i - 1] + slope[i]) }
        return m
    }
    private static func smooth(_ path: CGMutablePath, _ x: [CGFloat], _ y: [CGFloat], _ m: [CGFloat]) {
        for i in 0..<x.count - 1 { let d = (x[i + 1] - x[i]) / 3; path.addCurve(to: .init(x: x[i + 1], y: y[i + 1]), control1: .init(x: x[i] + d, y: y[i] + m[i] * d), control2: .init(x: x[i + 1] - d, y: y[i + 1] - m[i + 1] * d)) }
    }

    /// The dots stand on the lines at the moment that is looked at, else at the newest reading.
    private func place() {
        guard let p = picture, let host = layer, bounds.width > 20 else { return }
        let inks = WatchInks.of(self)
        Self.still {
            for r in WatchReading.allCases where r.hasLine {
                let t: Double? = cursor ?? p.lines.first { $0.reading == r }?.runs.last?.last?.at
                guard let t, let v = p.value(r, at: t), p.span.x(t) >= 0, let shade = inks.of(r) else { dots[r]?.isHidden = true; continue }
                let side: CGFloat = r == .tokens ? 8 : 7
                let d = dots[r] ?? { let d = CALayer(); d.borderWidth = 1; dots[r] = d; host.addSublayer(d); return d }()
                d.isHidden = false; d.cornerRadius = side / 2; d.backgroundColor = p.isOld && cursor == nil ? inks.memory : shade; d.borderColor = inks.ground
                d.frame = CGRect(x: min(bounds.width - side / 2, bounds.width * CGFloat(p.span.x(t))) - side / 2, y: p.y(r, v, bounds.height) - side / 2, width: side, height: side)
            }
        }
    }
    /// One short ring round the newest token rate, when it has changed and somebody may see things move.
    func ping() {
        guard let d = dots[.tokens], !d.isHidden, let host = layer else { return }
        let r = CALayer(); r.frame = d.frame; r.cornerRadius = d.cornerRadius; r.borderWidth = 1.5; r.borderColor = d.backgroundColor; r.opacity = 0; host.addSublayer(r)
        let s = CABasicAnimation(keyPath: "transform.scale"); s.fromValue = 1; s.toValue = 3.2; let o = CABasicAnimation(keyPath: "opacity"); o.fromValue = 0.8; o.toValue = 0
        let g = CAAnimationGroup(); g.animations = [s, o]; g.duration = 0.6; g.timingFunction = CAMediaTimingFunction(name: .easeOut); g.preferredFrameRateRange = .init(minimum: 15, maximum: 30, preferred: 30)
        CATransaction.begin(); CATransaction.setCompletionBlock { r.removeFromSuperlayer() }; r.add(g, forKey: "ping"); CATransaction.commit()
    }
}

/// When the dot of the tokens answers: the rate is a quarter over the lowest since the last ring, and that ring was ten seconds ago.
/// While a ring grows the window is put together anew for every picture of the screen, so with agents at work it would otherwise never rest.
struct WatchRing {
    static let rise = 1.25, pause = 10.0
    private var low: Double?, last = -Double.infinity
    /// nil: no rate, or somebody who wants nothing to move. The next rate is then a new start.
    mutating func plays(_ rate: Double?, at t: Double) -> Bool {
        guard let rate else { low = nil; return false }
        guard let from = low else { low = rate; return false }
        guard rate >= max(1, from * Self.rise), t - last >= Self.pause else { low = min(from, rate); return false }
        low = rate; last = t; return true
    }
}

struct WatchPlot: NSViewRepresentable {
    let board: WatchBoard, state: WatchLaneState, isLoud: Bool
    /// The dot of the tokens may answer a rise. Not with Reduce Motion, and not in a picture.
    let moves: Bool
    func makeNSView(context: Context) -> WatchPlotView { let v = WatchPlotView(); update(v); board.join(v); return v }
    func updateNSView(_ v: WatchPlotView, context: Context) { update(v) }
    private func update(_ v: WatchPlotView) {
        v.source = { [board, state, isLoud, moves] in
            let l = state.lane; return (WatchPlotPicture(l, span: board.span, top: board.top, shown: board.layout.readings, picked: board.row(board.picked), isLoud: isLoud), board.cursor, moves && l.isLive ? WatchRules.rate(l, at: board.edge) : nil)
        }
        v.follow()
    }
}

/// The times over the lanes. Each is drawn once and goes to the left with the lines; the end says "Now", or when it was.
final class WatchRulerView: WatchLeaf {
    var source: () -> (span: WatchSpan, isLive: Bool) = { (WatchSpan(end: 0, seconds: 300), true) }
    private(set) var draws = 0
    /// The times that can be seen, and the end.
    var words: [String] { times.filter { !$0.value.layer.isHidden }.keys.sorted().map { WatchWords.clock(Double($0)) } + (shown.map { [$0.isLive ? WatchWords.now : WatchWords.clock($0.span.end)] } ?? []) }
    private var shown: (span: WatchSpan, isLive: Bool)?, times: [Int: (layer: CALayer, wide: CGFloat)] = [:], end = CALayer(), said = "", wide: CGFloat = 0
    override func follow() { let s = source(); if let o = shown, o.span == s.span, o.isLive == s.isLive { return }; shown = s; show() }
    override func renew() { for t in times.values { t.layer.removeFromSuperlayer() }; times = [:]; said = ""; show() }
    private func word(_ t: String, _ weight: NSFont.Weight, _ ink: CGColor, _ l: CALayer) -> CGFloat {
        draws += 1; let f = WatchType.font(12, weight), line = WatchType.line(t, f, ink), w = WatchType.width(line), s = scale, h = bounds.height
        l.contentsScale = s; l.contentsGravity = .topLeft; l.bounds = .init(x: 0, y: 0, width: (w * s).rounded(.up) / s + 2, height: h); l.contents = WatchType.picture(l.bounds.size, s) { WatchType.put(line, x: 1, y: WatchType.base(f, in: h, s), $0) }; return w
    }
    private func show() {
        guard let (span, isLive) = shown, let host = layer, bounds.width > 20, bounds.height > 4 else { return }
        let s = scale, w = bounds.width, inks = WatchInks.of(self)
        Self.still {
            if end.superlayer == nil { end.anchorPoint = .zero; host.addSublayer(end) }
            let t = isLive ? WatchWords.now : WatchWords.clock(span.end); if t + "\(isLive)" != said { said = t + "\(isLive)"; wide = word(t, .medium, isLive ? inks.sea : inks.quiet, end); end.position = .init(x: w - (wide * s).rounded() / s - 1, y: 0) }
            // The end says when it was. A mark that says the same beside it is left out.
            let all = Dictionary(span.ticks.filter { isLive || WatchWords.clock($0) != t }.map { (Int($0), $0) }) { a, _ in a }
            for (k, x) in times where all[k] == nil { x.layer.removeFromSuperlayer(); times[k] = nil }
            for (k, t) in all {
                let x = times[k] ?? { let l = CALayer(); l.anchorPoint = .zero; host.addSublayer(l); let n = (l, word(WatchWords.clock(t), .regular, inks.quiet, l)); times[k] = n; return n }()
                let at = w * CGFloat(span.x(t)), fits = at - x.wide / 2 >= -2 && at + x.wide / 2 < w - wide - 10; if x.layer.isHidden == fits { x.layer.isHidden = !fits }
                x.layer.position = .init(x: ((at - x.wide / 2) * s).rounded() / s - 1, y: 0)
            }
        }
    }
}
struct WatchRuler: NSViewRepresentable {
    let board: WatchBoard
    func makeNSView(context: Context) -> WatchRulerView { let v = WatchRulerView(); v.source = { [board] in (board.span, board.head.hasLive && board.held == nil) }; v.follow(); board.join(v); return v }
    func updateNSView(_ v: WatchRulerView, context: Context) { v.follow() }
}
