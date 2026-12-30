import Foundation
import HelperCore

/// A sidebar page owns its parts. Titles are read only when a view asks for them.
///
/// To add a page, add its case to `DashPage` and `DashPart` (and `SettingsTab` for a page of choices), one row here and its view in `DashboardRoot`.
/// PageSpecTests fails until every case has one row.
struct PageSpec {
    enum Group { case main, extras }

    struct Screen {
        let part: DashPart
        var title: (() -> String)? = nil
        var settings: SettingsTab? = nil
        var aliases: [String] = []
        var fullWidth = false
    }

    let page: DashPage
    let group: Group
    let title: () -> String
    let icon: Part
    let home: Screen
    var otherTabs: [Screen] = []
    var more: [Screen] = []
    var door: Screen? = nil
    var shown = true

    static let rows: [PageSpec] = [
        .init(page: .overview, group: .main, title: { DashWords.overview }, icon: .overview,
              home: .init(part: .now),
              otherTabs: [.init(part: .watch, title: { WatchWords.tab })],
              more: [.init(part: .activity, title: { DashWords.allActivity })]),
        .init(page: .history, group: .main, title: { DashWords.history }, icon: .history,
              home: .init(part: .chats),
              more: [.init(part: .saved, title: { DashWords.savedChats })],
              door: .init(part: .historySettings, title: { DashWords.historySettings }, settings: .history, aliases: ["backups"])),
        .init(page: .reviews, group: .main, title: { DashWords.reviews }, icon: .reviews,
              home: .init(part: .look, title: { LookWords.title }),
              otherTabs: [.init(part: .findings, title: { DashWords.savedReviews }),
                          .init(part: .stopped, title: { DashWords.blockedTitle }, fullWidth: true),
                          .init(part: .changed, title: { DashWords.changedTitle }, fullWidth: true)]),
        .init(page: .macs, group: .main, title: { DashWords.macs }, icon: .macs,
              home: .init(part: .compare),
              door: .init(part: .macSettings, title: { DashWords.macSettings }, settings: .macs)),
        .init(page: .accounts, group: .main, title: { PanelWords.accounts }, icon: .accounts,
              home: .init(part: .limits, title: { DashWords.limits }),
              otherTabs: [.init(part: .tokens, title: { DashWords.tokens })],
              door: .init(part: .providerSettings, title: { DashWords.providerSettings }, settings: .accounts)),
        .extra(.vpn, icon: .vpn, home: .vpn, settings: .vpn, shown: VPNFileKind.shown),
        .extra(.awake, icon: .awake, home: .awake, settings: .awake),
        .extra(.speed, icon: .speed, home: .speed, settings: .speed),
        .extra(.stats, icon: .stats, home: .stats, settings: .stats),
        .extra(.connections, icon: .connections, home: .connections, settings: .connections, aliases: [AppFind.iCloud, AppFind.tailscale])
    ]

    private static func extra(_ page: DashPage, icon: Part, home: DashPart, settings: SettingsTab, aliases: [String] = [], shown: Bool = true) -> Self {
        Self(page: page, group: .extras, title: { settings.title }, icon: icon,
             home: .init(part: home, settings: settings, aliases: aliases), shown: shown)
    }

    /// The first tab, where there are tabs, is always the page's home.
    var screens: [Screen] { [home] + otherTabs + more + [door].compactMap { $0 } }

    private static let pages = Dictionary(uniqueKeysWithValues: rows.map { ($0.page, $0) })
    static let main = rows.filter { $0.group == .main && $0.shown }.map(\.page)
    static let extras = rows.filter { $0.group == .extras && $0.shown }.map(\.page)

    /// A hidden page keeps its number. The tenth has 0, and there is no key for more.
    private static let shortcuts = Dictionary(uniqueKeysWithValues: DashPage.allCases.enumerated().map { ($1, String(($0 + 1) % 10)) })
    private static let tabs = Dictionary(uniqueKeysWithValues: rows.map { row in
        (row.page, row.otherTabs.isEmpty ? [] : ([row.home] + row.otherTabs).map(\.part))
    })

    struct Destination {
        let page: DashPage
        let title: () -> String
        let windowTitle: () -> String
        let settings: SettingsTab?
        let fullWidth: Bool
    }

    private static let parts = Dictionary(uniqueKeysWithValues: rows.flatMap { row in
        row.screens.enumerated().map { index, screen in
            let title = screen.title ?? row.title
            let windowTitle = index <= row.otherTabs.count ? row.title : title
            let destination = Destination(page: row.page, title: title, windowTitle: windowTitle,
                                          settings: screen.settings, fullWidth: screen.fullWidth)
            return (screen.part, destination)
        }
    })

    struct Choice {
        let tab: SettingsTab
        let icon: Part
        var home: DashPart? = nil
        var aliases: [String] = []
        var worksAlone = false
        var title: String { SettingsWords.tab(tab) }
    }

    /// These choices have their own window, in this order.
    static let window: [Choice] = [
        .init(tab: .general, icon: .general, worksAlone: true),
        .init(tab: .menubar, icon: .menuBar),
        .init(tab: .colours, icon: .colours),
        .init(tab: .notifications, icon: .notifications),
        .init(tab: .agents, icon: .agents, worksAlone: true),
        .init(tab: .permissions, icon: .permissions, worksAlone: true),
        .init(tab: .about, icon: .about, worksAlone: true)
    ]

    static let choices = window + rows.flatMap { row in
        row.screens.compactMap { screen in
            screen.settings.map { Choice(tab: $0, icon: row.icon, home: screen.part, aliases: screen.aliases) }
        }
    }
    private static let settings = Dictionary(uniqueKeysWithValues: choices.map { ($0.tab, $0) })
    static let links = Dictionary(uniqueKeysWithValues: choices.flatMap { choice in
        ([choice.tab.rawValue] + choice.aliases).map { ($0, choice.tab) }
    })

    static func page(_ page: DashPage) -> Self { pages[page]! }
    static func destination(_ part: DashPart) -> Destination { parts[part]! }
    static func choice(_ tab: SettingsTab) -> Choice { settings[tab]! }
    var shortcut: String { Self.shortcuts[page]! }
    var tabs: [DashPart] { Self.tabs[page]! }
}
