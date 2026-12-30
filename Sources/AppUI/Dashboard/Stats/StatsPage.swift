import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// How is this Mac doing right now? Everything on it comes ready from the helper's `live` question with the sensors: the page asks, draws, and keeps nothing.
struct StatsPage: View {
    let store: DashStore
    @State private var window: LiveWindow?
    @State private var problem: String?
    /// The list of programs costs most of it, so it is only asked for while it can be seen.
    @State private var seesPrograms = false
    var body: some View {
        let macs = store.model.fleet?.macs ?? [], me = store.model.fleet?.me ?? "", id = macs.contains { $0.id == store.extras.mac } ? store.extras.mac! : me
        let readings = shown(id)
        DashScroll {
            HStack(spacing: 12) {
                if macs.count > 1 {
                    Picker(DashWords.mac, selection: Binding { id } set: { store.extras.mac = $0 }) { ForEach(macs) { Text(HelperCore.Text.safe($0.title, max: 40)).tag($0.id) } }.labelsHidden().fixedSize()
                }
                if let end = readings?.cursor {
                    Text(StatsWords.kept).font(ChartType.small).foregroundStyle(PanelLook.quiet)
                    Spacer(minLength: 0)
                    let to = Date(timeIntervalSince1970: end)
                    Text(ChatWords.period(Figures.clock(to.addingTimeInterval(-LiveWindow.sensorSeconds)), Figures.clock(to)))
                        .font(ChartType.small).monospacedDigit().foregroundStyle(PanelLook.quiet).fixedSize()
                }
            }
            StatsBoard(window: readings, problem: problem) { seesPrograms = $0 }
        }
        // The question is the lease: it ends with the page, and while the window is covered or closed. Another Mac begins anew.
        .task(id: Ask(mac: id, isSeen: store.isSeen && !store.model.isPreview)) { window = nil; problem = nil; if store.isSeen, !store.model.isPreview { await follow(id, isMe: id == me) } }
    }
    private struct Ask: Equatable { var mac: String, isSeen: Bool }
    private func shown(_ id: String) -> LiveWindow? { store.model.isPreview ? StatsSample.window(id, store.clock()) : window?.mac == id ? window : nil }

    private func follow(_ id: String, isMe: Bool) async {
        var all: LiveWindow?, sensors = true
        while !Task.isCancelled {
            let began = ContinuousClock.now, look: LiveLook = !sensors ? [] : seesPrograms ? [.sensors, .programs] : .sensors; var pause = 0.0
            do {
                let part = try await store.model.live(id, local: isMe, after: all?.cursor, look: all?.lacks(look) ?? true && sensors ? look.union(.fresh) : look)
                guard !Task.isCancelled else { return }
                var next = all ?? LiveWindow(mac: id); next.merge(part); if !look.contains(.programs) { next.stats?.drop(.programs) }; if !sensors { next.noSensors = true }
                all = next; if window != next { window = next }; if problem != nil { problem = nil }
            } catch {
                guard !Task.isCancelled else { return }
                let f = error as? Failure
                if f?.code == .usage, sensors { sensors = false; continue }          // a helper from before the sensors
                all?.stale = true; window = all; problem = AppModel.words(error)
                pause = Double(min(5, max(1, f?.retryAfter ?? 4)))
            }
            do { try await Task.sleep(until: max(began + .milliseconds(500), .now + .seconds(pause)), tolerance: .milliseconds(100), clock: .continuous) } catch { return }
        }
    }
}

/// The cards, from one window of readings. Nothing in here asks for anything.
struct StatsBoard: View {
    let window: LiveWindow?; var problem: String?, onPrograms: (Bool) -> Void = { _ in }
    var body: some View {
        if let w = window, let p = w.points.last {
            let s = w.stats, isOld = w.stale
            VStack(alignment: .leading, spacing: 12) {
                if let line = note(w) { TileNote(line) }
                TileRow(least: 300, gap: 12) {
                    StatsCard(title: DashWords.processor, value: StatsWords.percent(p.cpu), lines: [StatsCurve(w, \.cpu, ink: DashLook.kind(0))], top: 100) { if let s { Cores(stats: s) } }
                    StatsCard(title: DashWords.graphics, value: StatsWords.percent(p.gpu), lines: [StatsCurve(w, \.gpu, ink: DashLook.kind(1))], top: 100) { EmptyView() }
                    StatsCard(title: DashWords.memoryColumn, value: StatsWords.percent(p.memory), lines: [StatsCurve(w, \.memory, ink: DashLook.kind(2))], top: 100) {
                        if let s {
                            StatsLine(StatsWords.pressure, StatsWords.pressure(s.pressure))
                            StatsLine(StatsWords.used, StatsWords.of(s.memoryBytes, s.memoryTotal))
                            StatsLine(StatsWords.swap, StatsWords.size(s.swapBytes))
                        }
                    }
                    if w.noSensors != true {
                        StatsCard(title: StatsWords.temperature, value: StatsWords.celsius(s?.celsius(.cpu)), lines: [StatsCurve(w, \.cpuC, ink: DashLook.kind(0), looks: LiveStats.sensorLooks), StatsCurve(w, \.gpuC, ink: DashLook.kind(1), looks: LiveStats.sensorLooks)], top: StatsWords.warmest) {
                            if let s {
                                StatsLine(DashWords.processor, StatsWords.celsius(s.celsius(.cpu)), ink: DashLook.kind(0))
                                StatsLine(DashWords.graphics, StatsWords.celsius(s.celsius(.gpu)), ink: DashLook.kind(1))
                                StatsLine(StatsWords.ssd, StatsWords.celsius(s.celsius(.ssd)))
                                if s.celsius(.battery) != nil || s.isUnread(.battery) { StatsLine(StatsWords.battery, StatsWords.celsius(s.celsius(.battery))) }
                                StatsLine(StatsWords.heat, StatsWords.heat(s.heat))
                            }
                        }
                        StatsCard(title: StatsWords.power, value: StatsWords.watts(s?.watts), lines: [StatsCurve(w, \.watts, ink: DashLook.kind(0), looks: LiveStats.sensorLooks)], top: nil) {
                            if let s {
                                if let all = s.fans, !all.isEmpty { ForEach(Array(all.enumerated()), id: \.offset) { i, f in StatsLine(all.count > 1 ? StatsWords.fan(i + 1) : StatsWords.fans, StatsWords.turns(f)) } }
                                else { StatsLine(StatsWords.fans, s.fans == nil ? DashWords.unknown : StatsWords.noFan) }
                            }
                        }
                    }
                    StatsCard(title: DashWords.network, value: nil, lines: [StatsCurve(w, \.down, ink: DashLook.kind(0)), StatsCurve(w, \.up, ink: DashLook.kind(1))], top: nil) {
                        StatsLine(StatsWords.received, StatsWords.rate(p.down), ink: DashLook.kind(0)); StatsLine(StatsWords.sent, StatsWords.rate(p.up), ink: DashLook.kind(1))
                    }
                    if w.noSensors != true {
                        StatsCard(title: StatsWords.drives, value: nil, lines: [StatsCurve(w, \.read, ink: DashLook.kind(0)), StatsCurve(w, \.write, ink: DashLook.kind(1))], top: nil) {
                            StatsLine(StatsWords.read, StatsWords.rate(s?.diskRead), ink: DashLook.kind(0)); StatsLine(StatsWords.written, StatsWords.rate(s?.diskWrite), ink: DashLook.kind(1))
                        }
                        Card(StatsWords.programs) { Programs(stats: s) }.onScrollVisibilityChange(threshold: 0.05, onPrograms)
                    }
                }
                .environment(\.cardFills, true).opacity(isOld ? 0.6 : 1)
            }
            .transaction { $0.animation = nil }
        } else { Card { TileNote(problem ?? DashWords.readingGraph) } }
    }
    private func note(_ w: LiveWindow) -> String? {
        if w.stale { return PanelWords.join([problem, w.cursor.map { PanelWords.lastRead(Date(timeIntervalSince1970: $0).formatted(Date.FormatStyle(locale: Figures.locale).hour().minute().second())) }]) }
        return w.noSensors == true ? StatsWords.older : nil
    }
}

/// One reading: how much it is now, its last minutes, and what belongs to it.
private struct StatsCard<Detail: View>: View {
    let title: String, value: String?, lines: [StatsCurve], top: Double?
    @ViewBuilder let detail: Detail
    var body: some View {
        Card(title) {
            StatsGraph(lines: lines, top: top).frame(height: 56).accessibilityHidden(true)
            VStack(spacing: 5) { detail }
        } end: {
            // Keep the plot on the same baseline even when both readings are listed below it.
            if let value { Text(value).font(ChartType.answer).monospacedDigit().accessibilityLabel(PanelWords.join([title, value])) }
            else { Text(verbatim: " ").font(ChartType.answer).hidden().accessibilityHidden(true) }
        }
    }
}
/// A name and its figure. The dot is the colour of its line in the graph over it.
private struct StatsLine: View {
    let name: String, value: String, ink: Color?
    init(_ name: String, _ value: String, ink: Color? = nil) { self.name = name; self.value = value; self.ink = ink }
    var body: some View {
        HStack(spacing: 6) {
            if let ink { Circle().fill(ink).frame(width: 7, height: 7) }
            Text(name).foregroundStyle(PanelLook.quiet).lineLimit(1); Spacer(minLength: 8); Text(value).monospacedDigit().lineLimit(1).layoutPriority(1)
        }
        .font(ChartType.small).accessibilityElement(children: .combine)
    }
}
/// A bar for each core, all as wide, the performance cores first and a gap before the others.
private struct Cores: View {
    let stats: LiveStats
    var body: some View {
        let all = stats.cores ?? [], said = stats.performanceCores, kinds = said?.count == all.count ? said! : all.map { _ in true }
        let bars = all.indices.sorted { (kinds[$0] ? 0 : 1, $0) < (kinds[$1] ? 0 : 1, $1) }, next = bars.first { !kinds[$0] }
        if !all.isEmpty {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(bars, id: \.self) { i in
                    if i == next, i != bars.first { Color.clear.frame(width: 4) }
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: 2).fill(DashLook.track)
                        RoundedRectangle(cornerRadius: 2).fill(DashLook.kind(kinds[i] ? 0 : 2)).frame(height: max(2, g.size.height * Double(all[i]) / 100)).frame(maxHeight: .infinity, alignment: .bottom)
                    }
                }
            }
            .frame(height: 26).accessibilityHidden(true)
        }
        StatsLine(StatsWords.fast, StatsWords.percent(stats.performance), ink: DashLook.kind(0)); StatsLine(StatsWords.efficient, StatsWords.percent(stats.efficiency), ink: DashLook.kind(2))
    }
}
private struct Programs: View {
    let stats: LiveStats?
    var body: some View {
        if let all = stats?.programs {
            VStack(spacing: 7) {
                if all.isEmpty { TileNote(StatsWords.nothingBusy) }
                ForEach(Array(all.enumerated()), id: \.offset) { _, p in
                    StatsLine(PanelWords.join([HelperCore.Text.safe(p.name, max: 32), p.mostly.map { HelperCore.Text.safe($0, max: 32) }]), StatsWords.percent(p.cpu))
                }
                if let o = stats?.others { StatsLine(StatsWords.others, StatsWords.percent(o)) }
                Text(DashWords.oneCoreHelp).font(ChartType.axis).foregroundStyle(PanelLook.quiet).frame(maxWidth: .infinity, alignment: .leading)
            }
        } else { TileNote(stats?.isUnread(.programs) == true ? DashWords.unknown : StatsWords.reading) }
    }
}
