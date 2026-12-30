import SwiftUI
import HelperCore

/// The colours a person can choose without the picker. The first is always the provider's own.
enum ReadyColour { static let all: [(key: String, hex: UInt32?)] = [("colours.c1", nil), ("colours.c2", 0x2B4FC7), ("colours.c3", 0x1B8FC6), ("colours.c4", 0x0F8F86), ("colours.c5", 0x3E8E3A), ("colours.c6", 0x7A4FD0), ("colours.c7", 0xC2458F), ("colours.c8", 0x8A7F73)] }
/// What the page shows and changes. The app keeps it beside the menu's other choices in the shared catalogue, so it follows to the person's other Macs.
struct ColourChoices: Equatable {
    struct Account: Equatable, Identifiable { var id: String, name: String, provider: Provider, step: Int, own: UInt32? }
    var products: [Brand] = [], picked: [String: UInt32] = [:], accounts: [Account] = []
    var hasOtherOverrides = false
    /// A picked colour that had to move to stay readable: the page says so, quietly.
    func note(_ hex: UInt32?) -> String? { guard let hex else { return nil }; let l = Colours.wasMoved(hex, dark: false), d = Colours.wasMoved(hex, dark: true); return l && d ? W.t("colours.moved.both") : d ? W.t("colours.moved.dark") : l ? W.t("colours.moved.light") : nil }
    /// Two products that a reader could mix up now, in either appearance.
    func alike(_ p: Brand) -> String? {
        let own = Colours.both(.of(brand: p.id)); for q in products.prefix(while: { $0.id != p.id }) { let o = Colours.both(.of(brand: q.id)); if min(own.light.apart(o.light), own.dark.apart(o.dark)) < 0.08 { return W.t("colours.alike", ["a": q.title, "b": p.title]) } }; return nil
    }
}
struct ColourPage: View {
    let choices: ColourChoices; var pick: (Brand, UInt32?) -> Void = { _, _ in }, pickAccount: (String, UInt32?) -> Void = { _, _ in }, reset: () -> Void = {}
    /// The provider whose colours are on show, the first one until somebody chooses. Empty: none. The others say only which they have.
    @State private var open: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            card(W.t("colours.providers")) { ForEach(choices.products) { p in
                if p.id != choices.products.first?.id { Divider() }
                VStack(alignment: .leading, spacing: 9) {
                    let isOpen = p.id == (open ?? choices.products.first?.id)
                    Button { Motion.run(Motion.move) { open = isOpen ? "" : p.id } } label: {
                        HStack(spacing: 10) {
                            BrandIcon(brand: p, size: 24).accessibilityHidden(true); Text(p.title).font(PanelLook.strong); Spacer(minLength: 12)
                            ColourSample(hue: .of(brand: p.id)).frame(width: 190)
                            Image(systemName: Symbols.disclosure).font(.system(size: 11, weight: .bold)).foregroundStyle(PanelLook.quiet).rotationEffect(.degrees(isOpen ? 90 : 0))
                        }.contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityValue(isOpen ? PanelWords.expanded : PanelWords.collapsed)
                    if isOpen { HStack(spacing: 8) { swatches(p); Spacer(minLength: 0) }.padding(.leading, 34).transition(.opacity) }
                    if let n = choices.note(choices.picked[p.id]) ?? choices.alike(p) { Text(n).font(PanelLook.note).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true).padding(.leading, 34) }
                }.padding(.vertical, 4)
            } }
            if !choices.accounts.isEmpty { VStack(alignment: .leading, spacing: 8) {
                card(W.t("colours.accounts")) { ForEach(choices.accounts) { a in
                    if a.id != choices.accounts.first?.id { Divider() }
                    HStack(spacing: 10) {
                        ProviderIcon(provider: a.provider, size: 18).accessibilityHidden(true); VStack(alignment: .leading, spacing: 1) { Text(a.name); if let n = a.own.flatMap({ choices.note($0) }) { Text(n).font(PanelLook.note).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) } }
                        Spacer(minLength: 12)      // the well beside it is the colour: a bar on every line said it twice
                        if a.own != nil {
                            Button { pickAccount(a.id, nil) } label: { Image(systemName: "arrow.uturn.backward") }
                                .help(W.t("colours.follow", ["name": a.provider.title]))
                                .accessibilityLabel(PanelWords.join([a.name, W.t("colours.follow", ["name": a.provider.title])]))
                        }
                        PickButton(title: W.t("colours.own"), whose: a.name, hue: .of(a.provider, a.step), own: a.own) { pickAccount(a.id, $0) }
                    }
                } }
            } }
            HStack { Spacer(); Button(W.t("colours.reset"), action: reset).disabled(!choices.hasOtherOverrides && choices.picked.isEmpty && choices.accounts.allSatisfy { $0.own == nil }) }
        }
    }
    private func swatches(_ p: Brand) -> some View {
        Group {
            ForEach(ReadyColour.all, id: \.key) { c in
                let on = choices.picked[p.id] == c.hex, colour: Color = c.hex.map { Color(nsColor: Lab($0).ns) } ?? Colours.shippedColour(.of(brand: p.id))
                Button { pick(p, c.hex) } label: { Circle().fill(colour).frame(width: 18, height: 18).overlay { if on { Circle().strokeBorder(Look.ground, lineWidth: 2).padding(1.5) } }.padding(3).overlay { if on { Circle().strokeBorder(.primary, lineWidth: 2) } }.contentShape(.rect.inset(by: -4)) }
                    .buttonStyle(.plain).help(W.t(c.key)).accessibilityLabel(W.t("colours.speak", ["name": p.title, "colour": W.t(c.key)])).accessibilityAddTraits(on ? .isSelected : [])
            }
            PickButton(title: W.t("colours.pick"), whose: p.title, hue: .of(brand: p.id), own: choices.picked[p.id]) { pick(p, $0) }
        }
    }
    private func card(_ title: String, @ViewBuilder _ v: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(title).font(PanelLook.heading).foregroundStyle(PanelLook.quiet).padding(.horizontal, SettingsLook.pad).accessibilityAddTraits(.isHeader); VStack(alignment: .leading, spacing: 10, content: v).padding(SettingsLook.pad).frame(maxWidth: .infinity, alignment: .leading).background(.primary.opacity(0.045), in: .rect(cornerRadius: SettingsLook.corner)) }
    }
}
/// The Mac's own colour picker behind a round well: the colour now, in a ring of all the others.
private struct PickButton: View {
    let title: String, whose: String, hue: Hue, own: UInt32?, set: (UInt32?) -> Void
    private static let ring = AngularGradient(colors: [0xE5484D, 0xF5A623, 0x46A758, 0x0091FF, 0x8E4EC6, 0xE5484D].map { Color(nsColor: Lab($0).ns) }, center: .center)
    var body: some View {
        let now = own.map { Color(nsColor: Lab($0).ns) } ?? hue.solid
        Button { ColourPanel.shared.open(NSColor(now)) { if let hex = $0.hex { set(hex) } } } label: { Circle().fill(now).padding(4.5).background { Circle().strokeBorder(Self.ring, lineWidth: 2.5) }.frame(width: 24, height: 24).contentShape(.circle) }
            .buttonStyle(.plain).help(title).accessibilityLabel(PanelWords.join([whose, title]))
    }
}
/// One panel for every well. It answers the well that was pressed last, and once the mouse is let go, so a drag is one change.
@MainActor private final class ColourPanel: NSObject {
    static let shared = ColourPanel()
    private var tell: ((NSColor) -> Void)?
    func open(_ now: NSColor, _ tell: @escaping (NSColor) -> Void) {
        let p = NSColorPanel.shared; self.tell = nil; p.setTarget(nil); p.showsAlpha = false; p.isContinuous = false; p.color = now
        self.tell = tell; p.setTarget(self); p.setAction(#selector(changed)); p.orderFront(nil)
    }
    @objc private func changed(_ p: NSColorPanel) { tell?(p.color) }
}
/// The three marks in the colour that is drawn, so the choice is seen where it matters.
struct ColourSample: View {
    let hue: Hue; var own: UInt32?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MeterBar(used: 45, hue: own.map { Hue(family: hue.family, step: hue.step, own: $0) } ?? hue, lost: 22, height: 9)
        }.accessibilityHidden(true)
    }
}
extension NSColor { var hex: UInt32? { usingColorSpace(.sRGB).map { c in func b(_ v: CGFloat) -> UInt32 { UInt32((min(1, max(0, v)) * 255).rounded()) }; return b(c.redComponent) << 16 | b(c.greenComponent) << 8 | b(c.blueComponent) } } }
