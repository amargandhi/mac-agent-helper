import AppKit
import SwiftUI
import QuartzCore
import HelperCore

/// Plays the pictures of FilmActor on a clock of its own that only runs while something moves and can be seen. At rest nothing is drawn: a timer wakes it for a blink.
final class FilmPlayer: NSView {
    private let canvas = FilmCanvas()
    private(set) var actor: FilmActor?
    private var link: CADisplayLink?, clock = 0.0, before: CFTimeInterval?, idle: Timer?, waiting: Timer?, told: SetupFilmFacts.Scene?, shown: FilmPicture?, isStill = false
    var rested: (SetupFilmFacts.Scene) -> Void = { _ in }
    /// Counted for the tests: how many pictures were drawn.
    private(set) var drawn = 0
    var isPlaying: Bool { link != nil }

    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; clipsToBounds = false; addSubview(canvas); setAccessibilityElement(false) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ f: SetupFilmFacts, isStill still: Bool) {
        isStill = still
        if actor == nil { actor = FilmActor(f, at: clock, isStill: still); told = nil }
        else if actor?.facts != f { if actor?.facts.scene != f.scene { told = nil }; actor?.show(f, at: clock, isStill: still); if still { let t = CATransition(); t.type = .fade; t.duration = 0.2; canvas.layer?.add(t, forKey: "fade") } } else { return }
        shown = nil; wake()
    }

    // MARK: When it runs
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow(); let n = NotificationCenter.default; n.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window { n.addObserver(self, selector: #selector(seen), name: NSWindow.didChangeOcclusionStateNotification, object: window); icons(); wake() } else { stop() }
    }
    override func viewDidHide() { super.viewDidHide(); stop() }
    override func viewDidUnhide() { super.viewDidUnhide(); wake() }
    override func layout() { super.layout(); shown = nil; if link == nil { draw() } }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); shown = nil; draw() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); shown = nil; draw() }
    @objc private func seen() { isSeen ? wake() : stop() }
    private var isSeen: Bool {
        guard let window, window.isVisible, window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor else { return false }
        var l = layer; while let x = l { if x.opacity < 0.01 || x.isHidden { return false }; l = x.superlayer }; return true
    }
    private func wake() {
        idle?.invalidate(); idle = nil; draw(); guard link == nil, actor != nil, window != nil else { return }
        guard isSeen else { look(); return }
        let l = displayLink(target: self, selector: #selector(tick)); l.preferredFrameRateRange = .init(minimum: 60, maximum: 120, preferred: 120); l.add(to: .main, forMode: .common); link = l; before = nil
    }
    private func stop() { link?.invalidate(); link = nil; before = nil; idle?.invalidate(); idle = nil }
    /// SwiftUI says nothing when it makes a view clear again, so it is looked at now and then, but only while a film waits behind another picture.
    private func look() {
        guard waiting == nil, window?.occlusionState.contains(.visible) == true else { return }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] t in MainActor.assumeIsolated { guard let self, self.window?.occlusionState.contains(.visible) == true else { t.invalidate(); self?.waiting = nil; return }; if self.isSeen { t.invalidate(); self.waiting = nil; self.wake() } } }
        t.tolerance = 0.1; RunLoop.main.add(t, forMode: .common); waiting = t
    }
    @objc private func tick(_ l: CADisplayLink) {
        guard isSeen else { stop(); look(); return }
        if let b = before { clock += min(0.1, max(0, l.targetTimestamp - b)) * 1000 }; before = l.targetTimestamp
        actor?.advance(clock); draw(); if let a = actor, a.isResting(clock) { rest(a) }
    }
    private func rest(_ a: FilmActor) {
        stop(); if a.hasRested(clock), told != a.facts.scene { told = a.facts.scene; rested(a.facts.scene) }
        guard !isStill else { return }
        let t = Timer(timeInterval: .random(in: 5...9), repeats: false) { [weak self] _ in MainActor.assumeIsolated { guard let self else { return }; self.idle = nil; self.actor?.fidget(self.clock); if self.actor?.isResting(self.clock) == false { self.wake() } } }
        t.tolerance = 1; RunLoop.main.add(t, forMode: .common); idle = t
    }

    // MARK: Drawing
    /// Redraws only what has changed: while only he moves, that is the place around him.
    private func draw() {
        guard let actor, bounds.width > 1 else { return }
        let p = actor.picture(clock), place = FilmPlace(actor, clock, width: bounds.width, window: room), was = canvas.place
        var look = canvas.look; look.isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua; look.ground = FilmLook.ground(look.isDark, effectiveAppearance); canvas.look = look
        canvas.place = place; if canvas.frame != place.frame { canvas.frame = place.frame; shown = nil }
        canvas.fades = place.fades; canvas.picture = p; drawn += 1
        if let old = shown, was == place, let d = p.differs(from: old) { if !d.isEmpty { canvas.setNeedsDisplay(d.applying(place.film).insetBy(dx: -2, dy: -2)) } } else { canvas.needsDisplay = true }
        shown = p
    }
    /// The whole window, in this view's own places, also when SwiftUI has made the view smaller.
    private var room: CGRect? { guard let w = window?.contentView, let a = w.layer, let l = layer else { return nil }; return l.convert(a.bounds, from: a) }
    /// The icons are read from the disk beside the drawing.
    private func icons() {
        Task { @MainActor [weak self] in await ProviderIcons.shared.prepare(); self?.again() }
        withObservationTracking { for b in ["claude", "openai", "gemini"].compactMap({ Brand[$0] }) { for d in [false, true] { _ = ProviderIcons.shared.look(b, dark: d, size: 64) } } } onChange: { [weak self] in
            // Once the pictures are ready this callback may never run.
            Task { @MainActor [weak self] in guard let self, self.window != nil else { return }; self.icons_() }
        }
    }
    private func icons_() { again(); if ["claude", "openai", "gemini"].compactMap({ Brand[$0] }).contains(where: { if case .loading = ProviderIcons.shared.look($0, dark: canvas.look.isDark, size: 64) { true } else { false } }) { icons() } }
    private func again() { shown = nil; if link == nil { draw() } }
}

/// Where the film lies in the view. It fills the view's width, and at the very end it grows over the whole window.
struct FilmPlace: Equatable {
    /// The canvas in the view, and the film's own units in the canvas.
    var frame: CGRect, film: CGAffineTransform, fades = false
    @MainActor init(_ a: FilmActor, _ now: Double, width: CGFloat, window: CGRect?) {
        let u = width / 960, over = 48.0
        if case .done = a.part, let window, window.width > 1 {
            // the picture of the first five screens is the middle of the whole; it opens before anything is up there
            let s = FilmActor.spring(a.time(now) - 180, 0.72), k = u + (window.width / 960 - u) * s, x = window.minX * s, y = -over * u + (window.minY + over * u) * s
            frame = window; film = CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: x - window.minX, ty: y - window.minY)
        } else {
            frame = CGRect(x: 0, y: -90 * u, width: width, height: (380 + 90) * u).integral; frame.size.width = width; frame.origin.x = 0
            film = CGAffineTransform(a: u, b: 0, c: 0, d: u, tx: 0, ty: -over * u - frame.minY); if let window { fades = window.minX < -1 || window.maxX > width + 1 }
        }
    }
}
final class FilmCanvas: NSView {
    var picture: FilmPicture?, look = FilmLook(), place: FilmPlace?, fades = false
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layerContentsRedrawPolicy = .onSetNeedsDisplay; setAccessibilityElement(false) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ r: NSRect) { guard let c = NSGraphicsContext.current?.cgContext else { return }; c.clear(r); paint(c, bounds) }
    func paint(_ c: CGContext, _ all: CGRect) {
        guard let picture, let place else { return }
        c.saveGState(); c.concatenate(place.film)
        if picture["desk"] != nil { c.setFillColor(look.colour(0xd3d3d9)); c.fill(all.applying(place.film.inverted())) }
        picture.draw(c, look); c.restoreGState()
        // in a window that is wider than the film things come and go softly at its sides
        if fades, let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)] as CFArray, locations: [0, 1]) {
            let w = all.width * 0.05; c.saveGState(); c.setBlendMode(.destinationOut)
            c.drawLinearGradient(g, start: .init(x: all.minX, y: 0), end: .init(x: all.minX + w, y: 0), options: [.drawsBeforeStartLocation]); c.drawLinearGradient(g, start: .init(x: all.maxX, y: 0), end: .init(x: all.maxX - w, y: 0), options: [.drawsBeforeStartLocation]); c.restoreGState()
        }
    }
}
extension FilmLook {
    static func ground(_ isDark: Bool, _ a: NSAppearance) -> CGColor {
        guard isDark else { return CGColor(srgbRed: 245 / 255, green: 245 / 255, blue: 247 / 255, alpha: 1) }
        var c: CGColor?; a.performAsCurrentDrawingAppearance { c = NSColor.windowBackgroundColor.usingColorSpace(.sRGB)?.cgColor }; return c ?? CGColor(srgbRed: 0.12, green: 0.12, blue: 0.13, alpha: 1)
    }
}
extension FilmPicture {
    /// The part of the film that is different, when that is only him. nil: anything may be.
    func differs(from o: FilmPicture) -> CGRect? {
        guard camera == o.camera, things.count == o.things.count else { return nil }; var r = CGRect.null
        for (a, b) in zip(things, o.things) {
            if a.isLike(b), a.values == b.values, a.moved == b.moved, a.alpha == b.alpha, a.light == b.light, a.shape == b.shape { continue }
            guard a.name == "mah", b.name == "mah" else { return nil }; for t in [a, b] { r = r.union(MahPose(t.values).bounds) }
        }
        return r.isNull ? .zero : r.applying(CGAffineTransform(a: camera.size, b: 0, c: 0, d: camera.size, tx: camera.x, ty: camera.y))
    }
}
extension MahPose {
    /// Surely around him, however he leans.
    var bounds: CGRect { let k = self[.size], x = self[.x] + self[.dx] * k, h = (36 + abs(self[.gap]) + 150 * max(1, self[.high])) * k, w = 135 * max(1, self[.wide]) * k; return CGRect(x: min(x, self[.x]) - w, y: self[.y] - h, width: 2 * w + abs(self[.dx]) * k, height: h + 14 * k) }
}
struct FilmHost: NSViewRepresentable {
    let facts: SetupFilmFacts, isStill: Bool, rested: (SetupFilmFacts.Scene) -> Void
    func makeNSView(context: Context) -> FilmPlayer { FilmPlayer() }
    func updateNSView(_ v: FilmPlayer, context: Context) { v.rested = rested; v.show(facts, isStill: isStill) }
    static func dismantleNSView(_ v: FilmPlayer, coordinator: ()) {
        v.rested = { _ in }
        FilmPiece.forget()
    }
}
