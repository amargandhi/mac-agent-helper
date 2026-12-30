import Foundation
import Testing
@testable import HelperCore

@Suite struct ChangeMathTests {
    private struct Sample {
        var state: UInt64
        mutating func draw() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / 9007199254740992
        }
    }

    private func cell(_ chat: Int, _ after: Bool, _ mean: Double, _ count: Double = 40, _ stratum: Int = 0) -> ChangeCell {
        ChangeCell(chat: Int64(chat), after: after, stratum: stratum, count: count, sum: count * mean)
    }

    private func sample(_ seed: Int, chats: Int = 30, ratio: Double = 1) -> [ChangeCell] {
        var g = Sample(state: UInt64(seed))
        return (0..<(2 * chats)).map { i in
            let mean = 0.72 + 0.56 * g.draw()
            return cell(i, i >= chats, i >= chats ? ratio * mean : mean)
        }
    }

    private func estimate(_ log: Double, _ error: Double = 0) -> ChangeEstimate {
        ChangeEstimate(log: log, error: error, chatsBefore: 30, chatsAfter: 30, shareBefore: 1, shareAfter: 1)
    }
    private func history(_ spread: Double) -> [ChangeEstimate] {
        (0..<6).map { estimate($0.isMultiple(of: 2) ? spread : -spread) }
    }
    private func close(_ x: Double?, _ y: Double) -> Bool { x.map { abs($0 - y) < 1e-9 } ?? false }

    @Test func pairedChats() throws {
        let rows = [cell(0, false, 1), cell(1, false, 2), cell(2, false, 3),
                    cell(0, true, 2), cell(1, true, 6), cell(2, true, 4)]
        let e = try #require(ChangeMath.estimate(rows))
        // Means 2 and 4. Before influences (-1,0,1)/6, after (-2,2,0)/12.
        // Differences (0,1,-1)/6 give 2/36 × 3/2 = 1/12 before the 1.1 allowance.
        #expect(close(e.log, log(2.0)) && close(e.error, 1.1 / sqrt(12.0)))
        #expect(e.chatsBefore == 3 && e.chatsAfter == 3)
        #expect(ChangeMath.estimate(Array(rows.dropLast())) == nil)
    }

    @Test func noChange() throws {
        var alarms = 0
        for seed in 0..<200 {
            let e = try #require(ChangeMath.estimate(sample(seed)))
            if abs(e.log) > 1.96 * e.error { alarms += 1 }
        }
        #expect(alarms < 20)
    }

    @Test func plantedChanges() throws {
        let past = history(0.05)
        var hits = [0, 0, 0, 0]
        for seed in 0..<100 {
            var g = Sample(state: UInt64(seed + 1000))
            let period = exp(0.05 * sqrt(-2 * log(1 - g.draw())) * cos(2 * .pi * g.draw()))
            let base = ChangeMath.result(.step, ChangeMath.estimate(sample(seed)), past: past)
            let seen = try #require(base.seenFrom)
            for (i, ratio) in [1.10, 1.20, 1.50, seen].enumerated() {
                let e = try #require(ChangeMath.estimate(sample(seed, ratio: ratio * period)))
                if ChangeMath.result(.step, e, past: past).code == .more { hits[i] += 1 }
            }
        }
        #expect(hits[0] > 0 && hits[0] < hits[1] && hits[1] < hits[2])
        #expect(hits[2] > 95)
        #expect((70...95).contains(hits[3]))
    }

    @Test func capAndOrder() throws {
        let rows = sample(7, chats: 50)
        let base = try #require(ChangeMath.estimate(rows))
        let giant = try #require(ChangeMath.estimate(rows + [cell(100, true, 5, 5000)]))
        #expect(abs(exp(giant.log - base.log) - 1) < 0.1)
        let pieces = rows + [cell(100, true, 5, 2000), cell(100, true, 5, 3000), cell(101, false, 1, 6000, 1)]
        let e = try #require(ChangeMath.estimate(pieces))
        #expect(e.log == giant.log && e.error == giant.error)
        #expect(e.shareBefore == 0.25 && e.shareAfter == 1)
        #expect(ChangeMath.estimate(Array(pieces.reversed())) == e)
        #expect(ChangeMath.estimate(pieces + [cell(0, false, .nan), cell(1, true, 2, -1), cell(2, true, 1, .infinity)]) == e)
        let r = ChangeMath.result(.step, e, past: [])
        #expect(r.code == .notEnoughRead && r.sameCases == 0.25 && r.ratio == nil)
    }

    @Test func mix() throws {
        var rows = [ChangeCell]()
        for i in 0..<20 {
            rows.append(cell(i, false, i < 15 ? 1 : 3, 4, i < 15 ? 0 : 1))
            rows.append(cell(i, true, i < 5 ? 1 : 3, 4, i < 5 ? 0 : 1))
        }
        let r = ChangeMath.result(.step, ChangeMath.estimate(rows), past: [])
        #expect(r.ratio == 1 && r.code == .noChangeSeen)
        #expect((r.low ?? 2) <= 1 && (r.high ?? 0) >= 1)
        let a = [0,0,0,0], b = [0,0,0,1], c = [0,0,0,2]
        let p = try #require(ChangeMath.parts(before: [a: (60, 60), b: (20, 60)], after: [a: (20, 20), b: (60, 180), c: (10, 40)]))
        #expect(close(p.mix, 5.0 / 3) && p.sameCase == 1 && close(p.covered, 8.0 / 9))
        #expect(p.total == 2 && p.requests == 1.125)
        #expect(ChangeMath.parts(before: [a: (19, 19)], after: [a: (20, 20)]) == nil)
        #expect(ChangeMath.parts(before: [a: (20, 20)], after: [a: (20, .infinity)]) == nil)
    }

    @Test func coverageByPrefix() throws {
        let a = [0,0,0,0], b = [0,0,0,1], c = [1,0,0,0]
        let p = try #require(ChangeMath.parts(before: [a:(20,20), b:(10,40), c:(30,180)], after: [a:(1,3), b:(9,90)]))
        #expect(p.model == 0.5 && p.effort == 1 && p.speed == 1)
        #expect(p.mix == 0.5 && p.sameCase == 3 && p.covered == 0.1)
    }

    @Test func tooFew() {
        let r = ChangeMath.result(.output, ChangeMath.estimate(sample(1, chats: 9)), past: [])
        #expect(r.code == .notEnoughRead && r.chatsBefore == 9 && r.chatsAfter == 9 && r.sameCases == 1)
        #expect(r.ratio == nil && r.low == nil && r.high == nil && r.seenFrom == nil)
        #expect(ChangeMath.result(.step, nil, past: []).sameCases == nil)
    }

    @Test func ordinaryPeriods() {
        let e = estimate(0.5, 0.03)
        let quiet = ChangeMath.result(.step, e, past: history(0.05))
        let wide = ChangeMath.result(.step, e, past: history(0.3))
        #expect(quiet.code == .more && close(quiet.drift, 0.17 / 3))
        #expect(wide.code == .noChangeSeen && wide.driftSource == "history" && close(wide.drift, 0.3))
        #expect((wide.low ?? 2) < (quiet.low ?? 0) && (wide.high ?? 0) > (quiet.high ?? 4))
        let short = ChangeMath.result(.step, estimate(-0.5), past: Array(history(0.3).prefix(5)))
        #expect(short.code == .less && short.driftSource == "assumed" && short.drift == 0.17)
        #expect(ChangeMath.drift(history(0)) == 0)
        let exact = Array(repeating: estimate(0), count: 18) + Array(repeating: estimate(1), count: 8)
        #expect(ChangeMath.drift(exact) == 0)
        let past = (0..<6).map { estimate(Double($0) / 10, 0.16) }
        #expect(close(ChangeMath.drift(past), 0.30)) // 68th percentile 0.34, with 0.16 already accounted for
    }

    @Test func split() {
        var g = Sample(state: 42)
        let noise = (10..<22).map { (day: $0, estimate: estimate(0.04 * (g.draw() - 0.5), 0.03)) }
        let shifted = noise.reversed().map { (day: $0.day, estimate: estimate($0.estimate.log + ($0.day >= 15 ? 0.4 : 0), 0.03)) }
        #expect(ChangeMath.splitDay(shifted) == 15)
        #expect(ChangeMath.splitDay(noise) == nil)
        #expect(ChangeMath.splitDay(Array(shifted.prefix(3))) == nil)
    }
}
