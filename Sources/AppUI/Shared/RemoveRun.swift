import Foundation
import HelperCore

/// Runs the remover inside this app. Call it only for a person's click: that click is what the helper goes by.
public enum RemoveRun {
    public struct Result: Sendable, Equatable { public var removed: Bool, lines: [String]; public init(removed: Bool, lines: [String]) { self.removed = removed; self.lines = lines } }
    /// Only the installed copy can be removed, and never one that is being tried out.
    public static let isPossible: Bool = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return InstallNeed.atLaunch() == .none && ProcessInfo.processInfo.environment["AGENTHELPER_HOME"] == nil && Bundle.main.bundleURL.pathExtension == "app" && LocalInstall.hasJob(home: home)
    }()
    /// The app may be gone when this comes back, so nothing in it is read after that.
    @concurrent public static func run(settingsToo: Bool) async -> Result {
        told(await LocalRemoval.run(settingsToo: settingsToo))
    }
    static func told(_ result: LocalRemoval.Result) -> Result {
        guard result.started else { return Result(removed: false, lines: [say("RemoveRun.theRemoverCouldNot")]) }
        let ok = result.ok, lines = result.lines
        return Result(removed: ok, lines: lines.isEmpty ? [ok ? say("RemoveRun.removedMacAgentHelper") : say("RemoveRun.theRemoverStoppedBefore")] : lines)
    }
}
