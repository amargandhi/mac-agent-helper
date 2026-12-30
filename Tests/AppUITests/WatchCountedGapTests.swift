import Foundation
import HelperCore
import Testing
@testable import AppUI

@MainActor
struct WatchCountedGapTests {
    private let confirmed = 1_800_000_000.0

    private func lane(bars: [WatchBar], unread: [String]) -> WatchLane {
        var lane = WatchLane(id: "m", title: "Mac", code: nil, symbol: "macmini")
        lane.reach = .live
        var point = LivePoint(at: Date(timeIntervalSince1970: confirmed + 1), cpu: 20, memory: 50, gpu: 10, working: 1)
        point.step = 2
        lane.points = [point]
        var part = WatchPart(mark: "first", at: confirmed)
        part.burn = WatchBurn(at: confirmed, bars: bars)
        var next = WatchPart(mark: "second", at: confirmed + 1)
        next.unread = unread
        part.take(next)
        lane.part = part
        return lane
    }

    @Test func pendingTokensStopAtTheLastConfirmedInstant() {
        let bar = WatchBar(at: confirmed - 10, tokens: 600, output: 60, usd: 0.25)
        let mac = lane(bars: [bar], unread: ["needs", "tokens"])
        let span = WatchSpan(end: confirmed + 1, seconds: 300)
        #expect(WatchRules.isCounted(mac, at: confirmed))
        #expect(WatchRules.isCounted(mac, at: confirmed.nextUp) == false)
        #expect(WatchRules.rates(mac, span).last?.at == confirmed)
        let then = WatchRules.summary([mac], span, at: confirmed)
        #expect(then.rate == 10)
        #expect(then.sum?.atLeast == nil)
        #expect(then.isPart == false)

        let live = WatchRules.summary([mac], span, at: nil)
        #expect(live.working == 1)
        #expect(live.isPart)
        #expect(live.rate == nil)
        #expect(WatchRules.rate(mac, at: span.end) == nil)
        #expect(live.sum == WatchUse(tokens: 600, output: 60, usd: 0.25, atLeast: true))
    }

    @Test func anEmptyGapBecomesZeroOnlyAfterConfirmation() {
        var mac = lane(bars: [], unread: ["tokens"])
        let span = WatchSpan(end: confirmed + 2, seconds: 300)
        let gap = WatchRules.summary([mac], span, at: nil)
        #expect(gap.sum == nil)
        #expect(gap.rate == nil)
        #expect(gap.isPart)

        mac.part?.take(WatchPart(mark: "caught-up", at: span.end))
        let current = WatchRules.summary([mac], span, at: nil)
        #expect(current.sum?.tokens == 0)
        #expect(current.rate == 0)
        #expect(current.isPart == false)
    }

    @Test func unrelatedUnreadFieldsKeepOrdinarySampleTolerance() {
        let mac = lane(bars: [], unread: ["needs"])
        let end = confirmed + 1 + 1.6 * 2
        #expect(WatchRules.isCounted(mac, at: end))
        #expect(WatchRules.isCounted(mac, at: end.nextUp) == false)
    }
}
