import CoreGraphics
import Foundation

/// MAH, who signs the picture. The same lid, bar and numbers as MahMark and FaceActs in AppUI, which this target cannot see: change them there and here together.
/// He watches the line being drawn, leaps once with shut eyes when it is done, and is back at rest for the finished picture.
struct ArtMah {
    static let size = 0.4, middle = ArtPage.right - 96 * size, floor = 114.0, left = middle - 96 * size
    private static let lid: CGPath = { let p = CGMutablePath(); p.move(to: .init(x: 13.85, y: 2.75)); p.addCurve(to: .init(x: 15.75, y: 4.65), control1: .init(x: 14.73, y: 3.07), control2: .init(x: 15.43, y: 3.77)); p.addCurve(to: .init(x: 16, y: 7.7), control1: .init(x: 16, y: 5.45), control2: .init(x: 16, y: 6.2)); p.addLine(to: .init(x: 16, y: 8.98)); p.addCurve(to: .init(x: 15.83, y: 11.05), control1: .init(x: 16, y: 10), control2: .init(x: 16, y: 10.5)); p.addCurve(to: .init(x: 14.55, y: 12.33), control1: .init(x: 15.61, y: 11.64), control2: .init(x: 15.14, y: 12.11)); p.addCurve(to: .init(x: 12.48, y: 12.5), control1: .init(x: 14, y: 12.5), control2: .init(x: 13.5, y: 12.5)); p.addLine(to: .init(x: 5.52, y: 12.5)); p.addCurve(to: .init(x: 3.45, y: 12.33), control1: .init(x: 4.5, y: 12.5), control2: .init(x: 4, y: 12.5)); p.addCurve(to: .init(x: 2.17, y: 11.05), control1: .init(x: 2.86, y: 12.11), control2: .init(x: 2.39, y: 11.64)); p.addCurve(to: .init(x: 2, y: 8.98), control1: .init(x: 2, y: 10.5), control2: .init(x: 2, y: 10)); p.addLine(to: .init(x: 2, y: 7.7)); p.addCurve(to: .init(x: 2.25, y: 4.65), control1: .init(x: 2, y: 6.2), control2: .init(x: 2, y: 5.45)); p.addCurve(to: .init(x: 4.15, y: 2.75), control1: .init(x: 2.57, y: 3.77), control2: .init(x: 3.27, y: 3.07)); p.addCurve(to: .init(x: 7.2, y: 2.5), control1: .init(x: 4.95, y: 2.5), control2: .init(x: 5.7, y: 2.5)); p.addLine(to: .init(x: 10.8, y: 2.5)); p.addCurve(to: .init(x: 13.85, y: 2.75), control1: .init(x: 12.3, y: 2.5), control2: .init(x: 13.05, y: 2.5)); p.closeSubpath()
        var m = CGAffineTransform(scaleX: 12, y: 12); return p.copy(using: &m) ?? p }()
    private static let bar = CGPath(roundedRect: .init(x: -96, y: -9, width: 192, height: 18), cornerWidth: 9, cornerHeight: 9, transform: nil)

    private(set) var gap = 0.0, turn = 0.0, lean = 0.0, high = 1.0, up = 0.0, barTurn = 0.0, barWide = 1.0, barHigh = 1.0, lookX = 0.0, lookY = 0.0, open = 1.0

    /// `head`: where the line is just now, across the picture.
    init(_ beat: ArtBeat, head: Double) {
        guard let t = beat.time else { return }
        typealias Move = (at: Double, to: Double, takes: Double, damp: Double)
        func value(_ rest: Double, _ moves: [Move]) -> Double { var v = rest, to = rest; for m in moves { if t > m.at { v += (m.to - to) * ArtBeat.spring(t - m.at, m.takes, m.damp) }; to = m.to }; return v }
        func part(_ a: Double, _ b: Double) -> Double { ArtBeat.smooth((t - a) / (b - a)) }
        // He looks at the head of the line, and at the person again before all stands still.
        let at = ArtBeat.play.to + 60, high = 62.0, takes = 50 * high.squareRoot(), e = at + takes, watches = part(40, 240) * (1 - part(at - 200, at - 60))
        lookX = watches * max(-24, min(6, (head - Self.middle) / 26)); lookY = watches * 15
        // The leap of the films: he gathers himself, his lid goes first and pulls the bar after it, the bar lands first and the lid comes down on it, wide.
        let c = 1.05, l = 0.95, d = -1.0
        gap = value(0, [(at - 200, -13 * c, 0.26, 1), (at - 35, 16 * c, 0.2, 1), (at + takes * 0.5, 2, 0.34, 1), (at + takes * 0.8, 9 * c, 0.24, 1), (e + 8, -15 * l, 0.14, 1), (e + 130, 0, 0.3, 0.72)])
        self.high = value(1, [(at - 212, 1 - 0.12 * c, 0.28, 1), (at - 28, 1 + 0.09 * c, 0.18, 1), (at + takes * 0.45, 1, 0.32, 1), (e + 12, 1 - 0.12 * l, 0.13, 1), (e + 140, 1, 0.31, 0.7)])
        turn = value(0, [(at - 180, -4 * d * c, 0.28, 1), (at - 30, 9 * d * c, 0.25, 1), (at + takes * 0.55, -3 * d * c, 0.34, 1), (e + 18, 4.5 * d * l, 0.17, 1), (e + 150, 0, 0.32, 0.74)])
        lean = value(0, [(at - 200, -5 * d * c, 0.28, 1), (at - 20, 8 * d * c, 0.23, 1), (at + takes * 0.5, 0, 0.34, 1), (e + 5, 6.4 * d * l, 0.17, 1), (e + 140, 0, 0.32, 0.76)])
        barTurn = value(0, [(at + 15, -7 * d * c, 0.23, 1), (at + takes * 0.5, 6 * d * c, 0.27, 1), (e - 55, 0, 0.13, 1)])
        barWide = value(1, [(at + 5, 1 - 0.1 * c, 0.18, 1), (at + takes * 0.6, 0.98, 0.26, 1), (e, 1 + 0.08 * l, 0.08, 1), (e + 130, 1, 0.3, 0.7)])
        barHigh = value(1, [(at + 5, 1 + 0.06 * c, 0.18, 1), (at + takes * 0.6, 1, 0.26, 1), (e, 1 - 0.1 * l, 0.08, 1), (e + 120, 1, 0.3, 0.7)])
        let p = min(1, max(0, (t - at) / takes)); up = 4 * high * p * (1 - p)
        open = 1 - part(at - 60, at + 25) + part(e + 70, e + 180)
        if t < 700 { open *= 1 - part(560, 610) + part(630, 700) }       // a blink, as the line turns round
    }

    func draw(_ c: CGContext) {
        let k = Self.size, top = Self.floor - (up + 18) * k
        c.setFillColor(ArtInk.ink)
        c.saveGState(); c.translateBy(x: Self.middle, y: top + 9 * k); c.rotate(by: barTurn * .pi / 180); c.scaleBy(x: k * barWide, y: k * barHigh); c.addPath(Self.bar); c.fillPath(); c.restoreGState()
        c.saveGState(); defer { c.restoreGState() }
        c.translateBy(x: Self.middle + lean * k, y: top - (18 + gap) * k); c.rotate(by: turn * .pi / 180); c.scaleBy(x: k * (2 - high), y: k * high); c.translateBy(x: -108, y: -150)
        c.addPath(Self.lid); c.fillPath(); c.setFillColor(ArtInk.ground)
        for d in [-33.0, 33] { let h = max(5.4, 36 * open), r = CGRect(x: 108 + d + lookX - 9, y: 90 + lookY - h / 2, width: 18, height: h), e = min(r.width, r.height) / 2; c.addPath(CGPath(roundedRect: r, cornerWidth: e, cornerHeight: e, transform: nil)); c.fillPath() }
    }
}
