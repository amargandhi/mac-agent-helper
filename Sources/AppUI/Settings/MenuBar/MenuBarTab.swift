import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// The real icon and panel beside the choices that shape them. Both this page and `MacAgentHelper` change the catalogue's panel.
struct MenuBarTab: View {
    @Environment(SettingsStore.self) private var store
    @State private var width: CGFloat = 0
    var showsMore = false
    var body: some View {
        // One line under the title over the whole width. The two parts scroll under it, so neither draws an edge of its own.
        VStack(spacing: 0) { Divider(); HStack(alignment: .top, spacing: 0) {
            // The choices come first: they keep 380 points, and the picture of the menu gets smaller before they do. In a narrow window it is the whole menu, after them.
            // They stand in one place at every width: a choice that is open, and how far the page is scrolled, stay while the window changes.
            choices
            if width >= 740 { MenuPreview(scale: min(1, (width - Self.least - 36) / PanelStore.width)).padding(.leading, 16).padding(.trailing, 20).padding(.top, 8) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).clipped() }
        .frame(maxWidth: .infinity, maxHeight: .infinity).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task(id: store.isWatched) { if store.isWatched { await store.model.loadPanelLayout() } }
        .onChange(of: store.me?.setup) { if store.isWatched, store.settledPanel == nil { Task { await store.model.loadPanelLayout() } } }
    }
    /// The cards at 380, and the margins beside them.
    private static let least: CGFloat = 380 + 2 * 20
    private var isNarrow: Bool { width < 900 }
    private var panel: CataloguePanel { store.model.panel }
    private var macs: Int { store.model.fleet?.macs.count ?? 0 }
    /// The same side the switch in the menu stands on.
    private var side: CataloguePanel.Group { panel.side(macs: macs) }
    private var isByMac: Bool { panel.grouped(macs: macs) == .mac }
    private var facts: PanelFacts? { store.model.fleet.map { PanelFacts($0, panel: panel) } }
    private func change(_ c: (inout CataloguePanel) -> Void) { var p = panel; c(&p); Task { await store.arrange(p) } }
    private var choices: some View {
        SettingsPage(side: isNarrow ? 20 : 24) {
            MenuStripCard()
            MenuGraphs()
            SettingsCard(SettingsWords.arrangement, note: macs == 1 ? SettingsWords.oneMacNote : nil) {
                ChoiceLine(PanelWords.byMac, SettingsWords.byMacDetail, isOn: side == .mac) { arrange(.mac) }.disabled(macs == 1)
                ChoiceLine(PanelWords.byAccount, SettingsWords.byAccountDetail, isOn: side == .account) { arrange(.account) }
                SettingsLine(SettingsWords.spacing) {
                    Picker(SettingsWords.spacing, selection: Binding { panel.size } set: { s in change { $0.size = s } }) {
                        Text(SettingsWords.comfortable).tag(CataloguePanel.Size.comfortable)
                        Text(SettingsWords.compact).tag(CataloguePanel.Size.compact)
                    }.labelsHidden().fixedSize()
                }
            }
            MenuDetails()
            SettingsCard(SettingsWords.shows) {
                SettingsLine(SettingsWords.needsYou, icon: { LineSymbol(Part.requests.name) }) { Text(SettingsWords.whenNeeded).font(PanelLook.note).foregroundStyle(PanelLook.quiet) }
                PartLines(group: MenuPart.sections(isByMac: isByMac, in: panel.sections), isByMac: isByMac, isShort: isNarrow)
            }
            MenuCelebrate()
            if width > 0, width < 740 { MenuPreview(scale: min(1, (width - 2 * 20) / PanelStore.width), scrolls: false).frame(maxWidth: .infinity) }
            Deeper(starts: showsMore) { SettingsCard(SettingsWords.extras) { PartLines(group: MenuPart.offered.filter(\.isSwitch), isShort: isNarrow) }; more }
            MenuPresets()
        }
    }
    private func arrange(_ g: CataloguePanel.Group) { change { $0 = $0.turned(to: g) } }
    /// What few people change.
    @ViewBuilder private var more: some View {
        SettingsCard {
            SettingsLine(MenuLayout.openGraph) { HelperSwitch(MenuLayout.openGraph, value: panel.sections.contains(.graph)) { await store.arrange(panel.with(MenuLayout.setting(.graph, on: $0, in: panel.sections))) }.disabled(!panel.sections.contains(.usage)) }
            if isByMac { SettingsLine(SettingsWords.agentsInMac, SettingsWords.agentsInMacDetail) { HelperSwitch(SettingsWords.agentsInMac, value: panel.shows(.agents)) { await store.arrange(panel.with(MenuLayout.setting(.agents, on: $0, in: panel.sections))) } } }
            ForEach((store.report?.fields ?? []).filter { $0.group == "menubar" && !["menubar.icon", "menubar.colours", "menubar.group", "menubar.sections", "menubar.size", "menubar.only_when_needed"].contains($0.id) && !$0.id.hasPrefix("menubar.chart") }) { FieldLine($0.id) }   // any that come later
        }
        MenuLists(isOpen: showsMore)
        HStack { Text("\(Text(SettingsWords.iconMissing).font(PanelLook.strong)) \(Text(SettingsWords.iconMissingHelp).foregroundStyle(PanelLook.quiet))"); Spacer(minLength: 12); Button(SettingsWords.openSettingsButton) { SystemSettings.open("com.apple.ControlCenter-Settings.extension") }.fixedSize() }.padding(.horizontal, SettingsLook.pad)

    }
    static let key = SettingsStore.key("menubar.sections")
}
extension MenuMark {
    /// What needs a person comes first, then work anywhere. Idle is only said when every Mac has answered.
    init(_ s: MenuBarState) {
        self = switch s.link {
        case .silent, .unreadable: .attention
        case .checking: .unknown
        case .live: s.action != nil ? .attention : s.here == .work || s.elsewhere == .work ? .working : s.here == .unknown || s.elsewhere == .unknown ? .unknown : .idle
        }
    }
}
extension CataloguePanel {
    func with(_ s: [Section]) -> CataloguePanel { var p = self; p.sections = s; return p }
    /// Only what differs, so a choice made elsewhere since this page read the layout is not put back.
    func changes(from old: CataloguePanel) -> JSONValue {
        guard case .object(let new) = edit, case .object(let was) = old.edit else { return edit }
        var out: [String: JSONValue] = [:]
        for (k, v) in new where was[k] != v {
            guard case .object(let n) = v, case .object(let w)? = was[k] else { out[k] = v; continue }
            var changes = n.filter { w[$0.key] != $0.value }
            for key in w.keys where n[key] == nil { changes[key] = .null }
            // Reordering can switch the measure while keeping the same style or selection.
            if k == "chart", changes["kind"] != nil || changes["by"] != nil {
                for key in ["only", "style"] where n[key] != nil { changes[key] = n[key] }
            }
            out[k] = .object(changes)
        }
        return .object(out)
    }
}
extension SettingsStore {
    /// Shown at once, and put back if the helper says no. Only what this change touches is sent, and changes made quickly are sent one after another.
    @discardableResult func arrange(_ p: CataloguePanel) async -> Bool {
        let key = MenuBarTab.key, edit = p.changes(from: model.panel); guard p != model.panel else { return false }
        if settledPanel == nil { settledPanel = model.panel }; model.panel = p; model.onRefresh?()      // the menu bar at once
        return await inTurn(key) {
            let ok = await run(key, "catalogue", ["action": "set", "entries": .object(["panel": edit])]) != nil
            // With another change waiting, the layout on screen is already ahead of the helper's.
            if isLast(key) { if !ok, let settledPanel { model.panel = settledPanel }; settledPanel = nil; await model.loadPanelLayout() }
            return ok
        }
    }
}
extension MenuLayout {
    /// The parts in the order the menu draws them, which is where moving one starts.
    static func drawn(_ p: CataloguePanel) -> [CataloguePanel.Section] { PanelFacts.placed(p.sections, p, isByMac: false) }
    /// What is kept of an order that was changed from the one on screen. One that reads like the standard menu is the standard one again. One with the Macs before the agents is the order the standard menu is kept in, so there `needs` stands at the end: it is in none of the lists, and the order is then the owner's own and drawn as it is.
    static func kept(_ s: [CataloguePanel.Section], in p: CataloguePanel) -> [CataloguePanel.Section] {
        let parts = s.filter { $0 != .needs }, plain = [CataloguePanel.Section.needs] + parts; var back = plain
        if let a = plain.firstIndex(of: .agents), let m = plain.firstIndex(of: .macs), a < m { back.swapAt(a, m); if p.with(back).isStandard { return back } }
        return p.with(plain).isStandard ? parts + [.needs] : s
    }
    /// The lines there are, in their order. The one for the Macs is not there while the menu leaves their list out, so no switch is on for something that is not shown.
    static func lines(of group: [MenuPart], in panel: CataloguePanel, macs: Int, isByMac: Bool = false) -> [MenuPart] {
        order(of: group, in: isByMac ? joined(panel.sections) : drawn(panel)).filter { $0 != .macs || !panel.leavesOutMacs(macs: macs) }
    }
    /// The place among all the parts that are on, for a place among the lines that can be seen.
    static func place(_ i: Int, of group: [MenuPart], in panel: CataloguePanel, macs: Int, isByMac: Bool = false) -> Int {
        guard panel.leavesOutMacs(macs: macs) else { return i }
        let on = order(of: group, in: isByMac ? panel.sections : drawn(panel)).filter { panel.shows($0.section) }, seen = lines(of: group, in: panel, macs: macs, isByMac: isByMac).filter { panel.shows($0.section) }
        return seen.indices.contains(i) ? on.firstIndex(of: seen[i]) ?? i : i
    }
}
/// Lines that can be switched, dragged by their grip, or moved from the grip's menu.
private struct PartLines: View {
    let group: [MenuPart]; var isByMac = false, isShort = false
    @Environment(SettingsStore.self) private var store
    @State private var held: MenuPart?
    @State private var pull: CGFloat = 0
    @State private var tall: CGFloat = 46
    @Environment(\.accessibilityReduceMotion) private var still
    /// What a change starts from: the order that is on screen. A switch of the extras leaves the kept one alone.
    private var all: [CataloguePanel.Section] { isByMac || group.allSatisfy(\.isSwitch) ? store.model.panel.sections : MenuLayout.drawn(store.model.panel) }
    /// By Mac and among the extras nothing is drawn in another order than it is kept in.
    private func kept(_ s: [CataloguePanel.Section]) -> [CataloguePanel.Section] { isByMac || group.allSatisfy(\.isSwitch) ? s : MenuLayout.kept(s, in: store.model.panel) }
    var body: some View {
        let rows = MenuLayout.lines(of: group, in: store.model.panel, macs: store.model.fleet?.macs.count ?? 0, isByMac: isByMac), on = rows.filter { all.contains($0.section) }
        ForEach(rows) { p in
            let i = on.firstIndex(of: p)
            HStack(spacing: 0) {
                Menu {
                    Button(SettingsWords.moveUp) { place(p, i.map { $0 - 1 }) }.disabled(i == nil || i == 0)
                    Button(SettingsWords.moveDown) { place(p, i.map { $0 + 1 }) }.disabled(i == nil || i == on.count - 1)
                } label: { Image(systemName: Symbols.reorder).foregroundStyle(PanelLook.quiet).frame(width: 28, height: 28).contentShape(.rect) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("\(SettingsWords.move) \(SettingsWords.part(p))").padding(.leading, 8).opacity(i == nil ? 0.3 : 1)
                if isByMac, p == .macs { SettingsLine(SettingsWords.macsAndAccounts, isShort ? nil : SettingsWords.macsAndAccountsDetail) { EmptyView() }.padding(.leading, -8) }
                else { SettingsLine(SettingsWords.part(p), isShort ? nil : SettingsWords.partDetail(p)) { HelperSwitch(SettingsWords.part(p), value: i != nil) { await store.arrange(store.model.panel.with(kept(MenuLayout.setting(p.section, on: $0, in: all)))) } }.padding(.leading, -8) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
            .background { if held == p { RoundedRectangle(cornerRadius: 8).fill(.background).shadow(radius: 6, y: 2) } }
            .offset(y: held == p && !still ? pull : 0).zIndex(held == p ? 1 : 0)
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { g in guard let i, on.count > 1 else { return }; held = p; pull = min(max(g.translation.height, -CGFloat(i) * tall), CGFloat(on.count - 1 - i) * tall) }
                .onEnded { _ in guard held == p, let i else { return }; let to = i + Int((pull / tall).rounded()); Motion.run(Motion.move) { held = nil; pull = 0; if to != i { place(p, to) } } })
            .accessibilityAction(named: SettingsWords.moveUp) { if let i, i > 0 { place(p, i - 1) } }
            .accessibilityAction(named: SettingsWords.moveDown) { if let i, i < on.count - 1 { place(p, i + 1) } }
        }
    }
    private func place(_ p: MenuPart, _ at: Int?) {
        guard let at else { return }; let to = MenuLayout.place(at, of: group, in: store.model.panel, macs: store.model.fleet?.macs.count ?? 0, isByMac: isByMac)
        let next = kept(MenuLayout.moving(p, to: to, in: all, isByMac: isByMac)), n = group.filter { all.contains($0.section) }.count
        Task { if await store.arrange(store.model.panel.with(next)) { AccessibilityNotification.Announcement(SettingsWords.movedTo(SettingsWords.part(p), to + 1, n)).post() } }
    }
}
/// The panel's own views with this Mac's own facts. Nothing in it can be pressed, and it reads only when the page does.
private struct MenuPreview: View {
    /// `scrolls`: it has a column of its own. Else it is a part of the page, whole.
    let most: CGFloat, scrolls: Bool
    init(scale: CGFloat, scrolls: Bool = true) { most = scale; self.scrolls = scrolls }
    @State private var tall: CGFloat = 0
    @State private var room: CGFloat = 0
    /// Small enough for its foot to be seen, and never too small to read.
    private var scale: CGFloat { scrolls && tall > 0 && room > 0 ? min(most, max(0.7, (room - 28) / tall)) : most }
    @Environment(SettingsStore.self) private var store
    @State private var panel: PanelStore?
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(SettingsWords.preview).font(PanelLook.heading).foregroundStyle(PanelLook.quiet); Spacer()
                (store.model.menuBar.icon == .activity ? Image(nsImage: MenuMark(store.model.menuBar).image) : Image(nsImage: MenuBarIcons.current.image(store.model.menuBar))).help(store.model.menuBar.words)
            }
            .padding(.horizontal, 2).frame(height: 30)
            // It stands on the page itself, as tall as the menu is, and scrolls only when the menu is taller than the page. The room round it is for its shadow.
            if scrolls { ScrollView { picture }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.never).padding(.horizontal, -14).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 } } else { picture }
        }
        .frame(width: PanelStore.width * scale).moves(Motion.move, value: scale)
        // Its column is as wide as the picture can ever be here, so the choices beside it never move when the menu gets longer or shorter.
        .frame(width: PanelStore.width * most, alignment: .topTrailing)
        .accessibilityElement(children: .ignore).accessibilityLabel(SettingsWords.previewSpoken)
        .onAppear { let p = PanelStore(picture: store.model); panel = p; if store.isWatched || store.model.isPreview { p.willOpen() } }
        .onChange(of: store.isWatched) { if store.isWatched { panel?.willOpen() } else { panel?.didClose() } }
        .onDisappear { panel?.didClose(); panel = nil }
        .onChange(of: store.model.panel) { panel?.update() }.onChange(of: store.model.readAt) { panel?.update() }.onChange(of: store.model.graph?.at) { panel?.update() }.onChange(of: store.model.today?.to) { panel?.update() }
    }
    @ViewBuilder private var picture: some View {
                if let panel {
                    PanelRoot(store: panel).environment(\.controlActiveState, .key).frame(width: PanelStore.width).fixedSize(horizontal: false, vertical: true).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
                        .clipShape(.rect(cornerRadius: PanelLook.panelCorner)).overlay { RoundedRectangle(cornerRadius: PanelLook.panelCorner).strokeBorder(.primary.opacity(0.12)) }.shadow(color: .black.opacity(0.14), radius: 8, y: 3).allowsHitTesting(false)
                        .scaleEffect(scale, anchor: .topLeading).frame(width: PanelStore.width * scale, height: max(1, tall * scale), alignment: .topLeading).padding(.horizontal, scrolls ? 14 : 0).padding(.top, 4).padding(.bottom, scrolls ? 24 : 8)
                }
    }
}
