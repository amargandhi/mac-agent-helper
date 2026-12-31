import AppKit
import Foundation
import HelperCore
import ReplayKit
import SwiftUI
import Testing
@testable import AppUI

/// Which graphs can be saved, and that each saves the figure it shows. All figures here are made up.
@Suite(.serialized) @MainActor struct UsageReplayGraphTests {
    private let now = Date(timeIntervalSince1970: 1_798_600_000)
    private func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
    private func points(_ all: [(Double, Double?)]) -> [SeriesPoint] { all.map { .init(at: at($0.0), value: $0.1) } }

    private func picture(_ values: [(tokens: Int?, usd: Double?)]) -> UsagePicture {
        var total = UsageFigures()
        let bars = values.enumerated().map { i, v in
            let f = UsageFigures(tokens: .init(newInput: v.tokens ?? 0), cost: v.usd.map { .init(usd: $0, priced: v.tokens ?? 0) } ?? .init(unpriced: v.tokens ?? 0)); total += f
            return UsageBar(from: at(Double(i) * 1440), to: at(Double(i + 1) * 1440), figures: f, parts: (v.tokens ?? 0) == 0 ? [] : [.init(provider: .claude, figures: f)], counted: v.tokens != nil)
        }
        let report = UsageReport(query: .init(), from: now, to: bars.last!.to, zone: "UTC", hourly: false, total: total, bars: bars)
        return UsagePicture(report, rows: [], left: 0, group: .project, isOld: false, problem: nil, isDown: false, me: nil, now: report.to)
    }
    @Test func theTokensPageSavesItsOwnTotalAndItsKnownPrices() throws {
        let p = picture([(100, 1), (50, nil), (nil, nil), (0, 0), (30, 2)])
        let tokens = try p.replay(.tokens), spend = try p.replay(.cost)
        #expect(tokens.samples.map(\.tokens) == [0, 100, 150, nil, 150, 150, 180] && tokens.totalTokens == 180 && tokens.partial)
        #expect(spend.metric == .spend && spend.samples.map(\.usd) == [0, 1, nil, 1, 1, 3] && spend.estimatedUSD == 3 && spend.partial)
        // The one on the page comes first. Part of the tokens has no card.
        #expect(p.picks(.tokens).map(\.metric) == [.tokens, .spend] && p.picks(.cost).map(\.metric) == [.spend, .tokens])
        #expect(p.picks(.new).isEmpty && p.picks(.cached).isEmpty && UsagePicture().picks(.tokens).isEmpty)
        #expect(throws: ReplayError.noData) { try p.replay(.cached) }
    }
    /// Every token is counted and one price is missing. The tokens are not called partial, and the price is never shown as if it were whole.
    @Test func aMissingPriceIsSaidOfThePriceAlone() throws {
        let p = picture([(100, 1), (50, nil), (30, 2)]), tokens = try p.replay(.tokens), spend = try p.replay(.cost)
        #expect(!tokens.partial && tokens.totalTokens == 180 && tokens.estimatedUSD == nil && !tokens.samples.contains { $0.tokens == nil })
        #expect(spend.partial && spend.estimatedUSD == 3 && spend.totalTokens == nil)
        let whole = picture([(100, 1), (30, 2)]), both = try whole.replay(.tokens)
        #expect(!both.partial && both.totalTokens == 130 && both.estimatedUSD == 3)
    }
    @Test(arguments: [PanelPreview.graphTokens, .graphCost]) func theMenuBarSavesTheFigureItShows(_ preview: PanelPreview) throws {
        let store = preview.store, g = try #require(store.picture.graph), t = try #require(g.total), pick = try #require(store.picks(g).first), card = try pick.card()
        #expect(pick.metric == card.metric && card.metric == (g.chart.kind == .cost ? .spend : .tokens))
        let end = try #require(card.samples.last), last = end.usd ?? end.tokens.map(Double.init) ?? -1
        #expect(abs(last - t.whole.total) <= max(1, t.whole.total * 1e-9))
        #expect(zip(card.samples, card.samples.dropFirst()).allSatisfy { $0.seconds < $1.seconds })
        #expect(card.duration <= t.to.timeIntervalSince(t.from) + 1)
    }
    @Test func theMenuBarSavesAWeekOfOneAccountOnly() throws {
        let store = PanelPreview.graph.store; store.choose(chart: PanelChart(.week, style: .lines))
        var g = try #require(store.graph); #expect(g.bars.count > 1 && store.picks(g).isEmpty)
        var bar = try #require(g.bars.first); let name = try #require(bar.seriesName)
        bar.lastPoint = .init(at: now, value: 12); bar.weeklyReset = LimitReset(account: bar.id, window: "week", observedAt: at(-590), expectedAt: at(-590), resetsAt: nil, used: 1, usedBefore: 97, readBefore: at(-600)); g.bars = [bar]
        store.model.series[name] = Series(id: name, title: "", unit: "%", points: points([(-12_000, 5), (-900, 50), (-601, 90), (-500, 4)]))
        let card = try #require(try store.weekReplay(g.bars) { now }?())
        #expect(card.samples.compactMap(\.used) == [50, 90, 97, 1, 4, 12] && card.samples.count(where: \.reset) == 1)
    }
    @Test func exportFromAnOpenCardUsesTheLimitShownEvenWhenItFallsBackToTheWeek() throws {
        let store = PanelPreview.openAccount.store
        let id = try #require(store.openAccount)
        let first = try #require(store.accountHistory(of: id))
        let short = try #require(first.savePick)
        #expect(first.meter.id == "5h")
        #expect(try short.card().samples.last?.used == first.meter.allowance?.points.first?.value)
        store.model.series[AccountsPicture.series(id, "5h")] = nil
        let name = AccountsPicture.series(id, "week")
        store.model.series[name] = Series(id: name, title: "", unit: "%", points: [
            .init(at: Date().addingTimeInterval(-3600), value: 25)
        ])
        // A fresh five-hour period has no estimate after its single reading either.
        let i = try #require(store.model.fleet?.accounts.firstIndex { $0.id == id })
        let j = try #require(store.model.fleet?.accounts[i].paces?.firstIndex { $0.windowID == "5h" })
        store.model.fleet?.accounts[i].paces?[j].usedNow = nil
        let fresh = PanelStore(model: store.model)
        let week = try #require(fresh.accountHistory(of: id))
        #expect(week.meter.id == "week")
        let card = try #require(try week.savePick?.card())
        #expect(card.samples.compactMap(\.used) == [25, 48])
    }

    @Test func expandedAccountSavesOnlyProviderReadingsWithGapsAndResets() throws {
        var meter = try #require(PanelPreview.openAccount.store.accounts.all.first?.graph)
        var allowance = Allowance(account: "private@example.invalid", kind: .fiveHour, from: at(-60), resets: at(240), now: now)
        allowance.points = points([(-10, 6), (0, 7)])  // the second is an estimate
        meter.id = "5h"
        meter.allowance = allowance
        let reset = LimitReset(account: "private-id", window: meter.id, observedAt: at(-60), expectedAt: at(-60),
                               resetsAt: nil, used: 1, usedBefore: 97, readBefore: at(-62))
        var series = Series(id: "private-id", title: allowance.account, unit: "%", points: points([(-320, 10), (-90, 89), (-40, 4)]))
        series.gaps = [.init(from: at(-30), to: at(-20), why: .sleep)]
        let history = PanelStore.AccountHistory(meter: meter, value: AllowanceFacts.history(allowance, points: series.points),
                                                series: series, reset: reset)
        let pick = try #require(history.savePick), card = try pick.card()
        #expect(pick.metric == .usage && card.metric == .usage && card.partial)
        #expect(card.samples.map(\.used) == [89, 97, 1, 4, nil, 6])
        #expect(card.samples.filter(\.reset).map(\.used) == [1])
        #expect(card.duration == 80 * 60)
        #expect(PanelStore.AccountHistory(meter: meter, value: allowance, series: nil, reset: nil).savePick == nil)
    }

    @Test func theAccountsPageUsesWhatIsReadAlreadyAndNoEstimate() throws {
        let store = DashPreview.accountHours.store, id = try #require(store.accounts.chosen?.id), limit = try #require(store.accounts.limit), it = try #require(limit.allowance)
        let clock = store.clock(), name = AccountsPicture.series(id, limit.id), read = try #require(limit.meter.allowance?.points.first)
        func p(_ minutes: Double, _ v: Double) -> SeriesPoint { .init(at: clock.addingTimeInterval(minutes * 60), value: v) }
        let i = try #require(store.model.fleet?.accounts.firstIndex { $0.id == id }), k = try #require(store.model.fleet?.accounts[i].paces?.firstIndex { $0.windowID == limit.id })
        store.model.fleet?.accounts[i].paces?[k].reset = LimitReset(account: id, window: limit.id, observedAt: p(-60, 0).at, expectedAt: p(-60, 0).at, resetsAt: nil, used: 1, usedBefore: 96, readBefore: p(-62, 0).at)
        // The menu bar still has the end of the period before. The page itself begins at the reset.
        store.model.series[name] = Series(id: name, title: "", unit: "%", points: [p(-120, 40), p(-90, 80), p(-62, 96), p(-50, 77)])
        store.reads.keep([p(-60, 1), p(-30, 3)], for: name, from: p(-60, 0).at, to: clock)
        #expect(store.canReplay(account: id, limit) && it.length == 18_000)
        let used = try store.replay(account: id, limit).samples.compactMap(\.used)
        #expect(used == [40, 80, 96, 1, 3] + (read.at > p(-30, 0).at ? [min(100, max(0, read.value ?? 0))] : []))
    }
    /// Until somebody saves a graph, the line for it takes no room.
    @Test func theLineUnderAHeadingIsNotThereAtRest() {
        func height(_ isIn: Bool) -> CGFloat {
            let saver = ReplaySaver()
            return NSHostingView(rootView: VStack(spacing: 12) { Color.red.frame(width: 80, height: 10); if isIn { SavedGraphLine(saver: saver).padding(9) }; Color.red.frame(width: 80, height: 10) }).fittingSize.height
        }
        #expect(height(true) == height(false))
    }
}
