import Foundation
import HelperCore

/// The words of the set-up's pages, page by page. Written by Neon.
enum SetupSay {
    private static func mac(_ t: String) -> String { SettingsWords.mac(t, max: 30) }
    // Hello, and the installation
    static let hello = say("Setup.hello.sentence"), install = say("Setup.hello.install"), agent = say("Setup.hello.agent"), installing = say("Setup.installing")
    // One switch in macOS
    static let switchTitle = say("Setup.turnOn.title"), switchSentence = say("Setup.turnOn.sentence"), switchWaits = say("Setup.turnOn.waiting"), switchOpen = say("Panel.openLoginItems")
    // The other Macs
    static let macs = say("Setup.macs.ask"), macsTicked = say("Setup.macs.ticked"), macsNeed = say("Setup.macs.need"), macsNone = say("Setup.macs.none"), macsFound = say("Setup.macs.found"), macsFind = say("Setup.macs.find"), macsBusy = say("Setup.macs.busy")
    static func installOn(_ n: Int) -> String { say("Setup.macs.install", n) }
    static let netTitle = say("Setup.net.title"), netSentence = say("Setup.net.sentence")
    static let noneTitle = say("Setup.none.title"), noneSentence = say("Setup.none.sentence"), again = say("Setup.none.again"), noneField = say("Setup.none.field")
    // Where the copies go
    static let copies = say("Setup.copies.title"), together = say("Setup.copies.together"), eachSays = say("Setup.copies.each.says"), hereSays = say("Setup.copies.here.says"), away = say("Setup.copies.away")
    static func togetherSays(_ n: Int, _ place: String) -> String { say("Setup.copies.together.says", n, place) }
    static func driveSays(_ place: String) -> String { say("Setup.copies.drive.says", place) }
    static let notYet = say("Setup.copies.notYet"), saveEach = say("Setup.copies.save.each"), saveHere = say("Setup.copies.save.here")
    static func save(_ place: String) -> String { say("Setup.copies.save", place) }
    static func often(_ h: Int) -> String { h == 1 ? say("Settings.every.everyHour") : SetupWord.often(h) }
    static let pick = say("Setup.pick.title"), pickSentence = say("Setup.pick.sentence"), pickNetwork = say("Setup.pick.network"), pickPlugged = say("Setup.pick.plugged"), pickHere = say("Setup.pick.here"), pickFolder = say("Setup.pick.folder"), pickConnect = say("Setup.pick.connect")
    static let gone = say("Setup.gone.title"), goneSentence = say("Setup.gone.sentence")
    static let drive = say("Setup.drive.title"), driveSentence = say("Setup.drive.sentence"), refused = say("Setup.drive.off.title"), refusedSentence = say("Setup.drive.off.sentence"), openSettings = say("Settings.openSettingsButton"), refusedPlace = say("Setup.drive.off.place")
    // What agents may do
    static let agents = say("Setup.agents.title")
    static func may(_ l: AgentAccess, _ else_: String) -> String { switch l { case .read: say("Setup.agents.read"); case .tasks: say("Setup.agents.tasks"); case .manage: say("Setup.agents.manage"); default: else_ } }
    // The last page and the end
    static let last = say("Setup.last.title"), lastSentence = say("Setup.last.sentence"), alerts = say("Settings.notifications"), alertsNote = say("Setup.last.alerts"), login = say("Setup.last.login"), loginNote = say("Setup.last.login.note")
    static let saving = say("Setup.end.saving"), notSaving = say("Setup.end.off"), inTheBar = say("Setup.end.where")
    // Another Mac asks this one
    static let far = say("Setup.asked.title"), farYes = say("Setup.asked.yes"), farNo = say("Setup.asked.no")
    static func farSentence(_ place: String) -> String { say("Setup.asked.sentence", place) }
    // An agent does it
    static let agentHow = say("Setup.agent.how")
}
