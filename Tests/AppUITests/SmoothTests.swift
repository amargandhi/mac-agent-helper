import Foundation
import Testing
@testable import AppUI

@Suite struct SmoothTests {
    /// A running total never goes down and never past a reading, also with uneven times and long rests.
    @Test func theCurveStaysBetweenItsReadings() {
        var g = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            var x = 0.0, y = 0.0
            let p = (0..<14).map { _ in x += .random(in: 0.2...3, using: &g); y += Bool.random(using: &g) ? 0 : pow(.random(in: 0...1, using: &g), 4) * 50; return UnitPoint2(x: x, y: y) }
            let m = Mono.tangents(p); var before = p[0].y
            for i in 0..<p.count - 1 { for k in 0...20 {
                let v = Mono.value(p, m, at: p[i].x + (p[i + 1].x - p[i].x) * Double(k) / 20)
                #expect(v >= p[i].y - 1e-6 && v <= p[i + 1].y + 1e-6 && v >= before - 1e-6); before = v
            } }
        }
    }
    @Test func fewReadingsAndTheSameTimeDoNotBreakIt() {
        #expect(Mono.tangents([]).isEmpty && Mono.value([], [], at: 1) == 0)
        let twice = [UnitPoint2(x: 0, y: 0), .init(x: 0.5, y: 1), .init(x: 0.5, y: 2), .init(x: 1, y: 2)]
        #expect(Mono.tangents(twice).allSatisfy(\.isFinite) && Mono.value(twice, Mono.tangents(twice), at: 0.5).isFinite)
    }
    @Test func thePointerSaysTheReadingAndNotTheCurve() {
        let l = RunningLine(id: "a", name: "A", colour: .red, points: RunningLine.adding([(0.5, 10), (0.25, 5), (1, 0)]))
        #expect(l.points.map(\.y) == [0, 5, 15, 15]); #expect(l.reading(at: 0.4) == 5); #expect(l.reading(at: 0.5) == 15); #expect(l.total == 15)
    }
    @Test func aPlotNeedsReadings() {
        func line(_ p: [Double]) -> [RunningLine] { [.init(id: "a", name: "", colour: .red, points: p.map { .init(x: $0, y: $0) })] }
        #expect(!RunningChart.isEnough(line([0, 1]))); #expect(!RunningChart.isEnough(line([0, 0.02, 0.05]))); #expect(RunningChart.isEnough(line([0, 0.1, 0.4])))
    }
    @Test func theScaleHoldsThePeakWithRoundSteps() {
        for peak in [0.004, 0.9, 7, 186, 299, 301, 1_200_000] { let s = RunningChart.scale(peak); #expect(s.top >= peak && s.top <= peak * 1.9) }
    }
    @Test func namesKeepTheirOrderAndStayInside() {
        let y = RunningChart.spread([190, 195, 198, 20], gap: 18, in: 200)
        #expect(y[3] == 20 && y[2] == 200 && y[1] <= 182 && y[0] <= y[1] - 18)
    }
    /// The gear opened Settings on another display when the press carried no window with it, and looked dead.
    @Test func whoAskedForSettingsIsAlwaysFound() {
        final class W {}
        let main = W(), settings = W(), panel = W(), setup = W()
        #expect(WindowPlace.asker(for: settings, event: main, key: main, shown: [main], inWindow: true) === main)
        #expect(WindowPlace.asker(for: settings, event: nil, key: nil, shown: [main, settings], inWindow: true) === main)            // VoiceOver, with another app in front
        #expect(WindowPlace.asker(for: settings, event: nil, key: settings, shown: [settings, setup, main], inWindow: true) === setup)      // the front one of the others
        #expect(WindowPlace.asker(for: settings, event: panel, key: nil, shown: [main], inWindow: true) === main)      // an old click in a panel that has gone
        #expect(WindowPlace.asker(for: settings, event: panel, key: main, shown: [main], inWindow: false) === panel)
        #expect(WindowPlace.asker(for: settings, event: nil, key: nil, shown: [main], inWindow: false) == nil)      // a notification: by the pointer
        #expect(WindowPlace.asker(for: settings, event: nil, key: nil, shown: [settings], inWindow: true) == nil)
    }
    @Test func aWindowOpensOverTheOneThatAsked() {
        let built = CGRect(x: 0, y: 0, width: 1500, height: 900), studio = CGRect(x: -2560, y: 0, width: 2560, height: 1400), asker = CGRect(x: -1600, y: 300, width: 1180, height: 760)
        let own = CGRect(x: 300, y: 100, width: 960, height: 680)
        let over = WindowPlace.frame(own, asker: asker, screen: studio, isShown: true)
        #expect(studio.contains(over) && abs(over.midX - asker.midX) < 1 && abs(over.midY - asker.midY) < 1)
        #expect(WindowPlace.frame(own, asker: CGRect(x: 0, y: 0, width: 900, height: 600), screen: built, isShown: true) == own)      // already there: it stays where the person put it
        #expect(built.contains(WindowPlace.frame(own, asker: CGRect(x: 1200, y: 700, width: 900, height: 600), screen: built, isShown: false)))
        #expect(WindowPlace.frame(own, asker: nil, screen: studio, isShown: false).midX == studio.midX)
        #expect(WindowPlace.frame(CGRect(x: 0, y: 0, width: 4000, height: 3000), asker: nil, screen: built, isShown: false) == built)
    }
}
