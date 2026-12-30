import SwiftUI
import HelperCore

/// A page of choices. Those about the app itself are the tabs of the small Settings window. The others stand in the main window, on the page they are about.
enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
    case general, menubar, colours, notifications, about, permissions, accounts, agents, history = "storage", macs, connections, awake, vpn, speed, stats
    var id: String { rawValue }
    /// In the order of the window's tabs. What an agent may do and what macOS lets the app do stand beside each other.
    static let window: [SettingsTab] = PageSpec.window.map(\.tab)
    /// Where it is in the main window. nil: it is a tab of Settings.
    var home: DashPart? { PageSpec.choice(self).home }
    /// What a link says, from the panel, a notification, the set-up or `MacAgentHelper`. Links keep the names they had when all of these were tabs of one window.
    static func named(_ link: String) -> SettingsTab? { PageSpec.links[link] }
    /// Names the pictures still use for pages that were joined to another.
    static let storage = SettingsTab.history, setup = SettingsTab.general
    /// What macOS and the files on this Mac hold can be changed without the helper.
    var worksAlone: Bool { PageSpec.choice(self).worksAlone }
    var title: String { PageSpec.choice(self).title }
    var part: Part { PageSpec.choice(self).icon }
}
