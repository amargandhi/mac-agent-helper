import Darwin
import Foundation
import IOKit.pwr_mgt
import HelperCore

/// Who else is keeping this Mac awake.
enum OtherHolders {
    struct Claim: Equatable { var pid: Int32; var type: String; var level: Int; var behalf: Int32? }

    struct Read { var mine: Set<IOPMAssertionID>, others: [AwakeOther] }
    /// Our own claims by id, and everybody else's by name. nil: macOS did not say.
    static func read() -> Read? {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess, let all = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return nil }
        let mine = Set((all[NSNumber(value: getpid())] ?? []).filter { ($0[kIOPMAssertionLevelKey] as? Int ?? 0) > 0 }.compactMap { ($0["AssertionId"] as? NSNumber)?.uint32Value })
        let claims = all.flatMap { pid, list in list.map { a in
            Claim(pid: pid.int32Value, type: a[kIOPMAssertionTypeKey] as? String ?? "", level: a[kIOPMAssertionLevelKey] as? Int ?? 0, behalf: (a["AssertionOnBehalfOfPID"] as? NSNumber)?.int32Value)
        } }
        return Read(mine: mine, others: others(claims, me: getpid(), path: ProcessLook.path, parent: ProcessLook.parent))
    }
    static func names(_ o: [AwakeOther]) -> [String] { Set(o.map(\.name)).sorted() }

    // A display hold also stops the Mac sleeping, so it counts.
    static let counted: Set<String> = [kIOPMAssertPreventUserIdleSystemSleep, "NoIdleSleepAssertion", "PreventSystemSleep", kIOPMAssertPreventUserIdleDisplaySleep, "NoDisplaySleepAssertion"]
    static let noise: Set<String> = ["powerd", "WindowServer", "hidd", "mds", "mds_stores", "runningboardd", "bluetoothd", "sharingd", "apsd", "dasd", "useractivityd"]

    static let display: Set<String> = [kIOPMAssertPreventUserIdleDisplaySleep, "NoDisplaySleepAssertion"]

    static func others(_ claims: [Claim], me: Int32, path: (Int32) -> String?, parent: (Int32) -> Int32?) -> [AwakeOther] {
        var out: [String: AwakeOther] = [:]
        for c in claims where c.level > 0 && c.pid != me && counted.contains(c.type) {
            func add(_ name: String) { let screen = display.contains(c.type), n = Text.safe(name, max: 50); if out[n + "\(screen)"].map({ $0.pid > c.pid }) ?? true { out[n + "\(screen)"] = AwakeOther(name: n, pid: c.pid, display: screen) } }
            let exe = path(c.pid).map { ($0 as NSString).lastPathComponent } ?? "Process \(c.pid)"
            if noise.contains(exe) { continue }
            if exe == "coreaudiod" { add(c.behalf.flatMap { app($0, path, parent) }.map { "\($0) (sound)" } ?? "Sound"); continue }
            if exe == "backupd" { add("Time Machine"); continue }
            if exe == "caffeinate" {
                let owner = c.behalf.flatMap { app($0, path, parent) } ?? app(c.pid, path, parent)
                add(owner.map { "\($0) (caffeinate)" } ?? "caffeinate"); continue
            }
            add(app(c.pid, path, parent) ?? exe)
        }
        return out.values.sorted { ($0.name, $0.pid) < ($1.name, $1.pid) }
    }
    /// The app a process belongs to: its own bundle, else the nearest parent's.
    private static func app(_ pid: Int32, _ path: (Int32) -> String?, _ parent: (Int32) -> Int32?) -> String? {
        var p = pid
        for _ in 0..<20 where p > 1 {
            if let part = path(p)?.split(separator: "/").first(where: { $0.hasSuffix(".app") }), part != "claude.app", part != "CodexCLI.app" {
                return part.dropLast(4).replacingOccurrences(of: " (Beta)", with: "")
            }
            guard let up = parent(p) else { break }; p = up
        }
        return nil
    }
}

enum ProcessLook {
    static func path(_ pid: Int32) -> String? {
        var b = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN)); let n = proc_pidpath(pid, &b, UInt32(b.count))
        return n > 0 ? String(decoding: b.prefix(Int(n)), as: UTF8.self) : nil
    }
    static func parent(_ pid: Int32) -> Int32? { info(pid)?.kp_eproc.e_ppid }
    /// A check that failed says nothing about the process, so it never counts as the end of one.
    enum Life: Equatable { case running(Double), gone, failed }     // running: since when. A reused number gives a different time
    static func life(_ pid: Int32) -> Life {
        let (k, ok) = look(pid); guard ok else { return .failed }
        guard let k, k.kp_proc.p_stat != SZOMB else { return .gone }
        let t = k.kp_proc.p_un.__p_starttime; return .running(Double(t.tv_sec) + Double(t.tv_usec) / 1e6)
    }
    private static func info(_ pid: Int32) -> kinfo_proc? { look(pid).0 }
    private static func look(_ pid: Int32) -> (kinfo_proc?, Bool) {
        guard pid > 0 else { return (nil, true) }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]; var k = kinfo_proc(); var n = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &k, &n, nil, 0) == 0 else { return (nil, false) }
        return n == 0 ? (nil, true) : n == MemoryLayout<kinfo_proc>.stride && k.kp_proc.p_pid == pid ? (k, true) : (nil, false)
    }
    /// Changes at every restart of the Mac, and only then.
    static func bootID() -> String {
        var n = 0; sysctlbyname("kern.bootsessionuuid", nil, &n, nil, 0); var b = [UInt8](repeating: 0, count: max(n, 1))
        guard sysctlbyname("kern.bootsessionuuid", &b, &n, nil, 0) == 0 else { return "unknown" }
        return String(decoding: b.prefix { $0 != 0 }, as: UTF8.self)
    }
}
