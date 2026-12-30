import AppKit
import HelperCore

/// Where each part of the row stands, in points from the left of a picture that is 22 high. Only the items decide it, never a figure.
struct StripLayout: Equatable {
    enum Line { case whole, upper, lower }
    struct Place: Equatable { var cell: Int, x: CGFloat, sign: CGFloat, note: CGFloat, body: CGFloat, line: Line }
    var places: [Place] = [], width: CGFloat = 0
    static let height: CGFloat = 22, face: CGFloat = 18, apart: CGFloat = 8
}

/// Draws the row of readings, the same for the menu bar and for its picture in Settings.
@MainActor enum StripDrawing {
    struct Size { var font: NSFont, note: NSFont, letters: NSFont, sign: CGFloat, bar: CGSize }
    /// One line, and one of two.
    static let large = Size(font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium), note: .systemFont(ofSize: 9, weight: .semibold), letters: .systemFont(ofSize: 10, weight: .bold), sign: 13, bar: .init(width: 24, height: 6))
    static let small = Size(font: .monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold), note: .systemFont(ofSize: 7.5, weight: .bold), letters: .systemFont(ofSize: 7.5, weight: .bold), sign: 9.5, bar: .init(width: 20, height: 4))
    private static let ring: CGFloat = 14, ringLine: CGFloat = 2.4, track = 0.28

    // MARK: Widths
    private static var widths: [String: CGFloat] = [:]
    private static func wide(_ s: String, _ f: NSFont) -> CGFloat {
        if s.isEmpty { return 0 }; let k = "\(f.pointSize)|\(f.fontName)|\(s)"; if let w = widths[k] { return w }
        if widths.count > 400 { widths = [:] }
        let w = ceil(NSAttributedString(string: s, attributes: [.font: f]).size().width * 2) / 2; widths[k] = w; return w
    }
    private static func sign(_ c: StripCell, _ s: Size) -> CGFloat { switch c.sign { case .none: 0; case .symbol: s.sign + 2; case .brand: s.sign; case .text(let t): wide(t, s.note) } }
    private static func body(_ c: StripCell, _ s: Size) -> CGFloat { switch c.item.look { case .bar: s.bar.width; case .ring: ring; case .text: c.widest.map { wide($0, s.font) }.max() ?? 0 } }
    private static func afterSign(_ sign: CGFloat, _ rest: CGFloat) -> CGFloat { sign > 0 && rest > 0 ? 3 : 0 }
    private static func afterNote(_ note: CGFloat, _ body: CGFloat) -> CGFloat { note > 0 && body > 0 ? 2.5 : 0 }

    static func layout(_ p: StripPicture) -> StripLayout {
        var l = StripLayout(), x: CGFloat = 0, i = 0
        func put(_ n: Int, _ s: Size, _ line: StripLayout.Line, sign a: CGFloat, note b: CGFloat) -> CGFloat {
            let w = body(p.cells[n], s); l.places.append(.init(cell: n, x: x, sign: a, note: b, body: w, line: line))
            return a + afterSign(a, b + w) + b + afterNote(b, w) + w
        }
        while i < p.cells.count {
            let c = p.cells[i]; if i > 0 { x += StripLayout.apart }
            if c.item.isFace { l.places.append(.init(cell: i, x: x, sign: 0, note: 0, body: StripLayout.face, line: .whole)); x += StripLayout.face; i += 1; continue }
            // Two of one kind that follow each other share a place, and their figures stand under each other. A limit and a reading of a Mac are nothing to compare.
            if p.twoLines, !c.isTall, i + 1 < p.cells.count, !p.cells[i + 1].isTall, (c.item.kind.about == .limit) == (p.cells[i + 1].item.kind.about == .limit) {
                let d = p.cells[i + 1], a = max(sign(c, small), sign(d, small)), b = max(wide(c.note, small.note), wide(d.note, small.note))
                x += max(put(i, small, .upper, sign: a, note: b), put(i + 1, small, .lower, sign: a, note: b)); i += 2; continue
            }
            x += put(i, large, .whole, sign: sign(c, large), note: wide(c.note, large.note)); i += 1
        }
        l.width = ceil(x); return l
    }

    // MARK: Drawing
    /// `ink` nil: a template, or with colours a picture that follows the bar it is in. A colour: for a bar that is only drawn.
    static func image(_ p: StripPicture, face: NSImage?, ink: NSColor? = nil, dark: Bool? = nil) -> NSImage {
        let l = layout(p), i = NSImage(size: .init(width: max(1, l.width), height: StripLayout.height), flipped: true) { _ in
            // AppKit asks for it while it draws the menu bar or a window, which it does on the main thread.
            guard Thread.isMainThread else { return false }
            return MainActor.assumeIsolated { guard let g = NSGraphicsContext.current?.cgContext else { return false }
            let own = ink ?? (p.coloured ? .labelColor : .black)
            @MainActor func all() { for at in l.places { draw(p.cells[at.cell], at, face, own, g, coloured: p.coloured) } }
            if let dark, let a = NSAppearance(named: dark ? .darkAqua : .aqua) { a.performAsCurrentDrawingAppearance { MainActor.assumeIsolated(all) } } else { all() }
            return true }
        }
        i.isTemplate = ink == nil && !p.coloured; return i
    }
    private static func draw(_ c: StripCell, _ at: StripLayout.Place, _ face: NSImage?, _ ink: NSColor, _ g: CGContext, coloured: Bool) {
        if c.item.isFace { if let face { tinted(face, .init(x: at.x, y: 2, width: 18, height: 18), ink, g) }; return }
        let s = at.line == .whole ? large : small, middle: CGFloat = switch at.line { case .whole: 11; case .upper: 5.75; case .lower: 16.25 }
        g.saveGState(); defer { g.restoreGState() }; if c.isFaint { g.setAlpha(0.45) }
        var x = at.x
        if at.sign > 0 {
            let box = CGRect(x: x, y: middle - s.sign / 2, width: at.sign, height: s.sign)
            switch c.sign {
            case .none: break
            case .text(let t): text(t, s.note, x, middle, faded(ink, 0.75))
            case .symbol(let n): if let i = symbol(n, s.sign) { fitted(i, box, ink, g) }
            case .brand(let id, _): brand(id, box, s, middle, ink, g, coloured: coloured)
            }
            x += at.sign + 3
        }
        if at.note > 0 { text(c.note, s.note, x, middle, faded(ink, 0.75)); x += at.note + 2.5 }
        guard at.body > 0 else { return }
        let fill = coloured ? c.hue.map { NSColor($0.solid) } ?? ink : ink
        if c.item.look == .text {
            if let n = c.valueSymbol, let i = symbol(n, s.sign - 2) { fitted(i, .init(x: x, y: middle - s.sign / 2 + 1, width: s.sign, height: s.sign - 2), ink, g) } else { text(c.value, s.font, x, middle, ink) }
            return
        }
        // Nobody knows: a dash in the place of the drawing, never an empty one.
        guard let v = c.share else { text(StripCell.dash, s.font, x + (at.body - wide(StripCell.dash, s.font)) / 2, middle, ink); return }
        if c.item.look == .bar {
            let r = CGRect(x: x, y: middle - s.bar.height / 2, width: s.bar.width, height: s.bar.height), whole = CGPath(roundedRect: r, cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil)
            g.addPath(whole); g.setFillColor(faded(ink, track).cgColor); g.fillPath()
            guard v > 0 else { return }
            g.addPath(whole); g.clip(); g.setFillColor(fill.cgColor); g.fill(CGRect(x: r.minX, y: r.minY, width: max(r.height * 0.6, r.width * v), height: r.height))
        } else {
            let m = CGPoint(x: x + ring / 2, y: middle), radius = (ring - ringLine) / 2, top = -Double.pi / 2
            func arc(_ share: Double, _ c: NSColor) { g.setStrokeColor(c.cgColor); g.addArc(center: m, radius: radius, startAngle: top, endAngle: top + 2 * .pi * share, clockwise: false); g.strokePath() }
            g.setLineWidth(ringLine); g.setLineCap(.butt); arc(1, faded(ink, track)); if v > 0 { arc(v >= 1 ? 1 : min(v, 0.96), fill) }      // only a whole one closes it
        }
    }
    private static func brand(_ id: String, _ all: CGRect, _ s: Size, _ middle: CGFloat, _ ink: NSColor, _ g: CGContext, coloured: Bool) {
        guard let b = Brand[id] else { return }; let box = CGRect(x: all.midX - s.sign / 2, y: all.minY, width: s.sign, height: s.sign)
        if coloured, let i = StripMark.colour(b) {
            g.saveGState(); g.addPath(CGPath(roundedRect: box, cornerWidth: s.sign * 0.25, cornerHeight: s.sign * 0.25, transform: nil)); g.clip(); put(i, box); g.restoreGState()
        } else if let i = StripMark.image(b) { fitted(i, box, ink, g) }
        else { let t = StripMark.letters(b); text(t, s.letters, box.midX - wide(t, s.letters) / 2, middle, ink) }
    }
    private static func faded(_ c: NSColor, _ a: CGFloat) -> NSColor { c.withAlphaComponent(c.alphaComponent * a) }
    /// The middle of a line is the middle of its capitals, which are as high as its figures.
    private static func text(_ s: String, _ f: NSFont, _ x: CGFloat, _ middle: CGFloat, _ ink: NSColor) {
        NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: ink]).draw(at: .init(x: x, y: middle + f.capHeight / 2 - f.ascender))
    }
    private static var symbols: [String: NSImage] = [:]
    /// Ours by its name where the app has it, else Apple's.
    private static func symbol(_ n: String, _ side: CGFloat) -> NSImage? {
        let k = "\(n)|\(side)"; if let i = symbols[k] { return i }
        let i = (NSImage(named: n) ?? NSImage(systemSymbolName: Symbols.ours[n] ?? n, accessibilityDescription: nil)).flatMap { $0.withSymbolConfiguration(.init(pointSize: side * 0.9, weight: .semibold)) ?? $0 }; symbols[k] = i; return i
    }
    private static func fitted(_ i: NSImage, _ box: CGRect, _ ink: NSColor, _ g: CGContext) {
        let z = i.size, k = min(box.width / max(1, z.width), box.height / max(1, z.height)), w = z.width * k, h = z.height * k
        tinted(i, .init(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h), ink, g)
    }
    private static func tinted(_ i: NSImage, _ r: CGRect, _ ink: NSColor, _ g: CGContext) {
        let all = r.insetBy(dx: -1, dy: -1)
        g.saveGState(); g.beginTransparencyLayer(in: all, auxiliaryInfo: nil); put(i, r); g.setBlendMode(.sourceIn); g.setFillColor(ink.cgColor); g.fill(all); g.endTransparencyLayer(); g.restoreGState()
    }
    private static func put(_ i: NSImage, _ r: CGRect) { i.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue]) }
}
