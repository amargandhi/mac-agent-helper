import Foundation
import HelperCore

/// Every word in Settings and the set-up, following the project’s own notes, REWRITES.md and the project’s own notes.
/// The ones those files do not cover are listed in the project’s own notes.
enum SettingsWords {
    static let app = AppName.current
    /// A Mac's name where it stands by itself, as a row, a heading or in a list. Inside a sentence of ours it is quoted.
    static func mac(_ s: String, max: Int = 40) -> String { Text.safe(s, max: max) }
    static func quote(_ s: String, max: Int = 60) -> String { PanelWords.quote(Text.safe(s, max: max)) }
    /// Short facts with a dot between them. After a full stop a space is enough.
    static func join(_ p: String?...) -> String { p.compactMap(\.self).filter { !$0.isEmpty }.reduce("") { $0.isEmpty ? $1 : $0 + ($0.hasSuffix(".") ? " " : $0.hasSuffix("。") ? "" : " · ") + $1 } }
    /// For a line that starts with a fact written to follow a dot.
    static func sentence(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }
    static func list(_ n: [String]) -> String { PanelWords.list(n) }
    static func tools(_ t: [Provider]) -> String { list(t.map(\.title)) }
    static func chats(_ n: Int) -> String { DashWords.chats(n) }
    static func files(_ n: Int) -> String { DashWords.files(n) }
    static func free(_ b: Int64) -> String { say("Settings.free", Figures.bytes(b)) }
    static func every(minutes n: Int) -> String { n == 1 ? say("Settings.every") : n == 60 ? say("Settings.every.everyHour") : n % 60 == 0 ? say("Settings.every.everyHours", n / 60) : say("Settings.every.everyMinutes", n) }
    static let hoursOffered = [0, 1, 2, 3, 6, 12, 24]
    static func every(hours n: Int) -> String { n == 0 ? say("Settings.every.onlyWhenAsked") : say("Settings.every.everyNHours", n) }
    static let cancel = say("Settings.cancel"), close = say("Settings.close"), add = say("Settings.add"), remove = say("Settings.remove"), more = say("Settings.more"), copy = say("Settings.copy"), copied = say("Settings.copied"), copyFailed = say("Settings.copyFailed"), save = say("Settings.save"), edit = say("Settings.edit"), tryAgain = say("Settings.tryAgain")
    static let showInFinder = say("Settings.showInFinder"), notChosen = say("Settings.notChosen"), unknown = say("Settings.unknown"), none = say("Settings.none"), running = say("Settings.running"), on = say("Settings.on"), off = say("Settings.off")
    static func more(_ name: String) -> String { say("Settings.more.moreFor", name) }

    // MARK: When the helper is silent or refuses
    static let helperDown = say("Settings.helperDown"), helperDownDetail = say("Settings.helperDownDetail")
    static let notDone = say("Settings.notDone"), cantReadSettings = say("Settings.cantReadSettings"), updateApp = say("Settings.updateApp", app)
    static let checkFirst = say("Settings.checkFirst")
    static let macListChanged = say("Settings.macListChanged")
    /// A change an agent made that has no fields to show.
    static func act(_ verb: String) -> String { switch verb { case "awake": say("Settings.act.awake"); case "vpn": say("Settings.act.vpn"); case "catalogue": say("Settings.act.catalogue"); case "peer-add", "peer-remove": say("Settings.act.peer-add"); default: sentence(verb.replacing("-", with: " ")) } }
    static func unconfirmed(_ verb: String) -> String { switch verb { case "backup": say("Settings.unconfirmed.backup"); case "sync": say("Settings.unconfirmed.sync"); case "setup-set": say("Settings.unconfirmed.setup-set"); default: say("Settings.unconfirmed.other") } }

    static func length(minutes n: Int) -> String { Figures.whole(minutes: n) }
    static let savedMark = say("Settings.savedMark"), checkedMark = say("Settings.checkedMark"), notInUse = say("Settings.notInUse"), noLimit = say("Settings.noLimit")

    // MARK: General
    static let openAtLogin = say("Settings.openAtLogin"), openAtLoginDetail = say("Settings.openAtLoginDetail")
    static let needsApproval = say("Settings.needsApproval"), openLoginItems = say("Settings.openLoginItems"), loginFailed = say("Settings.loginFailed"), loginFix = say("Settings.loginFix")
    static let notifications = say("Settings.notifications"), notificationsDetail = say("Settings.notificationsDetail")
    static let requestNotifications = say("Settings.requestNotifications"), alertsNotAsked = say("Settings.alertsNotAsked"), openNotifications = say("Settings.openNotifications")
    static let setUpAgain = say("Settings.setUpAgain"), openSetUp = say("Settings.openSetUp")
    static let dataFolder = say("Settings.dataFolder")
    static let removeApp = say("Settings.removeApp"), removeAppMenu = say("Settings.removeAppMenu"), removingApp = say("Settings.removingApp")
    static let removeAppAsk = say("Settings.removeAppAsk"), removeAppButton = say("Settings.removeAppButton"), removeAppAndSettings = say("Settings.removeAppAndSettings")
    static let removeAppBody = say("Settings.removeAppBody")
    static let appRemoved = say("Settings.appRemoved"), quitApp = say("Settings.quitApp")

    // MARK: Accounts, limits and prices
    static let noAccounts = say("Settings.noAccounts"), checkingAccounts = say("Settings.checkingAccounts"), signInFirst = say("Settings.signInFirst")
    static let folders = say("Settings.folders"), noFolders = say("Settings.noFolders"), foldersDetail = say("Settings.foldersDetail"), addFolder = say("Settings.addFolder")
    static let chooseClaudeFolder = say("Settings.chooseClaudeFolder"), useFolder = say("Settings.useFolder")
    static let usage = say("Settings.usage"), readLimits = say("Settings.readLimits")
    static let autoPricesDetail = say("Settings.autoPricesDetail")
    static func pricesChecked(_ time: String, _ changed: Int) -> String { join(say("Settings.pricesChecked", time), changed == 0 ? say("Settings.pricesChecked.noChanges") : say("Settings.pricesChecked.changed", changed)) }
    static let pricesNever = say("Settings.pricesNever")
    static func priceNow(_ s: String) -> String { say("Settings.priceNow", s) }
    static func priceNew(_ s: String) -> String { say("Settings.priceNew", s) }
    static let usePrice = say("Settings.usePrice")

    static let extras = say("Settings.extras")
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
        case .notifications: SettingsWords.notifications
        case .about: say("Settings.tab.about")
        case .stats: say("Settings.tab.stats")
        }
    }
}
