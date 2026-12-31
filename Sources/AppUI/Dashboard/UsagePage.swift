import SwiftUI
import HelperCore

/// One range, from the providers down to an individual chat.
struct UsagePage: View {
    @Bindable var store: DashStore
    var body: some View {
        let p = store.usage
        if p.phase == .down {
            VStack {
                if !store.place.filters.isEmpty || store.place.day != nil { UsagePath(store: store) }
                if store.visibleProviders.count != store.allProviders.count { UsageProviderButton(store: store) }
                PageNote(title: DashWords.usageFailed, detail: p.problem, button: DashWords.retry) { store.retry() }
            }.padding()
        }
        else {
            DashScroll {
                if !store.place.filters.isEmpty || store.place.day != nil { UsagePath(store: store).transition(.opacity) }
                if let e = p.problem { PanelNoteLine(text: PanelWords.join([DashWords.usageFailed, e]), level: .fast) }
                Held(cursor: store.usageCursor, value: p) { UsageMain(store: store, picture: $0) }.opacity(p.isOld && p.phase == .ready ? 0.7 : 1)
                UsageActivity(store: store)
                if p.phase == .ready, !p.isUncounted, !p.isEmpty {
                    Held(cursor: store.usageCursor, value: p) { UsageTotals(picture: $0) }.opacity(p.isOld ? 0.7 : 1)
                }
                if p.phase == .reading { ForEach(0..<4, id: \.self) { _ in RowShape() } }
                else {
                    if !p.isUncounted { Held(cursor: store.usageCursor, value: p) { UsageRows(store: store, picture: $0) }.opacity(p.isOld ? 0.7 : 1) }
                    UsageMore(picture: p)
                }
            }
            .moves(Motion.move, value: store.place.filters)
            .onChange(of: store.measure, initial: true) { previous, next in
                if previous != next || store.activityMeasure != .chats {
                    store.activityMeasure = next == .cost ? .cost : .tokens
                }
            }
            .onChange(of: store.model.panel, initial: true) { _, panel in
                if !store.model.isPreview { store.usageWay = UsagePicture.Way.saved(in: panel) }
            }
        }
    }
}
private struct OutsideTile: View {
    let outside: UsagePicture.Outside
    var body: some View {
        Card {
            // One line. What it is and how it is known stay a step deeper.
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(outside.models) { amount($0) }
                    VStack(alignment: .leading, spacing: 3) { ForEach(outside.notes, id: \.self) { Text($0) } }
                        .font(PanelLook.note).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            } label: { amount(outside.heading) }
        }
    }
    private func amount(_ row: UsagePicture.Outside.Amount) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(row.title).font(PanelLook.strong)
            Spacer(minLength: 0)
            Text(row.tokens).monospacedDigit()
            Text(row.cost).monospacedDigit()
        }
        .foregroundStyle(PanelLook.quiet).accessibilityElement(children: .combine)
    }
}
/// Where in the use somebody stands: all of it, a project, one of its chats. Every step leads back to itself, and the last one can be renamed where it stands.
private struct UsagePath: View {
    let store: DashStore
    var body: some View {
        let f = store.place.filters, last = f.last
        HStack(spacing: 6) {
            step(UsageText.all) { store.remove(nil) }.accessibilityLabel(PanelWords.join([say("Dash.usage"), UsageText.all]))
            ForEach(Array(f.enumerated()), id: \.element.id) { i, x in
                chevron
                if i == f.count - 1, store.place.day == nil { name(x) } else { step(x.title) { store.keep(first: i + 1) } }
            }
            if store.place.day != nil { chevron; Text(store.place.dayTitle).font(ChartType.answer).lineLimit(1) }
            Spacer(minLength: 8)
            if let last, last.group == .chat, !last.id.isEmpty { Button(UsageText.openChat) { store.openChat(last) } }
        }
        .frame(minHeight: 32)
    }
    private var chevron: some View { Image(systemName: Symbols.disclosure).font(.system(size: 11, weight: .semibold)).foregroundStyle(PanelLook.quiet).accessibilityHidden(true) }
    private func step(_ title: String, _ go: @escaping () -> Void) -> some View { StepButton(title: title, go: go) }
    @ViewBuilder private func name(_ x: UsageFilter) -> some View {
        let key = "usage.path." + x.id, kind = x.renames
        NameLabel(name: x.title, key: key, font: ChartType.answer, keep: kind.map { k in { n in await store.rename(x, k, to: n) } }, failed: PanelWords.nameNotKept).id(x.id)
        if kind != nil { IconButton(PanelWords.rename, symbol: Symbols.rename) { Renaming.shared.open = key } }
    }
}
private struct StepButton: View {
    let title: String, go: () -> Void
    @State private var isUnder = false
    var body: some View {
        Button(action: go) { Text(title).font(ChartType.answer).lineLimit(1).foregroundStyle(isUnder ? .primary : PanelLook.quiet).frame(minHeight: 28).contentShape(.rect) }.buttonStyle(.plain).onHover { isUnder = $0 }
    }
}
extension UsageFilter {
    /// What a name changed here belongs to. The names of models and apps are their makers'.
    var renames: String? { guard !id.isEmpty else { return nil }; return switch group { case .project: "project"; case .account: "account"; case .mac: "mac"; default: nil } }
}
extension UsagePicture.Way {
    private static let key = "usage.chart"
    static func saved(in panel: CataloguePanel) -> Self {
        let raw = panel.edit["usageChart"]?.string ?? UserDefaults.standard.string(forKey: key)
        return raw.flatMap(Self.init(rawValue:)) ?? .area
    }

    /// Use the same serialised, partial catalogue edit as the other appearance choices.
    @MainActor func choose(in store: DashStore) {
        store.usageWay = self
        guard !store.model.pretends("catalogue", ["usageChart": .string(rawValue)]) else { return }
        store.usageChartProblem = nil
        Task { @MainActor in
            do {
                let panel = try store.model.panel.changed(by: .object(["usageChart": .string(rawValue)]))
                guard panel != store.model.panel else { return }
                if await store.settings.arrange(panel) {
                    UserDefaults.standard.removeObject(forKey: Self.key)
                } else if let error = store.settings.problems[MenuBarTab.key] { throw error }
            } catch let failure as Failure where failure.code == .usage && failure.message.contains("usageChart") {
                // A pre-catalogue chart choice stays local until the helper knows this field.
                UserDefaults.standard.set(rawValue, forKey: Self.key)
                store.usageWay = self
            } catch {
                store.usageChartProblem = AppModel.words(error)
                store.usageWay = Self.saved(in: store.model.panel)
            }
        }
    }
    var symbol: String {
        switch self {
        case .area, .layers: "chart.xyaxis.line"
        case .parts, .rowLines: "waveform.path"
        case .running: "chart.line.uptrend.xyaxis"
        case .days: "chart.bar.fill"
        case .split: "arrow.triangle.branch"
        case .total: "arrow.left.arrow.right"
        case .columns: "chart.bar.xaxis"
        }
    }
    func title(_ p: UsagePicture) -> String {
        let grouping = p.group == .chat ? DashWords.run : p.group == .day ? (p.isHourly ? say("Usage.hour") : say("Usage.day")) : p.group.words
        return switch self {
        case .area: PanelWords.join([say("Usage.area"), UsageGroup.provider.words])
        case .layers: PanelWords.join([say("Usage.area"), grouping])
        case .rowLines: PanelWords.join([say("Usage.lines"), grouping])
        case .parts: PanelWords.join([say("Usage.lines"), UsageGroup.provider.words])
        case .running: PanelWords.join([UsageText.running, UsageGroup.provider.words])
        case .days: PanelWords.join([say("Usage.bars"), UsageGroup.provider.words])
        case .split: PanelWords.join([DashWords.breakdown, grouping, UsageText.running])
        case .total: PanelWords.join([UsageText.total, UsageText.before])
        case .columns: PanelWords.join([DashWords.breakdown, grouping, say("Usage.bars")])
        }
    }
}

struct UsageMain: View {
    @Bindable var store: DashStore
    let picture: UsagePicture
    @State private var saver = ReplaySaver()
    @State private var runningViewport = TimeViewport()
    // Keep the two plots together even at the standard window minimum with the sidebar open.
    static let layout = TwoParts(least: 668, share: 0.34, gap: 24, isEven: false)
    var body: some View {
        Self.layout {
            UsageSources(store: store, picture: picture)
            chart.frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .padding(.top, 6).frame(maxWidth: .infinity, alignment: .leading)
    }
    var chart: some View {
        let p = picture, m = store.measure, way = p.shown(store.usageWay, m)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                UsageChartMenus(store: store, picture: p, way: way)
                Spacer(minLength: 0)
                ReplaySaveButton(picks: p.picks(m), saver: saver)
                ReplayButton(cursor: store.usageCursor)
            }
            SavedGraphLine(saver: saver)
            if let problem = store.usageChartProblem { Text(problem).foregroundStyle(PanelLook.quiet) }
            // One height for every kind of graph, so that what stands under it stays while somebody compares them.
            plot(way).frame(minHeight: Self.plot, alignment: .top)
        }
    }
    static let plot: CGFloat = 268
    @ViewBuilder private func plot(_ way: UsagePicture.Way) -> some View {
        let p = picture, m = store.measure
        if p.phase == .reading || p.isUncounted {
            ZStack {
                PlotRules(marks: [.init(y: 0), .init(y: 0.5), .init(y: 1)])
                Text(p.isUncounted ? PanelWords.join([UsageText.firstReading, p.cover.compactMap(\.left).first]) : DashWords.counting).monospacedDigit().foregroundStyle(PanelLook.quiet).padding(8).background(Look.ground)
            }.frame(height: 220)
        } else if p.isEmpty {
            VStack(spacing: 4) { Text(DashWords.noUse); Text(DashWords.noUseDetail).font(ChartType.small).foregroundStyle(PanelLook.quiet) }.frame(maxWidth: .infinity).frame(height: 160)
        } else if m == .cost, !p.onlyPeriods, !p.bars.contains(where: { ($0.tokens ?? 0) > 0 && $0.usd != nil }) {
            Text(p.figures[.cost] ?? PanelWords.unknown).foregroundStyle(PanelLook.quiet).frame(maxWidth: .infinity).frame(height: 206)
        } else if p.usesTrend(way), !p.bars.isEmpty {
            UsageTrendView(store: store, picture: p, trend: UsageTrend(p, m, way))
        } else {
            let cursor = store.usageCursor
            let minimum = TimeViewport.minimumSpan(count: p.bars.count, hourly: p.isHourly, centred: true)
            let zoom = minimum < 1 && !cursor.replay.isOn ? ChartZoom(viewport: $runningViewport, minimum: minimum, cursor: cursor) : nil
            let view = zoom?.viewport ?? TimeViewport()
            VStack(alignment: .trailing, spacing: 5) {
                RunningChart(id: "usage", lines: way == .total ? p.all(m) : p.running(m), caption: "", ticks: view.isZoomed ? p.zoomTicks(in: view) : p.ticks, question: UsageText.question, finding: PanelWords.join([m.title, p.figures[m], p.changes[m]]), height: 220, showsFigure: false, showsReplay: false, showsSingleInterval: true,
                             figure: { m.text($0) }, time: { p.until($0) }, pick: { id in if let r = p.rows?.first(where: { $0.id == id }) { store.only(r) } }, reading: { p.text($0, m, at: $1) }, cursor: cursor, zoom: zoom)
                if let zoom { ChartZoomButtons(zoom: zoom) }
            }
            .onChange(of: p.bars.first?.from) { runningViewport = TimeViewport() }
            .onChange(of: minimum) { runningViewport = TimeViewport() }
            .onChange(of: cursor.pinned) { _, x in if let x { runningViewport.reveal(x) } }
        }
    }
}

/// Counts belong to the whole period. Adding daily counts would count a chat again when it continued the next day.
@MainActor @Observable final class UsageChatCounts {
    struct Key: Equatable {
        let provider: Provider, query: UsageQuery, tokens: UsageTokens, requests: Int
    }
    private var counts: [Provider: (Key, Int)] = [:]

    static func keys(_ picture: UsagePicture) -> [Key] {
        guard let q = picture.chatQuery, !picture.isOld else { return [] }
        return picture.providers.compactMap { source in
            guard let provider = source.provider, source.figures.chats == nil else { return nil }
            return Key(provider: provider, query: q, tokens: source.figures.tokens, requests: source.figures.requests)
        }
    }
    func count(_ key: Key) -> Int? {
        guard let (saved, n) = counts[key.provider], saved == key else { return nil }
        return n
    }
    func read(_ keys: [Key], to end: Date, visible: @MainActor () -> Bool, load: @MainActor (UsageQuery) async -> UsageReport?) async {
        for key in keys where count(key) == nil {
            guard !Task.isCancelled, visible() else { return }
            var q = key.query; q.provider = key.provider; q.providers = nil; q.to = end
            let answer = await load(q)
            guard !Task.isCancelled, visible() else { return }
            // A failure leaves this provider eligible for the next refresh and does not block the others.
            guard let answer, answer.total.tokens == key.tokens, answer.total.requests == key.requests,
                  let n = answer.total.chats else { continue }
            counts[key.provider] = (key, n)
        }
    }
}

struct UsageSources: View {
    let store: DashStore, picture: UsagePicture
    @State private var counts = UsageChatCounts()
    private struct Request: Equatable { let keys: [UsageChatCounts.Key], refresh: Int }
    private var visible: Bool { !store.model.isPreview && store.isSeen && store.part == .tokens }
    var body: some View {
        let p = picture, m = store.measure, sources = p.sources(by: m), wanted = visible ? UsageChatCounts.keys(p) : []
        VStack(alignment: .leading, spacing: 19) {
            VStack(alignment: .leading, spacing: 3) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        UsageHeadline(store: store, picture: p).fixedSize()
                        Spacer(minLength: 0)
                        UsageProviderButton(store: store)
                    }
                    // Preserve qualifiers such as “At least” and the whole figure in a narrow column.
                    VStack(alignment: .leading, spacing: 3) {
                        UsageHeadline(store: store, picture: p)
                        UsageProviderButton(store: store)
                    }
                }
                Text(PanelWords.join([m == .tokens ? nil : m.title, p.chats, p.dates])).foregroundStyle(PanelLook.quiet)
                if m == .cost { Text(PanelWords.costNote).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
                if p.isPartial, !p.isUncounted { Text(DashWords.partCounted).foregroundStyle(PanelLook.quiet) }
                if p.excludesOther { Text(say("Accounts.share.excluded")).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
            }.accessibilityElement(children: .contain)
            // Beside each other where the graph stands under them, so that it is not pushed out of a small window.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 20) { ForEach(sources) { one($0, wanted).frame(minWidth: 620 / CGFloat(max(1, sources.count)), maxWidth: .infinity) } }
                VStack(alignment: .leading, spacing: 19) { ForEach(sources) { one($0, wanted) } }
            }
            if p.phase == .ready, !p.isUncounted, !p.isEmpty { reading }
        }.font(.body).monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
        .task(id: Request(keys: wanted, refresh: wanted.isEmpty ? 0 : store.usageRefresh)) {
            // One local question at a time, only for changed totals. Never disturb the page's report cache or error state.
            guard wanted.contains(where: { counts.count($0) == nil }) else { return }
            let reads = DashReads(model: store.model)
            await counts.read(wanted, to: p.span.upperBound, visible: { visible }) { q in
                await reads.loadUsage(q)
                return reads.usage(q)
            }
        }
    }
    private func one(_ source: UsagePicture.Source, _ wanted: [UsageChatCounts.Key]) -> some View {
        let n = source.figures.chats ?? wanted.first { $0.provider == source.provider }.flatMap(counts.count)
        return SourceRow(store: store, source: source, words: picture.sourceWords(source, store.measure), chats: source.figures.tokens.total == picture.counts.total ? nil : n, isOld: picture.isOld)
    }
    @ViewBuilder private var reading: some View {
        let p = picture, m = store.measure, x = p.usesTrend(p.shown(store.usageWay, m)) ? nil : store.usageCursor.at
        if let x {
            Text(PanelWords.join([m.title, p.text(m, at: x), p.until(x)])).font(ChartType.small).foregroundStyle(PanelLook.quiet)
        } else if let change = p.changes[m] {      // the figure itself stands above, in the same unit
            Text(change).font(ChartType.small).foregroundStyle(PanelLook.quiet)
        }
    }
}

/// The bold total. A press chooses its unit, which is the unit of the graph, the providers and the table as well. The period, the filters and the breakdown stay.
struct UsageHeadline: View {
    @Bindable var store: DashStore
    let picture: UsagePicture
    @State private var isUnder = false
    /// The menu of the graph can choose two more. The one that is on is always in this list.
    static func choices(_ m: UsagePicture.Measure) -> [UsagePicture.Measure] { let h = UsagePicture.Measure.headlines; return h.contains(m) ? h : h + [m] }
    var body: some View {
        let m = store.measure
        Menu {
            Picker(DashWords.measure, selection: $store.measure) { ForEach(Self.choices(m), id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(alignment: .center, spacing: 8) {
                Text(picture.headline(m)).font(.system(size: 42, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.45)
                Image(systemName: "chevron.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(isUnder ? AnyShapeStyle(.primary) : AnyShapeStyle(PanelLook.quiet)).padding(.top, 8).accessibilityHidden(true)
            }.contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).onHover { isUnder = $0 }
        .help(m == .cost ? PanelWords.costNote : DashWords.measure)
        .accessibilityLabel(PanelWords.join([m.title, picture.headline(m)])).accessibilityHint(DashWords.measure)
    }
}

/// A provider with its colour in the graph, what it used and what that would cost. A press shows only this one, as a row of the table does.
private struct SourceRow: View {
    let store: DashStore, source: UsagePicture.Source, words: (figure: String, line: String)
    /// nil: not known, or it is the only one, and the total above has said it.
    let chats: Int?, isOld: Bool
    @State private var isUnder = false
    @FocusState private var isFocused: Bool
    /// nil: nobody could be named for it, or it is the only one shown already.
    private var filter: UsageFilter? { store.place.filters.contains { $0.group == .provider } || isOld ? nil : source.filter }
    var body: some View {
        if let filter {
            Button { store.only(filter) } label: { label.background { RowGround(isChosen: false, isUnder: isUnder).padding(.horizontal, -8).padding(.vertical, -6) }.contentShape(.rect) }
                .buttonStyle(.plain).focused($isFocused).focusEffectDisabled().help(DashWords.filterHelp).onHover { isUnder = $0 }
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.tint, lineWidth: 2).padding(.horizontal, -8).padding(.vertical, -6).opacity(isFocused ? 1 : 0).allowsHitTesting(false) }
        } else { label.accessibilityElement(children: .combine) }
    }
    private var label: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Circle().fill(source.ink).frame(width: 8, height: 8)
                if let provider = source.provider { ProviderIcon(provider: provider).accessibilityHidden(true) }
                Text(source.name).font(.headline).fixedSize()
                if let chats { Text(DashWords.chats(chats)).foregroundStyle(PanelLook.quiet).lineLimit(1) }
                Spacer(minLength: 2)
                Text(words.figure).font(.headline).fixedSize()
            }
            Text(words.line).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true)
        }
    }
}
extension UsagePicture.Source {
    var filter: UsageFilter? { provider.map { UsageFilter(group: .provider, id: $0.rawValue, title: name) } }
}

struct UsageTotals: View {
    @Environment(\.colorScheme) private var scheme
    let picture: UsagePicture
    var body: some View {
        let p = picture, t = p.counts
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                Text(say("Usage.totals")).font(.headline).accessibilityAddTraits(.isHeader)
                HStack(alignment: .top, spacing: 12) {
                    figure(DashWords.tokens, p.total)
                    figure(UsageText.cached, Figures.tokens(t.cacheRead))
                    figure(DashWords.newInput, Figures.tokens(t.newInput))
                    figure(DashWords.output, Figures.tokens(t.output))
                    if let saved = p.savings {
                        let value = saved.amount.formatted(.currency(code: "USD").presentation(.narrow).precision(.fractionLength(2)).locale(Figures.locale))
                        figure(say("Usage.saved"), PanelWords.join([value, saved.partial ? say("Usage.partial") : nil])).help(p.costNote)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 11) {
                Text(DashWords.kinds).font(.headline).accessibilityAddTraits(.isHeader)
                let segments = p.segments
                GeometryReader { g in
                    HStack(spacing: 0) {
                        ForEach(segments.indices, id: \.self) { i in
                            let w = (segments[i].share ?? 0) * g.size.width
                            Rectangle().fill(ink(i)).frame(width: max(0, w - min(2, w * 0.12))).frame(width: w)
                        }
                    }.clipShape(Capsule())
                }.frame(height: 9).accessibilityHidden(true)
                ChartFlow(spacing: 20, line: 8) {
                    ForEach(segments.indices, id: \.self) { i in
                        let k = segments[i]
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(ink(i)).frame(width: 9, height: 9)
                            Text(k.id).foregroundStyle(PanelLook.quiet)
                            Text(k.tokens)
                        }.accessibilityElement(children: .combine)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.monospacedDigit()
    }
    // Opaque sRGB steps keep the same separation over a window, a material or a selection.
    static func grey(_ i: Int, _ scheme: ColorScheme) -> Double {
        let step = [1, 4, 0, 3, 2][i]
        return scheme == .dark ? 0.98 - 0.17 * Double(step) : 0.06 + 0.18 * Double(step)
    }
    private func ink(_ i: Int) -> Color { Color(white: Self.grey(i, scheme)) }
    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).foregroundStyle(PanelLook.quiet)
            Text(value).font(.headline).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}

/// Who it was, largest first: name, share, tokens and price. A press goes into the row.
struct UsageRows: View {
    @Bindable var store: DashStore
    let picture: UsagePicture
    @State private var width: CGFloat = 0
    /// The models whose efforts are listed under them.
    @State private var opened: Set<String> = []
    static let share: CGFloat = 52, figure: CGFloat = 92
    /// Room for "100% · Partial" where a share needs it. In a narrow table the words are a little smaller, as every figure in it may be.
    static func share(_ p: UsagePicture, _ m: UsagePicture.Measure, _ isNarrow: Bool) -> CGFloat {
        guard p.isUnsure(m) else { return share }
        let widest = max(ChartType.width(UsagePicture.Certainty.partial.words(1), size: 13), ChartType.width(UsagePicture.Certainty.least.words(0.88), size: 13))
        return max(share, (widest * (isNarrow ? 0.85 : 1)).rounded(.up) + 1)
    }
    var body: some View {
        content(width: width).frame(maxWidth: .infinity, alignment: .leading).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
    func content(width: CGFloat) -> some View {
        let p = picture, isNarrow = width < 560
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(DashWords.breakdown).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 10)
                if !p.onlyPeriods { groups }
            }
            let r = store.usageCursor.replay
            let at = p.reached(r, way: p.shown(store.usageWay, store.measure))
            if p.group == .day || p.onlyPeriods { periods(at, isNarrow: isNarrow, hasBars: width > 760) }
            else if let rows = p.rows(by: store.measure, at: at) {
                if rows.isEmpty { Text(DashWords.noUse).foregroundStyle(PanelLook.quiet).frame(minHeight: 60) }
                else {
                    VStack(spacing: 2) {
                        names(isNarrow)
                        // All of it, on the scale of the period before. Pressed again, the graph before it is back.
                        if rows.count > 1 { AllRow(store: store, picture: p, at: at, isNarrow: isNarrow, hasBars: width > 760) }
                        let hasIcons = rows.contains { $0.brand != nil }
                        ForEach(rows) { row in
                            // The efforts are those of the whole period, so they rest during a replay. One model alone shows them at once.
                            let hasModes = at == nil && !row.modes.isEmpty, isOpen = hasModes && (rows.count == 1) != opened.contains(row.id)
                            UsageRowView(store: store, row: row, share: Self.share(p, store.measure, isNarrow), isReplay: r.isOn, group: p.group, hasIcons: hasIcons, isNarrow: isNarrow, hasBars: width > 760, isOpen: hasModes ? isOpen : nil) { opened.formSymmetricDifference([row.id]) }
                            if isOpen { UsageModes(row: row, measure: store.measure, share: Self.share(p, store.measure, isNarrow), hasIcons: hasIcons, isNarrow: isNarrow).transition(.row) }
                        }
                    }
                    .padding(.horizontal, -8).moves(Motion.move, value: store.measure).moves(Motion.move, value: opened)
                    if let n = p.rowsNote { Text(n).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
                    if p.left > 0 { Text(DashWords.topRows(rows.count, p.left)).font(ChartType.small).foregroundStyle(PanelLook.quiet) }
                }
                otherUsageRow(store)
            } else { ForEach(0..<4, id: \.self) { _ in RowShape() } }
        }.frame(maxWidth: 1000, alignment: .leading)
    }
    private func names(_ isNarrow: Bool) -> some View {
        HStack(spacing: 8) { ColumnName(""); ColumnName(DashWords.share, width: Self.share(picture, store.measure, isNarrow)); ColumnName(DashWords.tokens, width: Self.figure); if !isNarrow { ColumnName(UsageText.new, width: Self.figure); ColumnName(UsageText.cached, width: Self.figure) }; ColumnName(UsageText.cost, width: Self.figure) }.padding(.horizontal, 8)
    }
    /// The days or hours in the columns of every other breakdown, the last one first.
    private func periods(_ at: Double?, isNarrow: Bool, hasBars: Bool) -> some View {
        let p = picture, n = at.map { x in p.ends.count { $0 <= x + 1e-9 } } ?? p.bars.count
        return VStack(spacing: 2) {
            names(isNarrow)
            if p.bars.count > 1, !p.onlyPeriods { AllRow(store: store, picture: p, at: at, isNarrow: isNarrow, hasBars: hasBars) }
            LazyVStack(spacing: 2) { ForEach(p.bars.prefix(n).reversed()) { PeriodRow(store: store, picture: p, bar: $0, isHourly: p.isHourly, isNarrow: isNarrow, hasBars: hasBars) } }
        }.padding(.horizontal, -8)
    }
    private var groups: some View {
        let can = store.availableBreakdowns
        let choice = Binding<UsageGroup>(get: { store.place.group }, set: { store.selectBreakdown($0, fromChart: false) })
        let pick = Picker(DashWords.breakdown, selection: choice) {
            ForEach(can, id: \.self) { Text($0 == .chat ? DashWords.run : $0.words).tag($0) }
            Text(picture.isHourly ? say("Usage.hour") : say("Usage.day")).tag(UsageGroup.day)
        }.labelsHidden().controlSize(.small)
        return ViewThatFits(in: .horizontal) { pick.pickerStyle(.segmented).fixedSize(); pick.pickerStyle(.menu).fixedSize() }
    }
}
/// One day or hour. A day opens by the hour.
private struct PeriodRow: View {
    let store: DashStore, picture: UsagePicture, bar: UsagePicture.Bar, isHourly: Bool, isNarrow: Bool, hasBars: Bool
    @State private var isUnder = false
    @FocusState private var isFocused: Bool
    var body: some View {
        let b = bar, share = picture.share(b, store.measure), figure = { (m: UsagePicture.Measure) in m.text(b.value(m)) }
        let cost = b.tokens == 0 ? UsagePicture.Measure.cost.text(0) : PanelWords.costWords(b.cost)
        let row = HStack(spacing: 8) {
            Circle().fill(.secondary).frame(width: 8, height: 8)
            HStack(spacing: 8) { Text(b.title).font(.system(size: 13, weight: .medium)); if b.isPart { Text(DashWords.partCounted).font(ChartType.small).foregroundStyle(PanelLook.quiet) } }.lineLimit(1).frame(maxWidth: hasBars ? 250 : .infinity, alignment: .leading)
            // Not here yet, or not counted: that is said in words, and no figure stands for it.
            if b.tokens == nil { Text(b.words).foregroundStyle(PanelLook.quiet).frame(maxWidth: .infinity, alignment: .trailing) }
            else {
                if hasBars { LimitBar(used: share, colour: .secondary, height: 6).frame(maxWidth: .infinity).padding(.trailing, 8) }
                Text(picture.shareWords(b, store.measure)).foregroundStyle(PanelLook.quiet).frame(width: UsageRows.share(picture, store.measure, isNarrow), alignment: .trailing); Text(figure(.tokens)).frame(width: UsageRows.figure, alignment: .trailing)
                if !isNarrow { Text(figure(.new)).frame(width: UsageRows.figure, alignment: .trailing); Text(figure(.cached)).foregroundStyle(PanelLook.quiet).frame(width: UsageRows.figure, alignment: .trailing) }
                Text(cost).frame(width: UsageRows.figure, alignment: .trailing)
            }
        }
        .font(.system(size: 13)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, 8).frame(minHeight: 34).contentShape(.rect)
        if isHourly || b.tokens == nil { row.accessibilityElement(children: .ignore).accessibilityLabel(b.title).accessibilityValue(b.words) }
        else {
            Button { store.only(b) } label: { row.background { RowGround(isChosen: false, isUnder: isUnder) } }.buttonStyle(.plain).focused($isFocused).focusEffectDisabled().onHover { isUnder = $0 }
                .help(DashWords.showDay).accessibilityLabel(b.title).accessibilityValue(b.words)
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.tint, lineWidth: 2).opacity(isFocused ? 1 : 0).allowsHitTesting(false) }
        }
    }
}
/// How a model was used: a line for each effort and for its fast mode, in the columns of the table.
private struct UsageModes: View {
    let row: UsagePicture.Row, measure: UsagePicture.Measure, share: CGFloat, hasIcons: Bool, isNarrow: Bool
    var body: some View {
        VStack(spacing: 0) {
            ForEach(row.modes) { m in
                HStack(spacing: 8) {
                    Text(m.title).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, hasIcons ? 42 : 16)
                    Group {
                        Text(m.shares[measure] ?? "–").frame(width: share, alignment: .trailing); Text(m.tokens).frame(width: UsageRows.figure, alignment: .trailing)
                        if !isNarrow { Text(m.new).frame(width: UsageRows.figure, alignment: .trailing); Text(m.cached).frame(width: UsageRows.figure, alignment: .trailing) }
                        Text(m.cost).frame(width: UsageRows.figure, alignment: .trailing)
                    }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                }.frame(minHeight: 26).contentShape(.rect).help(m.help).accessibilityElement(children: .combine)
            }
            if row.modesIncomplete { Text(DashWords.partCounted).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, hasIcons ? 42 : 16).frame(minHeight: 26) }
        }.font(ChartType.small).foregroundStyle(PanelLook.quiet).padding(.horizontal, 8).padding(.bottom, 4)
    }
}
/// The sum of the rows under it. It shows itself in the chart, with the period before.
private struct AllRow: View {
    let store: DashStore, picture: UsagePicture, at: Double?, isNarrow: Bool, hasBars: Bool
    @State private var isUnder = false
    @FocusState private var isFocused: Bool
    var body: some View {
        let p = picture, isOn = store.usageWay == .total, figure = { (m: UsagePicture.Measure) in at.map { p.text(m, at: $0) } ?? p.figures[m] ?? "\u{2013}" }
        HStack(spacing: 8) {
            Circle().fill(.primary).frame(width: 8, height: 8)
            Text(UsageText.all).font(.system(size: 13, weight: .medium)).frame(maxWidth: hasBars ? 250 : .infinity, alignment: .leading)
            if hasBars { Spacer(minLength: 0) }
            Group {
                Text(p.allWords(store.measure)).foregroundStyle(PanelLook.quiet).frame(width: UsageRows.share(p, store.measure, isNarrow), alignment: .trailing); Text(figure(.tokens)).frame(width: UsageRows.figure, alignment: .trailing)
                if !isNarrow { Text(figure(.new)).frame(width: UsageRows.figure, alignment: .trailing); Text(figure(.cached)).foregroundStyle(PanelLook.quiet).frame(width: UsageRows.figure, alignment: .trailing) }
                Text(figure(.cost)).frame(width: UsageRows.figure, alignment: .trailing)
            }.font(.system(size: 13, weight: .medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).contentTransition(.identity)
        }
        .padding(.horizontal, 8).frame(minHeight: 34).allowsHitTesting(false)
        .background { Button { store.toggleTotal() } label: { RowGround(isChosen: isOn, isUnder: isUnder).contentShape(.rect) }.buttonStyle(.plain).focused($isFocused).focusEffectDisabled().accessibilityLabel(UsageText.all).accessibilityValue(PanelWords.join(["\(DashWords.tokens) \(figure(.tokens))", "\(UsageText.new) \(figure(.new))", "\(UsageText.cached) \(figure(.cached))", "\(UsageText.cost) \(figure(.cost))"])).accessibilityHint(UsageText.showChart).accessibilityAddTraits(isOn ? .isSelected : []) }
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.tint, lineWidth: 2).opacity(isFocused ? 1 : 0).allowsHitTesting(false) }
        .onHover { isUnder = $0 }
    }
}
private struct UsageRowView: View {
    let store: DashStore, row: UsagePicture.Row, share: CGFloat, isReplay: Bool, group: UsageGroup, hasIcons: Bool, isNarrow: Bool, hasBars: Bool
    /// nil: nothing stands under this row.
    var isOpen: Bool?, unfold: () -> Void
    @State private var isUnder = false
    @FocusState private var isFocused: Bool
    var body: some View {
        let r = row, f = UsageFilter(group: group, id: r.id, title: r.title), key = "usage.row." + r.id, kind = f.renames, asked = store.query
        HStack(spacing: 8) {
            Circle().fill(r.ink).frame(width: 8, height: 8).allowsHitTesting(false)
            if let b = r.brand { BrandIcon(brand: b, size: 18).allowsHitTesting(false) } else if hasIcons { Color.clear.frame(width: 18, height: 18) }
            HStack(spacing: 8) {
                // A click goes into the row, a double-click renames it: so the first waits for a moment.
                NameLabel(name: r.title, key: key, keep: kind.map { k in { n in await store.rename(f, k, to: n) } }, failed: PanelWords.nameNotKept, press: { store.only(f, of: asked) }, isSwitch: true).layoutPriority(1)
                if let d = r.detail, !store.place.filters.contains(where: { $0.title == d }) { Text(d).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1).allowsHitTesting(false) }
                if let isOpen {
                    Button(action: unfold) { Image(systemName: Symbols.disclosure).font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 24, height: 24).contentShape(.rect) }
                        .buttonStyle(.plain).foregroundStyle(PanelLook.quiet).help(DashWords.effort).accessibilityLabel(PanelWords.join([DashWords.effort, r.title])).accessibilityAddTraits(isOpen ? .isSelected : [])
                }
            }
            .frame(maxWidth: hasBars ? 250 : .infinity, alignment: .leading)
            Group {
                // It begins where the names end, so that the two are one line for the eye.
                if hasBars { LimitBar(used: r.share, colour: r.ink, height: 6, isReplay: isReplay).frame(maxWidth: .infinity).padding(.trailing, 8) }
                // The figures change where they stand. In a replay none of them travels.
                Group {
                Text(r.shareWords(store.measure)).foregroundStyle(PanelLook.quiet).frame(width: share, alignment: .trailing); Text(r.tokens).frame(width: UsageRows.figure, alignment: .trailing)
                if !isNarrow { Text(r.new).frame(width: UsageRows.figure, alignment: .trailing); Text(r.cached).foregroundStyle(PanelLook.quiet).frame(width: UsageRows.figure, alignment: .trailing) }
                Text(r.cost).frame(width: UsageRows.figure, alignment: .trailing)
                }.transaction { if isReplay { $0.animation = nil } }
            }
            .font(.system(size: 13)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).allowsHitTesting(false).contentTransition(.identity)      // a figure never fades into the next one
        }
        .padding(.horizontal, 8).frame(minHeight: 34)
        .background { Button { store.only(r) } label: { RowGround(isChosen: false, isUnder: isUnder).contentShape(.rect) }.buttonStyle(.plain).focused($isFocused).focusEffectDisabled().accessibilityLabel(PanelWords.join([r.title, r.detail])).accessibilityValue(PanelWords.join([r.shareWords(store.measure), "\(DashWords.tokens) \(r.tokens)", "\(UsageText.new) \(r.new)", "\(UsageText.cached) \(r.cached)", "\(UsageText.cost) \(r.cost)"])).accessibilityHint(DashWords.filterHelp) }
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.tint, lineWidth: 2).opacity(isFocused ? 1 : 0).allowsHitTesting(false) }
        .onHover { isUnder = $0 }
        .contextMenu {
            if kind != nil { Button(PanelWords.rename) { Renaming.shared.open = key } }
            if group == .chat, !r.id.isEmpty { Button(UsageText.openChat) { store.openChat(f) } }
            Button(DashWords.filterHelp) { store.only(r) }
        }
    }
}
/// The kinds of token, how far each Mac has been read, and what the price rests on. Closed until asked for.
private struct UsageMore: View {
    let picture: UsagePicture
    @State private var isOpen = false
    var body: some View {
        let p = picture
        VStack(alignment: .leading, spacing: 12) {
            Disclosure(title: AccountsWords.details, isOpen: $isOpen).frame(minHeight: 28)
            if isOpen {
                Card {
                    if !p.isEmpty, !p.isUncounted {
                        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                            ForEach(p.kinds) { k in GridRow { Text(k.id).padding(.leading, k.isPart ? 12 : 0); Text(k.tokens).gridColumnAlignment(.trailing); Text(k.share.map(DashWords.share) ?? "").foregroundStyle(PanelLook.quiet).gridColumnAlignment(.trailing) } }
                            if let c = p.cacheHit { GridRow { Text(DashWords.cacheHit); Text(c); Text(verbatim: "") }.help(DashWords.cacheHitHelp) }
                            if let c = p.chats { GridRow { Text(c); Text(verbatim: ""); Text(verbatim: "") } }
                        }
                        .monospacedDigit()
                    }
                    if !p.cover.isEmpty { Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) { ForEach(p.cover) { c in GridRow { Text(c.name); Text(PanelWords.join([c.word, c.left])).foregroundStyle(PanelLook.quiet) } } } }
                    VStack(alignment: .leading, spacing: 4) { ForEach([p.costNote] + p.notes, id: \.self) { Text($0) } }.font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true)
                }
                if let o = p.outside { OutsideTile(outside: o) }
            }
        }
        .moves(Motion.move, value: isOpen)
    }
}
extension UsagePicture {
    /// "Up to Thu 24 Dec", or the hour a bar ends at.
    func until(_ x: Double) -> String { index(x).map { i in bars[i].label(hourly: isHourly, running: true) } ?? "" }
}
