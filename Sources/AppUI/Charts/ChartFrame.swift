import SwiftUI

/// The small sign before an answer. A form and a word, never a colour alone, and never a bare tick or cross: they mean different things in different countries.
enum Sign: Hashable { case none, allUsed, useBy, unknown, fault
    var symbol: String? { switch self { case .none: nil; case .allUsed: "circle.fill"; case .useBy: "hourglass"; case .unknown: "questionmark.circle"; case .fault: "exclamationmark.triangle.fill" } }
}
/// What a chart found, in words made from the same values as its marks. The same sentence is on screen, in VoiceOver, in the sound graph and in MacAgentHelper.
struct Finding: Equatable {
    var title: String               // answers the question by itself, with a number
    var under: String               // the measure, its unit and the period
    var sign = Sign.none, hue = Hue.plain
    var advice: String?             // a fact that helps with the next step, when there is one
    var button: String?             // the one thing to press
    var spoken: String { ([title, under] + [advice].compactMap(\.self)).joined(separator: ["zh", "ja"].contains(String(Language.current.code.prefix(2))) ? "。" : ". ").replacingOccurrences(of: "..", with: ".") }
}
/// Where somebody is looking, and a second place when they compare two times.
@MainActor @Observable final class ChartCursor {
    var preview: Double?
    var pinned: Double?
    var anchor: Double?
    /// The moment that is shown: where a replay is, else where somebody points. Figures and words follow this.
    var at: Double? { replay.isOn ? replay.at : pinned ?? preview }
    /// Where somebody points. The hairline and the dots a chart draws itself follow this: a replay brings its own.
    var pointed: Double? { replay.isOn ? nil : pinned ?? preview }
    let replay = Replay()
    var range: ClosedRange<Double>? { guard let a = anchor, let b = pinned, a != b else { return nil }; return min(a, b)...max(a, b) }
    init(at: Double? = nil, from: Double? = nil) { pinned = at; anchor = from; replay.changed = { [weak self] in self?.clear(); self?.preview = nil } }
    func clear() { pinned = nil; anchor = nil }
    /// `keeps`: Shift is down, so the first place stays and the two are compared.
    func step(_ n: Int, _ stops: [Double], keeps: Bool = false) {
        guard !stops.isEmpty else { return }
        guard let x = at else { pinned = stops[n < 0 ? stops.count - 1 : 0]; return }
        if keeps { if anchor == nil { anchor = x } } else { anchor = nil }
        let here = stops.lastIndex { $0 <= x + 1e-9 } ?? 0; pinned = stops[min(stops.count - 1, max(0, here + n))]
    }
}
/// One way to inspect every chart. Point to read, click to keep, drag to compare. Arrows step, Shift and an arrow compares, Option and an arrow goes by the axis mark, Escape lets go.
/// Right to left, time runs to the left, so the left arrow goes forward.
struct ChartInput: ViewModifier {
    let cursor: ChartCursor, stops: [Double], marks: [Double], question: String, finding: String, say: (Double) -> String, sayRange: ((ClosedRange<Double>) -> String)?
    /// What a replay of this chart runs through. Without it there is none.
    var track: ReplayTrack?
    var clickTitle: String? = DashWords.choose
    /// What a click does, where it goes somewhere instead of keeping the moment. Return does the same for the moment the arrows are at.
    var click: ((Double) -> Void)?
    var zoom: ChartZoom?
    @Environment(\.layoutDirection) private var direction
    @FocusState private var isFocused: Bool
    @State private var byKey = false
    @State private var me = UUID()
    @State private var pressed: (inReplay: Bool, isDrag: Bool)?
    private var spokenValue: String {
        if let range = cursor.range, let text = sayRange?(range) { return text }
        if cursor.replay.isOn {
            return cursor.replay.at.map { "\(ReplayWords.play), \(say($0))" } ?? finding
        }
        if let x = cursor.pinned { return say(x) }
        if let zoom, zoom.viewport.isZoomed {
            let visible = zoom.entryStops(stops)
            if let first = visible.first, let last = visible.last {
                return first == last ? say(first) : PanelWords.join([say(first), say(last)])
            }
        }
        return finding
    }

    func body(content: Content) -> some View {
        let on = direction == .rightToLeft ? -1 : 1, r = cursor.replay
        content
            .overlay { GeometryReader { g in
                let share = { (x: CGFloat) -> Double in
                    let fraction = min(1, max(0, x / max(1, g.size.width)))
                    return zoom?.viewport.time(fraction) ?? fraction
                }
                Color.clear.contentShape(.rect)
                    .onContinuousHover { h in guard !r.isOn else { return }; let x: Double? = if case .active(let p) = h { share(p.x) } else { nil }; if cursor.preview != x { cursor.preview = x } }
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { d in
                            if pressed == nil || d.translation == .zero && !pressed!.isDrag { pressed = (r.isOn, false) }
                            // A press that began in a replay is the replay's, also when it ends in the middle of it.
                            if pressed!.inReplay { if pressed!.isDrag || abs(d.translation.width) > 3 { r.drag(to: share(d.location.x), begins: !pressed!.isDrag); pressed!.isDrag = true }; return }
                            if sayRange != nil, abs(d.translation.width) > 3 { cursor.anchor = share(d.startLocation.x); cursor.pinned = share(d.location.x) } }
                        .onEnded { d in
                            isFocused = true; let p = pressed; pressed = nil
                            if let p, p.inReplay { if p.isDrag { r.drop() } else if r.isStill { r.seek(share(d.location.x)) } else { r.click(at: d.time.timeIntervalSinceReferenceDate) }; return }
                            guard abs(d.translation.width) <= 3 else { return }; let x = share(d.location.x); if let click { cursor.clear(); return click(x) }; let same = cursor.pinned.map { abs($0 - x) < 0.01 * (zoom?.viewport.span ?? 1) } ?? false; cursor.anchor = nil; cursor.pinned = same ? nil : x })
            } }
            .background { if let zoom { ChartGestures(zoom: zoom) } }
            .focusable().focused($isFocused).focusEffectDisabled()
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 2).padding(-5).opacity(isFocused && byKey ? 1 : 0) }
            .onKeyPress(phases: [.down, .repeat]) { k in
                let keeps = k.modifiers.contains(.shift) && sayRange != nil
                let by = k.modifiers.contains(.option) ? marks : zoom?.entryStops(stops) ?? stops
                if r.isOn {
                    switch k.key {
                    case .space: r.press(.toggle); case .leftArrow: r.press(on < 0 ? .forward : .back); case .rightArrow: r.press(on < 0 ? .back : .forward); case .home: r.press(.first); case .end: r.press(.last); case .escape: r.press(.end)
                    default: guard k.characters.lowercased() == "l", k.modifiers.isEmpty else { return .ignored }; r.press(.loop)
                    }
                    byKey = true; return .handled
                }
                if let zoom, zoom.key(k, direction: on) { byKey = true; return .handled }
                if track != nil, k.characters.lowercased() == "r", k.modifiers.isEmpty { r.begin(); return .handled }
                switch k.key {
                case .leftArrow: cursor.step(-on, by, keeps: keeps); case .rightArrow: cursor.step(on, by, keeps: keeps)
                case .home: cursor.anchor = nil; cursor.pinned = stops.first; case .end: cursor.anchor = nil; cursor.pinned = stops.last
                case .space: cursor.pinned = cursor.pinned == nil ? cursor.preview ?? stops.last : nil
                case .escape: guard cursor.pinned != nil else { return .ignored }; cursor.clear()
                case .return: guard let click, let x = cursor.at else { return .ignored }; cursor.clear(); click(x)
                default: return .ignored
                }
                byKey = true; return .handled
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(question).accessibilityValue(spokenValue)
            .accessibilityHint(zoom?.hint ?? "")
            .accessibilityAdjustableAction { if r.isOn { r.step($0 == .increment ? 1 : -1) } else { cursor.step($0 == .increment ? 1 : -1, marks.isEmpty ? zoom?.entryStops(stops) ?? stops : marks) } }
            .accessibilityActions {
                if !r.isOn, let click, let x = cursor.at, let clickTitle { Button(clickTitle) { cursor.clear(); click(x) } }
                if r.isOn { Button(ReplayWords.now) { r.stop() }; if !r.isStill { Button(r.phase == .playing ? ReplayWords.pause : ReplayWords.resume) { r.toggle() }; Button(ReplayWords.loop) { r.toggleLoop() } } }
                else if track != nil { Button(ReplayWords.play) { r.begin() } }
            }
            .help(r.isOn && !r.isStill ? ReplayWords.help : "")
            .onChange(of: track, initial: true) { r.track = $1; r.owner = me }
            .onChange(of: r.isOn) { if $1 { isFocused = true } }
            .onDisappear { if r.owner == me { r.stop(); r.track = nil; r.owner = nil } }
    }
}
/// The same head and foot round every chart: its question, its answer, the plot, and one thing to do.
extension EnvironmentValues {
    /// What the button under a chart's finding does. Without it the button is not there.
    @Entry var chartAct: (() -> Void)? = nil
}
struct ChartFrame<Plot: View, End: View>: View {
    @Environment(\.chartAct) private var act
    let question: String, finding: Finding, reading: String?; var isPlain = false
    @ViewBuilder let plot: Plot
    @ViewBuilder let end: End
    var body: some View {
        let f = finding
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(question).font(PanelLook.note).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true)
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        if let s = f.sign.symbol { Image(systemName: s).font(.system(size: f.sign == .allUsed ? 10 : 12)).foregroundStyle(f.sign == .allUsed ? f.hue.solid : f.sign == .fault ? ChartInk.fault : .primary).accessibilityHidden(true) }
                        Text(f.title).font(isPlain ? PanelLook.strong : DashLook.title).lineSpacing(2).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    }
                }
                Spacer(minLength: 8); end
            }
            // Moving the pointer changes this line and never the answer above it.
            Text(reading ?? f.under).font(PanelLook.note).lineSpacing(2).foregroundStyle(reading == nil ? PanelLook.quiet : .primary).monospacedDigit().lineLimit(3).fixedSize(horizontal: false, vertical: true)
            plot
            if f.advice != nil || f.button != nil {
                // The button goes on its own line when the words are long, in any language.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) { button; advice.fixedSize(); Spacer(minLength: 0) }
                    VStack(alignment: .leading, spacing: 8) { advice.fixedSize(horizontal: false, vertical: true); button }
                }
            }
        }
        .padding(isPlain ? 0 : DashLook.pad).frame(maxWidth: .infinity, alignment: .topLeading)
        .background { if !isPlain { RoundedRectangle(cornerRadius: DashLook.corner).fill(Look.ground).strokeBorder(DashLook.line) } }
    }
    @ViewBuilder private var button: some View { if let b = finding.button, let act { Button(b, action: act).controlSize(.small) } }
    @ViewBuilder private var advice: some View { if let a = finding.advice { Text(a).font(PanelLook.note).lineSpacing(2).foregroundStyle(PanelLook.quiet) } }
}
extension ChartFrame where End == EmptyView {
    init(question: String, finding: Finding, reading: String?, isPlain: Bool = false, @ViewBuilder plot: () -> Plot) { self.init(question: question, finding: finding, reading: reading, isPlain: isPlain, plot: plot, end: { EmptyView() }) }
}
/// Nothing to draw. The place keeps its size, so the page does not jump when readings come.
struct EmptyPlot: View { let text: String, height: CGFloat
    var body: some View { ZStack { RoundedRectangle(cornerRadius: 4).fill(ChartInk.ground); RoundedRectangle(cornerRadius: 4).strokeBorder(ChartInk.rest, style: .init(lineWidth: 1, dash: [4, 4])); Text(text).font(PanelLook.note).foregroundStyle(PanelLook.quiet).multilineTextAlignment(.center).padding(8) }.frame(height: height) } }
/// The names of the marks, only for those that are in the picture. It goes on to a second line when the words need it.
struct ChartKey: View {
    struct Item { var mark: Mark, hue: Hue, name: String; init(_ m: Mark, _ h: Hue, _ n: String) { mark = m; hue = h; name = n } }
    let items: [Item]
    init(_ i: [Item?]) { items = i.compactMap(\.self) }
    var body: some View {
        ChartFlow(spacing: 14, line: 6) { ForEach(items.indices, id: \.self) { i in HStack(spacing: 5) { KeyMark(mark: items[i].mark, hue: items[i].hue); Text(items[i].name).lineLimit(1).fixedSize() } } }
            .font(PanelLook.note).foregroundStyle(PanelLook.quiet).accessibilityHidden(true)
    }
}
struct KeyMark: View { let mark: Mark, hue: Hue; var size: CGFloat = 11
    var body: some View {
        ZStack(alignment: .bottom) {
            switch mark {
            case .unknown: Stripes(boxes: [.init(x0: 0, x1: 1)], step: 4).stroke(ChartInk.hatch, lineWidth: 1); RoundedRectangle(cornerRadius: 2).strokeBorder(ChartInk.hatch, lineWidth: 1)
            case .tight: RoundedRectangle(cornerRadius: 2).fill(ChartInk.rest); Rectangle().fill(hue.solid).frame(height: size / 2)
            case .lost: RoundedRectangle(cornerRadius: 2).strokeBorder(hue.solid, lineWidth: 1.5)
            case .again, .waits: MarkFill(mark: mark, hue: hue, boxes: [.init(x0: 0, x1: 1)])
            default: RoundedRectangle(cornerRadius: 2).fill(mark.ink(hue))
            }
        }.frame(width: size, height: size).clipShape(.rect(cornerRadius: 2)) } }
/// Things in a line that go on to the next one when they do not fit.
struct ChartFlow: Layout { var spacing: CGFloat = 8, line: CGFloat = 6
    private func rows(_ w: CGFloat, _ s: Subviews) -> [[(Int, CGSize)]] {
        var out: [[(Int, CGSize)]] = [[]], x: CGFloat = 0
        for i in s.indices { let z = s[i].sizeThatFits(.unspecified); if x > 0, x + z.width > w { out.append([]); x = 0 }; out[out.count - 1].append((i, z)); x += z.width + spacing }
        return out
    }
    func sizeThatFits(proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let r = rows(p.width ?? .infinity, subviews); return .init(width: p.width ?? r.map { $0.reduce(-spacing) { $0 + $1.1.width + spacing } }.max() ?? 0, height: r.reduce(-line) { $0 + ($1.map(\.1.height).max() ?? 0) + line })
    }
    func placeSubviews(in b: CGRect, proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = b.minY; for r in rows(b.width, subviews) { var x = b.minX; let h = r.map(\.1.height).max() ?? 0; for (i, z) in r { subviews[i].place(at: .init(x: x, y: y + (h - z.height) / 2), proposal: .init(z)); x += z.width + spacing }; y += h + line }
    }
}
