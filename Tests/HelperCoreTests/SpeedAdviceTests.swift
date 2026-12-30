import Foundation
import Testing
@testable import HelperCore

struct SpeedAdviceTests {
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    private func pace(_ id: String, _ left: Double?, _ hours: Double) -> LimitPace {
        var p = LimitPace(windowID: id, code: left == nil ? .unknown : .willNotUse, at: now)
        p.leftAtReset = left; p.resetsAt = now.addingTimeInterval(hours * 3600); p.confidence = .good
        return p
    }
    private func facts(_ id: String, _ included: Double? = 2) -> PaceFacts {
        var f = PaceFacts(windowID: id, used: nil, readAt: nil, resetsAt: nil, length: nil)
        let rate = UseRate(included == 0 ? .claude : .codex, "m", included: included, credits: nil, source: "s", checked: Day(now))
        f.speed = SpeedFacts(ordinary: 4, fast: 4, ordinaryAsFast: 8, fastAsOrdinary: 2,
                             gain: .init(middle: 1.5, low: 1, high: 2, isLearned: true), rate: rate)
        return f
    }
    private func work(_ p: [LimitPace], _ f: [PaceFacts]) throws -> SpeedAdvice {
        try #require(SpeedAdvice.work(p, facts: f, room: true, now: now))
    }

    @Test func session() throws {
        let session = pace("session", 60, 5), week = pace("week", 50, 100)
        var w = facts("week", 1); w.speed?.fast = 1
        let f = [w, facts("session")]
        let a = try work([session, week], f)
        #expect(a.code == .fits && a.hours == 5 && a.limitID == nil)
        #expect(a.until == session.resetsAt && a.savesID == "session" && a.agentsFirst == true)
        #expect(a.limits.map(\.id) == ["session", "week"] && a.limits.map(\.now) == [8, 5])
        let reversed = try work([week, session], f)
        #expect(reversed.code == .fits && reversed.savesID == "session" && reversed.limits == Array(a.limits.reversed()))
        let short = try work([session, pace("week", 0.5, 100)], f)
        #expect(short.code == .endsTooEarly && short.limitID == "week" && short.savesID == "session")
        let little = try work([session, pace("week", 1, 100)], f)
        #expect(little.code == .endsTooEarly && little.hours == 0.125 && little.limitID == "week")
        let stay = try work([pace("session", 1, 5), pace("week", 0, 100)], f)
        #expect(stay.code == .stay && stay.limitID == "week" && stay.savesID == nil)
    }

    /// The forecast has 5 % an hour in it, the last half hour used 8. Fast at 16 then takes 11 more than was counted, not 8.
    @Test func forecastBelowThePresentPace() throws {
        var p = pace("session", 10, 1), f = facts("session"); p.pace = 5
        let a = try work([p], [f])
        #expect(a.code == .fitsPart && a.hours == 10.0 / 11 && a.limitID == "session")
        // An offer ends half way: everything counts twice from then on.
        p.turnsAt = now.addingTimeInterval(1800); p.turnsBy = 2; p.pace = 12
        #expect(try work([p], [f]).hours == 10.0 / 12)
        f.speed?.rate = UseRate(.codex, "m", included: 1, credits: nil, until: now.addingTimeInterval(900), source: "s", checked: Day(now))
        let same = try work([p], [f])
        #expect(same.code == .sameRate && same.until == now.addingTimeInterval(900))
    }

    @Test func thresholds() throws {
        var f = facts("session")
        let edge = try work([pace("session", 38, 5)], [f])
        #expect(edge.code == .fits && edge.hours == 4.75 && edge.limitID == "session")
        f.speed?.ordinaryAsFast = 16
        let brief = try work([pace("session", 3, 5)], [f])
        #expect(brief.code == .stay && brief.hours == 0.15 && brief.limitID == "session")
        var week = facts("week"); week.speed?.ordinaryAsFast = 3
        let short = try work([pace("session", 60, 5), pace("week", 0.9, 100)], [facts("session"), week])
        #expect(short.code == .endsTooEarly && short.limitID == "week")
    }

    @Test func week() throws {
        var p = pace("week", 40, 100), f = facts("week")
        let a = try work([p], [f]), l = try #require(a.limits.first)
        #expect(a.code == .fitsPart && a.hours == 5 && a.limitID == "week" && a.savesID == "week")
        #expect(l.now == 8 && l.allFast == 16 && l.allFastLow == 12 && l.allFastHigh == 20 && l.hours == 5)
        #expect(l.allOrdinary == 4 + 2.0 / 1.5 && a.fastShare == 1.0 / 3 && a.gain == f.speed?.gain)
        #expect(a.hoursLow == 40.0 / 12 && a.hoursHigh == 10 && a.confidence == .good)
        p.confidence = .fair
        #expect(try work([p], [f]).confidence == .fair)
        p.confidence = .low
        #expect(try work([p], [f]).confidence == .low)
        p.confidence = .good; f.speed?.gain.isLearned = false
        #expect(try work([p], [f]).confidence == .low)
    }

    @Test func earlierReset() throws {
        let f = [facts("week"), facts("session")], w = pace("week", 40, 100)
        let a = try work([w, pace("session", 2, 0.25)], f)
        #expect(a.code == .fitsPart && a.hours == 5 && a.limitID == "week")
        #expect(a.hoursLow == 2.0 / 12 && a.hoursHigh == 10 && a.limits.last?.hours == 0.25)
        let b = try work([w, pace("session", 2, 1)], f)
        #expect(b.code == .fitsPart && b.hours == 0.25 && b.limitID == "session")
    }

    @Test func rates() throws {
        var p = pace("session", 60, 5)
        let paid = try work([p], [facts("session", 0)])
        #expect(paid.code == .costsMoney && paid.limits.first?.now == 8)
        #expect(try work([p], [facts("session", 1)]).code == .sameRate)
        #expect(try work([p], [facts("session", nil)]).why == .noMultiplier)
        p.code = .idle
        #expect(try work([p], [facts("session", nil)]).why == .noWork)
        p.code = .usedUp
        let full = try work([p], [facts("session", 0)])
        #expect(full.code == .unknown && full.why == .usedUp)
    }

    @Test func missing() throws {
        #expect(SpeedAdvice.work([], facts: [], room: nil, now: now) == nil)
        let p = pace("session", 60, 5), w = pace("week", nil, 100), f = facts("session")
        var other = facts("week")
        let missing = try work([p, w], [f])
        #expect(missing.code == .unknown && missing.why == .noPace && missing.limits.last?.now == nil)
        #expect(try work([p, w], [f, other]).why == .noPace)
        other.speed = nil; other.noSpeed = .unpriced
        #expect(try work([w], [other]).why == .unpriced)
        #expect(try work([p, w], [f, other]).why == .unpriced)
        #expect(try work([p], []).why == .noPace)
    }

    @Test func untouched() throws {
        var w = pace("week", nil, 100), other = facts("week", nil)
        w.confidence = .low
        other.speed?.ordinary = 0; other.speed?.fast = 0; other.speed?.ordinaryAsFast = 0; other.speed?.fastAsOrdinary = 0
        let a = try work([w, pace("session", 60, 5)], [facts("session"), other])
        #expect(a.code == .fits && a.confidence == .good && a.limits.first?.now == 0)
        #expect(try work([w], [other]).why == .noWork)
    }

    @Test func alreadyFast() throws {
        let p = pace("week", 40, 100)
        var f = facts("week")
        f.speed?.ordinary = 0; f.speed?.ordinaryAsFast = 0
        let a = try work([p], [f])
        #expect(a.code == .fits && a.hours == 100 && a.fastShare == 1 && a.limitID == nil)
        #expect(a.limits.first?.hours == nil && a.limits.first?.allFast == 4)
        f.speed?.ordinaryAsFast = 0.02
        #expect(try work([p], [f]).limits.first?.hours == nil)
    }

    @Test func finite() throws {
        for n in [-1.0, 0, 0.01, 1, Double.greatestFiniteMagnitude, .infinity, .nan] {
            var f = facts("week")
            f.speed?.gain.middle = n; f.speed?.fastAsOrdinary = n
            let a = try work([pace("week", 40, 100)], [f]), l = try #require(a.limits.first)
            let values = [a.hours, a.hoursLow, a.hoursHigh, a.fastShare, a.gain?.middle, a.gain?.low, a.gain?.high,
                          l.now, l.allOrdinary, l.allFast, l.allFastLow, l.allFastHigh, l.hours]
            #expect(values.compactMap { $0 }.allSatisfy { $0.isFinite && $0 >= 0 })
        }
    }
}
