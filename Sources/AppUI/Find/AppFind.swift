import Foundation
import HelperCore

/// Every place in the app a person can look for, as one plain list: the pages, their parts, the tabs of Settings and each setting.
/// It is made from the enums, so a new page or tab is in it by itself. Its usual words are in `Find.words.<name>`, and it is found by its title without them.
enum AppFind {
    static let iCloud = "icloud", tailscale = "tailscale"
    /// A part of the main window that is no page of choices goes by this and its name.
    static let inWindow = "window/"

    static func entries(_ l: Language = .current) -> [FindEntry] {
        func words(_ name: String) -> [String] { (l.text("Find.words." + name, []) ?? "").split(whereSeparator: { ",，、".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        let pages = DashPage.main + DashPage.extras
        // The pages of the sidebar, and what is opened from them.
        let parts = DashPart.allCases.filter { pages.contains($0.page) }.map { p in
            let isPage = p.page.home == p, place = DashPage.extras.contains(p.page) ? SettingsWords.extras : isPage ? "" : p.page.title
            return FindEntry(link: p.settings?.rawValue ?? inWindow + p.rawValue, title: isPage ? p.page.title : p.title, place: place, words: words(p.rawValue))
        }
        let tabs = SettingsTab.window.map { FindEntry(link: $0.rawValue, title: $0.title, place: PanelWords.settings, words: words($0.rawValue)) }
        let ways = [FindEntry(link: iCloud, title: "iCloud", place: SettingsTab.connections.title, words: words(iCloud)), FindEntry(link: tailscale, title: say("Tailscale.title"), place: SettingsTab.connections.title, words: words(tailscale)),
                    FindEntry(link: "setup", title: SettingsWords.openSetUp, place: "", words: words("setup"))]
        let fields = SetupFields.all.compactMap { f -> FindEntry? in
            guard f.inUse, let t = tab(ofField: f.id), t.home.map({ pages.contains($0.page) }) ?? true else { return nil }
            return FindEntry(link: t.rawValue, title: l.text("Field." + f.id, []) ?? f.title, place: place(of: t), isSetting: true)
        }
        // Choices of a page that are no field of set-up, by the text beside them.
        let choices = [("Settings.celebrateResets", SettingsTab.menubar), ("Settings.order", .menubar), ("Settings.tokensTotal", .accounts)].compactMap { key, t in l.text(key, []).map { FindEntry(link: t.rawValue, title: $0, place: place(of: t), isSetting: true) } }
        return ways + parts + tabs + fields + choices
    }
    private static func place(of t: SettingsTab) -> String { t.home.map { $0.page.home == $0 ? $0.page.title : $0.title } ?? PanelWords.join([PanelWords.settings, t.title]) }
    /// The page a setting stands on, by the group in its id.
    static func tab(ofField id: String) -> SettingsTab? {
        if id == "accounts.check_every_min" { return .accounts }
        switch id.prefix(while: { $0 != "." }) {
        case "history", "drives": return .history
        case "macs": return .macs
        case "accounts", "prices": return .accounts
        case "menubar": return id == "menubar.colours" ? .colours : .menubar
        case "awake": return .awake
        case "vpn": return .vpn
        case "access": return .agents
        case "notify": return SettingsTab(rawValue: "notifications") ?? .general      // a tab of its own as soon as there is one
        case "refresh", "updates": return .general
        default: return nil
        }
    }
    /// Shows it, in the window that has it.
    @MainActor static func open(_ link: String, in store: DashStore?) {
        if link.hasPrefix(inWindow) { if let p = DashPart(rawValue: String(link.dropFirst(inWindow.count))) { store?.go(p) }; return }
        if let store { store.openSettings(link) } else { SettingsLinker.opener?(link) }
    }
}
