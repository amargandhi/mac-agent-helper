import SwiftUI

/// Which page of choices is shown. The shared one is the Settings window's; the main window has its own.
@MainActor @Observable final class SettingsNavigator {
    /// Opens where it was left. A page that has moved to the main window since then is not a tab any more.
    static let shared = SettingsNavigator(tab: UserDefaults.standard.string(forKey: place).flatMap(SettingsTab.init).flatMap { SettingsTab.window.contains($0) ? $0 : nil } ?? .general, isKept: true)
    private static let place = "settings.page"
    @ObservationIgnored private let isKept: Bool
    var tab: SettingsTab { didSet { if isKept, tab != oldValue { UserDefaults.standard.set(tab.rawValue, forKey: Self.place) } } }
    /// The part of the page a link named, such as iCloud on Connections. The page goes there once.
    var part: String?
    /// The Mac that the speed tests are about. nil: this one.
    var mac: String?
    init(tab: SettingsTab = .general, isKept: Bool = false) { self.tab = tab; self.isKept = isKept }
}
