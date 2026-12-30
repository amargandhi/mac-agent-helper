import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// The View menu: every page and way of the main window is in it, with the key that the window listens to.
@MainActor struct ViewMenuTests {
    private final class Seen { var isFront = false, isOpen = false, shown = 0 }
    private func made() -> (menu: ViewMenu, items: [NSMenuItem], store: DashStore, seen: Seen) {
        let model = AppModel.preview(), seen = Seen(), menu = ViewMenu(model, isFront: { seen.isFront }, isOpen: { seen.isOpen }) { seen.shown += 1 }
        return (menu, menu.items(), DashStore.kept(for: model), seen)
    }
    private func press(_ i: NSMenuItem) { _ = i.target?.perform(i.action, with: i) }

    @Test func everyPageOfTheSidebarIsInTheMenuUnderItsNumber() {
        let m = made(), pages = DashPage.main + DashPage.extras
        for p in pages { #expect(m.items.contains { $0.title == p.title && $0.keyEquivalent == "\((DashPage.allCases.firstIndex(of: p)! + 1) % 10)" && $0.keyEquivalentModifierMask == .command }, "\(p)") }
        let keys = (m.items + [m.menu.find()]).filter { !$0.isSeparatorItem }.map { "\($0.keyEquivalentModifierMask.rawValue) \($0.keyEquivalent)" }
        #expect(Set(keys).count == keys.count); #expect(m.items.allSatisfy { $0.isSeparatorItem || !$0.title.isEmpty })
    }
    @Test func aPageOpensTheWindowAlsoWhenItIsClosed() throws {
        let m = made(), macs = try #require(m.items.first { $0.title == DashPage.macs.title })
        #expect(m.menu.validateMenuItem(macs) && macs.state == .off)
        press(macs); #expect(m.store.page == .macs && m.seen.shown == 1)
        m.seen.isOpen = true; #expect(m.menu.validateMenuItem(macs) && macs.state == .on)
    }
    @Test func theLinesWorkWithNobodyElseHoldingThem() throws {
        let line = try #require(ViewMenu(.preview(), isFront: { true }, isOpen: { true }, show: {}).items().first); #expect(line.target != nil)
    }
    @Test func whatIsAboutThePageNeedsTheWindowInFront() throws {
        let m = made(), back = try #require(m.items.first { $0.title == DashWords.back }), bar = try #require(m.items.first { $0.title == DashWords.sidebar })
        #expect(!m.menu.validateMenuItem(back) && !m.menu.validateMenuItem(bar)); m.seen.isFront = true
        m.store.go(DashPage.overview); m.store.go(DashPage.speed); #expect(m.menu.validateMenuItem(back) && m.menu.validateMenuItem(bar))
        press(back); #expect(m.store.page == .overview)
        let was = m.store.sidebarTurns; press(bar); #expect(m.store.sidebarTurns == was + 1 && m.seen.shown == 0)
    }
    /// The width of the column was lost under another modifier, and the longer words of the sidebar were cut in Japanese.
    @Test func theSidebarOpensWithTheRoomOfItsWords() async throws {
        let w = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 1180, height: 700), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false); w.isReleasedWhenClosed = false
        let host = NSHostingController(rootView: DashboardRoot(store: DashPreview.agents.store)); host.sizingOptions = []; host.sceneBridgingOptions = [.title, .toolbars]; w.contentViewController = host; w.orderFrontRegardless(); w.setContentSize(.init(width: 1180, height: 700)); defer { w.close() }
        func split(_ v: NSView) -> NSSplitView? { (v as? NSSplitView) ?? v.subviews.lazy.compactMap(split).first }
        func side() -> NSSplitViewItem? { (w.contentView.flatMap(split)?.delegate as? NSSplitViewController)?.splitViewItems.first }
        for _ in 0..<60 { if (side()?.viewController.view.frame.width ?? 0) > 100 { break }; try await Task.sleep(for: .milliseconds(50)) }
        let s = try #require(side()); #expect(s.minimumThickness >= DashboardRoot.least && s.viewController.view.frame.width >= DashboardRoot.least, "\(s.minimumThickness) \(s.viewController.view.frame)")
    }
}
