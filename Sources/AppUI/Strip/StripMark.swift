import AppKit
import HelperCore

/// A product's own mark in one colour, made from the icon of the app on this Mac: what stands out from its ground, so it takes the menu bar's colour like any other sign there.
@MainActor enum StripMark {
    private static var kept: [String: (from: NSImage, mark: NSImage?)] = [:]
    static func has(_ b: Brand) -> Bool { image(b) != nil }
    /// nil: no icon here, or one that has no clear mark. Then two letters stand for it.
    static func image(_ b: Brand) -> NSImage? {
        guard let p = colour(b) else { return nil }
        if let k = kept[b.id], k.from === p { return k.mark }
        let m = p.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap(made); kept[b.id] = (p, m); return m
    }
    static func colour(_ b: Brand) -> NSImage? { if case .picture(let p) = ProviderIcons.shared.look(b, dark: false, size: 18) { p } else { nil } }
    static func letters(_ b: Brand) -> String { String(b.title.prefix(2)) }

    static func made(_ c: CGImage) -> NSImage? {
        let n = 80, edge = 7; var p = [UInt8](repeating: 0, count: n * n * 4)
        func sheet(_ bytes: UnsafeMutableRawPointer) -> CGContext? { CGContext(data: bytes, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) }
        guard let x = sheet(&p) else { return nil }
        x.interpolationQuality = .high; x.draw(c, in: CGRect(x: 0, y: 0, width: n, height: n))
        func at(_ q: Int, _ y: Int) -> SIMD3<Double> { let i = (y * n + q) * 4; return .init(Double(p[i]), Double(p[i + 1]), Double(p[i + 2])) / 255 }
        // The ground is the colour a little inside the edge, of each height by itself: many icons go from light to dark.
        var far = [Double](repeating: 0, count: n * n), most = 0.0
        for y in edge..<(n - edge) {
            let row = min(max(y, 14), n - 15), ground = (at(edge, row) + at(n - 1 - edge, row)) / 2
            for q in edge..<(n - edge) { let d = at(q, y) - ground, v = (d * d).sum().squareRoot(); far[y * n + q] = v; most = max(most, v) }
        }
        guard most > 0.25 else { return nil }
        var ink = [UInt8](repeating: 0, count: n * n * 4), l = n, r = -1, t = n, b = -1, sum = 0.0
        for y in 0..<n { for q in 0..<n {
            let v = min(1, max(0, (far[y * n + q] / most - 0.12) / 0.2)); guard v > 0 else { continue }
            ink[(y * n + q) * 4 + 3] = UInt8(v * 255); sum += v; if v > 0.5 { l = min(l, q); r = max(r, q); t = min(t, y); b = max(b, y) }
        } }
        guard r > l, b > t else { return nil }
        let w = r - l + 1, h = b - t + 1, share = sum / Double(w * h)
        // One that fills its box, or hardly has any ink, would be a blot or a speck.
        guard max(w, h) > n / 4, (0.08...0.86).contains(share), let all = sheet(&ink)?.makeImage(), let cut = all.cropping(to: CGRect(x: max(0, l - 1), y: max(0, t - 1), width: w + 2, height: h + 2)) else { return nil }
        let i = NSImage(cgImage: cut, size: .init(width: cut.width, height: cut.height)); i.isTemplate = true; return i
    }
}
