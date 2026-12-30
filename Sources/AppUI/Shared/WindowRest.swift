import AppKit
import HelperCore
import SwiftUI

/// Each host has its own deadline. Reopening it keeps the views, even if another window closed in the meantime.
@MainActor public final class WindowRest {
    /// Making the views again takes 0.1 to 0.2 s, and keeping them costs 4 to 14 MB. So a window that is used now and then opens at once,
    /// and one that nobody needs gives them back. When memory runs short they go at once, without this wait.
    public static let after: TimeInterval = 600
    private let sleep: @Sendable (TimeInterval) async -> Void, letGo: () -> Void
    private var waiting: Task<Void, Never>?
    public var isWaiting: Bool { waiting != nil }

    /// `letGo` drops the views.
    public init(sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0), tolerance: .seconds($0 / 5)) }, letGo: @escaping () -> Void) { self.sleep = sleep; self.letGo = letGo }
    /// A large History page can release its views immediately. Start no wait if there is nothing else to drop.
    public func dashboardClosed(_ model: AppModel, keepingHost: Bool) {
        if keepingHost || model.hasDashboardReadings { closed() }
    }
    /// This window was closed.
    public func closed() {
        waiting?.cancel()
        waiting = Task { [weak self, sleep] in
            guard !Task.isCancelled else { return }
            await sleep(Self.after); guard !Task.isCancelled, let self else { return }
            waiting = nil; letGo()
        }
    }
    public func opened() { waiting?.cancel(); waiting = nil }
}

private extension AppModel {
    var hasDashboardReadings: Bool { !isPreview && liveWindows.values.contains { !$0.points.isEmpty } }
}

/// The side bar of the main window is a state of its views. It is asked for before they go, so that the next ones begin with it.
public extension AppRoots {
    static func dashboard(_ model: AppModel, hidesSidebar: Bool) -> some View { DashboardRoot(store: .kept(for: model), hasSidebar: !hidesSidebar) }
    /// Only after the closed host goes. By the normal deadline a full live graph has expired.
    /// Keep the last contact for an offline Mac, but no cursor that could skip the next full answer.
    static func releaseDashboardReadings(_ model: AppModel) {
        guard model.hasDashboardReadings else { return }
        model.liveWindows = model.liveWindows.mapValues { window in
            var last = LiveWindow(mac: window.mac)
            last.stale = true
            last.lastKnownAt = window.cursor ?? window.lastKnownAt
            return last
        }
    }
    /// A person has hidden it. False when it only made room for an open chat, because then it comes back with the chat closed. nil: the window has no side bar yet.
    static func hidesSidebar(_ w: NSWindow?, _ model: AppModel) -> Bool? { hidesSidebar(w, store: .kept(for: model)) }
    // Memory pressure can also arrive after Settings alone. Don't create a dashboard just to discard it.
    internal static func hidesSidebar(_ w: NSWindow?, store: @autoclosure () -> DashStore) -> Bool? {
        func split(_ v: NSView) -> NSSplitView? { (v as? NSSplitView) ?? v.subviews.lazy.compactMap(split).first }
        guard let v = w?.contentView, let side = (split(v)?.delegate as? NSSplitViewController)?.splitViewItems.first else { return nil }
        return side.isCollapsed && !(store().wantsRoom && DashboardRoot.needsRoom(v.frame.width, sidebar: 184))
    }
}

/// The list of the panel is a state of its views too.
public extension AppRoots {
    static func panelScroll(_ v: NSView) -> CGFloat { panelList(v)?.contentView.bounds.minY ?? 0 }
    static func scrollPanel(_ v: NSView, to y: CGFloat) {
        guard let l = panelList(v) else { return }; let c = l.contentView      // the list may be shorter by now
        c.scroll(to: c.constrainBoundsRect(.init(origin: .init(x: 0, y: y), size: c.bounds.size)).origin); l.reflectScrolledClipView(c)
    }
    private static func panelList(_ v: NSView) -> NSScrollView? { (v as? NSScrollView) ?? v.subviews.lazy.compactMap(panelList).first }
}
