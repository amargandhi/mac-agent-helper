import Foundation
import HelperCore

extension SettingsWords {
    static let yourMacs = say("Settings.yourMacs"), noMacs = say("Settings.noMacs"), thisMac = say("Settings.thisMac")
    static let findNearbyMacs = say("MacDiscovery.nearby"), findBySSH = say("MacDiscovery.ssh")
    static let nearbyDetail = say("MacDiscovery.detail"), setupDiscovery = say("MacDiscovery.setup")
    static let findMacs = say("Settings.findMacs"), findDetail = say("Settings.findDetail"), looking = say("Settings.looking")
    static let onNetwork = say("Settings.onNetwork"), addedByName = say("Settings.addedByName"), noNewMacs = say("Settings.noNewMacs"), noMacList = say("Settings.noMacList")
    static let addBySSH = say("Settings.addBySSH"), oneWay = say("Settings.oneWay")
    static func connected(_ route: String?) -> String { route.map { say("Settings.connected", Text.safe($0, max: 40)) } ?? say("Settings.connected.connected") }
    static let noReply = say("Settings.noReply"), notChecked = say("Settings.notChecked"), copiesOn = Beside.label(share, on), copiesOff = Beside.label(share, off)
    static let testConnection = say("Settings.testConnection")
    static func replied(_ route: String?) -> String { route.map { say("Settings.replied", Text.safe($0, max: 40)) } ?? say("Settings.replied.sshReplied") }
    static func addresses(_ all: [String]) -> String { say("Settings.addresses", all.joined(separator: ", ")) }
    static func removeMac(_ m: String) -> String { say("Settings.removeMac", quote(m)) }
    static let vpnUsesMac = say("Settings.vpnUsesMac"), openVPN = say("Settings.openVPN")
    static let removeMacBody = say("Settings.removeMacBody"), removeMacButton = say("Settings.removeMacButton"), removeMenu = say("Settings.removeMenu")
    static let name = say("Settings.name"), sshNames = say("Settings.sshNames"), sshName = say("Settings.sshName"), sshExample = say("Settings.sshExample"), tryEarlier = say("Settings.tryEarlier"), tryLater = say("Settings.tryLater"), removeName = say("Settings.removeName"), addName = say("Settings.addName")
    static let sshHelp = say("Settings.sshHelp", app)
    static let testAndAdd = say("Settings.testAndAdd"), testAndSave = say("Settings.testAndSave"), addMac = say("Settings.addMac"), editMac = say("Settings.editMac")
    static let sync = say("Settings.sync")
    static let syncNow = say("Settings.syncNow"), fullSync = say("Settings.fullSync"), checkMacs = say("Settings.checkMacs"), lastSync = say("Settings.lastSync"), noSync = say("Settings.noSync"), checkingNow = say("Settings.checkingNow")
    static func incomplete(_ n: Int) -> String { say("Settings.incomplete", n) }
    static func allCopied(_ t: String) -> String { say("Settings.allCopied", t) }
    static func lastFull(_ t: String) -> String { say("Settings.lastFull", t) }
    static let neverCopied = say("Settings.neverCopied")
    static let sharedFolder = say("Settings.sharedFolder"), chooseShared = say("Settings.chooseShared")
    static let chatsNote = say("Settings.chatsNote")
    static let share = say("Field.macs.share_chats"), sharingOff = say("Sharing.off"), sharingChoose = say("Sharing.choose"), sharingBothEnds = say("Sharing.bothEnds"), sharingWhole = say("Sharing.whole"), sharingStays = say("Sharing.stays"), sharingOlder = say("Connect.mail.mac.older")
    static func sharingStart(_ macs: Int) -> String { say("Sharing.start", macs) }
    static func sharingWaits(_ m: String) -> String { say("Sharing.waits", mac(m)) }
    static func moved(_ n: Int, _ b: Int64) -> String { n == 0 ? say("Settings.moved.noFilesCopied") : say("Settings.moved.copied", files(n), Figures.bytes(b)) }
    static func twoVersions(_ n: Int) -> String { say("Settings.twoVersions", n) }
}
