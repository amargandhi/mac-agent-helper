import AppKit
import HelperCore

/// The View menu: the pages of the main window and the ways through them, with the keys that `DashKeys` listens to. A key that stands in no menu is known to nobody.
/// A page opens the window where it is not open. What is about the page on screen can only be chosen while that window is in front.
@MainActor public final class ViewMenu: NSObject, NSMenuItemValidation {
    /// The menu is made before there is a window, and the page's own store only once something needs it.
    private struct Act { var isPage: DashPage? = nil, needsWindow = true, can: (DashStore) -> Bool = { _ in true }, run: (DashStore) -> Void }
    private let model: AppModel, isFront: () -> Bool, isOpen: () -> Bool, show: () -> Void
    private var acts: [Act] = []
    /// `isFront`: the main window has the keys. `show`: brings it to the front.
    public init(_ model: AppModel, isFront: @escaping () -> Bool, isOpen: @escaping () -> Bool, show: @escaping () -> Void) { self.model = model; self.isFront = isFront; self.isOpen = isOpen; self.show = show }

    public func items() -> [NSMenuItem] {
        let pages = (DashPage.main + DashPage.extras).map { p in item(p.title, p.shortcut, Act(isPage: p, needsWindow: false) { $0.go(p) }) }
        return pages + [.separator(),
            item(DashWords.back, "[", Act(can: \.canGoBack) { $0.back() }), item(DashWords.forward, "]", Act(can: \.canGoForward) { $0.forward() }), .separator(),
            item(DashWords.refresh, "r", Act { $0.refreshPage() }), item(DashWords.sidebar, "s", Act { $0.turnSidebar() }, with: [.command, .control])]
    }
    /// For the Edit menu, where people look for it.
    public func find() -> NSMenuItem { item(DashWords.find, "f", Act(needsWindow: false) { $0.find() }) }

    /// A target is held weakly: the line holds it too, or a menu whose maker let go of this would be grey.
    private func item(_ title: String, _ key: String, _ a: Act, with mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(go(_:)), keyEquivalent: key); i.keyEquivalentModifierMask = mods; i.target = self; i.representedObject = self; i.tag = acts.count; acts.append(a); return i
    }
    @objc private func go(_ i: NSMenuItem) {
        guard acts.indices.contains(i.tag) else { return }; let a = acts[i.tag]
        a.run(.kept(for: model)); if !a.needsWindow { show() }
    }
    public func validateMenuItem(_ i: NSMenuItem) -> Bool {
        guard acts.indices.contains(i.tag) else { return false }; let a = acts[i.tag]
        if let p = a.isPage { i.state = isOpen() && DashStore.kept(for: model).page == p ? .on : .off }
        return !a.needsWindow || isFront() && a.can(.kept(for: model))
    }
}
