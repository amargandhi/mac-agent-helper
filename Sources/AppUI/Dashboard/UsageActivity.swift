import SwiftUI
import HelperCore
import struct SwiftUI.Text

extension DashStore {
    var activityAsk: UsageYear.Ask {
        let q = query
        var ask = UsageYear.Ask(year: activityYear, account: q.account, mac: q.mac, provider: q.provider,
                     model: q.model, app: q.app, project: q.project, chat: q.chat)
        ask.providers = q.providers
        return ask
    }

    // The feed identity stays stable. Resolve the moving upper bound only after the report arrives.
    var linkedActivityAsk: UsageYear.Ask? {
        guard usage.phase == .ready, !usage.isOld, !usage.span.isEmpty else { return nil }
        var ask = activityAsk
        ask.year = nil
        ask.from = usage.span.lowerBound
        ask.to = usage.span.upperBound
        return ask
    }

    /// Keep the familiar twelve-month grid around a shorter report. Reuse the cached
    /// rolling year when it contains the selection, otherwise end at the selected day.
    var activityContextAsk: UsageYear.Ask? {
        guard var ask = linkedActivityAsk, let from = ask.from, let to = ask.to else { return nil }
        let calendar = Calendar(identifier: .gregorian), now = clock()
        let first = calendar.startOfDay(for: from)
        let end = calendar.startOfDay(for: to.addingTimeInterval(-0.001))
        guard let length = calendar.dateComponents([.day], from: first, to: end).day, length < 364,
              let recent = try? UsageYear.dates(year: nil, now: now, calendar) else { return nil }
        if first >= recent.from {
            ask.from = nil
            ask.to = nil
        } else {
            guard let start = try? UsageYear.dates(year: nil, now: to.addingTimeInterval(-0.001), calendar).from else { return nil }
            ask.from = start
        }
        return ask
    }

    func loadActivity(after age: TimeInterval = 300) async {
        guard let ask = linkedActivityAsk else { return }
        await model.years.load(ask, after: age, model: model)
    }
}

extension UsageYear {
    /// A reset can cut through the first day. Open just the hours counted in the square.
    func displayedDay(_ index: Int) -> Range<Date>? {
        guard (0..<length).contains(index) else { return nil }
        let lower = max(from, start(of: index))
        let upper = min(to, start(of: index + 1))
        return lower < upper ? lower..<upper : nil
    }
}

struct UsageActivity: View {
    @Bindable var store: DashStore

    var body: some View {
        let ask = store.linkedActivityAsk ?? store.activityAsk
        let read = store.model.years[ask]
        let contextAsk = read?.answer == nil ? nil : store.activityContextAsk
        let context = contextAsk.flatMap { store.model.years[$0]?.answer }
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { name(read); Spacer(minLength: 12); choices(read) }
                VStack(alignment: .leading, spacing: 8) { HStack(spacing: 8) { name(read) }; HStack(spacing: 8) { choices(read) } }
            }
            if let year = read?.answer, store.linkedActivityAsk != nil || store.model.isPreview && store.usage.phase == .reading {
                let picture = ActivityYearPicture(year, store.activityMeasure, ask: ask, accounts: store.model.fleet?.accounts ?? [], context: context)
                if year.length > 366 {
                    ScrollView(.horizontal) {
                        ActivityYear(picture: picture, preview: store.model.isPreview) { open($0, picture) }
                            .frame(width: CGFloat(picture.grid.columns) * 14 + 54)
                    }.defaultScrollAnchor(.trailing)
                } else {
                    ActivityYear(picture: picture, preview: store.model.isPreview) { open($0, picture) }
                }
            } else if read?.failed == true {
                Text(DashWords.eventsFailed).font(PanelLook.second).foregroundStyle(PanelLook.quiet)
            } else { ProgressView().controlSize(.small).frame(height: 38) }
        }.frame(maxWidth: .infinity, alignment: .leading)
        // The selected report loads first and remains usable if the surrounding days fail.
        .task(id: contextAsk) {
            if let contextAsk { await store.model.years.load(contextAsk, after: 300, model: store.model) }
        }
    }
    private func open(_ n: Int, _ picture: ActivityYearPicture) {
        guard let span = picture.displayedDay(n) else { return }
        store.open(day: span, title: picture.title(n))
    }
    @ViewBuilder private func name(_ read: YearReads.Reading?) -> some View {
        Text(DashWords.allActivity).font(.headline).accessibilityAddTraits(.isHeader)
        if store.place.day != nil || store.place.customDates != .year(nil) {
            Button { store.pick(year: nil) } label: {
                Label(say("Activity.last"), systemImage: "square.grid.3x3.fill")
            }.buttonStyle(.borderless).font(.callout).fixedSize()
        }
        if read?.failed == true, read?.answer != nil { Text(DashWords.eventsFailed).font(PanelLook.note).foregroundStyle(PanelLook.quiet).lineLimit(1) }
    }
    @ViewBuilder private func choices(_ read: YearReads.Reading?) -> some View {
        Picker(DashWords.measure, selection: $store.activityMeasure) {
            Text(DashWords.tokens).tag(UsageYear.Measure.tokens)
            Text(DashWords.cost).tag(UsageYear.Measure.cost)
            Text(say("Chat.chatsMeasure")).tag(UsageYear.Measure.chats)
        }.pickerStyle(.segmented).controlSize(.small).fixedSize().labelsHidden()
        if !store.usage.dates.isEmpty {
            Text(store.usage.dates).font(PanelLook.second).foregroundStyle(PanelLook.quiet).fixedSize()
        }
    }
}
