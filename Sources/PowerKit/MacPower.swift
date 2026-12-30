import Foundation
import HelperCore
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

/// The two things that beat any hold: a closed lid and an empty battery.
struct MacPower: Sendable, Equatable {
    var lidClosed: Bool; var lidSleeps: Bool; var onBattery: Bool; var percent: Int?; var hasBattery = true

    /// With nothing of ours to warn about, all that is asked is whether there is a battery, and that never changes.
    static let idle = MacPower(lidClosed: false, lidSleeps: false, onBattery: false, percent: nil, hasBattery: read().hasBattery)
    static func read() -> MacPower {
        var p = MacPower(lidClosed: false, lidSleeps: false, onBattery: false, percent: nil, hasBattery: false)
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        if root != 0 {
            defer { IOObjectRelease(root) }
            p.lidClosed = flag(root, "AppleClamshellState") ?? false; p.lidSleeps = flag(root, "AppleClamshellCausesSleep") ?? false
        }
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for s in list {
                guard let d = IOPSGetPowerSourceDescription(blob, s)?.takeUnretainedValue() as? [String: Any], d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
                p.hasBattery = true; p.onBattery = d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue; p.percent = d[kIOPSCurrentCapacityKey] as? Int
            }
        }
        return p
    }
    private static func flag(_ root: io_service_t, _ k: String) -> Bool? { IORegistryEntryCreateCFProperty(root, k as CFString, nil, 0)?.takeRetainedValue() as? Bool }
    /// The display sleep that macOS uses now, on mains or on battery, in seconds. 0: never. Only read, never set.
    static func screenOffAfter() -> Double? {
        let fb = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL)); guard fb != 0 else { return nil }
        defer { IOServiceClose(fb) }
        var minutes: UInt = 0
        return IOPMGetAggressiveness(fb, UInt(kPMMinutesToDim), &minutes) == kIOReturnSuccess ? Double(minutes) * 60 : nil
    }
    /// Is the lid closed? nil: this Mac says nothing of a lid.
    static func lid() -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain")); guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }; return flag(root, "AppleClamshellState")
    }
    static func lidState() -> AwakeLid? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain")); guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        guard let closed = flag(root, "AppleClamshellState") else { return nil }
        return AwakeLid(closed: closed, display: (ConditionWatch.displays()?.other ?? 0) > 0, disabled: flag(root, "SleepDisabled") == true)
    }
    /// Plain words when staying awake cannot be promised.
    /// The same as `warning`, as a code.
    var warningSaid: Said? {
        if lidClosed && lidSleeps { return Said("awake.note.lid") }
        if onBattery, let percent, percent <= 10 { return Said("awake.note.batteryLow", .percent(Double(percent))) }
        return onBattery ? Said("awake.note.onBattery") : nil
    }
    var warning: String? {
        if lidClosed && lidSleeps { return "Lid closed. This Mac may sleep." }
        if onBattery, let percent, percent <= 10 { return "Battery at \(percent)%. Connect power." }
        if onBattery { return "On battery. Closing the lid or running low will still put it to sleep." }
        return nil
    }
}
