import Testing
import SwiftUI
import HelperCore
@testable import AppUI

/// The charts of the window at the widths it has: every silence has its word, every row its scale, and names never stand on each other.
@Suite @MainActor struct WindowChartTests {
    // MARK: A silence says that it is one

    /// The plot of all Macs is about 1000 wide in the usual window and 720 in the small one. That of one Mac is about 480 and 330.
    @Test func everySilenceHasItsWord() throws {
        for w in [1000.0, 720, 480, 330] as [CGFloat] { for hours in [1.0, 1.5, 2, 4, 12] { for from in [0.0, 5, 11, 24 - hours] {
            let band = from / 24...(from + hours) / 24, one = try #require(SilenceWords.words([band], "No readings", in: w).first, "\(w), \(hours) h")
            #expect(one.x - one.width / 2 >= -0.5 && one.x + one.width / 2 <= w + 0.5)
            // It stands over its own band, except at an edge, where it is moved in just enough.
            if one.x - one.width / 2 > 0.5, one.x + one.width / 2 < w - 0.5 { #expect(abs(one.x - (band.lowerBound + band.upperBound) / 2 * w) < 0.5) }
        } } }
        // Two bands close together have one word, that of the wider one.
        let near = SilenceWords.words([0.3...0.32, 0.33...0.4], "No readings", in: 600); #expect(near.count == 1 && abs((near.first?.x ?? 0) - 219) < 0.01)
        #expect(SilenceWords.words([0.1...0.15, 0.6...0.9], "No readings", in: 600).count == 2)
    }
    /// A replay does not show what has not come yet.
    @Test func aSilenceComesWithItsTime() { let all = [0.2...0.3, 0.6...0.7]; #expect(Silences.reached(all, nil) == all && Silences.reached(all, 0.1).isEmpty && Silences.reached(all, 0.2) == [all[0]] && Silences.reached(all, 0.65) == all) }

    /// The dates under a line never touch, in any language, and stay evenly spaced.
    @Test func datesStandClearOfEachOther() {
        let days = [3, 8, 13, 18, 23, 28], all = days.enumerated().map { RunningChart.Tick(x: 0.15 + 0.166 * Double($0.offset), text: "12月\($0.element)日") }
        #expect(RunningChart.apart(all, in: 900).count == 6); #expect(RunningChart.apart(all, in: 330).map(\.text) == ["12月8日", "12月18日", "12月28日"]); #expect(RunningChart.apart(all, in: 40).map(\.text) == ["12月28日"]); #expect(RunningChart.apart([], in: 40).isEmpty)
    }

    // MARK: One row for each Mac

    @Test func aRowShowsOneAgentMore() {
        #expect(DayLineChart.rowSize(3).high == 44 && DayLineChart.rowSize(5).high == 44 && DayLineChart.rowSize(6).high == 32 && DayLineChart.rowSize(9).apart == 12)
        for q in [DashPreview.macs, .five, .nineMacs] {
            let l = q.store.macs.dayRows.map(\.line); guard !l.isEmpty else { continue }
            let top = DayLineChart.rowTop(l), most = l.flatMap { $0.levels.joined().map(\.value) }.max() ?? 0
            #expect(top == max(4, most), "\(q)"); #expect(DayLineChart.rowSize(l.count).high / top >= 2.5, "\(q): a step is seen")
        }
    }

    // MARK: Names in a replay

    /// At every moment of the course each name has its 20 points, and two change places only when one dot is clearly over the other.
    @Test func namesNeverStandOnEachOther() {
        let line = { (v: [Double]) in ReplayHead(runs: [v.enumerated().map { .init(x: Double($0.offset) / Double(v.count - 1), y: $0.element) }], colour: .red).course }
        let many = [[0, 0.1, 0.2, 0.5, 0.9], [0, 0.2, 0.4, 0.45, 0.5], [0, 0.05, 0.41, 0.44, 0.48], [0, 0.02, 0.03, 0.3, 0.31], [0, 0.01, 0.02, 0.02, 0.6]].map(line), h: CGFloat = 200
        let orders = RidingNames<EmptyView>.orders(many, in: h); #expect(orders.count > 1 && orders.count < 14, "\(orders.count) changes")
        for k in 0...600 {
            let x = Double(k) / 600, o = RidingNames<EmptyView>.order(orders, at: x), y = RidingNames<EmptyView>.places(many, at: x, in: h, order: o), sorted = y.sorted()
            #expect(o.map { y[$0] } == sorted && zip(sorted, sorted.dropFirst()).allSatisfy { $1 - $0 >= 19.99 } && sorted.first! >= -0.01 && sorted.last! <= h + 0.01, "\(x): \(y)")
        }
        // Where it ends it is as it stands at rest.
        #expect(RidingNames<EmptyView>.order(orders, at: 1) == many.indices.sorted { many[$0].y(at: 1)! > many[$1].y(at: 1)! })
        // Two that run together do not jump.
        #expect(RidingNames<EmptyView>.orders([line([0, 0.3, 0.301, 0.5]), line([0, 0.301, 0.3, 0.49])], in: h).count == 1)
    }

    // MARK: Edges, colours and columns

    @Test func theBarBeginsWhereThePageDoes() {
        #expect(PageWidth.left(1180) == 20 && PageWidth.left(1720) == 140 && PageWidth.left(1720, widest: .infinity) == 20)
        for p in DashPart.allCases { #expect(p.widest == (p == .stopped || p == .changed ? .infinity : 1480)) }
    }
    private func lab(_ c: Color, _ s: ColorScheme) -> [Double] {
        var e = EnvironmentValues(); e.colorScheme = s; let c = c.resolve(in: e), r = Double(c.linearRed), g = Double(c.linearGreen), b = Double(c.linearBlue)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b), m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b), n = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return [0.2104542553 * l + 0.793617785 * m - 0.0040720468 * n, 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * n, 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * n]
    }
    private func apart(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }.squareRoot() }
    /// A Mac is never taken for a project or a provider, and never looks like an alarm.
    @Test func aMacHasNobodysColour() {
        for s in [ColorScheme.light, .dark] {
            let macs = (0..<5).map { lab(MacInk.colour($0), s) }, others = (0..<5).map { lab(ProjectInk.colour($0), s) } + Provider.allCases.map { lab(Hue.of($0).solid, s) }
            for (i, m) in macs.enumerated() {
                #expect(others.allSatisfy { apart($0, m) > 0.06 }, "\(s) \(i)"); #expect(macs[..<i].allSatisfy { apart($0, m) > 0.1 }, "\(s) \(i)")
                #expect(m[1] < 0.06 && !(m[1] > 0.02 && m[2] > 0.02), "no red, no orange: \(m)")
            }
        }
    }
    /// The figure of the dot stays inside the plot.
    @Test func theFigureOfNowStaysInside() {
        #expect(LimitLine.beside(50, in: 100, isLeft: false) == 64 && LimitLine.beside(88, in: 100, isLeft: false) == 74 && LimitLine.beside(10, in: 100, isLeft: true) == 24)
    }
    /// What is unused has one place at the right of every limit in a card of one width.
    @Test func theUnusedHasOnePlace() {
        #expect(LimitLine.room(560) == LimitLine.room(560) && LimitLine.room(560).isBeside && LimitLine.room(560).side > 40); #expect(!LimitLine.room(250).isBeside && LimitLine.room(560, isQuiet: true).side == 0 && LimitLine.room(560, hasSide: false).side == 0)
        for y in stride(from: 0.0, through: 1, by: 0.0137) { #expect(Int((LimitLine.whole(y) * 100).rounded()) + Int(((1 - y) * 100).rounded()) == 100) }
    }

    // MARK: One rule on two pages

    @Test func theOverviewHasTheOrderOfTheAccountsPage() {
        for q in [DashPreview.overview, .nine, .trouble] { let s = q.store, f = DashFacts(s.model, now: s.clock()), a = AccountsPicture(f, chosen: nil, meter: nil, reads: s.reads, isLeft: false, now: s.clock()).rows.map(\.id), o = OverviewPicture(s.model, f, reads: s.reads, chats: s.chats, span: nil, measure: .tokens, now: s.clock()).limits.map(\.id); #expect(!o.isEmpty && o == Array(a.prefix(o.count)), "\(q)") }
    }
    /// A row without enough readings has one dot and no word about how it ends. One never read has nothing.
    @Test func nothingIsSaidOfAFewReadings() throws {
        var few = try #require(AllowanceLine(ChartSamples.allowance("lost"))); #expect(LimitSpark.form(few) == .line); let last = Array(few.points.suffix(1)); few.points = last; #expect(LimitSpark.form(few) == .dot); few.used = nil; #expect(LimitSpark.form(few) == .nothing); #expect(LimitSpark.form(nil) == .nothing)
        for q in [DashPreview.accounts, .nine, .trouble] { for r in q.store.accounts.rows where r.line?.isEnough != true { if let a = r.meter?.allowance, [.early, .lost, .onTrack, .tooLate].contains(a.situation) { #expect(r.words == nil, "\(q) \(r.id)") } } }
    }
    /// The list answers the question of its page: each account whose end is known says it, in the same share as its card.
    @Test func everyRowSaysWhatItComesTo() throws {
        for q in [DashPreview.accounts, .nine, .full] { for r in q.store.accounts.rows {
            guard let a = r.meter?.allowance, let l = r.line, !a.isOld else { continue }; let said = try #require(r.outcome, "\(q) \(r.id)")
            if a.isAllUsed { #expect(said == say("Accounts.row.back", l.when(a.resets))); continue }
            guard l.isEnough, let f = l.forecast else { #expect(said == PanelWords.resets(l.when(a.resets)), "\(q) \(r.id)"); continue }
            if a.situation == .lost { #expect(said.contains(F.percent((1 - f.y) * 100)), "\(q) \(r.id): \(said)") }
            if a.situation == .early { #expect(said == say("Accounts.row.early", l.day(l.date(f.x)))) }
        } }
        let full = DashPreview.full.store.accounts, first = try #require(full.rows.min { $0.meter!.allowance!.resets < $1.meter!.allowance!.resets }); #expect(full.under.contains(first.account.name), "\(full.under)")
    }
    /// While chats are still read all figures can only rise, and all of them say so.
    @Test func noFigureOfAnUnfinishedReadingIsFinal() {
        let p = DashPreview.counting.store.usage; #expect(p.isPartial)
        for m in UsagePicture.Measure.allCases { let plain = m.text(p.values[m] ?? 0); #expect(p.figures[m] != plain && p.figures[m]?.contains(plain) == true, "\(m)") }
        let whole = DashPreview.usage.store.usage; #expect(!whole.isPartial); for m in [UsagePicture.Measure.tokens, .new, .cached] { #expect(whole.figures[m] == m.text(whole.values[m] ?? 0)) }
    }
}
