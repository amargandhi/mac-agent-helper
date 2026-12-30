import Foundation
import HelperCore
import Observation
import Synchronization
import Testing
@testable import AppUI

@MainActor @Suite struct DashboardLiveRestTests {
    private func graph(_ id: String) -> LiveWindow {
        var w = LiveWindow(mac: id)
        let detail = LiveDetail([], connection: nil, drives: [.init(id: "local", free: 500_000_000)])
        for i in 0..<LiveWindow.capacity {
            w.add(LivePoint(at: Date(timeIntervalSince1970: Double(i)), cpu: 12, memory: 40, gpu: nil, working: 0), detail: detail)
        }
        return w
    }

    @Test func releasingTheHostLeavesOnlyLastContactAndNoLiveWork() {
        let m = AppModel(socket: "")
        var offline = LiveWindow(mac: "offline")
        offline.stale = true
        offline.lastKnownAt = 23
        m.liveWindows = ["one": graph("one"), "two": graph("two"), "three": graph("three"), "offline": offline]
        let revision = m.changes
        #expect(WindowRest.after >= LiveWindow.seconds)
        #expect(m.liveWork.count == 3)
        #expect(m.liveWindows.values.reduce(0) { $0 + $1.points.count } == 3 * LiveWindow.capacity)
        AppRoots.releaseDashboardReadings(m)
        #expect(m.liveWindows.count == 4 && m.liveWork.isEmpty && m.changes == revision)
        for (id, w) in m.liveWindows {
            #expect(w.stale && w.points.isEmpty && w.cursor == nil && w.detail == nil)
            #expect(w.lastKnownAt == (id == "offline" ? 23 : Double(LiveWindow.capacity - 1)))
        }
        // The next full answer may start earlier after a clock change.
        var fresh = LiveWindow(mac: "one")
        fresh.add(LivePoint(at: Date(timeIntervalSince1970: 10), cpu: nil, memory: 40, gpu: nil, working: nil))
        m.liveWindows["one"]?.merge(fresh)
        #expect(m.liveWindows["one"] == fresh)
    }

    @Test func repeatedPressureLeavesTheLastContactAlone() {
        let m = AppModel(socket: ""), changes = Mutex(0)
        m.liveWindows = ["one": graph("one")]
        AppRoots.releaseDashboardReadings(m)
        withObservationTracking { _ = m.liveWindows } onChange: { changes.withLock { $0 += 1 } }
        for _ in 0..<100 { AppRoots.releaseDashboardReadings(m) }
        let count = changes.withLock { $0 }
        #expect(count == 0 && m.liveWindows["one"]?.lastKnownAt == Double(LiveWindow.capacity - 1))
    }

    @Test func immediateReopensKeepTheGraphAndOnlyTheFinalCloseSleeps() async {
        let m = AppModel(socket: ""), waits = Mutex(0)
        m.liveWindows = ["one": graph("one")]
        let rest = WindowRest(sleep: { _ in waits.withLock { $0 += 1 } }) { AppRoots.releaseDashboardReadings(m) }
        for _ in 0..<100 { rest.dashboardClosed(m, keepingHost: true); rest.opened() }
        #expect(!rest.isWaiting && m.liveWindows["one"]?.points.count == LiveWindow.capacity)
        rest.dashboardClosed(m, keepingHost: false)
        #expect(rest.isWaiting)
        for _ in 0..<2000 where rest.isWaiting { await Task.yield() }
        let count = waits.withLock { $0 }
        #expect(count == 1 && !rest.isWaiting && m.liveWindows["one"]?.points.isEmpty == true)
        rest.dashboardClosed(m, keepingHost: false)
        #expect(!rest.isWaiting)
    }

    @Test func noWaitWithoutAHostOrReadings() {
        let m = AppModel(socket: "")
        let rest = WindowRest { Testing.Issue.record("No dashboard to release") }
        rest.dashboardClosed(m, keepingHost: false)
        #expect(!rest.isWaiting)
        rest.dashboardClosed(m, keepingHost: true)
        #expect(rest.isWaiting)
        rest.opened()
    }
}
