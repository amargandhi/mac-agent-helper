import Foundation
import Testing
import HelperCore
@testable import AppUI

@MainActor struct WatchSampleRecoveryTests {
    private let mac = WatchMac(id: "far", title: "Far", code: nil, symbol: "macmini")
    private let time = 1_800_000_000.0

    private func board() -> WatchBoard {
        let b = WatchBoard(feed: nil, defaults: nil, now: { [time] in time })
        b.know([mac]); b.chosen(true); b.seen(true); b.start(); b.entered()
        return b
    }

    private func sample(_ offset: Double = 0, working: Int? = 1) -> LiveWindow {
        var w = LiveWindow(mac: mac.id)
        w.add(LivePoint(at: Date(timeIntervalSince1970: time + offset), cpu: 23, memory: nil, gpu: nil, working: working))
        return w
    }

    @Test(arguments: [false, true], [false, true])
    func emptyRecoveryWaitsForANewPoint(reset: Bool, held: Bool) throws {
        let b = board()
        defer { b.closed() }
        var all = LiveWindow(mac: mac.id)
        func send(_ delta: LiveWindow) throws {
            let update = try #require(WatchFeed.merge(delta, into: &all, isOlder: false))
            b.take(update); b.put()
        }
        try send(sample())
        let l = try #require(b.lanes.first)
        #expect(l.face.transport == "SSH" && b.summary.working == 1)
        if held { b.look(at: 0.5) }
        let before = b.summary, original = l.lane.points
        var delta = LiveWindow(mac: mac.id)
        delta.stale = true
        try send(delta)
        #expect(l.face.reach == .stale && l.face.transport == nil && b.answering == 0)
        let lastRead = PanelWords.lastRead(WatchWords.time(time))
        #expect(l.face.said == lastRead)
        delta.stale = false; delta.reset = reset
        try send(delta)
        #expect(l.face.reach == .recovering && l.face.transport == "SSH")
        #expect(l.face.said == lastRead && b.answering == nil && !b.head.hasLive)
        #expect(all.reset == nil && all.cursor == (reset ? nil : time))
        if held {
            #expect(b.summary == before && l.lane.points == original)
            b.back()
        }
        #expect(l.lane.points == (reset ? [] : original))
        #expect(l.lane.sample.at == time && b.summary.working == nil && b.summary.isWorkingPart)
        #expect(WatchFigures.value(.cpu, l.lane, b) == nil)
        #expect(WatchFigures.help(.cpu, l.lane, b).contains(lastRead))
        // Repeated SSH frames without a reading cannot end recovery.
        delta.reset = nil
        #expect(l.face.reach == .recovering && l.face.transport == "SSH")
        #expect(WatchFeed.merge(delta, into: &all, isOlder: false) == nil)
        try send(sample(2, working: 0))
        #expect(l.face.isLive && b.head.hasLive && b.summary.working == 0)
        #expect(l.lane.sample.at == time + 2 && b.edge == time + 2)
        #expect(l.lane.points.count == (reset ? 1 : 2))
    }

    @Test func anotherMacKeepsItsLiveFiguresThroughAnEmptyRecovery() {
        let b = board()
        defer { b.closed() }
        let here = WatchMac(id: "here", title: "Here", code: nil, symbol: "macmini", isMe: true)
        b.know([mac, here])
        var local = sample(0, working: 3); local.mac = here.id
        b.take(local); b.take(sample()); b.put()
        #expect(b.summary.working == 4)
        var stale = sample(); stale.stale = true
        b.take(stale); b.put()
        #expect(b.answering == 1 && b.summary.working == 3 && b.head.hasLive)
        b.take(sample()); b.put()
        #expect(b.answering == nil && b.summary.working == 3 && b.summary.isWorkingPart)
        #expect(b.lanes[1].face.isLive && b.lanes[1].face.transport == nil)
        b.take(sample(2)); b.put()
        #expect(b.summary.working == 4 && !b.summary.isWorkingPart)
    }

    @Test func aBatchedDisconnectCannotBeLostOrAffectAnotherViewer() {
        let b = board(), other = board()
        defer { b.closed(); other.closed() }
        let w = sample()
        for viewer in [b, other] { viewer.take(w); viewer.put() }
        var stale = w; stale.stale = true
        b.take(stale); b.take(w); b.put()
        #expect(b.lanes[0].face.reach == .recovering && b.summary.working == nil)
        #expect(other.lanes[0].face.isLive && other.summary.working == 1)
        b.stop(); b.start(); b.entered()
        #expect(b.lanes[0].lane.sample.at == nil && b.lanes[0].face.reach == .waiting)
        b.take(w); b.put()
        #expect(b.lanes[0].face.isLive)
    }

    @Test func expiryRetiresTheGraphButKeepsItsTimeWithoutInventingAReading() {
        let b = board()
        defer { b.closed() }
        var expired = LiveWindow(mac: mac.id)
        expired.stale = true; expired.lastKnownAt = time - 700
        b.take(expired); b.put()
        let l = b.lanes[0]
        #expect(l.face.said == PanelWords.lastRead(WatchWords.time(time - 700)))
        #expect(!l.face.hasPoints && b.summary.working == nil && b.arrived.isEmpty)
        b.take(sample()); b.put()
        expired.lastKnownAt = time
        b.take(expired); b.put()
        #expect(!l.face.hasPoints && l.lane.sample.at == time)
        b.take(LiveWindow(mac: mac.id)); b.put()
        #expect(l.face.reach == .recovering && l.face.said == PanelWords.lastRead(WatchWords.time(time)))
    }

    @Test func aStalePointIsHistoryEvenWhenItIsNewerThanTheLastLiveOne() {
        let b = board()
        defer { b.closed() }
        b.take(sample()); b.put()
        var stale = sample(2); stale.stale = true
        b.take(stale); b.put()
        let lastRead = PanelWords.lastRead(WatchWords.time(time + 2))
        #expect(b.lanes[0].face.said == lastRead && b.edge == time)
        b.take(sample(2)); b.put()
        #expect(b.lanes[0].face.reach == .recovering && b.summary.working == nil)
        b.take(sample(4)); b.put()
        #expect(b.lanes[0].face.isLive && b.edge == time + 4)
    }

    @Test func resumingDoesNotPromoteTheOldBaselineAndClockResetAllowsEarlierTime() {
        let b = board()
        defer { b.closed() }
        b.take(sample()); b.put(); b.seen(false); b.seen(true)
        #expect(!b.head.hasLive && b.summary.working == nil)
        b.take(sample()); b.put()
        #expect(b.lanes[0].face.reach == .recovering)
        var reset = LiveWindow(mac: mac.id); reset.reset = true
        b.take(reset); b.put()
        #expect(b.lanes[0].lane.sample.at == time && !b.lanes[0].face.hasPoints)
        b.take(sample(-120, working: nil)); b.put()
        #expect(b.lanes[0].face.isLive && b.edge == time - 120 && b.summary.working == nil)
    }
}
