import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// The row of readings in the menu bar: what is in it and in which order, over a drawing of it at its true size on a light and on a dark bar.
struct MenuStripCard: View {
    @Environment(SettingsStore.self) private var store
    private var panel: CataloguePanel { store.model.panel }
    private var strip: MenuStrip { panel.menuStrip }
    private var fleet: FleetSnapshot? { store.model.fleet }
    var body: some View {
        let s = strip, left = store.model.stripLeftOut
        SettingsCard(say("Strip.title"), note: [say("Strip.note"), left > 0 ? say("Strip.leftOut", left) : nil].compactMap(\.self).joined(separator: " ")) {
            StripBars(model: store.model).padding(.horizontal, SettingsLook.pad).padding(.vertical, 9)
            SettingsLine(say("Strip.preset"), keys: [MenuBarTab.key]) {
                Menu(s.preset(fleet).map(StripWords.preset) ?? say("Dash.range.custom")) {
                    ForEach(MenuStrip.Preset.allCases, id: \.self) { p in Button(StripWords.preset(p)) { var n = MenuStrip(p, fleet); n.coloured = s.coloured; keep(n) } }
                }.fixedSize()
            }
            StripLines(items: s.items) { new in var n = s; n.items = new; return await store.arrange(panel.with(strip: n)) }
            HStack { AddMenu(store: store, has: Set(s.items)) { i in var n = s; n.items = s.items + [i]; keep(n) }; Spacer(minLength: 0) }.padding(.horizontal, SettingsLook.pad).frame(minHeight: 36)
            SettingsLine(say("Strip.twoLines")) { HelperSwitch(say("Strip.twoLines"), value: s.twoLines == true) { on in var n = s; n.twoLines = on ? true : nil; return await store.arrange(panel.with(strip: n)) } }
            SettingsLine(say("Strip.coloured")) { HelperSwitch(say("Strip.coloured"), value: s.coloured == true) { on in var n = s; n.coloured = on ? true : nil; return await store.arrange(panel.with(strip: n)) } }
            // What the face itself says is a part of the same thing on the screen.
            if s.items.contains(where: \.isFace) {
                FieldLine("menubar.icon")
                if panel.icon == .activity {
                    HStack(spacing: 14) {
                        ForEach(MenuMark.allCases, id: \.self) { m in HStack(spacing: 6) { Image(nsImage: m.image); Text(SettingsWords.mark(m)).font(PanelLook.note).foregroundStyle(PanelLook.quiet).lineLimit(1).minimumScaleFactor(0.85) }.accessibilityElement(children: .combine) }
                        Spacer(minLength: 0)
                    }.padding(.horizontal, SettingsLook.pad).frame(minHeight: 34)
                }
            }
        }
    }
    private func keep(_ s: MenuStrip) { Task { await store.arrange(panel.with(strip: s)) } }
}
extension CataloguePanel {
    /// The face alone in its first form is no choice at all.
    func with(strip s: MenuStrip) -> CataloguePanel { var p = self; p.beside = nil; p.strip = s == MenuStrip() ? nil : s; return p }
}

/// The row as it is now on two bars. `ground` and ink are the menu bar's own over a light and a dark desktop.
struct StripBars: View {
    let model: AppModel; var strip: MenuStrip?
    var body: some View {
        let p = StripFacts(model, strip: strip).picture, face = MenuBarIcons.current.image(model.menuBar)
        VStack(spacing: 6) { ForEach([false, true], id: \.self) { dark in bar(p, face, dark) } }
            .accessibilityElement(children: .ignore).accessibilityLabel(SettingsWords.preview).accessibilityValue(PanelWords.join([model.menuBar.words, p.spoken]))
    }
    private func bar(_ p: StripPicture, _ face: NSImage, _ dark: Bool) -> some View {
        let ink: NSColor = dark ? .white : NSColor(white: 0, alpha: 0.88), row = Image(nsImage: StripDrawing.image(p, face: face, ink: ink, dark: dark)).fixedSize()
        let beside = HStack(spacing: 12) { Image(systemName: "wifi").font(.system(size: 12, weight: .medium)); Text(Figures.clock(Date())).font(.system(size: 12, weight: .medium)).monospacedDigit() }.fixedSize()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { row; beside }
            row
            ScrollView(.horizontal, showsIndicators: false) { row }.mask { LinearGradient(stops: [.init(color: .black, location: 0.92), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing) }      // there is more
        }
        .foregroundStyle(Color(nsColor: ink)).padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .trailing).frame(height: 24)
        .background(LinearGradient(colors: dark ? [Color(white: 0.16), Color(white: 0.12)] : [Color(white: 0.95), Color(white: 0.9)], startPoint: .leading, endPoint: .trailing), in: .rect(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
    }
}

/// Every item, dragged by its line or moved from the menu of its grip.
private struct StripLines: View {
    let items: [StripItem], keep: ([StripItem]) async -> Bool
    @Environment(SettingsStore.self) private var store
    @State private var held: String?
    @State private var pull: CGFloat = 0
    @State private var tall: CGFloat = 40
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
            let name = StripWords.title(item), who = StripWords.whose(item, store.model)
            HStack(spacing: 0) {
                Menu {
                    Button(SettingsWords.moveUp) { move(i, i - 1) }.disabled(i == 0)
                    Button(SettingsWords.moveDown) { move(i, i + 1) }.disabled(i == items.count - 1)
                } label: { Image(systemName: Symbols.reorder).foregroundStyle(PanelLook.quiet).frame(width: 28, height: 28).contentShape(.rect) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("\(SettingsWords.move) \(PanelWords.join([name, who]))").padding(.leading, 8)
                SettingsLine(name, who, icon: { icon(item) }) {
                    HStack(spacing: 8) {
                        if item.kind.hasShare { choices(item, i) }
                        Button { change { $0.remove(at: i) } } label: { Image(systemName: Symbols.remove).foregroundStyle(PanelLook.quiet).frame(width: 24, height: 24).contentShape(.rect) }
                            .buttonStyle(.plain).disabled(items.count == 1).opacity(items.count == 1 ? 0.3 : 1).help(say("Strip.remove")).accessibilityLabel("\(say("Strip.remove")) \(PanelWords.join([name, who]))")
                    }
                }.padding(.leading, -8)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
            .background { if held == item.id { RoundedRectangle(cornerRadius: 8).fill(.background).shadow(radius: 6, y: 2) } }
            .offset(y: held == item.id && !still ? pull : 0).zIndex(held == item.id ? 1 : 0)
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { g in guard items.count > 1 else { return }; held = item.id; pull = min(max(g.translation.height, -CGFloat(i) * tall), CGFloat(items.count - 1 - i) * tall) }
                .onEnded { _ in guard held == item.id else { return }; let to = i + Int((pull / tall).rounded()); Motion.run(Motion.move) { held = nil; pull = 0; move(i, to) } })
            .accessibilityAction(named: SettingsWords.moveUp) { move(i, i - 1) }.accessibilityAction(named: SettingsWords.moveDown) { move(i, i + 1) }
        }
    }
    /// How it is drawn, and which limit it is about, in one small menu with a line for each.
    private func choices(_ item: StripItem, _ i: Int) -> some View {
        Menu(PanelWords.join([StripWords.look(item.look), item.window == .most ? nil : StripWords.window(item.window)])) {
            Picker(say("Strip.look"), selection: Binding { item.look } set: { l in put(StripItem(item.kind, of: item.of, look: l, window: item.window), i) }) { ForEach(StripItem.Look.allCases, id: \.self) { Text(StripWords.look($0)).tag($0) } }.pickerStyle(.inline)
            if item.kind.about == .limit { Picker(say("Strip.window"), selection: Binding { item.window } set: { w in put(StripItem(item.kind, of: item.of, look: item.look, window: w), i) }) { ForEach(StripItem.Window.allCases, id: \.self) { Text(StripWords.window($0)).tag($0) } }.pickerStyle(.inline) }
        }.fixedSize().accessibilityLabel(PanelWords.join([StripWords.title(item), say("Strip.look")]))
    }
    @ViewBuilder private func icon(_ i: StripItem) -> some View {
        if i.isFace { Image(nsImage: MenuMark.idle.image) }
        else if let p = StripWords.provider(i, store.model) { ProviderIcon(provider: p, size: PanelLook.icon) }
        else if i.kind.about == .mac, i.of != StripItem.me, let m = store.model.fleet?.macs.first(where: { $0.id == i.of }) { MacIcon(m) }
        else { LineSymbol(StripWords.symbol(i.kind)) }
    }
    private func change(_ f: (inout [StripItem]) -> Void) { var n = items; f(&n); Task { _ = await keep(n) } }
    /// The same item twice would be one, so the change is left out.
    private func put(_ item: StripItem, _ i: Int) { guard !items.contains(item) else { return }; change { $0[i] = item } }
    private func move(_ from: Int, _ to: Int) {
        guard from != to, items.indices.contains(to) else { return }; let name = StripWords.title(items[from]), n = items.count
        var next = items; next.insert(next.remove(at: from), at: to)
        Task { if await keep(next) { AccessibilityNotification.Announcement(SettingsWords.movedTo(name, to + 1, n)).post() } }
    }
}

/// What can still be put in, by whose it is.
private struct AddMenu: View {
    let store: SettingsStore, has: Set<StripItem>, add: (StripItem) -> Void
    var body: some View {
        let m = store.model, names = AccountNames.short(m.fleet?.accounts ?? []), providers = Provider.allCases.filter { p in m.fleet?.accounts.contains { $0.provider == p } == true }
        Menu {
            ForEach(StripItem.Kind.allCases.filter { $0.about == .all }, id: \.self) { button(.init($0)) }
            Divider()
            limits(say("Strip.all"), StripItem.highest)
            ForEach(providers, id: \.self) { p in
                limits(p.title, p.rawValue)
                let mine = m.fleet?.accounts.filter { $0.provider == p } ?? []
                if mine.count > 1 { ForEach(mine) { a in limits(PanelWords.join([p.title, names[a.id]]), a.id) } }
            }
            Divider()
            macs(SettingsWords.thisMac, StripItem.me)
            ForEach(m.fleet?.macs.filter { $0.id != m.fleet?.me } ?? []) { x in macs(HelperCore.Text.safe(x.title, max: 40), x.id) }
        } label: { Label(say("Strip.add"), systemImage: "plus") }
            .fixedSize().disabled(has.count >= MenuStrip.most)
    }
    private func limits(_ title: String, _ of: String) -> some View { Menu(title) { ForEach(StripItem.Kind.allCases.filter { $0.about == .limit }, id: \.self) { button(.init($0, of: of)) } } }
    private func macs(_ title: String, _ of: String) -> some View { Menu(title) { ForEach(StripItem.Kind.allCases.filter { $0.about == .mac }, id: \.self) { button(.init($0, of: of)) } } }
    private func button(_ i: StripItem) -> some View { Button(StripWords.title(i)) { add(i) }.disabled(has.contains(i)) }
}

extension StripWords {
    static func preset(_ p: MenuStrip.Preset) -> String { switch p { case .simple: say("Strip.preset.simple"); case .limits: say("Strip.preset.limits"); case .mac: say("Strip.preset.mac"); case .everything: say("Strip.preset.everything") } }
    static func title(_ i: StripItem) -> String { kind(i.kind) }
    @MainActor static func provider(_ i: StripItem, _ m: AppModel) -> Provider? { guard i.kind.about == .limit else { return nil }; return Provider(rawValue: i.of) ?? m.fleet?.accounts.first { $0.id == i.of }?.provider }
    @MainActor static func whose(_ i: StripItem, _ m: AppModel) -> String? {
        switch i.kind.about {
        case .all: return nil
        case .mac: return i.of == StripItem.me ? SettingsWords.thisMac : HelperCore.Text.safe(m.fleet?.macs.first { $0.id == i.of }?.title ?? i.of, max: 40)
        case .limit:
            if i.of == StripItem.highest { return say("Strip.all") }
            guard let p = provider(i, m) else { return PanelWords.unknown }; if i.of == p.rawValue { return p.title }
            let name = AccountNames.short(m.fleet?.accounts ?? [])[i.of]; return name == p.title ? name : PanelWords.join([p.title, name])
        }
    }
    static func symbol(_ k: StripItem.Kind) -> String {
        switch k { case .face: Part.menuBar.name; case .used, .left, .pace: Part.limits.name; case .reset: "clock"; case .tokens: "sum"; case .cost: "dollarsign"; case .agents: Part.agents.name; case .cpu: "cpu"; case .gpu: "square.3.layers.3d"; case .memory: "memorychip"; case .temperature: Part.stats.name; case .free: Symbols.internalDrive; case .battery: "battery.100percent"; case .awake: Part.awake.name; case .vpn: Part.vpn.name }
    }
}
