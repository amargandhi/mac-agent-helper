import AppKit
import Testing
import HelperCore
@testable import AppUI

/// Moment 8: what makes the Macs answer, and what does not.
@Suite @MainActor struct RollCallTests {
    private func roll(_ here: String, away: String = "", unsure: String = "", order: String? = nil) -> Roll {
        let all = order ?? here + away + unsure
        return Roll(macs: all.map { c in .init(id: "\(c)", answer: here.contains(c) ? .here : away.contains(c) ? .away : .unsure) })
    }
    private func ids(_ s: String) -> [String] { s.map { "\($0)" } }

    @Test func theLastMissingMacCallsTheRoll() {
        var c = RollCall(); let m = c.hear(roll("ab", away: "c"), roll("abc"), at: 1000)
        #expect(m == .init(back: ["c"], nods: ["a", "b"], isWhole: true))
    }
    @Test func theNodsGoInTheOrderTheyStandNowAndAtMostFive() {
        var c = RollCall(); #expect(c.hear(roll("ab", away: "c"), roll("abc", order: "cba"), at: 0)?.nods == ["b", "a"])
        var big = RollCall(); #expect(big.hear(roll("abcdefg", away: "h"), roll("abcdefgh"), at: 0)?.nods == ids("abcde"))
    }
    @Test func twoThatReturnTogetherBothComeUpAndTheRestNod() {
        var c = RollCall(); #expect(c.hear(roll("abc", away: "de"), roll("abcde"), at: 0) == .init(back: ["d", "e"], nods: ["a", "b", "c"], isWhole: true))
    }
    @Test func oneThatReturnsWhileOthersAreAwayMovesAlone() {
        var c = RollCall(); #expect(c.hear(roll("a", away: "bc"), roll("ab", away: "c"), at: 0) == .init(back: ["b"]))
    }
    @Test func thatIsNoNews() {
        func heard(_ a: Roll, _ b: Roll, _ change: (inout Roll, inout Roll) -> Void = { _, _ in }) -> RollCall.Moves? { var a = a, b = b, c = RollCall(); change(&a, &b); return c.hear(a, b, at: 0) }
        #expect(heard(roll("abc"), roll("ab", away: "c")) == nil, "one goes away")
        #expect(heard(roll(""), roll("abc")) == nil, "the first reading")
        #expect(heard(roll("ab"), roll("abc")) == nil, "a Mac that is new")
        #expect(heard(roll("ab", away: "c"), roll("ab")) == nil, "a missing one was taken out")
        #expect(heard(roll("ab", unsure: "c"), roll("abc")) == nil, "never heard before, or it answered all the time")
        #expect(heard(roll("", away: "a"), roll("a")) == nil, "one Mac alone")
        #expect(heard(roll("", away: "abc"), roll("abc")) == nil, "all at once is the helper, not the Macs")
        #expect(heard(roll("ab", away: "c"), roll("abc")) { a, _ in a.isSeen = false } == nil, "the window was covered")
        #expect(heard(roll("ab", away: "c"), roll("abc")) { _, b in b.isSeen = false } == nil)
        #expect(heard(roll("ab", away: "c"), roll("abc")) { _, b in b.isCalm = false } == nil, "something needs the person")
        #expect(heard(roll("ab", away: "c"), roll("abc")) { a, _ in a.isSilent = true } == nil, "the helper was silent")
    }
    /// The others are read again some seconds after the helper is back, so a while must pass.
    @Test func afterTheHelperWasSilentAMinutePasses() {
        var silent = roll("", away: "abc"); silent.isSilent = true
        var c = RollCall(); #expect(c.hear(silent, roll("a", away: "bc"), at: 100) == nil); #expect(c.hear(roll("a", away: "bc"), roll("abc"), at: 106) == nil)
        #expect(c.hear(roll("abc"), roll("ab", away: "c"), at: 150) == nil); #expect(c.hear(roll("ab", away: "c"), roll("abc"), at: 161)?.isWhole == true)
    }
    @Test func tenMinutesPassBetweenTwoCallsAndOnlyAfterOneThatWasShown() {
        var c = RollCall(); let a = roll("ab", away: "c"), b = roll("abc"), m = c.hear(a, b, at: 0)!
        #expect(c.hear(a, b, at: 5) == m, "it was not shown, so it may come again"); c.shown(m, at: 5)
        #expect(c.hear(a, b, at: 604) == nil); #expect(c.hear(a, b, at: 605) == m)
        var one = RollCall(); let p = roll("a", away: "bc"), q = roll("ab", away: "c"); one.shown(one.hear(p, q, at: 0)!, at: 0); #expect(one.hear(p, q, at: 60) == nil, "a Mac that comes and goes does not hop each time")
    }
    /// Live readings come a moment before the rest of that Mac.
    @Test func aMacWhoseLiveReadingsCameFirstStillCounts() {
        let a = roll("ab", away: "c"), b = roll("ab", unsure: "c"), d = roll("abc")
        var c = RollCall(); #expect(c.hear(a, b, at: 0) == nil); #expect(c.hear(b, d, at: 2)?.back == ["c"])
        // The same after the page was somewhere else: nobody saw it missing.
        var e = RollCall(); _ = e.hear(a, b, at: 0); #expect(e.hear(roll("b", unsure: "ac"), roll("abc"), at: 9) == nil)
    }
    // MARK: What moves
    @Test func aHopAndANodBeginAndEndInTheirPlace() {
        for t in [RollTurn.hop, .nod(0), .nod(4)] {
            #expect(t.height(at: 0) == 0 && t.height(at: t.seconds) == 0 && t.height(at: 99) == 0 && t.height(at: -1) == 0)
            var was = 0.0, far = 0.0; for i in 0...180 { let h = t.height(at: Double(i) / 120); #expect(abs(h - was) < 0.5, "no jump, \(t) \(i)"); was = h; far = max(far, abs(h)) }
            #expect(abs(far - (t == .hop ? 3 : 2)) < 0.02)
        }
        let h = RollTurn.hop; #expect(h.height(at: 0.1) < -2 && h.height(at: 0.2) == -3 && abs(h.height(at: 0.4)) < 0.2, "landed at 400 ms")
        #expect(RollTurn.nod(0).height(at: 0.49) == 0 && RollTurn.nod(0).height(at: 0.625) == 2 && RollTurn.nod(2).height(at: 0.63) == 0, "the first nods after it has landed, 70 ms apart")
        #expect(RollTurn.nod(4).seconds < Moment.rollCall.seconds)
    }
    @Test func everyPictureGetsItsOwnPartOfOneCall() {
        var t = 1000.0; let stage = MomentStage(defaults: nil, clock: { t }, quiet: { false }), c = RollCaller(stage: stage, clock: { t }, quiet: { false }), a = roll("ab", away: "c"), b = roll("abc")
        #expect(c.turn(of: "a", a, b, inSight: true) == .nod(0) && c.turn(of: "c", a, b, inSight: true) == .hop && c.turn(of: "b", a, b, inSight: true) == .nod(1))
        #expect(!stage.begin(.needle, seen: true), "it has the stage"); c.left(); #expect(stage.begin(.needle, seen: true), "the page was left")
        t += 60; #expect(c.turn(of: "c", a, b, inSight: true) == nil)
    }
    @Test func outOfSightQuietOrWithTheStageTakenNothingMoves() {
        let a = roll("ab", away: "c"), b = roll("abc"), part = roll("a", away: "bc"), one = roll("ab", away: "c"); var t = 0.0
        let free = MomentStage(defaults: nil, clock: { t }, quiet: { false }), c = RollCaller(stage: free, clock: { t }, quiet: { false })
        #expect(c.turn(of: "a", a, b, inSight: false) == nil && free.begin(.needle, seen: true), "scrolled away: the stage stays free")
        #expect(c.turn(of: "c", a, b, inSight: true) == nil, "and now it is taken"); t += 5; #expect(c.turn(of: "c", a, b, inSight: true) == .hop, "so it was not told")
        let still = RollCaller(stage: MomentStage(defaults: nil, clock: { t }, quiet: { true }), clock: { t }, quiet: { true })
        #expect(still.turn(of: "c", a, b, inSight: true) == nil && still.turn(of: "b", part, one, inSight: true) == nil)
        // One that hops alone does not take the stage.
        let s = MomentStage(defaults: nil, clock: { t }, quiet: { false }), d = RollCaller(stage: s, clock: { t }, quiet: { false }); #expect(d.turn(of: "b", part, one, inSight: true) == .hop && d.turn(of: "a", part, one, inSight: true) == nil && s.begin(.needle, seen: true))
    }
    @Test func thePageSaysWhoIsAwayAndWhoWasNeverHeard() {
        let now = Date(); func mac(_ id: String, _ s: Freshness, _ at: Date) -> MacSnapshot { MacSnapshot(id: id, title: id, takenAt: at, state: s) }
        let f = FleetSnapshot(me: "a", macs: [mac("a", .live, now), mac("b", .lastKnown, now.addingTimeInterval(-600)), mac("c", .lastKnown, .init(timeIntervalSince1970: 0))], accounts: [], needs: [], events: [])
        for p in [DashPart.now, .compare] {
            let r = Roll(DashStore(model: AppModel(previewFleet: f, series: [:]), part: p)); #expect(r.all(.here) == ["a"] && r.all(.away) == ["b"] && r.all(.unsure) == ["c"] && r.isSeen && !r.isSilent)
        }
    }
}
/// Moment 9: where the needle stands, and when it swings.
@Suite @MainActor struct SpeedDialTests {
    private func at(_ mbps: Double) -> Double? { SpeedScale.share(mbps * 1e6 / 8, .internet) }
    @Test func eachQuarterIsTenTimesAsFast() {
        for (v, s) in [(1.0, 0.0), (10, 0.25), (100, 0.5), (1000, 0.75), (10_000, 1)] { #expect(abs((at(v) ?? 9) - s) < 1e-9, "\(v)") }
        #expect(SpeedScale.share(125e6, .mac) == SpeedScale.share(125e6, .internet)); #expect(SpeedScale.share(10e6, .drive) == 0 && abs(SpeedScale.share(10e9, .drive)! - 1) < 1e-9 && abs(SpeedScale.share(1e9, .drive)! - 2.0 / 3) < 1e-9)
        #expect(SpeedScale.degrees(0) == -120 && SpeedScale.degrees(0.5) == 0 && SpeedScale.degrees(1) == 120)
    }
    @Test func noneMissingAndHugeSpeedsHaveAPlace() {
        #expect(at(0) == 0 && at(0.001) == 0 && at(1e12) == 1 && SpeedScale.share(.infinity, .drive) == 1)
        #expect(SpeedScale.share(nil, .internet) == nil && SpeedScale.share(.nan, .mac) == nil && SpeedScale.share(-5, .mac) == nil && SpeedScale.share(5e6, .unknown) == nil)
    }
    @Test func theTestOfAConnectionCarriesItsMeasuredFigure() throws {
        var m = MacSnapshot(id: "p", title: "p", takenAt: Date()); m.network = NetworkInfo(online: true, interface: "Wi-Fi", vpnActive: false, unasReachable: nil); m.network!.connection = Connection(.wifi)
        m.speeds = [SpeedResult(id: "1", kind: .internet, at: Date(), from: "p", figures: .init(down: 12.5e6, up: 1e6)), SpeedResult(id: "2", kind: .drive, at: Date(), from: "p", to: "d", toTitle: "Shuttle", figures: .init(down: nil, up: 1e6))]
        let t = try #require(ConnectionPicture(m, others: [], now: Date())).tests; #expect(t[0].share == 0.5 && t[1].share == nil)
    }
    // MARK: The needle
    private typealias F = SpeedNeedle.Facts
    @Test func itGoesToItsStopWaitsAndSwingsToTheResult() {
        let rest = F(id: "a", share: 0.4), tests = F(id: "a", share: 0.4, isTesting: true), done = F(id: "b", share: 0.7, isTesting: true), end = F(id: "b", share: 0.7)
        var n = SpeedNeedle(rest); #expect(n.at == 0.4 && n.was == nil)
        #expect(n.hear(rest, tests) == .toStop && n.at == 0 && n.was == 0.4)
        #expect(n.hear(tests, done) == .swing && n.at == 0.7 && n.was == 0.4)
        #expect(n.hear(done, end) == .none && n.at == 0.7 && n.was == 0.4, "the buttons are back, the tick stays")
        // The next test leaves its tick at the last result.
        var again = end; again.isTesting = true; #expect(n.hear(end, again) == .toStop && n.at == 0 && n.was == 0.7 && n.trace == 0.7)
    }
    @Test func theResultMayComeInTheSameMomentAsTheEnd() {
        var n = SpeedNeedle(.init(id: "a", share: 0.4)); _ = n.hear(.init(id: "a", share: 0.4), .init(id: "a", share: 0.4, isTesting: true))
        #expect(n.hear(.init(id: "a", share: 0.4, isTesting: true), .init(id: "b", share: 0.1)) == .swing && n.at == 0.1 && n.was == 0.4)
    }
    @Test func aTestThatFailsGoesBackCalmly() {
        let rest = F(id: "a", share: 0.4), tests = F(id: "a", share: 0.4, isTesting: true); var n = SpeedNeedle(rest); _ = n.hear(rest, tests)
        #expect(n.hear(tests, rest) == .back && n.at == 0.4 && n.was == nil && n.trace == 0.4)
        // Never measured: only the arc again.
        var e = SpeedNeedle(.init()); #expect(e.at == nil); #expect(e.hear(.init(), .init(isTesting: true)) == .toStop && e.at == 0 && e.was == nil); #expect(e.hear(.init(isTesting: true), .init()) == .back && e.at == nil)
    }
    @Test func aResultFromElsewhereIsNoMoment() {
        var n = SpeedNeedle(.init(id: "a", share: 0.4)); #expect(n.hear(.init(id: "a", share: 0.4), .init(id: "b", share: 0.6)) == .follows && n.at == 0.6 && n.was == nil)
        #expect(n.hear(.init(id: "b", share: 0.6), .init(id: "c", share: nil)) == .back && n.at == nil, "a result without the figure has no needle")
        var late = SpeedNeedle(.init(id: "a", share: 0.4, isTesting: true)); #expect(late.at == 0 && late.was == 0.4, "the page was opened while a test runs"); #expect(late.hear(.init(id: "a", share: 0.4, isTesting: true), .init(id: "b", share: 1)) == .swing)
    }
    @Test func onlyTheFiguresOfAResultRoll() {
        let p = RollingFigures.pieces("Download 941 Mbps, round trip 4.2 ms"); #expect(p.map(\.value) == [nil, 941, nil, 4.2, nil] && p.map(\.text).joined().replacing("\u{A0}", with: " ") == "Download 941 Mbps, round trip 4.2 ms")
        #expect(RollingFigures.pieces("下载 1,250 Mbps").map(\.value) == [nil, 1250, nil] && RollingFigures.pieces("Not measured").count == 1 && RollingFigures.pieces("").isEmpty)
    }
    /// The drawing stays inside its 26 points, and the arc stands in their middle.
    @Test func theDialIsExact() {
        let b = DialArc().path(in: .zero).boundingRect; #expect(abs(b.midX - 13) < 0.01 && abs(b.midY - 13) < 0.01 && b.minX > 1 && b.maxX < 25, "\(b)")
        #expect(DialArc.point(0.5, 5).x == 13 && abs(DialArc.point(0, 11.5).y - DialArc.point(1, 11.5).y) < 1e-9)
    }
}
