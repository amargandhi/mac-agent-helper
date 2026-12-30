import Foundation
import Synchronization
import Testing
@testable import HelperCore

@Suite struct DeadlinesTests {
    private func wait(_ s: Double, slack: Double = 0, asleep: Bool = false) async -> Double {
        let t = ContinuousClock.now; await withCheckedContinuation { c in _ = Deadlines.shared.after(s, slack: slack, asleep: asleep) { c.resume() } }
        let d = (ContinuousClock.now - t).components; return Double(d.seconds) + Double(d.attoseconds) / 1e18
    }
    @Test(arguments: [false, true]) func itIsNeverEarly(_ asleep: Bool) async {
        for s in [0, 0.05, 0.3] { let d = await wait(s, asleep: asleep); #expect(d >= s && d < s + 20, "\(s) \(d)") }
        #expect(await wait(-5, asleep: asleep) < 20)
    }
    @Test func manyAtOnceAndNoneTwice() async {
        let n = Atomic(0)
        await withTaskGroup(of: Void.self) { g in for i in 0..<2000 { g.addTask { _ = await self.wait(Double(i % 7) / 50); n.add(1, ordering: .relaxed) } } }; #expect(n.load(ordering: .relaxed) == 2000)      // a second call would end this program
    }
    @Test func oneThatIsCalledOffNeverRuns() async {
        let n = Atomic(0); let all = (0..<500).map { _ in Deadlines.shared.after(0.2) { n.add(1, ordering: .relaxed) } }
        for id in all { Deadlines.shared.cancel(id); Deadlines.shared.cancel(id) }; _ = await wait(0.6); #expect(n.load(ordering: .relaxed) == 0)
    }
    @Test func ownThreadsDoNotNeedTheSharedOnes() async {
        await #expect(processExitsWith: .success) {
            StuckPool.endBy(60); #expect(await StuckPool.fill() >= 64); let n = Atomic(0)
            await withCheckedContinuation { c in for _ in 0..<100 { OwnThread.run { if n.add(1, ordering: .relaxed).newValue == 100 { c.resume() } } } }
        }
    }
}
