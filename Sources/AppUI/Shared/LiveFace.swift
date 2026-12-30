import SwiftUI
import AppKit

/// MAH, alive, at any size from 24 points up. One line puts him anywhere: `LiveFace(.noMacs)`, `LiveFace(.page(step), side: 72)`.
/// He plays an act once when he appears and once each time the act changes, then stands still. A sleeper breathes for about a minute. With Reduce Motion, in Low Power Mode and on a hot Mac he is the last picture of each act.
/// - `side`: how wide his place on the page is. Its height is `side * 13 / 18`. A leap goes over it, and nothing on the page moves for it.
/// - `toward`: where the thing that helps lies, seen from him, -1 to 1 across and down. He turns to it in acts that point at something.
/// - `once`: a name, for a page that is visited again and again. The act is played once for each opening of the window, and he simply stands there at the next visit.
/// - `plays`: false shows the last picture of the act, also in the middle of it: the stage was not free, or somebody pressed a key.
public struct LiveFace: View {
    let act: FaceAct, side: CGFloat, toward: CGVector, once: String?, plays: Bool
    @Environment(\.accessibilityReduceMotion) private var isStill
    @Environment(\.isStillPicture) private var isPicture
    public init(_ act: FaceAct, side: CGFloat = 44, toward: CGVector = .init(dx: 0, dy: 1), once: String? = nil, plays: Bool = true) { self.plays = plays; self.act = act; self.side = side; self.toward = toward; self.once = once }
    public var body: some View {
        LiveFaceHost(act: act, toward: toward, once: once, isStill: isStill || isPicture || !plays).frame(width: side, height: (side * FaceView.tall).rounded(.up)).accessibilityHidden(true)      // the words beside him say the same
    }
}
/// For films: as it looks where nothing may move.
extension EnvironmentValues { @Entry var isStillPicture = false }
private struct LiveFaceHost: NSViewRepresentable {
    let act: FaceAct, toward: CGVector, once: String?, isStill: Bool
    func makeNSView(context: Context) -> FaceView { FaceView(act, toward: toward, plays: !isStill && (once.map { Arrivals.isFirst("face." + $0) } ?? true)) }
    func updateNSView(_ v: FaceView, context: Context) { v.isStill = isStill; v.show(act, toward: toward) }
}
/// Draws him. Its clock is there only while something moves. The breath of a sleeper goes in small steps, about four a second.
@MainActor final class FaceView: NSView {
    static let tall = MahMark.high / MahMark.wide, top = 2.5          // `top`: where the grid of 18 begins, for the drawing of the menu bar
    /// Room round his place, in his own units: over him for a leap, beside him for a tilted lid, and a little under his bar. It is no part of the page.
    static let over = 170.0, aside = 30.0, under = 6.0
    private var actor: FaceActor, toward: CGVector, link: CADisplayLink?
    private let sheet = CALayer()
    /// Read when an act would begin, never watched.
    var isQuiet: () -> Bool = { Motion.isQuiet }
    var isStill = false { didSet { if isStill, !oldValue { settle() } } }
    /// Pictures drawn, for the tests and the measuring run.
    private(set) var frames = 0
    private(set) var act: FaceAct
    /// There while a sleeper breathes.
    private var breath: Timer?, breathStep = 0
    var breathes: Bool { breath != nil }
    var isMoving: Bool { link != nil }

    /// A sleeper is found asleep. All else plays its act as it comes in.
    init(_ a: FaceAct, toward: CGVector, plays: Bool) {
        act = a; self.toward = toward; isStill = !plays; actor = FaceActor(stillAt: a, toward: toward)
        super.init(frame: .zero)
        begins = plays && !isQuiet() && !a.isAsleep && a != .away; if begins { actor = a.enters }
        wantsLayer = true; layer?.addSublayer(sheet); isStill = false
        sheet.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "contentsScale": NSNull()]
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }      // he is looked at, and never in the way of a click
    /// His first act is still to be played: it begins when he stands somewhere, because the room over him says how high he may leap.
    private var begins = false

    func show(_ a: FaceAct, toward t: CGVector) {
        toward = t; guard a != act else { return }; act = a
        guard !isStill, !isQuiet() else { return settle() }
        begins = false; if !a.isAsleep || a == .fails { endBreath() }; actor.play(a, toward: t, room: room); play()
    }
    /// The end of the act, at once. With Reduce Motion the old picture fades into it.
    private func settle() {
        stop(); endBreath(); begins = false; actor = FaceActor(stillAt: act, toward: toward)
        if window != nil { let f = CATransition(); f.type = .fade; f.duration = 0.15; sheet.add(f, forKey: "fade") }; draw()
    }
    /// How much of nothing is over his lid, in his units: up to the edge of whatever cuts what is in it, and of the window.
    var room: Double {
        let k = bounds.width / MahMark.wide; guard k > 0 else { return 200 }; var free = CGFloat.greatestFiniteMagnitude, v = superview
        while let s = v { if s.superview == nil || s.clipsToBounds || s is NSClipView || s.layer?.masksToBounds == true { free = min(free, -convert(s.bounds, from: s).minY) }; v = s.superview }
        return min(max(0, Double(free / k)), 200)
    }
    // MARK: On screen or not
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow(); NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        guard let window else { return leave() }
        NotificationCenter.default.addObserver(self, selector: #selector(seen), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        draw(); arrive()
    }
    /// A window that is closed or covered has no clock and no breath. When it is seen again a sleeper is breathing again, and all else stands where its act ends.
    @objc private func seen() { if window?.occlusionState.contains(.visible) == true { arrive() } else { leave() } }
    private func arrive() {
        guard !isStill, window != nil else { return }; if begins { play() } else if actor.isMoving { play() } else { breathe() }
    }
    private func leave() { stop(); endBreath(); if begins || actor.isMoving { begins = false; actor = FaceActor(stillAt: act, toward: toward); draw() } }

    // MARK: Moving
    private func play() {
        guard link == nil, window != nil else { return }
        let l = displayLink(target: self, selector: #selector(tick)); l.preferredFrameRateRange = .init(minimum: 30, maximum: 60, preferred: 60); l.add(to: .main, forMode: .common); link = l
    }
    @objc private func tick(_ l: CADisplayLink) { advance(min(max(l.targetTimestamp - l.timestamp, 1 / 120), 1 / 20)) }
    /// One picture further. After the last one there is no clock any more.
    func advance(_ dt: Double) {
        if begins { begins = false; actor.play(act, toward: toward, room: room) }
        let on = actor.step(dt); draw(); if !on { stop(); breathe() }
    }
    private func stop() { link?.invalidate(); link = nil }
    /// In, held, slowly out, a rest: twelve times, then he lies still. Pointing at the button does not wake him, so his breath goes on under the one open eye.
    private func breathe() {
        guard act.isAsleep, !isStill, !isQuiet(), !breathes, window != nil else { return }
        breathStep = 0; nextBreath(after: 0.6)
    }
    private func nextBreath(after s: Double) {
        let t = Timer(timeInterval: s, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.breatheOn() } }; t.tolerance = s / 10; RunLoop.main.add(t, forMode: .common); breath = t
    }
    private func breatheOn() {
        let all = FaceBreath.steps, n = breathStep % all.count; breathStep += 1; actor.breath = FaceBreath.lift(all[n]); if link == nil { draw() }
        guard breathStep < all.count * FaceBreath.times else { breath = nil; return }
        nextBreath(after: n + 1 < all.count ? all[n + 1] - all[n] : FaceBreath.seconds - all[n] + all[0])
    }
    /// Woken in the middle of a breath, he goes on from the height he has just now: the actor keeps it.
    private func endBreath() { breath?.invalidate(); breath = nil }

    // MARK: Drawing
    override func layout() { super.layout(); draw() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); draw() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); draw() }
    private func draw() {
        guard bounds.width > 4, let window else { return }
        let scale = window.backingScaleFactor, k = bounds.width / MahMark.wide, over = (Self.over * k).rounded(.up), aside = (Self.aside * k).rounded(.up), under = (Self.under * k).rounded(.up), dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        sheet.contentsScale = scale; sheet.frame = .init(x: -aside, y: -over, width: bounds.width + 2 * aside, height: bounds.height + over + under)
        sheet.contents = Self.picture(actor.pose, size: .init(width: bounds.width, height: bounds.height), over: over, aside: aside, under: under, scale: scale, ink: MahMark.ink(dark: dark), blue: MahMark.blue(dark: dark), isStill: !actor.isMoving); frames += 1
    }
    /// Him in a place of `size`, with `over`, `aside` and `under` of free room round it. `isStill`: nothing moves, so his straight edges lie on whole pixels.
    static func picture(_ f: MahFace, full: Double = 0, size: CGSize, over: CGFloat = 0, aside: CGFloat = 0, under: CGFloat = 0, scale: CGFloat, ink: CGColor, blue: CGColor? = nil, isStill: Bool = false) -> CGImage? {
        let k = size.width / MahMark.wide * scale, w = ((size.width + 2 * aside) * scale).rounded(), h = ((size.height + over + under) * scale).rounded()
        guard k > 0, let c = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.translateBy(x: w / 2, y: (under * scale).rounded()); c.scaleBy(x: k, y: -k)
        var q = f.body; let middle = (w / 2).truncatingRemainder(dividingBy: 1); q[.x] += middle / k; c.translateBy(x: -middle / k, y: 0)      // an odd number of pixels has its middle between two of them
        MahMark.draw(q, c, ink: ink, peek: f.peek, full: max(full, f.full), blue: blue, grid: isStill ? k : nil); return c.makeImage()
    }
    /// The drawing of the menu bar at any size, for those who still ask for it by the pose of its eyes.
    static func picture(_ e: EyePose, full: Double, size: CGSize, over: CGFloat = 0, scale: CGFloat, ink: CGColor, part: EyeInk.FacePart = .all, isSolid: Bool = false, tint: CGColor? = nil) -> CGImage? {
        guard let c = CGContext(data: nil, width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded()), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let k = size.width / 18; c.translateBy(x: 0, y: size.height * scale); c.scaleBy(x: scale * k, y: -scale * k); c.translateBy(x: 0, y: over / k - top)
        c.translateBy(x: (0.5 * k * scale).rounded() / (k * scale), y: 0)      // the grid leaves room at its right for the dot; alone, the face stands in the middle
        EyeInk.mac(e, c, full: full, fine: scale * k >= 1.5, side: size.width, scale: scale, ink: ink, part: part, isSolid: isSolid, tint: tint); return c.makeImage()
    }
}
