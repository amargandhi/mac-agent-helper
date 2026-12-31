import SwiftUI
import HelperCore

/// The menu bar panel: what needs the owner, then the parts the owner's layout names, in that order, then the footer.
public struct PanelRoot: View {
    let store: PanelStore
    public static let corner = PanelLook.panelCorner
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var isSolid
    public init(store: PanelStore) { self.store = store }
    @State private var foot: CGFloat = 40
    @State private var head: CGFloat = 0
    /// Only when it is more than the screen has room for. While the panel grows it is taller than its window for a moment, which is no reason for a scroll bar.
    @State private var isLong = false
    /// The window is on its way to a taller list. Its last lines go soft, so that no word is sliced by the footer. At rest nothing is.
    @State private var isCut = false
    /// The same while the list gets shorter: the footer comes up over lines that are still on their way, and the list has its last height already.
    @State private var isMoving = false
    public var body: some View {
        PanelStack(maxHeight: store.room, width: store.width, isTied: store.isUnfolding) {
            VStack(spacing: 0) {
                // By account or by Mac first, with what the figures are beside it: the rest of the panel follows from that choice.
                VStack(spacing: 0) {
                    if store.arranged != nil { PanelArrange(store: store, end: store.column).padding(.horizontal, PanelLook.inset).padding(.top, PanelLook.inset) }
                    else { PanelViews(store: store) }
                }
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { head = $0 }
                ScrollViewReader { reader in
                    ScrollView {
                        let most = max(80, store.room - foot) - head
                        // Never wider than the panel, whatever one part of it would like: the rest would be pushed aside.
                        PanelMiddle(store: store).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).onGeometryChange(for: Bool.self, of: { $0.size.height > most + 0.5 }) { isLong = $0 }
                    }
                    .scrollBounceBehavior(.basedOnSize).scrollIndicators(isLong ? .automatic : .never)
                    .onScrollGeometryChange(for: Bool.self, of: { $0.contentSize.height > $0.containerSize.height + 1 }) { _, now in isCut = now }
                    .onChange(of: store.moves) { var t = Transaction(); t.disablesAnimations = true; withTransaction(t) { isMoving = true } }      // soft at once: fading in, it would come after the lines it is for
                    .task(id: store.moves) { if store.moves > 0 { try? await Task.sleep(for: .milliseconds(260)); if !Task.isCancelled { withAnimation(.easeOut(duration: 0.1)) { isMoving = false } } } }
                    .mask { VStack(spacing: 0) { Rectangle(); SoftEdge(isSoft: (isCut || isMoving) && !isLong, height: 20) } }
                    .onChange(of: store.cursor) { if let c = store.cursor { reader.scrollTo(c) } }
                    .onChange(of: store.reveals) { if let s = store.openStop { reader.scrollTo(s, anchor: .top) } }
                }
            }
            // What asks for the person and what went wrong stand together over the footer, always in sight however long the list is.
            VStack(spacing: 0) { PanelBottom(store: store); PanelControls(store: store) }.onGeometryChange(for: CGFloat.self, of: \.size.height) { foot = $0 }
        }
        .font(PanelLook.name).environment(\.panelSizes, .init(isCompact: store.framePart.layout.isCompact, isShort: store.isShort))
        .frame(maxHeight: .infinity, alignment: .top)
        .background(PanelLook.backing(dark: scheme == .dark, solid: isSolid))
    }
}
struct PanelMiddle: View {
    let store: PanelStore
    @Environment(\.panelSizes) private var sizes
    var body: some View {
        let p = store.picture
        VStack(alignment: .leading, spacing: sizes.gap) {
            if let n = store.news, p.alert == nil, store.awoken == nil { PanelNewsLine(news: n, plays: !store.isNewsStill).transition(store.isArriving ? AnyTransition.identity : AnyTransition(.row)) }
            if let r = store.reset, p.alert == nil, store.awoken == nil { PanelResetLine(play: r, plays: !store.isNewsStill, frozen: store.resetFrame).transition(store.isArriving ? AnyTransition.identity : AnyTransition(.row)) }
            // Both sides are one part, so the switch stays itself and only the rows change places.
            let above = store.graph == nil ? nil : store.graphPlace.map { $0 == store.arranged ? .usage : $0 }
            if above == nil { graphs }
            ForEach(store.parts.filter { $0 != .history }.map { $0 == store.arranged ? .usage : $0 }, id: \.self) { s in
                if s == above { graphs }
                if s == .usage, store.arranged != nil { list(p) } else { part(s, p) }
                if s == .usage { PanelAllowances(rows: p.allowances, left: p.layout.left) }
            }
            if !p.snoozed.isEmpty { PanelSnoozed(store: store, items: p.snoozed) }
            if store.isBare { Text(PanelWords.nothingToShow).foregroundStyle(PanelLook.quiet).frame(maxWidth: .infinity).padding(.vertical, 20) }
        }
        .environment(\.faceLooks, store.awoken != nil)
        .padding(.horizontal, PanelLook.inset).padding(.top, PanelLook.inset + 2).padding(.bottom, sizes.gap)
    }
    @ViewBuilder private var graphs: some View {
        let above = store.graphsAbove
        if !above.isEmpty {
            // Another one is added at the head of the last, so no empty line is kept under them for a button that is not seen.
            VStack(alignment: .leading, spacing: sizes.gap) {
                ForEach(above, id: \.slot) { PanelGraph(store: store, graph: $0.graph, slot: $0.slot, adds: store.offersAnotherGraph && $0.slot == above.last?.slot) }
            }
            .padding(.bottom, 4)
        }
    }
    /// The list with two sides. Its head stays where it is while the rows under it change places.
    private func list(_ p: PanelPicture) -> some View {
        VStack(alignment: .leading, spacing: sizes.gap) {
            if store.isByMac { PanelByMac(store: store, rows: store.groups, others: p.others, showsGraphs: p.layout.showsGraphs).transition(.handOver) }
            else { PanelAccounts(store: store, rows: store.accounts, phase: p.phase, signIns: p.signIns, title: nil, end: nil, showsGraphs: p.layout.showsGraphs, hasBars: !hasGraphBars(p)).transition(.handOver) }
        }
    }
    /// The graph has a bar for each account, so the rows under it need none of their own.
    private func hasGraphBars(_ p: PanelPicture) -> Bool { store.limitList == nil && store.graphsAbove.contains { let c = $0.graph.chart; return c.kind.isLimit && c.drawing == .bars && c.only == nil && !$0.graph.bars.isEmpty } }
    @ViewBuilder private func part(_ s: CataloguePanel.Section, _ p: PanelPicture) -> some View {
        switch s {
        case .usage: PanelAccounts(store: store, rows: store.accounts, phase: p.phase, signIns: p.signIns, title: PanelWords.accounts, end: store.column, showsGraphs: p.layout.showsGraphs, hasBars: !hasGraphBars(p))
        case .agents: PanelAgents(store: store, rows: store.agents, note: p.agentsNote)
        case .macs: PanelMacs(store: store, rows: store.macs)
        case .history: if let h = p.history { PanelHistoryRow(store: store, history: h, isSaid: p.alert?.issue == .backup || p.alert != nil && h.isCounted, isSecond: p.alert != nil) }
        case .today: if let s = p.spend { PanelSpend(store: store, spend: s) }
        case .storage: if let l = p.storage { PanelLineRow(store: store, stop: .storage, line: l) }
        case .backups: if let l = p.backups { PanelLineRow(store: store, stop: .backups, line: l) }
        default: EmptyView()
        }
    }
}
private struct Pale: ViewModifier { let ink: Double; func body(content: Content) -> some View { content.opacity(ink) } }
extension AnyTransition {
    /// One side is gone at once and the other stands in its place, a little pale for a tenth of a second. Two lists that fade through each other cannot be read, however short it is.
    @MainActor static var handOver: AnyTransition { asymmetric(insertion: Motion.isStill ? .identity : .modifier(active: Pale(ink: 0.6), identity: Pale(ink: 1)).animation(.easeOut(duration: 0.1)), removal: .identity) }
}
/// The words under a list that is cut short, and the way back.
struct PanelFold: View {
    let store: PanelStore, list: CataloguePanel.List, count: Int, most: Int, what: String
    var body: some View {
        if count > most { PanelLink(store: store, stop: .all(list), text: store.whole.contains(list) ? PanelWords.showFewer : PanelWords.showAll(count, what)).padding(.leading, PanelLook.pad + 26) }
    }
}
// Each part is given only what it draws, so a change in one leaves the others as they are.
private struct PanelAccounts: View, Equatable {
    let store: PanelStore, rows: PanelPicture.Rows<PanelPicture.Account>, phase: PanelPicture.Phase, signIns: [PanelPicture.SignIn], title: String?, end: String?, showsGraphs: Bool, hasBars: Bool
    nonisolated static func == (a: Self, b: Self) -> Bool { a.store === b.store && a.rows == b.rows && a.phase == b.phase && a.signIns == b.signIns && a.title == b.title && a.end == b.end && a.showsGraphs == b.showsGraphs && a.hasBars == b.hasBars }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            switch phase {
            case .reading: VStack(spacing: 4) { RowShape(); RowShape(); RowShape() }.padding(.horizontal, 2).accessibilityElement(children: .ignore).accessibilityLabel(PanelWords.checkingAccounts)
            case .noAccounts: PanelNoAccounts(store: store)
            case .ready: if !rows.all.isEmpty || !signIns.isEmpty {
                if let title { PanelHeading(title, end: end, menu: store) }
                ForEach(rows.shown(store.whole.contains(.usage))) { PanelAccountRow(store: store, account: $0, showsGraphs: showsGraphs, hasBar: hasBars).transition(.row) }
                PanelFold(store: store, list: .usage, count: rows.all.count, most: rows.most, what: PanelWords.allAccounts)
                ForEach(signIns) { PanelSignIn(store: store, it: $0) }
            }
            }
        }
    }
}
private struct PanelAgents: View, Equatable {
    let store: PanelStore, rows: PanelPicture.Rows<PanelPicture.Agent>, note: String
    nonisolated static func == (a: Self, b: Self) -> Bool { a.store === b.store && a.rows == b.rows && a.note == b.note }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeading(PanelWords.agents, end: note)
            ForEach(rows.shown(store.whole.contains(.agents))) { PanelAgentRow(store: store, agent: $0).transition(.row) }
            PanelFold(store: store, list: .agents, count: rows.all.count, most: rows.most, what: PanelWords.allAgents)
        }
    }
}
private struct PanelMacs: View, Equatable {
    let store: PanelStore, rows: PanelPicture.Rows<PanelPicture.Mac>
    nonisolated static func == (a: Self, b: Self) -> Bool { a.store === b.store && a.rows == b.rows }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeading(PanelWords.macs, end: rows.all.contains { $0.space != nil } ? PanelWords.roomForAnother : nil)
            ForEach(rows.shown(store.whole.contains(.macs))) { PanelMacRow(store: store, mac: $0).transition(.row) }
            PanelFold(store: store, list: .macs, count: rows.all.count, most: rows.most, what: PanelWords.allMacsWord)
        }
    }
}
/// Over the footer: a chat that asks for the person, the way to undo, the chats of today with anything wrong in saving them, readings that may be old, and the way to a graph.
private struct PanelBottom: View {
    let store: PanelStore
    @Environment(\.panelSizes) private var sizes
    var body: some View {
        let p = store.alertPart, alert = p.alert ?? store.awoken
        let history = store.parts.contains(.history) ? store.picture.history : nil
        let note = store.isInert || store.refreshingUsage ? nil : store.model.usageRefreshNote
        if alert != nil || store.actions.undo != nil || history != nil || note != nil || store.offersGraph {
            VStack(alignment: .leading, spacing: sizes.gap) {
                if let a = alert {
                    if a.issue == .helper, !store.model.isUnreadable { PanelHelperCard(store: store, alert: a, isBack: p.alert == nil).id(a.id).transition(.row) } else { PanelAlertView(store: store, alert: a, count: p.alerts).id(a.id).transition(.row) }
                }
                PanelUndoLine(store: store)
                if let h = history { PanelHistoryRow(store: store, history: h, isSaid: p.alert?.issue == .backup || p.alert != nil && h.isCounted, isSecond: p.alert != nil) }
                if let note { Text(note).font(PanelLook.second).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true).padding(.horizontal, PanelLook.pad) }
                if store.offersGraph { PanelAddGraph(store: store) }
            }
            .environment(\.faceLooks, store.awoken != nil)
            .padding(.horizontal, PanelLook.inset).padding(.top, 6).padding(.bottom, 6)
            .overlay(alignment: .top) { Rectangle().fill(.primary.opacity(0.08)).frame(height: 1).padding(.horizontal, PanelLook.edge) }
        }
    }
}
/// Where the graph would be nobody looks for it any more, so it is offered as the last line of what the panel shows, and not among the buttons of the footer.
private struct PanelAddGraph: View {
    let store: PanelStore
    var body: some View {
        PanelRow(store: store, stop: .addGraph) {
            HStack(spacing: PanelLook.iconGap) { Image(systemName: "chart.xyaxis.line").frame(width: 24); Text(GraphWords.add) }
                .font(PanelLook.name).foregroundStyle(PanelLook.quiet).padding(.horizontal, PanelLook.pad).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { store.places[.addGraph] = $0 }
    }
}
/// Work well done: the face is glad for a moment beside one line, and both are gone when the panel is next opened.
private struct PanelNewsLine: View {
    let news: GoodNews, plays: Bool
    var body: some View {
        HStack(spacing: 10) { LiveFace(news.act, side: 36, plays: plays); Text(news.words).font(PanelLook.innerName).lineLimit(2).fixedSize(horizontal: false, vertical: true); Spacer(minLength: 0) }
            .padding(.horizontal, PanelLook.pad).padding(.vertical, 6).accessibilityElement(children: .combine)
    }
}
/// First run: the one next step.
private struct PanelNoAccounts: View {
    let store: PanelStore
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(PanelWords.noAccounts).font(.headline)
                Text(PanelWords.signInFirst).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true)
                Button(PanelWords.showAccounts) { store.activate(.setUp) }.buttonStyle(.borderedProminent)
                    .modifier(PanelRing(isOn: store.cursor == .setUp)).padding(.top, 8).id(PanelStop.setUp)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // At most one face: a need above has the word then.
            if store.alertPart.alert == nil { LiveFace(.noAccounts, side: 64, toward: .init(dx: -0.9, dy: 0.7)).padding(.trailing, 8) }
        }
        .padding(PanelLook.pad).frame(maxWidth: .infinity, alignment: .leading)
    }
}
