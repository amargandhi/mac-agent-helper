import AppKit

/// Opens the page of choices that a link names, in whichever window has it. The app owns its windows, so it can hand over an opener; without one the app menu's Settings item is used.
@MainActor public enum SettingsLinker {
    /// Set by the app: takes a SettingsTab raw value and shows the window.
    public static var opener: ((String) -> Void)?

    /// false when there is no way to show the window, so the caller can say so.
    static func open(_ tab: SettingsTab) -> Bool {
        if let opener { opener(tab.rawValue); return true }
        guard tab.home == nil else { return false }; SettingsNavigator.shared.tab = tab
        guard let i = menuItem, let a = i.action else { return false }
        return NSApp.sendAction(a, to: i.target, from: i)
    }
    /// The set-up in its own window. Opening it changes nothing: it starts from the settings as they are.
    static func openSetup() { opener?("setup") }
    private static var menuItem: NSMenuItem? {
        NSApp?.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).first { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command }
    }
}
