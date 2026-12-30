import AppKit
import QuartzCore
import SwiftUI
import AppUI

/// Once in the app's life: set-up is done, and the mark goes from its window up to the menu bar, so everybody has seen where the app lives. Any click ends it at once. Not with Reduce Motion.
@MainActor final class MarkFlight: NSObject {
    private var window: NSWindow?, link: CADisplayLink?, clicks: [Any] = [], done: () -> Void = {}
    var seen: ((NSWindow) -> Void)?      // for the film of it
    private var from = NSRect.zero, to = NSRect.zero, share = 0.0, speed = 0.0
    private static let spring = Spring(duration: 0.7, bounce: 0), side: CGFloat = 96

    func fly(from window: NSRect, to icon: NSRect, then done: @escaping () -> Void) {
        guard self.window == nil else { return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, icon.width > 1, window.width > 1 else { return done() }
        self.done = done; share = 0; speed = 0
        from = NSRect(x: window.midX - Self.side / 2, y: window.midY - Self.side / 2, width: Self.side, height: Self.side)
        to = NSRect(x: icon.midX - 9, y: icon.midY - 9, width: 18, height: 18)
        let picture = ImageRenderer(content: AppMark(plays: false).frame(width: Self.side, height: Self.side)); picture.scale = 2
        let view = NSImageView(image: picture.nsImage ?? NSImage()); view.imageScaling = .scaleProportionallyUpOrDown
        let w = NSPanel(contentRect: from, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.level = .statusBar; w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false; w.ignoresMouseEvents = true; w.isReleasedWhenClosed = false; w.animationBehavior = .none; w.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        w.contentView = view; w.orderFrontRegardless(); self.window = w
        let types: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .keyDown]
        clicks = [NSEvent.addGlobalMonitorForEvents(matching: types) { [weak self] _ in MainActor.assumeIsolated { self?.end() } }, NSEvent.addLocalMonitorForEvents(matching: types) { [weak self] e in MainActor.assumeIsolated { self?.end() }; return e }].compactMap(\.self)
        let l = view.displayLink(target: self, selector: #selector(tick)); l.add(to: .main, forMode: .common); link = l
        // macOS holds the clock of a window it does not show. The panel still opens then.
        Task { [weak self] in try? await Task.sleep(for: .seconds(1.5)); self?.end() }
    }
    @objc private func tick(_ l: CADisplayLink) {
        Self.spring.update(value: &share, velocity: &speed, target: 1, deltaTime: min(max(l.targetTimestamp - l.timestamp, 1 / 240), 1 / 30))
        if share > 0.985 { return end() }
        window?.setFrame(Self.place(share, from: from, to: to), display: true)
        window?.alphaValue = share < 0.95 ? 1 : max(0, (0.985 - share) / 0.035)      // it goes into the icon that is already there
        if let window { seen?(window) }
    }
    /// The way: it rises first and turns to the icon at the end, and gets small late.
    static func place(_ s: Double, from: NSRect, to: NSRect) -> NSRect {
        let side = from.width + (to.width - from.width) * s * s, x = from.midX + (to.midX - from.midX) * s * (0.55 + 0.45 * s), y = from.midY + (to.midY - from.midY) * s
        return NSRect(x: x - side / 2, y: y - side / 2, width: side, height: side)
    }
    private func end() {
        guard let w = window else { return }
        window = nil; link?.invalidate(); link = nil; clicks.forEach(NSEvent.removeMonitor); clicks = []; w.close(); let f = done; done = {}; f()
    }
}
