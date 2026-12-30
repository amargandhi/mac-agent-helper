import AppKit
import SwiftUI
import HelperCore

/// One flat Mac of the set-up films, 40 to 64 points wide: the one it really is, by its symbol. Its glass is lit while that Mac answers and dark while it does not, and a card with the icon of an agent is on it while one works there.
/// It moves only when that changes, once, and is still otherwise. Give it the brand of an agent at work: `WatchMacView(symbol:, answers:, works:)`.
struct WatchMacView: View {
    let symbol: String, answers: Bool
    /// The product of an agent at work there. nil: none works.
    var works: Brand?
    var size: CGFloat = 56
    @Environment(\.accessibilityReduceMotion) private var isStill
    @Environment(\.isStillPicture) private var isPicture
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        // Read here, so that it is drawn again when the icon has been read from the disk.
        let icon = answers ? works.flatMap { WatchIcon.picture($0, dark: scheme == .dark).image } : nil
        WatchMacHost(shape: WatchStage.shape(symbol), answers: answers, works: answers && works != nil, icon: icon, isStill: isStill || isPicture)
            .frame(width: size, height: Self.high(size)).accessibilityHidden(true)      // the words beside it say the same
    }
    static func high(_ wide: CGFloat) -> CGFloat { (wide * WatchMacPicture.tall).rounded(.up) }
}
private struct WatchMacHost: NSViewRepresentable {
    let shape: SetupFilmFacts.Shape, answers: Bool, works: Bool, icon: CGImage?, isStill: Bool
    func makeNSView(context: Context) -> WatchMacPicture { let v = WatchMacPicture(); v.show(shape, answers: answers, works: works, icon: icon, isStill: true); return v }
    func updateNSView(_ v: WatchMacPicture, context: Context) { v.show(shape, answers: answers, works: works, icon: icon, isStill: isStill) }
}
extension NSWindow {
    /// Nobody can see it. One beside all screens is that of a picture or a test.
    var isUnseen: Bool { screen != nil && !occlusionState.contains(.visible) }
}
final class WatchMacPicture: NSView {
    /// How high it is for its width, with a little room over it for a stretch. All Macs stand on the same floor, as large as they are beside each other.
    static let tall = 0.66
    private struct One { var from = 0.0, to = 0.0, since = 0.0
        func callAsFunction(_ t: Double, _ takes: Double, _ damp: Double = 1) -> Double { from + (to - from) * WatchStage.spring(t - since, takes, damp) } }
    private var shape = SetupFilmFacts.Shape.macBook, light = One(from: 1, to: 1, since: -1e6), card = One(since: -1e6), kick = -1e6, icon: CGImage?, link: CADisplayLink?, clock = 0.0, before: CFTimeInterval?, isNew = true
    /// For the tests: how often it was told something new, whether its clock runs, and how it looks now.
    private(set) var changes = 0
    var isMoving: Bool { link != nil }
    var now: (light: Double, card: Double) { (min(1, max(0, light(clock, 0.16))), max(0, card.to > 0 ? card(clock, 0.34, 0.6) : card(clock, 0.16))) }
    static let takes = 760.0
    /// Low Power Mode and a hot Mac. Read when something changes.
    var isQuiet: () -> Bool = { Motion.isQuiet }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layerContentsRedrawPolicy = .onSetNeedsDisplay; setAccessibilityElement(false) }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    func show(_ s: SetupFilmFacts.Shape, answers: Bool, works: Bool, icon i: CGImage?, isStill: Bool) {
        let l = answers ? 1.0 : 0, k = works ? 1.0 : 0, isChange = l != light.to || k != card.to
        guard isNew || isChange || s != shape || i !== icon && i != nil else { return }
        if i != nil { icon = i }; shape = s; needsDisplay = true; changes += 1; guard isChange || isNew else { return }
        let isAtOnce = isNew || isStill || isQuiet() || window?.isUnseen != false; isNew = false
        if isAtOnce { light = One(from: l, to: l, since: -1e6); card = One(from: k, to: k, since: -1e6); kick = -1e6; return stop() }
        if l != light.to { light = One(from: light(clock, 0.16), to: l, since: clock); if l > 0 { kick = clock } }
        if k != card.to { card = One(from: min(1, card(clock, 0.34, 0.6)), to: k, since: clock); if k > 0 { kick = clock } }
        guard link == nil else { return }
        let d = displayLink(target: self, selector: #selector(tick)); d.preferredFrameRateRange = .init(minimum: 30, maximum: 60, preferred: 60); d.add(to: .main, forMode: .common); link = d; before = nil
    }
    @objc private func tick(_ l: CADisplayLink) { let b = before; before = l.targetTimestamp; step(b.map { min(0.1, max(0, l.targetTimestamp - $0)) * 1000 } ?? 0) }
    /// So many thousandths of a second later.
    func step(_ ms: Double) {
        clock += ms; needsDisplay = true
        if clock - max(light.since, card.since, kick) > Self.takes { light = One(from: light.to, to: light.to, since: -1e6); card = One(from: card.to, to: card.to, since: -1e6); kick = -1e6; stop() }
    }
    private func stop() { link?.invalidate(); link = nil }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { stop(); light.since = -1e6; card.since = -1e6; kick = -1e6 } }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func draw(_ r: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext, bounds.width > 4 else { return }
        let unit = Double(bounds.width) / WatchMacLook.row, floor = Double(bounds.height) - 1, x = Double(bounds.midX)
        var m = WatchMacLook(shape: shape, x: x, y: floor, size: unit); (m.light, m.card) = now; m.isSmall = true
        let give = WatchStage.kick(clock, kick, 0.12, 0.3, 8.5); if give != 0 { m.moved = CGAffineTransform(translationX: x, y: floor).scaledBy(x: 1 - give * 0.3, y: 1 + give).translatedBy(x: -x, y: -floor) }
        var look = FilmLook(); look.isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua; look.icon = { [icon] _, _ in icon }
        m.picture(hasIcon: icon != nil).draw(c, look)
    }
}
