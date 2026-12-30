import AppKit
import SwiftUI
import HelperCore

/// What the entrance shows: the Macs, whose agents are at work there, and where MAH stands on the page.
struct WatchScene: Equatable {
    struct Mac: Equatable { var id: String, title: String, code: String?, symbol: String, agents: Int
        /// When it answered, in thousandths of a second since the start. nil: not yet, and then he does not land on it and it stays dark.
        var arrived: Double?
        /// Whose icon the card on it has: the product of an agent that is at work there.
        var brand: Brand?
        /// When that was known. Not before its light is on.
        var known: Double?
        /// Where it stood on the page before Start. nil: it was not there.
        var was: CGRect?
        /// Where its picture stands in the rows of the page. It goes there as he leaves. nil: not known, and then it fades.
        var goes: CGRect? }
    var macs: [Mac] = []
    /// Macs that have no picture of their own here.
    var moreMacs = 0
    /// Where he stands in the head of the page, and how wide. The lines of the page begin and end at `plot`.
    var home = CGRect.zero, plot: ClosedRange<CGFloat> = 0...1
    /// Where he stood on the page before Start. nil: he comes from `home`, as in a replay.
    var from: CGRect?
    static let mostMacs = 5
}

/// The longest an entrance takes, in thousandths of a second. How long one takes is in its plan.
enum WatchBeat {
    static let whole = 5000.0
    static func ease(_ x: Double) -> Double { let x = min(1, max(0, x)); return x * x * (3 - 2 * x) }
}

/// The entrance, once for each start: he leaps to the row of Macs, wakes each that has answered with his weight, is glad, and leaps to the head of the page. Where he lands the live edge runs off and opens the page.
/// It lies over the page, which does not move under it. Every frame follows from the time alone (`WatchStage`), so any moment of it can be drawn and tested. Its clock is there only while it plays.
final class WatchEntranceView: NSView {
    private(set) var scene = WatchScene()
    private(set) var time = 0.0
    private(set) var frames = 0
    var isPlaying: Bool { link != nil }
    var ended: () -> Void = {}
    /// Where the pictures of the Macs stand in the page under this, by Mac. Asked for as he leaves for the head.
    var rows: () -> [String: CGRect] = { [:] }
    private var hasRows = false
    /// Low Power Mode and a hot Mac. Read when it would begin.
    var isQuiet: () -> Bool = { Motion.isQuiet }
    private var link: CADisplayLink?, began: CFTimeInterval?, end: Task<Void, Never>?
    /// From `play` to its end, also while it is out of the window.
    private var isDue = false
    /// There is something to show: it plays, or one moment of it is held.
    private var isShown = false
    private var given = WatchScene(), stage: WatchStage?

    /// What is covered: the ground of the page, the Macs and their names. It is cut off at the live edge. Over it the edge and he.
    private let cover = CALayer(), edge = CALayer(), he = CALayer()
    private var macs: [(all: CALayer, name: CALayer, shown: WatchMacLook?)] = [], more: CALayer?, look = FilmLook(), built: (size: CGSize, dark: Bool, titles: [String], more: Int)?, posed: MahPose?
    /// For the tests: where he stands, as the frame of a face, and how much of the page is covered.
    var place: CGRect { guard let q = posed else { return .zero }; let k = q[.size]; return .init(x: q[.x] - 108 * k, y: q[.y] - 156 * k, width: 216 * k, height: 156 * k) }
    var covered: Double { bounds.width > 0 && !cover.isHidden ? Double(cover.frame.width / bounds.width) : 0 }
    var othersShown: Float? { more?.opacity }
    var plan: WatchPlan { made().plan }

    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true; clipsToBounds = false; setAccessibilityElement(false)
        cover.masksToBounds = true; for l in [cover, edge, he] { layer?.addSublayer(l) }
    }
    required init?(coder: NSCoder) { nil }

    // MARK: Playing

    func play(_ s: WatchScene) {
        stop(); given = s; scene = Self.told(s, before: nil, at: 0); stage = nil; time = 0; hasRows = false; isDue = true; isShown = false; isHidden = false
        guard !isQuiet() else { return over() }; for m in s.macs { if let b = m.brand { _ = ProviderIcons.shared.look(b, dark: false, size: 64) } }
        isShown = true; show(0); if window != nil { go() }
    }
    /// Straight to the page.
    private func over() { isHidden = true; isShown = false; end?.cancel(); end = Task { [weak self] in if !Task.isCancelled { self?.finish() } } }
    /// One moment of it, held. For pictures.
    func hold(_ s: WatchScene, at t: Double) { stop(); given = s; scene = s; stage = nil; hasRows = false; isHidden = false; isShown = true; show(t) }
    private func go() {
        guard !isUnseen else { return over() }
        let l = displayLink(target: self, selector: #selector(tick)); l.preferredFrameRateRange = .init(minimum: 60, maximum: 120, preferred: 120); l.add(to: .main, forMode: .common); link = l
        // Put back into a window it goes on where its time is now.
        guard began == nil else { return }; began = CACurrentMediaTime(); endInTime()
    }
    /// A screen that is asleep gives no frames, and a view out of its window none either. The page must not stay covered for that.
    private func endInTime() {
        guard let began, isDue else { return }; let left = made().plan.whole + 300 - (CACurrentMediaTime() - began) * 1000; end?.cancel()
        end = Task { [weak self] in try? await Task.sleep(for: .milliseconds(max(0, left))); if !Task.isCancelled { self?.finish() } }
    }
    private var isUnseen: Bool { window?.isUnseen == true }
    @objc private func seen() { if isDue, link != nil, isUnseen { finish() } }
    /// A Mac has answered while it plays, or is known better. What has happened stays as it was.
    func take(_ s: WatchScene) { guard s != given else { return }; given = s; scene = Self.told(s, before: scene, at: time); stage = nil; endInTime() }
    /// An answer counts from the moment it is heard here, so nothing he does already is changed by it.
    private static func told(_ s: WatchScene, before: WatchScene?, at t: Double) -> WatchScene {
        var s = s; for i in s.macs.indices {
            let was = before?.macs.first { $0.id == s.macs[i].id }
            s.macs[i].arrived = was?.arrived ?? s.macs[i].arrived.map { max($0, t) }
            if let k = was?.known { s.macs[i].known = k; if s.macs[i].agents == 0 { s.macs[i].agents = 1 }; s.macs[i].brand = was?.brand ?? s.macs[i].brand } else if s.macs[i].agents > 0 { s.macs[i].known = t }
        }
        return s
    }
    @objc private func tick(_ l: CADisplayLink) { guard let began else { return }; let t = (l.targetTimestamp - began) * 1000, w = made().plan.whole; show(min(t, w)); if t >= w { finish() } }
    fileprivate func stop() { link?.invalidate(); link = nil; end?.cancel(); end = nil; began = nil; isDue = false }
    func finish() { stop(); ended() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow(); link?.invalidate(); link = nil; stage = nil; let n = NotificationCenter.default; n.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window { n.addObserver(self, selector: #selector(seen), name: NSWindow.didChangeOcclusionStateNotification, object: window); if isDue { go() } }
    }
    override func layout() { super.layout(); if isShown, built.map({ $0.size != bounds.size }) ?? true { stage = nil; show(time); endInTime() } }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); if isShown, built != nil { show(time) } }
    override func mouseDown(with e: NSEvent) { finish() }      // a click goes straight to the page

    // MARK: One moment

    private func made() -> WatchStage {
        if let stage, stage.size == bounds.size { return stage }
        // What stands on the page stands on whole pixels there, so the scene begins and ends on them too.
        let scale = window?.backingScaleFactor ?? 2; func whole(_ r: CGRect) -> CGRect { .init(x: (r.minX * scale).rounded() / scale, y: (r.minY * scale).rounded() / scale, width: r.width, height: r.height) }
        var g = scene; g.home = whole(g.home); g.from = g.from.map(whole); let rows = hasRows ? rows() : [:]
        for i in g.macs.indices { g.macs[i].was = g.macs[i].was.map(whole); g.macs[i].goes = (rows[g.macs[i].id] ?? g.macs[i].goes).map(whole) }
        let s = WatchStage(g, bounds.size); stage = s; return s
    }
    /// The whole picture at `t`, in thousandths of a second.
    func show(_ t: Double) {
        time = t; guard bounds.width > 100, bounds.height > 100 else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        build(); frames += 1; var s = made(); let scale = window?.backingScaleFactor ?? 2, w = bounds.width, h = bounds.height
        if t >= s.plan.leaves, !hasRows { hasRows = true; stage = nil; s = made() }
        // The page is there up to the live edge. In its first moment before Start's words are gone nothing of it is.
        let x = CGFloat(s.edge(t)); cover.isHidden = x >= w; edge.isHidden = x <= 0 || x >= w
        // One point lower than the page, so the line under the toolbar stays where it is.
        cover.frame = .init(x: x, y: 1, width: max(0, w - x), height: h - 1); cover.bounds = .init(x: x, y: 1, width: max(0, w - x), height: h - 1); edge.frame = .init(x: x - 1, y: 1, width: 2, height: h - 1)
        if x < w {
            for i in macs.indices {
                let m = s.mac(i, t); guard m != macs[i].shown else { continue }; let name = macs[i].name; name.opacity = Float(m.alpha * m.named)
                name.position = .init(x: ((m.x - name.bounds.width / 2) * scale).rounded() / scale + name.bounds.width / 2, y: ((m.y + m.foot - name.bounds.height / 2) * scale).rounded() / scale + name.bounds.height / 2)
                var l = look, isReady = true; if m.card > 0.01, let b = scene.macs[i].brand { let p = WatchIcon.picture(b, dark: look.isDark); isReady = p.isFinal; l.icon = { _, _ in p.image } }
                paint(macs[i].all, m.moved.isIdentity ? m.bounds : m.bounds.applying(m.moved).union(m.bounds), scale, m.picture(hasIcon: scene.macs[i].brand != nil), l); macs[i].shown = isReady ? m : nil
            }
            more?.opacity = Float(min(1, max(0, (t - 20 - 45 * Double(macs.count)) / 160)) * (1 - WatchStage.soft(t, s.plan.leaves, s.plan.leaves + 140)))
        }
        let q = s.pose(t); guard q.values != posed?.values || he.contents == nil else { return }; posed = q
        // At rest he is the face of the page to the pixel, so nothing is seen of the change from one to the other.
        if t <= 0 || t >= s.plan.whole { stand(t <= 0 ? s.scene.from ?? s.scene.home : s.scene.home, scale) } else { paint(he, q.bounds, scale, q.picture, look) }
    }
    private func stand(_ r: CGRect, _ scale: CGFloat) {
        he.contentsScale = scale; he.frame = r.insetBy(dx: -2, dy: -2)
        he.contents = FaceView.picture(MahFace(), size: r.size, over: 2, aside: 2, under: 2, scale: scale, ink: MahMark.ink(dark: look.isDark), isStill: true)
    }
    /// Draws into a layer that is no larger than what is in it, on whole pixels.
    private func paint(_ l: CALayer, _ r: CGRect, _ scale: CGFloat, _ p: FilmPicture, _ look: FilmLook) {
        let x = (r.minX * scale).rounded(.down), y = (r.minY * scale).rounded(.down), w = Int((r.maxX * scale).rounded(.up) - x), h = Int((r.maxY * scale).rounded(.up) - y)
        guard w > 0, h > 0, w < 4000, h < 4000, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        c.translateBy(x: -x, y: CGFloat(h) + y); c.scaleBy(x: scale, y: -scale); p.draw(c, look)
        l.contentsScale = scale; l.contents = c.makeImage(); l.frame = .init(x: x / scale, y: y / scale, width: CGFloat(w) / scale, height: CGFloat(h) / scale)
    }

    // MARK: Building it

    private func build() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua, titles = scene.macs.map(\.title)
        if let b = built, b.size == bounds.size, b.dark == isDark, b.titles == titles, b.more == scene.moreMacs { return }
        built = (bounds.size, isDark, titles, scene.moreMacs); posed = nil; stage = nil
        func ink(_ c: Color) -> CGColor { var out = CGColor.black; effectiveAppearance.performAsCurrentDrawingAppearance { out = NSColor(c).cgColor }; return out }
        look = FilmLook(); look.isDark = isDark; look.ground = ink(Look.ground); cover.backgroundColor = look.ground; edge.backgroundColor = ink(WatchInk.sea)
        for l in cover.sublayers ?? [] { l.removeFromSuperlayer() }; more = nil
        let s = made(), scale = window?.backingScaleFactor ?? 2, wide = WatchStage.step * s.unit - 10
        func label(_ words: String, at x: Double) -> CALayer {
            let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingMiddle; style.alignment = .center
            let a = NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor(cgColor: ink(.primary)) ?? .labelColor, .paragraphStyle: style]), size = a.size(), box = CGSize(width: min(wide, size.width.rounded(.up) + 2), height: size.height.rounded(.up))
            let l = CALayer(); l.frame = .init(x: ((x - box.width / 2) * scale).rounded() / scale, y: ((s.floor + 26 - box.height / 2) * scale).rounded() / scale, width: box.width, height: box.height); l.contentsScale = scale
            if let g = CGContext(data: nil, width: Int(box.width * scale), height: Int(box.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                g.scaleBy(x: scale, y: scale); NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: false)
                a.draw(with: .init(origin: .zero, size: box), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]); NSGraphicsContext.restoreGraphicsState(); l.contents = g.makeImage()
            }
            cover.addSublayer(l); return l
        }
        macs = scene.macs.indices.map { i in let l = CALayer(); cover.addSublayer(l); return (l, label(titles[i], at: s.places[i]), nil) }
        if scene.moreMacs > 0, let last = s.places.last { let l = label("+" + Figures.number(scene.moreMacs), at: last + 0.7 * WatchStage.step * s.unit); l.position.y = s.floor - 40 * s.unit; more = l }
    }
}

/// The picture of a product for the films' pen: its own icon, or its first letter on a pale ground where these Macs have none.
@MainActor enum WatchIcon {
    /// `isFinal`: not to be asked for again. An icon is read from the disk beside the drawing.
    static func picture(_ b: Brand, dark: Bool) -> (image: CGImage?, isFinal: Bool) {
        switch ProviderIcons.shared.look(b, dark: dark, size: 64) {
        case .picture(let i): (i.cgImage(forProposedRect: nil, context: nil, hints: nil), i.size.width > 30)
        case .loading: (letter(b, dark), false)
        case .none: (letter(b, dark), true)
        }
    }
    private static var letters: [String: CGImage] = [:]
    private static func letter(_ b: Brand, _ dark: Bool) -> CGImage? {
        let key = "\(b.id) \(dark)"; if let l = letters[key] { return l }; let side = 112.0
        guard let c = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var look = FilmLook(); look.isDark = dark; c.setFillColor(look.colour(0xfafafc)); c.addPath(CGPath(roundedRect: .init(x: 0, y: 0, width: side, height: side), cornerWidth: side * 0.225, cornerHeight: side * 0.225, transform: nil)); c.fillPath()
        let f = NSFont.systemFont(ofSize: side * 0.56, weight: .semibold), l = CTLineCreateWithAttributedString(NSAttributedString(string: b.initial, attributes: [.font: f, .foregroundColor: NSColor(cgColor: look.colour(0x7c7c83)) ?? .gray]))
        c.textPosition = .init(x: side / 2 - CTLineGetTypographicBounds(l, nil, nil, nil) / 2, y: side / 2 - f.capHeight / 2); CTLineDraw(l, c); let i = c.makeImage(); letters[key] = i; return i
    }
}

struct WatchEntrance: NSViewRepresentable {
    /// Another number plays it again.
    let turn: Int, scene: WatchScene
    var rows: () -> [String: CGRect] = { [:] }
    let ended: () -> Void
    func makeCoordinator() -> Box { Box() }
    final class Box { var turn = -1 }
    func makeNSView(context: Context) -> WatchEntranceView { let v = WatchEntranceView(); update(v, context); return v }
    func updateNSView(_ v: WatchEntranceView, context: Context) { update(v, context) }
    /// With Reduce Motion the page is simply there.
    private func update(_ v: WatchEntranceView, _ c: Context) {
        let b = c.coordinator, isStill = c.environment.accessibilityReduceMotion; v.ended = ended; v.rows = rows; v.isQuiet = { isStill || Motion.isQuiet }
        if b.turn != turn { b.turn = turn; v.play(scene) } else { v.take(scene) }
    }
    static func dismantleNSView(_ v: WatchEntranceView, coordinator: Box) { v.ended = {}; v.stop(); v.removeFromSuperview() }
}

/// MAH before Start and in the head of the page: the same one as everywhere, in the page's own ink whatever is given. He moves for a moment when something has really happened to an agent, not because the page came, and is still otherwise.
struct WatchFace: View {
    let act: FaceAct, side: CGFloat, ink: Color, isStill: Bool
    @State private var seen = Seen()
    /// What he did when the page came. Only another act after it is played.
    private final class Seen { var first: FaceAct?, isNew = false
        func callAsFunction(_ a: FaceAct) -> Bool { if first == nil { first = a }; if a != first { isNew = true }; return isNew } }
    var body: some View { LiveFace(act, side: side, plays: seen(act) && !isStill) }
}
typealias FaceOfWatch = FaceView
