import Foundation
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

@MainActor struct ActivityYearTests {
    @Test func tokensAndPricePreviewsShowTheYearForTheirCurrentFilters() throws {
        for preview in [DashPreview.usage, .cost, .costPart, .byApp, .byModel, .oneProject, .oneChat] {
            let s = preview.store
            let year = try #require(s.model.years[s.activityAsk]?.answer)
            #expect(year.length >= 365 && s.reading.year == s.activityAsk)
        }
    }

    private func calendar(_ start: Int) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/London")!; c.firstWeekday = start
        return c
    }

    @Test(arguments: [1, 2]) func weeksAndLocalMidnight(_ first: Int) throws {
        let c = calendar(first), y = ActivitySheet.sample(year: 2024)
        let grid = ActivityGrid(y, calendar: c, locale: Locale(identifier: "en-GB"))
        #expect(y.length == 366)
        #expect(grid.column(0) == 0)
        #expect(grid.row(0) == (first == 1 ? 1 : 0))
        #expect(grid.weekdays == (first == 1 ? ["Mon", "Wed", "Fri"] : ["Tue", "Thu", "Sat"]))
        #expect(grid.columns == 53)
        #expect(c.component(.day, from: y.start(of: 59)) == 29)
        for (month, day, hours) in [(3, 31, 23), (10, 27, 25)] {
            let date = try #require(c.date(from: DateComponents(year: 2024, month: month, day: day)))
            let n = try #require(c.dateComponents([.day], from: y.from, to: date).day)
            #expect(y.start(of: n) == date)
            #expect(y.start(of: n + 1).timeIntervalSince(date) == Double(hours * 3600))
            #expect(grid.row(n) == (first == 1 ? 0 : 6))
            #expect(grid.row(n + 1) == (first == 1 ? 1 : 0))
        }
    }

    @Test func partialWeeksAndPicking() {
        let grid = ActivityGrid(ActivitySheet.sample(year: 2012), calendar: calendar(2))
        #expect(grid.columns == 54)
        #expect(grid.row(0) == 6 && grid.column(1) == 1)
        #expect(grid.row(365) == 0 && grid.column(365) == 53)
        let fit = ActivityGrid.Fit(grid, width: 720)
        #expect(fit.width <= 720.001)
        #expect(fit.day(at: CGPoint(x: fit.left + 1, y: fit.top + 1)) == nil)
        #expect(fit.day(at: CGPoint(x: fit.rect(1).maxX + 0.5, y: fit.rect(1).midY)) == 1, "the gap belongs to the squares beside it")
        #expect(fit.day(at: CGPoint(x: fit.rect(365).midX, y: fit.height - 1)) == nil)
        for layout in [fit, ActivityGrid.Fit(grid, width: 310, compact: true)] {
            for n in layout.grid.first..<grid.length {
                let r = layout.rect(n)
                #expect(layout.day(at: CGPoint(x: r.midX, y: r.midY)) == n)
            }
        }
        let last = grid.last(columns: 13)
        #expect(last.columns == 13 && last.column(365) == 12)
        #expect(last.move(last.first, .left) == last.first)
        #expect(grid.move(5, .left) == 0 && grid.move(0, .up) == 0)
        #expect(grid.move(361, .right) == 365 && grid.move(365, .down) == 365)
        #expect(grid.move(10, .right) == 17 && grid.move(10, .left) == 3)
        #expect(grid.move(10, .up) == 9 && grid.move(10, .down) == 11)
    }

    @Test(arguments: ["en-GB", "ja", "zh-Hans"]) func monthNamesFit(_ code: String) {
        for year in [ActivitySheet.sample(), ActivitySheet.sample(year: 2012)] {
            let grid = ActivityGrid(year, calendar: calendar(2), locale: Locale(identifier: code))
            for width: CGFloat in [480, 720, 1100, 310] {
                let fit = ActivityGrid.Fit(grid, width: width, compact: width == 310)
                var edge: CGFloat = fit.left
                let labels = fit.labels
                #expect(labels.count >= (width == 310 ? 4 : 7))
                for label in labels {
                    #expect(label.x >= edge)
                    #expect(year.months.contains { abs(fit.rect($0.from).minX - label.x) < 0.001 })
                    edge = label.x + F.width(label.name)
                    #expect(edge <= fit.width)
                }
            }
        }
    }

    @Test func partialMonthYieldsToTheFirstFullMonth() throws {
        let c = calendar(2)
        let now = try #require(c.date(from: DateComponents(year: 2025, month: 1, day: 30, hour: 12)))
        let grid = ActivityGrid(ActivitySheet.sample(now: now), calendar: c, locale: Locale(identifier: "en-GB"))
        let fit = ActivityGrid.Fit(grid, width: 900)
        #expect(fit.labels.first?.name == "Feb")
        #expect(fit.side == 13 && fit.gap == 3)
        let small = ActivityGrid.Fit(grid, width: 550)
        #expect(small.side < 10 && small.gap == 2)
        #expect(ActivityGrid.Fit(grid, width: 500, compact: true).grid.columns == 26)
        #expect(ActivityGrid.Fit(grid, width: 150, compact: true).grid.columns == 13)
    }

    @Test func factsComeFromTheAnswer() throws {
        var y = ActivitySheet.sample()
        y.distinctChats = 79
        y.cost.total = 42.99; y.cost.isFloor = true
        let chats = ActivityYearPicture(y, .chats), cost = ActivityYearPicture(y, .cost)
        #expect(chats.facts.first == DashWords.chats(79))
        #expect(cost.facts.first == say("Usage.least", Figures.dollars(42)))
        #expect(cost.months.count == y.months.count)
        let unpriced = try #require(y.days.first { $0.usd == nil })
        #expect(cost.detail(unpriced.n).contains(say("Panel.cost.unknown")))
        let reasons = Set(y.gaps.map { cost.detail($0.from) })
        for words in [DashWords.noRecord, say("Chart.more.key.unread"), say("Activity.none")] {
            #expect(reasons.contains { $0.contains(words) })
        }
    }

    @Test func filtersFollowThePageAndBackKeepsTheYear() async {
        let s = DashPreview.usage.store, y = ActivitySheet.sample(year: 2024)
        s.go { p in
            p.filters = [.init(group: .account, id: "claude/a", title: "A"), .init(group: .provider, id: "claude", title: "Claude"),
                         .init(group: .mac, id: "mini", title: "Mini"), .init(group: .model, id: "m", title: "M"),
                         .init(group: .app, id: "x", title: "X"), .init(group: .project, id: "p", title: "P"),
                         .init(group: .chat, id: "c", title: "C")]
        }
        s.activityYear = 2024
        let ask = UsageYear.Ask(year: 2024, account: "claude/a", mac: "mini", provider: .claude, model: "m", app: "x", project: "p", chat: "c")
        #expect(s.activityAsk == ask && s.reading.year == ask)
        s.pick(range: .days30)
        let was = s.place, day = y.start(of: 90)..<y.start(of: 91)
        s.open(day: day, title: "Sunday")
        #expect(s.place.day == day && s.activityAsk == ask)
        s.back()
        #expect(s.place == was && s.activityAsk == ask)
        let revision = s.model.years.revision
        await s.model.years.load(ask, after: 0, model: s.model)
        #expect(s.model.years.revision == revision)
    }

    @Test func contrastAndOrder() {
        var colours = [ActivityInk.base]
        for provider in Provider.allCases { colours.append(Colours.both(.of(provider))) }
        for hex: UInt32 in [0xFFFFBB, 0x020304] { colours.append(Colours.both(.init(family: .plain, own: hex))) }
        for pair in colours {
            for dark in [false, true] {
                let ground = Lab(dark ? 0x202124 : 0xF7F7F8)
                var previous = dark ? ActivityInk.empty.dark : ActivityInk.empty.light
                let ramp = ActivityInk.steps(dark ? pair.dark : pair.light, dark: dark)
                #expect(ramp.count == 4)
                for colour in ramp {
                    #expect(dark ? colour.brightness > previous.brightness : colour.brightness < previous.brightness)
                    #expect(colour.contrast(previous) >= 1.25)
                    previous = colour
                }
                #expect(previous.contrast(ground) >= 4.5)
            }
        }
    }

    @Test(.timeLimit(.minutes(1))) func oneReadForTwoViews() async {
        let reads = YearReads(), ask = UsageYear.Ask(year: 2024), y = ActivitySheet.sample(year: 2024)
        var calls = 0
        let read: @MainActor () async -> UsageYear? = {
            calls += 1
            while reads.readers(ask) < 2 && !Task.isCancelled { await Task.yield() }
            return y
        }
        let first = Task { await reads.load(ask, after: 0, read: read) }
        await reads.load(ask, after: 0, read: read)
        await first.value
        #expect(calls == 1)
        #expect(reads[ask]?.answer == y)
        #expect(reads[.init(year: 2024, mac: "other")] == nil)
        await reads.load(ask, after: 300) { Issue.record("Read a fresh answer again"); return nil }
        await reads.load(ask, after: 0) { nil }
        #expect(reads[ask]?.failed == true)
        #expect(reads[ask]?.answer == y)
    }

    @Test func rolloverAndEviction() {
        let reads = YearReads(), y = ActivitySheet.sample(), ask = UsageYear.Ask()
        reads.keep(y, for: ask, at: y.to)
        #expect(reads.needs(ask, after: 300, now: y.to) == false)
        let next = y.start(of: y.length)
        reads.keep(y, for: ask, at: next)
        #expect(reads.needs(ask, after: 300, now: next))
        for i in 1...8 { reads.keep(y, for: .init(account: String(i)), at: next.addingTimeInterval(Double(i))) }
        #expect(reads[ask] == nil)
        #expect(reads[.init(account: "1")]?.answer == y)
    }

    @Test func panelYear() throws {
        let chart = PanelChart(.cost, .today, by: .provider, macs: .this, style: .year, only: ["claude"])
        #expect(chart.query(zone: "Europe/London") == nil)
        #expect(chart.yearAsk == UsageYear.Ask(weeks: 24, mac: "me", provider: .claude))
        let store = PanelPreview.graphYear.store
        let activity = try #require(store.picture.graph?.activity)
        #expect(activity.measure == .tokens)
        #expect(store.model.graphQueries.isEmpty)
        #expect(store.picture.graph?.title.contains(Figures.whole(weeks: 24)) == true)
    }

    @Test func drawingTime() throws {
        let y = ActivitySheet.sample(), picture = ActivityYearPicture(y, .tokens)
        #expect(picture == ActivityYearPicture(y, .tokens))
        let fit = ActivityGrid.Fit(picture.grid, width: 920)
        let start = ContinuousClock.now
        for _ in 0..<10 {
            let plot = ActivityPlot(picture: picture, fit: fit).frame(width: 920, height: fit.height)
            let image = try #require(ImageRenderer(content: plot).cgImage)
            #expect(image.width > 0)
        }
        print("ACTIVITY draw", start.duration(to: .now) / 10)
    }
}
