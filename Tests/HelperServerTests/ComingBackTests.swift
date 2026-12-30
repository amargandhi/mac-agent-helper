import Foundation
import Testing
import HelperCore
@testable import HelperServer

/// The app's side is in AppUITests (ClosedTests): while nobody is at the Mac it says `background`, and once somebody is back it asks twice, right after each other.
@Suite struct ComingBackTests {
    @Test func anOpenWindowNobodyIsAtLetsTheHelperRestAndTwoLooksWakeIt() async throws {
        let r = try await Rig(peer: Rig.app); defer { r.done() }; let c = HandClock(), woken = Counter()
        await r.hub.setClocks { c.now }; await r.fill(); await r.hub.onWake { woken.add() }; #expect(await r.hub.isResting())
        func look(_ more: [String: JSONValue] = [:]) async { let a = await r.ask("snapshot", ["scope": "fleet", "pace": true].merging(more) { $1 }, as: Rig.app); #expect(a.error == nil) }
        // Ten minutes with somebody here: never at rest. With nobody: at rest all the time, at 20 s and at 45 s.
        for _ in 0..<20 { await look(); c.pass(3) }; #expect(await !r.hub.isResting()); let first = woken.count; c.pass(121); #expect(await r.hub.isResting())
        for every in [20.0, 45] { for _ in 0..<15 { await look(["background": true]); #expect(await r.hub.isResting()); c.pass(every) } }
        #expect(woken.count == first)
        // Back. One look is not somebody yet, so the next would come 3 s later. The second one right after it is.
        await look(); #expect(await r.hub.isResting()); #expect(woken.count == first)
        await look(); #expect(await !r.hub.isResting()); #expect(woken.count == first + 1)
    }
}
