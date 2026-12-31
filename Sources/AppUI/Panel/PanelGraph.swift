import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// The graph above the list: every account's limit beside the others, or how much was used so far. Its title is the menu that changes it, and a click on it opens the page it is about.
struct PanelGraph: View {
    let store: PanelStore, graph: PanelPicture.Graph
    var slot = 0
    /// The last of them has the way to one more.
    var adds = false
    @State private var saver = ReplaySaver()
    private var cursor: ChartCursor { store.cursors[slot] }
    var body: some View {
        Held(cursor: cursor, value: self) { $0.content }
            .onChange(of: graph.chart) { clear() }.onDisappear { clear() }
    }
    private var content: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 2) {
                title
                // Beside the name, not before the figure: "+ 0" would be read as an amount.
                if adds { PanelFootButton(store: store, stop: .addAnotherGraph, name: GraphWords.add) { Image(systemName: "plus").font(.system(size: 13, weight: .medium)) }.fixedSize() }
                Spacer(minLength: 4)
                // In a replay its own words need the room.
                if !cursor.replay.isOn { ReplaySaveButton(picks: store.picks(graph), saver: saver) }
                if let t = graph.total, !t.lines.isEmpty { ReplayButton(cursor: cursor, of: graph.title).modifier(PanelRing(isOn: store.cursor == .replay(slot))).id(PanelStop.replay(slot)) }
                end
            }
            .frame(minHeight: 24)
            SavedGraphLine(saver: saver).padding(.horizontal, PanelLook.pad)
            picture
            if let notes = graph.total?.priceNotes, !notes.isEmpty {
                Text(notes.joined(separator: "\n")).font(ChartType.small).foregroundStyle(PanelLook.quiet).padding(.horizontal, PanelLook.pad)
            }
            if let t = graph.asOf { Text(t).font(ChartType.axis).foregroundStyle(PanelLook.quiet).lineLimit(1).padding(.leading, PanelLook.pad) }
        }
        .padding(.bottom, 2)
    }
    private func clear() { cursor.replay.stop(); cursor.clear(); cursor.preview = nil }
    private var title: some View {
        PanelRow(store: store, stop: .menu(slot)) {
            HStack(spacing: 4) {
                Text(graph.title).font(PanelLook.heading).lineLimit(2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(PanelLook.quiet).padding(.leading, PanelLook.pad).padding(.trailing, 4).frame(minHeight: 28)
        }
        .help(graph.chart.kind == .cost ? PanelWords.costNote : GraphWords.change)
        .accessibilityLabel(PanelWords.join([GraphWords.change, graph.title]))
        .accessibilityValue(PanelWords.join([GraphWords.style(graph.chart.drawing, for: graph.chart.kind), graph.chart.kind.isTotal ? GraphWords.split(graph.chart.by) : nil, graph.activity?.figure ?? graph.total?.figure, graph.chart.kind == .cost ? PanelWords.costNote : nil]))
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { store.places[.menu(slot)] = $0 }
    }
    /// What the figures are; under the pointer, the moment or the reset it is about.
    @ViewBuilder private var end: some View {
        Group {
            if let activity = graph.activity {
                Text(activity.figure).font(PanelLook.rowName)
            } else if let t = graph.total {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if graph.chart.drawing != .running, let x = cursor.at, t.intervalCount > 0, !t.keepHeadline {
                        let i = t.index(x)
                        if !cursor.replay.isOn { Text(t.label(i)).font(PanelLook.second).foregroundStyle(PanelLook.quiet) }
                        Text(t.intervalValue(t.whole, at: i, kind: graph.chart.kind)).font(PanelLook.rowName)
                    } else if graph.chart.drawing == .running, !t.keepHeadline, let x = place(t) {
                        // In a replay the moment is written by the head of the lines.
                        if !cursor.replay.isOn { Text(t.isHourly ? PanelWords.clock(t.date(x)) : Figures.day(t.date(max(0, x - 1e-6)), now: t.to)).font(PanelLook.second).foregroundStyle(PanelLook.quiet) }
                        Text(GraphWords.value(t.whole.reading(at: x), graph.chart.kind)).font(PanelLook.rowName)
                    } else { CountingText(t.figure, value: t.whole.total).font(PanelLook.rowName) }
                }
            } else if store.graphSlot == slot, let b = graph.bars.first(where: { $0.id == store.graphBar }), let w = b.time { Text(w).font(PanelLook.second).foregroundStyle(PanelLook.quiet) }
        }
        .monospacedDigit().lineLimit(1).fixedSize(horizontal: true, vertical: false).layoutPriority(1).padding(.trailing, PanelLook.pad).accessibilityHidden(true)
    }
    private func place(_ t: PanelPicture.Graph.Total) -> Double? { cursor.at.map { x in t.whole.points.last { $0.x <= x + 1e-9 }?.x ?? t.whole.points.first?.x ?? 0 } }

    @ViewBuilder private var picture: some View {
        if let activity = graph.activity {
            ActivityYear(picture: activity, title: graph.title, compact: true, preview: store.model.isPreview) { _ in store.activate(.plot(slot)) }
                .modifier(GraphPress(store: store, slot: slot))
        } else if graph.chart.drawing == .year {
            Group {
                if graph.isWaiting { ActivityWaiting(compact: true) }
                else { Text(DashWords.eventsFailed).font(PanelLook.second).foregroundStyle(PanelLook.quiet) }
            }.modifier(GraphPress(store: store, slot: slot))
        } else if let t = graph.total {
            let rows = t.legendRows(graph.chart, width: store.width - 2 * PanelLook.edge)
            if graph.chart.drawing != .running, !t.lines.isEmpty, t.intervalCount > 0 {
                PanelIntervals(total: t, chart: graph.chart, cursor: cursor, legendRows: rows).modifier(GraphPress(store: store, slot: slot))
            } else if RunningChart.isEnough(t.lines) {
                RunningChart(id: "panel.graph.\(slot).\(graph.chart)", lines: t.lines, caption: "", ticks: t.ticks, question: UsageText.question, finding: PanelWords.join([graph.title, t.figure]), height: PanelPicture.Graph.Total.plotHeight + RunningChart.air + 22 * CGFloat(rows), showsFigure: false, showsReplay: false, nameLines: rows,
                             figure: { GraphWords.value($0, graph.chart.kind) }, time: { t.isHourly ? PanelWords.clock(t.date($0)) : Figures.day(t.date(max(0, $0 - 1e-6)), now: t.to) }, cursor: cursor)
                    .modifier(GraphPress(store: store, slot: slot))
            } else {
                PanelLink(store: store, stop: .plot(slot), text: DashWords.showUsage).padding(.leading, PanelLook.pad - 8)      // its words stand under the title
            }
        } else if graph.isWaiting {
            RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(0.035)).frame(height: 86).overlay { Text(DashWords.readingGraph).font(ChartType.small).foregroundStyle(PanelLook.quiet) }.modifier(GraphPress(store: store, slot: slot))
        } else if !graph.processors.isEmpty {
            VStack(spacing: 5) {
                ForEach(graph.processors) { m in
                    HStack(spacing: 8) {
                        Text(m.name).lineLimit(1).truncationMode(.middle).frame(width: 84, alignment: .leading).help(m.fullName)      // two names often differ only at their end
                        LimitBar(used: m.share, colour: .accentColor, height: 6)
                        if let old = m.asOf { Text(old).foregroundStyle(PanelLook.quiet).lineLimit(1).fixedSize() }
                        Text(m.share.map { Figures.percent($0) } ?? PanelWords.unknown).monospacedDigit().lineLimit(1).fixedSize().frame(minWidth: 36, alignment: .trailing)
                    }.font(ChartType.small).accessibilityElement(children: .combine)
                }
            }.modifier(GraphPress(store: store, slot: slot))
        } else if graph.bars.isEmpty {
            Text(graph.chart.kind.isLimit ? GraphWords.noLimit : PanelWords.notCounted).font(PanelLook.second).foregroundStyle(PanelLook.quiet).modifier(GraphPress(store: store, slot: slot))
        } else {
            Group {
                if Self.pages(graph.chart) || graph.places.isEmpty { limits(graph.bars, title: graph.title) }
                else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(graph.places) { place in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(place.name).font(PanelLook.heading).foregroundStyle(PanelLook.quiet).lineLimit(1).truncationMode(.middle)
                                    .padding(.horizontal, PanelLook.pad).accessibilityAddTraits(.isHeader)
                                if place.bars.isEmpty { Text(GraphWords.noLimit).font(PanelLook.second).foregroundStyle(PanelLook.quiet).padding(.horizontal, PanelLook.pad) }
                                else { limits(place.bars, title: PanelWords.join([graph.title, place.name]), hasAxis: place.id == graph.places.last(where: { !$0.bars.isEmpty })?.id) }
                            }
                        }
                    }
                }
            }
            .modifier(PanelRing(isOn: store.cursor == .plot(slot))).id(PanelStop.plot(slot))
        }
    }
    /// The week as rings or lines is one row of pages: the rings, the lines lined up by reset, then each account. Side by side stays as it is.
    static func pages(_ c: PanelChart) -> Bool { c.kind == .week && (c.drawing == .rings || c.drawing == .lines) }
    /// The same limit of some accounts, in the way that was chosen.
    @ViewBuilder private func limits(_ bars: [PanelPicture.Graph.Bar], title: String, hasAxis: Bool = true) -> some View {
        if Self.pages(graph.chart) { WeekPages(store: store, bars: bars, slot: slot, opensOnLines: graph.chart.drawing == .lines) }
        else if graph.chart.drawing == .rings { LimitRings(store: store, bars: bars, slot: slot).padding(.vertical, 3).padding(.horizontal, PanelLook.pad) }
        else { GraphRows(store: store, bars: bars, title: title, slot: slot) }
    }
}

/// Two rows per page on the same columns, both from the left. Extra accounts remain available by scrolling horizontally.
struct LimitRings: View {
    let store: PanelStore, bars: [PanelPicture.Graph.Bar], slot: Int
    var body: some View {
        if bars.count <= 8 { page(bars[...]) }
        else {
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(stride(from: 0, to: bars.count, by: 8)), id: \.self) { start in
                        page(bars[start...].prefix(8)).containerRelativeFrame(.horizontal)
                    }
                }
            }.scrollTargetBehavior(.paging)
        }
    }
    private func page(_ items: ArraySlice<PanelPicture.Graph.Bar>) -> some View {
        let n = items.count > 4 ? (items.count + 1) / 2 : items.count
        return VStack(spacing: 7) {
            row(items.prefix(n), of: n)
            if n < items.count { row(items.dropFirst(n), of: n) }
        }
    }
    private func row(_ items: ArraySlice<PanelPicture.Graph.Bar>, of columns: Int) -> some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(items) { b in
                VStack(spacing: 4) {
                    ZStack {
                        Circle().stroke(.primary.opacity(0.12), lineWidth: 4)
                        Circle().trim(from: 0, to: CGFloat(b.share ?? 0)).stroke(b.hue.solid, lineWidth: 4).rotationEffect(.degrees(-90))
                        VStack(spacing: 1) {
                            ProviderIcon(provider: b.provider, size: 12)
                            Text(b.figure.isEmpty ? "–" : b.figure).font(ChartType.axis).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 5)
                        }
                    }.frame(width: 46, height: 46)
                    VStack(spacing: 0) {
                        Text(b.name).lineLimit(1)
                        if let p = b.product { Text(p).foregroundStyle(PanelLook.quiet).lineLimit(1) }
                    }.font(ChartType.axis)
                }.frame(maxWidth: .infinity).opacity(b.isOld ? 0.55 : 1)
                    .modifier(GraphPoint(store: store, bar: b, slot: slot)).help(b.spoken)
            }
            ForEach(items.count..<max(columns, items.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
        }
    }
}

/// A click opens the page, except in a replay: then it is the replay's own, which pauses.
struct GraphPress: ViewModifier {
    let store: PanelStore, slot: Int
    func body(content: Content) -> some View {
        content.padding(.horizontal, PanelLook.pad).contentShape(.rect).highPriorityGesture(TapGesture().onEnded { store.activate(.plot(slot)) }, including: store.cursors[slot].replay.isOn ? .subviews : .all)      // a click on a running graph is the graph's
            .modifier(PanelRing(isOn: store.cursor == .plot(slot))).id(PanelStop.plot(slot))
            .accessibilityAction(named: PanelWords.openWindow) { store.activate(.plot(slot)) }
    }
}
/// A line for each account on one common start, so their lengths compare at a glance.
private struct GraphRows: View {
    let store: PanelStore, bars: [PanelPicture.Graph.Bar], title: String, slot: Int
    private var pointed: String? { store.graphSlot == slot ? store.graphBar : nil }
    private var tall: CGFloat { bars.count > 6 ? 15 : bars.count > 4 ? 17 : 19 }
    var body: some View {
        let widths = bars.map { bar -> CGFloat in
            let makerWidth = bar.maker.map { ChartType.width($0) + 5 } ?? 0
            return ChartType.width(bar.name) + makerWidth
        }
        let side = min(136, widths.max() ?? 0), isLeft = store.framePart.layout.left
        let figureSize: CGFloat = tall < 16 ? 11 : 12
        let figureWidth = max(36, bars.map { ChartType.width($0.figure.isEmpty ? "–" : $0.figure, size: figureSize) + 2 }.max() ?? 36)
        VStack(spacing: 0) {
            ForEach(bars) { b in
                HStack(spacing: 8) {
                    ProviderIcon(provider: b.provider, size: tall < 16 ? 11 : 12)
                    HStack(spacing: 5) { Text(b.name).truncationMode(.tail); if let m = b.maker { Text(m).foregroundStyle(PanelLook.quiet).fixedSize() } }.lineLimit(1).frame(width: side, alignment: .leading)
                    LimitBar(used: b.share.map { isLeft ? 1 - $0 : $0 }, colour: b.hue.solid, height: 6, isLeft: isLeft)
                    Text(b.figure.isEmpty ? "–" : b.figure).foregroundStyle(b.figure.isEmpty ? PanelLook.quiet : .primary).monospacedDigit().lineLimit(1).fixedSize().frame(width: figureWidth, alignment: .trailing)
                }
                .font(tall < 16 ? ChartType.axis : ChartType.small).frame(height: tall).opacity(b.isOld ? 0.55 : pointed == nil || pointed == b.id ? 1 : 0.4)
                .modifier(GraphPoint(store: store, bar: b, slot: slot))
            }
        }
        .padding(.horizontal, PanelLook.pad)
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}
struct GraphPoint: ViewModifier {
    let store: PanelStore, bar: PanelPicture.Graph.Bar, slot: Int
    func body(content: Content) -> some View {
        content.contentShape(.rect)
            .onHover { h in Motion.run(Motion.quick) { if h { store.graphSlot = slot; store.graphBar = bar.id; store.pointerMoved() } else if store.graphSlot == slot, store.graphBar == bar.id { store.graphBar = nil } } }
            .onTapGesture { store.showGraph(at: slot, account: bar) }
            .accessibilityElement(children: .ignore).accessibilityLabel(bar.spoken).accessibilityAddTraits(.isButton).accessibilityAction { store.showGraph(at: slot, account: bar) }
    }
}
