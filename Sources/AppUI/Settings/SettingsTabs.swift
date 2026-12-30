import AppKit

/// The tabs of the Settings window, in its toolbar with a symbol and a name each, as Apple's own apps have them. The window is called after the tab that is open.
@MainActor public final class SettingsTabs: NSObject, NSToolbarDelegate {
    private let navigator: SettingsNavigator, bar = NSToolbar(identifier: "settings")
    private weak var window: NSWindow?

    public override convenience init() { self.init(.shared) }
    init(_ n: SettingsNavigator) {
        navigator = n; super.init()
        bar.delegate = self; bar.displayMode = .iconAndLabel; bar.allowsUserCustomization = false
    }
    public func hang(on w: NSWindow) { window = w; w.toolbarStyle = .preference; w.toolbar = bar; follow() }
    /// The tab can also change from outside, as when the panel asks for one of them.
    private func follow() {
        let tab = withObservationTracking { navigator.tab } onChange: { [weak self] in Task { @MainActor in self?.follow() } }
        bar.selectedItemIdentifier = .init(tab.rawValue); window?.title = tab.title
    }
    @objc private func pick(_ i: NSToolbarItem) { if let t = SettingsTab(rawValue: i.itemIdentifier.rawValue) { navigator.tab = t } }

    private static let ids = SettingsTab.window.map { NSToolbarItem.Identifier($0.rawValue) }
    public func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { Self.ids }
    public func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { Self.ids }
    public func toolbarSelectableItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { Self.ids }
    public func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        guard let tab = SettingsTab(rawValue: id.rawValue) else { return nil }
        let i = NSToolbarItem(itemIdentifier: id)
        i.label = tab.title; i.target = self; i.action = #selector(pick)
        i.image = NSImage(named: tab.part.name) ?? NSImage(systemSymbolName: tab.part.apple, accessibilityDescription: nil)
        return i
    }
}
