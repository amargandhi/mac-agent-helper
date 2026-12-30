import Foundation
import Testing
@testable import HelperCore

@Suite struct SplitMathTests {
    private let t0 = 1_800_000_000.0
    private func p(_ minutes: Double, _ v: Double?) -> SeriesPoint { .init(at: Date(timeIntervalSince1970: t0 + minutes * 60), value: v) }
    private func at(_ minutes: Double) -> Double { t0 + minutes * 60 }
    private func seen(_ macs: [String: Double] = [:], unassigned: Double = 0, tokens: Int? = nil, known: Bool = true) -> SplitMath.Seen {
        var s = SplitMath.Seen(); s.macs = macs; s.unassigned = unassigned; s.tokens = tokens ?? ((macs.isEmpty && unassigned == 0) ? 0 : 100); s.known = known; return s
    }

    @Test func aDipAndItsRecoveryIsNoRise() {
        let r = SplitMath.rises([p(0, 10), p(10, 9.5), p(20, 10), p(30, 11)], from: at(0), to: at(60))
        #expect(r == [.init(from: at(0), to: at(30), points: 1)])
    }

    @Test func eachRiseStartsAfterTheOneBefore() {
        let r = SplitMath.rises([p(-30, 4), p(0, 5), p(10, 5), p(20, 7)], from: at(0), to: at(60))
        // The reading before `from` only says where the first rise starts.
        #expect(r == [.init(from: at(-30), to: at(0), points: 1), .init(from: at(0), to: at(20), points: 2)])
    }

    @Test func aResetSeenIsANewPeriodAndOneNotSeenIsNotKnown() {
        let seenReset = SplitMath.rises([p(0, 90), p(10, 3)], from: at(0), to: at(60))
        #expect(seenReset == [.init(from: at(0), to: at(10), points: 3)])
        let unseenReset = SplitMath.rises([p(0, 90), p(400, 3)], from: at(0), to: at(600))
        #expect(unseenReset == [.init(from: at(0), to: at(400), points: 3, reset: true)])
        // A long silence without a drop is still a rise, with every request of the silence in it.
        #expect(SplitMath.rises([p(0, 10), p(400, 30)], from: at(0), to: at(600)) == [.init(from: at(0), to: at(400), points: 20)])
    }

    @Test func gapsInTheReadingsAreSkipped() {
        #expect(SplitMath.rises([p(0, 1), p(5, nil), p(10, 2)], from: at(0), to: at(60)).map(\.points) == [1])
    }

    private let size = SplitMath.Size(work: 10, low: 8, high: 20)

    @Test func theMacsExplainTheirShareAndTheRestIsOther() throws {
        // 10 points rose. "pro" did 40 dollars of work (4 points), "mini" 20 (2 points), 10 of an account not known (1 point).
        let rises = [SplitMath.Rise(from: at(0), to: at(30), points: 6), .init(from: at(30), to: at(50), points: 4)]
        let parts = SplitMath.split(edges: [at(0), at(60)], rises: rises, seen: [seen(["pro": 40, "mini": 20]), seen(unassigned: 10)], read: [at(0)...at(50)], size: size)
        let x = try #require(parts.first)
        #expect(x.rose == 10 && x.macs == ["pro": 4, "mini": 2] && x.unassigned == 1 && x.other == 3 && x.why == nil)
        // At most: the Macs' work at the largest 1% (60/20 = 3), and nothing of the unknown account. At least: all at the smallest (70/8).
        #expect(x.otherHigh == 7 && x.otherLow == 1.3)
    }

    @Test func moreExplainedThanRoseLeavesNothingOver() throws {
        let parts = SplitMath.split(edges: [at(0), at(60)], rises: [.init(from: at(0), to: at(30), points: 2)], seen: [seen(["pro": 60])], read: [at(0)...at(30)], size: size)
        let x = try #require(parts.first)
        #expect(x.macs == ["pro": 2] && x.other == 0)
    }

    @Test func aRiseWithNoRequestAnywhereIsOtherEvenWithoutTheSize() throws {
        let rises = [SplitMath.Rise(from: at(0), to: at(20), points: 3), .init(from: at(20), to: at(40), points: 2)]
        let x = try #require(SplitMath.split(edges: [at(0), at(60)], rises: rises, seen: [seen(), seen(["pro": 5])], read: [at(0)...at(40)], size: nil).first)
        #expect(x.why == .notLearned && x.other == nil && x.macs == nil && x.otherLow == 3 && x.otherHigh == 5)
    }

    @Test func unknownIsNeverZero() throws {
        let rises = [SplitMath.Rise(from: at(0), to: at(30), points: 5)]
        // A Mac not read for that time: what the Macs did is still there, how much came from elsewhere is not.
        let x = try #require(SplitMath.split(edges: [at(0), at(60)], rises: rises, seen: [seen(["pro": 20], known: false)], read: [at(0)...at(30)], size: size).first)
        #expect(x.why == .macsUnread && x.other == nil && x.otherLow == nil && x.macs == ["pro": 2] && x.otherHigh == 4)
        // Not read at all, and read with nothing happening, are two things.
        let two = SplitMath.split(edges: [at(0), at(60), at(120)], rises: [], seen: [], read: [at(70)...at(110)], size: size)
        #expect(two[0].why == .noReading && two[0].rose == nil)
        #expect(two[1].why == nil && two[1].rose == 0 && two[1].other == 0)
        let priced = SplitMath.split(edges: [at(0), at(60)], rises: rises, seen: [{ var s = seen(["pro": 20]); s.unpriced = 50; return s }()], read: [at(0)...at(30)], size: size)
        #expect(priced[0].why == .unpriced && priced[0].other == nil)
    }

    @Test func theTotalAddsWhatIsKnownAndSaysWhenSomethingIsNot() {
        var a = UsageSplit.Part(from: Date(timeIntervalSince1970: at(0)), to: Date(timeIntervalSince1970: at(60)))
        a.rose = 10; a.macs = ["pro": 6]; a.unassigned = 0; a.other = 4; a.otherLow = 3; a.otherHigh = 5
        var b = UsageSplit.Part(from: a.to, to: Date(timeIntervalSince1970: at(120)))
        b.rose = 5; b.macs = ["pro": 1, "mini": 1]; b.unassigned = 0; b.why = .macsUnread; b.otherHigh = 4
        let t = SplitMath.total([a, b], from: a.from, to: b.to)
        #expect(t.rose == 15 && t.macs == ["pro": 7, "mini": 1] && t.other == 4 && t.otherHigh == 5 && t.why == .macsUnread)
        let known = SplitMath.total([a], from: a.from, to: a.to)
        #expect(known.why == nil && known.other == 4)
        #expect(SplitMath.total([], from: a.from, to: a.to).why == .noReading)
    }

    @Test func theSizeIsTheUpperQuarterOfWhatWasLearned() throws {
        #expect(SplitMath.size([(5, 50), (5, 50)]) == nil)
        #expect(SplitMath.size([(1, 10), (1, 10), (1, 10)]) == nil)        // under 5 points
        let s = try #require(SplitMath.size([(5, 40), (5, 50), (5, 60), (5, 70), (5, 80)]))
        #expect(s.work == 14 && s.low == 12 && abs(s.high - 15.4) < 1e-9)
    }

    @Test func partsAreWholeHoursOrDays() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!
        let from = Date(timeIntervalSince1970: 1_798_761_600 + 1800), to = from.addingTimeInterval(3 * 3600)    // 2027-01-01 00:30 to 03:30
        #expect(SplitMath.edges(from: from, to: to, step: 3600, calendar: c).map { $0 - from.timeIntervalSince1970 } == [0, 1800, 5400, 9000, 10800])
        #expect(SplitMath.edges(from: from, to: to.addingTimeInterval(86400), step: 86400, calendar: c).count == 3)
    }
}
