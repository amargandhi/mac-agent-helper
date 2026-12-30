import AppKit
import HelperCore

/// Brings forward the app an agent is running in. It opens the app, not a particular chat.
@MainActor enum HoldingApp {
    /// Walks up from the agent to the first ordinary app. False when there is none, or macOS did not open it.
    static func open(pid: Int32, host _: String = "") async -> Bool {
        var p = pid
        for _ in 0..<24 where p > 1 {
            if let a = NSRunningApplication(processIdentifier: p), a.activationPolicy == .regular { return await show(a) }
            p = parent(p)
        }
        return false   // detached, or gone. Another app with a like name is not a safe guess
    }
    /// Asked of the system, because an app that is not in front may not bring another one forward by itself.
    private static func show(_ a: NSRunningApplication) async -> Bool {
        guard let u = a.bundleURL else { return a.activate() }
        let c = NSWorkspace.OpenConfiguration(); c.activates = true; c.addsToRecentItems = false
        return (try? await NSWorkspace.shared.openApplication(at: u, configuration: c)) != nil
    }
    static func parent(_ pid: Int32) -> Int32 {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        return sysctl(&mib, 4, &info, &size, nil, 0) == 0 && size > 0 ? info.kp_eproc.e_ppid : 0
    }
}
