import AppKit
import QuartzCore
import SwiftUI

/// One line's end, that rides along it: the readings the line is drawn from, in shares of the plot, and its colour.
struct ReplayHead: Equatable {
    var runs: [[UnitPoint2]], colour: Color, isSmooth = true
    /// A running total stands where it ended. A line that stopped being read has no end after its last reading.
    var stays = true
    struct Course { let head: ReplayHead, slopes: [[Double]]
        func y(at x: Double) -> Double? {
            guard let i = head.runs.lastIndex(where: { ($0.first?.x ?? 2) <= x + 1e-9 }), let end = head.runs[i].last else { return nil }; let p = head.runs[i]
            if x > end.x + 1e-9 { return head.stays ? end.y : nil }
            if head.isSmooth { return Mono.value(p, slopes[i], at: x) }
            var lo = 0, hi = p.count - 1; while hi - lo > 1 { let k = (lo + hi) / 2; if p[k].x <= x { lo = k } else { hi = k } }
            let w = p[hi].x - p[lo].x; return w > 0 ? p[lo].y + (p[hi].y - p[lo].y) * min(1, max(0, (x - p[lo].x) / w)) : p[hi].y
        }
    }
    var course: Course { .init(head: self, slopes: isSmooth ? runs.map(Mono.tangents) : []) }
}
/// How a graph comes back: a line is uncovered up to its head, and columns grow one after the other.
enum ReplayWay: Equatable { case sweep, rise(Int) }

/// The one way a graph is replayed. Around the marks that belong to time, and only those: the axes stay where they are.
/// At rest it is its content and nothing else. While a replay runs, the same content is shown through a mask that Core Animation moves, so the app draws no frames.
struct ReplayPlot<Content: View>: View {
    let cursor: ChartCursor; var way = ReplayWay.sweep, heads: () -> [ReplayHead] = { [] }
    /// What the moment is called under the head. Without it nothing is written there: a figure close by says it.
    var label: ((Double) -> String)?
    @ViewBuilder let content: () -> Content
    var body: some View {
        if cursor.replay.isOn { Stage(replay: cursor.replay, way: way, heads: heads, label: label, content: content) } else { content() }
    }
    private struct Stage: NSViewRepresentable {
        let replay: Replay, way: ReplayWay, heads: () -> [ReplayHead], label: ((Double) -> String)?, content: () -> Content
        func makeNSView(context: Context) -> ReplayStage {
            // Made once at the start, so whatever comes in meanwhile changes nothing here.
            ReplayStage(replay, way, heads(), label, AnyView(content().frame(maxWidth: .infinity, maxHeight: .infinity).environment(\.self, context.environment)))
        }
        func updateNSView(_ v: ReplayStage, context: Context) {}
    }
}
/// While a replay runs, what stands around the graph stays as it was at its start too. New readings are there again when it ends.
struct Held<Value, Content: View>: View {
    let cursor: ChartCursor, value: Value; @ViewBuilder let content: (Value) -> Content
    @State private var kept: Value?
    var body: some View { let isOn = cursor.replay.isOn; content(isOn ? kept ?? value : value).onChange(of: isOn) { kept = $1 ? value : nil } }
}

@MainActor final class ReplayStage: NSView {
    private let replay: Replay, way: ReplayWay, courses: [ReplayHead.Course], label: ((Double) -> String)?, colours: [Color]
    private let clip = NSView(), host: NSHostingView<AnyView>
    private let cover = CALayer(), over = CALayer(), line = CALayer(), chip = CALayer(), pill = CALayer(), words = CATextLayer()
    private var bars: [CALayer] = [], dots: [CAShapeLayer] = [], drawn = CGSize.zero, seen: NSObjectProtocol?
    private static let edge: CGFloat = 8, tall: CGFloat = 18

    init(_ replay: Replay, _ way: ReplayWay, _ heads: [ReplayHead], _ label: ((Double) -> String)?, _ content: AnyView) {
        self.replay = replay; self.way = way; courses = heads.map(\.course); colours = heads.map(\.colour); self.label = label; host = NSHostingView(rootView: content)
        super.init(frame: .zero)
        wantsLayer = true; clip.wantsLayer = true; host.sizingOptions = []; host.safeAreaRegions = []; clip.addSubview(host); addSubview(clip); setAccessibilityElement(false)
        if case .rise(let n) = way { bars = (0..<n).map { _ in let b = CALayer(); b.anchorPoint = .zero; b.backgroundColor = .black; cover.addSublayer(b); return b }; clip.layer?.mask = cover }
        // A line is cut off at its head by the edge of its view. A mask would do the same, but the screen would have to be put together twice in each frame.
        else { clip.clipsToBounds = true; clip.autoresizesSubviews = false }
        dots = colours.map { _ in let d = CAShapeLayer(); d.path = CGPath(ellipseIn: .init(x: -4.5, y: -4.5, width: 9, height: 9), transform: nil); d.lineWidth = 2; return d }
        over.zPosition = 1; line.anchorPoint = .init(x: 0.5, y: 0); chip.cornerRadius = Self.tall / 2; pill.cornerRadius = Self.tall / 2 - 1; chip.addSublayer(pill); words.alignmentMode = .center; words.isWrapped = false; words.actions = ["contents": NSNull()]; chip.addSublayer(words)
        for l in [line] + dots.reversed() + [chip] { over.addSublayer(l) }; layer?.addSublayer(over); line.isHidden = way != .sweep; chip.isHidden = label == nil
        replay.stage = self
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    /// The graph's own input lies over it and hears everything.
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    // MARK: Being seen

    override func viewWillMove(toWindow w: NSWindow?) {
        super.viewWillMove(toWindow: w); if let seen { NotificationCenter.default.removeObserver(seen) }; seen = nil; guard let w else { return }
        seen = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.looked() } }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow(); guard window == nil else { colour(); return }
        let turn = replay.turn      // the next one may have begun by then, and its own stage is not there yet
        DispatchQueue.main.async { [weak self] in guard let self, window == nil, replay.stage === self, replay.turn == turn else { return }; replay.stop() }
    }
    /// A closed window or menu ends it. One that is only covered makes it wait.
    private func looked() { guard let w = window, replay.stage === self else { return }; if !w.isVisible || w.isMiniaturized { replay.stop() } else { replay.cover(!w.occlusionState.contains(.visible)) } }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); colour() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); words.contentsScale = window?.backingScaleFactor ?? 2; dots.forEach { $0.contentsScale = words.contentsScale } }

    // MARK: Drawing

    private func colour() {
        still { effectiveAppearance.performAsCurrentDrawingAppearance {
            for (d, c) in zip(dots, colours) { d.fillColor = NSColor(c).cgColor; d.strokeColor = NSColor(Look.ground).cgColor }
            line.backgroundColor = NSColor(ChartInk.aim).withAlphaComponent(0.55).cgColor; chip.backgroundColor = NSColor(Look.ground).cgColor; pill.backgroundColor = NSColor.labelColor.blended(withFraction: 0.12, of: NSColor(Look.ground))?.cgColor; ink = NSColor(Look.ground)
        } }
        said()
    }
    private var ink = NSColor.white
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    private func still(_ change: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); change(); CATransaction.commit() }
    override func layout() {
        super.layout(); guard bounds.size != drawn, bounds.width > 1 else { return }; drawn = bounds.size; let w = bounds.width, h = bounds.height, e = Self.edge
        still {
            if bars.isEmpty { clip.frame = bounds.insetBy(dx: -e, dy: -e); host.frame = .init(x: e, y: e, width: w, height: h) } else { clip.frame = bounds; host.frame = clip.bounds }; over.frame = bounds; line.bounds = .init(x: 0, y: 0, width: 1, height: h)
            if !bars.isEmpty { cover.frame = bounds; let n = CGFloat(bars.count); for (i, b) in bars.enumerated() { b.bounds = .init(x: 0, y: 0, width: w / n + 0.5, height: h + e); b.position = .init(x: CGFloat(i) * w / n, y: 0) } }
            // As wide as its longest words, so it does not shake while the time runs.
            let t = replay.running, some = t.map { t in t.marks.enumerated().filter { $0.offset % max(1, t.marks.count / 40) == 0 }.compactMap { label?($0.element.x) } } ?? []
            chip.bounds = .init(x: 0, y: 0, width: (some.map { ($0 as NSString).size(withAttributes: [.font: Self.font]).width }.max() ?? 40).rounded(.up) + 22, height: Self.tall)
            // A rim of the ground, so what it passes over never touches it.
            pill.frame = chip.bounds.insetBy(dx: 3, dy: 1); words.frame = chip.bounds.insetBy(dx: 0, dy: 2)
        }
        said(); moved()
        // The words below learn how wide it is once this layout is over.
        if label != nil { DispatchQueue.main.async { [weak self] in guard let self, replay.stage === self else { return }; replay.pill(half: chip.bounds.width / 2, width: drawn.width, behind: behind) } }
    }
    /// The moment, written by the head.
    func said() { guard let at = replay.at, let label else { return }; still { words.string = NSAttributedString(string: label(at), attributes: [.font: Self.font, .foregroundColor: ink]) } }

    private func spot(_ c: ReplayHead.Course, _ x: Double) -> CGPoint { .init(x: x * drawn.width, y: (c.y(at: x) ?? 0) * drawn.height) }
    /// Under columns the moment stands in the middle of the last whole one, whose figures are said, and is under the next when that one is whole.
    private var behind: Double { bars.isEmpty ? 0 : 0.5 / Double(bars.count) }
    private func chipX(_ x: Double) -> CGFloat { Replay.middle(x - behind, half: chip.bounds.width / 2, width: drawn.width) }
    private func high(_ i: Int, _ x: Double) -> CGFloat { min(1, max(0.0001, x * Double(bars.count) - Double(i))) }
    /// Puts everything where the replay is, and, while it plays, hands the whole rest of the way to Core Animation in one go.
    func moved() {
        guard drawn.width > 1, let t = replay.running else { return }; let x = replay.share, w = drawn.width, e = Self.edge, left = replay.seconds - replay.elapsed, all = [clip.layer!, line, chip] + bars + dots
        still {
            all.forEach { $0.removeAllAnimations() }
            let runs = replay.phase == .playing && left > 0.01, x1 = runs ? t.to : x
            if bars.isEmpty { clip.setFrameSize(.init(width: e + x1 * w, height: drawn.height + 2 * e)) }; for (i, b) in bars.enumerated() { b.transform = CATransform3DMakeScale(1, high(i, x1), 1) }
            line.position = .init(x: x1 * w, y: 0); chip.position = .init(x: chipX(x1), y: -14)
            for (d, c) in zip(dots, courses) { d.position = spot(c, x1); d.opacity = c.y(at: x1) == nil ? 0 : 1 }
            guard runs else { return }
            // The same even pace for everything: the clock of the data.
            func go(_ l: CALayer, _ key: String, _ places: [(at: Double, value: Any)]) {
                let a = CAKeyframeAnimation(keyPath: key); a.keyTimes = places.map { .init(value: $0.at) }; a.values = places.map(\.value); a.duration = left; a.calculationMode = .linear
                a.preferredFrameRateRange = .init(minimum: 60, maximum: 120, preferred: 120); l.add(a, forKey: key)
            }
            func when(_ q: Double) -> Double { min(1, max(0, (q - x) / (t.to - x))) }
            if bars.isEmpty { go(clip.layer!, "bounds.size.width", [x, t.to].map { (when($0), e + $0 * w) }) }
            for (i, b) in bars.enumerated() where high(i, x) < high(i, t.to) { let a = Double(i) / Double(bars.count), z = Double(i + 1) / Double(bars.count); go(b, "transform.scale.y", [(0, high(i, x)), (when(a), high(i, x)), (when(z), high(i, t.to)), (1, high(i, t.to))]) }
            go(line, "position.x", [x, t.to].map { (when($0), $0 * w) })
            let k = chip.bounds.width / 2 / w; go(chip, "position.x", ([x] + [k + behind, 1 - k + behind].filter { $0 > x && $0 < t.to }.sorted() + [t.to]).map { (when($0), chipX($0)) })
            let n = max(2, Int((t.to - x) * w / 3)), places = (0...n).map { x + (t.to - x) * Double($0) / Double(n) }
            for (d, c) in zip(dots, courses) {
                go(d, "position", places.map { (when($0), NSValue(point: spot(c, $0))) })
                let is_ = places.map { c.y(at: $0) != nil }; if is_.contains(false) { go(d, "opacity", zip(places, is_).map { (when($0), $1 ? 1 : 0) }) }
            }
        }
    }
    /// Where the head is put, in points.
    var lineX: CGFloat? { drawn.width > 1 ? line.position.x : nil }
    /// Where the head is drawn at this moment, as a share of the plot. For the measuring run.
    var shownShare: Double? { drawn.width > 1 ? (line.presentation()?.position.x).map { $0 / drawn.width } : nil }
}

enum ReplayWords { static let play = say("Replay.play"), loop = say("Replay.loop"), help = say("Replay.help"), now = say("Dash.backToNow"), pause = say("Dash.pause"), resume = say("Dash.resume") }

/// The icon of a graph: quiet, and always there, so that it is found. While a replay runs it says so in words, and leads back to now.
struct ReplayButton: View {
    let cursor: ChartCursor
    /// Which graph, for VoiceOver, where a page has more than one.
    var of = ""
    var body: some View {
        let r = cursor.replay
        if r.isOn || r.track != nil {
            HStack(spacing: 6) {
                if r.isOn {
                    HStack(spacing: 5) {
                        if r.loops { Image(systemName: Symbols.loop).font(.system(size: 10, weight: .semibold)).accessibilityLabel(ReplayWords.loop) }
                        if r.phase == .paused { Image(systemName: Symbols.held).font(.system(size: 9)).accessibilityLabel(ReplayWords.pause) }
                        Text(ReplayWords.play).font(ChartType.small.weight(.medium))
                    }.foregroundStyle(.primary)
                }
                IconButton(r.isOn ? ReplayWords.now : ReplayWords.play, symbol: r.isOn ? Symbols.toNow : Symbols.replay) { if r.isOn { r.stop() } else { r.begin() } }
                    .accessibilityLabel(PanelWords.join([r.isOn ? ReplayWords.now : ReplayWords.play, of]))
            }
            .fixedSize()
        }
    }
}
