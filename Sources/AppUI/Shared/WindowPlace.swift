import AppKit
import Foundation

/// Where a window goes when another one asked for it: on the same screen, over the one that asked, and whole inside the screen.
public enum WindowPlace {
    /// Give the view its room first so the window keeps its size, then lay it out so the page's title and toolbar are there before the window is shown.
    @MainActor public static func fill(_ w: NSWindow, with host: NSViewController) {
        if let v = w.contentView { host.view.setFrameSize(v.frame.size) }; w.contentViewController = host; w.layoutIfNeeded()
    }
    /// The window that asked: the one of this click or key. A press by VoiceOver, or one that macOS hands over late, has neither, and then it was the front one of those on screen that can ask.
    /// `inWindow` is false for the menu bar, a shortcut and a notification, which ask from no window: they go by the pointer.
    public static func asker<W: AnyObject>(for w: W, event: W?, key: W?, shown: [W], inWindow: Bool) -> W? {
        let known = [event, key].compactMap(\.self).first { x in x !== w && (!inWindow || shown.contains { $0 === x }) }
        return known ?? (inWindow ? shown.first { $0 !== w } : nil)
    }
    /// `asker` is nil when a menu or the panel asked, which are no windows to stand over. `isShown`: it is open and can stay where the person put it, if that is on this screen.
    public static func frame(_ own: CGRect, asker: CGRect?, screen: CGRect, isShown: Bool) -> CGRect {
        let here = screen.intersection(own), isHere = !here.isNull && here.width * here.height > own.width * own.height * 0.5
        var f = own; f.size.width = min(own.width, screen.width); f.size.height = min(own.height, screen.height)
        if !(isHere && (isShown || asker == nil)) { let over = asker ?? screen; f.origin = .init(x: over.midX - f.width / 2, y: over.midY - f.height / 2) }
        f.origin.x = min(max(screen.minX, f.minX), screen.maxX - f.width); f.origin.y = min(max(screen.minY, f.minY), screen.maxY - f.height)
        return .init(x: f.minX.rounded(), y: f.minY.rounded(), width: f.width, height: f.height)
    }
}
