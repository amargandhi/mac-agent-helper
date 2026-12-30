import AppKit

/// Him, and the only drawing of him: the mark of the app, twelve times as large. A solid lid with the eyes left out of it, air, and a thick round bar under it that moves by itself.
/// All numbers are the films' own, y down: the bar is 192 by 18, the lid 168 by 120, and at rest there are 18 between them. A pose says where his bar stands (`x`, and `y` for the floor) and what his lid and his eyes do.
enum MahMark {
    /// At rest he fills a frame of this size from the floor to the top of his lid, with 12 free at each side.
    static let wide = 216.0, high = 156.0
    static let lid: CGPath = { let p = CGMutablePath(); p.move(to: .init(x: 13.85, y: 2.75)); p.addCurve(to: .init(x: 15.75, y: 4.65), control1: .init(x: 14.73, y: 3.07), control2: .init(x: 15.43, y: 3.77)); p.addCurve(to: .init(x: 16, y: 7.7), control1: .init(x: 16, y: 5.45), control2: .init(x: 16, y: 6.2)); p.addLine(to: .init(x: 16, y: 8.98)); p.addCurve(to: .init(x: 15.83, y: 11.05), control1: .init(x: 16, y: 10), control2: .init(x: 16, y: 10.5)); p.addCurve(to: .init(x: 14.55, y: 12.33), control1: .init(x: 15.61, y: 11.64), control2: .init(x: 15.14, y: 12.11)); p.addCurve(to: .init(x: 12.48, y: 12.5), control1: .init(x: 14, y: 12.5), control2: .init(x: 13.5, y: 12.5)); p.addLine(to: .init(x: 5.52, y: 12.5)); p.addCurve(to: .init(x: 3.45, y: 12.33), control1: .init(x: 4.5, y: 12.5), control2: .init(x: 4, y: 12.5)); p.addCurve(to: .init(x: 2.17, y: 11.05), control1: .init(x: 2.86, y: 12.11), control2: .init(x: 2.39, y: 11.64)); p.addCurve(to: .init(x: 2, y: 8.98), control1: .init(x: 2, y: 10.5), control2: .init(x: 2, y: 10)); p.addLine(to: .init(x: 2, y: 7.7)); p.addCurve(to: .init(x: 2.25, y: 4.65), control1: .init(x: 2, y: 6.2), control2: .init(x: 2, y: 5.45)); p.addCurve(to: .init(x: 4.15, y: 2.75), control1: .init(x: 2.57, y: 3.77), control2: .init(x: 3.27, y: 3.07)); p.addCurve(to: .init(x: 7.2, y: 2.5), control1: .init(x: 4.95, y: 2.5), control2: .init(x: 5.7, y: 2.5)); p.addLine(to: .init(x: 10.8, y: 2.5)); p.addCurve(to: .init(x: 13.85, y: 2.75), control1: .init(x: 12.3, y: 2.5), control2: .init(x: 13.05, y: 2.5)); p.closeSubpath()
        var m = CGAffineTransform(scaleX: 12, y: 12); return p.copy(using: &m) ?? p }()
    private static let bar = CGPath(roundedRect: .init(x: -96, y: -9, width: 192, height: 18), cornerWidth: 9, cornerHeight: 9, transform: nil)
    /// The lid a little smaller, for what is inside it: the edge of ink round a level stays 11 wide.
    private static let inside: CGPath = { var m = CGAffineTransform(translationX: 108, y: 90).scaledBy(x: (168 - 22) / 168.0, y: (120 - 22) / 120.0).translatedBy(x: -108, y: -90); return lid.copy(using: &m) ?? lid }()
    /// The ink he stands in on a page, and the blue of the films for what fills him.
    static func ink(dark: Bool) -> CGColor { dark ? CGColor(srgbRed: 0xf4 / 255.0, green: 0xf4 / 255.0, blue: 0xf6 / 255.0, alpha: 1) : CGColor(srgbRed: 0x11 / 255.0, green: 0x11 / 255.0, blue: 0x13 / 255.0, alpha: 1) }
    static func blue(dark: Bool) -> CGColor { dark ? CGColor(srgbRed: 0x2f / 255.0, green: 0x7d / 255.0, blue: 0xf0 / 255.0, alpha: 1) : CGColor(srgbRed: 0x0a / 255.0, green: 0x60 / 255.0, blue: 0xdc / 255.0, alpha: 1) }

    enum Part { case all, bar, lid }
    /// - `ground`: the plain colour he stands on, which shows through his eyes, as in the films. nil: they are really cut out, for glass, for cards and for the dark.
    /// - `peek`: how far one eye is open while the other is as `open` says, the left one under nought.
    /// - `full`: how much of his lid is filled from below, in `blue`. The eyes stay what they are.
    /// - `grid`: pixels to a unit. With it the straight edges of one who stands still lie on whole pixels; the place he is drawn at must be one. He is not moved by more than half a pixel. nil: exactly the films' numbers.
    static func draw(_ pose: MahPose, _ c: CGContext, ink: CGColor, ground: CGColor? = nil, peek: Double = 0, full: Double = 0, blue: CGColor? = nil, grid: Double? = nil, part: Part = .all) {
        let isStraight = grid != nil && pose[.turn] == 0 && pose[.lineTurn] == 0, px = (grid ?? 1) * pose[.size], q = isStraight ? onPixels(pose, px) : pose
        let k = q[.size], top = q[.y] - 18 * k
        c.setFillColor(ink)
        if part != .lid { c.saveGState(); c.translateBy(x: q[.x], y: top + 9 * k); c.rotate(by: q[.lineTurn] * .pi / 180); c.scaleBy(x: k * q[.lineWide], y: k * q[.lineHigh]); c.addPath(bar); c.fillPath(); c.restoreGState() }
        guard part != .bar else { return }
        c.saveGState(); defer { c.restoreGState() }
        c.translateBy(x: q[.x] + q[.dx] * k, y: top - (18 + q[.gap]) * k); c.rotate(by: q[.turn] * .pi / 180); c.scaleBy(x: k * q[.wide], y: k * q[.high]); c.translateBy(x: -108, y: -150)
        let sx = px * q[.wide], sy = px * q[.high], eyes = [-33.0, 33].map { d in
            let h = max(5.4, 36 * (d * peek > 0 ? max(q[.open], abs(peek)) : q[.open])); var r = CGRect(x: 108 + d + q[.lookX] - 9, y: 90 + q[.lookY] - h / 2, width: 18, height: h)
            if isStraight {      // both the same way from his middle, and never less than a pixel high
                func to(_ v: Double, _ s: Double) -> Double { (v * s).rounded() / s }
                let w = max(1, (18 * sx).rounded()) / sx, a = to(24, sx), x = d > 0 ? a : -a - w, foot = 150 - to(150 - r.maxY, sy); r = .init(x: 108 + x + to(q[.lookX], sx), y: foot - max(1, (h * sy).rounded()) / sy, width: w, height: max(1, (h * sy).rounded()) / sy)
            }
            let e = min(r.width, r.height) / 2; return CGPath(roundedRect: r, cornerWidth: e, cornerHeight: e, transform: nil)
        }
        if let ground { c.addPath(lid); c.fillPath(); c.addPath(lid); c.clip(); c.setFillColor(ground); for e in eyes { c.addPath(e); c.fillPath() } } else { c.addPath(lid); for e in eyes { c.addPath(e) }; c.fillPath(using: .evenOdd) }
        if full > 0.001, let blue {
            let r = inside.boundingBoxOfPath, h = r.height * min(full, 1); c.clip(to: .init(x: r.minX, y: r.maxY - h, width: r.width, height: h)); c.addPath(inside); for e in eyes { c.addPath(e) }; c.setFillColor(blue); c.fillPath(using: .evenOdd)
        }
    }
    /// The same pose with its straight edges on whole pixels, `px` to a unit: the thickness of the bar, the air, and the height and the sides of the lid.
    private static func onPixels(_ pose: MahPose, _ px: Double) -> MahPose {
        guard px > 0 else { return pose }; var q = pose; func whole(_ v: Double) -> Double { max(1, (v * px).rounded()) / px }
        let k = q[.size], bar = whole(18 * q[.lineHigh]), air = whole(18 + q[.gap]), tall = whole(120 * q[.high]), at = q[.x] / k * px, side = { (half: Double) in (at - (at - half * px).rounded()) / px }
        q[.lineHigh] = bar / 18; q[.y] += (9 - bar / 2) * k; q[.gap] = air - 27 + bar / 2; q[.high] = tall / 120; q[.wide] = side(84 * q[.wide]) / 84; q[.lineWide] = side(96 * q[.lineWide]) / 96
        return q
    }
}
extension MahPose: Equatable {
    static func == (a: MahPose, b: MahPose) -> Bool { a.values == b.values }
    /// Standing at nought on a floor at nought.
    static let still = MahPose([0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 0, 0, 1, 1])
}
