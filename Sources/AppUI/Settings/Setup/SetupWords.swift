import Foundation
import HelperCore

extension SettingsWords {
    // What the first screen says, in the order of what the app is for: history, then the Macs, then the accounts.
    static func found(_ c: ChatsFound) -> String { c.oldest.map { say("Settings.found.oldest", c.count, day($0)) } ?? DashWords.chats(c.count) }
    static func foundOn(_ mac: String, _ c: ChatsFound) -> String { Beside.label(self.mac(mac, max: 24), found(c)) }
    /// With the year only when it is another one.
    static func day(_ d: Date, now: Date = Date()) -> String { Figures.day(d, now: now) }
    static let otherMacs = say("Settings.otherMacs"), noneReplied = say("Settings.noneReplied")
    static let back = say("Settings.back"), next = say("Settings.next"), finish = say("Settings.finish"), done = say("Settings.done"), later = say("Settings.later")
    static let checkingFree = say("Settings.checkingFree"), spaceUnknown = say("Settings.spaceUnknown")
    static let cantLoadSetup = say("Settings.cantLoadSetup"), reloadChoices = say("Settings.reloadChoices"), oldHelper = say("Settings.oldHelper"), resumeSetUp = say("Settings.resumeSetUp")
    static func limitUsed(_ a: PanelPicture.Account) -> String { a.isOld ? a.line : join(a.tightest?.title, a.tightest.map { PanelWords.used($0.percent) }) }
    static let noHelperReply = say("Settings.noHelperReply")
    static func agentInstall(_ app: String) -> String { say("Settings.agentInstall", app) }
    static func ask(_ s: SetupStep) -> String {
        switch s { case .macs: SetupWord.macsTitle; case .history: SetupWord.chatsTitle; case .access: say("Settings.ask.access") }
    }
    static func why(_ s: SetupStep) -> String {
        switch s {
        case .macs: SetupWord.macsWhy
        case .history: SetupWord.chatsWhy
        case .access: say("Settings.why.access")
        }
    }
    static func short(_ s: SetupStep) -> String { switch s { case .macs: say("Settings.short.macs"); case .history: say("Settings.short.history"); case .access: say("Settings.short.access") } }
    static let onlyThisMac = say("Settings.onlyThisMac")
    static let noExtraCopies = say("Settings.noExtraCopies"), moreOptions = say("Settings.moreOptions"), openHistory = say("Settings.openHistory")
    static let savingSetup = say("Settings.savingSetup"), setupSaved = say("Settings.setupSaved"), setupPartly = say("Settings.setupPartly"), inSettings = say("Settings.inSettings")
    static let almostDone = say("Settings.almostDone"), changeUnconfirmed = say("Settings.changeUnconfirmed"), checkRequest = say("Settings.checkRequest")
    static let changedElsewhere = say("Settings.changedElsewhere")

    // MARK: The agent does it
    static let pasteHere = say("Settings.pasteHere")
    static let agentPrompt = say("Settings.agentPrompt")
    static let waitingAgent = say("Settings.waitingAgent"), agentDone = say("Settings.agentDone"), agentStopped = say("Settings.agentStopped"), agentStoppedDetail = say("Settings.agentStoppedDetail")
    static func agentWaits(_ who: String) -> String { say("Settings.agentWaits", who) }
    static func agentAt(_ who: String) -> String { say("Settings.agentAt", who) }
    static func agent(_ id: String) -> String { Provider(rawValue: id)?.title ?? Text.safe(id, max: 30) }
    static func asksFor(_ who: String, _ n: Int) -> String { say("Settings.asksFor", n, who) }
    /// The yes also counts on what is so already, so that is named too.
    static func note(same: [String]) -> String { same.isEmpty ? levelStays : say("Settings.note", levelStays, list(same)) }
    static func adds(_ mac: String) -> String { say("Settings.adds", mac) }
    static func removes(_ mac: String) -> String { say("Settings.removes", mac) }
    static func changes(_ a: String, _ b: String) -> String { say("Settings.changes", a, b) }
    static let applyChoices = say("Settings.applyChoices"), levelStays = say("Settings.levelStays"), nowIs = say("Settings.nowIs"), wouldBe = say("Settings.wouldBe")
    static let stopSetup = say("Settings.stopSetup"), needsYouNow = say("Settings.needsYouNow"), asIs = say("Settings.asIs")
}

/// The set-up's own words.
enum SetupWord {
    static let onlyThisMac = say("Setup.onlyThisMac")
    static func page(_ n: Int, _ of: Int) -> String { say("Connect.setup.dots", n, of) }
    private static func mac(_ t: String) -> String { SettingsWords.mac(t, max: 30) }
    // What the app is for
    static let purpose = say("Setup.purpose"), how = say("Setup.how"), howBody = say("Setup.how.body")
    // The Macs
    static let macsTitle = say("Setup.macs.title"), macsWhy = say("Setup.macs.why"), thisMac = say("Setup.macs.this"), taken = say("Setup.name.taken")
    static func going(_ m: String) -> String { say("Setup.macs.going", mac(m)) }
    static func without(_ m: [String]) -> String { say("Setup.macs.without", SettingsWords.list(m.map(mac))) }
    static func farSwitch(_ m: String) -> String { say("Setup.macs.switch", mac(m)) }
    // The chats and their place
    static let chatsTitle = say("Setup.chats.title"), chatsWhy = say("Setup.chats.why"), each = say("Setup.each"), eachNote = say("Setup.each.note"), one = say("Setup.one"), oneNote = say("Setup.one.note")
    static let copy = say("Setup.copies"), stays = say("Setup.picture.stays"), place = say("Setup.place"), small = say("Setup.place.small"), noNAS = say("Setup.place.noNAS"), unchosen = say("Setup.unchosen")
    static func spokenEach(_ macs: String) -> String { say("Setup.spoken.each", macs) }
    static func spokenOne(_ macs: String, _ place: String) -> String { say("Setup.spoken.one", macs, place) }
    static func spokenSingle(_ mac: String, _ place: String) -> String { say("Setup.spoken.single", mac, place) }
    static func folder(_ m: String) -> String { say("Setup.place.folder", mac(m)) }
    /// A folder on a drive: the drive, then the folder.
    static func inFolder(_ drive: String, _ folder: String) -> String { say("Setup.place.inFolder", drive, folder) }
    /// A place on a drive by its name, and a folder chosen on it as the drive and that folder. nil: on this Mac's own disk.
    static func name(_ s: Spot) -> String? { s.title.map { t in s.folder.map { inFolder(t, $0) } ?? t } }
    // Leaving the first set-up before Finish, and its first reading taking long
    static let leftEarlyTitle = say("Setup.leftEarly.title"), leftEarlyBody = say("Setup.leftEarly.body"), waitingHelper = say("Setup.waitingHelper")
    /// The same inside a sentence, where English begins it small.
    static func folderInside(_ m: String) -> String { let t = folder(m); return t.hasPrefix("A ") ? "a" + t.dropFirst() : t }
    static let macsHow = say("Setup.macs.how")
    static func smallOf(_ free: Int64, _ need: Int64, floor: Int64 = 0) -> String {
        let free = Figures.bytes(free), need = Figures.bytes(need)
        if floor > 0 {
            let minimum = Figures.bytes(floor)
            return Language.current.text("Setup.place.smallWithMinimum", [free, minimum, need])
                ?? SettingsWords.join(say("Setup.place.smallOf", free, need), say("Settings.noRoom", minimum))
        }
        return say("Setup.place.smallOf", free, need)
    }
    /// For VoiceOver: whose place this menu changes.
    static func pick(_ m: String) -> String { say("Setup.places.pick", mac(m)) }
    static func only(_ m: String) -> String { say("Setup.place.only", mac(m)) }
    static func unreached(_ m: [String], _ place: String) -> String { say(m.count == 1 ? "Setup.place.unreached" : "Setup.place.unreached.several", SettingsWords.list(m.map(mac)), place) }
    static func unreachedLast(_ m: [String], _ place: String) -> String { say(m.count == 1 ? "Setup.unreached.last" : "Setup.unreached.last.several", SettingsWords.list(m.map(mac)), place) }
    static func unread(_ m: String) -> String { say("Setup.place.unread", mac(m)) }
    static func othersAsk(_ m: [String]) -> String { say("Setup.others.ask", m.count, SettingsWords.list(m.map(mac))) }
    // How often
    static let every = say("Setup.every"), everyAway = say("Setup.every.away"), everyAsked = say("Setup.every.asked")
    static func often(_ h: Int) -> String { h == 24 ? say("Setup.every.day") : SettingsWords.every(hours: h) }
    // What happens now
    static func finishNow(_ place: String, _ next: String) -> String { say("Setup.finish.now", place, next) }
    static func finishAsked(_ place: String) -> String { say("Setup.finish.asked", place) }
    static let finishNone = say("Setup.finish.none")
    static func farAsks(_ m: String) -> String { say("Setup.far.asks", mac(m)) }
    static func farFailed(_ m: String) -> String { say("Setup.far.failed", mac(m)) }
    // What macOS leaves to the person
    static let switchPlace = say("Setup.switch.place"), leftTitle = say("Setup.left.title"), leftSwitch = say("Setup.left.switch"), leftSwitchHow = say("Setup.left.switch.how"), leftAlerts = say("Setup.left.alerts"), leftAlertsHow = say("Setup.left.alerts.how"), leftAllow = say("Setup.left.allow"), leftDone = say("Setup.left.done")
    static let offTitle = say("Setup.off.title"), offNote = say("Setup.off.note")
    static func unnamedAsks(_ n: Int) -> String { say("Setup.asked.unnamed", n) }
}
