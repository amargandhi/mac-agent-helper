import SwiftUI
import HelperCore

/// The window's few sizes. Type, icons, level colours and row highlights are the panel's, so the two read as one app.
enum DashLook {
    static let edge: CGFloat = 20, gap: CGFloat = 14, pad: CGFloat = 16, corner: CGFloat = 12, row: CGFloat = 8, widest: CGFloat = 1480
    static let title = Font.headline
    static let figure = Font.system(size: 34, weight: .semibold)
    static let line = Color.primary.opacity(0.09)

    // Inside a plot only, where each has at least 6 to 1 against the ground in both appearances. One measure is one blue.
    static let plot = both(0xF7F7F8, 0x202124), track = both(0xDFE4EB, 0x38404B), reference = both(0x555E6B, 0xBBC3CE)
    static let measured = both(0x005FA8, 0x71BAFF), caution = both(0x8C4A00, 0xFFBA62), urgent = both(0xAD2943, 0xFF879C)
    // Kinds side by side, always in this order: the app's three series colours, a step darker in light so each has 3 to 1, and grey for the rest. Never orange or red, which mean trouble here.
    private static let kinds = [both(0x006FFF, 0x5B9DFF), both(0x7A2FB8, 0x9A48D8), both(0x0A8F7A, 0x27A08F), both(0x9AA3AF, 0x737C88)]
    static func kind(_ i: Int) -> Color { kinds[min(max(0, i), 3)] }
    static func ink(_ l: PanelPicture.Level) -> Color { switch l { case .critical: urgent; case .fast: caution; default: measured } }
    private static func both(_ light: Int, _ dark: Int) -> Color {
        func c(_ h: Int) -> NSColor { NSColor(srgbRed: Double(h >> 16) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255, alpha: 1) }
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? c(dark) : c(light) })
    }
}
extension View {
    @ViewBuilder func shown(when b: Bool) -> some View { if b { self } }
}

/// A flat card, as UniFi draws them: a hairline and no shadow, with its name at the top and one control at the end.
struct Tile<Content: View, End: View>: View {
    let title: String?, part: Part?, note: String?, end: End, content: Content
    /// Inside an opened part there is no card in a card, and the name is not said twice.
    @Environment(\.openedPart) private var opened
    @Environment(\.colorSchemeContrast) private var contrast
    init(_ title: String? = nil, part: Part? = nil, note: String? = nil, @ViewBuilder content: () -> Content, @ViewBuilder end: () -> End) { self.title = title; self.part = part; self.note = note; self.content = content(); self.end = end() }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if title != nil, title != opened || note != nil || End.self != EmptyView.self {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let part, opened == nil { Image(part: part).foregroundStyle(PanelLook.quiet).accessibilityHidden(true) }
                    if let title, title != opened { Text(title).font(DashLook.title).accessibilityAddTraits(.isHeader) }
                    if let note { Text(note).font(PanelLook.note).foregroundStyle(PanelLook.quiet).lineLimit(1) }
                    Spacer(minLength: 0); end
                }
            }
            content
        }
        .padding(opened == nil ? DashLook.pad : 0).frame(maxWidth: .infinity, maxHeight: opened == nil ? .infinity : nil, alignment: .topLeading)
        .background { if opened == nil { RoundedRectangle(cornerRadius: DashLook.corner).fill(Look.ground) } }
        .overlay { if opened == nil { RoundedRectangle(cornerRadius: DashLook.corner).strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.09)) } }
    }
}
extension EnvironmentValues { @Entry var openedPart: String? = nil }
extension Tile where End == EmptyView {
    init(_ title: String? = nil, part: Part? = nil, note: String? = nil, @ViewBuilder content: () -> Content) { self.init(title, part: part, note: note, content: content, end: { EmptyView() }) }
}

/// A row inside a tile that does something. The highlight reaches a little past the text, so the text still lines up with the title.
struct TileButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var isUnder = false
    @FocusState private var isFocused: Bool
    var body: some View {
        Button(action: action) { label.padding(.horizontal, DashLook.row).frame(maxWidth: .infinity, alignment: .leading) }
            .buttonStyle(PanelRowStyle(isUnder: isUnder, isChosen: false)).onHover { isUnder = $0 }
            .focused($isFocused).focusEffectDisabled()
            .overlay { RoundedRectangle(cornerRadius: PanelLook.corner).strokeBorder(.tint, lineWidth: 2).opacity(isFocused ? 1 : 0) }
            .padding(.horizontal, -DashLook.row)
    }
}
/// LANE: use ListRow inside ChosenRows (Shared/ListParts.swift). This goes when the last screen has left it.
/// A row that can be picked. The tint and the bar beside it say so without colour alone.
struct PickRow<Label: View>: View {
    let isChosen: Bool, action: () -> Void
    @ViewBuilder let label: Label
    @State private var isUnder = false
    @FocusState private var isFocused: Bool
    var body: some View {
        Button(action: action) { label.padding(.horizontal, DashLook.row).frame(maxWidth: .infinity, alignment: .leading) }
            .buttonStyle(PanelRowStyle(isUnder: isUnder, isChosen: isChosen)).onHover { isUnder = $0 }
            .focused($isFocused).focusEffectDisabled()
            .overlay(alignment: .leading) { if isChosen { Capsule().fill(.tint).frame(width: 3).padding(.vertical, 6) } }
            .overlay { RoundedRectangle(cornerRadius: PanelLook.corner).strokeBorder(.tint, lineWidth: 2).opacity(isFocused ? 1 : 0) }
            .padding(.horizontal, -DashLook.row).accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }
}
/// The name of a column. Never read out by itself: each row says its own figures with their names.
struct ColumnName: View {
    let text: String; var width: CGFloat?, alignment = Alignment.trailing
    init(_ t: String, width: CGFloat? = nil, alignment: Alignment = .trailing) { text = t; self.width = width; self.alignment = alignment }
    var body: some View { Text(text).font(PanelLook.note).foregroundStyle(PanelLook.quiet).lineLimit(1).frame(width: width, alignment: alignment).frame(maxWidth: width == nil ? .infinity : nil, alignment: alignment).accessibilityHidden(true) }
}
/// Which stretch of time a plot covers.
struct SpanPicker: View {
    let span: MacSpan, pick: (MacSpan) -> Void
    var body: some View { Picker(DashWords.period, selection: Binding(get: { span }, set: { pick($0) })) { ForEach(MacSpan.allCases) { Text(DashWords.span($0.rawValue)).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small) }
}
/// A closed list that opens in place.
struct Disclosure: View {
    let title: String; @Binding var isOpen: Bool
    var body: some View {
        Button { Motion.run(Motion.move) { isOpen.toggle() } } label: { HStack(spacing: 6) { Image(systemName: Symbols.disclosure).imageScale(.small).foregroundStyle(PanelLook.quiet).rotationEffect(.degrees(isOpen ? 90 : 0)); Text(title); Spacer(minLength: 0) }.frame(minHeight: 28).contentShape(.rect) }
            .buttonStyle(.plain).accessibilityValue(isOpen ? DashWords.shownNow : DashWords.hiddenNow)
    }
}
/// A link led to something that has gone. Say so, and never show a neighbour as if it were the one asked for.
struct GoneNote: View { var body: some View { PanelNoteLine(text: DashWords.itemGone, level: .old) } }
struct TileNote: View {
    let text: String; var detail: String?
    init(_ text: String, _ detail: String? = nil) { self.text = text; self.detail = detail }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) { Text(text).foregroundStyle(PanelLook.quiet); if let detail { Text(detail).font(PanelLook.note).foregroundStyle(PanelLook.quiet) } }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}
/// Something that has just arrived comes in once, quickly. Nothing else in the window moves by itself, and with Reduce Motion nor does this.
struct Arriving: ViewModifier {
    let isNew: Bool, played: () -> Void
    @State private var isIn = false
    @Environment(\.accessibilityReduceMotion) private var isStill
    func body(content: Content) -> some View {
        content.scaleEffect(isNew && !isIn && !isStill ? 0.85 : 1).onAppear { guard isNew else { return }; withAnimation(isStill ? nil : Motion.flip) { isIn = true }; played() }
    }
}
/// A page in the middle of nothing: one line, one reason, one thing to do.
struct PageNote: View {
    let title: String; var detail: String?, button: String?
    /// The Mac with two eyes above the words, where it says something true: nobody here, nothing found, asleep. Once for each opening of the window, whichever page it is on.
    var face: FaceAct?
    var action: () -> Void = {}
    @State private var isPointed = false
    var body: some View {
        VStack(spacing: 6) {
            if let face { LiveFace(face == .asleep && isPointed ? .peeks : face, side: 72, toward: .init(dx: 0, dy: 1), once: face.isAsleep || face == .starts ? nil : "\(face)").padding(.bottom, 10) }
            Text(title).font(.title3.weight(.semibold))
            if let detail { Text(detail).foregroundStyle(PanelLook.quiet).multilineTextAlignment(.center).frame(maxWidth: 380) }
            if let button { Button(button, action: action).onHover { isPointed = $0 }.padding(.top, 8) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(40)
    }
}
/// Where a page has its edges. The bar over it has the same, so both begin on one line in a window of any width.
struct PageWidth: ViewModifier {
    var widest: CGFloat = DashLook.widest
    func body(content: Content) -> some View { content.padding(.horizontal, DashLook.edge).frame(maxWidth: widest, alignment: .leading).frame(maxWidth: .infinity) }
    /// Where the content begins, for a page this wide.
    static func left(_ width: CGFloat, widest: CGFloat = DashLook.widest) -> CGFloat { max(0, width - widest) / 2 + DashLook.edge }
}
struct DashScroll<Content: View>: View {
    /// A page of lists has the whole width, as its heading has.
    var widest: CGFloat = DashLook.widest
    @ViewBuilder let content: Content
    var body: some View { ScrollView { VStack(alignment: .leading, spacing: DashLook.gap) { content }.padding(.vertical, DashLook.edge).modifier(PageWidth(widest: widest)) }.scrollBounceBehavior(.basedOnSize) }
}

/// All the room there is, and its content is never asked how small it could be. The split view asks for that at each change, and the page worked itself out anew for a width of nothing and then once more for its own.
struct WholeRoom: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let z = proposal.replacingUnspecifiedDimensions(by: .init(width: 996, height: 760)); return .init(width: z.width.isFinite ? z.width : 100_000, height: z.height.isFinite ? z.height : 100_000)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) { for s in subviews { s.place(at: b.origin, proposal: .init(b.size)) } }
    func explicitAlignment(of guide: HorizontalAlignment, in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
    func spacing(subviews: Subviews, cache: inout ()) -> ViewSpacing { .init() }
}
/// Equal columns, as many as fit, and every tile in a row as tall as the tallest. With `fills`, a last row with fewer tiles is shared out between them.
struct TileRow: Layout {
    var least: CGFloat = 220, gap = DashLook.gap, fills = false
    private func plan(_ width: CGFloat, _ s: Subviews) -> [(tiles: Range<Int>, w: CGFloat, h: CGFloat)] {
        let across = max(1, min(s.count, Int((width + gap) / (least + gap))))
        return stride(from: 0, to: s.count, by: across).map { i in
            let r = i..<min(i + across, s.count), n = CGFloat(fills ? r.count : across), w = (width - gap * (n - 1)) / n
            return (r, w, s[r].map { $0.sizeThatFits(.init(width: w, height: nil)).height }.max() ?? 0)
        }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: .init(width: 700, height: 0)).width; guard !subviews.isEmpty else { return .init(width: width, height: 0) }
        let p = plan(width, subviews); return .init(width: width, height: p.reduce(0) { $0 + $1.h } + gap * CGFloat(p.count - 1))
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        var y = b.minY
        for r in plan(b.width, subviews) { for (c, i) in r.tiles.enumerated() { subviews[i].place(at: .init(x: b.minX + CGFloat(c) * (r.w + gap), y: y), proposal: .init(width: r.w, height: r.h)) }; y += r.h + gap }
    }
}
/// Two parts side by side when there is room, one under the other when there is not. No width is measured in state, so nothing is drawn twice.
struct TwoParts: Layout {
    var least: CGFloat = 780, share: CGFloat = 0.6, gap = DashLook.gap, isEven = true
    private func widths(_ w: CGFloat) -> (CGFloat, CGFloat)? { w >= least ? (((w - gap) * share).rounded(), (w - gap) - ((w - gap) * share).rounded()) : nil }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.replacingUnspecifiedDimensions(by: .init(width: 900, height: 0)).width
        guard subviews.count == 2, let (a, b) = widths(w) else { let h = subviews.map { $0.sizeThatFits(.init(width: w, height: nil)).height }; return .init(width: w, height: h.reduce(0, +) + gap * CGFloat(max(0, h.count - 1))) }
        return .init(width: w, height: max(subviews[0].sizeThatFits(.init(width: a, height: nil)).height, subviews[1].sizeThatFits(.init(width: b, height: nil)).height))
    }
    func placeSubviews(in r: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2, let (a, b) = widths(r.width) else {
            var y = r.minY; for s in subviews { let h = s.sizeThatFits(.init(width: r.width, height: nil)).height; s.place(at: .init(x: r.minX, y: y), proposal: .init(width: r.width, height: h)); y += h + gap }; return
        }
        subviews[0].place(at: r.origin, proposal: .init(width: a, height: isEven ? r.height : nil)); subviews[1].place(at: .init(x: r.minX + a + gap, y: r.minY), proposal: .init(width: b, height: isEven ? r.height : nil))
    }
}
