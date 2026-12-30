import AppKit
import SwiftUI
import AppUI
import HelperCore

/// A screen that can be made anew as often as something in it is pressed.
struct PressScene {
    /// `page`: screens of one page share most of their controls. Each of those is pressed once.
    let name: String, page: String
    let make: @MainActor () -> (window: NSWindow, held: Any)?

    /// The least size that the main window can have.
    @MainActor static var isSmall = false
    @MainActor static var all: [PressScene] {
        let windows = AppRoots.windowNames.map { w in PressScene(name: "window-" + w.name, page: "window-" + w.page) { AppRoots.window(w.name).map { titled($0, isSmall ? CGSize(width: 900, height: 600) : CGSize(width: 1180, height: 760)) } } }
        let watch = AppRoots.watchNames.map { w in PressScene(name: "window-" + w, page: "window-watch") { AppRoots.watch(w).map { titled($0, isSmall ? CGSize(width: 900, height: 600) : CGSize(width: 1180, height: 760)) } } }
        let panels = AppRoots.panelNames.map { p in PressScene(name: "panel-" + p, page: "panel") { panel(p) } }
        let settings = AppRoots.settingsPictures.map { s in PressScene(name: s.name, page: page(of: s.name)) { AppRoots.settingsPictures.first { $0.name == s.name }.map { titled($0.view, $0.size, tabs: AppRoots.tabs(of: s.name)) } } }
        let sheet = PressScene(name: "sheet-move", page: "settings-history") { titled(AnyView(AppRoots.moveSheet), CGSize(width: 560, height: 520)) }
        return windows + watch + panels + settings + [sheet]
    }
    private static func page(of s: String) -> String {
        if s.hasPrefix("setup-1") { return "welcome" }; if s.hasPrefix("setup") { return "setup" }
        let parts = s.split(separator: "-"); return parts.count > 2 && parts[1] == "first" ? "settings-first" : parts.prefix(2).joined(separator: "-")
    }
    @MainActor static func titled(_ v: AnyView, _ size: CGSize, tabs: SettingsTabs? = nil) -> (window: NSWindow, held: Any) {
        let host = NSHostingController(rootView: v.background(Color(nsColor: .windowBackgroundColor))); host.sizingOptions = []; host.sceneBridgingOptions = tabs == nil ? [.title, .toolbars] : []
        let w = PressWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        // macOS's own way of opening and closing takes a thread until it has ended, and it never ends while the display sleeps.
        w.animationBehavior = .none
        w.title = AppName.current; w.contentViewController = host; tabs?.hang(on: w); w.isReleasedWhenClosed = false; w.hidesOnDeactivate = false; w.becomesKeyOnlyIfNeeded = false; w.isFloatingPanel = false
        w.setContentSize(size); w.setFrameOrigin(PressMode.corner(size)); w.orderFrontRegardless(); w.makeKey(); return (w, [tabs as Any])
    }
    @MainActor static func panel(_ name: String) -> (window: NSWindow, held: Any)? {
        let note = PressOutside.note
        guard let s = AppRoots.panel(name, links: .init(openDashboard: { note("opens the main window") }, openSettings: { note("opens Settings: \($0.isEmpty ? "as it was left" : $0)") }, quit: { note("quits the app") }, close: { note("closes the panel") })) else { return nil }
        AppRoots.drawing(panel: name)
        let host = PanelHost(rootView: PanelRoot(store: s)); host.sizingOptions = [.intrinsicContentSize]; s.host = host; s.settle()
        let size = NSSize(width: s.width, height: host.intrinsicContentSize.height.rounded(.up)), at = PressMode.corner(size)
        let w = KeyPanel(contentRect: .init(origin: at, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.isOpaque = false; w.backgroundColor = .clear; w.hidesOnDeactivate = false; w.title = AppName.current; w.setAccessibilitySubrole(.systemDialog); w.contentView = PanelWindow.glass(host)
        host.resized = { [weak w, weak host] in guard let w, let host else { return }; let h = host.intrinsicContentSize.height.rounded(.up); if h > 1, h != w.frame.height { w.setFrame(.init(x: w.frame.minX, y: w.frame.maxY - h, width: w.frame.width, height: h), display: true) } }
        w.pressed = { [weak w] e in w.map { PanelWindow.key(e, $0, s) { note("closes the panel") } } ?? false }
        w.orderFrontRegardless(); w.makeKey(); return (w, s)
    }
}
/// Takes the keys without bringing the app to the front, and stays where it is put, away from the screen.
final class PressWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    // Escape closes a panel, and the app's windows are none. A window gives it to the button that Escape presses, if there is one.
    override func cancelOperation(_ sender: Any?) { if let e = NSApp.currentEvent, e.type == .keyDown { _ = contentView?.performKeyEquivalent(with: e) } }
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
}
