import SwiftUI
import AppKit

/// The menu bar face on its way. Springs that keep their speed when sent somewhere new, and a blink and a look that end by themselves.
public struct FaceMotion {
    /// What the face says. `full`: the level of the lid, at work. `open`: the lids. `dot`: waits for you. `alarm`: "!" in place of the eyes. `known`: 0 when nobody can say, and the outline is faint.
    public struct Goal: Hashable, Sendable {
        var full = 0.0, open = 1.0, dot = 0.0, alarm = 0.0, known = 1.0
        static let rest = Goal(), work = Goal(full: 1), unknown = Goal(open: 0, known: 0), silent = Goal(alarm: 1)
        /// The dot says that something waits, and the level still says whether anything is at work.
        static func waits(working: Bool) -> Goal { Goal(full: working ? 1 : 0, open: 1.1, dot: 1) }
    }
    private struct One { var now: Double, speed = 0.0, to: Double
        init(_ v: Double) { now = v; to = v }
        var isStill: Bool { abs(now - to) < 0.004 && abs(speed) < 0.03 }
        mutating func step(_ s: Spring, _ dt: Double) { s.update(value: &now, velocity: &speed, target: to, deltaTime: dt); if isStill { now = to; speed = 0 } }
    }
    private(set) var goal: Goal
    private var full: One, open: One, dot: One, alarm: One, known: One, look = One(0), down = One(0), blinkAt: Double?, gladAt: Double?, lookUntil: Double?, lastBlink = -100.0, t = 0.0
    init(_ g: Goal) { goal = g; full = One(g.full); open = One(g.open); dot = One(g.dot); alarm = One(g.alarm); known = One(g.known) }
    /// Work that stops and starts again within this time gets the level and no second blink, so the face never fidgets.
    static let blinkEvery = 20.0
    /// `at`: the time now, so that rests between two moves count. Without it only the time in motion does.
    mutating func go(_ g: Goal, at: Double? = nil) {
        if let at { let gone = at - t; t = at; blinkAt = blinkAt.map { $0 + (gone > 0.2 ? gone : 0) }; lookUntil = lookUntil.map { $0 + (gone > 0.2 ? gone : 0) } }
        guard g != goal else { return }
        if let b = blinkAt, t < b { blinkAt = nil }; if g.dot == 0 { lookUntil = nil }                                                      // what has not begun is not played for a state that has gone
        if g.full == 1, goal.full == 0, g.dot == 0, g.alarm == 0, t - lastBlink > Self.blinkEvery { blinkAt = t + 0.28; lastBlink = t }     // work starts: the level is up, then one blink
        if g.dot == 1, goal.dot == 0 { lookUntil = t + 0.55 }                                                                               // something waits: a look at the dot, then at you
        goal = g; full.to = g.full; open.to = g.open; dot.to = g.dot; alarm.to = g.alarm; known.to = g.known
    }
    /// The eyes go down to what the person opened under them, and up again when it is closed.
    mutating func lookDown(_ on: Bool, atOnce: Bool = false) { if atOnce { down = One(on ? 1 : 0) } else { down.to = on ? 1 : 0 } }
    /// One blink now: hello.
    mutating func blink() { if blinkAt == nil { blinkAt = t; lastBlink = t } }
    /// Something went well: the eyes are two small arches for a moment. Not while the face asks for the person or says that something is wrong.
    mutating func gladden() { if gladAt == nil, goal.dot == 0, goal.alarm == 0, goal.open > 0 { gladAt = t } }
    static let gladSeconds = 0.85
    private var gladness: Double? { gladAt.map { g in let s = t - g; return s < 0.5 ? 1 - EyeInk.ease(s, 0, 0.1) : EyeInk.ease(s, 0.65, Self.gladSeconds) } }
    static let level = Spring(duration: 0.35, bounce: 0), flip = Spring(duration: 0.3, bounce: 0.15), glance = Spring(duration: 0.28, bounce: 0)
    /// One frame. False when nothing moves any more, so the clock can stop.
    mutating func step(_ dt: Double) -> Bool {
        t += dt
        if let b = blinkAt, t > b + EyePose.blinkSeconds { blinkAt = nil }; if let g = gladAt, t > g + Self.gladSeconds { gladAt = nil }; if let l = lookUntil, t > l { lookUntil = nil }
        look.to = lookUntil == nil ? 0 : 1
        full.step(Self.level, dt); open.step(Self.level, dt); alarm.step(Self.level, dt); known.step(Self.level, dt); dot.step(Self.flip, dt); look.step(Self.glance, dt); down.step(Self.glance, dt)
        return !(full.isStill && open.isStill && dot.isStill && alarm.isStill && known.isStill && look.isStill && down.isStill && blinkAt == nil && gladAt == nil && lookUntil == nil)
    }
    var pose: EyePose { EyePose(open: open.now * (gladness ?? 1) * (blinkAt.map { t >= $0 ? EyePose.blink(t - $0) : 1 } ?? 1), look: look.now, down: down.now, dot: dot.now, glad: gladAt == nil ? 0 : 1) }
    var filled: Double { min(max(full.now, 0), 1) }
    var alarmed: Double { min(max(alarm.now, 0), 1) }
    var sure: Double { min(max(known.now, 0), 1) }
    /// What can be told apart in the menu bar: steps of a quarter of a pixel. Two frames with the same one are the same picture.
    var steps: [Int] { let e = pose; return [Int((filled * 72).rounded()), Int((e.open * 24).rounded()), Int((e.look * 12).rounded()), Int((e.down * 6).rounded()), Int((e.dot * 16).rounded()), Int((alarmed * 24).rounded()), Int(e.glad), Int((sure * 12).rounded())] }
    /// A template, so the menu bar gives it its colour. The still pictures come from here too, so nothing jumps at the end of a move.
    @MainActor func image() -> NSImage {
        let e = pose, f = filled, a = alarmed, k = sure
        let i = NSImage(size: .init(width: 18, height: 18), flipped: true) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            let fine = abs(c.userSpaceToDeviceSpaceTransform.a) >= 1.5
            c.beginTransparencyLayer(auxiliaryInfo: nil); EyeInk.mac(e, c, full: f, alarm: a, known: k, fine: fine); c.endTransparencyLayer(); return true
        }
        i.isTemplate = true; return i
    }
}
/// How many pictures the menu bar item draws in a minute. macOS spends about 5 ms on each new one (measured on a Mac mini, 27 December 2026), so 48 are 0.4% of one core.
struct PictureBudget {
    static let most = 48, span = 60.0
    private var at: [Double] = []
    mutating func drew(_ t: Double) { at.append(t); at.removeAll { $0 < t - Self.span } }
    func allows(_ t: Double) -> Bool { at.count { $0 >= t - Self.span } < Self.most }
}
/// Plays the face in a status item. Its clock is there only while something moves, and macOS holds it when the menu bar cannot be seen.
@MainActor public final class FacePlayer: NSObject {
    private weak var button: NSButton?
    private var face: FaceMotion?, link: CADisplayLink?, isDown = false, drawn: [Int]?, budget = PictureBudget()
    /// The row of readings round the face. nil: the face stands alone.
    public var frame: ((NSImage) -> NSImage)?
    /// The row has no face in it, so nothing of it is played or drawn.
    public var isAway = false { didSet { if isAway { stop() } else if oldValue { drawn = nil; draw() } } }
    private var bare: NSImage?
    private func put(_ i: NSImage) { bare = i; if !isAway { button?.image = frame?(i) ?? i; given += 1 } }
    /// The same face with other readings round it.
    public func again() { guard let bare else { return }; button?.image = frame?(bare) ?? bare; given += 1; budget.drew(CACurrentMediaTime()) }
    /// Pictures handed to the menu bar, of any kind.
    public private(set) var given = 0
    /// Pictures drawn since the start. For the tests and the measuring run.
    public private(set) var frames = 0
    public init(_ b: NSButton) { button = b; super.init() }
    /// The picture for a state. The first one is simply there. A number or a ring takes the place of the face without a move.
    /// Work that starts and stops all the time changes the picture without a move once a minute's worth of pictures is drawn. Only a new question always moves.
    public func show(_ s: MenuBarState) {
        guard let goal = s.face else {
            // The one that is there already is not handed on again. That happens with every reading, and costs the menu bar more than anything here.
            let i = MenuBarIcons.current.image(s); if face == nil, link == nil, bare === i { return }
            stop(); face = nil; drawn = nil; put(i); return
        }
        guard var f = face, !Motion.isStill, !isAway else { stop(); face = FaceMotion(goal); face?.lookDown(isDown && !Motion.isStill, atOnce: true); draw(); return }
        guard goal != f.goal else { return }
        let now = CACurrentMediaTime()
        guard goal.dot > f.goal.dot || budget.allows(now) else { stop(); face = FaceMotion(goal); face?.lookDown(isDown, atOnce: true); draw(); return }
        f.go(goal, at: now); face = f; play()
    }
    /// The panel is open under the icon, or it has closed.
    public func lookDown(_ on: Bool) {
        guard on != isDown else { return }; isDown = on
        guard face != nil, !Motion.isStill, !isAway else { return }
        face?.lookDown(on); play()
    }
    public func blink() { guard face != nil, !Motion.isStill, !isAway else { return }; face?.blink(); play() }
    public func gladden() { guard face != nil, !Motion.isStill, !isAway else { return }; face?.gladden(); play() }
    public var isMoving: Bool { link != nil }
    private func play() {
        guard link == nil, let button else { return }
        let l = button.displayLink(target: self, selector: #selector(tick)); l.preferredFrameRateRange = .init(minimum: 30, maximum: 60, preferred: 60); l.add(to: .main, forMode: .common); link = l
    }
    @objc private func tick(_ l: CADisplayLink) { if face?.step(min(max(l.targetTimestamp - l.timestamp, 1 / 120), 1 / 20)) != true { stop(); drawn = nil }; draw() }      // the last one is always the still picture itself
    /// macOS hands every new picture on to the menu bar, which costs far more than the drawing, so a frame that looks the same is left out.
    private func draw() { guard let face, face.steps != drawn else { return }; drawn = face.steps; put(face.image()); guard !isAway else { return }; frames += 1; budget.drew(CACurrentMediaTime()) }
    private func stop() { link?.invalidate(); link = nil }
}
extension MenuBarState {
    /// The face for this state, or nil while a figure stands in its place. "!" is only for what may lose work or leave traffic open; all else that needs the person is a dot.
    var face: FaceMotion.Goal? {
        guard case .mark(let m) = drawing else { return nil }
        guard m == .attention else { return m.goal }
        if link != .live { return .silent }
        return switch action { case .vpn, .storage, .helper: .silent; default: .waits(working: here == .work || elsewhere == .work) }
    }
}
extension MenuMark {
    var goal: FaceMotion.Goal { switch self { case .working: .work; case .idle: .rest; case .attention: .waits(working: true); case .unknown: .unknown } }
}
/// Keep awake, in the panel and in Settings. One lid on one spring, so a second press half way turns it round. It moves by itself when `isOpen` changes.
struct AwakeEye: View {
    let isOpen: Bool
    /// Its colours open and shut. One goes into the other as the lid moves, never at once. nil: the colour of the words round it.
    var inks: (open: Color, shut: Color)? = nil
    @Environment(\.accessibilityReduceMotion) private var isStill
    init(isOpen: Bool, inks: (open: Color, shut: Color)? = nil) { self.isOpen = isOpen; self.inks = inks }
    var body: some View {
        if isStill { ZStack { AwakeLid(open: 1, inks: inks).opacity(isOpen ? 1 : 0); AwakeLid(open: 0, inks: inks).opacity(isOpen ? 0 : 1) }.animation(Motion.fade, value: isOpen) }
        else { AwakeLid(open: isOpen ? 1 : 0, inks: inks).animation(Motion.move, value: isOpen) }
    }
}
/// The eye with its lid at any height. One shape and no `Canvas`, see ChartShapes: it is in the panel, which most people open more often than anything else.
struct AwakeLid: View, @MainActor Animatable {
    var open: Double, inks: (open: Color, shut: Color)? = nil
    var animatableData: Double { get { open } set { open = newValue } }
    var body: some View {
        let tint: AnyShapeStyle = inks.map { AnyShapeStyle($0.shut.mix(with: $0.open, by: min(1, max(0, open)))) } ?? AnyShapeStyle(.foreground)
        AwakeLidShape(open: open).fill(tint).aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
    }
}
private struct AwakeLidShape: Shape {
    var open: Double
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height); guard side > 0 else { return Path() }
        let u = side / 18
        let eye = EyeInk.almondPath(EyePose(open: open, lashes: EyeInk.lashes(side: side, open: open)), pen: EyeInk.pen(side: side, open: open), dip: EyeInk.dip(side: side, open: open))
        return eye.applying(CGAffineTransform(translationX: rect.minX + (rect.width - side) / 2, y: rect.minY + (rect.height - side) / 2).scaledBy(x: u, y: u))
    }
}
