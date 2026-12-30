import AppKit
import CoreGraphics
import Foundation
import HelperCore
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

/// The screen, the lid, the displays and the charger, on what macOS says. Only the displays are counted, on the beat of the helper: macOS does not call a helper back about them (see `AwakeScreens`).
final class ConditionWatch: @unchecked Sendable {
    private let lock = NSLock(), events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1)); let screens: AwakeScreens
    init(screens: AwakeScreens = AwakeScreens(every: nil)) { self.screens = screens }
    /// A beat of the helper. Nothing is counted before somebody follows.
    func beat() { screens.count() }
    private var charge = ChargeTrend(), slow: SlowFacts?, slowAt: Date?, started = false
    private var tokens: [NSObjectProtocol] = [], power: CFRunLoopSource?, port: IONotificationPortRef?, note: io_object_t = 0

    func follow() -> AsyncStream<Void> {
        guard lock.withLock({ if started { return false }; started = true; return true }) else { return events.stream }
        let say = events.continuation, me = Unmanaged.passUnretained(self).toOpaque()        // lives as long as the helper; taken back in deinit
        // The names macOS uses when the screen is locked are not in its documents. Should they go away, the slow look still finds it.
        for n in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] { tokens.append(DistributedNotificationCenter.default().addObserver(forName: .init(n), object: nil, queue: nil) { _ in say.yield() }) }
        for n in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.sessionDidResignActiveNotification] { tokens.append(NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: nil) { _ in say.yield() }) }
        if let s = IOPSNotificationCreateRunLoopSource({ c in if let c { Unmanaged<ConditionWatch>.fromOpaque(c).takeUnretainedValue().events.continuation.yield() } }, me)?.takeRetainedValue() { CFRunLoopAddSource(CFRunLoopGetMain(), s, .commonModes); power = s }
        screens.changed = { say.yield() }; screens.use(true)
        // The lid has a message of its own (kIOPMMessageClamshellStateChange, IOPM.h).
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        if root != 0, let p = IONotificationPortCreate(kIOMainPortDefault) {
            IONotificationPortSetDispatchQueue(p, DispatchQueue(label: "agenthelper.lid")); port = p
            IOServiceAddInterestNotification(p, root, kIOGeneralInterest, { c, _, kind, _ in if kind == ConditionWatch.lidMessage, let c { Unmanaged<ConditionWatch>.fromOpaque(c).takeUnretainedValue().events.continuation.yield() } }, me, &note)
        }
        if root != 0 { IOObjectRelease(root) }
        return events.stream
    }
    /// iokit_family_msg(sub_iokit_powermanagement, 0x100), which Swift does not import.
    static let lidMessage: UInt32 = 0xE003_4100
    deinit {
        guard started else { return }
        for t in tokens { DistributedNotificationCenter.default().removeObserver(t); NSWorkspace.shared.notificationCenter.removeObserver(t) }
        if let power { CFRunLoopRemoveSource(CFRunLoopGetMain(), power, .commonModes) }
        if note != 0 { IOObjectRelease(note) }; if let port { IONotificationPortDestroy(port) }
        screens.use(false); events.continuation.finish()
    }

    func read(now: Date = Date()) -> MacCondition {
        var c = MacCondition(); c.screenLocked = Self.locked()
        let lid = MacPower.lid(); c.hasLid = lid == nil ? nil : true; c.lidClosed = lid
        if let s = Self.displays() { c.displays = s.all; c.otherDisplays = s.other }
        let p = AwakeWatch.power(); c.onMains = p?.mains; c.batteryPercent = p?.percent
        return lock.withLock {
            c.weakCharge = charge.note(mains: p?.battery == true ? p?.mains : nil, charging: p?.charging == true, percent: p?.percent, at: now)
            // Files that change when something is installed. Once an hour is soon enough.
            if slow == nil || slowAt.map({ now.timeIntervalSince($0) >= 3600 || now < $0 }) ?? true { slow = .read(); slowAt = now }
            if let s = slow { c.restartedAt = s.restartedAt; c.macUpdate = s.macUpdate }; return c
        }
    }
    static func displays() -> (all: Int, other: Int)? {
        guard AwakeWatch.hasScreenSession else { return nil }; var ids = [CGDirectDisplayID](repeating: 0, count: 32), n: UInt32 = 0
        guard CGGetOnlineDisplayList(32, &ids, &n) == .success else { return nil }; return (Int(n), ids.prefix(Int(n)).count { CGDisplayIsBuiltin($0) == 0 })
    }
    /// The state of the console in the I/O registry, which anybody may read.
    static func locked() -> Bool? {
        let root = IORegistryGetRootEntry(kIOMainPortDefault); guard root != 0 else { return nil }; defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "IOConsoleLocked" as CFString, nil, 0)?.takeRetainedValue() as? Bool
    }
}

/// Is the charger too weak for the work? Only when the battery really falls while plugged in.
/// A Mac that holds its battery at a chosen limit, or lets it sink to that limit, also says "not charging". macOS lets that limit be 80% or more,
/// so above 75% a fall counts only while macOS says that it is charging. Below that there is no limit that could explain it.
struct ChargeTrend: Equatable {
    static let fall = 3
    private var top: (percent: Int, at: Date)?, low: Int?, seen: MacCondition.WeakCharge?
    static func == (a: Self, b: Self) -> Bool { a.seen == b.seen && a.low == b.low && a.top?.percent == b.top?.percent && a.top?.at == b.top?.at }

    mutating func note(mains: Bool?, charging: Bool, percent: Int?, at now: Date) -> MacCondition.WeakCharge? {
        guard mains == true, let p = percent else { self = .init(); return nil }
        guard let t = top, let l = low, p <= l else { top = (p, now); low = p; seen = nil; return nil }       // first look, or it rose: the charger keeps up
        low = p; if p == t.percent { top = (p, now) }
        if t.percent - p >= Self.fall, charging || p < 75 { seen = .init(since: t.at, from: t.percent, to: p) }
        return seen
    }
}

/// What changes only with a restart or an installation. Each is a small file or one question to the kernel; no program is started.
struct SlowFacts: Equatable, Sendable {
    var restartedAt: Date?, macUpdate: String?

    static func read(root: URL = URL(filePath: "/")) -> SlowFacts {
        SlowFacts(restartedAt: boot(), macUpdate: update(root))
    }
    static func boot() -> Date? {
        var t = timeval(), n = MemoryLayout<timeval>.size; guard sysctlbyname("kern.boottime", &t, &n, nil, 0) == 0, t.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(t.tv_sec))
    }
    private static func plist(_ u: URL) -> [String: Any]? { (try? Data(contentsOf: u)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any] }

    /// What Software Update found last. One that is no newer than what runs is from before it was installed.
    static func update(_ root: URL, running: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String? {
        let list = plist(root.appending(path: "Library/Preferences/com.apple.SoftwareUpdate.plist"))?["RecommendedUpdates"] as? [[String: Any]] ?? []
        let now = "\(running.majorVersion).\(running.minorVersion).\(running.patchVersion)"
        let new = list.compactMap { u -> (String, String)? in
            guard let name = u["Display Name"] as? String, name.hasPrefix("macOS "), let v = u["Display Version"] as? String, v.compare(now, options: .numeric) == .orderedDescending else { return nil }; return (Text.safe(name, max: 40), v)
        }
        return new.max { $0.1.compare($1.1, options: .numeric) == .orderedAscending }?.0
    }
}

extension PowerEngine: ConditionWatching {
    public func condition() async -> MacCondition { conditionWatch.read() }
    public func conditions() async -> AsyncStream<Void> { conditionWatch.follow() }
}
