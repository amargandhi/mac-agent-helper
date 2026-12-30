import CoreGraphics
import CoreText
import Foundation

/// Few and flat colours, so a GIF keeps them exactly. The ground, the ink and the blue are those of the set-up films in the dark.
enum ArtInk {
    static let ground = hex(0x1C1C1E), ink = hex(0xF4F4F6), quiet = hex(0xAEAEB5), rule = hex(0x343438), trace = hex(0x48484E), faint = hex(0x77777F)
    static let main = hex(0x3E8BFF), helpers = hex(0x27B08F)
    /// Sub-agents side by side, in the order they started. Checked for colour blindness on this ground. Of more than these, all have the one colour of sub-agents: no colour stands for two of them.
    static let agents = [0x27B08F, 0xA86BF0, 0xD98A1E, 0xE0609A, 0x2AA5CF, 0x8A9A2E].map { hex($0) }

    static func hex(_ h: Int) -> CGColor { CGColor(srgbRed: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255, alpha: 1) }
    /// A colour on its way to another one, never see-through.
    static func mix(_ a: CGColor, _ b: CGColor, _ p: Double) -> CGColor {
        guard let x = a.components, let y = b.components, x.count > 2, y.count > 2 else { return a }; let p = min(1, max(0, p))
        return CGColor(srgbRed: x[0] + (y[0] - x[0]) * p, green: x[1] + (y[1] - x[1]) * p, blue: x[2] + (y[2] - x[2]) * p, alpha: 1)
    }
    static func pale(_ c: CGColor) -> CGColor { mix(ground, c, 0.26) }
}

struct ArtPen {
    let c: CGContext
    func line(_ p: CGPath, _ colour: CGColor, _ width: Double) {
        c.setStrokeColor(colour); c.setLineWidth(width); c.setLineCap(.round); c.setLineJoin(.round); c.addPath(p); c.strokePath()
    }
    func fill(_ p: CGPath, _ colour: CGColor) { c.setFillColor(colour); c.addPath(p); c.fillPath() }
    func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ colour: CGColor) { c.setFillColor(colour); c.fill(CGRect(x: x, y: y, width: w, height: h)) }
    /// A point with a ring of the ground round it.
    func dot(_ at: CGPoint, _ r: Double, _ colour: CGColor, ring: Double = 4) {
        guard r > 0.2 else { return }; func circle(_ r: Double) -> CGRect { CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r) }
        if ring > 0 { c.setFillColor(ArtInk.ground); c.fillEllipse(in: circle(r + ring)) }
        c.setFillColor(colour); c.fillEllipse(in: circle(r))
    }
    func ring(_ at: CGPoint, _ r: Double, _ colour: CGColor, _ width: Double) { guard width > 0.1 else { return }; c.setStrokeColor(colour); c.setLineWidth(width); c.strokeEllipse(in: CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r)) }
    /// What lies left of the line's head, or right of it.
    func only(from a: Double, to b: Double, _ f: () -> Void) {
        guard b > a else { return }; c.saveGState(); c.clip(to: CGRect(x: a, y: 0, width: b - a, height: Double(ReplayArt.height))); f(); c.restoreGState()
    }
}

struct ArtText {
    enum Weight: Double { case regular = 0, medium = 0.23, semibold = 0.3 }
    let line: CTLine, width: Double
    init(_ s: String, _ size: Double, _ weight: Weight, _ colour: CGColor) {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let look = CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute: [kCTFontWeightTrait: weight.rawValue]] as CFDictionary), font = CTFontCreateCopyWithAttributes(base, size, nil, look)
        line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): colour]))
        width = CTLineGetTypographicBounds(line, nil, nil, nil)
    }
    /// `y`: the line the letters stand on.
    func draw(_ pen: ArtPen, x: Double, y: Double) {
        pen.c.saveGState(); pen.c.textMatrix = CGAffineTransform(scaleX: 1, y: -1); pen.c.textPosition = CGPoint(x: x, y: y); CTLineDraw(line, pen.c); pen.c.restoreGState()
    }
}

/// Figures as the app writes them in English. Fixed, because the picture goes to people whose language nobody knows.
enum ArtWords {
    private static let english = Locale(identifier: "en_GB")
    static func whole(_ n: Int) -> String { n.formatted(.number.locale(english)) }
    /// 950, 12K, 4.2M, 1.3B.
    static func tokens(_ n: Int) -> String {
        for (size, unit) in [(1e9, "B"), (1e6, "M"), (1e3, "K")] where Double(n) >= size * 0.9995 { let v = Double(n) / size; return v.formatted(.number.precision(.fractionLength(0...(v < 9.95 ? 1 : 0))).locale(english)) + unit }
        return whole(n)
    }
    /// `isFloor`: it stands after "at least", so it is never rounded up.
    static func dollars(_ v: Double, isFloor: Bool = false) -> String {
        if v > 0, v < 0.01 { return isFloor ? "$0" : "<$0.01" }
        let v = !isFloor ? v : v >= 10 ? v.rounded(.down) : (v * 100 + 1e-7).rounded(.down) / 100
        return "$" + v.formatted(.number.precision(.fractionLength(v < 9.995 && v != 0 ? 2 : 0)).locale(english))
    }
    /// 100% only when it is all used, and 0% only when nothing is.
    static func percent(_ v: Double) -> String { v > 0 && v < 1 ? "<1%" : "\(v < 100 ? min(99, Int(v.rounded())) : 100)%" }
    static func span(_ seconds: Double) -> String {
        let m = Int((seconds / 60).rounded()); if m < 1 { return "<1 min" }; if m < 60 { return "\(m) min" }
        if m < 1440 { return "\(m / 60) hr" + (m % 60 > 0 ? " \(m % 60) min" : "") }
        let h = Int((seconds / 3600).rounded()), d = h / 24; return (d == 1 ? "1 day" : "\(whole(d)) days") + (h % 24 > 0 && d < 7 ? " \(h % 24) hr" : "")
    }
}

/// The app's curve, a monotone cubic (Steffen 1990): through each reading, never past one, and never down between two readings of a running total.
struct ArtCurve {
    let x: [Double], y: [Double], slope: [Double]
    init(_ p: [(Double, Double)]) {
        x = p.map(\.0); y = p.map(\.1); let n = p.count; guard n > 1 else { slope = [Double](repeating: 0, count: n); return }
        let h = (0..<n - 1).map { p[$0 + 1].0 - p[$0].0 }, s = h.indices.map { h[$0] > 0 ? (p[$0 + 1].1 - p[$0].1) / h[$0] : 0 }
        guard n > 2 else { slope = [s[0], s[0]]; return }
        var m = [Double](repeating: 0, count: n)
        for i in 1..<n - 1 where s[i - 1] * s[i] > 0 {
            let mean = (s[i - 1] * h[i] + s[i] * h[i - 1]) / (h[i - 1] + h[i]); m[i] = (s[i] > 0 ? 1 : -1) * 2 * min(abs(s[i - 1]), abs(s[i]), abs(mean) / 2)
        }
        func end(_ s: Double, _ next: Double) -> Double { let e = (3 * s - next) / 2; return e * s <= 0 ? 0 : abs(e) > 2 * abs(s) ? 2 * s : e }
        m[0] = end(s[0], s[1]); m[n - 1] = end(s[n - 2], s[n - 3]); slope = m
    }
    func callAsFunction(_ q: Double) -> Double {
        guard let first = x.first, let last = x.last else { return 0 }; if q <= first { return y[0] }; if q >= last { return y[y.count - 1] }
        var lo = 0, hi = x.count - 1; while hi - lo > 1 { let k = (lo + hi) / 2; if x[k] <= q { lo = k } else { hi = k } }
        let h = x[hi] - x[lo]; guard h > 0 else { return y[hi] }; let t = (q - x[lo]) / h, u = 1 - t
        return (1 + 2 * t) * u * u * y[lo] + t * u * u * h * slope[lo] + t * t * (3 - 2 * t) * y[hi] + t * t * (t - 1) * h * slope[hi]
    }
}
