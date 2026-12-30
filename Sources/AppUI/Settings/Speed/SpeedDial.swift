import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Moment 9 of the project’s own notes: where on the dial a speed stands. Each quarter of the arc of a network test is ten times as fast as the one before.
enum SpeedScale {
    static let sweep = 240.0
    /// 0 to 1 along the arc. 1 Mbps to 10 Gbps, for a drive 10 MB/s to 10 GB/s; what is slower or faster stands at the end. nil: not measured.
    static func share(_ bytes: Double?, _ kind: SpeedResult.Kind) -> Double? {
        guard let b = bytes, !b.isNaN, b >= 0, kind != .unknown else { return nil }
        let (least, tens) = kind == .drive ? (10e6, 3.0) : (1e6 / 8, 4.0)
        return b <= least ? 0 : min(1, log10(b / least) / tens)
    }
    /// How far the needle is turned from straight up.
    static func degrees(_ share: Double) -> Double { sweep * (share - 0.5) }
}
/// Where the needle stands, and why it moves. The app hears only the final result, so while a test runs it waits at its stop and never pretends to measure.
struct SpeedNeedle: Equatable {
    struct Facts: Equatable { var id: String?, share: Double?, isTesting = false }
    enum Move { case none, toStop, swing, back, follows }
    /// nil: nothing was ever measured, and only the arc is there.
    private(set) var at: Double?
    /// Where the result before this test stood. A fine tick stays there until the page is left.
    private(set) var was: Double? { didSet { if let was { trace = was } } }
    /// The same place, kept while the tick fades out.
    private(set) var trace = 0.0
    private var last: Double?, isWaiting = false
    init(_ f: Facts) { last = f.share; at = f.share; if f.isTesting { at = 0; was = f.share; trace = f.share ?? 0; isWaiting = true } }

    mutating func hear(_ old: Facts, _ new: Facts) -> Move {
        if new.id != old.id {
            let mine = isWaiting || new.isTesting; if mine, !isWaiting { was = last }
            last = new.share; at = new.share; isWaiting = false; if !mine { was = nil }
            return at == nil ? .back : mine ? .swing : .follows
        }
        last = new.share
        if new.isTesting, !old.isTesting { was = last; at = 0; isWaiting = true; return .toStop }
        if !new.isTesting, isWaiting { at = last; was = nil; isWaiting = false; return .back }
        if !isWaiting { at = last }; return .none
    }
}
extension Motion {
    static let needle = Animation.spring(duration: 0.5, bounce: 0.25)      // a measured speed, and nothing else
}
/// The line of one speed test: what is measured, its name and the last result, and the dial beside the button. Laid out as `SettingsLine`, but its figures roll by themselves while the needle swings, and nothing else in the line moves.
struct SpeedHead<Icon: View, Control: View>: View {
    let title: String, last: ConnectionPicture.Test?, isTesting: Bool, icon: Icon, control: Control
    init(_ title: String, _ last: ConnectionPicture.Test?, isTesting: Bool, @ViewBuilder icon: () -> Icon, @ViewBuilder control: () -> Control) { self.icon = icon(); self.title = title; self.last = last; self.isTesting = isTesting; self.control = control() }
    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: PanelLook.icon)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(PanelLook.name).lineLimit(2)
                if let last { VStack(alignment: .leading, spacing: 0) { RollingFigures(last.value); if !last.detail.isEmpty { Text(last.detail).fixedSize(horizontal: false, vertical: true) } }.font(PanelLook.note).foregroundStyle(PanelLook.quiet).monospacedDigit() }
            }
            Spacer(minLength: 12)
            SpeedDial(facts: .init(id: last?.id, share: last?.share, isTesting: isTesting))
            control
        }
        .frame(minHeight: 30).padding(.horizontal, SettingsLook.pad).padding(.vertical, 5)
    }
}
/// A sentence with figures in it. Only the figures roll, and the words between them make room. Where it does not fit in one line it is plain text.
struct RollingFigures: View {
    struct Piece: Equatable { var text: String, value: Double? }
    let text: String
    init(_ text: String) { self.text = text; _shown = State(initialValue: text) }
    @Environment(\.accessibilityReduceMotion) private var isStill
    static func pieces(_ s: String) -> [Piece] {
        var all: [Piece] = [], at = s.startIndex
        // A space at the edge of a piece would be left out of its width, one that does not break is not.
        func add(_ r: Range<String.Index>, _ v: Double? = nil) { if !r.isEmpty { all.append(.init(text: String(s[r]).replacing(" ", with: "\u{A0}"), value: v)) } }
        for m in s.matches(of: #/\d+(?:[.,]\d+)*/#) { add(at..<m.range.lowerBound); add(m.range, Double(m.0.replacing(",", with: "")) ?? 0); at = m.range.upperBound }
        add(at..<s.endIndex); return all
    }
    /// What stands there. It follows in the same update, once it is known whether somebody looks.
    @State private var shown: String
    @State private var inSight = false
    @Environment(SettingsStore.self) private var store
    @Environment(\.needleIsQuiet) private var quiet
    var body: some View {
        let all = Self.pieces(shown), fades = isStill || quiet ?? Motion.isQuiet
        ViewThatFits(in: .horizontal) {
            if fades { ZStack(alignment: .leading) { Text(shown).lineLimit(1).fixedSize().id(shown).transition(.opacity) } }
            else { HStack(alignment: .firstTextBaseline, spacing: 0) { ForEach(all.indices, id: \.self) { i in if all[i].value == nil { Text(all[i].text).lineLimit(1) } else { figure(all[i].text) } } } }
            Text(shown).fixedSize(horizontal: false, vertical: true)
        }
        .onScrollVisibilityChange(threshold: 0.5) { inSight = $0 }
        .onChange(of: text) {
            let run: Animation? = inSight && (store.model.isPreview || store.model.isWatched) ? fades ? Motion.fade : Motion.count : nil
            var t = Transaction(animation: run); t.disablesAnimations = run == nil; withTransaction(t) { shown = text }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(text).accessibilityAddTraits(.isStaticText)
    }
    /// The old figure leaves at the top and the new one comes from below. Only drawn pictures move: digits rolled by the system cost 125 ms for one result, three times what a whole moment may.
    private func figure(_ s: String) -> some View {
        Text(s).lineLimit(1).contentTransition(.identity).hidden().overlay(alignment: .leading) {
            ZStack(alignment: .leading) { Text(s).fixedSize().id(s).transition(.asymmetric(insertion: .offset(y: 7).combined(with: .opacity), removal: .offset(y: -7).combined(with: .opacity))) }
        }
        .geometryGroup()      // old and new travel together while the words make room
    }
}
extension EnvironmentValues { @Entry var needleIsQuiet: Bool? = nil }
extension EnvironmentValues { @Entry var needleStage: MomentStage? = nil }
/// 26 points, in thin lines. The words beside it say the figure, so VoiceOver does not hear of it.
struct SpeedDial: View {
    let facts: SpeedNeedle.Facts
    @State private var needle: SpeedNeedle
    @State private var inSight = false
    @Environment(SettingsStore.self) private var store
    @Environment(\.needleStage) private var stage
    @Environment(\.colorSchemeContrast) private var contrast
    init(facts: SpeedNeedle.Facts) { self.facts = facts; _needle = State(initialValue: SpeedNeedle(facts)) }
    var body: some View {
        ZStack {
            DialArc().stroke(PanelLook.quiet.opacity(contrast == .increased ? 1 : needle.at == nil ? 0.5 : 0.7), style: .init(lineWidth: 1, lineCap: .round))
            DialMark(from: 8, to: 11).stroke(PanelLook.on.opacity(contrast == .increased ? 0.8 : 0.55), style: .init(lineWidth: 1, lineCap: .round)).rotationEffect(.degrees(SpeedScale.degrees(needle.trace)), anchor: DialArc.hub)
                .animation(nil, value: needle.trace).opacity(needle.was == nil ? 0 : 1)
            DialMark(from: 0, to: 7.75).stroke(PanelLook.on, style: .init(lineWidth: 1.5, lineCap: .round)).overlay { DialHub().fill(PanelLook.on) }
                .rotationEffect(.degrees(SpeedScale.degrees(needle.at ?? 0)), anchor: DialArc.hub).opacity(needle.at == nil ? 0 : 1)
        }
        .frame(width: DialArc.side, height: DialArc.side).accessibilityHidden(true)
        .onScrollVisibilityChange(threshold: 0.5) { inSight = $0 }
        .onChange(of: facts) { old, new in
            var n = needle; let move = n.hear(old, new); guard n != needle else { return }
            // A stage that is taken, a quiet Mac or nobody there: the needle simply stands where it belongs.
            let seen = inSight && (store.model.isPreview || store.model.isWatched), run: Animation? = switch move {
            case .none: nil
            case .swing: (stage ?? .shared).begin(.needle, seen: seen) ? Motion.needle : nil
            case .toStop, .back, .follows: seen && !Motion.isQuiet ? Motion.move : nil }
            var t = Transaction(animation: run); t.disablesAnimations = run == nil; withTransaction(t) { needle = n }
        }
    }
}
/// The arc of 240 degrees and its three ticks, the quarters.
struct DialArc: Shape {
    static let side = 26.0, radius = 11.5, middle = CGPoint(x: 13, y: 15.875), hub = UnitPoint(x: middle.x / side, y: middle.y / side)
    static func point(_ share: Double, _ r: Double) -> CGPoint { let a = (SpeedScale.degrees(share) - 90) * .pi / 180; return CGPoint(x: middle.x + r * cos(a), y: middle.y + r * sin(a)) }
    nonisolated func path(in _: CGRect) -> Path {
        Path { p in
            p.addArc(center: Self.middle, radius: Self.radius, startAngle: .degrees(-90 - SpeedScale.sweep / 2), endAngle: .degrees(-90 + SpeedScale.sweep / 2), clockwise: false)
            for s in [0.25, 0.5, 0.75] { p.move(to: Self.point(s, Self.radius)); p.addLine(to: Self.point(s, Self.radius - 2)) }
        }
    }
}
/// A line straight up from the middle.
private struct DialMark: Shape { let from: Double, to: Double
    func path(in _: CGRect) -> Path { Path { p in p.move(to: DialArc.point(0.5, from)); p.addLine(to: DialArc.point(0.5, to)) } } }
private struct DialHub: Shape { func path(in _: CGRect) -> Path { Path(ellipseIn: CGRect(x: DialArc.middle.x - 1.75, y: DialArc.middle.y - 1.75, width: 3.5, height: 3.5)) } }
