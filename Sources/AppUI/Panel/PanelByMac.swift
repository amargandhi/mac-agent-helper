import AppKit
import SwiftUI
import HelperCore

/// Each Mac with the accounts signed in on it, then any account on none of them that still needs a look.
struct PanelByMac: View, Equatable {
    let store: PanelStore, rows: PanelPicture.Rows<PanelPicture.MacGroup>, others: [PanelPicture.Account], showsGraphs: Bool
    @Environment(\.panelSizes) private var sizes
    nonisolated static func == (a: Self, b: Self) -> Bool { a.store === b.store && a.rows == b.rows && a.others == b.others && a.showsGraphs == b.showsGraphs }
    var body: some View {
        let shown = rows.shown(store.whole.contains(.macs))
        VStack(alignment: .leading, spacing: sizes.group) {
            VStack(alignment: .leading, spacing: 0) {
                if !shown.isEmpty { PanelHeading(PanelWords.macs, end: shown.contains { $0.mac.space != nil } ? PanelWords.roomForAnother : nil, overOpeners: true) }
                ForEach(shown) { g in
                    // A line between two Macs, so the list reads as Macs and not as one long directory. Two that are folded are rows, close together, and an open one has an edge of its own.
                    if let last = shown.last(where: { shown.firstIndex(of: $0)! < shown.firstIndex(of: g)! }) { Rectangle().fill(Color.primary.opacity(store.openMac == g.id || store.openMac == last.id ? 0 : 0.08)).frame(height: 1).padding(.horizontal, PanelLook.pad).padding(.vertical, store.isFolded(g) && store.isFolded(last) ? min(3, sizes.group) : sizes.group) }
                    PanelMacGroup(store: store, group: g, showsGraphs: showsGraphs)
                }
            }
            PanelFold(store: store, list: .usage, count: store.groupedAccountCount, most: store.accounts.most, what: PanelWords.allAccounts)
            PanelFold(store: store, list: .macs, count: rows.all.count, most: rows.most, what: PanelWords.allMacsWord)
            if !others.isEmpty {
                VStack(alignment: .leading, spacing: 2) { PanelHeading(PanelWords.otherAccounts); ForEach(others) { PanelAccountRow(store: store, account: $0, showsGraphs: showsGraphs) } }
            }
        }
    }
}
/// A click on the Mac shows its agents by name. The accounts under it open in place as they do anywhere.
/// From four Macs on only this one is unfolded, so that the list still fits a small screen. The others are a row each, with a sign for whose accounts they have, and a click unfolds them.
private struct PanelMacGroup: View {
    let store: PanelStore, group: PanelPicture.MacGroup, showsGraphs: Bool
    private var isOpen: Bool { store.openMac == group.id }
    var body: some View {
        let isFolded = store.isFolded(group), agents = store.isShort ? PanelPicture.Rows(all: group.agents.all, most: min(1, group.agents.most)) : group.agents, hasBoth = !agents.all.isEmpty && !group.accounts.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            PanelMacRow(store: store, mac: group.mac, work: group.work, agents: group.working, isOpen: isOpen, accounts: isFolded ? group.accounts : [], stop: isFolded ? group.stop : nil).accessibilityValue(isOpen ? PanelWords.expanded : PanelWords.collapsed).accessibilityAddTraits(.isHeader)
            Unfolds(isOpen: isOpen) {
                VStack(alignment: .leading, spacing: 0) {
                    if hasBoth { PanelInnerHeading(PanelWords.agents) }
                    ForEach(agents.shown(store.whole.contains(.agents))) { PanelAgentRow(store: store, agent: $0, isNested: true).transition(.row) }
                    PanelFold(store: store, list: .agents, count: agents.all.count, most: agents.most, what: PanelWords.allAgents)
                    if hasBoth { PanelInnerHeading(PanelWords.accounts).padding(.top, 10) }
                }
            }
            Unfolds(isOpen: !isFolded) { VStack(alignment: .leading, spacing: 0) { ForEach(store.shownAccounts(group)) { PanelAccountRow(store: store, account: $0, mac: group.id, showsGraphs: showsGraphs) } } }
            ForEach(group.signIns) { PanelSignIn(store: store, it: $0, isUnderMac: !isFolded) }
            Unfolds(isOpen: isOpen) { ways }
        }
        .background(OpenGround(isOpen: isOpen))      // the same ground as an open account has, so it is seen where the open Mac ends
    }
    /// What can be done with the Mac itself, after all that is on it.
    private var ways: some View {
        HStack(spacing: 4) {
            Button(PanelWords.showMac) { store.activate(.showMac(group.id)) }.fixedSize().modifier(PanelRing(isOn: store.cursor == .showMac(group.id))).id(PanelStop.showMac(group.id))
            IconButton(PanelWords.macOptions, symbol: Symbols.more) { store.activate(.macOptions(group.id)) }
                .modifier(PanelRing(isOn: store.cursor == .macOptions(group.id))).id(PanelStop.macOptions(group.id)).onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { store.places[.macOptions(group.id)] = $0 }.spot("mac dots", store)
        }
        .padding(.leading, PanelLook.pad + 34).padding(.top, 8).padding(.bottom, 12)
    }
}
/// Which part of an open Mac this is. An agent and an account look alike otherwise.
private struct PanelInnerHeading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(PanelLook.quiet).padding(.leading, PanelLook.pad + 33).padding(.top, 2).padding(.bottom, 3).accessibilityAddTraits(.isHeader) }
}
