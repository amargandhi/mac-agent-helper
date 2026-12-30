import SwiftUI
import AppKit
import HelperCore
import struct SwiftUI.Text

/// Moment 1 of the project’s own notes: where the words are that somebody looked for. In one result at a time a soft mark comes up behind them, holds and goes.
/// The words in the row are never touched. The mark lies behind them and is taken away, so at rest the row is what it always was.
@MainActor @Observable final class FoundPlay {
    /// Lifts: comes up and swells a little. Fades: the same without the swell, for Reduce Motion. Stands: there at once, for the arrow keys.
    enum Way { case lifts, fades, stands }
    struct Mark: Equatable { let id: String, way: Way, turn: Int }
    private(set) var mark: Mark?
    @ObservationIgnored private let stage: MomentStage
    @ObservationIgnored private let quiet: @MainActor () -> Bool
    @ObservationIgnored private let watch = AnyInput()
    @ObservationIgnored private var turns = 0
    /// What the last results were for. The same results seen again are no news. In memory only: what somebody looks for is not written down.
    static var last: String?
    init(stage: MomentStage? = nil, quiet: @escaping @MainActor () -> Bool = { Motion.isQuiet }) { self.stage = stage ?? .shared; self.quiet = quiet }

    /// Results for new words: the first one plays.
    func arrived(_ p: HistoryPicture, seen: Bool) {
        let key = "\(p.isSaved) \(p.mac) \(p.hitsFor)"; guard seen, key != Self.last, let first = p.hits?.first?.id else { return }
        if play(first) { Self.last = key }
    }
    /// A click: whatever moved before has ended with it.
    func clicked(_ id: String, seen: Bool) { stage.end(); if seen { play(id) } }
    /// The arrow keys and Return get the mark and no movement.
    func stepped(to id: String?) { stage.end(); show(id, .stands) }
    func stop() { watch.end(); if mark != nil { mark = nil } }

    @discardableResult private func play(_ id: String) -> Bool {
        let lifts = stage.begin(.found, seen: true); guard lifts || quiet() else { return false }
        show(id, lifts ? .lifts : .fades); return true
    }
    private func show(_ id: String?, _ way: Way) {
        guard let id else { return stop() }
        turns += 1; mark = .init(id: id, way: way, turn: turns)
        watch.start { [weak self] in self?.stage.end(); self?.stop() }
    }
    /// The mark has gone by itself.
    func gone(_ m: Mark) { if mark == m { stop() } }
}
extension View {
    /// On the text of a result. A stack and not a background: a background is offered the size of the text, a stack what the text itself was offered, and Japanese breaks its lines by that.
    func found(_ hit: HistoryPicture.Hit, _ words: String, _ play: FoundPlay, _ provider: Provider?) -> some View { ZStack(alignment: .topLeading) { FoundPlace(hit: hit, words: words, play: play, provider: provider); self } }
}
/// Nothing at all in every row but one. Only this is asked when the mark goes somewhere else, not the row.
private struct FoundPlace: View {
    let hit: HistoryPicture.Hit, words: String, play: FoundPlay, provider: Provider?
    var body: some View {
        if let m = play.mark, m.id == hit.id { FoundWords(text: FoundText.marked(hit.text, words), colour: provider.map { ProviderInk.color($0) } ?? .accentColor, way: m.way) { play.gone(m) }.id(m.turn).transition(.identity) }
    }
}
struct FoundWords: View {
    let text: AttributedString, colour: Color, way: FoundPlay.Way, gone: () -> Void
    @State private var isLeaving = false
    var body: some View {
        Self.copy(text)
            .overlayPreferenceValue(Text.LayoutKey.self) { all in GeometryReader { g in if let l = all.first { let at = g[l.origin]; FoundInk(places: FoundPlaces.of(l.layout).map { $0.offsetBy(dx: at.x, dy: at.y) }, colour: colour, way: way, isLeaving: isLeaving) } } }
            .allowsHitTesting(false).accessibilityHidden(true)
            .task { do { try await Task.sleep(for: .seconds(way == .lifts ? 1.1 : way == .fades ? 1.15 : 1)); isLeaving = true; try await Task.sleep(for: .seconds(FoundView.leaves)); gone() } catch {} }
    }
    /// The row's text again, unseen, to find the places. It must be offered the same width as the row's own.
    static func copy(_ a: AttributedString) -> some View { pieces(a).font(.system(size: 13)).lineLimit(3).fixedSize(horizontal: false, vertical: true).hidden() }
    /// The same letters in the same places, and those in bold say that they are found. An `AttributedString` cannot carry that.
    static func pieces(_ a: AttributedString) -> Text {
        var all = LocalizedStringKey.StringInterpolation(literalCapacity: 0, interpolationCount: 8)
        for r in a.runs { let t = Text(AttributedString(a[r.range])); all.appendInterpolation(r.font == nil ? t : t.customAttribute(FoundMark())) }
        return Text(LocalizedStringKey(stringInterpolation: all))
    }
}
struct FoundMark: TextAttribute {}
enum FoundPlaces {
    /// One place for each found word, and one in each line where a word breaks. Letters of two fonts in one word are one place, and so are two found words with only a space between them.
    static func of(_ layout: Text.Layout) -> [CGRect] {
        var out: [CGRect] = []
        for line in layout {
            var last: CGRect?
            for run in line where run[FoundMark.self] != nil {
                let r = run.typographicBounds.rect
                if let l = last, r.minX - l.maxX < 5, l.minX <= r.minX { last = l.union(r) } else { if let last { out.append(last) }; last = r }
            }
            if let last { out.append(last) }
        }
        return out.map { $0.insetBy(dx: -2, dy: -1) }
    }
}
/// Only the marks. The words themselves are drawn by the row, in front of them.
/// Not a `TextRenderer`: the room that one needs for a mark at the edge makes the lines longer, and then they break elsewhere. And not a `Shape`: our app would draw each picture of it.
private struct FoundInk: NSViewRepresentable {
    let places: [CGRect], colour: Color, way: FoundPlay.Way, isLeaving: Bool
    func makeNSView(context: Context) -> FoundView { FoundView(way) }
    func updateNSView(_ v: FoundView, context: Context) { v.put(places, NSColor(colour)); if isLeaving { v.leave() } }
}
/// One layer for each mark. The movement is told to Core Animation once, so between its first and its last picture our app has nothing to do.
@MainActor final class FoundView: NSView {
    static let strength: Float = 0.28, leaves = 0.3
    private let all = CALayer(), way: FoundPlay.Way
    private var places: [CGRect] = [], hasLeft = false
    /// Some mark still changes, for the tests. By the time of each movement: Core Animation leaves the name of a finished one there until something else in the app changes.
    var isMoving: Bool { ([all] + (all.sublayers ?? [])).contains { l in
        (l.animationKeys() ?? []).compactMap(l.animation).contains { $0.beginTime == 0 || $0.beginTime + $0.duration > l.convertTime(CACurrentMediaTime(), from: nil) }      // 0: it has not begun yet
    } }
    init(_ way: FoundPlay.Way) {
        self.way = way; super.init(frame: .zero); wantsLayer = true; layer?.addSublayer(all)
        all.opacity = Self.strength; all.allowsGroupOpacity = true      // where two marks touch, it is not darker
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    func put(_ p: [CGRect], _ colour: NSColor) {
        guard p != places, !hasLeft else { return }; let isFirst = places.isEmpty; places = p
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        var ink = colour.cgColor; effectiveAppearance.performAsCurrentDrawingAppearance { ink = colour.cgColor }
        all.sublayers = p.map { r in let l = CALayer(); l.frame = r; l.cornerRadius = 4; l.cornerCurve = .continuous; l.backgroundColor = ink; return l }
        guard isFirst, way != .stands else { return }
        let now = all.convertTime(CACurrentMediaTime(), from: nil), wait = way == .lifts ? 0.1 : 0
        all.add(Self.ease("opacity", from: 0, to: Self.strength, at: now + wait, for: way == .lifts ? 0.1 : 0.15), forKey: "in")
        if way == .lifts { for l in all.sublayers ?? [] {
            // It swells by the same few points at each side, however long the word is, so it never lies over its neighbours.
            let small = l.bounds.insetBy(dx: 1, dy: 0.8), large = l.bounds.insetBy(dx: -2.2, dy: -1.7)
            l.add(Self.ease("bounds", from: small, to: large, at: now + wait, for: 0.1), forKey: "up")
            let back = CASpringAnimation(perceptualDuration: 0.3, bounce: 0.15); back.keyPath = "bounds"; back.fromValue = large; back.toValue = l.bounds; back.beginTime = now + wait + 0.1; back.duration = 0.4; l.add(back, forKey: "down")
        } }
    }
    func leave() {
        guard !hasLeft else { return }; hasLeft = true
        let a = CABasicAnimation(keyPath: "opacity"); a.fromValue = Self.strength; a.toValue = 0; a.duration = Self.leaves; a.timingFunction = .init(name: .easeInEaseOut); a.fillMode = .backwards      // or the first picture would show the end
        CATransaction.begin(); CATransaction.setDisableActions(true); all.opacity = 0; CATransaction.commit(); all.add(a, forKey: "out")
    }
    private static func ease(_ key: String, from: Any, to: Any, at: Double, for seconds: Double) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: key); a.fromValue = from; a.toValue = to; a.beginTime = at; a.duration = seconds; a.fillMode = .backwards; a.timingFunction = .init(name: .easeOut); return a
    }
}
/// A click, a key or a scroll anywhere in the app, for as long as a moment lasts and no longer. It only looks: every event goes where it was meant to go.
@MainActor final class AnyInput {
    private var monitor: Any?
    var isWatching: Bool { monitor != nil }
    func start(_ happened: @escaping @MainActor () -> Void) {
        end(); monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]) { e in
            MainActor.assumeIsolated { if Self.counts(e) { happened() } }; return e
        }
    }
    func end() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
    /// Two fingers that only rest on the trackpad, or a scroll that still runs out, are no wish of the person now.
    static func counts(_ e: NSEvent) -> Bool { e.type != .scrollWheel || e.momentumPhase.isEmpty && (e.scrollingDeltaX != 0 || e.scrollingDeltaY != 0) }
}
