import AppKit
import SwiftUI
import Testing
@testable import AppUI

/// The views of a closed window are let go once, and never while one is open. The next ones begin as these ended.
@MainActor @Suite struct WindowRestTests {
    /// Waits that end when the test says so.
    @MainActor private final class Clock {
        private var asleep: [CheckedContinuation<Void, Never>] = []; private(set) var asked: [Double] = []
        func sleep(_ s: Double) async { asked.append(s); await withCheckedContinuation { asleep.append($0) } }
        func until(_ n: Int) async { for _ in 0..<2000 where asked.count < n { await Task.yield() } }
        func ring() async { let all = asleep; asleep = []; for a in all { a.resume() }; for _ in 0..<50 { await Task.yield() } }
    }
    @MainActor private final class Said { var times = 0 }
    private func rig() -> (rest: WindowRest, clock: Clock, said: Said) {
        let c = Clock(), s = Said(); return (WindowRest(sleep: { await c.sleep($0) }) { s.times += 1 }, c, s)
    }

    @Test func aClosedWindowLetsGoOnceAndThenThereIsNoWaitLeft() async {
        let (r, c, s) = rig(); #expect(!r.isWaiting)
        r.closed(); await c.until(1); #expect(c.asked == [WindowRest.after] && s.times == 0 && r.isWaiting)
        await c.ring(); #expect(s.times == 1 && !r.isWaiting && c.asked.count == 1)
    }
    @Test func aWindowThatOpensAgainFindsEverything() async {
        let (r, c, s) = rig()
        r.closed(); await c.until(1); r.opened(); #expect(!r.isWaiting)
        await c.ring(); #expect(s.times == 0 && c.asked.count == 1)
    }
    @Test func closingTwiceWaitsOnce() async {
        let (r, c, s) = rig()
        r.closed(); await c.until(1); r.closed(); await c.until(2); await c.ring(); #expect(s.times == 1 && !r.isWaiting)
    }
    /// A window that is used now and then opens at once.
    @Test func aWindowIsKeptForMinutes() { #expect(WindowRest.after >= 300) }

    // One store for both views, held here: `kept(for:)` remembers one model, and tests beside this one ask with theirs.
    private func window(_ store: DashStore, hidesSidebar: Bool, width: CGFloat = 1180) -> NSWindow {
        let w = NSWindow(contentRect: .init(x: -9000, y: -9000, width: width, height: 700), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false); w.isReleasedWhenClosed = false
        let host = NSHostingController(rootView: DashboardRoot(store: store, hasSidebar: !hidesSidebar)); host.sizingOptions = []; host.sceneBridgingOptions = [.title, .toolbars]
        w.contentViewController = host; w.orderFrontRegardless(); w.setContentSize(.init(width: width, height: 700)); return w
    }
    private func hides(_ w: NSWindow, _ store: DashStore, _ wanted: Bool) async throws -> Bool? {
        for _ in 0..<60 { if AppRoots.hidesSidebar(w, store: store) == wanted { break }; try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(300)); return AppRoots.hidesSidebar(w, store: store)      // and it stays so
    }
    /// What gives the memory back is that nothing holds on to the old views. One observer or task that did would keep all of them, and more each time the window opens.
    @Test func nothingHoldsOnToTheViewsOfAnyPage() async throws {
        final class Held { weak var window: NSWindow?, host: NSViewController? }
        let store = DashPreview.overview.store
        for part in DashPart.allCases {
            let held = Held(); store.go(part)
            do {      // as `Windows` lets them go
                let w = window(store, hidesSidebar: false); held.window = w; held.host = w.contentViewController
                try await Task.sleep(for: .milliseconds(200)); w.close(); w.contentViewController = nil
            }
            for _ in 0..<60 where held.window != nil || held.host != nil { try await Task.sleep(for: .milliseconds(50)) }
            #expect(held.window == nil && held.host == nil, "\(part.rawValue) is still held")
        }
    }
    /// The store outlives the views, and the side bar came back with the new ones.
    @Test func aHiddenSideBarIsStillHiddenInTheNextViews() async throws {
        let store = DashPreview.overview.store, first = window(store, hidesSidebar: false)
        #expect(try await hides(first, store, false) == false)
        store.turnSidebar(); let hidden = try await hides(first, store, true); #expect(hidden == true)
        first.contentViewController = nil; first.close(); #expect(AppRoots.hidesSidebar(first, store: store) == nil)
        let next = window(store, hidesSidebar: hidden ?? false); defer { next.close() }
        #expect(try await hides(next, store, true) == true)
        store.turnSidebar(); #expect(try await hides(next, store, false) == false)
    }
    /// It made room for an open chat by itself, so nobody has hidden it.
    @Test func aSideBarThatMadeRoomIsNotTakenForHidden() async throws {
        let store = DashPreview.overview.store, w = window(store, hidesSidebar: true, width: 900); defer { w.close() }
        #expect(try await hides(w, store, true) == true)
        store.wantsRoom = true; #expect(AppRoots.hidesSidebar(w, store: store) == false)
    }

    // The panel, as the menu bar icon holds it: its views in a window that takes no title, over a store that outlives them.
    private func panel(_ store: PanelStore, room: CGFloat) -> (window: NSPanel, host: NSHostingView<PanelRoot>) {
        let host = NSHostingView(rootView: PanelRoot(store: store)), w = NSPanel(contentRect: .init(x: -9000, y: -9000, width: PanelStore.width, height: room), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false; let g = NSGlassEffectView(); g.contentView = host; w.contentView = g; store.host = host
        store.willOpen(room: room); w.orderFrontRegardless(); host.layoutSubtreeIfNeeded(); return (w, host)
    }
    /// Nothing may hold on to the views of the panel either, and what was chosen in it is the store's.
    @Test func aPanelLetsGoOfItsViewsAndTheNextOneIsTheSame() async throws {
        final class Held { weak var window: NSWindow?, host: NSView? }
        for name in PanelPreview.allCases {
            let store = name.store, held = Held()
            do {
                let p = panel(store, room: 700); held.window = p.window; held.host = p.host
                try await Task.sleep(for: .milliseconds(60)); p.window.orderOut(nil); store.didClose(); p.window.contentView = nil; p.window.close()
            }
            for _ in 0..<60 where held.window != nil || held.host != nil { try await Task.sleep(for: .milliseconds(50)) }
            #expect(held.window == nil && held.host == nil && store.host == nil, "\(name.rawValue) is still held")
        }
    }
    @Test func aNewPanelBeginsWhereTheListStood() async throws {
        let store = PanelPreview.busy.store, first = panel(store, room: 260); try await Task.sleep(for: .milliseconds(200))
        #expect(AppRoots.panelScroll(first.host) == 0); AppRoots.scrollPanel(first.host, to: 60); try await Task.sleep(for: .milliseconds(100)); let at = AppRoots.panelScroll(first.host); #expect(at == 60)
        first.window.orderOut(nil); store.didClose(); try await Task.sleep(for: .milliseconds(100)); let kept = AppRoots.panelScroll(first.host); #expect(kept == 60)
        store.willOpen(room: 260); first.window.orderFrontRegardless(); try await Task.sleep(for: .milliseconds(200)); #expect(AppRoots.panelScroll(first.host) == kept); store.didClose()      // as long as the views are kept
        let next = panel(store, room: 260); #expect(AppRoots.panelScroll(next.host) == 0); AppRoots.scrollPanel(next.host, to: kept); #expect(AppRoots.panelScroll(next.host) == kept)
        try await Task.sleep(for: .milliseconds(200)); #expect(AppRoots.panelScroll(next.host) == kept)
        AppRoots.scrollPanel(next.host, to: 99_999); let end = AppRoots.panelScroll(next.host); #expect(end >= kept && end < 5000)      // never past the end of a list that is shorter by now
        for w in [first.window, next.window] { w.contentView = nil; w.close() }
    }
}
