import CoreGraphics
import Darwin
import Foundation
import HelperCore
import IOKit
import IOKit.ps

/// Processor, memory, battery and how long the owner has been away, from the same look at the counters as the readings that matter most to agents.
enum HostReader {
    /// `before` is an earlier look at the cores. What could not be read is named in `unread`, never passed off as nothing.
    static func stats(_ raw: RawLook, before: [[UInt32]]?, idle: Double?) -> HostStats {
        let cpu = before.flatMap { b in raw.cores.flatMap { percent(from: b, to: $0) } }
        var s = HostStats(cpuPercent: ((cpu ?? 0) * 10).rounded() / 10, load1: raw.load1 ?? 0, cores: ProcessInfo.processInfo.activeProcessorCount,
                          memoryUsedPercent: raw.memoryUsedPercent ?? 0, memoryPressure: raw.pressure ?? "unknown", onBattery: raw.battery?.onBattery ?? false, batteryPercent: raw.battery?.percent, ownerIdleSeconds: idle)
        let missing = [("processor", cpu == nil), ("load", raw.load1 == nil), ("memory", raw.memoryUsedPercent == nil), ("battery", raw.battery == nil)].filter(\.1).map(\.0)
        s.unread = missing.isEmpty ? nil : missing
        return s
    }

    /// All cores together. The kernel's counters are 32 bits wide and go round after days or weeks, so each one is subtracted with wrap-around
    /// before anything is added up. nil when two looks are too close together to say anything, or the cores are not the same ones.
    static func percent(from old: [[UInt32]], to new: [[UInt32]]) -> Double? {
        guard old.count == new.count else { return nil }
        var all = 0.0, idle = 0.0
        for (n, o) in zip(new, old) { guard n.count == 4, o.count == 4 else { return nil }; for i in 0..<4 { let d = Double(n[i] &- o[i]); all += d; if i == 2 { idle += d } } }
        return all >= 20 ? min(100, (all - idle) / all * 100) : nil
    }
    static func pressure() -> String {
        switch sysctlInt("kern.memorystatus_vm_pressure_level") { case 1: "normal"; case 2: "warning"; case 4: "critical"; default: "unknown" }
    }
    /// nil when macOS did not say. A Mac with no battery is on mains power, which is known.
    static func battery() -> RawLook.Battery? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for s in list {
            guard let d = IOPSGetPowerSourceDescription(blob, s)?.takeUnretainedValue() as? [String: Any], d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            guard let state = d[kIOPSPowerSourceStateKey] as? String else { return nil }
            let now = d[kIOPSCurrentCapacityKey] as? Int, full = d[kIOPSMaxCapacityKey] as? Int ?? 100
            return .init(onBattery: state == kIOPSBatteryPowerValue, percent: full > 0 ? now.map { $0 * 100 / full } : nil)
        }
        return .init(onBattery: false, percent: nil)
    }
    static func idle() -> Double? {
        guard CGSessionCopyCurrentDictionary() != nil, let any = CGEventType(rawValue: ~0) else { return nil }   // no desktop session, so nobody to measure
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any).rounded()
    }

    static func sysctlInt(_ name: String) -> Int32? { var v: Int32 = 0; var n = 4; return sysctlbyname(name, &v, &n, nil, 0) == 0 ? v : nil }
    static func sysctlText(_ name: String) -> String? {
        var n = 0; guard sysctlbyname(name, nil, &n, nil, 0) == 0, n > 0 else { return nil }
        var b = [UInt8](repeating: 0, count: n); guard sysctlbyname(name, &b, &n, nil, 0) == 0 else { return nil }
        return String(decoding: b.prefix { $0 != 0 }, as: UTF8.self)
    }
    static func modelCode() -> String? { sysctlText("hw.model").flatMap { $0.isEmpty ? nil : Text.safe($0, max: 40) } }
    /// What a run's Mac was: read from the kernel, so it costs nothing and needs no permission.
    static func hardware() -> (chip: String?, cores: Int?, memoryBytes: Int64?, os: String?) {
        var bytes: UInt64 = 0, n = MemoryLayout<UInt64>.size; let known = sysctlbyname("hw.memsize", &bytes, &n, nil, 0) == 0 && bytes > 0
        return (sysctlText("machdep.cpu.brand_string").flatMap { $0.isEmpty ? nil : Text.safe($0, max: 60) }, sysctlInt("hw.physicalcpu").flatMap { $0 > 0 ? Int($0) : nil }, known ? Int64(clamping: bytes) : nil, identity().os)
    }
    static func identity() -> (model: String, os: String) {
        var model = sysctlText("hw.model") ?? "Mac"
        let e = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        if e != 0 {
            defer { IOObjectRelease(e) }
            if let d = IORegistryEntryCreateCFProperty(e, "product-name" as CFString, nil, 0)?.takeRetainedValue() as? Data { model = String(decoding: d.prefix { $0 != 0 }, as: UTF8.self) }
        }
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return (model, "macOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : ""))
    }
}
