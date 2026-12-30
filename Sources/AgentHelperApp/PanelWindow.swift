import AppKit
import SwiftUI
import AppUI

/// The panel under the menu bar icon. One window and one view, kept from one opening to the next, so opening it only puts it on screen. `StatusItem` lets both go after a long rest.
@MainActor final class PanelWindow {
    static let corner = PanelRoot.corner
    private let store: PanelStore, host: PanelHost
    let window: KeyPanel
    private var top = NSPoint.zero, outside: Any?
    private lazy var edge = PanelEdge(window)
    private(set) var isShown = false   // kept here: a window that is going away still calls itself visible, and would close twice
    private var hasShown = false
    var closed: () -> Void = {}
    /// True for a click on the menu bar icon, which closes the panel by itself.
    var isOnIcon: (NSPoint) -> Bool = { _ in false }
    /// How solid the open panel is. Only the timing run makes it anything but 1.
    var solid: CGFloat = 1

    init(store: PanelStore) {
        self.store = store
        host = PanelHost(rootView: PanelRoot(store: store)); host.sizingOptions = [.intrinsicContentSize]
        window = KeyPanel(contentRect: .init(x: 0, y: 0, width: PanelStore.width, height: 400), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.level = .init(NSWindow.Level.popUpMenu.rawValue - 1);      // just under menus, so its own always open above it
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = true; window.isReleasedWhenClosed = false; window.hidesOnDeactivate = false; window.animationBehavior = .none
        window.title = AppName.current; window.setAccessibilitySubrole(.systemDialog)
        window.contentView = Self.glass(host)
        store.host = host
        host.resized = { [weak self] in guard let self, isShown else { return }; fit(animated: store.isMoving && !store.isUnfolding) }
        host.isTied = { [weak store] in store?.isUnfolding == true }
        window.pressed = { [weak self] in self?.key($0) ?? false }
        window.left = { [weak self] in guard let self, !isOnIcon(NSEvent.mouseLocation) else { return }; close() }
    }
    static func glass(_ v: NSView) -> NSView { let g = NSGlassEffectView(); g.cornerRadius = corner; g.contentView = v; return g }

    /// Lays the panel out as the pointer reaches the icon, so the first click is as quick as the rest. Nothing is read.
    func warm() { guard !hasShown, store.host === host else { return }; store.settle(); fit(animated: false); window.contentView?.layoutSubtreeIfNeeded(); store.didClose() }

    /// `anchor` is the icon on screen. The panel hangs from its middle, kept inside the screen. `scrolled`: only for new views.
    func show(under anchor: NSRect, on screen: NSScreen?, scrolled: CGFloat = 0) {
        guard !isShown else { return }; isShown = true; hasShown = true
        let area = screen?.visibleFrame ?? .init(x: 0, y: 0, width: 1440, height: 900)
        // With no icon to hang from, it opens at the top right, where the icon would be.
        let anchor = anchor.width > 1 && screen?.frame.intersects(anchor) != false ? anchor : NSRect(x: area.maxX - 8, y: area.maxY, width: 0, height: 0)
        top = NSPoint(x: min(max(anchor.midX - PanelStore.width / 2, area.minX + 8), area.maxX - PanelStore.width - 8).rounded(), y: anchor.minY - 5)
        store.willOpen(room: top.y - area.minY - 8)
        fit(animated: false)
        if scrolled > 0 { host.layoutSubtreeIfNeeded(); AppRoots.scrollPanel(host, to: scrolled) }
        window.alphaValue = solid
        window.orderFrontRegardless(); window.displayIfNeeded(); CATransaction.flush()
        // Taking the keys redraws the glass and costs three times the first frame, so the frame goes first.
        DispatchQueue.main.async { [weak self] in guard let self, isShown else { return }; window.makeKey(); watchOutside() }
    }
    /// A click anywhere else closes the panel.
    private func watchOutside() {
        guard isShown, outside == nil else { return }
        outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { guard let self, !self.isOnIcon(NSEvent.mouseLocation) else { return }; self.close() }
        }
    }
    func close() {
        guard isShown else { return }; isShown = false
        if let outside { NSEvent.removeMonitor(outside) }; outside = nil
        edge.stop(); window.orderOut(nil); store.didClose(); closed()
    }
    /// A hover without an opening has no scroll position to pass on.
    var scrolled: CGFloat? { hasShown ? AppRoots.panelScroll(host) : nil }
    /// Its views go, and the window with them. What was chosen stays in the store.
    func letGo() {
        guard !isShown else { return }
        window.contentView = nil; window.close()
        if store.host === host { store.host = nil; store.discardClosedPicture() }
    }
    /// The top edge stays where it is while the panel grows or shrinks. Only what the person asked for is animated; new facts are simply there.
    private func fit(animated: Bool) {
        let whole = min(host.intrinsicContentSize.height, store.room), h = store.isUnfolding ? (whole * 2).rounded(.up) / 2 : whole.rounded(.up)
        guard h > 1 else { return }
        edge.go(to: h, top: top, animated: animated && isShown && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, isTurn: store.isTurning)
    }
    private func key(_ e: NSEvent) -> Bool { Self.key(e, window, store) { close() } }
    /// Also for the run that presses every control, so that it tries the keys people have.
    static func key(_ e: NSEvent, _ window: KeyPanel, _ store: PanelStore, close: () -> Void) -> Bool {
        if window.firstResponder is NSTextView, e.modifierFlags.intersection([.command, .control]).isEmpty { return false }      // a name is being written: Return, Escape and the arrows are the field's
        let meaning = PanelKeys.meaning(of: e.keyCode, e.charactersIgnoringModifiers, e.modifierFlags, isRepeat: e.isARepeat)
        if ReplayKeys.takes(meaning, in: window) { return true }
        switch meaning {
        case .close: close()
        case .settings: store.openSettings()
        case .dashboard: store.openDashboard()
        case .quit: store.quit()
        case .press(let k): store.press(k)
        case .nothing: break
        case nil: return false
        }
        return true
    }
}

/// Takes keys without bringing the app to the front.
@MainActor final class KeyPanel: NSPanel {
    var pressed: (NSEvent) -> Bool = { _ in false }, left: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// While somebody is still writing a word with typing help (Chinese, Japanese), Return, Escape and the arrows belong to that.
    private var isComposing: Bool { (firstResponder as? NSTextInputClient)?.hasMarkedText() == true }
    override func sendEvent(_ e: NSEvent) { if e.type == .keyDown, !isComposing, pressed(e) { return }; super.sendEvent(e) }
    override func resignKey() { super.resignKey(); left() }
}

/// Says when the content wants another height.
@MainActor final class PanelHost: NSHostingView<PanelRoot> {
    var resized: () -> Void = {}
    /// While a place in the list opens or closes the window takes its new height in the same pass as the rows and the footer take their places. A turn later would be a frame later, and a strip would show under the footer.
    var isTied: () -> Bool = { false }
    override func layout() { super.layout(); if isTied() { resized() } }
    private var isWaiting = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        guard !isWaiting else { return }
        isWaiting = true
        DispatchQueue.main.async { [weak self] in self?.isWaiting = false; self?.resized() }
    }
}
