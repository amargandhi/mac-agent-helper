import Foundation
import HelperCore

extension SettingsWords {
    static let vpnScope = say("Settings.vpnScope"), vpnNotSetUp = say("Settings.vpnNotSetUp"), vpnElsewhere = say("Settings.vpnElsewhere", app)
    static let vpnFailed = say("Settings.vpnFailed"), vpnFailedOpen = say("Settings.vpnFailedOpen")
    static let exit = say("Settings.exit"), checkExit = say("Settings.checkExit"), exitDetail = say("Settings.exitDetail"), inUse = say("Settings.inUse")
    static let coveredApps = say("Settings.coveredApps"), noCovered = say("Settings.noCovered"), allMacs = say("Settings.allMacs"), turnOn = say("Settings.turnOn"), turnOff = say("Settings.turnOff")
    static let connection = say("Settings.connection"), wireguard = say("Settings.wireguard"), socks = say("Settings.socks"), http = say("Settings.http"), anotherMac = say("Settings.anotherMac"), choose = say("Settings.choose")
    static let macAwake = say("Settings.macAwake"), chooseMac = say("Settings.chooseMac")
    static let connectionFile = say("Settings.connectionFile"), signInFile = say("Settings.signInFile"), importFile = say("Settings.importFile"), importMessage = say("Settings.importMessage")
    static let exitUnseen = say("Settings.exitUnseen")
    static func kindNotSaved(_ k: VPNKind) -> String { switch k { case .wireguard: say("Settings.kindNotSaved.wireguard"); case .ssh: say("Settings.kindNotSaved.ssh"); default: say("Settings.kindNotSaved.other") } }
    static let importLater = say("Settings.importLater"), importDetail = say("Settings.importDetail"), signInFileDetail = say("Settings.signInFileDetail"), imported = say("Settings.imported")
    static let useFile = say("Settings.useFile")
    static let importUnclear = say("Settings.importUnclear"), importAgain = say("Settings.importAgain")
    static let server = say("Settings.server"), serverExample = "proxy.example.com:1080", serverOnly = say("Settings.serverOnly"), noPassword = say("Settings.noPassword")
    static let sites = say("Settings.sites"), sitesDetail = say("Settings.sitesDetail"), addSite = say("Settings.addSite"), siteExample = "example.com", restoreList = say("Settings.restoreList"), replaceSites = say("Settings.replaceSites"), replaceSitesBody = say("Settings.replaceSitesBody"), replaceSitesButton = say("Settings.replaceSitesButton")
    static func siteCount(_ n: Int) -> String { say("Settings.siteCount", n) }
    /// By what agents on this Mac may do now.
    static func agentVPN(_ level: String?) -> String { ["read", "tasks"].contains(level) ? say("Settings.agentVPN") : say("Settings.agentVPN.agentsCanConfigureAnd") }

    static let routeBy = say("Settings.routeBy"), byApp = say("Settings.byApp"), byVendor = say("Settings.byVendor"), ifDrops = say("Settings.ifDrops"), perApp = say("Settings.perApp"), checkNow = say("Settings.checkNow"), lookupExit = say("Settings.lookupExit"), notCheckedYetExit = say("Settings.notCheckedYetExit")
    static let byAppNote = say("Settings.byAppNote"), byVendorNote = say("Settings.byVendorNote")
    static let sameAddress = say("Settings.sameAddress"), waitingConnection = say("Settings.waitingConnection"), through = say("Settings.through"), goesDirect = say("Settings.goesDirect"), isStopped = say("Settings.isStopped"), vendorsOnly = say("Settings.vendorsOnly"), leavesOut = say("Settings.leavesOut")
}
