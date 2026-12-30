import Foundation
import ServiceManagement

/// Whether macOS is holding back the background helper until the owner allows it in Login Items. The helper is a login job of its own,
/// so the menu app can be allowed while the helper is not, and starting it does not help then. Only read: nothing here asks or changes anything.
enum HelperApproval {
    static var plist: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents/com.agenthelper.helper.plist") }
    static func isNeeded() async -> Bool { let p = plist; return await SystemSettings.offPool { SMAppService.statusForLegacyPlist(at: p) == .requiresApproval } }
    static func open() { SMAppService.openSystemSettingsLoginItems() }
}
