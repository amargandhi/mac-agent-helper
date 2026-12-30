import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Fixed-height rows keep the grip predictable. The choices beneath them belong to the selected graph.
struct MenuGraphs: View {
    @Environment(SettingsStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var still
    /// The panel can open an already visible Settings page at any of its three graphs.
    @MainActor @Observable fileprivate final class Selection { var slot: Int? }
    private static let request = Selection()
    static func edit(_ slot: Int) { request.slot = slot }
    @State private var selected = 0
    @State private var held: Int?
    @State private var pull: CGFloat = 0
    private var charts: [PanelChart] { store.model.panel.charts }
    private var active: Int { max(0, min(selected, charts.count - 1)) }
    private let height: CGFloat = 40

    var body: some View {
        SettingsCard(SettingsWords.graphs) {
            VStack(spacing: 0) {
                ForEach(Array(charts.enumerated()), id: \.offset) { i, c in
                    row(c, i)
                    if i == active, held == nil {
                        GraphChoices(chart: c) { changed in
                            var all = charts; guard all.indices.contains(i) else { return }
                            all[i] = changed; save(all, focus: i)
                        }
                        .padding(.leading, 24)
                        .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 1).padding(.leading, 19) }
                        .padding(.bottom, 6)
                    }
                }
                if charts.count < 3 {
                    Menu {
                        ForEach(PanelChart.Kind.allCases.filter { $0 != .off }, id: \.self) { k in
                            Button(GraphWords.kind(k)) { save(charts + [.fresh(k)], focus: charts.count) }
                        }
                    } label: {
                        Label(GraphWords.add, systemImage: "plus.circle").font(PanelLook.strong).foregroundStyle(.tint)
                            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading).contentShape(.rect)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).padding(.horizontal, SettingsLook.pad)
                }
            }
            if let problem = store.problems[MenuBarTab.key] { ProblemNote(problem).padding(.horizontal, SettingsLook.pad) }
        }
        .onChange(of: Self.request.slot, initial: true) { _, slot in
            if let slot { selected = slot; Self.request.slot = nil }
        }
    }
    private func row(_ c: PanelChart, _ i: Int) -> some View {
        let name = PanelWords.join([GraphWords.kind(c.kind), c.kind.isTotal ? GraphWords.period(c) : nil])
        return HStack(spacing: 7) {
            Menu {
                Button(SettingsWords.moveUp) { move(i, i - 1) }.disabled(i == 0)
                Button(SettingsWords.moveDown) { move(i, i + 1) }.disabled(i == charts.count - 1)
            } label: { Image(systemName: Symbols.reorder).frame(width: 22, height: 28).contentShape(.rect) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).foregroundStyle(PanelLook.quiet)
            .accessibilityLabel(PanelWords.join([SettingsWords.move, name])).disabled(charts.count == 1)
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { g in
                held = i; pull = max(-CGFloat(i) * height, min(CGFloat(charts.count - i - 1) * height, g.translation.height))
            }.onEnded { _ in move(i, i + Int((pull / height).rounded())); held = nil; pull = 0 })
            Button { selected = i } label: {
                HStack(spacing: 8) {
                    Image(systemName: GraphWords.symbol(c.drawing)).frame(width: 18)
                    Text(name).font(PanelLook.name); Spacer(minLength: 0)
                    Text(GraphWords.style(c.drawing, for: c.kind)).font(PanelLook.note).foregroundStyle(PanelLook.quiet)
                }.lineLimit(1).frame(minHeight: height).contentShape(.rect)
            }.buttonStyle(.plain).accessibilityAddTraits(i == active ? .isSelected : [])
            Button { var all = charts; all.remove(at: i); save(all, focus: active > i ? active - 1 : active) } label: {
                Image(systemName: "minus.circle").frame(width: 28, height: 28).contentShape(.rect)
            }.buttonStyle(.plain).foregroundStyle(PanelLook.quiet).help(GraphWords.hide).accessibilityLabel(PanelWords.join([GraphWords.hide, name]))
        }
        .padding(.horizontal, 8).frame(height: height)
        .background(.tint.opacity(i == active ? 0.10 : 0), in: .rect(cornerRadius: 8)).padding(.horizontal, 4)
        .offset(y: held == i && !still ? pull : 0).zIndex(held == i ? 1 : 0)
        .accessibilityActions {      // only the ways it can go
            if i > 0 { Button(SettingsWords.moveUp) { move(i, i - 1) } }
            if i < charts.count - 1 { Button(SettingsWords.moveDown) { move(i, i + 1) } }
        }
    }
    private func move(_ i: Int, _ to: Int) {
        var all = charts
        guard i != to, all.indices.contains(i), all.indices.contains(to) else { return }
        let item = all.remove(at: i); all.insert(item, at: to); save(all, focus: to, said: SettingsWords.movedTo(GraphWords.kind(item.kind), to + 1, all.count))
    }
    /// `said` is spoken once it is kept: a move the helper does not keep is put back.
    private func save(_ all: [PanelChart], focus: Int, said: String? = nil) {
        var p = store.model.panel; p.charts = all; selected = focus
        Task { if await store.arrange(p), let said { AccessibilityNotification.Announcement(said).post() } }
    }
}

private struct GraphChoices: View {
    @Environment(SettingsStore.self) private var store
    let chart: PanelChart, pick: (PanelChart) -> Void
    private var hasMacs: Bool { (store.model.fleet?.macs.count ?? 0) > 1 }
    private var kind: PanelChart.Split { chart.kind.isLimit ? .account : chart.kind == .cpu ? .mac : chart.by }
    var body: some View {
        VStack(spacing: 0) {
            line(say("Field.menubar.chart"), chart.kind, PanelChart.Kind.allCases.filter { $0 != .off }, GraphWords.kind) { c, k in
                let isNew = !c.kind.isLimit && k == .week; c.select(k); if isNew { c.draw(.lines) }
            }
            if chart.styles.count > 1 {
                line(GraphWords.type, chart.drawing, chart.styles, { GraphWords.style($0, for: chart.kind) }) { $0.draw($1) }
            }
            if chart.kind.isTotal {
                if chart.drawing != .year {
                    line(say("Field.menubar.chart_period"), chart.period, PanelChart.Period.allCases, GraphWords.period) { c, period in
                        c.period = period; c.select(c.kind)
                    }
                }
                line(say("Field.menubar.chart_by"), chart.by, PanelChart.Split.allCases, GraphWords.split) { $0.split($1) }
            }
            if hasMacs || chart.macs == .this {
                line(say("Field.menubar.chart_macs"), chart.macs, PanelChart.Macs.allCases, { $0 == .all ? PanelWords.allMacs : GraphWords.thisMac }) { c, macs in
                    c.macs = macs; if kind == .mac { c.only = nil }
                }
            }
            if kind != .total && !(kind == .mac && chart.macs == .this) { selection }
        }
    }
    private func line<T: Hashable>(_ title: String, _ current: T, _ all: [T], _ word: @escaping (T) -> String, change: @escaping (inout PanelChart, T) -> Void) -> some View {
        SettingsLine(title) {
            Picker(title, selection: Binding { current } set: { v in var c = chart; change(&c, v); pick(c) }) {
                ForEach(all, id: \.self) { Text(word($0)).tag($0) }
            }.labelsHidden().fixedSize()
        }
    }
    private var items: [MenuItemRow] {
        let m = store.model
        switch kind {
        case .provider: return Provider.allCases.map { .init(id: $0.rawValue, title: $0.title) }
        case .mac: return (m.fleet?.macs ?? []).map(MenuItemRow.mac)
        case .account:
            return (store.facts?.accounts ?? []).filter { a in
                !chart.kind.isLimit || (!(m.panel.hidden["usage"] ?? []).contains(a.id) && (chart.macs == .all || a.places.contains(m.me?.id ?? "")))
            }.map { .init(id: $0.id, title: PanelWords.join([$0.provider.title, $0.name])) }
        case .project, .model:
            guard let q = chart.query(zone: TimeZone.current.identifier), let r = m.graph?.result(q)?.report else { return [] }
            return r.rows.filter { !$0.id.isEmpty }.map { .init(id: kind.selectionID($0.id), title: HelperCore.Text.safe($0.title, max: 60)) }
        case .total: return []
        }
    }
    private var selection: some View {
        let all = items, ids = Array((chart.only ?? []).prefix(chart.drawing == .year ? 1 : 4)), title = GraphWords.split(kind)
        let names = ids.map { id in all.first { $0.id == id }?.title ?? PanelWords.unknown }
        return SettingsLine(title) {
            Menu {
                Button(DashWords.all) { var c = chart; c.only = nil; pick(c) }
                Divider()
                ForEach(all) { r in
                    Toggle(r.title, isOn: Binding { ids.contains(r.id) } set: { on in
                        var c = chart
                        let new = (chart.drawing == .year ? [] : ids.filter { $0 != r.id }) + (on ? [r.id] : [])
                        c.only = new.isEmpty ? nil : new; pick(c)
                    }).disabled(ids.count >= 4 && !ids.contains(r.id))
                }
            } label: { Text(names.isEmpty ? DashWords.all : PanelWords.list(names)).lineLimit(1).truncationMode(.tail) }
            .frame(maxWidth: 194, alignment: .trailing).disabled(all.isEmpty && ids.isEmpty).accessibilityLabel(title)
        }
    }
}
extension GraphWords {
    static func symbol(_ s: PanelChart.Style) -> String {
        switch s { case .bars: "chart.bar"; case .rings: "circle.dashed"; case .lines: "chart.xyaxis.line"; case .stacked: "chart.bar.fill"; case .running: "chart.line.uptrend.xyaxis"; case .year: "square.grid.3x3.fill" }
    }
}
