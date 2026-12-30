import Foundation
import HelperCore

extension SettingsWords {
    static let awakeNow = say("Settings.awakeNow"), canSleep = say("Settings.canSleep"), awakeUnknown = say("Settings.awakeUnknown"), screenMayTurnOff = say("Settings.screenMayTurnOff")
    static let automatic = say("Settings.automatic"), automaticDetail = say("Settings.automaticDetail"), always = say("Settings.always")
    static let until = say("Settings.until"), untilChoose = say("Settings.untilChoose"), untilDetail = say("Settings.untilDetail")
    static let offDetail = say("Settings.offDetail", app)
    /// Not ours to end, so it is one quiet line under the card.
    static func otherApps(_ names: [String]) -> String? { names.isEmpty ? nil : say("Settings.otherApps", list(names.prefix(6).map { HelperCore.Text.safe($0, max: 30) })) }
    static let requests = say("Settings.requests"), noRequests = say("Settings.noRequests"), endRequest = say("Settings.endRequest")

    static let keepAwakeFor = say("Settings.keepAwakeFor"), endTimer = say("Settings.endTimer"), start = say("Awake.session"), untilIEnd = say("Settings.untilIEnd")
    static func whileThere(_ name: String) -> String { say("Settings.whileThere", quote(name, max: 30)) }
    static let reasons = say("Settings.reasons"), pausedReasons = say("Settings.pausedReasons"), noReasons = say("Settings.noReasons", app), end = say("Settings.end"), pause = say("Settings.pause"), resume = say("Settings.resume"), halfHour = say("Settings.halfHour"), onlyThatApp = say("Settings.onlyThatApp")
    static let rules = say("Settings.rules"), rulesNote = say("Settings.rulesNote"), noRules = say("Settings.noRules"), addRule = say("Settings.addRule"), newRule = say("Settings.newRule"), ruleName = say("Settings.ruleName"), ruleNamePrompt = say("Settings.ruleNamePrompt")
    static let ruleWhen = say("Settings.ruleWhen"), ruleDisplay = say("Settings.ruleDisplay"), saveRule = say("Settings.saveRule"), pauseRules = say("Settings.pauseRules"), resumeRules = say("Settings.resumeRules"), noConditions = say("Settings.noConditions")
    static let limits = say("Settings.limits")
    static let displayToo = say("Settings.displayToo"), lowPower = say("Settings.lowPower"), tellMe = say("Settings.tellMe"), oneClick = say("Settings.oneClick"), stopBattery = say("Settings.stopBattery")
    static let drivesAwake = say("Settings.drivesAwake"), drivesAwakeDetail = say("Settings.drivesAwakeDetail")
    static func macAsks(_ what: String) -> String? { switch what { case "location": say("Settings.macAsks.location"); case "bluetooth": say("Settings.macAsks.bluetooth"); default: nil } }
    static func state(_ s: String) -> String? { switch s { case "paused": say("Settings.state.paused"); case "waiting": say("Settings.state.waiting"); case "limited": say("Settings.state.limited"); case "unconfirmed": say("Settings.state.unconfirmed"); case "unknown": say("Settings.state.unknown"); case "off": say("Settings.state.off"); default: nil } }
    static func kind(_ k: String) -> String { switch k { case "agent": say("Settings.kind.agent"); case "app": say("Settings.kind.app"); case "job": say("Settings.kind.job"); case "drive": say("Settings.kind.drive"); case "screen": say("Settings.kind.screen"); case "network": say("Settings.kind.network"); case "vpn": say("Settings.kind.vpn"); case "power": say("Settings.kind.power"); case "audio": say("Settings.kind.audio"); case "usb": say("Settings.kind.usb"); case "bluetooth": say("Settings.kind.bluetooth"); case "processor": say("Settings.kind.processor"); case "idle": say("Settings.kind.idle"); default: more } }
}
