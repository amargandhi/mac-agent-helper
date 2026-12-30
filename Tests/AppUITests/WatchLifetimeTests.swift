import Foundation
import Testing
import HelperCore
@testable import AppUI

@MainActor @Suite struct WatchLifetimeTests {
    private final class Feed: WatchFeeding {
        var hasSensors = true, starts = 0, stops = 0
        var take: (@MainActor (LiveWindow) -> Void)?
        func start(_ macs: [WatchMac], take: @escaping @MainActor (LiveWindow) -> Void) {
            starts += 1; self.take = take
        }
        func stop() { stops += 1; take = nil }
    }
    private let now = 1_800_000_000.0
    private let here = WatchMac(id: "here", title: "Here", code: nil, symbol: "macmini", isMe: true)
    private let far = WatchMac(id: "far", title: "Far", code: nil, symbol: "macmini")
    private func running(_ feed: Feed) -> WatchBoard {
        let b = WatchBoard(feed: feed, defaults: nil, now: { [now] in now })
        b.know([here, far]); b.chosen(true); b.seen(true); b.start(); b.entered()
        return b
    }
    private func reading(_ n: Int) -> LiveWindow {
        let t = now + Double(n * 2)
        var w = LiveWindow(mac: far.id)
        w.add(LivePoint(at: Date(timeIntervalSince1970: t), cpu: 20, memory: 50, gpu: nil, working: 1))
        return w
    }

    @Test func oneWakeCannotCancelAnotherReasonToPause() {
        let f = Feed(), b = running(f); defer { b.closed() }
        b.holding = { [.lock, .session] }
        b.chosen(false); b.pause(.lock, true); b.chosen(true)
        b.pause(.screens, true); b.slept(true); b.slept(false)
        b.pause(.session, true); b.pause(.screens, false); b.seen(false); b.seen(true)
        #expect(f.starts == 1 && f.stops == 1 && !b.isRunning)
        b.pause(.session, false)
        #expect(!b.isRunning)
        b.pause(.lock, false); b.pause(.lock, false)
        #expect(f.starts == 2 && b.isRunning)
        b.pause(.screens, true); b.stop(); b.pause(.screens, false)
        #expect(!b.isOn && !b.isRunning && f.starts == 2)
        b.start(); b.pause(.lock, true); b.closed(); b.pause(.lock, false)
        #expect(!b.isRunning && b.phase == .rest && f.starts == 3)
    }

    /// The word of the unlock never came. The page that is seen again does not stand still as if it were live.
    @Test func aPauseWhoseEndWasNotHeardIsOverWhenThePageIsSeen() {
        let f = Feed(), b = running(f); defer { b.closed() }
        for p in [WatchBoard.Pause.lock, .screens, .session, .mac] { b.pause(p, true) }
        b.seen(false); b.holding = { [.lock] }; b.seen(true); #expect(!b.isRunning && f.starts == 1, "still locked")
        b.seen(false); b.holding = { [] }; b.seen(true); #expect(b.isRunning && f.starts == 2)
    }

    @Test func anOldCallbackCannotWriteIntoANewVisit() {
        let f = Feed(), b = running(f); defer { b.closed() }
        for n in 1...32 {
            let old = f.take
            f.take?(reading(n)); b.closed(); b.seen(true)
            #expect(!b.isRunning && b.lanes.isEmpty)
            b.start(); b.entered(); old?(reading(n)); b.put()
            #expect(b.lanes[1].lane.points.isEmpty && b.puts == 0)
        }
        f.take?(reading(33)); b.stop()
        #expect(b.lanes[1].lane.last == reading(33).points.last && b.puts == 1)
    }

    @Test(arguments: [false, true]) func aQueuedReadingCannotReviveAnAbsentMac(lookingBack: Bool) {
        let f = Feed(), b = running(f); defer { b.closed() }
        f.take?(reading(0)); b.put()
        if lookingBack { b.look(at: 0.5) }
        let old = f.take
        f.take?(reading(1))
        var away = far; away.away = "Asleep"
        b.know([here, away]); b.put(); b.back()
        #expect(b.lanes[1].lane.reach == .away("Asleep") && b.summary.working == nil)
        b.know([here, far]); old?(reading(2)); b.put()
        #expect(b.lanes[1].lane.reach == .stale && b.lanes[1].lane.last == reading(0).points.last)
        f.take?(reading(3)); b.put()
        #expect(b.lanes[1].lane.isLive && b.summary.working == 1)
    }

    @Test func aRemovedMacLosesItsHiddenLaneAndFirstArrival() {
        let f = Feed(), b = running(f); defer { b.closed() }
        f.take?(reading(0)); b.put()
        weak var lane: WatchLaneState? = b.lanes[1]
        b.layout.turn(far.id, of: [here.id, far.id])
        #expect(lane != nil)
        b.know([here])
        #expect(lane == nil && b.arrived[far.id] == nil)
        b.know([here, far]); b.layout.turn(far.id, of: [here.id, far.id])
        #expect(b.lanes[1].lane.points.isEmpty)
    }

    @Test func missingAnswerEventsDoNotAccumulateOrAnimateAReusedRow() {
        let f = Feed(), b = running(f); defer { b.closed() }
        f.take?(reading(0)); b.put()
        for n in 1...80 {
            var w = reading(n)
            let t = now + Double(n * 2), a = WatchAgent(id: "a\(n)", tool: "claude", state: .waiting)
            var p = WatchPart(mark: "m.\(n)", at: t)
            p.agents = [a]; p.events = [WatchEvent(at: t, .asks, a)]; w.watch = p
            f.take?(w); b.put()
        }
        #expect(b.lanes[1].asked == ["a80": now + 160])
        f.take?(reading(81)); b.put()
        #expect(b.lanes[1].asked.isEmpty)
    }

    @Test func onlyStaleRepliesWithARetryHintDelayTheNextRead() {
        var w = reading(0)
        w.retryAfter = 4
        #expect(WatchFeed.delay(after: w) == 0)
        w.stale = true
        #expect(WatchFeed.delay(after: w) == 4)
        w.retryAfter = 60
        #expect(WatchFeed.delay(after: w) == 5)
        w.retryAfter = nil
        #expect(WatchFeed.delay(after: w) == 0)
    }

    /// Stay on the main actor until Stop, so no helper call can begin.
    @Test func onlyTheReturningMacGetsANewViewer() throws {
        let model = AppModel(socket: "/nonexistent/watch-lifetime.sock"), feed = WatchFeed(model)
        defer { feed.stop() }
        feed.start([here, far]) { _ in }
        let local = try #require(feed.viewer(here.id)), remote = try #require(feed.viewer(far.id))
        feed.start([here]) { _ in }
        #expect(feed.viewer(here.id) == local && feed.viewer(far.id) == nil)
        feed.start([far, here]) { _ in }
        #expect(feed.viewer(here.id) == local)
        let returned = try #require(feed.viewer(far.id))
        #expect(returned != remote)
        feed.stop()
        #expect(feed.viewer(here.id) == nil && feed.viewer(far.id) == nil)
    }
}
