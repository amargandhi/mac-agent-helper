import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

@Suite @MainActor struct UsageTrendTests {
    private let start = Catalogue.seeded.start

    private func picture(_ report: UsageReport) -> UsagePicture {
        UsagePicture(report, rows: report.rows, left: report.rowsLeftOut, group: report.query.by ?? .project, isOld: false, problem: nil, isDown: false, me: nil, now: report.to)
    }

    @Test func aGapBreaksTheCurveAndZeroIsAReading() throws {
        let values: [Int?] = [0, 8, 1, 1, 17, 0, nil, 3]
        var total = UsageFigures()
        let bars = values.enumerated().map { i, n in
            let date = start.addingTimeInterval(Double(i) * 86400)
            let f = UsageFigures(tokens: .init(newInput: n ?? 0), cost: .init(unpriced: n ?? 0))
            total += f
            return UsageBar(from: date, to: date.addingTimeInterval(86400), figures: f,
                            parts: n == nil ? [] : [.init(provider: .claude, figures: f)], counted: n != nil)
        }
        let p = picture(.init(query: .init(), from: start, to: bars.last!.to, zone: "UTC", hourly: false, total: total, bars: bars))
        let t = UsageTrend(p, .tokens, .parts), line = try #require(t.series.first)
        #expect(t.missing.count == 1 && t.labels.count == 3 && line.runs.map(\.count) == [6, 1])
        #expect(line.values == values.map { $0.map(Double.init) })
        for run in line.runs {
            let m = Mono.tangents(run)
            for (a, b) in zip(run, run.dropFirst()) {
                #expect(abs(Mono.value(run, m, at: a.x) - a.y) < 1e-10)
                for step in 1...20 {
                    let y = Mono.value(run, m, at: a.x + (b.x - a.x) * Double(step) / 20)
                    #expect(y >= min(a.y, b.y) - 1e-10 && y <= max(a.y, b.y) + 1e-10)
                }
            }
        }
        let running = UsageTrend(p, .tokens, .running)
        #expect(running.series.first?.values == [0, 8, 9, 10, 27, 27, nil, 30])
        #expect(UsageTrend(p, .cost, .parts).series.first?.values[1] == nil)
    }

    @Test func fableAndUnpricedWorkBothCountAndThinkingOnlyCountsOnce() throws {
        let model = "claude-fable-5-2", prices = CataloguePrices(.builtIn)
        let rate = try #require(prices.price(.newInput, model: model, provider: .claude, at: start, inputTokens: 10))
        #expect(rate == 8)
        let f = UsageFigures(tokens: .init(newInput: 10, cacheRead: 100, output: 10, thinking: 4),
                             cost: .init(usd: 12, priced: 120, savedByCache: 2))
        let other = UsageFigures(tokens: .init(cacheWrite1h: 9), cost: .init(unpriced: 9))
        var total = f; total += other; total.chats = 2
        let day = UsageBar(from: start, to: start.addingTimeInterval(3600), figures: total,
                           parts: [.init(provider: .claude, figures: f), .init(provider: .codex, figures: other)])
        let r = UsageReport(query: .init(.today, by: .model), from: start, to: day.to, zone: "UTC", hourly: true,
                            total: total, bars: [day], rows: [.init(id: model, title: model, provider: .claude, figures: f, share: 120.0 / 129)])
        let p = picture(r), row = try #require(p.rows?.first)
        #expect(row.title == "Claude Fable 5.2" && row.values[.cost] == 12 && row.values[.tokens] == 120)
        #expect(p.providers.count == 2 && p.providers.last?.figures.cost.usd == nil)
        #expect(p.savings?.partial == true && p.savings?.amount == 2)
        #expect(p.segments.map(\.tokens) == ["10", "100", "9", "4", "6"])
        #expect(abs(p.segments.reduce(0.0) { $0 + ($1.share ?? 0) } - 1) < 1e-10)
        let t = UsageTrend(p, .tokens, .days)
        #expect(t.stops == [0.5] && t.labels == [0])
        let first = try #require(t.series.first)
        #expect(first.filter == UsageFilter(group: .provider, id: Provider.claude.rawValue, title: Provider.claude.title))
        #expect(t.amount(first, at: p.bars[0]) == Figures.tokens(120))
        #expect(abs((t.series.last?.boxes.last?.y1 ?? 0) * t.top - 129) < 1e-10)
        var old = r; old.bars[0].parts = []
        #expect(picture(old).savings == nil)
    }

    @Test func effortsStandUnderTheirModelAndNowhereElse() throws {
        let s = DashPreview.byModel.store(at: ChartSamples.now), rows = try #require(s.usage.rows)
        let opus = try #require(rows.first { $0.id == "claude-opus-5-5" })
        #expect(opus.modes.count == 3 && opus.modes[0].title == DashWords.effortOf("xhigh") && opus.modes[2].title.contains(DashWords.effortOf("high")))
        #expect(rows.first { $0.id == "gemini-3.5-pro" }?.modes.isEmpty == true)
        #expect(DashPreview.usage.store(at: ChartSamples.now).usage.rows?.allSatisfy(\.modes.isEmpty) == true)
        // One line that names no effort says nothing the row does not.
        var row = UsageRow(id: "m", title: "m", figures: UsageFigures(), share: 1)
        row.variants = [UsageVariant(effort: nil, fast: nil, ids: ["m"], figures: UsageFigures())]
        #expect(UsagePicture.Row.modes(row).isEmpty)
        row.variants![0].effort = "high"
        #expect(UsagePicture.Row.modes(row).count == 1)
    }

    @Test func partialAnswerSurvivesTheWireAndTheCache() async throws {
        let s = DashPreview.usage.store(at: ChartSamples.now), q = s.query
        var r = try #require(s.reads.usage(q))
        r.coverage = .init([.init(id: "test", title: "Mac", complete: true, to: r.to, state: .live)])
        #expect(r.adding == nil && !s.usage.isPartial && s.usage.savings?.partial == false)
        // A sleeping Mac or a missing price also gives a partial reply. Only hours still being added make the counts partial.
        try await s.reads.takeUsage(Answer(req: "price", outcome: .partial, text: "Prices are missing.", raw: Wire.bytes(r)), for: q); s.draw()
        #expect(!s.usage.isPartial)
        r.adding = 2
        let sent = Answer(req: "partial", outcome: .partial, raw: Wire.bytes(r))
        let received = try Wire.decoder().decode(Answer.self, from: Wire.bytes(sent))
        try await s.reads.takeUsage(received, for: q)
        s.draw()
        #expect(s.usage.isPartial && s.usage.savings?.partial == true && s.usage.changes.isEmpty)
        s.pick(group: .day)
        #expect(s.usage.isPartial)
        r.adding = nil; s.reads.keep(r, for: q); s.pick(group: .project)
        #expect(!s.usage.isPartial)
    }

    @Test func sixQuietDaysAndOneGapStillHaveReadings() throws {
        let bars = (0..<7).map { i in
            let d = start.addingTimeInterval(Double(i) * 86400)
            return UsageBar(from: d, to: d.addingTimeInterval(86400), counted: i != 2)
        }
        var r = UsageReport(query: .init(.days7), from: start, to: bars.last!.to, zone: "UTC", hourly: false, total: .init(), bars: bars)
        let p = picture(r), t = UsageTrend(p, .tokens, .parts)
        #expect(!p.isEmpty && !p.isUncounted && p.onlyPeriods)
        let line = try #require(t.series.first)
        #expect(line.values == [0, 0, nil, 0, 0, 0, 0] && line.runs.map(\.count) == [2, 4])
        #expect(t.missing.count == 1 && t.reading(p.bars[2]).contains(PanelWords.notCounted))
        for i in r.bars.indices { r.bars[i].counted = false }
        #expect(picture(r).isUncounted)
        for i in r.bars.indices { r.bars[i].counted = true }
        #expect(picture(r).isEmpty)
    }

    @Test func anUnpricedProjectIsNotFreeAndTheHourEndsAtItsRightEdge() {
        let priced = UsageFigures(tokens: .init(output: 10), cost: .init(usd: 1, priced: 10))
        let unpriced = UsageFigures(tokens: .init(output: 10), cost: .init(unpriced: 10))
        var mixed = priced; mixed += unpriced
        var total = mixed; total += priced
        let middle = start.addingTimeInterval(3600), end = middle.addingTimeInterval(3600)
        let bars = [UsageBar(from: start, to: middle, figures: priced), UsageBar(from: middle, to: end, figures: mixed)]
        var a = UsageLine(id: "a", bars: 2), b = UsageLine(id: "b", bars: 2)
        a.add(priced, at: 0); a.add(unpriced, at: 1); b.add(priced, at: 1)
        var r = UsageReport(query: .init(.today, by: .project), from: start, to: end, zone: "UTC", hourly: true, total: total, bars: bars,
                            rows: [.init(id: "a", title: "Amber", figures: mixed, share: 2.0 / 3), .init(id: "b", title: "Jade", figures: priced, share: 1.0 / 3)])
        r.lines = [a, b]
        let p = picture(r), t = UsageTrend(p, .cost, .columns)
        #expect(t.reading(p.bars[0]).contains("Amber"))
        #expect(t.series.allSatisfy { t.amount($0, at: p.bars[1]) == nil })
        #expect(!t.reading(p.bars[1]).contains("Amber") && t.reading(p.bars[1]).contains(PanelWords.costWords(mixed.cost)))
        let running = UsageTrend(p, .tokens, .running)
        #expect(running.reading(p.bars[0]).hasPrefix(UsageText.until(PanelWords.clock(middle))))
    }

    @Test func onlyCompleteChatRowsSupplyProviderCounts() {
        let one = UsageFigures(tokens: .init(output: 5))
        let end = start.addingTimeInterval(3600)
        let bar = UsageBar(from: start, to: end, figures: .init(tokens: .init(output: 10)),
                           parts: [.init(provider: .claude, figures: one), .init(provider: .codex, figures: one)])
        var r = UsageReport(query: .init(.today, by: .chat), from: start, to: end, zone: "UTC", hourly: true,
                            total: .init(tokens: bar.figures.tokens, chats: 2), bars: [bar],
                            rows: [.init(id: "1", title: "Amber", provider: .claude, figures: one, share: 0.5),
                                   .init(id: "2", title: "Jade", provider: .codex, figures: one, share: 0.5)])
        #expect(picture(r).providers.map { $0.figures.chats } == [1, 1])
        r.rows[0].provider = nil
        #expect(UsageChatCounts.keys(picture(r)).count == 2)
        r.rows.removeFirst(); r.rowsLeftOut = 1
        #expect(UsageChatCounts.keys(picture(r)).count == 2)
    }

    @Test func aFailedCountRetriesAlone() async throws {
        let p = DashPreview.usage.store(at: ChartSamples.now).usage
        let keys = UsageChatCounts.keys(p), counts = UsageChatCounts()
        let first = try #require(keys.first)
        #expect(keys.count == 3)
        var asked: [Provider] = []
        @MainActor func load(_ q: UsageQuery) async -> UsageReport? {
            guard let k = keys.first(where: { $0.provider == q.provider }) else { return nil }
            asked.append(k.provider)
            if asked.count == 1 { return nil }
            return UsageReport(query: q, from: p.span.lowerBound, to: p.span.upperBound, zone: "UTC", hourly: false,
                               total: .init(tokens: k.tokens, requests: k.requests, chats: 3))
        }
        await counts.read(keys, to: p.span.upperBound, visible: { true }, load: load)
        #expect(asked == keys.map(\.provider) && counts.count(first) == nil)
        await counts.read(keys, to: p.span.upperBound, visible: { true }, load: load)
        #expect(asked == keys.map(\.provider) + [first.provider] && counts.count(first) == 3)
    }

    @Test func calendarBreakdownLeavesNoProjectSeriesAndNewTokensSurvivesNavigation() {
        let s = DashPreview.usage.store(at: ChartSamples.now)
        #expect(s.measure == .tokens)
        s.measure = .new; s.usageWay = .columns; s.pick(group: .day)
        let p = s.usage, chart = UsageTrend(p, .new, .columns)
        #expect(p.group == .day && !p.isHourly && p.bars.count == 7 && p.parts.isEmpty && chart.series.map(\.id) == ["total"])
        #expect(chart.series.first?.values == p.bars.map { Optional($0.value(.new)) })
        #expect(p.usesTrend(.split) && UsageTrend(p, .new, .split).running)
        s.go(.now); s.back()
        #expect(s.measure == .new && s.place.group == .day)
    }

    @Test func fiveKnownProjectsKeepTheirNamesAndFilters() throws {
        let end = start.addingTimeInterval(3600)
        let each = UsageFigures(tokens: .init(output: 8))
        let total = UsageFigures(tokens: .init(output: 40))
        let rows = (1...5).map { UsageRow(id: String($0), title: "P\($0)", figures: each, share: 0.2) }
        var report = UsageReport(query: .init(.today, by: .project), from: start, to: end, zone: "UTC", hourly: true,
                                 total: total, bars: [.init(from: start, to: end, figures: total)], rows: rows)
        report.lines = rows.prefix(4).map { row in
            var line = UsageLine(id: row.id, bars: 1); line.add(each, at: 0); return line
        }
        let p = picture(report), t = UsageTrend(p, .new, .columns)
        #expect(p.running(.new).map(\.name) == rows.map(\.title))
        #expect(p.canSplit(.new) && p.shown(.split, .new) == .split)
        #expect(!p.canSplit(.cached) && p.shown(.split, .cached) == .total)
        let fifth = try #require(t.series.last), filter = try #require(fifth.filter)
        #expect(fifth.name == "P5" && t.amount(fifth, at: p.bars[0]) == Figures.tokens(8))
        let store = DashPreview.usage.store(at: ChartSamples.now)
        store.only(filter)
        #expect(store.query.project == "5" && store.place.group == .chat)
        report.rowsLeftOut = 1
        #expect(UsageTrend(picture(report), .new, .columns).series.last?.filter == nil)
        report.rowsLeftOut = 0; report.rows[4].figures.tokens.output = 7
        #expect(picture(report).running(.new).last?.id == "others")
        report.rows = [rows[0]]; report.lines = report.lines.map { Array($0.prefix(1)) }
        report.total = each; report.bars[0].figures = each
        let one = picture(report)
        #expect(!one.canSplit(.new) && one.running(.new).first?.id == rows[0].id)
    }

    @Test func tokenGreysHaveDistinctSteps() {
        for scheme in [ColorScheme.light, .dark] {
            let greys = (0..<5).map { UsageTotals.grey($0, scheme) }.sorted()
            #expect(zip(greys, greys.dropFirst()).allSatisfy { $1 - $0 >= 0.16 })
        }
    }

    @Test(arguments: [(0, 2), (1, 30), (12, 0), (23, 58)])
    func theLastSlotKeepsItsWidthAndItsExactReading(_ hour: Int, _ minute: Int) throws {
        let now = ChartSamples.at(28, hour, minute)
        #expect(ChartSamples.usageClocks.contains(now))
        for range in ChartSamples.usageRanges {
            let report = try ChartSamples.usage(range, at: now), p = picture(report)
            let n = range == .today ? hour + (minute == 0 ? 0 : 1) : range == .days7 ? 7 : range == .days30 ? 30 : 90
            let total = Double(report.total.tokens.total), step = 1 / Double(n)
            #expect(p.bars.count == n && p.bars.last?.to == now && p.span.upperBound == now)
            #expect(p.ends.last == 1 && p.value(.tokens, at: 1) == total)
            let last = try #require(report.bars.last)
            #expect(p.index(1) == n - 1 && p.bars.last?.tokens == Double(last.figures.tokens.total))
            #expect(total - p.value(.tokens, at: 1 - step) == Double(last.figures.tokens.total))
            for way in UsagePicture.Way.allCases {
                let ticks: [RunningChart.Tick]
                if p.usesTrend(way) {
                    let t = UsageTrend(p, .tokens, way)
                    ticks = t.ticks(p)
                    #expect(t.stops.count == n && t.index(1) == n - 1)
                    #expect(zip(t.stops, t.stops.dropFirst()).allSatisfy { $1 - $0 >= step - 1e-9 })
                    var plotted = 0.0
                    for series in t.series {
                        let values = series.values.compactMap { $0 }
                        #expect(values.count == n)
                        plotted += t.running ? (values.last ?? 0) : values.reduce(0, +)
                        if t.columns {
                            let last = try #require(series.boxes.last)
                            #expect(last.x1 - last.x0 >= 0.77 * step)
                        }
                    }
                    #expect(plotted == total)
                } else {
                    let lines = way == .total ? p.all(.tokens) : p.running(.tokens)
                    ticks = p.ticks
                    #expect(RunningChart.isEnough(lines, singleInterval: true))
                    #expect(lines.filter { $0.role == .main }.reduce(0) { $0 + $1.total } == total)
                    for line in lines {
                        #expect(line.points.count == n + 1 && line.points.last?.x == 1)
                        #expect(zip(line.points, line.points.dropFirst()).allSatisfy { abs($1.x - $0.x - step) < 1e-9 })
                    }
                }
                for width in [CGFloat(220), 360, 560, 920] {
                    let labels = ChartType.fitting(ticks, in: width)
                    #expect(!labels.isEmpty && labels.allSatisfy { $0.left >= 0 && $0.right <= width })
                    #expect(zip(labels, labels.dropFirst()).allSatisfy { $0.right + 8 <= $1.left })
                }
            }
        }
    }

    @Test func clampedLabelsKeepTheLastFullDay() {
        let ticks = [RunningChart.Tick(x: 0.93, text: "Sun 27"), .init(x: 0.999, text: "Mon 28")]
        #expect(ChartType.fitting(ticks, in: 360).map(\.text) == ["Sun 27"])
        #expect(ChartType.fitting(ticks, in: 1400).map(\.text) == ["Sun 27", "Mon 28"])
        #expect(DashPreview.usage.store.clock() == ChartSamples.now)
    }

    @Test func onlyAnOpenDayIsNoRangeAndPickingItAgainChangesNothing() throws {
        let s = DashPreview.usage.store(at: ChartSamples.now)
        s.only(try #require(s.usage.bars.last))
        let day = try #require(s.place.day)
        #expect(!s.ranges.contains(.custom) && !s.place.dayTitle.isEmpty)
        s.pick(range: .custom)
        #expect(s.place.day == day && s.place.range == .days7)
        s.pick(range: .days30)
        #expect(s.place.day == nil && s.query.range == .days30)
    }

    @Test func theTotalPressedAgainBringsBackTheGraphBeforeIt() {
        let s = DashPreview.usage.store(at: ChartSamples.now)
        for way in UsagePicture.Way.allCases where way != .total {
            s.usageWay = way
            s.toggleTotal(); #expect(s.usageWay == .total)
            s.toggleTotal(); #expect(s.usageWay == way)
        }
    }

    /// What stands under the graph must not jump while somebody goes through its kinds.
    @Test func everyKindOfGraphHasOneHeight() {
        let s = DashPreview.usage.store(at: ChartSamples.now)
        let heights = UsagePicture.Way.allCases.map { way in
            s.usageWay = way
            return NSHostingController(rootView: UsageMain(store: s, picture: s.usage).chart).sizeThatFits(in: CGSize(width: 520, height: 5000)).height
        }
        #expect(Set(heights.map { $0.rounded() }).count == 1, "\(heights)")
    }

    @Test func aProviderBesideTheGraphShowsOnlyItself() throws {
        let s = DashPreview.usage.store(at: ChartSamples.now), all = s.usage.counts.total
        let claude = try #require(s.usage.providers.first { $0.provider == .claude })
        s.only(try #require(claude.filter))
        s.reads.keep(DashPreview.report(s.query, ChartSamples.now), for: s.query); s.draw()
        #expect(s.query.provider == .claude && s.usage.providers.map(\.provider) == [.claude] && s.usage.counts.total < all)
        #expect(UsagePicture.Source(provider: nil, figures: .init()).filter == nil)
        // Bars of providers need no second list of names, those of projects do.
        #expect(!UsageTrend(s.usage, .tokens, .days).byRow && UsageTrend(s.usage, .tokens, .columns).byRow)
    }

    @Test func claudePlanLabelIsLocalAndOnlyForAnAmbiguousTier() throws {
        let suite = "plan-label-" + UUID().uuidString
        let d = try #require(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        var a = AccountUsage(id: "claude/a", provider: .claude, plan: "max", displayName: "A", limits: Reading([], state: .live, at: start, source: "test"))
        #expect(PanelWords.accountPlan(a, defaults: d) == "Max")
        let key = try #require(PanelWords.ultraKey(a))
        d.set(true, forKey: key)
        #expect(PanelWords.accountPlan(a, defaults: d) == "Ultra")
        #expect(a.plan == "max")
        var other = a
        other.id = "claude/b"
        #expect(PanelWords.accountPlan(other, defaults: d) == "Max")
        other.provider = .codex
        #expect(PanelWords.ultraKey(other) == nil)
        a.plan = "max_5x"
        #expect(PanelWords.accountPlan(a, defaults: d) == "Max" && PanelWords.ultraKey(a) == nil)
        a.plan = "team"
        #expect(PanelWords.accountPlan(a, defaults: d) == "Team")
        d.removeObject(forKey: key)
        for label in ["Max 20×", "max_20x", "Claude Ultra", "ultra"] {
            a.plan = label
            #expect(PanelWords.accountPlan(a, defaults: d) == "Ultra")
        }
    }

    @Test func aPlanIsANameAndNotACode() {
        #expect(["max", "plus", "self_serve", "Max 20x", "ChatGPT Pro", ""].map(PanelWords.planName) == ["Max", "Plus", "Self Serve", "Max 20x", "ChatGPT Pro", ""])
    }

    @Test func widthsAndPointerStops() {
        let s = DashPreview.usage.store(at: ChartSamples.now)
        var p = s.usage
        for i in p.providers.indices { p.providers[i].figures.chats = 12345 + i }
        #expect(p.providers.count == 3 && UsageChatCounts.keys(p).isEmpty)
        func fits(_ child: some View, in available: CGFloat) {
            let size = NSHostingController(rootView: child).sizeThatFits(in: CGSize(width: available, height: 5000))
            #expect(size.width <= available + 0.5 && size.height > 0, "Needed \(size) in \(available) points")
        }
        for window in [CGFloat(860), 900, 1180, 1720] {
            let width = min(1480, window - 184) - 2 * DashLook.edge
            // Measure each child directly. TwoParts itself always returns the proposed width.
            let layout = UsageMain.layout, wide = width >= layout.least
            let left = wide ? ((width - layout.gap) * layout.share).rounded() : width
            let right = wide ? width - left - layout.gap : width
            #expect(wide == (window >= 900))
            fits(UsageSources(store: s, picture: p), in: left)
            fits(UsageTotals(picture: p), in: width)
            fits(UsageRows(store: s, picture: p).content(width: width), in: width)
            for way in UsagePicture.Way.allCases {
                s.usageWay = way
                let t = UsageTrend(p, .tokens, way)
                #expect(t.stops.indices.allSatisfy { t.index(t.stops[$0]) == $0 })
                fits(UsageMain(store: s, picture: p).chart, in: right)
            }
        }
    }
}
