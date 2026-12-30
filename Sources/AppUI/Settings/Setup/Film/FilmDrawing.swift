import AppKit
import HelperCore

/// What a picture is drawn with: the colours of the window it is in and the products' own icons.
@MainActor struct FilmLook {
    var isDark = false
    /// The window's ground, which shows through his eyes.
    var ground = CGColor(srgbRed: 245 / 255, green: 245 / 255, blue: 247 / 255, alpha: 1)
    /// A product's icon. nil: it has none on these Macs, and its first letter stands there.
    var icon: @MainActor (Brand, Bool) -> CGImage? = { b, dark in
        if case .picture(let i) = ProviderIcons.shared.look(b, dark: dark, size: 64) { return i.cgImage(forProposedRect: nil, context: nil, hints: nil) }; return nil }

    /// In the dark the same drawing, with greys that stand on the window's own dark ground.
    private static let dark: [UInt32: UInt32] = [
        0x111113: 0xf4f4f6, 0xe1e1e6: 0x5b5b61, 0xcdcdd3: 0x46464c, 0xa2a2a8: 0x9a9aa1, 0xc4c4c9: 0x7c7c83, 0x7c7c83: 0x2a2a2e, 0xfafafc: 0x37373c, 0xd6d6dc: 0x515157, 0xc9c9cf: 0x74747b, 0x8e8e95: 0x86868d,
        0xd3d3d9: 0x0e0e10, 0xd5d5da: 0x3c3c41, 0x0a60dc: 0x2f7df0, 0x0b52b8: 0x1f63cc, 0x0a4596: 0x174f9f]
    func colour(_ hex: UInt32) -> CGColor {
        if hex == 0xf5f5f7 { return ground }
        let h = isDark ? Self.dark[hex] ?? hex : hex; return CGColor(srgbRed: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255, alpha: 1)
    }
    func colour(_ a: UInt32, _ b: UInt32, _ p: Double) -> CGColor {
        if p <= 0.001 { return colour(a) }; if p >= 0.999 { return colour(b) }
        guard let x = colour(a).components, let y = colour(b).components, x.count > 2, y.count > 2 else { return colour(p < 0.5 ? a : b) }
        return CGColor(srgbRed: x[0] + (y[0] - x[0]) * p, green: x[1] + (y[1] - x[1]) * p, blue: x[2] + (y[2] - x[2]) * p, alpha: 1)
    }
}

extension FilmPicture {
    /// Draws into a context whose y goes down and whose unit is the film's own.
    @MainActor func draw(_ c: CGContext, _ look: FilmLook) {
        for t in things where t.alpha > 0.004 {
            c.saveGState()
            c.concatenate(CGAffineTransform(a: camera.size, b: 0, c: 0, d: camera.size, tx: camera.x, ty: camera.y)); if !t.moved.isIdentity { c.concatenate(t.moved) }
            if t.alpha < 0.996 { c.setAlpha(t.alpha); c.beginTransparencyLayer(auxiliaryInfo: nil); FilmPen(c: c, look: look, thing: t).draw(); c.endTransparencyLayer() } else { FilmPen(c: c, look: look, thing: t).draw() }
            c.restoreGState()
        }
    }
}

/// Goes through the steps of one thing. The codes are those of tools/setup-film/steps.js.
@MainActor private struct FilmPen {
    let c: CGContext, look: FilmLook, thing: FilmPicture.Thing
    private static let brands = ["claude", "openai", "gemini"], signs = ["magnifyingglass", "externaldrive.fill", "gearshape.fill", "questionmark.circle.fill"]

    func draw() {
        let ops = thing.steps.ops, v = thing.values, hues = thing.piece.colours; var i = 0, k = 0, path = CGMutablePath(), cut: CGMutablePath?, place = CGAffineTransform.identity, open: [Int] = []
        func op() -> Int { defer { i += 1 }; return i < ops.count ? Int(ops[i]) : 0 }
        func n() -> Double { defer { k += 1 }; return k < v.count ? v[k] : 0 }
        func hue() -> CGColor { func one() -> UInt32 { let h = op(); return h < hues.count ? hues[h] : 0 }; if op() == 0 { return look.colour(one()) }; let a = one(), b = one(); return look.colour(a, b, n()) }
        func add(_ p: CGPath) { if let cut { cut.addPath(p, transform: place) } else { path = CGMutablePath(); path.addPath(p) } }
        while i < ops.count {
            switch op() {
            case 0: for _ in 0..<(open.popLast() ?? 0) { c.endTransparencyLayer() }; c.restoreGState()
            case 1: c.saveGState(); open.append(0)
            case 2: let x = n(), y = n(); if cut != nil { place = place.translatedBy(x: x, y: y) } else { c.translateBy(x: x, y: y) }
            case 3: let a = n() * .pi / 180; if cut != nil { place = place.rotated(by: a) } else { c.rotate(by: a) }
            case 4: let x = n(), y = n(); if cut != nil { place = place.scaledBy(x: x, y: y) } else { c.scaleBy(x: x, y: y) }
            case 5: fade(n(), &open)
            case 6: cut = CGMutablePath(); place = .identity
            case 7: if let p = cut { c.addPath(p); c.clip() }; cut = nil
            case 8: let x = n(), y = n(), w = max(0, n()), h = max(0, n()), r = min(max(0, n()), w / 2, h / 2), b = CGRect(x: x, y: y, width: w, height: h); add(r > 0 ? CGPath(roundedRect: b, cornerWidth: r, cornerHeight: r, transform: nil) : CGPath(rect: b, transform: nil))
            case 9: let x = n(), y = n(), r = max(0, n()); add(CGPath(ellipseIn: .init(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: nil))
            case 10:
                let p = CGMutablePath()
                for _ in 0..<op() {
                    switch op() {
                    case 0: let x = n(), y = n(); p.move(to: .init(x: x, y: y))
                    case 1: let x = n(), y = n(); p.addLine(to: .init(x: x, y: y))
                    case 2: let a = CGPoint(x: n(), y: n()), b = CGPoint(x: n(), y: n()), e = CGPoint(x: n(), y: n()); p.addCurve(to: e, control1: a, control2: b)
                    default: p.closeSubpath()
                    }
                }
                add(p)
            case 11: c.setFillColor(hue()); c.addPath(path); c.fillPath()
            case 12: let round = op() == 1, joins = op() == 1, w = n(); c.setLineCap(round ? .round : .butt); c.setLineJoin(joins ? .round : .miter); c.setLineWidth(w); c.setStrokeColor(hue()); c.addPath(path); c.strokePath()
            case 13: let b = op(), x = n(), y = n(), s = n(); icon(b, .init(x: x, y: y, width: s, height: s))
            case 14: let s = op(), r = CGRect(x: n(), y: n(), width: n(), height: n()); sign(s, r)
            case 15: let m = op(), x = n(), y = n(), s = n(), on = n(); mac(m, x, y, s, on * thing.light)
            case 16: mah(MahPose(Array(v[k..<min(k + 14, v.count)]))); k += 14
            case 17: let m = op(); if m == 0 ? thing.shape != .macBook : thing.shape == .iMac { c.translateBy(x: 0, y: m == 0 ? thing.shape == .iMac ? -6.5 : -3 : -8.5) }      // the middle of its glass
                fade(m > 0 && !thing.shape.hasScreen ? 0 : thing.light, &open)
            default: return
            }
        }
        while let n = open.popLast() { for _ in 0..<n { c.endTransparencyLayer() }; c.restoreGState() }
    }
    private func fade(_ a: Double, _ open: inout [Int]) { guard a < 0.996 else { return }; c.setAlpha(max(0, a)); c.beginTransparencyLayer(auxiliaryInfo: nil); if !open.isEmpty { open[open.count - 1] += 1 } }

    private func mah(_ q: MahPose) { MahMark.draw(q, c, ink: look.colour(0x111113), ground: look.ground) }

    // MARK: A Mac, as the one that is meant really is. All stand on the floor at x, and those with a screen have it in the same place.
    private func mac(_ i: Int, _ x: Double, _ y: Double, _ s: Double, _ on: Double) {
        let shape = thing.shape, base = i == 0 ? s : i == 1 ? s / 0.9 : s / 0.8, w = shape.hasScreen || i == 0 ? 236.0 : 176, h = i == 0 ? 140 : shape.height
        c.saveGState(); defer { c.restoreGState() }
        let k = i == 0 ? s : base * shape.size; c.translateBy(x: x, y: y); c.scaleBy(x: k, y: k); c.translateBy(x: -w / 2, y: -h)
        switch shape {
        case .macBook:
            squ(25, 0, 186, 136, 17, 0xcdcdd3); glass(35, 10, 166, 112, 8, on)
            let p = CGMutablePath(); p.move(to: .init(x: 97, y: 9)); p.addLine(to: .init(x: 139, y: 9)); p.addLine(to: .init(x: 139, y: 14)); p.addQuadCurve(to: .init(x: 133, y: 20), control: .init(x: 139, y: 20)); p.addLine(to: .init(x: 103, y: 20)); p.addQuadCurve(to: .init(x: 97, y: 14), control: .init(x: 97, y: 20)); p.closeSubpath(); fill(p, 0xcdcdd3)
            squ(0, 122, 236, 18, 9, 0xe1e1e6); box(96, 122, 44, 6, 3, 0xc4c4c9)
        case .iMac: neck(104, 110, 28, 24); squ(82, 130, 72, 10, 5, 0xe1e1e6); squ(20, 0, 196, 118, 13, 0xe1e1e6); squ(20, 0, 196, 60, 13, 0xcdcdd3); box(20, 40, 196, 62, 0, 0xcdcdd3); glass(28, 8, 180, 88, 6, on)
        case .mini where i == 0, .studio where i == 0:
            neck(108, 108, 20, 24); squ(80, 130, 76, 10, 5, 0xe1e1e6); squ(22, 0, 192, 116, 13, 0xcdcdd3); glass(30, 8, 176, 100, 7, on)
            c.translateBy(x: 178, y: 140 - shape.height * 0.38); c.scaleBy(x: 0.38, y: 0.38); block(shape, on)
        case .mini, .studio: block(shape, on)
        }
    }
    /// A small square box seen from the front and a little from above: its lit flat top, the aluminium side in shade, and the dark foot under it.
    /// A Mac mini is low, a Mac Studio wider, deeper and taller, with its card slot. The light on the right is the one that goes on.
    private func block(_ s: SetupFilmFacts.Shape, _ on: Double) {
        let studio = s == .studio, h = s.height, w = studio ? 164.0 : 132, x = (176 - w) / 2, top = studio ? 30.0 : 22, rx = studio ? 30.0 : 24, ry = top * 0.36, foot = 6.0
        let y = studio ? h - foot - 22 : top / 2 + (h - foot - top / 2) / 2 + 2
        oval(x + 14, h - foot - 10, w - 28, foot + 10, rx - 6, ry, 0x7c7c83); oval(x, 0, w, h - foot, rx, ry, 0xcdcdd3); oval(x, 0, w, top, rx, ry, 0xe1e1e6)
        box(x + 16, y - 2.25, 13, 4.5, 2.25, 0x7c7c83); box(x + 34, y - 2.25, 13, 4.5, 2.25, 0x7c7c83)
        if studio { box(x + w - 62, y - 2, 30, 4, 2, 0x7c7c83) } else { dot(x + 57, y, 2.4, look.colour(0x7c7c83)) }
        dot(x + w - 17, y, 4.8, look.colour(0x7c7c83)); dot(x + w - 17, y, 3.3, look.colour(0x7c7c83, 0xffffff, on))
    }
    /// A rounded box whose corners are flattened, as the round corners of a square top are when seen from a little above.
    private func oval(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ rx: Double, _ ry: Double, _ k: UInt32) { fill(CGPath(roundedRect: .init(x: x, y: y, width: w, height: h), cornerWidth: rx, cornerHeight: ry, transform: nil), k) }
    private func glass(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double, _ on: Double) { fill(Self.squ(x, y, w, h, r), look.colour(0x7c7c83, look.isDark ? 0xdcdce1 : 0xfafafc, on)) }
    private func neck(_ x: Double, _ y: Double, _ w: Double, _ h: Double) { let p = CGMutablePath(); p.move(to: .init(x: x + 3, y: y)); p.addLine(to: .init(x: x + w - 3, y: y)); p.addLine(to: .init(x: x + w, y: y + h)); p.addLine(to: .init(x: x, y: y + h)); p.closeSubpath(); fill(p, 0xc4c4c9) }
    private func fill(_ p: CGPath, _ h: UInt32) { fill(p, look.colour(h)) }
    private func fill(_ p: CGPath, _ k: CGColor) { c.setFillColor(k); c.addPath(p); c.fillPath() }
    private func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double, _ k: UInt32) { fill(CGPath(roundedRect: .init(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil), k) }
    private func dot(_ x: Double, _ y: Double, _ r: Double, _ k: CGColor) { fill(CGPath(ellipseIn: .init(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: nil), k) }
    private func squ(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double, _ k: UInt32) { fill(Self.squ(x, y, w, h, r), k) }
    /// The soft corner of the films.
    static func squ(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> CGPath {
        let e = min(1.3 * r, w / 2, h / 2), c = max(0, (2.343 * r - e) / 3), X = x + w, Y = y + h, p = CGMutablePath(); func at(_ a: Double, _ b: Double) -> CGPoint { .init(x: a, y: b) }
        p.move(to: at(x + e, y)); p.addLine(to: at(X - e, y)); p.addCurve(to: at(X, y + e), control1: at(X - c, y), control2: at(X, y + c)); p.addLine(to: at(X, Y - e)); p.addCurve(to: at(X - e, Y), control1: at(X, Y - c), control2: at(X - c, Y))
        p.addLine(to: at(x + e, Y)); p.addCurve(to: at(x, Y - e), control1: at(x + c, Y), control2: at(x, Y - c)); p.addLine(to: at(x, y + e)); p.addCurve(to: at(x + e, y), control1: at(x, y + c), control2: at(x + c, y)); p.closeSubpath(); return p
    }

    // MARK: Icons and signs
    private func icon(_ i: Int, _ r: CGRect) {
        guard Self.brands.indices.contains(i), let b = Brand[Self.brands[i]], r.width > 0.2 else { return }
        if let p = look.icon(b, look.isDark) { upright(r) { c.interpolationQuality = .medium; c.draw(p, in: $0) }; return }
        fill(CGPath(roundedRect: r, cornerWidth: r.width * 0.225, cornerHeight: r.width * 0.225, transform: nil), 0xfafafc)
        let f = NSFont.systemFont(ofSize: r.height * 0.56, weight: .semibold), l = CTLineCreateWithAttributedString(NSAttributedString(string: b.initial, attributes: [.font: f, .foregroundColor: NSColor(cgColor: look.colour(0x7c7c83)) ?? .gray])), w = CTLineGetTypographicBounds(l, nil, nil, nil)
        upright(r) { c.textMatrix = .identity; c.textPosition = .init(x: $0.midX - w / 2, y: $0.midY - f.capHeight / 2); CTLineDraw(l, c) }
    }
    private func sign(_ i: Int, _ r: CGRect) {
        guard Self.signs.indices.contains(i), r.width > 0.2, let m = Self.mask(Self.signs[i]) else { return }
        upright(r) { c.saveGState(); c.clip(to: $0, mask: m); c.setFillColor(look.colour(0x111113)); c.fill($0); c.restoreGState() }
    }
    private func upright(_ r: CGRect, _ f: (CGRect) -> Void) { c.saveGState(); c.translateBy(x: r.minX, y: r.maxY); c.scaleBy(x: 1, y: -1); f(.init(x: 0, y: 0, width: r.width, height: r.height)); c.restoreGState() }
    private static var masks: [String: CGImage] = [:]
    /// A symbol of the system as a mask, cut to its ink.
    private static func mask(_ n: String) -> CGImage? {
        if let m = masks[n] { return m }
        guard let s = NSImage(systemSymbolName: n, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 100, weight: .regular)) else { return nil }
        let w = Int(s.size.width) + 8, h = Int(s.size.height) + 8; var a = [UInt8](repeating: 0, count: w * h * 4)
        guard let x = CGContext(data: &a, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: x, flipped: false); s.draw(in: .init(x: 4, y: 4, width: s.size.width, height: s.size.height)); NSGraphicsContext.restoreGraphicsState()
        var ink = (0..<w * h).map { a[$0 * 4 + 3] }, l = w, r = -1, t = h, b = -1; for y in 0..<h { for q in 0..<w where ink[y * w + q] > 60 { l = min(l, q); r = max(r, q); t = min(t, y); b = max(b, y) } }
        guard r > l, b > t, let m = CGContext(data: &ink, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage()?.cropping(to: .init(x: l, y: t, width: r - l + 1, height: b - t + 1)) else { return nil }
        masks[n] = m; return m
    }
}
extension SetupFilmFacts.Shape {
    var hasScreen: Bool { self == .macBook || self == .iMac }
    /// In the units of its own drawing, and how large it is drawn beside this Mac.
    var height: Double { switch self { case .macBook, .iMac: 140; case .mini: 78; case .studio: 104 } }
    var size: Double { hasScreen ? 0.8 : 0.9 }
}
