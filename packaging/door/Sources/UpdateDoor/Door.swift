import AppKit
import Sparkle

/// What the app hears. The first word is the event, the second a plain error for the log.
/// 1: the new version is there and checked, may it go in? The app answers with update_door_go. 2: it ended without an update. 3: it goes in now.
public typealias DoorSays = @convention(c) (Int32, UnsafePointer<CChar>?) -> Void

/// Sparkle for one click. It never looks by itself, never asks to, sends nothing about this Mac, and takes only the very version our helper has downloaded and checked:
/// the same build and the same signature over the same bytes. Sparkle checks the feed's and the file's signature again; who signed the app and Apple's check are the helper's part.
@MainActor private final class Door: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static var one: Door?
    let build: String, signature: String, says: DoorSays; var go: (() -> Void)?, updater: SPUUpdater!, isGoing = false
    init(build: String, signature: String, says: @escaping DoorSays) { self.build = build; self.signature = signature; self.says = says; super.init() }
    func open() -> Bool {
        let driver = SPUStandardUserDriver(hostBundle: .main, delegate: self)
        updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        updater.userAgentString = "update-check/1"
        do { try updater.start() } catch { return false }
        updater.automaticallyChecksForUpdates = false; updater.automaticallyDownloadsUpdates = false; updater.sendsSystemProfile = false
        NSApp.activate(); updater.checkForUpdates(); return true
    }
    func updater(_ u: SPUUpdater, shouldProceedWithUpdate i: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        let its = (i.propertiesDictionary["enclosure"] as? [String: Any])?["sparkle:edSignature"] as? String
        guard i.versionString == build, its == signature else { throw NSError(domain: "UpdateDoor", code: 1, userInfo: [NSLocalizedDescriptionKey: "This is not the version that was checked."]) }
    }
    func updater(_ u: SPUUpdater, shouldPostponeRelaunchForUpdate i: SUAppcastItem, untilInvokingBlock go: @escaping () -> Void) -> Bool { self.go = go; says(1, nil); return true }
    func updater(_ u: SPUUpdater, willInstallUpdate i: SUAppcastItem) { isGoing = true; says(3, nil) }
    func updater(_ u: SPUUpdater, didFinishUpdateCycleFor c: SPUUpdateCheck, error: Error?) {
        // Later or Skip ends here too. Nothing of it stays in memory but the code itself.
        let e = error as NSError?; if let e { "\(e.domain) \(e.code)".withCString { says(2, $0) } } else { says(2, nil) }
        DispatchQueue.main.async { Door.one = nil }
    }
    func updaterShouldRelaunchApplication(_ u: SPUUpdater) -> Bool { true }
    func feedParameters(for u: SPUUpdater, sendingSystemProfile: Bool) -> [[String: String]] { [] }
    func allowedSystemProfileKeys(for u: SPUUpdater) -> [String]? { [] }
    // For an app without a Dock icon: Sparkle has nothing to remind of, because it never looks by itself.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }
}
@_cdecl("update_door_open") public func updateDoorOpen(_ build: UnsafePointer<CChar>, _ signature: UnsafePointer<CChar>, _ says: @escaping DoorSays) -> Int32 {
    let b = String(cString: build), s = String(cString: signature)
    return MainActor.assumeIsolated { if Door.one != nil { return 1 }; let d = Door(build: b, signature: s, says: says); Door.one = d; if d.open() { return 0 }; Door.one = nil; return 2 }
}
/// The app has made sure that nothing is being saved, copied or moved.
@_cdecl("update_door_go") public func updateDoorGo() { MainActor.assumeIsolated { let g = Door.one?.go; Door.one?.go = nil; g?() } }
