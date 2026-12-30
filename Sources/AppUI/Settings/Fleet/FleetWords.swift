import Foundation
import HelperCore

enum FleetWords {
    static let different = say("Settings.fleet.different"), unknown = say("Charts.row.unknown")
    static let older = say("Connect.mail.mac.older"), asleep = say("Settings.fleet.asleep")
    static let unchanged = say("Settings.fleet.unchanged"), drives = say("Settings.fleet.drives")
    static let reasons = say("Settings.fleet.reasons")
    static let file = say("Settings.fleet.file"), here = say("Settings.fleet.here"), permission = say("Settings.fleet.permission")
    static let stop = say("Field.vpn.if_down.stop"), direct = say("Field.vpn.if_down.direct")
    static let block = say("Settings.fleet.block"), how = say("Settings.vpn.file.how"), steps = say("Settings.vpn.file.steps")
    static func state(_ s: FleetMac.State) -> String? {
        switch s { case .ready: nil; case .asleep: asleep; case .away: SettingsWords.noReply; case .older: older }
    }
    static func result(_ r: FleetOutcome.Mac) -> String {
        switch r.result {
        case .done: SettingsWords.done
        case .asleep: asleep
        case .away: SettingsWords.noReply
        case .older: older
        case .refused: say("Settings.fleet.refused")
        case .needsFile: file
        case .needsSetup: PanelWords.notSetUp
        case .keepsFile: say("Settings.fleet.keepsFile")
        case .itself: say("Settings.fleet.itself")
        case .noBattery: say("Settings.fleet.noBattery")
        case .notInstalled: SettingsWords.notInstalled
        case .unconfirmed: say("Settings.fleet.unconfirmed")
        case .failed: r.text.isEmpty ? PanelWords.failed : HelperCore.Text.safe(r.text, max: 200)
        }
    }
}
