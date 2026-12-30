import CoreGraphics
import SwiftUI
import Testing
@testable import AppUI

/// The lid of Keep awake is one shape now and no longer a canvas. It has to be the same eye as the one drawn everywhere else, at every height of the lid.
@MainActor struct LidShapeTests {
    private static func ink(_ i: CGImage, _ n: Int) -> [Double] {
        var a = [UInt8](repeating: 0, count: n * n)
        let c = CGContext(data: &a, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)!
        c.draw(i, in: CGRect(x: 0, y: 0, width: n, height: n)); return a.map(Double.init)
    }
    /// The eye as `EyeInk` draws it, or as one path, both by the same means.
    private static func drawn(_ side: Double, _ open: Double, asPath: Bool = false) -> CGImage {
        let n = Int(side * 2), c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.translateBy(x: 0, y: CGFloat(n)); c.scaleBy(x: side * 2 / 18, y: -side * 2 / 18); c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        let e = EyePose(open: open, lashes: EyeInk.lashes(side: side, open: open)), pen = EyeInk.pen(side: side, open: open), dip = EyeInk.dip(side: side, open: open)
        if asPath { c.addPath(EyeInk.almondPath(e, pen: pen, dip: dip).cgPath); c.fillPath() } else { EyeInk.almond(e, c, pen: pen, dip: dip) }
        return c.makeImage()!
    }
    /// The part of the ink of `b` that is somewhere else in `a`.
    private static func moved(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).map { abs($0 - $1) }.reduce(0, +) / max(1, b.reduce(0, +)) }
    /// A lid a twentieth too high moves 15 parts in 100 and more. What is allowed is the edge of the shut eye, where two lines used to lie over each other and were darker for it.
    @Test(arguments: [18.0, 28, 48]) func itIsTheSameEyeAtEveryHeight(_ side: Double) throws {
        for step in 0...20 {
            let open = Double(step) / 20, n = Int(side * 2), was = Self.ink(Self.drawn(side, open), n), path = Self.ink(Self.drawn(side, open, asPath: true), n)
            #expect(was.reduce(0, +) > 0 && Self.moved(path, was) < 0.07, "at \(open) of \(side): \(Self.moved(path, was)) of the ink is elsewhere")
            // On a page SwiftUI draws every edge a little differently, a canvas as well as a shape, so this one finds a wrong size or place and nothing finer.
            let r = ImageRenderer(content: AwakeLid(open: open, inks: (.black, .black)).frame(width: side, height: side)); r.scale = 2
            let page = Self.moved(Self.ink(try #require(r.cgImage), n), was); #expect(page < 0.12, "at \(open) of \(side) on a page: \(page) of the ink is elsewhere")
        }
    }
    /// Seen through where the eye is seen through: the glint, and the white above and below the iris.
    @Test func itsHolesAreHoles() throws {
        let r = ImageRenderer(content: AwakeLid(open: 1, inks: (.black, .black)).frame(width: 72, height: 72)); r.scale = 1
        let a = Self.ink(try #require(r.cgImage), 72); func at(_ x: Double, _ y: Double) -> Double { a[Int(y * 4) * 72 + Int(x * 4)] }
        #expect(at(9.8, 8.05) < 20 && at(8.2, 9.6) > 235 && at(4.9, 9.2) < 20 && at(13.1, 9.2) < 20)
    }
}
