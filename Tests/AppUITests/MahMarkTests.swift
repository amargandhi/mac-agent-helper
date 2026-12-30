import AppKit
import Testing
@testable import AppUI

/// The one drawing of him, against the drawing of the films and at every size it is used in.
@Suite @MainActor struct MahMarkTests {
    /// How the films drew him before the drawing had a file of its own. It must stay the same to the last pixel.
    private func agreed(_ q: MahPose, _ c: CGContext, ink: CGColor, ground: CGColor) {
        let top = q[.y] - 18 * q[.size], k = q[.size]
        c.setFillColor(ink)
        c.saveGState(); c.translateBy(x: q[.x], y: top + 9 * k); c.rotate(by: q[.lineTurn] * .pi / 180); c.scaleBy(x: k * q[.lineWide], y: k * q[.lineHigh]); c.addPath(CGPath(roundedRect: .init(x: -96, y: -9, width: 192, height: 18), cornerWidth: 9, cornerHeight: 9, transform: nil)); c.fillPath(); c.restoreGState()
        c.saveGState(); c.translateBy(x: q[.x] + q[.dx] * k, y: top - (18 + q[.gap]) * k); c.rotate(by: q[.turn] * .pi / 180); c.scaleBy(x: k * q[.wide], y: k * q[.high]); c.translateBy(x: -108, y: -150)
        c.addPath(MahMark.lid); c.fillPath()
        c.addPath(MahMark.lid); c.clip(); c.setFillColor(ground)
        for d in [-33.0, 33] { let h = max(5.4, 36 * q[.open]), r = min(18, h) / 2; c.addPath(CGPath(roundedRect: .init(x: 108 + d + q[.lookX] - 9, y: 90 + q[.lookY] - h / 2, width: 18, height: h), cornerWidth: r, cornerHeight: r, transform: nil)); c.fillPath() }
        c.restoreGState()
    }
    private struct Sheet { var px: [UInt8], w: Int, h: Int; func alpha(_ x: Int, _ y: Int) -> UInt8 { px[(y * w + x) * 4 + 3] } }
    private func sheet(_ w: Int, _ h: Int, fill: CGColor? = nil, _ f: (CGContext) -> Void) -> Sheet {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { b in let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            if let fill { c.setFillColor(fill); c.fill(.init(x: 0, y: 0, width: w, height: h)) }; c.translateBy(x: 0, y: Double(h)); c.scaleBy(x: 1, y: -1); f(c) }
        return Sheet(px: px, w: w, h: h)
    }
    private let ink = MahMark.ink(dark: false), ground = CGColor(srgbRed: 245 / 255, green: 245 / 255, blue: 247 / 255, alpha: 1)

    /// At rest, and in the leap, the landing and the dash of the recorded pieces: the same picture as the films', to the pixel. Without a ground the same again, with real holes for the eyes.
    @Test func heIsTheDrawingOfTheFilms() throws {
        let poses = [MahPose(MahPose.atRest)] + (try [("wake", 540.0), ("wake", 960), ("yes", 200), ("done", 5100), ("away", 7020)].map { try #require(FilmPiece.named($0.0).picture(at: $0.1).mah) })
        for (i, q) in poses.enumerated() {
            var p = q; p[.x] = 480; p[.y] = 404
            let was = sheet(960, 480, fill: ground) { agreed(p, $0, ink: ink, ground: ground) }, now = sheet(960, 480, fill: ground) { MahMark.draw(p, $0, ink: ink, ground: ground) }; #expect(was.px == now.px, "pose \(i)")
            let cut = sheet(960, 480, fill: ground) { MahMark.draw(p, $0, ink: ink) }; #expect(zip(was.px, cut.px).allSatisfy { abs(Int($0) - Int($1)) < 90 } && zip(was.px, cut.px).count { abs(Int($0) - Int($1)) > 3 } < 900, "pose \(i): the eyes cut out")
            let glass = sheet(960, 480) { MahMark.draw(p, $0, ink: ink) }; if i == 0 { #expect(glass.alpha(480 - 33, 308) == 0 && glass.alpha(480 + 33, 308) == 0 && glass.alpha(480, 308) == 255) }
        }
    }
    /// Standing still he has clean edges at every size he is used in, on one and on two pixels a point: every row through his bar and every column through his side goes from nothing to ink without a grey one between.
    @Test func hisEdgesLieOnPixels() {
        for scale in [1.0, 2] { for side in [28.0, 36, 44, 52, 64, 72, 96, 128] {
            let k = side / MahMark.wide * scale, w = Int(side * scale), h = Int((side * 13 / 18).rounded(.up) * scale); var q = MahPose.still; q[.x] = Double(w) / 2 / k; q[.y] = Double(h) / k
            let s = sheet(w, h) { $0.scaleBy(x: k, y: k); MahMark.draw(q, $0, ink: ink, grid: k) }
            let middle = (0..<h).map { s.alpha(w / 2, $0) }, across = (0..<w).map { s.alpha($0, h - 1 - Int(96 * k)) }, bar = (0..<h).filter { s.alpha(w / 2, $0) == 255 }
            #expect(middle.allSatisfy { $0 == 0 || $0 == 255 } && bar.last == h - 1, "\(side) at \(scale): \(middle)")
            #expect(across.allSatisfy { $0 < 3 || $0 > 252 } && zip(across, across.dropFirst()).count { ($0 < 3) != ($1 < 3) } == 6, "\(side) at \(scale): \(across)")       // his two sides and two eyes
            #expect(zip(across, across.reversed()).allSatisfy { abs(Int($0) - Int($1)) < 4 }, "\(side) at \(scale) is the same left and right")
        } }
    }
    /// One eye alone, and a level that can be read in a solid lid.
    @Test func oneEyeAndALevel() {
        var q = MahPose.still; q[.x] = 108; q[.y] = 156; q[.open] = 0
        let left = sheet(216, 156) { MahMark.draw(q, $0, ink: ink, peek: -0.7) }; #expect(left.alpha(75, 50) == 0 && left.alpha(141, 50) == 255 && left.alpha(141, 60) == 0)
        q[.open] = 1; let blue = MahMark.blue(dark: false); var was = -1
        for full in stride(from: 0.0, through: 1, by: 0.1) { let s = sheet(216, 156) { MahMark.draw(q, $0, ink: ink, full: full, blue: blue) }, n = (0..<156).count { s.px[($0 * 216 + 108) * 4 + 2] > 150 }; #expect(n > was && s.alpha(75, 60) == 0, "\(full)"); was = n }
        #expect(was > 90)
    }
}
