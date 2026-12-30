import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// The movement of the face, frame by frame, without a screen.
@Suite @MainActor struct MotionTests {
    /// Runs until still at 60 frames a second. The largest step of the lid's level and of the lids in one frame is kept.
    private func run(_ f: inout FaceMotion, most: Int = 400) -> (frames: Int, level: Double, shut: Double) {
        var n = 0, jump = 0.0, least = 9.0, was = f.filled
        while n < most { n += 1; let on = f.step(1.0 / 60); jump = max(jump, abs(f.filled - was)); was = f.filled; least = min(least, f.pose.open); if !on { break } }
        return (n, jump, least)
    }
    @Test func workStartsWithALevelAndOneBlinkAndIsStillWithinASecond() {
        var f = FaceMotion(.rest); f.go(.work, at: 100); let r = run(&f)
        #expect(r.frames < 60 && r.level < 0.2 && r.shut < 0.05 && f.filled == 1 && f.pose == .rest)
        // Work ends: the level falls, and no blink.
        f.go(.rest, at: 130); let end = run(&f); #expect(end.frames < 50 && end.shut > 0.99 && f.filled == 0)
        // Stops and starts within the time: the level, and no second blink.
        f.go(.work, at: 131); #expect(run(&f).shut < 0.05); f.go(.rest, at: 133); _ = run(&f); f.go(.work, at: 135); #expect(run(&f).shut > 0.99)
    }
    @Test func aLookAtWhatWaitsAndBack() {
        var f = FaceMotion(.rest); f.go(.waits(working: false), at: 10); var far = 0.0, n = 0
        while f.step(1.0 / 60), n < 400 { n += 1; far = max(far, f.pose.look) }
        #expect(n < 90 && far > 0.9 && f.pose.look == 0 && f.pose.dot == 1 && f.filled == 0)     // it waits, and nothing works: the lid stays an outline
        #expect(FaceMotion.Goal.waits(working: true).full == 1)
    }
    @Test func turnedRoundHalfWayItNeitherJumpsNorBlinks() {
        var f = FaceMotion(.rest); f.go(.work, at: 1); for _ in 0..<6 { _ = f.step(1.0 / 60) }
        let here = f.filled; #expect(here > 0.1 && here < 0.9); f.go(.rest, at: 1.1); #expect(f.filled == here); let r = run(&f)
        #expect(r.shut > 0.99 && r.level < 0.2 && r.frames < 60 && f.filled == 0)
    }
    @Test func theEyesGoDownWhileThePanelIsOpen() {
        var f = FaceMotion(.work); f.lookDown(true); #expect(run(&f).frames < 40 && f.pose.down == 1); f.lookDown(false); #expect(run(&f).frames < 40 && f.pose == .rest)
    }
    /// "!" is only for what may lose work or leave traffic open. All else that needs the person is a dot, and a figure stands alone.
    @Test func whatTheFaceSays() {
        var s = MenuBarState(); #expect(s.face == .unknown); s.link = .silent; #expect(s.face == .silent); s.link = .unreadable; #expect(s.face == .silent)
        s.link = .live; s.here = .idle; s.elsewhere = .idle; #expect(s.face == .rest); s.elsewhere = .work; #expect(s.face == .work)
        for i in Issue.allCases { s.action = i; #expect(s.face == ([.helper, .vpn, .storage].contains(i) ? .silent : .waits(working: true)), "\(i)") }
        s.action = nil; s.icon = .number; s.count = 3; #expect(s.face == nil)
    }
    /// A blink covers the eye from above. Its foot stays where it is until the lid is nearly there, and it never is as thin as nothing.
    @Test func theLidCoversTheEyeAndNeverSquashesIt() {
        let open = EyeInk.small(1).boundingBoxOfPath, half = EyeInk.small(0.6).boundingBoxOfPath, shut = EyeInk.small(0).boundingBoxOfPath
        #expect(abs(half.maxY - open.maxY) < 0.2 && half.minY > open.minY + 0.4 && half.width <= 1.1 * open.width)
        #expect(shut.width > 1.2 * open.width && shut.width <= 1.4 * open.width && shut.height < 1.3 && shut.height > 0.6)
        var was = open
        for i in stride(from: 1.0, through: 0, by: -0.02) { let b = EyeInk.small(i).boundingBoxOfPath; #expect(!b.isNull && b.height > 0.5 && abs(b.width - was.width) < 0.5 && abs(b.height - was.height) < 0.3, "\(i) \(b)"); was = b }
    }
    /// Every 10 ms of a blink, drawn large: one shape without a corner, as wide as the moment before to a sixth, and round where a flat cut used to be.
    @Test(arguments: [0.0, 1]) func aBlinkIsOneRoundShapeInEveryFrame(_ glad: Double) {
        var was = EyeInk.small(1, glad: glad).boundingBoxOfPath
        for i in 0...32 {
            let p = EyeInk.small(EyePose.blink(Double(i) * 0.01), glad: glad), b = p.boundingBoxOfPath; #expect(abs(b.width / was.width - 1) < 0.15, "\(i * 10) ms: \(was.width) to \(b.width)"); was = b
            #expect(p.componentsSeparated().count == 1, "\(i * 10) ms")
            // A corner of its box is empty and the middle of its top is not a line across: that is what a cut lid was.
            let n = 40, inTop = (0...n).filter { p.contains(.init(x: b.minX + b.width * Double($0) / Double(n), y: b.minY + 0.03 * b.height)) }.count
            #expect(inTop < n * 3 / 4, "\(i * 10) ms has a flat top"); for x in [b.minX + 0.02, b.maxX - 0.02] { #expect(!p.contains(.init(x: x, y: b.minY + 0.02)) && !p.contains(.init(x: x, y: b.maxY - 0.02)), "\(i * 10) ms has a corner") }
        }
    }
    /// Every straight edge of the mark lies on a whole point, so it is sharp at one pixel to a point too.
    @Test func theMarkIsSharpOnEveryDisplay() {
        func column(_ x: Int) -> Double {
            let n = 18, r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r); MenuMark.idle.image.draw(in: .init(x: 0, y: 0, width: n, height: n)); NSGraphicsContext.restoreGraphicsState()
            return r.colorAt(x: x, y: 8)!.alphaComponent
        }
        #expect(column(2) > 0.98 && column(1) < 0.02 && column(3) < 0.02 && column(14) > 0.98 && column(15) < 0.02)
    }
    /// The pen of the large eye is finer against its size, and never under half a pixel.
    @Test func theLargerTheEyeTheFinerItsLines() {
        #expect(EyeInk.pen(side: 18) <= 0.9 && EyeInk.pen(side: 48) < EyeInk.pen(side: 28) && EyeInk.pen(side: 28) < EyeInk.pen(side: 18))
        for side in [14.0, 18, 28, 48, 96] { #expect(EyeInk.pen(side: side) * side / 18 >= 0.5 && EyeInk.pen(side: side) * side / 18 < 2) }
    }
    /// Work that never settles may not cost more than half a hundredth of a core: after a minute's worth of pictures the icon changes without a move.
    @Test func aRestlessDayDoesNotKeepTheMenuBarBusy() {
        var b = PictureBudget(), t = 0.0; #expect(b.allows(0))
        for _ in 0..<PictureBudget.most { t += 1.0 / 60; b.drew(t) }
        #expect(!b.allows(t + 1) && !b.allows(t + 58) && b.allows(t + 61))
        #expect(Double(PictureBudget.most) * 0.0055 / PictureBudget.span < 0.005)
    }
    /// The clock of the menu bar is not there at rest, and a state that says the same draws nothing.
    @Test func nothingIsDrawnAtRest() {
        let b = NSButton(), p = FacePlayer(b); var s = MenuBarState(); s.link = .live; s.here = .idle; s.elsewhere = .idle
        p.show(s); #expect(p.frames == 1 && !p.isMoving && b.image?.isTemplate == true)
        for _ in 0..<50 { p.show(s) }; #expect(p.frames == 1 && !p.isMoving)
        s.icon = .number; s.count = 2; p.show(s); #expect(!p.isMoving && p.frames == 1); s.icon = .activity; p.show(s); #expect(p.frames == 2 && !p.isMoving)
        p.lookDown(false); #expect(!p.isMoving)
    }
}
@Suite @MainActor struct RefillTests {
    /// The bar and its figure start again together, so half way the figure stands between the two and never at its end.
    @Test func aFigureCountsWithItsBar() throws {
        let r = try #require(Refill("96%", "0%")); #expect(r.words(0) == "96%" && r.words(0.5) == "48%" && r.words(1) == "0%" && r.words(1.4) == "0%")
        #expect(Refill("已用 96%", "已用 2%")?.words(1) == "已用 2%")
        #expect(Refill("41%", "44%") == nil && Refill("12 chats", "2 chats") == nil && Refill("–", "0%") == nil)        // an ordinary change rolls as it did
    }
    /// A Mac with no name we know of its kind is no screen on a desk.
    @Test func everyKindOfMacHasAPicture() {
        #expect(MacPicture.kin.values.allSatisfy { MacPicture.picture($0) != nil } && MacPicture.kin[Symbols.otherMac] == nil && MacPicture.any != Symbols.otherMac)
    }
}
