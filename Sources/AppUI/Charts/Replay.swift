import AppKit
import QuartzCore
import SwiftUI

/// What a replay runs through, in shares of the plot: from the first reading to the last. A mark is a moment that has true figures.
struct ReplayTrack: Equatable {
    /// `at`: when the figures are said. `x`: the place on the plot they are read at.
    /// `isReading`: false for a moment without one, where only the time goes on.
    struct Mark: Equatable { var at: Double, x: Double, isReading = true }
    let from: Double, to: Double, marks: [Mark]
    /// Lines: a reading is said once the head of the line has reached it, never before. Fewer than three are no course.
    /// `fills`: through a long silence the time is still said, so nobody takes the last reading for the present one of that moment.
    init?(stops: [Double], to end: Double = 1, fills: Bool = false, shortHistory: Bool = false) {
        let s = Set(stops.filter { $0.isFinite && $0 <= end + 1e-6 }).sorted(); guard s.count >= (shortHistory ? 2 : 3), let a = s.first, let z = s.last, z - a > (shortHistory ? 0 : 0.02) else { return nil }
        from = a; to = z; let kept = Self.thin(s.map { .init(at: $0, x: $0) }, z - a), step = (z - a) / 48; var all = [kept[0]]
        for m in kept.dropFirst() {
            if fills { let from = all[all.count - 1].at, n = Int((m.at - from) / step - 1e-9); if n > 0 { for i in 1...n { let x = from + (m.at - from) * Double(i) / Double(n + 1); all.append(.init(at: x, x: x, isReading: false)) } } }
            all.append(m)
        }
        marks = all
    }
    /// Columns: each grows in its own stretch of time, and its figure is said when it is whole. `now`: how many of them there are so far.
    init?(columns n: Int, now: Int? = nil) {
        let k = min(n, now ?? n); guard k >= 3 else { return nil }
        from = 0; to = Double(k) / Double(n); marks = (0..<k).map { .init(at: Double($0 + 1) / Double(n), x: (Double($0) + 0.5) / Double(n)) }
    }
    /// Whatever the period, so that a day and a quarter are both watched to the end.
    var seconds: Double { Self.seconds(marks.count { $0.isReading }) }
    private static func seconds(_ n: Int) -> Double { n <= 8 ? 5 : n <= 40 ? 7 : 8 }
    /// Nobody reads more than twelve figures a second. Those in between are left out of the figures, never out of the line.
    private static func thin(_ m: [Mark], _ length: Double) -> [Mark] {
        let gap = length / (seconds(m.count) * 12); guard m.count > 40 else { return m }
        var out = [m[0]]; for q in m.dropFirst().dropLast() where q.at - out[out.count - 1].at >= gap && m[m.count - 1].at - q.at >= gap / 2 { out.append(q) }; return out + [m[m.count - 1]]
    }
    /// The last reading at a moment. Before the first one it is the first.
    func mark(at x: Double) -> Int { max(0, (marks.firstIndex { $0.at > x + 1e-9 } ?? marks.count) - 1) }
}

/// Runs a graph again from its start to now, at an even pace by the clock of its data. One for each graph, held by its `ChartCursor`, and only one plays at a time.
/// It holds the time and nothing else: what moves is drawn by Core Animation (`ReplayStage`), and the figures hear of it only when there is a new one to say.
@MainActor @Observable final class Replay {
    enum Phase { case off, playing, paused }
    private(set) var phase = Phase.off
    private(set) var loops = false
    /// The place whose figures are shown. nil when nothing plays: then everything is as it is now.
    private(set) var at: Double?
    /// What could be played. nil: too few readings, so there is no icon.
    var track: ReplayTrack?
    /// The chart it came from. One that goes takes its own with it, never that of the chart that came in its place.
    @ObservationIgnored var owner: UUID?
    var isOn: Bool { phase != .off }

    @ObservationIgnored private(set) var running: ReplayTrack?         // as it was at the start, whatever comes in meanwhile
    @ObservationIgnored private var base = 0.0                          // seconds of the replay
    @ObservationIgnored private var since = 0.0                         // when the clock showed them
    @ObservationIgnored private var wake: Task<Void, Never>?
    @ObservationIgnored private var lastClick: Double?
    @ObservationIgnored private var wasPlaying = false
    @ObservationIgnored private var isCovered = false
    @ObservationIgnored private(set) var isStill = false
    @ObservationIgnored weak var stage: ReplayStage?
    /// How often it has begun, so that what an earlier one left behind does not end this one.
    @ObservationIgnored private(set) var turn = 0
    @ObservationIgnored var changed: () -> Void = {}                    // a replay begins or ends
    @ObservationIgnored var clock: () -> Double = CACurrentMediaTime
    static private(set) weak var current: Replay?
    /// How long a loop rests on the present before it starts again.
    static let rest = 1.2

    var seconds: Double { running?.seconds ?? 1 }
    /// Seconds since the start. In a loop's rest it is more than the length.
    var elapsed: Double { phase == .playing ? base + max(0, clock() - since) : base }
    /// The place of the head, as a share of the plot.
    var share: Double { guard let t = running else { return 1 }; return t.from + (t.to - t.from) * min(1, elapsed / t.seconds) }

    // MARK: The words under the plot

    /// Where a word under the plot stands, in points from the plot's left edge.
    struct Span: Hashable { var from: CGFloat, to: CGFloat }
    /// Those the pill with the time is at now. They fade, so that two words never run into each other.
    private(set) var hidden: Set<Span> = []
    @ObservationIgnored private var spans: Set<Span> = []
    @ObservationIgnored private var pill: (half: CGFloat, width: CGFloat, behind: Double)?
    static let gap: CGFloat = 6
    func stands(_ s: Span, not old: Span? = nil) { guard isOn else { return }; if let old { spans.remove(old) }; spans.insert(s); look(); if phase == .playing { schedule() } }
    /// `behind`: how far under columns it stands behind the head, as a share of the plot.
    func pill(half: CGFloat, width: CGFloat, behind: Double = 0) { guard isOn else { return }; pill = (half, width, behind); look(); if phase == .playing { schedule() } }
    /// Where the middle of the pill is: under the head, and never outside the plot.
    static func middle(_ x: Double, half k: CGFloat, width w: CGFloat) -> CGFloat { w < 2 * k ? w / 2 : min(w - k, max(k, x * w)) }
    /// The part of the way on which the pill is nearer to a word than `gap`. nil: never.
    static func over(_ s: Span, half k: CGFloat, width w: CGFloat, behind d: Double = 0) -> ClosedRange<Double>? {
        let a = s.from - gap - k, b = s.to + gap + k, first = middle(-d, half: k, width: w), last = middle(1 - d, half: k, width: w)
        guard w > 0, b > first, a < last else { return nil }; return (a < first ? 0 : a / w + d)...(b > last ? 1 : max(a < first ? 0 : a / w + d, b / w + d))
    }
    /// While it plays a word is gone when the pill comes, so it begins to go a moment before.
    private var ways: [(span: Span, way: ClosedRange<Double>)] {
        guard let p = pill, let t = running else { return [] }; let lead = phase == .playing ? 0.15 / t.seconds * (t.to - t.from) : 0
        return spans.compactMap { s in Self.over(s, half: p.half, width: p.width, behind: p.behind).map { (s, max(0, $0.lowerBound - lead)...$0.upperBound) } }
    }
    private func look() { let x = share, now = Set(ways.filter { $0.way.contains(x + 1e-6) }.map(\.span)); if hidden != now { hidden = now } }

    // MARK: What the person does

    /// `still`: with Reduce Motion nothing moves by itself. It stands at the start and is moved by hand or by key.
    func begin(still: Bool? = nil) {
        guard !isOn, let track else { return }
        if let c = Self.current, c !== self { c.stop() }
        Self.current = self; turn += 1; running = track; base = 0; since = clock(); loops = false; lastClick = nil; isCovered = false; isStill = still ?? Motion.isStill
        phase = isStill ? .paused : .playing; changed(); publish(); schedule()
    }
    /// Back to now.
    func stop() {
        guard isOn else { return }
        wake?.cancel(); wake = nil; phase = .off; at = nil; loops = false; running = nil; hidden = []; spans = []; pill = nil; if Self.current === self { Self.current = nil }; changed()
    }
    func pause() { guard phase == .playing else { return }; base = min(seconds, elapsed); phase = .paused; wake?.cancel(); publish(); stage?.moved() }
    /// From the end it starts again.
    func resume() { guard phase == .paused, !isStill else { return }; if base >= seconds - 1e-6 { base = 0 }; since = clock(); phase = .playing; publish(); schedule(); stage?.moved() }
    func toggle() { if isStill { step(1) } else if phase == .playing { pause() } else { resume() } }
    func toggleLoop() { guard isOn, !isStill else { return }; loops.toggle(); if phase == .playing { schedule() } }
    /// The first click acts at once. A second one soon after takes it back and changes the loop, so nobody waits to learn which it was.
    func click(at t: Double) {
        let isSecond = lastClick.map { t - $0 >= 0 && t - $0 <= NSEvent.doubleClickInterval } ?? false; lastClick = isSecond ? nil : t
        toggle(); if isSecond { toggleLoop() }
    }
    func drag(to x: Double, begins: Bool = false) { if begins { wasPlaying = phase == .playing; pause() }; seek(x) }
    /// Let go: on it goes if it was going. Drawn to the end, it is the present again.
    func drop() { guard isOn else { return }; if wasPlaying { if base >= seconds - 1e-6, !loops { stop() } else { resume() } }; wasPlaying = false }
    func seek(_ x: Double) {
        guard isOn, let t = running else { return }
        base = min(1, max(0, (x - t.from) / (t.to - t.from))) * t.seconds; since = clock(); publish(); if phase == .playing { schedule() }; stage?.moved()
    }
    /// From figure to figure. It pauses, as someone who steps wants to look.
    func step(_ n: Int) {
        guard isOn, let t = running else { return }; pause()
        let x = share, stops = t.marks.filter(\.isReading).map(\.at)
        seek((n < 0 ? stops.last { $0 < x - 1e-6 } : stops.first { $0 > x + 1e-6 }) ?? (n < 0 ? t.from : t.to))
    }
    enum Key { case toggle, forward, back, first, last, loop, end }
    func press(_ k: Key) { switch k { case .toggle: toggle(); case .forward: step(1); case .back: step(-1); case .first: pause(); seek(0); case .last: pause(); seek(1); case .loop: toggleLoop(); case .end: stop() } }
    /// Nobody can see it: it waits, and goes on when it is seen again. `isFilmed`: the drawing mode films windows beside the screen.
    static var isFilmed = false
    func cover(_ on: Bool) { if on, !Self.isFilmed, phase == .playing { isCovered = true; pause() } else if !on, isCovered { isCovered = false; resume() } }

    // MARK: Time

    private func publish() {
        guard let t = running else { return }; let x = t.marks[t.mark(at: share)].x
        if at != x { at = x; stage?.said() }; look()
    }
    /// Sleeps until there is something new to say. Between two figures the app does nothing at all.
    private func schedule() {
        wake?.cancel(); guard phase == .playing else { return }
        wake = Task { [weak self] in
            while let wait = self?.untilNext, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(wait), tolerance: .milliseconds(2)); guard !Task.isCancelled else { return }
                self?.tick()
            }
        }
    }
    private var untilNext: Double? {
        guard phase == .playing, let t = running else { return nil }; let e = elapsed
        if e >= t.seconds { return loops ? max(0.004, t.seconds + Self.rest - e) : 0.004 }
        let i = t.mark(at: share) + 1, next = i < t.marks.count ? (t.marks[i].at - t.from) / (t.to - t.from) * t.seconds : t.seconds
        // Or a word under the plot goes or comes back.
        let x = share, length = t.to - t.from; var word = t.seconds
        for w in ways { for edge in [w.way.lowerBound, w.way.upperBound] where edge > x + 1e-6 { word = min(word, (edge + 2e-6 - t.from) / length * t.seconds) } }
        return max(0.004, min(next, word, t.seconds) - e)
    }
    func tick() {
        guard phase == .playing else { return }; let e = elapsed; publish(); guard e >= seconds else { return }
        if !loops { stop() } else if e >= seconds + Self.rest - 1e-6 { base = 0; since = clock(); publish(); stage?.moved() }
    }
}

/// The panel gives its keys to its rows. While a replay runs in it, those that move through time are the replay's.
@MainActor public enum ReplayKeys {
    public static func takes(_ m: PanelKeys.Meaning?, in window: NSWindow) -> Bool {
        guard let r = Replay.current, r.isOn, r.stage?.window === window else { return false }
        switch m { case .close: r.press(.end); case .press(.activate): r.press(.toggle); case .press(.right): r.press(.forward); case .press(.left): r.press(.back); default: return false }
        return true
    }
}

/// A word under a plot that makes way for the pill of a replay.
private struct ClearsHead: ViewModifier {
    let replay: Replay?
    @State private var span: Replay.Span?
    func body(content: Content) -> some View {
        content.opacity(span.map { replay?.hidden.contains($0) ?? false } ?? false ? 0 : 1).animation(Motion.fade, value: span.map { replay?.hidden.contains($0) ?? false } ?? false)
            .onGeometryChange(for: Replay.Span.self) { let f = $0.frame(in: .named(HeadRoom.name)); return .init(from: f.minX, to: f.maxX) } action: { let old = span; span = $0; replay?.stands($0, not: old) }
            .onChange(of: replay?.isOn) { if let span { replay?.stands(span) } }
    }
}
enum HeadRoom { static let name = "headRoom" }
extension View {
    /// On the word itself, inside `headRoom()`.
    func clearsHead(_ c: ChartCursor?) -> some View { modifier(ClearsHead(replay: c?.replay)) }
    /// On the row of words that is exactly as wide as the plot over it.
    func headRoom() -> some View { coordinateSpace(.named(HeadRoom.name)) }
}
