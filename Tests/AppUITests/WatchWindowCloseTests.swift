import AppKit
import Foundation
import HelperCore
import Testing
@testable import AppUI

/// A real NSWindow and the notifications macOS posts, not direct calls to closed() and pause().
@MainActor @Suite(.serialized) struct WatchWindowCloseTests {
    private final class Feed: WatchFeeding {
        var hasSensors = true, starts = 0, stops = 0
        var take: (@MainActor (LiveWindow) -> Void)?
        func start(_ macs: [WatchMac], take: @escaping @MainActor (LiveWindow) -> Void) { starts += 1; self.take = take }
        func stop() { stops += 1; take = nil }
    }
    private let now = 1_800_000_000.0
    private let far = WatchMac(id: "far", title: "Far", code: nil, symbol: "macmini")
    private func board(_ f: Feed) -> WatchBoard {
        let b = WatchBoard(feed: f, defaults: nil, now: { [now] in now }); b.holding = { [] }
        b.know([far]); b.chosen(true); b.seen(true); b.start(); b.entered(); return b
    }
    private func window() -> NSWindow {
        let w = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 300, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false; return w
    }
    private func reading(_ n: Int) -> LiveWindow {
        var w = LiveWindow(mac: far.id); w.add(LivePoint(at: Date(timeIntervalSince1970: now + Double(n * 2)), cpu: 20, memory: 50, gpu: nil, working: 1)); return w
    }
    private func post(_ n: Notification.Name) async { NSWorkspace.shared.notificationCenter.post(name: n, object: nil); for _ in 0..<20 { await Task.yield() }; try? await Task.sleep(for: .milliseconds(30)) }

    @Test func closingAnInactiveWindowEndsMonitoring() {
        let f = Feed(), b = board(f), w = window(); b.lives(in: w)
        #expect(!w.isKeyWindow && b.isRunning)
        f.take?(reading(1)); let late = f.take; w.close()
        #expect(!b.isOn && !b.isRunning && b.phase == .rest && b.lanes.isEmpty && f.stops == 1)
        late?(reading(2)); b.put(); #expect(b.lanes.isEmpty && !b.isOn)
    }
    @Test func closingFromAnotherPageEndsMonitoring() {
        let f = Feed(), b = board(f), w = window(); b.lives(in: w); b.chosen(false); #expect(b.isOn && !b.isRunning)
        w.close(); b.chosen(true); b.seen(true); #expect(!b.isOn && !b.isRunning && f.starts == 1)
    }
    @Test func onlyItsOwnWindowEndsIt() {
        let f = Feed(), b = board(f), old = window(), new = window(); b.lives(in: old); b.lives(in: new)
        old.close(); #expect(b.isRunning, "the earlier window no longer counts"); new.close(); #expect(!b.isOn)
    }
    @Test(arguments: [(NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification), (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification), (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)])
    func aRealPauseStopsAndResumes(_ pair: (Notification.Name, Notification.Name)) async {
        let f = Feed(), b = board(f); f.take?(reading(1)); b.put(); #expect(b.lanes[0].lane.isLive)
        for n in 1...5 { await post(pair.0); #expect(!b.isRunning && b.isOn && b.lanes[0].lane.reach == .stale); await post(pair.1); #expect(b.isRunning && f.starts == n + 1) }
        f.take?(reading(9)); b.put(); #expect(b.lanes[0].lane.isLive); b.closed()
    }
    @Test func closingWhileAsleepIsNotUndoneByTheWake() async {
        let f = Feed(), b = board(f), w = window(); b.lives(in: w)
        await post(NSWorkspace.willSleepNotification); w.close(); await post(NSWorkspace.didWakeNotification)
        #expect(!b.isOn && !b.isRunning && f.starts == 1)
        b.seen(true); b.start(); #expect(b.isRunning && f.starts == 2); b.closed()
    }
    @Test func sleepThenLockResumesOnlyWhenBothAreOver() async {
        let f = Feed(), b = board(f); await post(NSWorkspace.willSleepNotification); b.pause(.lock, true)
        await post(NSWorkspace.didWakeNotification); #expect(!b.isRunning); b.pause(.lock, false); #expect(b.isRunning && f.starts == 2); b.closed()
    }
    @Test func aThousandOpeningsLeaveNoBoardBehind() {
        for _ in 0..<1000 { weak var gone: WatchBoard?; autoreleasepool { let f = Feed(), b = board(f), w = window(); b.lives(in: w); gone = b; w.close(); #expect(!b.isOn) }; #expect(gone == nil) }
    }
}
