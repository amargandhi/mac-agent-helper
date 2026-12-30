import Foundation
import HelperCore

extension SettingsWords {
    static let permissions = say("Settings.permissions"), permissionsNote = say("Settings.permissionsNote")
    static let openSettingsButton = say("Settings.openSettingsButton"), notCheckedYet = say("Settings.notCheckedYet"), notAsked = say("Settings.notAsked"), lastWorked = say("Settings.lastWorked"), refused = say("Settings.refused"), allowed = say("Settings.allowed"), approval = say("Settings.approval"), replying = say("Settings.replying")
    static func worked(_ t: String) -> String { "\(lastWorked) \(t)" }
    static let permFiles = say("Settings.permFiles"), permSystem = say("Settings.permSystem"), permMacs = say("Settings.permMacs")
    static let networkVolumes = say("Settings.networkVolumes"), networkVolumesWhat = say("Settings.networkVolumesWhat")
    static let removableVolumes = say("Settings.removableVolumes"), removableVolumesWhat = say("Settings.removableVolumesWhat")
    static let localNetwork = say("Settings.localNetwork"), localNetworkWhat = say("Settings.localNetworkWhat")
    static let background = say("Settings.background"), backgroundWhat = say("Settings.backgroundWhat")
    static let alertsWhat = say("Settings.alertsWhat")
    static let remoteLogin = say("Settings.remoteLogin"), remoteLoginWhat = say("Settings.remoteLoginWhat")
    static let desktopProxy = say("Settings.desktopProxy"), desktopProxyWhat = say("Settings.desktopProxyWhat")
    static let devTools = say("Settings.devTools"), devToolsWhat = say("Settings.devToolsWhat")
    static let notInstalled = say("Settings.notInstalled")
    static let fullDisk = say("Settings.fullDisk"), fullDiskWhat = say("Settings.fullDiskWhat"), accessUnknown = say("Settings.accessUnknown"), checkingHelper = say("Settings.checkingHelper")
    static let notNeeded = say("Settings.notNeeded"), notNeededWhat = say("Settings.notNeededWhat")
}
/// One thing macOS guards, what it is for, and what is known about it. Nothing here asks macOS anything that could show a prompt:
/// files and the network are judged only by what last worked.
struct PermissionRow: Identifiable, Equatable {
    enum Group: String, CaseIterable { case system, files, macs }
    enum Fix: Equatable { case pane(String), login, askAlerts, fullDisk }
    var id: String, group: Group, title: String, what: String, symbol: String, state: String, level: PanelPicture.Level, fix: Fix?

    static func rows(me: MacSnapshot?, isDown: Bool, isChecking: Bool = false, login: SystemSettings.Login, helperBlocked: Bool = false, alerts: SystemSettings.Alerts, roots: [StorageRoot], peers: [PeerSpec]) -> [PermissionRow] {
        typealias W = SettingsWords
        let privacy = "com.apple.preference.security?Privacy_"
        /// The only thing with its own time that proves files were written there: a finished backup, when its name fits one folder alone.
        func proof(_ k: StorageRoot.Kind) -> Date? {
            guard let me, me.backup?.health == .ok else { return nil }
            let named = roots.filter { $0.title == me.backup?.destination }; return named.count == 1 && named[0].kind == k ? me.backup?.lastFinished : nil
        }
        func volume(_ id: String, _ k: StorageRoot.Kind, _ title: String, _ what: String, _ symbol: String) -> PermissionRow {
            let p = proof(k); return .init(id: id, group: .files, title: title, what: what, symbol: symbol, state: p.map { W.worked(When.at($0)) } ?? W.notCheckedYet, level: p == nil ? .old : .calm, fix: .pane(privacy + "FilesAndFolders"))
        }
        let near = me?.sync?.perPeer.filter { $0.reachable && $0.route?.lowercased().hasSuffix(".local") == true }.compactMap(\.lastSynced).max(), tools = me?.can?.first { $0.topic == "xcode" }
        var out: [PermissionRow] = [
            .init(id: "background", group: .system, title: W.background, what: W.backgroundWhat, symbol: "gearshape.2", state: isChecking ? W.checkingHelper : !isDown ? W.replying : helperBlocked ? W.approval : W.noReply, level: isDown ? .critical : .calm, fix: .login),
            .init(id: "login", group: .system, title: W.openAtLogin, what: W.openAtLoginDetail, symbol: "menubar.arrow.up.rectangle", state: login == .on ? W.on : login == .needsApproval ? W.approval : login == .off ? W.off : W.unknown, level: login == .needsApproval ? .fast : login == .on ? .calm : .old, fix: .login),
            .init(id: "alerts", group: .system, title: W.notifications, what: W.alertsWhat, symbol: alerts == .off ? "bell.slash" : Part.notifications.name, state: alerts == .on ? W.on : alerts == .off ? W.off : alerts == .notAsked ? W.notAsked : W.unknown, level: alerts == .off ? .fast : alerts == .on ? .calm : .old, fix: alerts == .notAsked ? .askAlerts : .pane("com.apple.Notifications-Settings.extension")),
            volume("network", .network, W.networkVolumes, W.networkVolumesWhat, Symbols.networkDrive),
            volume("removable", .external, W.removableVolumes, W.removableVolumesWhat, Symbols.externalDrive),
            .init(id: "local-network", group: .files, title: W.localNetwork, what: W.localNetworkWhat, symbol: "network", state: near.map { W.worked(When.at($0)) } ?? W.notCheckedYet, level: near == nil ? .old : .calm, fix: .pane(privacy + "LocalNetwork")),
        ]
        // Nothing here can prove it, so nothing is claimed.
        out.append(.init(id: "full-disk", group: .files, title: W.fullDisk, what: W.fullDiskWhat, symbol: "internaldrive", state: W.accessUnknown, level: .old, fix: .fullDisk))
        if let tools { out.append(.init(id: "tools", group: .system, title: W.devTools, what: W.devToolsWhat, symbol: "hammer", state: tools.answer == .yes ? W.installed : tools.answer == .no ? W.notInstalled : W.unknown, level: tools.answer == .yes ? .calm : .old, fix: nil)) }
        if let p = me?.proxy, p.covers.contains(where: { $0.localizedCaseInsensitiveContains("desktop") }) { out.append(.init(id: "proxies", group: .system, title: W.desktopProxy, what: W.desktopProxyWhat, symbol: "server.rack", state: p.state == .on ? W.on : W.off, level: p.state == .on ? .calm : .old, fix: .pane("com.apple.Network-Settings.extension"))) }
        for p in peers {
            let s = me?.sync?.perPeer.first { $0.id == p.id }
            out.append(.init(id: "ssh/" + p.id, group: .macs, title: W.mac(p.title), what: s?.error.map { HelperCore.Text.safe($0, max: 160) } ?? s?.route.map { W.connected($0) } ?? W.remoteLogin, symbol: Symbols.otherMac,
                             state: s?.reachable == true ? s?.lastSynced.map { W.worked(When.at($0)) } ?? W.replying : s == nil ? W.notCheckedYet : W.noReply, level: s?.reachable == true ? .calm : .old, fix: nil))
        }
        return out
    }
}
