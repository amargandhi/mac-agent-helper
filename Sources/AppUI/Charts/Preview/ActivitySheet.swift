import SwiftUI
import HelperCore
import struct SwiftUI.Text

struct ActivitySheet: View {
    var provider: Provider? = nil, year: Int? = nil, first = 32, compact = false
    var measure = UsageYear.Measure.tokens

    var body: some View {
        let y = Self.sample(year: year, weeks: compact ? PanelChart.weeks : nil, first: compact ? 0 : first)
        if compact {
            let picture = ActivityYearPicture(y, measure)
            let title = PanelWords.join([DashWords.tokens, Figures.whole(weeks: PanelChart.weeks)])
            VStack(spacing: 4) {
                HStack { Text(title).font(PanelLook.heading); Spacer(); Text(picture.figure).font(PanelLook.rowName) }
                ActivityYear(picture: picture, title: title, compact: true, preview: true)
            }.padding(.horizontal, PanelLook.edge)
        } else {
            UsageActivity(store: store(y))
        }
    }

    private func store(_ y: UsageYear) -> DashStore {
        let model = AppModel(previewFleet: .init(me: "", macs: [], accounts: [], needs: [], events: []), series: [:])
        let store = DashStore(model: model, part: .tokens)
        store.activityYear = year; store.activityMeasure = measure
        if let provider { store.only(.init(group: .provider, id: provider.rawValue, title: provider.title)) }
        model.years.keep(y, for: store.activityAsk)
        return store
    }

    static func sample(year: Int? = nil, weeks: Int? = nil, first: Int = 32, now: Date = Date(timeIntervalSince1970: 1_760_616_000)) -> UsageYear {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!
        c.firstWeekday = Calendar.current.firstWeekday
        let span = try! UsageYear.dates(year: year, weeks: weeks, now: now, c)
        let last = c.dateComponents([.day], from: span.from, to: c.startOfDay(for: span.to.addingTimeInterval(-0.001))).day!
        let unknown = weeks == nil ? [83, 84, 195, 292, 293] : [58, 59], start = c.component(.weekday, from: span.from)
        var days: [UsageYear.Day] = []
        for n in 0...last where n >= first && !unknown.contains(n) {
            let weekend = (start - 1 + n) % 7 == 0 || (start - 1 + n) % 7 == 6
            let quiet = [13, 14, 26, 44].contains(n / 7)
            if n != first && n != 248 && n < last - 3 && (weekend && n % 5 != 0 || quiet && n % 4 != 0 || n % 17 == 0) { continue }
            let volume = 1 + (n * 73 + n * n * 11) % 101
            let tokens = n == 248 ? 72_000_000 : volume * (weekend || quiet ? 340 : 14_230)
            let cost = n % 37 == 0 ? nil : Double(tokens) * 0.0000037
            days.append(.init(n: n, tokens: tokens, chats: 1 + volume % 13, usd: cost, isFloor: n % 19 == 0, model: n % 3))
        }
        return UsageYear(from: span.from, to: span.to, zone: c.timeZone.identifier, first: c.date(byAdding: .day, value: first, to: span.from),
                         days: days, models: ["Cedar 3", "Pine 2", "Maple 4"], distinctChats: weeks == nil ? 426 : 209, now: now,
                         isCounted: { !unknown.contains($0) })
    }
}
