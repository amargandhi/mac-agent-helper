import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Fallback controls for custom layouts that have no combined list header.
struct PanelViews: View {
    let store: PanelStore
    var body: some View {
        if store.offersArrange || store.offersWeek {
            VStack(alignment: .leading, spacing: 4) {
                // Words while both have the room, then the same pictures as in Settings.
                ViewThatFits(in: .horizontal) {
                    row(.full)
                    row(.short)
                    row(.symbols)
                }
                PanelProblem(store: store, row: "arrange")
            }
            .padding(.horizontal, PanelLook.edge).padding(.top, store.isShort ? 4 : 6).padding(.bottom, 2)
            .allowsHitTesting(!store.isInert)
        }
    }
    enum Labels { case full, short, symbols }
    func row(_ labels: Labels) -> some View {
        @Bindable var store = store
        return HStack(spacing: 8) {
            if store.offersArrange {
                Picker(PanelWords.arrange, selection: $store.arrangement) { Text(PanelWords.byAccount).tag(CataloguePanel.Group.account); Text(PanelWords.byMac).tag(CataloguePanel.Group.mac) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().modifier(PanelRing(isOn: store.cursor == .arrange)).help(PanelWords.arrange)
            }
            Spacer(minLength: 0)
            if store.offersWeek { styles(labels) }
        }
        .controlSize(labels == .full ? .regular : .small)
    }
    func styles(_ labels: Labels) -> some View {
        @Bindable var store = store
        return Picker(GraphWords.weekly, selection: $store.weekStyle) { segment(.lines, labels); segment(.rings, labels) }
            .pickerStyle(.segmented).labelsHidden().fixedSize().disabled(store.actions.busy.contains("graph"))
            .modifier(PanelRing(isOn: store.cursor == .weekly)).help(GraphWords.weekly)
    }
    @ViewBuilder private func segment(_ s: PanelChart.Style, _ labels: Labels) -> some View {
        let name = s == .lines ? GraphWords.weeklyLines : GraphWords.style(s)
        switch labels {
        case .full: Text(name).tag(Optional(s))
        case .short: Text(GraphWords.style(s)).accessibilityLabel(name).tag(Optional(s))
        case .symbols: Image(systemName: GraphWords.symbol(s)).accessibilityLabel(name).tag(Optional(s))
        }
    }
}
/// By account or by Mac: two sides of one list. At its end, once for the whole list, what the figures are.
struct PanelArrange: View {
    let store: PanelStore, end: String?
    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Picker(PanelWords.arrange, selection: $store.arrangement) { Text(PanelWords.byAccount).tag(CataloguePanel.Group.account); Text(PanelWords.byMac).tag(CataloguePanel.Group.mac) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().allowsHitTesting(!store.isInert).modifier(PanelRing(isOn: store.cursor == .arrange)).id(PanelStop.arrange)
                Spacer(minLength: 0)
                if let end { PanelColumn(store: store, text: end, short: store.limitShort) }
            }
            PanelProblem(store: store, row: "arrange")
        }
        .padding(.horizontal, PanelLook.pad).padding(.vertical, 2)
    }
}
