import AppKit
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore

@MainActor @Suite struct BrandIconTests {
    private func picture(_ side: Int, _ draw: (CGContext) -> Void) -> CGImage {
        let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!; draw(c); return c.makeImage()!
    }
    private func colour(_ c: CGImage, _ x: Int, _ y: Int) -> [Double] { let k = NSBitmapImageRep(cgImage: c).colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!; return [k.redComponent, k.greenComponent, k.blueComponent, k.alphaComponent].map { Double($0) } }
    private func fill(_ c: CGContext, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat) { c.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1)) }

    @Test(arguments: [40, 128]) func roundSquareAndBareOnesComeOutTheSameSize(_ side: Int) throws {
        let square = picture(200) { c in fill(c, 1, 0, 0); c.fill(CGRect(x: 20, y: 20, width: 160, height: 160)) }, round = picture(200) { c in fill(c, 0, 0, 1); c.fillEllipse(in: CGRect(x: 30, y: 10, width: 140, height: 140)) }
        for i in [square, round] {
            let out = try #require(BrandPicture.made(i, side)), (box, _) = try #require(BrandPicture.solid(out)); #expect(out.width == side && out.height == side && box == CGRect(x: 0, y: 0, width: side, height: side))
            #expect(colour(out, 0, 0)[3] < 0.1, "round corners")
        }
        #expect(colour(try #require(BrandPicture.made(square, side)), side / 2, 2)[0] > 0.9, "it reaches the edge")
        #expect(colour(try #require(BrandPicture.made(round, side)), side / 2, 2)[0] > 0.9, "white around a round one")
    }
    @Test func aBlackOrAWhiteMarkCanBeSeen() throws {
        for ink in [0.0, 1.0] {
            let mark = picture(100) { c in fill(c, ink, ink, ink); c.fill(CGRect(x: 45, y: 0, width: 10, height: 100)); c.fill(CGRect(x: 0, y: 45, width: 100, height: 10)) }, out = try #require(BrandPicture.made(mark, 128))
            #expect(abs(colour(out, 64, 64)[0] - ink) < 0.1); #expect(abs(colour(out, 30, 30)[0] - ink) > 0.7, "ground against ink")
        }
    }
    @Test func aDamagedOrEmptyPictureIsNoPicture() throws {
        #expect(BrandPicture.made(picture(64) { _ in }, 40) == nil); #expect(BrandPicture.made(picture(64) { c in fill(c, 1, 0, 0); c.fill(CGRect(x: 10, y: 10, width: 1, height: 1)) }, 40) == nil)
        for d in [Data(), Data("not a picture".utf8), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])] { #expect(CGImageSourceCreateWithData(d as CFData, nil).flatMap { BrandPicture.made($0, 40) } == nil) }
    }
    @Test func everyProductIsDrawnAtEverySizeInLightAndDark() async throws {
        let t0 = ContinuousClock.now; await ProviderIcons.shared.prepare(); let t1 = ContinuousClock.now; for _ in 0..<10_000 { _ = ProviderIcons.shared.look(.of(.claude), dark: true, size: 18) }; print("TIMING prepare \(t1 - t0), 10,000 looks \(ContinuousClock.now - t1)")
        for b in Brand.all + [.unknown("Some new tool"), .unknown("道具")] { for dark in [false, true] { for size in BrandPreview.sizes {
            switch ProviderIcons.shared.look(b, dark: dark, size: size) { case .picture(let i): #expect(i.size.width > 0); case .none: break; case .loading: Issue.record("\(b.id) is still being looked for") }
        } } }
        for size in BrandPreview.sizes { for scheme in [ColorScheme.light, .dark] { for b in [Brand.of(.claude), .unknown("Some new tool")] {
            let r = ImageRenderer(content: BrandIcon(brand: b, size: size).environment(\.colorScheme, scheme)); r.scale = 2; let i = try #require(r.cgImage)
            #expect(i.width == Int(size * 2) && i.height == Int(size * 2)); #expect(BrandPicture.solid(i) != nil || !b.isKnown, "never a hole")
        } } }
    }
    @Test func aRowKeepsItsIconAndItsName() {
        let row = ChatLine({ var f = RunFact(mac: "pro", run: "r", provider: .claude, models: [.init(id: "claude-opus-5-5", requests: 1, tokens: 1)]); f.app = "T3 Code"; return f }(), title: "A", names: .init(me: "pro"), now: Date())
        #expect(row.brands.title == "T3 Code, Claude" && row.app == "T3 Code")
    }
}
