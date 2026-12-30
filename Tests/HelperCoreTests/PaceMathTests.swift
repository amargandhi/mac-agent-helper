import Foundation
import Testing
@testable import HelperCore

@Suite struct PaceMathTests {
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    private func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
    private func facts(_ live: Double = 4, left: Double = 10, h: Double = 1, usual: Double? = nil) -> PaceFacts {
        let t = PaceFacts.Tokens(sinceReading: 0, last5: live, last15: live, last30: live, last60: live, lastAt: now, beganAt: nil)
        return PaceFacts(windowID: h > 5 ? "week" : "session", used: 100 - left, readAt: now, resetsAt: at(h * 60),
                         length: h > 5 ? 604800 : 18000, usual: usual, tokens: t, agentsWorking: 1)
    }
    private func work(_ f: PaceFacts) -> LimitPace { PaceMath.work(f, now: now) }
    private func close(_ n: Double?, _ expected: Double) -> Bool { n.map { abs($0 - expected) < 1e-9 } ?? false }

    @Test func oneHour() {
        let p = work(facts())
        #expect(p.code == .short && p.confidence == .fair)
        #expect(p.leftAtReset == 10 - 4 && p.times == 10.0 / 4 && p.needed == 10)
        #expect(p.allUsedAt == nil && p.leftLow == 0 && p.leftHigh == 10 - 4 * 0.2)
        let fast = work(facts(12)), exact = work(facts(10))
        #expect(fast.code == .onPace && fast.allUsedAt == at(10.0 / 12 * 60))
        #expect(exact.code == .onPace && exact.leftAtReset == 0 && exact.allUsedAt == at(60))
        let high = work(facts(50))
        #expect(high.code == .willUse && high.confidence == .good)
        let low = work(facts(1))
        #expect(low.code == .willNotUse && low.confidence == .good)
    }

    @Test func spread() {
        var f = facts(); f.spread = 0.8...1.3
        let p = work(f)
        #expect(p.pace == 4 && close(p.paceLow, 0.64) && close(p.paceHigh, 4 * 2.8 * 1.3 + 0.3))
        f.tokens = nil; f.readings = [.init(at: at(-30), value: 88), .init(at: now, value: 90)]
        let readings = work(f); f.spread = nil
        #expect(readings == work(f))
    }

    @Test func offer() throws {
        var f = facts(left: 20, h: 2)
        f.turnsAt = at(60); f.turnsBy = 2
        let p = work(f), pace = try #require(p.pace), left = try #require(p.leftAtReset)
        #expect(p.turnsAt == at(60) && p.turnsBy == 2 && pace == 6)
        #expect(close(p.paceLow, 1.2) && close(p.paceHigh, (4 * 2.9 + 0.15) * 1.5))
        #expect(close(p.left, pace * 2 + left) && p.needed == 10 && close(p.times, 10.0 / 6))
        for (used, minute) in [(98.0, 30.0), (96, 60), (92, 90), (88, 120)] {
            f.used = used
            #expect(work(f).allUsedAt == at(minute))
        }
        f.used = 95; f.turnsBy = 0.5
        #expect(work(f).pace == 3 && work(f).allUsedAt == at(90))
        f.agentsWorking = 0; f.tokens?.lastAt = nil
        #expect(work(f).pace == 0 && work(f).turnsBy == 0.5)
        for (minute, by) in [(0.0, 2.0), (120, 2), (60, 0), (60, -1)] {
            f.turnsAt = at(minute); f.turnsBy = by
            #expect(work(f).turnsAt == nil && work(f).turnsBy == nil)
        }
    }

    @Test func activity() {
        var f = facts()
        f.agentsWorking = 0; f.tokens?.lastAt = nil
        let idle = work(f)
        #expect(idle.code == .idle && idle.pace == 0 && idle.paceLow == nil && idle.paceHigh == nil)
        #expect(idle.leftAtReset == idle.left && idle.leftLow == nil && idle.leftHigh == nil)
        f.agentsWorking = 0; f.tokens?.lastAt = at(-11)
        #expect(work(f).code == .idle)
        f.tokens?.lastAt = at(-10)
        #expect(work(f).code != .idle)
        f.tokens?.lastAt = nil
        f.agentsWorking = 1
        #expect(work(f).code != .idle)
        f.agentsWorking = nil; f.tokens?.last5 = 0; f.tokens?.last15 = 0; f.tokens?.last30 = 0; f.tokens?.last60 = 0
        let silent = work(f)
        #expect(silent.code == .unknown && silent.why == .noTokens && silent.pace == nil && silent.left == 10, "silence is not proof that nothing works")
        f.tokens?.last5 = 4; f.tokens?.last15 = 4; f.tokens?.last30 = 4; f.tokens?.last60 = 4; f.agentsWorking = 1
        f.tokens?.beganAt = at(-2); f.tokens?.lastAt = now; f.tokens?.sinceReading = 1
        let p = work(f)
        #expect(p.code == .settling && p.settlesAt == at(13) && p.pace == nil && p.leftAtReset == nil)
        #expect(p.usedNow == 91 && p.left == 9 && p.needed == 9 && p.basis == .live && p.source == .tokens)
        f.resetsAt = at(720); f.usual = 0.5
        #expect(work(f).pace == 0.5)
        f.tokens?.sinceReading = 11
        #expect(work(f).usedNow == 99.9)
    }

    @Test func caps() {
        let full = work(facts(left: 0)), week = work(facts(left: 0, h: 72))
        #expect(full.code == .usedUp && full.usedNow == 100 && full.left == 0 && full.leftAtReset == 0)
        #expect(full.pace == nil && full.needed == nil && full.resetsAt == at(60))
        var later = work(facts())
        later.at = at(72 * 60); later.cappedBy = "session"
        let list = PaceMath.capped([week, work(facts()), full, later])
        #expect(list.map { $0.cappedBy } == [nil, "week", nil, nil])
        // An allowance of its own beside the ordinary one stops only what it is for.
        #expect(PaceMath.capped([week, work(facts())], extra: [week.windowID]).map(\.cappedBy) == [nil, nil])
        #expect(PaceMath.capped([week, work(facts())], extra: [work(facts()).windowID]).map(\.cappedBy) == [nil, nil])
    }

    @Test func week() {
        let p = work(facts(1, left: 60, h: 9, usual: 0.5))
        let w: Double = (1 + 3 * (1 - exp(-8.0 / 3))) / 9
        #expect(p.code == .willNotUse && p.confidence == .low)
        #expect(close(p.pace, 0.5 + 0.5 * w))
        let long = work(facts(1, left: 40, h: 72, usual: 0.6))
        #expect(long.basis == .usual && long.left == 40)
        var f = facts(h: 72)
        let far = work(f)
        #expect(far.code == .unknown && far.why == .tooFar && far.left == 10 && far.needed == 10.0 / 72)
        f.tokens = nil; f.usual = 0.6
        #expect(work(f).pace == 0.6)
    }

    @Test func continuous() throws {
        var previous = 0.0
        for minutes in stride(from: 4320, through: 10, by: -5) {
            let h = Double(minutes) / 60, p = work(facts(5, left: 80, h: h, usual: 0.5))
            let pace = try #require(p.pace), left = try #require(p.leftAtReset)
            let weight = (pace - 0.5) / 4.5
            let expected = h <= 1 ? 1 : (4 - 3 * exp((1 - h) / 3)) / h
            #expect(close(weight, expected))
            if minutes < 4320 { #expect(weight >= previous && weight - previous < 0.01) }
            if minutes <= 60 { #expect(pace == 5) }
            if left > 0 { #expect(close(p.left, left + pace * h)) }
            previous = weight
        }
    }

    @Test func lookback() {
        var f = facts()
        f.tokens?.last15 = 1; f.tokens?.last30 = 2
        for (minutes, rate) in [(22.0, 1.0), (23, 2), (45, 2), (46, 4)] {
            f.resetsAt = at(minutes)
            #expect(work(f).pace == rate)
        }
        f.tokens?.last5 = 13
        #expect(work(f).pace == 2)
        f.resetsAt = at(22.5)
        let p = work(f)
        #expect(close(p.paceLow, 0.25) && close(p.paceHigh, 2 * 2.85 + 0.3 / 0.375))
        f.readAt = at(-360)
        #expect(work(f).pace == 2)
        f.readAt = at(-361)
        let old = work(f)
        #expect(old.why == .oldReading && old.left == nil)
    }

    @Test func readings() {
        var f = facts()
        f.tokens = nil
        f.readings = [.init(at: at(-76), value: 1), .init(at: at(-30), value: 88), .init(at: now, value: 90), .init(at: at(1), value: 99)]
        let p = work(f)
        #expect(p.source == .readings && p.pace == (90 - 88) / 0.5 && p.confidence == .low)
        #expect(close(p.paceHigh, 4 * 2.8 * 1.2 + 2))
        f.readings.insert(.init(at: at(-10), value: nil), at: 2)
        #expect(work(f).why == .notLearned)
        f.noTokens = .unseenWork
        #expect(work(f).why == .unseenWork)
        f.noTokens = nil; f.readings = [.init(at: at(-50), value: 99), .init(at: at(-25), value: 88), .init(at: now, value: 90)]
        #expect(close(work(f).pace, 2 * 60.0 / 25))
        f.readings[1].value = 91; f.agentsWorking = 0
        #expect(work(f).code == .idle)
        f.readings = [.init(at: at(-61), value: 88), .init(at: at(-31), value: 90)]
        f.readAt = at(-30)
        #expect(work(f).pace == 4)
        f.readAt = at(-31)
        #expect(work(f).why == .oldReading)
    }

    @Test func missing() {
        var f = facts()
        f.resetsAt = nil
        let p = work(f)
        #expect(p.why == .noReset && p.usedNow == 90 && p.left == 10)
        f.resetsAt = now
        #expect(work(f).why == .oldReading && work(f).left == nil)
        f.used = .nan
        #expect(work(f).why == .noReading)
        f.used = nil
        #expect(work(f).why == .noReading)
        f.used = 90; f.readAt = nil
        #expect(work(f).why == .noReading)
    }

    @Test func coding() throws {
        var p = work(facts(12))
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let data = try encoder.encode(p)
        #expect(try decoder.decode(LimitPace.self, from: data) == p)
        p.code = .init(rawValue: "future")
        let future = try decoder.decode(LimitPace.self, from: encoder.encode(p))
        #expect(future.code.rawValue == "future")
    }

    private struct Sample {
        var seed: UInt64 = 0x5eed
        mutating func draw(_ limit: Double) -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / 9007199254740992 * limit
        }
    }

    @Test func invariants() throws {
        var r = Sample()
        for i in 0..<2000 {
            let h = 0.001 + r.draw(i.isMultiple(of: 2) ? 3 : 168)
            var f = facts(r.draw(20), left: 100 - r.draw(105), h: h, usual: r.draw(4))
            f.agentsWorking = [nil, 0, 1, 2][Int(r.draw(4))]
            f.readAt = at(-r.draw(40))
            if r.draw(1) < 0.25 { f.usual = nil }
            if i.isMultiple(of: 3) {
                f.tokens = nil
                let read = try #require(f.readAt), used = try #require(f.used)
                f.readings = [.init(at: read.addingTimeInterval(-r.draw(4500)), value: max(0, used - r.draw(12))),
                              .init(at: read, value: used)]
            } else {
                f.tokens?.sinceReading = r.draw(5); f.tokens?.last5 = r.draw(40)
                f.tokens?.last15 = r.draw(20); f.tokens?.last30 = r.draw(20)
                f.tokens?.lastAt = at(-r.draw(20)); f.tokens?.beganAt = at(-r.draw(120))
            }
            let p = work(f)
            let values = [p.usedNow, p.left, p.needed, p.times, p.paceLow, p.pace, p.paceHigh, p.leftLow, p.leftAtReset, p.leftHigh]
            #expect(values.compactMap { $0 }.allSatisfy { $0.isFinite && $0 >= 0 })
            if let used = p.usedNow { #expect(close(p.left, 100 - used)) }
            if let date = p.allUsedAt { #expect(date >= now && date <= at(h * 60)) }
            guard let pace = p.pace else {
                #expect(p.paceLow == nil && p.paceHigh == nil && p.times == nil && p.allUsedAt == nil)
                #expect(p.code == .unknown || p.code == .settling || p.code == .usedUp)
                continue
            }
            let left = try #require(p.left), mid = try #require(p.leftAtReset)
            let hours = try #require(p.resetsAt).timeIntervalSince(now) / 3600
            #expect(close(mid, max(0, left - pace * hours)))
            if p.code == .idle {
                #expect(pace == 0 && p.paceLow == nil && p.paceHigh == nil && p.leftLow == nil && p.leftHigh == nil)
                continue
            }
            let low = try #require(p.paceLow), high = try #require(p.paceHigh)
            #expect(low <= pace && pace <= high)
            let least = try #require(p.leftLow), most = try #require(p.leftHigh)
            #expect(least <= mid && mid <= most && most <= left)
            #expect(close(least, max(0, left - high * hours)) && close(most, max(0, left - low * hours)))
            #expect((p.allUsedAt != nil) == (pace * hours >= left))
            if pace > 0 { #expect(close(p.times, left / hours / pace)) }
            else { #expect(p.times == nil) }
        }
    }

    /// Percentages alone are late and in steps, so their range is wider.
    @Test func readingsHaveAWiderRange() {
        var f = facts(); let tokens = work(f); f.tokens = nil; f.agentsWorking = 1
        f.readings = [0.0, 1, 2].map { SeriesPoint(at: at(-60 + $0 * 30), value: 80 + $0 * 2) }; f.readAt = at(0); f.used = 90
        let p = work(f)
        #expect(p.source == .readings && p.pace == 4 && tokens.source == .tokens)
        #expect(close(p.paceLow, 4 * 0.05) && close(p.paceHigh, 4 * 1.2 * 2.8 + 2) && p.confidence == .low)
    }
}
