import SwiftUI
import HelperCore
import struct SwiftUI.Text

struct MenuPresets: View {
    @Environment(SettingsStore.self) private var store
    @State private var undo: (old: CataloguePanel, applied: CataloguePanel)?
    private var panel: CataloguePanel { store.model.panel }
    var body: some View {
        SettingsCard {
            SettingsLine(say("Settings.menu.layout")) {
                Menu {
                    Button(PanelWords.accounts) { apply(panel.applying(.limits)) }
                    Button(PanelWords.macs) { apply(panel.applying(.macs)) }
                    Button(SettingsWords.needsYou) { apply(panel.applying(.waiting)) }
                } label: {
                    Text(name).lineLimit(1)
                }.fixedSize()
            }
            HStack {
                Button(SettingsWords.restore) { apply(.init()) }.disabled(panel == CataloguePanel())
                Spacer()
                if let undo, undo.applied == panel { Button(PanelWords.undo) { Task { if await store.arrange(undo.old) { self.undo = nil } } } }
            }.padding(.horizontal, SettingsLook.pad).frame(minHeight: 40)
        }
    }
    private var name: String {
        switch panel.preset {
        case .macs: PanelWords.macs
        case .limits: PanelWords.accounts
        case .waiting: SettingsWords.needsYou
        case .simple: say("Settings.menu.standard")
        case nil: say("Dash.range.custom")
        }
    }
    private func apply(_ p: CataloguePanel) {
        let old = panel
        Task { if await store.arrange(p) { undo = (old, p) } }
    }
}

struct MenuDetails: View {
    @Environment(SettingsStore.self) private var store
    private var panel: CataloguePanel { store.model.panel }
    /// With the layout on this page, so that each menu names what is chosen.
    private var facts: PanelFacts? { store.model.fleet.map { PanelFacts($0, panel: panel) } }
    var body: some View {
        SettingsCard(PanelWords.accounts) {
            SettingsLine(SettingsWords.rowsShown) {
                Picker(SettingsWords.rowsShown, selection: Binding { panel.rows["usage"] ?? 0 } set: { n in
                    change { $0.rows["usage"] = n == 0 ? nil : n }
                }) {
                    ForEach(1...6, id: \.self) { Text($0.formatted()).tag($0) }
                    Text(SettingsWords.allRows).tag(0)
                }.labelsHidden().fixedSize()
            }
            SettingsLine(SettingsWords.limitsShown) {
                Picker(SettingsWords.limitsShown, selection: Binding { panel.limits } set: { l in change { $0.limits = l } }) {
                    Text(SettingsWords.limitUsed).tag(CataloguePanel.Limits.used)
                    Text(SettingsWords.limitLeft).tag(CataloguePanel.Limits.left)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            SettingsLine(say("Settings.listLimit")) {
                Picker(say("Settings.listLimit"), selection: Binding { facts?.shownLimit ?? panel.list ?? .week } set: { l in change { $0 = $0.listing(l, macs: macs) } }) {
                    ForEach(PanelChart.List.allCases, id: \.self) { Text(GraphWords.list($0)).tag($0) }
                }.labelsHidden().fixedSize()
            }
            SettingsLine(SettingsWords.order) {
                Picker(SettingsWords.order, selection: Binding { facts?.sort ?? panel.sort ?? .reset } set: { s in let p = MenuLayout.sorting(s, facts, in: panel); Task { await store.arrange(p) } }) {
                    ForEach(PanelChart.Sort.allCases, id: \.self) { Text(SettingsWords.order($0)).tag($0) }
                }.labelsHidden().fixedSize()
            }
            if facts?.sort == .own { OwnOrder() }
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 10) {
                ForEach(CataloguePanel.Detail.allCases, id: \.self) { d in
                    Toggle(detail(d), isOn: Binding { defaults.contains(d) } set: { on in
                        let chosen = CataloguePanel.Detail.allCases.filter { $0 == d ? on : defaults.contains($0) }
                        change { $0.details = chosen }
                    })
                }
            }.toggleStyle(.checkbox).padding(.horizontal, SettingsLook.pad).padding(.vertical, 10)
        }
    }
    private var macs: Int { store.model.fleet?.macs.count ?? 0 }
    private var defaults: [CataloguePanel.Detail] {
        if let d = panel.details { return d }
        let mac = panel.grouped(macs: macs) == .mac
        let duplicate = panel.listGraph(macs: macs) == nil && panel.charts.contains { $0.kind.isLimit && $0.only == nil && $0.drawing == .bars }
        return CataloguePanel.Detail.allCases.filter { d in
            switch d {
            case .bar: !mac && !duplicate
            case .reset: !mac
            case .mac: !mac && panel.size == .comfortable
            case .plan: mac || panel.size == .comfortable
            }
        }
    }
    private func detail(_ d: CataloguePanel.Detail) -> String {
        switch d {
        case .bar: say("Settings.menu.bar")
        case .plan: say("Settings.menu.plan")
        case .reset: say("Settings.menu.reset")
        case .mac: DashWords.mac
        }
    }
    private func change(_ f: (inout CataloguePanel) -> Void) { var p = panel; f(&p); Task { await store.arrange(p) } }
}
