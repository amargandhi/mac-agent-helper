import SwiftUI
import AppKit

/// The eyes, on a grid of 18 by 18 points, y down. One rule for all: nothing is squashed. The upper lid travels
/// and what is under it is covered. Closed is one shallow line where the lids met, never a deep bowl.
/// How far the lid is up (`open`, 0 to 1, a little over 1 is wide), where it looks (`look`, -1 to 1, and `down`, 0 to 1), how far the lashes are out, and the dot for "waits for you".
/// For the Mac's face alone: `peek`, how far one eye is open while the other sleeps, the left one under nought; `glad`, the shut eyes as two small arches; `lift`, how much taller the lid stands on its hinge (a breath, a stretch, and half shut under nought). `down` under nought is up.
struct EyePose: Equatable {
    var open = 1.0, look = 0.0, down = 0.0, lashes = 0.0, dot = 0.0, peek = 0.0, glad = 0.0, lift = 0.0
    static let rest = EyePose(), aside = EyePose(look: 1), closed = EyePose(open: 0, lashes: 1), waiting = EyePose(open: 1.12, dot: 1)
    /// A blink from the time since it began. Down in 0.09 s, shut for 0.03 s, up in 0.20 s. The way down is quicker than the way up, as a real lid's is.
    static let blinkSeconds = 0.32
    static func blink(_ t: Double) -> Double {
        func ease(_ p: Double) -> Double { let p = min(max(p, 0), 1); return p * p * (3 - 2 * p) }
        return t < 0.105 ? 1 - ease(t / 0.09) : ease((t - 0.12) / 0.2)
    }
}
enum EyeInk {
    static func p(_ x: Double, _ y: Double) -> CGPoint { .init(x: x, y: y) }
    static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    static func ease(_ v: Double, _ from: Double, _ to: Double) -> Double { let p = min(max((v - from) / (to - from), 0), 1); return p * p * (3 - 2 * p) }
    static func disc(_ x: Double, _ y: Double, _ r: Double) -> CGPath { CGPath(ellipseIn: .init(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: nil) }
    static func line(_ q: CGPath, _ w: Double) -> CGPath { q.copy(strokingWithWidth: w, lineCap: .round, lineJoin: .round, miterLimit: 4) }

    // MARK: One eye, for Keep awake
    /// The upper lid. Open its top is at 4.5, shut at 10.7. Its top leans up to 0.5 pt after the look.
    static func upper(_ e: EyePose, _ m: CGMutablePath, corner: Double = 9.3) { let y = mix(10.7, 4.5, e.open), x = 9 + 0.5 * e.look, c = mix(0.52, 0.42, e.open)
        m.move(to: p(1.6, corner)); m.addCurve(to: p(x, y), control1: p(3.3, mix(corner, y, c + 0.12)), control2: p(5.7, y)); m.addCurve(to: p(16.4, corner), control1: p(12.3, y), control2: p(14.7, mix(corner, y, c + 0.12))) }
    /// The lower lid, from right to left. It hardly moves until the upper one is nearly there.
    static func lower(_ e: EyePose, _ m: CGMutablePath, corner: Double = 9.3) { let s = 1 - min(1, e.open), y = 13.2 - 2.5 * s * s
        m.addCurve(to: p(9, y), control1: p(14.7, mix(corner, y, 0.62)), control2: p(12.1, y)); m.addCurve(to: p(1.6, corner), control1: p(5.9, y), control2: p(3.3, mix(corner, y, 0.62))) }
    /// A finer pen the larger the eye is drawn, as in a typeface: 0.9 of a point at 18, a little over a point at 48.
    /// Shut and under 20 its line is 1.3, as wide as that of the gear beside it: a finer one is a stray dash there.
    static func pen(side: Double, open: Double = 1) -> Double { let pt = mix(mix(0.9, 1.15, min(max((side - 18) / 30, 0), 1)), max(1.3, mix(0.9, 1.15, min(max((side - 18) / 30, 0), 1))), hasLashes(side: side) ? 0 : 1 - ease(open, 0, 0.3)); return max(pt * 18 / max(side, 12), 0.35) }
    /// Under 20 a shut lid hangs deeper and its lashes are longer, so that it fills half the height of its neighbours. The larger ones have room to be shallow.
    static func dip(side: Double, open: Double) -> Double { hasLashes(side: side) ? 0 : 1 - ease(open, 0, 0.45) }
    static func hasLashes(side: Double) -> Bool { side >= 20 }
    /// How long the lashes are for their size. Short ones go when a pixel cannot hold them.
    static func lashes(side: Double, open: Double) -> Double { side < 14 ? 0 : max(0, (0.08 - open) / 0.08) }
    /// The eye standing still, for a list or a tile: as large as a symbol of 13 points beside it.
    @MainActor static let open = still(EyePose(open: 1)), shut = still(EyePose(open: 0, lashes: 1))
    private static func still(_ e: EyePose) -> NSImage {
        let i = NSImage(size: NSSize(width: 18, height: 12), flipped: true) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.setFillColor(.black); c.setStrokeColor(.black); c.translateBy(x: 0, y: -3); almond(e, c, pen: pen(side: 18, open: e.open), dip: dip(side: 18, open: e.open)); return true
        }
        i.isTemplate = true; return i
    }
    /// Two lids that cover an iris with a glint in it. The lower lid and the lashes are drawn lighter than the upper lid.
    static func almond(_ e: EyePose, _ c: CGContext, pen: Double = 0.9, dip: Double = 0) {
        let corner = 9.3 - 2.1 * dip
        let whole = CGMutablePath(), up = CGMutablePath(), low = CGMutablePath(); upper(e, whole, corner: corner); lower(e, whole, corner: corner); whole.closeSubpath(); upper(e, up, corner: corner); low.move(to: p(16.4, corner)); lower(e, low, corner: corner)
        let x = 9 + 2.4 * e.look, iris = CGMutablePath(); iris.addPath(disc(x, 8.9, 2.25)); iris.addPath(disc(x + 0.8, 8.05, 0.62))
        c.saveGState(); c.addPath(whole); c.clip(); c.addPath(iris); c.fillPath(using: .evenOdd); c.restoreGState()
        c.addPath(line(up, pen)); c.fillPath(); c.addPath(line(low, pen * 0.75)); c.fillPath()
        guard e.lashes > 0.02 else { return }
        let far = 1 + 0.35 * dip, side = 10.35 - 0.5 * dip
        for (x, y, dx, dy) in [(4.9, side, -0.62 * far, 1.15 * far), (9.0, 10.85, 0.0, 1.45 * far), (13.1, side, 0.62 * far, 1.15 * far)] { let q = CGMutablePath(); q.move(to: p(x, y)); q.addLine(to: p(x + dx * e.lashes, y + dy * e.lashes)); c.addPath(line(q, pen * 0.75)); c.fillPath() }
    }
    /// The same eye as one path on the same grid, for a shape.
    static func almondPath(_ e: EyePose, pen: Double = 0.9, dip: Double = 0) -> Path {
        let corner = 9.3 - 2.1 * dip
        let whole = CGMutablePath(), up = CGMutablePath(), low = CGMutablePath(); upper(e, whole, corner: corner); lower(e, whole, corner: corner); whole.closeSubpath(); upper(e, up, corner: corner); low.move(to: p(16.4, corner)); lower(e, low, corner: corner)
        let x = 9 + 2.4 * e.look, iris = CGMutablePath(); iris.addPath(disc(x, 8.9, 2.25)); iris.addPath(disc(x + 0.8, 8.05, 0.62))
        var out = iris.intersection(whole, using: .evenOdd).union(line(up, pen), using: .winding).union(line(low, pen * 0.75), using: .winding)
        if e.lashes > 0.02 {
            let far = 1 + 0.35 * dip, side = 10.35 - 0.5 * dip
            for (x, y, dx, dy) in [(4.9, side, -0.62 * far, 1.15 * far), (9.0, 10.85, 0.0, 1.45 * far), (13.1, side, 0.62 * far, 1.15 * far)] {
                let q = CGMutablePath(); q.move(to: p(x, y)); q.addLine(to: p(x + dx * e.lashes, y + dy * e.lashes))
                out = out.union(line(q, pen * 0.75), using: .winding)
            }
        }
        return Path(out)
    }

    // MARK: The Mac with two eyes, for the menu bar and the mark
    /// One eye of the Mac, with its middle at nought, in points of the menu bar. It is one stroke with round ends in every frame, so there is never a corner or a flat cut: open it is the upright pill
    /// of the icon, the lid comes down over it as a curve, and what is left turns into one short line, lying a little deeper in the middle. Shut it is hardly wider than open.
    static let halfWidth = 0.68, halfHeight = 1.384, halfShut = 0.95
    /// `pen`: the line of the shut eye. `glad`: 1 turns that line over into a small arch, and the eye is then shut from below, as a cheek does it.
    static func small(_ open: Double, fine: Bool = true, glad: Double = 0, pen: Double = 0.62) -> CGPath {
        let o = max(0, open), s = min(1, o), h = halfHeight * max(1, o), pen = fine ? pen : 0.9, meet = fine ? mix(0.42, 0.1, glad) : 0
        // The lid that travels goes all the way, and the other one moves only when it is nearly there.
        let far = ease(s, 0, 0.7), top = mix(meet - pen / 2, -h, mix(s, far, glad)), foot = mix(meet + pen / 2, h, mix(far, s, glad))
        let shut = mix(halfShut, 1.15, glad), half = mix(shut, halfWidth, min(1, s / 0.7)), tall = foot - top, y = (top + foot) / 2, q = CGMutablePath()
        if tall >= 2 * half { q.move(to: p(0, top + half)); q.addLine(to: p(0, max(foot - half, top + half + 0.001))); return line(q, 2 * half) }
        // Lower than it is wide: it lies, and bends no more than a stroke as thick as this can without a fold.
        let x = max(half - tall / 2, 0.001), bend = fine ? min(mix(0.3, 0.55, glad), 0.45 * x * x / tall) : 0, sag = glad > 0.5 ? -bend : bend
        q.move(to: p(-x, y - sag * 0.6)); q.addQuadCurve(to: p(x, y - sag * 0.6), control: p(0, y + sag * 1.4)); return line(q, tall)
    }
    static func plate(_ r: CGRect, _ a: Double, _ b: Double) -> CGPath { UnevenRoundedRectangle(topLeadingRadius: a, bottomLeadingRadius: b, bottomTrailingRadius: b, topTrailingRadius: a, style: .continuous).path(in: r).cgPath }
    /// The icon the owner knows, at its size, moved by up to 0.3 pt so that every straight edge lies on a whole point. Its middle is at 8.5.
    static let lid = CGRect(x: 2, y: 4, width: 13, height: 9), middle = 8.5
    /// The lines of the face at another size, in units of the grid: finer the larger it stands, as in a typeface. At 18 it is the menu bar's own. `scale`: pixels to a point.
    static func facePens(side: Double, scale: Double) -> (outline: Double, eye: Double) {
        let p = min(max((side - 18) / 62, 0), 1), k = side / 18
        return (max(1, (mix(1, 1.7, p) * scale).rounded()) / scale / k, mix(0.62, 1.5, p) / k)
    }
    enum FacePart { case all, base, lid }
    /// `full` is 1 at work and 0 at rest. The level rises from the hinge, and the eyes are holes below it and ink above it.
    /// `known` is 1, and 0 when nobody can say: the outline goes faint as well as the eyes shut, so at one pixel to a point it is no longer taken for a Mac at rest.
    /// `alarm` is 1 for a helper that does not answer: the eyes go and "!" stands in their place. `fine`: two pixels to a point, or more.
    /// `isSolid`: the mark itself, as on the app icon and the website: the whole lid in ink with the eyes left out of it, at any size. `tint`: the light on the screen in a colour, where it says how much of something is there.
    /// `side`: the points the grid of 18 stands for, with `scale` pixels to a point. Straight edges are put on whole pixels at any size. Larger than the menu bar's, the level is a soft light on the screen, so that the face stays a drawing of fine lines.
    static func mac(_ e: EyePose, _ c: CGContext, full: Double, alarm: Double = 0, known: Double = 1, fine: Bool = true, side: Double = 18, scale: Double = 1, ink: CGColor = .black, part: FacePart = .all, isSolid: Bool = false, tint: CGColor? = nil) {
        let full = isSolid ? 1 : full, k = side / 18, px = k * scale, pens = facePens(side: side, scale: scale), pen = pens.outline
        func snap(_ v: Double) -> Double { side == 18 ? v : (v * px).rounded() / px }
        let sure = mix(0.45, 1, min(max(known, 0), 1))
        c.setFillColor(ink)
        if part != .lid { let h = side == 18 ? 1 : pen; c.addPath(CGPath(roundedRect: .init(x: snap(1), y: snap(14), width: snap(16) - snap(1), height: h), cornerWidth: h / 2, cornerHeight: h / 2, transform: nil)); c.setAlpha(sure); c.fillPath(); c.setAlpha(1) }
        guard part != .base else { return }
        let foot = snap(lid.maxY), top = snap(foot - (foot - snap(lid.minY)) * (1 + e.lift)), lid = CGRect(x: snap(lid.minX), y: top, width: snap(lid.maxX) - snap(lid.minX), height: foot - top)
        let eyes = CGMutablePath(), ring = CGMutablePath(), level = tint == nil ? lid.maxY - lid.height * full : lid.maxY - pen - (lid.height - 2 * pen) * full      // a share is one of what is seen inside the outline
        if alarm < 0.5 {      // first the eyes go, then "!" comes
            let both = small(e.open, fine: fine, glad: e.glad, pen: pens.eye), one = abs(e.peek) > e.open ? small(abs(e.peek), fine: fine, pen: pens.eye) : both, apart = fine ? 2.34 : 2.0, k = 1 - 2 * alarm
            for s in [-1.0, 1] { eyes.addPath(s * e.peek > 0 ? one : both, transform: CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: middle + s * apart * k + 1.5 * e.look, ty: lid.maxY - 4.5 * (1 + e.lift) - 0.3 * abs(e.look) + (e.down < 0 ? 1.0 : 0.75) * e.down)) }
        }
        if alarm > 0.5 { let k = 2 * alarm - 1, h = 3.3 * k, w = 1.3
            eyes.addPath(CGPath(roundedRect: .init(x: middle - w / 2, y: 6.0, width: w, height: max(h, w)), cornerWidth: w / 2, cornerHeight: w / 2, transform: nil)); eyes.addPath(disc(middle, 10.75, 0.75 * k)) }
        ring.addPath(plate(lid, 2.8, 1.97)); ring.addPath(plate(lid.insetBy(dx: pen, dy: pen), 2.8 - pen, 1.97 - pen))
        c.addPath(ring); c.setAlpha(sure); c.fillPath(using: .evenOdd); c.setAlpha(1)
        if side > 24, !isSolid {
            if full > 0 { c.saveGState(); c.clip(to: .init(x: 0, y: level, width: 18, height: lid.maxY - level)); c.addPath(plate(lid.insetBy(dx: pen, dy: pen), 2.8 - pen, 1.97 - pen)); c.setFillColor(tint ?? ink); c.setAlpha(tint == nil ? 0.14 : 0.45); c.fillPath(); c.restoreGState() }
            c.addPath(eyes); c.fillPath(using: .winding)
        } else {
        if full > 0 { c.saveGState(); c.clip(to: .init(x: 0, y: level, width: 18, height: lid.maxY - level)); c.addPath(plate(lid, 2.8, 1.97)); c.fillPath(); c.setBlendMode(.clear); c.addPath(eyes); c.fillPath(using: .winding); c.restoreGState() }
        if full < 1 { c.saveGState(); c.clip(to: .init(x: 0, y: -4, width: 18, height: level + 4)); c.addPath(eyes); c.fillPath(using: .winding); c.restoreGState() }
        }
        // "Waits for you": a dot at the corner with a clear ring round it, so it stays a dot on any wallpaper.
        guard e.dot > 0.02 else { return }
        let x = 15.0, y = 4.0
        c.saveGState(); c.setBlendMode(.clear); c.addPath(disc(x, y, 3.25 * e.dot)); c.fillPath(); c.restoreGState(); c.addPath(disc(x, y, 2.25 * e.dot)); c.fillPath()
    }
}
