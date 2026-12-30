import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// The last date in the editor is inclusive. The helper uses an exclusive end.
struct UsageDates {
    var start: Date, end: Date

    func interval(in calendar: Calendar) -> Range<Date>? {
        let from = calendar.startOfDay(for: start)
        guard let to = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)),
              to > from, to.timeIntervalSince(from) <= 3 * 366 * 86400 else { return nil }
        return from..<to
    }
}

/// Resolve rolling choices at local midnight, so the query is stable during a refresh.
enum UsageDateSelection: Equatable {
    case dates(Range<Date>)
    case year(Int?)

    var title: String {
        switch self {
        case .dates: DashWords.range(.custom)
        case .year(let year): year.map { String($0) } ?? say("Activity.last")
        }
    }

    func interval(at now: Date, in calendar: Calendar = Calendar(identifier: .gregorian)) -> Range<Date>? {
        switch self {
        case .dates(let span): return span
        case .year(let year):
            guard let span = try? UsageYear.dates(year: year, now: now, calendar) else { return nil }
            let end = span.to == now ? calendar.dateInterval(of: .day, for: now)?.end ?? now : span.to
            return span.from..<end
        }
    }
}

struct UsagePeriodButton: View {
    let store: DashStore
    @State private var open = false

    var body: some View {
        let period = store.place.customDates?.title ?? DashWords.range(store.place.range)
        let name = store.place.day == nil ? period : store.place.dayTitle
        Button { open.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "calendar")
                Text(name).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2).accessibilityHidden(true)
            }.fixedSize()
        }
        .help(DashWords.period).accessibilityLabel(DashWords.period).accessibilityValue(name)
        .keyboardPopover(isPresented: $open, arrowEdge: .bottom) { UsagePeriodEditor(store: store) }
    }
}

private struct UsagePeriodEditor: View {
    let store: DashStore
    @Environment(\.dismiss) private var dismiss
    @State private var dates: UsageDates
    private let now: Date
    private let calendar = Calendar(identifier: .gregorian)

    init(store: DashStore) {
        self.store = store
        let today = store.clock(), span = store.usage.span
        now = today
        let known = store.usage.phase == .ready && !span.isEmpty && !store.usage.bars.isEmpty
        _dates = State(initialValue: UsageDates(start: known ? span.lowerBound : today,
                                               end: known ? min(today, span.upperBound.addingTimeInterval(-0.001)) : today))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(DashWords.period).font(.headline)
            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 6) {
                ForEach(store.ranges, id: \.self) { range in
                    Button { store.pick(range: range); dismiss() } label: {
                        Text(DashWords.range(range)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(store.place.day == nil && range == store.place.range ? Color.accentColor : nil)
                }
                Button { use(nil) } label: { Text(say("Activity.last")).frame(maxWidth: .infinity) }
            }
            if let ask = store.linkedActivityAsk, let years = store.model.years[ask]?.answer?.years, !years.isEmpty {
                HStack {
                    Text(say("Usage.calendarYear"))
                    Spacer()
                    Menu(say("Usage.chooseYear")) {
                        ForEach(years.reversed(), id: \.self) { year in
                            Button(String(year)) { use(year) }
                        }
                    }.fixedSize()
                }
            }
            Divider()
            Text(say("Usage.customDates")).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow {
                    Text(say("Usage.startDate"))
                    DatePicker(say("Usage.startDate"), selection: $dates.start, in: ...now, displayedComponents: .date).labelsHidden()
                }
                GridRow {
                    Text(say("Usage.endDate"))
                    DatePicker(say("Usage.endDate"), selection: $dates.end, in: ...now, displayedComponents: .date).labelsHidden()
                }
            }
            let interval = dates.interval(in: calendar)
            if interval == nil {
                Text(say("Usage.dateLimit")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(say("Usage.applyDates")) {
                    if let interval { store.pick(dates: interval); dismiss() }
                }.keyboardShortcut(.defaultAction).disabled(interval == nil)
            }
        }.padding(16).frame(width: 296)
    }

    private func use(_ year: Int?) {
        store.pick(year: year)
        dismiss()
    }
}

struct UsageProviderButton: View {
    let store: DashStore
    @State private var open = false
    var body: some View {
        let shown = store.visibleProviders, all = Set(Provider.allCases)
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: shown == all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                Text(shown == all ? say("Usage.providers") : "\(shown.count)/\(all.count)")
            }.fixedSize().frame(minHeight: 24).contentShape(.rect)
        }
        .buttonStyle(.borderless).font(.callout)
        .help(say("Usage.showProviders")).accessibilityLabel(say("Usage.showProviders"))
        .accessibilityValue(Provider.allCases.filter(shown.contains).map(\.title).joined(separator: ", "))
        .keyboardPopover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text(say("Usage.showProviders")).font(.headline)
                ForEach(Provider.allCases, id: \.self) { provider in
                    Toggle(provider.title, isOn: Binding(get: { store.visibleProviders.contains(provider) }, set: { enabled in
                        let selected = store.visibleProviders
                        store.showProviders(enabled ? selected.union([provider]) : selected.subtracting([provider]))
                    }))
                    .toggleStyle(.checkbox)
                    .disabled(shown == [provider])
                }
                Divider()
                Button(say("Usage.showAll")) { store.showProviders(all) }.disabled(shown == all)
            }.padding(16).frame(minWidth: 180, alignment: .leading)
        }
    }
}

extension DashStore {
    var availableBreakdowns: [UsageGroup] {
        Self.groups.filter { group in !place.filters.contains { $0.group == group } }
    }

    /// Both controls start from the same selection after a deliberate change.
    /// A table change leaves an explicit comparison with the previous period in place.
    func selectBreakdown(_ group: UsageGroup, fromChart: Bool) {
        if group == .day || availableBreakdowns.contains(group) { pick(group: group) }
        else if group != .provider { return }
        guard fromChart || usageWay != .total else { return }
        let next = usageWay.grouped(group != .provider)
        if next != usageWay { next.choose(in: self) }
    }
}

/// Pick the subject independently of how it is drawn. The table supplies the grouped series.
struct UsageChartMenus: View {
    @Bindable var store: DashStore
    let picture: UsagePicture, way: UsagePicture.Way
    private var by: UsageGroup { way.grouped ? store.place.group : .provider }
    private func name(_ group: UsageGroup) -> String {
        switch group {
        case .model: say("Usage.byModel")
        case .provider: say("Usage.byProvider")
        case .day: picture.isHourly ? say("Usage.hour") : say("Usage.day")
        default: group.words
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            controls(short: false).fixedSize()
            controls(short: true).fixedSize()
        }
    }

    private func controls(short: Bool) -> some View {
        HStack(spacing: 12) {
            Menu {
                Picker(DashWords.measure, selection: $store.measure) {
                    ForEach(UsagePicture.Measure.allCases, id: \.self) { m in Text(m.title).tag(m) }
                }.pickerStyle(.inline).labelsHidden()
            } label: { title(store.measure.title, "sum", false).font(.headline) }
            .accessibilityLabel(DashWords.measure).accessibilityValue(store.measure.title)
            Menu {
                Picker(say("Usage.groupBy"), selection: Binding(get: { by }, set: { group in
                    store.selectBreakdown(group, fromChart: true)
                })) {
                    ForEach([UsageGroup.provider, .model, .project, .chat, .account, .app, .mac, .day].filter {
                        $0 == .provider || $0 == .day || store.availableBreakdowns.contains($0)
                    }, id: \.self) { group in
                        Text(name(group)).tag(group)
                    }
                }.pickerStyle(.inline).labelsHidden()
            } label: { title(way == .total ? UsageText.total : name(by), "square.3.layers.3d", false) }
            .accessibilityLabel(say("Usage.groupBy")).accessibilityValue(way == .total ? UsageText.total : name(by)).help(say("Usage.groupBy"))
            Menu {
                Picker(say("Usage.chartType"), selection: Binding(get: { way }, set: { $0.choose(in: store) })) {
                    ForEach(options, id: \.self) { style in
                        Label(style.shortTitle, systemImage: style.symbol).tag(style)
                    }
                }.pickerStyle(.inline).labelsHidden()
            } label: { title(way.shortTitle, way.symbol, short) }
            .accessibilityLabel(say("Usage.chartType")).accessibilityValue(way.title(picture)).help(way.title(picture))
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    }

    private var options: [UsagePicture.Way] {
        let styles: [UsagePicture.Way] = [.area, .parts, .days, .running]
        return styles.map { $0.grouped(way.grouped) }.filter { $0 != .split || picture.canSplit(store.measure) } + [.total]
    }
    private func title(_ text: String, _ symbol: String, _ short: Bool) -> some View {
        HStack(spacing: 5) {
            if short { Image(systemName: symbol) } else { Text(text).lineLimit(1) }
            Image(systemName: "chevron.down").font(.caption2).accessibilityHidden(true).foregroundStyle(.secondary)
        }.frame(minHeight: 24).contentShape(.rect)
    }
}

private extension UsagePicture.Way {
    var shortTitle: String {
        switch self {
        case .area, .layers: say("Usage.area")
        case .parts, .rowLines: say("Usage.lines")
        case .days, .columns: say("Usage.bars")
        case .running, .split: UsageText.running
        case .total: say("Usage.comparePeriods")
        }
    }
}
