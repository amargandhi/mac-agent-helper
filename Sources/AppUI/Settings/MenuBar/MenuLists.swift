import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// What each list holds: how many rows, only the ones that need the owner, and which items in what order.
/// It only changes what is drawn. A hidden item is still read and still warned about.
struct MenuLists: View {
    var isOpen = false
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let on = CataloguePanel.List.allCases.filter { l in store.model.panel.sections.contains { $0.rawValue == l.rawValue } }
        if !on.isEmpty { SettingsCard(SettingsWords.inEachList, note: SettingsWords.hiddenStillCounts) { ForEach(on, id: \.self) { ListLines(list: $0, isOpen: isOpen) } } }
    }
}
struct MenuItemRow: Identifiable, Equatable {
    let id: String, title: String; var provider: Provider? = nil, symbol = Symbols.otherMac
    /// The same name can be in two lists, and two providers can have an account of one name.
    func spoken(in list: CataloguePanel.List) -> String { PanelWords.join([SettingsWords.part(MenuPart(rawValue: list.rawValue)!), list == .usage && provider?.title != title ? provider?.title : nil, title]) }
    @MainActor static func mac(_ m: MacSnapshot) -> Self { .init(id: m.id, title: HelperCore.Text.safe(m.title, max: 40), symbol: PanelFacts.symbol(m)) }
}

private struct ListLines: View {
    let list: CataloguePanel.List
    @Environment(SettingsStore.self) private var store
    @State private var isOpen: Bool
    init(list: CataloguePanel.List, isOpen: Bool) { self.list = list; _isOpen = State(initialValue: isOpen) }
    private var panel: CataloguePanel { store.model.panel }
    private var title: String { SettingsWords.part(MenuPart(rawValue: list.rawValue)!) }
    /// Everything there is, in the order the panel gives it.
    private var items: [MenuItemRow] {
        switch list {
        case .usage: MenuLayout.accounts(store.facts, panel)
        case .agents: MenuLayout.sorted(store.model.shown.all.map { .init(id: $0.rawValue, title: $0.title, provider: $0) }, by: panel.order[list.rawValue] ?? [])
        case .macs: MenuLayout.sorted((store.model.fleet?.macs ?? []).map(MenuItemRow.mac), by: panel.order[list.rawValue] ?? [])
        }
    }
    /// Accounts that stand by their reset or their use cannot be put anywhere else, so they have a grip only in the owner's own order.
    private var moves: Bool { list != .usage || MenuLayout.facts(store.facts, panel)?.sort == .own }
    var body: some View {
        let rows = items, canMove = moves, hidden = Set(panel.hidden[list.rawValue] ?? []), away = rows.filter { hidden.contains($0.id) }.count
        VStack(alignment: .leading, spacing: 0) {
            Button { Motion.run(Motion.move) { isOpen.toggle() } } label: {
                HStack(spacing: 10) {
                    Image(systemName: Symbols.forward).font(PanelLook.note.weight(.semibold)).foregroundStyle(PanelLook.quiet).rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 12)
                    Text(title).font(PanelLook.name); Spacer(minLength: 12)
                    Text(SettingsWords.listLine(rows: panel.rows[list.rawValue], needed: panel.onlyWhenNeeded.contains(list), hidden: away)).font(PanelLook.note).foregroundStyle(PanelLook.quiet)
                }
                .padding(.horizontal, SettingsLook.pad).frame(minHeight: 32).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityValue(isOpen ? SettingsWords.opened : SettingsWords.closed)
            if isOpen {
                if list != .usage { SettingsLine(SettingsWords.rowsShown) {
                    Picker(PanelWords.join([title, SettingsWords.rowsShown]), selection: Binding { panel.rows[list.rawValue] ?? 0 } set: { n in change { $0.rows[list.rawValue] = n == 0 ? nil : n } }) { ForEach(1...6, id: \.self) { Text($0.formatted()).tag($0) }; Divider(); Text(SettingsWords.allRows).tag(0) }.labelsHidden().fixedSize()
                } }
                SettingsLine(SettingsWords.onlyNeeded, SettingsWords.onlyNeededDetail(list)) {
                    HelperSwitch(PanelWords.join([title, SettingsWords.onlyNeeded]), value: panel.onlyWhenNeeded.contains(list)) { on in var p = panel; p.onlyWhenNeeded = CataloguePanel.List.allCases.filter { $0 == list ? on : p.onlyWhenNeeded.contains($0) }; return await store.arrange(p) }
                }
                ForEach(rows) { r in
                    MovableRow(list: list, row: r, rows: rows, moves: canMove) { HelperSwitch(r.spoken(in: list), value: !hidden.contains(r.id)) { on in var p = panel; p.hidden[list.rawValue] = MenuLayout.hiding(r.id, !on, in: p.hidden[list.rawValue] ?? []); return await store.arrange(p) } }
                }
            }
        }
    }
    private func change(_ c: (inout CataloguePanel) -> Void) { var p = panel; c(&p); Task { await store.arrange(p) } }
}
/// A line of a list that is moved by dragging it, from the menu of its grip, or by VoiceOver. At its end is what else can be done with it.
private struct MovableRow<End: View>: View {
    let list: CataloguePanel.List, row: MenuItemRow, rows: [MenuItemRow]; var moves = true
    @ViewBuilder let end: End
    @Environment(SettingsStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var pull: CGFloat?
    @State private var tall: CGFloat = 40
    var body: some View {
        let r = row, i = rows.firstIndex(of: r) ?? 0
        SettingsLine(r.title, icon: { if let p = r.provider { ProviderIcon(provider: p, size: PanelLook.icon) } else if list == .macs { MacIcon(r.id, r.title) } else { LineSymbol(r.symbol) } }) {
            HStack(spacing: 8) {
                if moves {
                    Menu {
                        Button(SettingsWords.moveUp) { move(i - 1) }.disabled(i == 0)
                        Button(SettingsWords.moveDown) { move(i + 1) }.disabled(i == rows.count - 1)
                    } label: { Image(systemName: Symbols.reorder).foregroundStyle(PanelLook.quiet).frame(width: 28, height: 28).contentShape(.rect) }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("\(SettingsWords.move) \(r.spoken(in: list))")
                }
                end
            }
        }
        // It lifts and follows the pointer, as the sections above it do.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
        .background { if pull != nil { RoundedRectangle(cornerRadius: 8).fill(.background).shadow(radius: 6, y: 2) } }
        .offset(y: still ? 0 : pull ?? 0).zIndex(pull == nil ? 0 : 1)
        .simultaneousGesture(DragGesture(minimumDistance: 6).onChanged { g in guard rows.count > 1 else { return }; pull = min(max(g.translation.height, -CGFloat(i) * tall), CGFloat(rows.count - 1 - i) * tall) }
            .onEnded { _ in guard let p = pull else { return }; let end = i + Int((p / tall).rounded()); Motion.run(Motion.move) { pull = nil; if end != i { move(end) } } }, including: moves ? .all : .subviews)
        .accessibilityActions { if moves, i > 0 { Button(SettingsWords.moveUp) { move(i - 1) } }; if moves, i < rows.count - 1 { Button(SettingsWords.moveDown) { move(i + 1) } } }
    }
    private func move(_ to: Int) {
        let p = MenuLayout.moving(row.id, to: to, shown: rows.map(\.id), list, in: store.model.panel, isGraph: MenuLayout.facts(store.facts, store.model.panel)?.isGraphList == true)
        Task { if await store.arrange(p) { AccessibilityNotification.Announcement(SettingsWords.movedTo(row.title, to + 1, rows.count)).post() } }
    }
}
/// The accounts in the owner's own order, straight under the choice of it.
struct OwnOrder: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let rows = MenuLayout.accounts(store.facts, store.model.panel)
        ForEach(rows) { MovableRow(list: .usage, row: $0, rows: rows) { EmptyView() } }
    }
}
extension MenuLayout {
    static func sorted(_ all: [MenuItemRow], by order: [String]) -> [MenuItemRow] { all.enumerated().sorted { (order.firstIndex(of: $0.element.id) ?? .max, $0.offset) < (order.firstIndex(of: $1.element.id) ?? .max, $1.offset) }.map(\.element) }
    /// Every account, in the order the menu has them now: by their reset, by their use or by the owner's own order.
    @MainActor static func accounts(_ f: PanelFacts?, _ p: CataloguePanel) -> [MenuItemRow] {
        guard let f = facts(f, p) else { return [] }
        return f.sorted(f.accounts).map { .init(id: $0.id, title: HelperCore.Text.safe($0.name, max: 60), provider: $0.provider) }
    }
    /// The same facts with what this panel chose, as the menu works them out.
    @MainActor static func facts(_ f: PanelFacts?, _ p: CataloguePanel) -> PanelFacts? { f.map { PanelFacts($0.fleet, down: $0.down, readAt: $0.readAt, panel: p, now: $0.now) } }
    /// One line moved. An account that is moved is the owner's own order, so that is what the list has from then on. `isGraph`: a graph of a limit is the list, which has the highest first until an order is chosen.
    static func moving(_ id: String, to: Int, shown: [String], _ list: CataloguePanel.List, in p: CataloguePanel, isGraph: Bool = false) -> CataloguePanel {
        var p = p; p.order[list.rawValue] = moved(id, to: to, shown: shown, kept: p.order[list.rawValue] ?? []); if list == .usage, isGraph || p.sort != nil { p.sort = .own }; return p
    }
    /// Another order. The own one starts as the accounts stand now, and is left alone when it is there already or another is chosen.
    static func sorting(_ s: PanelChart.Sort, _ f: PanelFacts?, in p: CataloguePanel) -> CataloguePanel {
        var p = p; if s == .own, p.order["usage"]?.isEmpty != false, let f { p.order["usage"] = Array(f.sorted(f.accounts).map(\.id).prefix(60)) }; p.sort = s; return p
    }
    /// The new order. Ids that are not here now, such as a Mac that is away, are kept at the end.
    static func moved(_ id: String, to: Int, shown: [String], kept: [String]) -> [String] {
        var out = shown.filter { $0 != id }; out.insert(id, at: min(max(0, to), out.count)); return Array((out + kept.filter { !shown.contains($0) }).prefix(60))
    }
    static func hiding(_ id: String, _ hide: Bool, in had: [String]) -> [String]? { let n = had.filter { $0 != id } + (hide ? [id] : []); return n.isEmpty ? nil : n }
}
