import Foundation
import HelperCore

extension SettingsWords {
    static let copies = say("Settings.copies")
    static let backUpNow = say("Settings.backUpNow"), backingUp = say("Settings.backingUp"), backedUp = say("Settings.backedUp"), noCopies = say("Settings.noCopies"), copiesPaused = say("Settings.copiesPaused"), copiesIncomplete = say("Settings.copiesIncomplete")
    static let chooseCopies = say("Settings.chooseCopies"), noBackupYet = say("Settings.noBackupYet"), backupUnknown = say("Settings.backupUnknown"), pauseCopies = say("Settings.pauseCopies"), resumeCopies = say("Settings.resumeCopies"), copiesHeld = say("Settings.copiesHeld"), interrupted = say("Settings.interrupted")
    static let saveThemToo = say("Settings.saveThemToo"), keepAsItIs = say("Settings.keepAsItIs")
    static func gap(_ t: String) -> String { say("Settings.gap", t) }
    static func checkedCopies(_ n: Int) -> String { DashWords.files(n) }
    static func waitingCopies(_ n: Int) -> String { say("Settings.waitingCopies", n) }
    static func lastBackup(_ t: String) -> String { say("Settings.lastBackup", t) }
    static func sourceState(_ found: Int, _ saved: Int) -> String { found == 0 ? say("Settings.sourceState") : join(say("Settings.sourceState.ofChecked", saved, found), saved < found ? waitingCopies(found - saved) : nil) }
    static let chosen = say("Settings.chosen"), allChosen = say("Settings.allChosen")
    static func someChosen(_ n: Int) -> String { say("Settings.someChosen", n) }
    static let chats = say("Settings.chats"), moveTo = say("Settings.moveTo"), moveOne = say("Saved.move"), backToOriginal = say("Settings.backToOriginal")
    static let staysHere = say("Settings.staysHere")
    static func allFolders(_ size: String, _ whole: Bool) -> String { whole ? size : say("Settings.allFolders", size) }
    static let allListed = say("Settings.allListed"), notCounted = say("Settings.notCounted"), noStores = say("Settings.noStores")
    static let chooseFolder = say("Settings.chooseFolder"), chooseFolderMessage = say("Settings.chooseFolderMessage")
    static let networkRefused = say("Settings.networkRefused")
    static let driveUnavailable = say("Settings.driveUnavailable"), copyingNow = say("Settings.copyingNow"), checkingEvery = say("Settings.checkingEvery"), movingChats = say("Settings.movingChats"), movingNow = say("Settings.movingNow"), changingFolder = say("Settings.changingFolder"), canClose = say("Settings.canClose")
    static let originalKept = say("Settings.originalKept")
    static func originalsOf(_ g: String) -> String { say("Settings.originalsOf", g) }
    static let stopMoves = say("Settings.stopMoves")
    static let drives = say("Settings.drives"), watch = say("Settings.watch"), checkingDrives = say("Settings.checkingDrives"), placeFor = say("Settings.placeFor")
    static let noNetworkDrive = say("Settings.noNetworkDrive"), openNetwork = say("Settings.openNetwork")
    static let holdsCopies = say("Settings.holdsCopies")
    static func removePlace(_ t: String) -> String { say("Settings.removePlace", quote(t)) }
    static let cloudAskTitle = say("Settings.cloudAskTitle"), cloudAskButton = say("Settings.cloudAskButton")
    static func cloudAskBody(_ place: String) -> String { say("Settings.cloudAskBody", place) }
    static let removePlaceBody = say("Settings.removePlaceBody"), removePlaceButton = say("Settings.removePlaceButton"), removePlaceMenu = say("Settings.removePlaceMenu"), placeInUse = say("Settings.placeInUse")
    static func moveTitle(_ g: String, _ d: String?) -> String { d.map { say("Settings.moveTitle", g, quote($0)) } ?? say("Settings.moveTitle.returnToTheOriginal", g) }
    static func folderCount(_ n: Int) -> String { say("Settings.folderCount", n) }
    static let checkingSpace = say("Settings.checkingSpace"), toCopy = say("Settings.toCopy"), freeThere = say("Settings.freeThere"), openFiles = say("Settings.openFiles"), nothingReady = say("Settings.nothingReady")
    static let moveHow = say("Settings.moveHow")
    static let moveAway = say("Settings.moveAway")
    static func moveSome(_ n: Int, _ all: Int) -> String { n == all || n == 0 ? (say("Settings.moveSome", all)) : say("Settings.moveSome.moveOf", n, all) }
    static func queued(_ n: Int) -> String { say("Settings.queued", n) }
    static let started = say("Settings.started"), noPlan = say("Settings.noPlan")
    static func noRoom(_ keep: String) -> String { say("Settings.noRoom", keep) }
    static let noRoomFix = say("Settings.noRoomFix")

    static let whatIsKept = say("Settings.whatIsKept"), whenCopied = say("Settings.whenCopied"), howLong = say("Settings.howLong"), alsoSaved = say("Settings.alsoSaved"), nothingKept = say("Settings.nothingKept"), useNewNow = say("Settings.useNewNow"), useNewDetail = say("Settings.useNewDetail")
    static let laterNote = say("Settings.laterNote")
    static func laterThanFirst(_ first: String) -> String { say("Settings.laterThanFirst", first) }
    static func toFolder(_ t: String) -> String { say("Settings.toFolder", quote(t, max: 30)) }
    static func willDelete(_ n: Int, _ b: Int64, _ from: String) -> String { say("Settings.willDelete", n, Figures.bytes(b), from) }
    static func moved(_ n: Int, _ of: Int) -> String { say("Settings.moved", n, of) }
    static func nextCopy(_ t: String) -> String { say("Settings.nextCopy", t) }
    /// Shorter than the field's own title, because the card's heading says the rest.
    static func field(_ id: String) -> String? { switch id {
        case "history.data": say("Settings.field.data"); case "history.providers": say("Settings.field.providers"); case "history.data_claude": say("Settings.field.data_claude"); case "history.data_codex": say("Settings.field.data_codex"); case "history.data_antigravity": say("Settings.field.data_antigravity"); case "history.max_gb": say("Settings.field.max_gb"); default: nil } }
    static func example(_ id: String) -> String? { switch id { case "history.from": "02:00"; case "history.wifi": say("Settings.example.wifi"); default: nil } }
}
