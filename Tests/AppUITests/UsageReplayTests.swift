import Foundation
import HelperCore
import ReplayKit
import Testing
@testable import AppUI

/// What the usage graphs give to a replay. All figures here are made up.
@Suite(.serialized) @MainActor struct UsageReplayTests {
    private let now = Date(timeIntervalSince1970: 1_798_600_000), hours5 = 18_000.0
    private func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
    private func points(_ all: [(Double, Double?)]) -> [SeriesPoint] { all.map { .init(at: at($0.0), value: $0.1) } }
    private func reset(before: (Double, Double), after: (Double, Double), account: String = "demo", window: String = "5h") -> LimitReset {
        .init(account: account, window: window, observedAt: at(after.0), expectedAt: at(after.0), resetsAt: at(after.0 + 300), used: after.1, usedBefore: before.1, readBefore: at(before.0))
    }

    // MARK: Limits

    @Test func aFreshVisitRetainsTheLeadUpToARecordedReset() throws {
        let observed = reset(before: (-31, 98), after: (-29, 2))
        let start = UsageReplay.historyStart(from: at(-30), length: hours5, reset: observed)
        #expect(start == at(-329))
        #expect(UsageReplay.historyStart(from: at(-30), length: hours5, reset: nil) == at(-30))
        let saved = points([(-380, 8), (-120, 35), (-60, 85), (-31, 98), (-29, 2), (0, 9)])
        let replay = try UsageReplay.limit(saved.filter { $0.at >= start }, reset: observed, length: hours5, now: now)
        #expect(replay.samples.compactMap(\.used) == [35, 85, 98, 2, 9])
        #expect(replay.samples.filter(\.reset).count == 1)
    }

    @Test func theBurnBeforeAResetStaysAndTheResetIsMarkedOnce() throws {
        let line = points([(-90, 40), (-70, 62), (-50, 85), (-31, 98), (-29, 2), (0, 9)])
        let card = try UsageReplay.limit(line, reset: reset(before: (-31, 98), after: (-29, 2)), length: hours5, now: now)
        #expect(card.metric == .usage && !card.partial && card.duration == 5400)
        #expect(card.samples.map(\.used) == [40, 62, 85, 98, 2, 9])
        #expect(card.samples.map(\.seconds) == [0, 1200, 2400, 3540, 3660, 5400])
        #expect(card.samples.map(\.reset) == [false, false, false, false, true, false])
        #expect(card.totalTokens == nil && card.estimatedUSD == nil && card.samples.allSatisfy { $0.tokens == nil && $0.usd == nil && $0.subagents == nil })
    }
    /// The two readings a reset was found by are enough for its mark, where the graph has no others from before it.
    @Test func aResetBringsItsOwnTwoReadings() throws {
        let card = try UsageReplay.limit(points([(-5, 3)]), reset: reset(before: (-31, 98), after: (-29, 0)), length: hours5, now: now)
        #expect(card.samples.map(\.used) == [98, 0, 3] && card.samples.map(\.reset) == [false, true, false])
    }
    @Test func onlyOneLengthOfTheLimitAndNothingToCome() throws {
        let line = points([(-500, 90), (-310, 95), (-290, 10), (-100, 50), (0, 70), (20, 99)])
        let card = try UsageReplay.limit(line, reset: reset(before: (-310, 95), after: (-305, 1)), length: hours5, now: now)
        #expect(card.samples.compactMap(\.used) == [10, 50, 70] && !card.samples.contains(where: \.reset) && card.duration == 290 * 60)
    }
    @Test func aCorrectionBreaksTheLineAndIsNoReset() throws {
        let card = try UsageReplay.limit(points([(-30, 40), (-20, 36), (-10, 41)]), length: hours5, now: now)
        #expect(card.samples.map(\.used) == [40, nil, 36, 41] && !card.samples.contains(where: \.reset) && card.partial)
    }
    @Test func whatNobodyReadIsAGapAndNeverAFigure() throws {
        let missing = try UsageReplay.limit(points([(-40, nil), (-30, 10), (-20, nil), (-15, nil), (-10, 10), (-5, nil)]), length: hours5, now: now)
        #expect(missing.samples.map(\.used) == [10, nil, 10] && missing.samples.map(\.seconds) == [0, 600, 1200] && missing.partial)
        let asleep = try UsageReplay.limit(points([(-30, 10), (-10, 12)]), gaps: [.init(from: at(-28), to: at(-12), why: .sleep), .init(from: at(-90), to: at(-80), why: .off)], length: hours5, now: now)
        #expect(asleep.samples.map(\.used) == [10, nil, 12])
        // Over an hour of silence. It rose at a time nobody knows, but two equal readings say what lay between them.
        #expect(try UsageReplay.limit(points([(-200, 10), (-100, 12)]), length: hours5, now: now).samples.map(\.used) == [10, nil, 12])
        #expect(try UsageReplay.limit(points([(-200, 10), (-100, 10), (0, 10)]), length: hours5, now: now).samples.map(\.used) == [10, 10])
        #expect(try UsageReplay.limit(points([(-30, 10), (-20, 140), (-10, 12)]), length: hours5, now: now).samples.map(\.used) == [10, nil, 12])
    }
    @Test func aLongLevelStretchKeepsItsEndsAndEveryChange() throws {
        let line = (0..<2000).map { SeriesPoint(at: now.addingTimeInterval(Double($0 - 2000) * 60), value: Double($0 / 500)) }
        let card = try UsageReplay.limit(line, length: WeekTrace.span, now: now)
        #expect(card.samples.map(\.used) == [0, 0, 1, 1, 2, 2, 3, 3] && !card.partial)
        #expect(card.samples.map { Int($0.seconds / 60) } == [0, 499, 500, 999, 1000, 1499, 1500, 1999])
    }
    @Test func theOrderOfTheReadingsDoesNotMatter() throws {
        let line = points([(-90, 40), (-60, 70), (-31, 98), (-29, 2), (0, 9)]), r = reset(before: (-31, 98), after: (-29, 2))
        #expect(try UsageReplay.limit(line, reset: r, length: hours5, now: now) == UsageReplay.limit(line.reversed() + line, reset: r, length: hours5, now: now))
    }
    @Test func oneReadingIsNoGraph() {
        for line in [[], points([(-10, 5)]), points([(-10, 5), (-10, 6)]), points([(-20, nil), (-10, 5), (-5, nil)])] {
            #expect(throws: ReplayError.noData) { try UsageReplay.limit(line, length: hours5, now: now) }
        }
        #expect(throws: ReplayError.invalidData) { try UsageReplay.limit([], length: 0, now: now) }
    }

    // MARK: Totals

    private func slots(_ values: [Double?]) -> [UsageReplay.Slot] { values.enumerated().map { .init(from: at(Double($0.offset) * 60), to: at(Double($0.offset + 1) * 60), value: $0.element) } }

    @Test func totalsAddUpAndAnUncountedDayIsAGap() throws {
        let card = try UsageReplay.totals(slots([nil, 5, 0, nil, nil, 7, nil]), metric: .tokens, tokens: 12, usd: 3, partial: false)
        #expect(card.samples.map(\.tokens) == [0, 5, 5, nil, 5, 12])
        #expect(card.samples.map(\.seconds) == [0, 3600, 7200, 10_800, 14_400, 18_000])
        #expect(card.partial && card.totalTokens == 12 && card.estimatedUSD == 3 && card.duration == 18_000)
        let spend = try UsageReplay.totals(slots([1.5, 2]), metric: .spend, usd: 3.5, partial: false)
        #expect(spend.samples.map(\.usd) == [0, 1.5, 3.5] && spend.samples.allSatisfy { $0.tokens == nil } && !spend.partial)
    }
    @Test func anHourThatHasOnlyBegunKeepsItsUse() throws {
        var all = slots([5, 2]); all[1].to = all[1].from
        #expect(try UsageReplay.totals(all, metric: .tokens, partial: false).samples.map(\.tokens) == [0, 7])
    }
    @Test func nothingUsedOrBadFiguresMakeNoCard() {
        for none in [[], slots([nil, nil]), slots([0, 0])] { #expect(throws: ReplayError.noData) { try UsageReplay.totals(none, metric: .tokens, partial: false) } }
        for bad in [-1, .nan, .infinity, 1e300] { #expect(throws: ReplayError.invalidData) { try UsageReplay.totals(slots([1, bad]), metric: .tokens, partial: false) } }
        #expect(throws: ReplayError.invalidData) { try UsageReplay.totals(slots([1, 2]), metric: .usage, partial: false) }
    }
}
