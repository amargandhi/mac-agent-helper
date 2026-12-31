import Foundation
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

@MainActor struct UsageControlsTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/London")!
        return c
    }

    private func date(_ month: Int, _ day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    @Test func inclusiveCustomDatesHandleClockChangesAndInvalidSelections() throws {
        for (month, day, hours) in [(3, 29, 23), (10, 25, 25)] {
            let start = date(month, day, hour: 15)
            let chosen = try #require(UsageDates(start: start, end: start).interval(in: calendar))
            #expect(chosen.lowerBound == date(month, day))
            #expect(chosen.upperBound.timeIntervalSince(chosen.lowerBound) == Double(hours) * 3600)
        }
        let end = date(5, 6)
        #expect(UsageDates(start: date(5, 7), end: end).interval(in: calendar) == nil)
        #expect(UsageDates(start: end.addingTimeInterval(-1100 * 86400), end: end).interval(in: calendar) == nil)
    }

    @Test func calendarFollowsTheAcceptedReportAndDrillingBackRestoresTheRange() throws {
        let now = date(12, 30, hour: 14), s = DashPreview.usage.store(at: now)
        let span = date(12, 2)..<date(12, 26)
        s.pick(dates: span)
        s.showProviders([.codex, .claude])
        s.pick(group: .model)
        let q = s.query
        #expect(q.range == .custom && q.from == span.lowerBound && q.to == span.upperBound)
        #expect(q.provider == nil && q.providers == [.claude, .codex])
        #expect(s.linkedActivityAsk == nil)
        s.reads.keep(DashPreview.report(q, now), for: q)
        s.draw(force: true); s.seedActivity()
        let ask = try #require(s.linkedActivityAsk), answer = try #require(s.model.years[ask]?.answer)
        #expect(ask.from == span.lowerBound && ask.to == span.upperBound && ask.providers == q.providers)
        let context = try #require(s.activityContextAsk)
        #expect(context.providers == q.providers && context.year == nil && context.from == nil && context.to == nil)
        #expect(answer.length == 24 && answer.tokens.total == Double(s.usage.counts.total))
        #expect(!s.model.years.needs(ask, after: 300))
        #expect(s.usage.providers.compactMap(\.provider).allSatisfy { $0 != .antigravity })
        let bar = try #require(s.usage.bars.first { $0.from == date(12, 5) })
        s.open(day: date(12, 5)..<date(12, 6), title: "5 Dec")
        let hourly = DashPreview.report(s.query, now)
        #expect(bar.tokens == Double(hourly.total.tokens.total))
        #expect(s.query.from == date(12, 5) && s.query.to == date(12, 6))
        #expect(s.query.providers == q.providers && s.linkedActivityAsk == nil)
        s.back()
        #expect(s.query == q && s.linkedActivityAsk == ask)
        s.pick(range: .days30)
        #expect(s.query.from == nil && s.query.to == nil && s.place.customDates == nil)
    }

    @Test func partialDaysDoNotGainHoursWhenOpenedFromActivity() {
        let from = date(10, 24, hour: 17), to = date(10, 26, hour: 6)
        let year = UsageYear(from: from, to: to, zone: calendar.timeZone.identifier, first: from,
                             days: [], models: [], distinctChats: 0, now: to) { _ in true }
        #expect(year.displayedDay(0) == from..<date(10, 25))
        #expect(year.displayedDay(1) == date(10, 25)..<date(10, 26))
        #expect(year.displayedDay(2) == date(10, 26)..<to)
        #expect(year.displayedDay(-1) == nil && year.displayedDay(3) == nil)
    }

    @Test func rollingYearStaysStableUntilTheLocalDateChanges() throws {
        let s = DashPreview.usage.store(at: date(12, 29, hour: 12))
        s.pick(year: nil)
        let q = s.query
        #expect(s.place.customDates?.title == say("Activity.last"))
        s.clock = { self.date(12, 29, hour: 17) }
        #expect(q == s.query)
        s.clock = { self.date(12, 30, hour: 1) }
        #expect(q != s.query && s.query.to == date(12, 31))
        s.pick(year: 2025)
        #expect(s.place.customDates?.title == "2025" && s.query.to == date(1, 1))
    }

    @Test(arguments: [DashPreview.byModel, .modelYear, .cost, .costPart])
    func bothPlotsFitAboveTheFold(_ preview: DashPreview) {
        let s = preview.store(at: ChartSamples.now)
        let content = VStack(alignment: .leading, spacing: DashLook.gap) {
            UsageMain(store: s, picture: s.usage)
            UsageActivity(store: s)
        }
        // The 900 × 600 window has a 184-point sidebar and a 52-point toolbar.
        let width = 900 - 184 - 2 * DashLook.edge
        let size = NSHostingController(rootView: content).sizeThatFits(in: .init(width: width, height: 2000))
        #expect(size.width <= width + 0.5)
        #expect(size.height <= 600 - 52 - DashLook.edge, "Charts need \(size.height) points before the totals")
    }

    @Test func unreadPreviewDaysStayUnknownInBothCharts() throws {
        let s = DashPreview.costPart.store(at: ChartSamples.now)
        let ask = try #require(s.linkedActivityAsk)
        let year = try #require(s.model.years[ask]?.answer)
        #expect(s.usage.isPartial && year.cost.isFloor == true)
        #expect(!year.gaps.isEmpty && year.gaps.allSatisfy { $0.why == .unknown })
    }

    @Test func surroundingWeeksKeepTheirDatesButDoNotCountTowardsTheReport() throws {
        let now = date(12, 30, hour: 14)
        let context = ActivitySheet.sample(now: now)
        let from = date(10, 24, hour: 17), to = date(10, 26, hour: 6)
        let selected = UsageYear(from: from, to: to, zone: calendar.timeZone.identifier, first: from,
                                 days: [.init(n: 1, tokens: 321, chats: 1)], models: [], distinctChats: 1,
                                 now: now) { _ in true }
        let picture = ActivityYearPicture(selected, .tokens, context: context)
        let first = picture.selection.lowerBound
        #expect(first > 0 && picture.selection.count == 3 && picture.grid.columns >= 52)
        #expect(picture.facts == ActivityYearPicture(selected, .tokens).facts)
        #expect(picture.displayedDay(first) == from..<date(10, 25))
        #expect(picture.displayedDay(first + 2) == date(10, 26)..<to)
        #expect(picture.displayedDay(first - 1) == date(10, 23)..<date(10, 24))
        #expect(picture.detail(first + 1).contains("321"))
        #expect(picture.detail(first - 1) == ActivityYearPicture(context, .tokens).detail(first - 1))
        #expect(picture.displayedDay(-1) == nil && picture.displayedDay(context.length) == nil)
        #expect(ActivityYearPicture(selected, .tokens, context: ActivitySheet.sample(year: 2024)).context == nil)
    }

    @Test func oldSelectionsUseTheSurroundingWeeksFromThatYear() throws {
        let now = date(12, 30, hour: 14), s = DashPreview.usage.store(at: now)
        let end = try #require(calendar.date(byAdding: .year, value: -1, to: date(8, 6)))
        let start = try #require(calendar.date(byAdding: .day, value: -30, to: end))
        s.pick(dates: start..<end)
        s.reads.keep(DashPreview.report(s.query, now), for: s.query)
        s.draw(force: true)
        let ask = try #require(s.activityContextAsk)
        #expect(ask.to == end && ask.from == calendar.date(byAdding: .year, value: -1, to: end))
    }

    @Test func annualGridAndModelChartShareTheReport() throws {
        let s = DashPreview.modelYear.store(at: ChartSamples.now)
        let ask = try #require(s.linkedActivityAsk)
        let year = try #require(s.model.years[ask]?.answer)
        #expect(s.usageWay == .layers && s.usage.group == .model && s.place.customDates == .year(nil))
        #expect((365...366).contains(year.length) && s.activityContextAsk == nil)
        #expect(year.from == s.usage.span.lowerBound && year.to == s.usage.span.upperBound)
        #expect(year.tokens.total == Double(s.usage.counts.total))
        #expect(ActivityGrid(year).columns >= 52)
    }

    @Test func providerChoicesAndDrillDownRemainDistinct() throws {
        let s = DashPreview.usage.store(at: ChartSamples.now)
        s.showProviders([.codex, .antigravity])
        let multi = s.query
        let filter = UsageFilter(group: .provider, id: "codex", title: "Codex")
        s.only(filter)
        #expect(s.visibleProviders == [.codex] && s.query.providers == nil)
        s.back()
        #expect(s.query == multi)
        s.showProviders([.claude]); s.showProviders([])
        #expect(s.query.provider == .claude && s.query.providers == nil)
        s.showProviders(Set(Provider.allCases))
        #expect(s.query.provider == nil && s.query.providers == nil)
    }

    @Test func groupingIsDiscoverableFromTheChartAndTheTable() {
        let store = DashPreview.usage.store(at: ChartSamples.now)
        store.usageWay = .area
        store.selectBreakdown(.model, fromChart: false)
        #expect(store.usageWay == .layers && store.place.group == .model)
        store.selectBreakdown(.provider, fromChart: true)
        #expect(store.usageWay == .area && store.place.group == .provider)
        store.usageWay = .parts
        store.selectBreakdown(.model, fromChart: true)
        #expect(store.usageWay == .rowLines && store.place.group == .model)
        store.only(UsageFilter(group: .model, id: "sample", title: "Model"))
        #expect(!store.availableBreakdowns.contains(.model))
        store.selectBreakdown(.model, fromChart: true)
        #expect(store.place.group != .model)
        store.usageWay = .total
        store.selectBreakdown(.app, fromChart: false)
        #expect(store.usageWay == .total && store.place.group == .app)
    }

    @Test func everyBandTouchesItsNeighbourAndRetainsIndividualReadings() throws {
        let s = DashPreview.byModel.store(at: ChartSamples.now)
        for way in [UsagePicture.Way.area, .layers] {
            let t = UsageTrend(s.usage, .tokens, way)
            #expect(t.series.count >= 2 && t.area && !t.columns)
            for i in s.usage.bars.indices {
                var base = 0.0
                for line in t.series {
                    let upper = try #require(line.runs.first?[i])
                    let lower = try #require(line.floors.first?[i])
                    let individual = try #require(line.values[i])
                    #expect(upper.x == t.stops[i] && lower.x == upper.x && lower.y == base)
                    #expect(abs((upper.y - lower.y) * t.top - individual) < 0.001)
                    #expect(upper.y >= lower.y && upper.y <= 1)
                    #expect(line.heights[i] == upper.y * t.top)
                    base = upper.y
                }
                #expect(abs(base * t.top - s.usage.bars[i].value(.tokens)) < 20)
            }
        }
    }

    @Test func unknownDaysBreakTheStackAndDoNotBecomeZero() throws {
        let now = date(12, 30, hour: 12)
        var r = DashPreview.report(UsageQuery(.days7, by: .model), now)
        r.bars[2] = UsageBar(from: r.bars[2].from, to: r.bars[2].to, counted: false)
        let p = UsagePicture(r, rows: r.rows, left: 0, group: .model, isOld: false, problem: nil, isDown: false, me: nil, now: now)
        for way in [UsagePicture.Way.area, .layers] {
            let t = UsageTrend(p, .tokens, way)
            #expect(t.series.allSatisfy { $0.runs.count == 2 && $0.floors.count == 2 && $0.heights[2] == nil })
        }
    }

    @Test func releaseDaysRespectCalendarProvidersAndModels() throws {
        let now = date(12, 30, hour: 12)
        var q = UsageQuery(.days30)
        let bars = DashPreview.report(q, now).bars
        func marks(_ q: UsageQuery) -> [UsageRelease.Mark] { UsageRelease.marks(bars, query: q, zone: .current) }
        #expect(marks(q).map(\.index) == [10, 20])
        #expect(marks(q).last?.names.count == 2)
        q.providers = [.codex, .antigravity]
        #expect(marks(q).map(\.index) == [10])
        q.providers = nil; q.model = "claude-sonnet-5-6"
        #expect(marks(q).first?.names == ["Claude Sonnet 5.6"])
        #expect(!UsageRelease(.claude, "Claude Sonnet 5", 20260630).matches("claude-sonnet-5-6"))
    }

    @Test func modelLabelsKeepEveryReleaseAndFitAtBothEdges() {
        let releases = UsageRelease.known
        let marks = releases.enumerated().map { i, model in
            UsageRelease.Mark(index: i, date: date(1, 1), models: [model])
        }
        let stops = marks.indices.map { Double($0) / Double(marks.count - 1) }
        for width: CGFloat in [200, 480, 900, 1400] {
            let labels = ReleaseLabel.place(marks, stops: stops, width: width)
            #expect(labels.flatMap { $0.items.map(\.model) } == releases)
            #expect(labels.contains { $0.items.count > 1 })
            for (i, label) in labels.enumerated() {
                #expect(label.frame.minX >= 0 && label.frame.maxX <= width)
                #expect(label.frame.width >= ChartType.width(label.title) + 21)
                #expect(!labels.prefix(i).contains { $0.frame.intersects(label.frame) })
                #expect(label.items.allSatisfy { $0.brand.maker == Brand.of($0.model.provider).maker })
            }
        }
    }

    @Test func sameDayModelsHaveSeparateRowsAndTheirOwnIcons() {
        let models = Array(UsageRelease.known.prefix(2))
        let marks = [UsageRelease.Mark(index: 0, date: date(2, 5), models: models)]
        let labels = ReleaseLabel.place(marks, stops: [0.5], width: 400)
        #expect(labels.map(\.title) == models.map(\.name))
        #expect(Set(labels.map { $0.frame.midY }).count == 2)
        #expect(labels.map { $0.items[0].brand.maker } == ["anthropic", "openai"])
    }
}
