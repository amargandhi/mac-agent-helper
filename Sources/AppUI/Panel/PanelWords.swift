import Foundation
import HelperCore

/// Every word the panel can show, in one place, following the project’s own notes and REWRITES.md.
/// The ones those files do not cover are listed in the project’s own notes.
enum PanelWords {
    /// For a name inside a sentence of ours, and for words that somebody else wrote. A name in a row, a heading or a part of its own needs no marks.
    /// Japanese has marks of its own.
    static func quote(_ s: String) -> String { Language.current.code.hasPrefix("ja") ? "「\(s)」" : "“\(s)”" }
    static func join(_ parts: [String?]) -> String { parts.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ") }

    // MARK: What needs the owner
    static let helperDown = say("Panel.helperDown"), helperBack = say("Panel.helperBack")
    static func lastUpdate(_ time: String) -> String { say("Panel.lastUpdate", time) }
    static let statusUnknown = say("Panel.statusUnknown"), noReadings = say("Panel.noReadings")
    static let startHelper = say("Panel.startHelper"), needsApproval = say("Panel.needsApproval"), openLoginItems = say("Panel.openLoginItems")
    static let unreadable = say("Panel.unreadable"), checkAgain = say("Panel.checkAgain")
    static func needsYou(_ tool: String, _ mac: String) -> String { say("Panel.needsYou", tool, mac) }
    static func openApp(_ name: String) -> String { say("Panel.openApp", name) }
    static func appNotOpened(_ name: String) -> String { say("Panel.appNotOpened", name) }
    static let showItem = say("Panel.showItem"), showLess = say("Panel.showLess"), showMore = say("Panel.showMore")
    static func reviewAll(_ n: Int) -> String { say("Panel.reviewAll", n) }
    static let clearItem = say("Panel.clearItem")
    static let snooze = say("Panel.snooze")
    static func snoozedUntil(_ t: String) -> String { say("Panel.snoozedUntil", t) }
    static let snoozed = say("Panel.snoozed"), cleared = say("Panel.cleared"), clearedBefore = say("Panel.clearedBefore"), undo = say("Panel.undo")
    static func showSnoozed(_ n: Int) -> String { say("Panel.showSnoozed", n) }
    static let hideSnoozed = say("Panel.hideSnoozed")
    /// A Mac that replies, while its list of requests could not be read.
    static let requestsUnknown = say("Panel.requestsUnknown")
    static func waitsFor(_ mac: String, _ tool: String) -> String { say("Panel.waitsFor", mac, tool) }
    static let showAgent = say("Panel.showAgent"), showMac = say("Panel.showMac")
    /// On the row of a Mac that has stopped replying.
    static func requests(_ n: Int) -> String { say("Panel.requests", n) }
    static func vpnFailed(_ mac: String) -> String { say("Panel.vpnFailed", quote(mac)) }
    static let vpnFailedDetail = say("Panel.vpnFailedDetail")
    static let vpnDirectDetail = say("Panel.vpnDirectDetail")
    static let vpnNoReport = say("Panel.vpnNoReport")
    static func lastWorked(_ t: String) -> String { say("Panel.lastWorked", t) }
    static let openVPN = say("Panel.openVPN")
    static func storageTrouble(_ mac: String) -> String { say("Panel.storageTrouble", mac) }
    static let openStorage = say("Panel.openStorage")
    /// The account is on the line under these, because a long name would push out the fact.
    static func limitUsed(_ share: String, _ period: String, left: Bool) -> String { left ? say("Panel.limitUsed.left", share, period) : say("Panel.limitUsed", share, period) }
    static let showAccount = say("Panel.showAccount")
    static func diskNearlyFull(_ mac: String, _ free: String) -> String { say("Panel.diskNearlyFull", mac, free) }
    static let freeSpace = say("Panel.freeSpace")
    static func syncFailed(_ mac: String) -> String { say("Panel.syncFailed", mac) }
    static func syncTwo(_ mac: String) -> String { say("Panel.syncTwo", mac) }
    static func backupIncomplete(_ mac: String) -> String { say("Panel.backupIncomplete", mac) }
    static func backupFailed(_ mac: String) -> String { say("Panel.backupFailed", mac) }
    static func notCopied(_ n: Int) -> String { say("Panel.notCopied", n) }
    static func notSaved(_ n: Int) -> String { say("Panel.itemsNotSaved", n) }
    static func notSaved(_ n: Int, on mac: String) -> String { say("Panel.itemsNotSaved.on", n, mac) }
    /// The fine line through a bar.
    static let evenMark = say("Panel.evenMark")
    static func seeInApp(_ app: String) -> String { say("Panel.seeInApp", app) }
    static let openBackups = say("Panel.openBackups")
    static let openWindow = MenuBarWords.openDashboard

    // MARK: Accounts
    /// What the page, the part of the panel and the settings tab are called. One sign-in is still an account.
    static let usedUp = say("Panel.usedUp"), accounts = say("Panel.accounts"), usedColumn = say("Panel.usedColumn"), leftColumn = say("Panel.leftColumn")
    static let noAccounts = say("Panel.noAccounts")
    static let signInFirst = say("Panel.signInFirst")
    static let showAccounts = say("Panel.showAccounts")
    static func used(_ percent: String) -> String { say("Panel.used", percent) }
    static func left(_ share: String) -> String { say("Panel.left", share) }
    static func resets(_ time: String) -> String { say("Panel.resets", time) }
    static func resetsIn(_ span: String) -> String { say("Panel.resetsIn", span) }
    static func resetDue(_ time: String) -> String { say("Panel.resetDue", time) }
    static func pace(_ percent: Int) -> String { say("Panel.pace", Figures.percent(Double(percent) / 100)) }
    /// "16:00–17:30", "Fri 08:00–11:00" or, with one end only, "as early as 16:00".
    /// The apps give their plans as codes, "max" or "self_serve". A name that has a capital already is left as it is.
    static func planName(_ code: String) -> String {
        guard code == code.lowercased() else { return code }
        return code.split(whereSeparator: { $0 == "_" || $0 == " " }).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
    /// Only legacy Claude family labels need a local choice. Never change
    /// the provider reading or the limits used to calculate room for work.
    static func ultraKey(_ account: AccountUsage) -> String? {
        guard account.provider == .claude, let plan = account.plan?.lowercased(),
              ["max", "claude max"].contains(plan), !account.id.isEmpty else { return nil }
        return "planLabel.ultra." + Text.shortHash(account.id)
    }
    static func accountPlan(_ account: AccountUsage, defaults: UserDefaults = .standard) -> String? {
        guard let raw = account.plan else { return nil }
        if let key = ultraKey(account), defaults.bool(forKey: key) { return "Ultra" }
        if account.provider == .claude {
            switch raw.lowercased().replacingOccurrences(of: "×", with: "x").filter({ $0.isLetter || $0.isNumber }) {
            case "max20x", "claudemax20x", "claudeultra", "ultra": return "Ultra"
            case "max5x", "claudemax5x", "claudemax": return "Max"
            default: break
            }
        }
        return planName(Text.safe(raw, max: 20))
    }
    static func plan(_ name: String) -> String { name.localizedCaseInsensitiveContains("plan") ? name : say("Panel.plan", name) }
    static func signedIn(_ macs: String) -> String { say("Panel.signedIn", macs) }
    static let expanded = say("Panel.expanded"), collapsed = say("Panel.collapsed")
    static let usageUnknown = say("Panel.usageUnknown")
    static let limitsUnknown = say("Panel.limitsUnknown")
    static let noReading = say("Panel.noReading")
    static func lastRead(_ time: String) -> String { say("Panel.lastRead", time) }
    static func signInAgain(_ macs: String) -> String { say("Panel.signInAgain", macs) }
    static func signInAgain(_ tool: String, _ macs: String) -> String { say("Panel.signInAgain.signInToAgain", tool, macs) }
    static let noSignIn = say("Panel.noSignIn"), signInUnknown = say("Panel.signInUnknown")
    static let evenPace = say("Panel.evenPace")
    static let noReadingAt = say("Panel.noReadingAt")
    static func gaps(_ n: Int) -> String { say("Panel.gaps", n) }
    /// Rounded down, so it never says more than there is, and never nothing when there is a little.
    static func percent(_ v: Double) -> String { let v = (min(100, max(0, v)) * 1e6).rounded() / 1e6; return v > 0 && v < 1 ? "<" + Figures.percent(0.01) : Figures.percent(v.rounded(.down) / 100) }

    /// The maker and the plan as one name: "Claude Max".
    static func product(_ p: Provider, _ plan: String) -> String { plan.isEmpty || plan.localizedCaseInsensitiveContains(p.title) ? plan.isEmpty ? p.title : plan : p.title + " " + plan }
    static let rename = say("Panel.rename"), nameNotKept = say("Panel.nameNotKept"), accountOptions = say("Panel.accountOptions"), macOptions = say("Panel.macOptions")

    // MARK: By Mac or by account
    static let arrange = say("Panel.arrange"), byMac = say("Panel.byMac"), byAccount = say("Panel.byAccount"), otherAccounts = say("Panel.otherAccounts")
    static func workingCount(_ n: Int) -> String { say("Panel.workingCount", n) }
    static func waitingCount(_ n: Int) -> String { say("Panel.waitingCount", n) }
    static func quietCount(_ n: Int) -> String { say("Panel.quietCount", n) }
    static let notReplying = say("Settings.noReply")
    /// Two names and how many more: "FilmCutter, Website +1".
    static func places(_ all: [String]) -> String { all.prefix(2).joined(separator: ", ") + (all.count > 2 ? " +" + Figures.number(all.count - 2) : "") }
    static func signInAgainHere(_ tool: String) -> String { say("Panel.signInAgainHere", tool) }
    static let noAccountsHere = say("Panel.noAccountsHere")

    // MARK: History
    static let history = say("Panel.history")
    static func chatsToday(_ n: Int, all: Bool) -> String? { n == 0 ? all ? say("Panel.chatsToday.none") : nil : all ? say("Panel.chatsToday", n) : say("Panel.chatsToday.atLeast", n) }
    static func saved(_ time: String) -> String { say("Panel.saved", time) }
    static func savedOn(_ n: Int, of all: Int) -> String { say("Panel.savedOn", n, all) }
    static let notSaved = say("Panel.notSaved"), notSavedYet = say("Panel.notSavedYet"), savingFailed = say("Panel.savingFailed"), someNotSaved = say("Panel.someNotSaved"), savingNow = say("Panel.savingNow"), savingPaused = say("Panel.savingPaused"), savedUnknown = say("Panel.savedUnknown"), startSaving = say("Panel.startSaving")

    // MARK: Agents
    static func working(_ n: Int) -> String { n == 0 ? say("Panel.working") : say("Panel.working.nAgentsWorking", n) }
    static let agents = say("Panel.agents"), noProject = say("Panel.noProject")
    static let waitsForAnswer = say("Panel.waitsForAnswer"), waitsForYou = say("Panel.waitsForYou")
    static let activityUnknown = say("Panel.activityUnknown")
    static func macsChecked(_ n: Int, of all: Int) -> String { say("Panel.macsChecked", n, all) }
    static func macCount(_ n: Int) -> String { say("Panel.macCount", n) }
    /// How it is being run: "Codex CLI in T3 Code", "Codex app", "Claude Code over SSH".
    static func route(_ product: String, host: String?) -> String {
        guard let host, !product.hasSuffix("app"), host != product else { return product }
        return host == "SSH" ? say("Panel.route.ssh", product) : say("Panel.route.app", product, host == "Claude" ? "Claude app" : host)
    }
    static func quiet(_ span: String) -> String { say("Panel.quiet", span) }
    static func running(_ program: String) -> String { say("Panel.running", program) }
    static func programs(_ n: Int) -> String { say("Panel.programs", n) }
    static let showFewer = say("Panel.showFewer")
    static func showAll(_ n: Int, _ what: String) -> String { what == allAccounts ? say("Panel.showAll.accounts", n) : what == allAgents ? say("Panel.showAll.agents", n) : say("Panel.showAll.macs", n) }
    static let allAccounts = "accounts", allAgents = "agents", allMacsWord = "macs"
    /// For an agent this Mac cannot open. Only one that waits has something to answer.
    static func on(_ s: PanelPicture.Agent.State, _ mac: String) -> String { let m = quote(mac); return switch s { case .waiting: say("Panel.on.waiting", m); case .quiet: say("Panel.on.quiet", m); default: say("Panel.on.working", m) } }

    // MARK: Macs
    static let macs = say("Panel.macs")
    static let roomForAnother = say("Panel.roomForAnother")
    static func noReply(_ time: String) -> String { say("Panel.noReply", time) }
    static let neverReplied = say("Panel.neverReplied")
    static func disk(_ free: String, _ minimum: String) -> String { free == minimum ? say("Panel.disk", minimum) : say("Panel.disk.freeMinimum", free, minimum) }
    static func quietAgents(_ n: Int, _ span: String) -> String { say("Panel.quietAgents", n, span) }

    // MARK: Tokens
    static let today = say("Panel.today")
    static func tokens(_ n: Int) -> String { n == 1 ? say("Panel.tokens.one") : say("Panel.tokens.more", Figures.tokens(n)) }
    /// The same words as the command's and the window's.
    static func cost(_ c: UsageCost) -> String { say(c.usd == nil ? "Panel.cost.unknown" : c.isFloor ? "Panel.cost.atLeast" : "Panel.cost", money(c)) }
    static let costNote = say("Panel.costNote")
    /// The amount alone. What is known is never rounded up to more than is known, nor down to nothing.
    static func money(_ c: UsageCost) -> String { guard let v = c.usd else { return say("Panel.money.unknown") }; return v > 0 && v < 0.01 ? "<" + Figures.dollars(0.01) : Figures.dollars(!c.isFloor ? v : v >= 10 ? v.rounded(.down) : (v * 100 + 1e-7).rounded(.down) / 100) }
    static func costWords(_ c: UsageCost) -> String { c.usd != nil && c.isFloor ? say("Panel.money.atLeast", money(c)) : money(c) }
    static let notCounted = say("Panel.notCounted")

    // MARK: Lines that can be added
    static let storage = say("Panel.storage"), reviewStorage = say("Panel.reviewStorage"), copying = say("Panel.copying"), checkingCopies = say("Panel.checkingCopies"), driveAway = say("Panel.driveAway")
    static func folders(_ n: Int) -> String { say("Panel.folders", n) }
    static let backup = say("Panel.backup"), backingUp = say("Panel.backingUp"), incomplete = say("Panel.incomplete"), noneYet = say("Panel.noneYet")
    static func last(_ time: String) -> String { say("Panel.last", time) }
    static let nothingToShow = say("Panel.nothingToShow")

    // MARK: Controls
    static let keepAwake = say("Panel.keepAwake"), endTimer = say("Panel.endTimer"), vpn = say("Panel.vpn"), sync = say("Panel.sync"), more = say("Panel.more")
    static func keepAwake(for span: String) -> String { "\(keepAwake) \(span)" }
    static let busyNow = say("Panel.busyNow")
    static let on = say("Panel.on"), off = say("Panel.off"), unknown = say("Panel.unknown"), always = say("Panel.always"), automatic = say("Panel.automatic")
    static func until(_ time: String) -> String { say("Panel.until", time) }
    static let connecting = say("Panel.connecting"), unavailable = say("Panel.unavailable"), failed = say("Panel.failed"), notSetUp = say("Panel.notSetUp")
    static let syncing = say("Panel.syncing"), notSynced = say("Panel.notSynced")
    static func conflicts(_ n: Int) -> String { say("Panel.conflicts", n) }
    static func twoVersions(_ n: Int) -> String { say("Panel.twoVersions", n) }
    static let automaticHelp = say("Panel.automaticHelp")
    static let keepAwakeFor = say("Panel.keepAwakeFor"), pauseRules = say("Panel.pauseRules"), resumeRules = say("Panel.resumeRules"), awakeSettings = say("Panel.awakeSettings"), end = say("Panel.end")
    static func hours(_ n: Int) -> String { say("Panel.hours", n) }
    static let requests = say("Panel.requests.keepingItAwake"), pausedRequests = say("Panel.pausedRequests")
    static let shortcutTaken = say("Panel.shortcutTaken")
    static func asksToChange(_ tool: String, _ n: Int) -> String { say("Panel.asksToChange", n, tool) }
    static let reviewChange = say("Panel.reviewChange")
    static let alsoAwake = say("Panel.alsoAwake")
    static func thisMac(_ name: String) -> String { say("Panel.thisMac", name) }
    static let vpnScope = say("Panel.vpnScope")
    static let macGone = say("Panel.macGone")
    static let turnOn = say("Panel.turnOn"), turnOff = say("Panel.turnOff"), allMacs = say("Panel.allMacs")
    static let vpnSettings = say("Panel.vpnSettings")
    static let syncNow = say("Panel.syncNow"), showMacs = say("Panel.showMacs")
    static func lastSynced(_ age: String) -> String { say("Panel.lastSynced", age) }
    static func notReached(_ mac: String) -> String { say("Panel.notReached", mac) }
    static let showMenu = say("Panel.showMenu"), settings = MenuBarWords.settings, customise = say("Panel.customise"), quit = MenuBarWords.quit, quitShort = SettingsWords.quitApp

    // MARK: Before the first answer, and when an action fails
    static let reading = say("Panel.reading"), checkingAccounts = say("Panel.checkingAccounts")
    static let notConfirmed = say("Panel.notConfirmed"), noRecord = say("Panel.noRecord"), notDone = say("Panel.notDone")
    static func partly(_ mac: String, _ sure: Bool, _ why: String?) -> String { join([mac, sure ? say("Panel.partly") : say("Panel.partly.notConfirmed"), why]) }
    static let helperMissing = say("Panel.helperMissing")
    static let reinstall = say("Panel.reinstall", AppName.current)
    static let helperNoStart = say("Panel.helperNoStart")
    static let helperStarting = say("Panel.helperStarting"), helperWaiting = say("Panel.helperWaiting")

    // MARK: Times and numbers
    static func weekStarted(_ a: String) -> String { say("Panel.news.reset.week", a) }
    static func hoursStarted(_ a: String) -> String { say("Panel.news.reset.hours", a) }
    static func agentsAre(_ names: String) -> String { say("Charts.more.speak", agents, names) }
    static func list(_ names: [String]) -> String { Figures.list(names) }
    static func clock(_ d: Date) -> String { Figures.clock(d) }
    static func when(_ d: Date, now: Date) -> String { Figures.when(d, now: now) }
    static func span(_ s: TimeInterval) -> String { Figures.span(max(0, s)) }
    static func age(_ s: TimeInterval) -> String { Figures.ago(s) }
    /// Short enough for the Sync control.
    static func shortAge(_ s: TimeInterval) -> String { let t = Figures.ago(s); return t.prefix(1).uppercased() + t.dropFirst() }
}
