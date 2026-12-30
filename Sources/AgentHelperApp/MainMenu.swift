import AppKit
import AppUI

/// Needed for the usual keys (copy, paste, close, quit) while a window is open.
@MainActor enum MainMenu {
    static func make(target: AnyObject, settings: Selector, dashboard: Selector, about: Selector, updates: Selector? = nil, view: ViewMenu) -> NSMenu {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) { let m = NSMenu(title: title), top = NSMenuItem(); m.items = items; top.submenu = m; bar.addItem(top); if title == say("MainMenu.window") { NSApp.windowsMenu = m } }
        func item(_ t: String, _ s: Selector, _ k: String, _ mods: NSEvent.ModifierFlags = .command, to: AnyObject? = nil) -> NSMenuItem { let i = NSMenuItem(title: t, action: s, keyEquivalent: k); i.keyEquivalentModifierMask = mods; i.target = to; return i }
        menu(AppName.current, [
            item(MenuBarWords.about, about, "", to: target)] + (updates.map { [item(say("MainMenu.updates"), $0, "", to: target)] } ?? []) + [.separator(),
            item(say("MainMenu.settings"), settings, ",", to: target), .separator(),
            item(say("MainMenu.hide", AppName.current), #selector(NSApplication.hide(_:)), "h"), item(say("MainMenu.hideOthers"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]), item(say("MainMenu.showAll"), #selector(NSApplication.unhideAllApplications(_:)), ""), .separator(),
            item(MenuBarWords.quit, #selector(NSApplication.terminate(_:)), "q")])
        menu(say("MainMenu.edit"), [
            item(say("MainMenu.undo"), Selector(("undo:")), "z"), item(say("MainMenu.redo"), Selector(("redo:")), "z", [.command, .shift]), .separator(),
            item(say("MainMenu.cut"), #selector(NSText.cut(_:)), "x"), item(say("MainMenu.copy"), #selector(NSText.copy(_:)), "c"), item(say("MainMenu.paste"), #selector(NSText.paste(_:)), "v"), item(say("MainMenu.selectAll"), #selector(NSText.selectAll(_:)), "a"), .separator(),
            view.find()])
        menu(say("MainMenu.view"), view.items())
        menu(say("MainMenu.window"), [
            item(MenuBarWords.openDashboard, dashboard, "d", to: target), .separator(),
            item(say("MainMenu.close"), #selector(NSWindow.performClose(_:)), "w"), item(say("MainMenu.minimise"), #selector(NSWindow.performMiniaturize(_:)), "m"), item(say("MainMenu.zoom"), #selector(NSWindow.performZoom(_:)), ""), .separator(),
            item(say("MainMenu.bringAllToFront"), #selector(NSApplication.arrangeInFront(_:)), "")])
        return bar
    }
}
