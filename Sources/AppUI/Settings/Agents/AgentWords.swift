import Foundation
import HelperCore

extension SettingsWords {
    static let teach = say("Settings.teach"), teachNote = say("Settings.teachNote", app)
    static func piece(_ k: AgentPiece.Kind) -> String { switch k { case .skill: say("Settings.piece.skill"); case .rulesLine: say("Settings.piece.rulesLine"); case .codexRules: say("Settings.piece.codexRules"); case .startHook: say("Settings.piece.startHook") } }
    static func pieceDetail(_ k: AgentPiece.Kind) -> String {
        switch k {
        case .skill: say("Settings.pieceDetail.skill")
        case .rulesLine: say("Settings.pieceDetail.rulesLine")
        case .codexRules: say("Settings.pieceDetail.codexRules")
        case .startHook: say("Settings.pieceDetail.startHook")
        }
    }
    static let install = say("Settings.install"), update = say("Settings.update"), undo = say("Settings.undo"), installed = say("Settings.installed"), ownWords = say("Settings.ownWords"), leftAlone = say("Settings.leftAlone"), overrideWins = say("Settings.overrideWins")
    static let oldWording = say("Settings.oldWording"), astray = say("Settings.astray")
    static let hookOld = say("Settings.hookOld")
    static let exactText = say("Settings.exactText"), trustHook = say("Settings.trustHook")
    static func destination(_ p: String) -> String { say("Settings.destination", p) }
    static func undoTitle(_ k: AgentPiece.Kind, _ t: [Provider]) -> String { say("Settings.undoTitle", piece(k), tools(t)) }
    static let undoBody = say("Settings.undoBody", app), undoButton = say("Settings.undoButton")
    static let keptCopies = say("Settings.keptCopies"), openSessions = say("Settings.openSessions")
    static let noTools = say("Settings.noTools"), checkingPieces = say("Settings.checkingPieces")
    static let agentFilesMissing = say("Settings.agentFilesMissing", app)
    static let badJSON = say("Settings.badJSON"), oddHooks = say("Settings.oddHooks")
    static func cantRead(_ file: String) -> String { say("Settings.cantRead", file) }
    static func copyDiffers(_ file: String) -> String { say("Settings.copyDiffers", file) }
    static func writeDiffers(_ file: String) -> String { say("Settings.writeDiffers", file) }
    static func fileBusy(_ file: String) -> String { say("Settings.fileBusy", file) }
    static func fileBusyKept(_ file: String) -> String { say("Settings.fileBusyKept", file) }
    static func cantWrite(_ file: String) -> String { say("Settings.cantWrite", file) }
    static func fileEdited(_ file: String) -> String { say("Settings.fileEdited", file) }
    static func lineChanged(_ file: String) -> String { say("Settings.lineChanged", file) }
    static let agentChanges = say("Settings.agentChanges"), noChanges = say("Settings.noChanges"), undone = say("Settings.undone")
    static let tryIt = say("Settings.tryIt"), tryItQuestion = say("Settings.tryItQuestion")
}
