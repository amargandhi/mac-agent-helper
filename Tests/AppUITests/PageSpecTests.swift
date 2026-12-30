import Foundation
import Testing
import HelperCore
@testable import AppUI

/// The enums and tab titles from b02ccda6, kept together so they call only their old switches.
private enum BeforePageSpec {
/// The five pages in the sidebar, in the owner's order. Command-1 to Command-5.
enum DashPage: String, CaseIterable, Identifiable { case overview, history, reviews, macs, accounts, vpn, awake, speed, stats, connections
    /// The sidebar's first group is about the agents and what they use. The second is everything else the app does, also while it is off.
    static let main: [DashPage] = [.overview, .history, .reviews, .macs, .accounts], extras: [DashPage] = VPNFileKind.shown ? [.vpn, .awake, .speed, .stats, .connections] : [.awake, .speed, .stats, .connections]
    var id: String { rawValue }
    var title: String { switch self { case .overview: DashWords.overview; case .history: DashWords.history; case .reviews: DashWords.reviews; case .macs: DashWords.macs; case .accounts: PanelWords.accounts; default: settings!.title } }
    var icon: Part { switch self { case .overview: .overview; case .history: .history; case .reviews: .reviews; case .macs: .macs; case .accounts: .accounts; default: settings!.part } }
    /// The choices that are the whole page. The other pages have theirs one step deeper: `door`.
    var settings: SettingsTab? { home.settings }
    /// The choices about this page, opened from its toolbar and left with Back.
    var door: DashPart? { switch self { case .history: .historySettings; case .macs: .macSettings; case .accounts: .providerSettings; default: nil } }
    /// Where the sidebar leads.
    var home: DashPart { switch self { case .overview: .now; case .history: .chats; case .reviews: .look; case .macs: .compare; case .accounts: .limits; case .vpn: .vpn; case .awake: .awake; case .speed: .speed; case .stats: .stats; case .connections: .connections } }
    /// The views of one page, side by side in a switch at its top. A part that is not here is opened from its page and left with Back.
    var tabs: [DashPart] { switch self { case .reviews: [.look, .findings, .stopped, .changed]; case .accounts: [.limits, .tokens]; default: [] } }
}
/// What is on screen. Every part belongs to one page, so the page follows from it.
enum DashPart: String, CaseIterable, Identifiable { case now, activity, chats, saved, look, findings, stopped, changed, compare, limits, tokens, vpn, awake, speed, stats, connections, historySettings = "history-settings", macSettings = "macs-settings", providerSettings = "accounts-settings"
    var id: String { rawValue }
    var page: DashPage { switch self { case .now, .activity: .overview; case .chats, .saved, .historySettings: .history; case .look, .findings, .stopped, .changed: .reviews; case .compare, .macSettings: .macs; case .limits, .tokens, .providerSettings: .accounts; case .vpn: .vpn; case .awake: .awake; case .speed: .speed; case .stats: .stats; case .connections: .connections } }
    var title: String { switch self { case .now: DashWords.overview; case .activity: DashWords.allActivity; case .chats: DashWords.history; case .saved: DashWords.savedChats; case .look: LookWords.title; case .findings: DashWords.savedReviews; case .stopped: DashWords.blockedTitle; case .changed: DashWords.changedTitle; case .compare: DashWords.macs; case .limits: DashWords.limits; case .tokens: DashWords.tokens; case .historySettings: DashWords.historySettings; case .macSettings: DashWords.macSettings; case .providerSettings: DashWords.providerSettings; case .vpn, .awake, .speed, .stats, .connections: page.title } }
    /// The page of choices that stands here. Settings has none of these.
    var settings: SettingsTab? { SettingsTab.allCases.first { $0.home == self } }
    /// Lists have the whole window. The bar over a page is as wide as the page.
    @MainActor var widest: CGFloat { [.stopped, .changed].contains(self) ? .infinity : DashLook.widest }
    /// The window is called after its page, except in a part that is opened from it.
    var windowTitle: String { page.home == self || page.tabs.contains(self) ? page.title : title }
}
/// A page of choices. Those about the app itself are the tabs of the small Settings window. The others stand in the main window, on the page they are about.
enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
    case general, menubar, colours, notifications, about, permissions, accounts, agents, history = "storage", macs, connections, awake, vpn, speed, stats
    var id: String { rawValue }
    /// In the order of the window's tabs. What an agent may do and what macOS lets the app do stand beside each other.
    static let window: [SettingsTab] = [.general, .menubar, .colours, .notifications, .agents, .permissions, .about]
    /// Where it is in the main window. nil: it is a tab of Settings.
    var home: DashPart? {
        switch self {
        case .general, .menubar, .colours, .notifications, .agents, .permissions, .about: nil
        case .history: .historySettings
        case .accounts: .providerSettings
        case .macs: .macSettings
        case .vpn: .vpn
        case .awake: .awake
        case .speed: .speed
        case .stats: .stats
        case .connections: .connections
        }
    }
    /// What a link says, from the panel, a notification, the set-up or `MacAgentHelper`. Links keep the names they had when all of these were tabs of one window.
    static func named(_ link: String) -> SettingsTab? { link == "backups" ? .history : [AppFind.iCloud, AppFind.tailscale].contains(link) ? .connections : SettingsTab(rawValue: link) }
    /// Names the pictures still use for pages that were joined to another.
    static let storage = SettingsTab.history, setup = SettingsTab.general
    /// What macOS and the files on this Mac hold can be changed without the helper.
    var worksAlone: Bool { self == .agents || self == .permissions || self == .general || self == .about }
    var title: String { SettingsWords.tab(self) }
    var part: Part {
        switch self {
        case .general: .general
        case .menubar: .menuBar
        case .colours: .colours
        case .notifications: .notifications
        case .about: .about
        case .permissions: .permissions
        case .accounts: .accounts
        case .agents: .agents
        case .history: .history
        case .macs: .macs
        case .connections: .connections
        case .awake: .awake
        case .vpn: .vpn
        case .speed: .speed
        case .stats: .stats
        }
    }
}

enum SettingsWords {
    static func tab(_ t: SettingsTab) -> String {
        switch t {
        case .general: say("Settings.tab.general")
        case .menubar: say("Settings.tab.menubar")
        case .colours: W.t("colours.name")
        case .permissions: say("Settings.tab.permissions")
        case .accounts: say("Settings.tab.accounts")
        case .agents: say("Settings.tab.agents")
        case .history: say("Settings.tab.history")
        case .macs: say("Settings.tab.macs")
        case .connections: ConnectWords.tab
        case .awake: say("Settings.tab.awake")
        case .vpn: say("Settings.tab.vpn")
        case .speed: say("Settings.tab.speed")
        case .notifications: AppUI.SettingsWords.notifications
        case .about: say("Settings.tab.about")
        case .stats: say("Settings.tab.stats")
        }
    }
}
}

struct PageSpecTests {
    private func once<Value: Hashable>(_ rows: [Value], _ cases: [Value]) -> Bool {
        rows.count == cases.count && Set(rows) == Set(cases)
    }

    private func complete(_ pages: [PageSpec], _ window: [PageSpec.Choice]) -> Bool {
        let parts = pages.flatMap(\.screens)
        let tabs = window.map(\.tab) + parts.compactMap(\.settings)
        return once(pages.map(\.page), DashPage.allCases)
            && once(parts.map(\.part), DashPart.allCases)
            && once(tabs, SettingsTab.allCases)
    }

    @Test func oneRowForEachCase() throws {
        let pages = PageSpec.rows
        let window = PageSpec.window
        #expect(complete(pages, window))
        #expect(!complete(Array(pages.dropLast()), window))
        #expect(!complete(pages, Array(window.dropLast())))
        var missingPart = pages
        let index = try #require(pages.firstIndex { !$0.more.isEmpty })
        missingPart[index].more.removeLast()
        #expect(!complete(missingPart, window))
        let first = try #require(pages.first)
        #expect(!complete(pages + [first], window))
    }

    @Test func watchStandsBesideOverview() {
        #expect(DashPage.overview.tabs == [.now, .watch])
        #expect(DashPage.overview.home == .now)
        #expect(DashPart.watch.windowTitle == DashPage.overview.title)
    }

    /// The app chooses its language once per process. Leave the test runner's language alone.
    @Test(arguments: Language.all)
    func matchesTheOldSwitches(_ code: String) async {
        await #expect(processExitsWith: .success) { [code] in
            try await PageSpecTests.compare(code)
        }
    }

    @MainActor private static func compare(_ code: String) throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try #require(setenv("AGENTHELPER_HOME", home.path, 1) == 0)
        try #require(setenv("AGENTHELPER_LANGUAGE", code, 1) == 0)
        try #require(Language.current.code == code)
        try pages()
        try parts()
        try settings()
    }

    private static func pages() throws {
        typealias Original = BeforePageSpec.DashPage
        // A page that came later has nothing to be compared with, and may move the numbers after it.
        let known = Set(Original.allCases.map(\.id))
        func original(_ pages: [DashPage]) -> [String] { pages.map(\.id).filter(known.contains) }
        #expect(original(DashPage.allCases) == Original.allCases.map(\.id))
        #expect(original(DashPage.main) == Original.main.map(\.id))
        #expect(original(DashPage.extras) == Original.extras.map(\.id))
        #expect(DashPage.allCases.map(\.shortcut) == Array("1234567890".prefix(DashPage.allCases.count)).map { String($0) })
        for old in Original.allCases {
            let page = try #require(DashPage(rawValue: old.id))
            #expect(page.title == old.title)
            #expect(page.icon == old.icon)
            #expect(page.settings?.id == old.settings?.id)
            #expect(page.door?.id == old.door?.id)
            #expect(page.home.id == old.home.id)
            // A tab that came later has nothing to be compared with. A page has tabs only when there are two.
            let tabs = page.tabs.map(\.id).filter { BeforePageSpec.DashPart(rawValue: $0) != nil }
            #expect((tabs.count > 1 ? tabs : []) == old.tabs.map(\.id))
        }
    }

    @MainActor private static func parts() throws {
        typealias Original = BeforePageSpec.DashPart
        #expect(DashPart.allCases.map(\.id).filter { Original(rawValue: $0) != nil } == Original.allCases.map(\.id))
        for old in Original.allCases {
            let part = try #require(DashPart(rawValue: old.id))
            #expect(part.page.id == old.page.id)
            #expect(part.title == old.title)
            #expect(part.windowTitle == old.windowTitle)
            #expect(part.widest == old.widest)
            #expect(part.settings?.id == old.settings?.id)
        }
    }

    @MainActor private static func settings() throws {
        typealias Original = BeforePageSpec.SettingsTab
        #expect(SettingsTab.allCases.map(\.id).filter { Original(rawValue: $0) != nil } == Original.allCases.map(\.id))
        #expect(SettingsTab.window.map(\.id) == Original.window.map(\.id))
        #expect(SettingsTab.storage.id == Original.storage.id)
        #expect(SettingsTab.setup.id == Original.setup.id)
        for old in Original.allCases {
            let tab = try #require(SettingsTab(rawValue: old.id))
            #expect(tab.title == old.title)
            #expect(tab.part == old.part)
            #expect(tab.home?.id == old.home?.id)
            #expect(tab.worksAlone == old.worksAlone)
        }
        #expect(Set(PageSpec.links.keys) == Set(AppRoots.links))
        for word in Original.allCases.map(\.id) + ["backups", "icloud", "tailscale"] + ["", "history", "setup", "unknown"] {
            let old = Original.named(word)
            let tab = SettingsTab.named(word)
            #expect(tab?.id == old?.id)
            #expect(tab?.home?.id == old?.home?.id)
            #expect(tab?.home?.page.id == old?.home?.page.id)
        }
    }
}
