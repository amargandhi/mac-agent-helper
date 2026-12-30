import Foundation
import IOKit
import Synchronization

/// PRIVATE. Apple publishes no way to read graphics load. The calls are public IOKit, but the names below are the graphics driver's own
/// and can change in any macOS update. Everything about them stays in this file. A missing name gives nil, shown as "unknown", never 0.
/// Checked on macOS 27.2: the time of all processes added up matched the driver's own figure (18 % against 16 %).
enum PrivateGPU {
    static func whole() -> (percent: Double?, memory: Int64?)? {
        var found: (percent: Double?, memory: Int64?)?
        each { g in
            guard found == nil, let d = property(g, "PerformanceStatistics" as NSString) as? [String: Any] else { return }
            let p = (d["Device Utilization %"] as? NSNumber)?.doubleValue
            found = (p.flatMap { (0...100).contains($0) ? $0 : nil }, (d["In use system memory"] as? NSNumber)?.int64Value)
        }
        return found.flatMap { $0.percent == nil && $0.memory == nil ? nil : $0 }
    }
    /// Graphics time used so far by each process, in nanoseconds.
    struct Times: Sendable, Equatable { var used: [Int32: UInt64]; var unread: Set<Int32> = [] }       // unread: an entry was there and made no sense
    static func timeByProcess() -> Times? {
        var out: [Int32: UInt64] = [:], known = false, bad: Set<Int32> = [], owners: [UInt64: Int32] = [:]; let before = lastOwners.withLock { $0 }
        each { g in
            var it: io_iterator_t = 0; guard IORegistryEntryGetChildIterator(g, kIOServicePlane, &it) == KERN_SUCCESS else { return }
            defer { IOObjectRelease(it) }
            while case let c = IOIteratorNext(it), c != 0 {
                defer { IOObjectRelease(c) }
                // About two in three have never used the graphics processor. Asking whose they are would cost as much again.
                guard let use = property(c, usageKey) as? NSArray, use.count > 0 else { continue }
                // An entry keeps its number and its owner for as long as it lives, and no other one ever gets that number until the Mac restarts. So each is asked once whose it is.
                var number: UInt64 = 0; let isNumbered = IORegistryEntryGetRegistryEntryID(c, &number) == KERN_SUCCESS
                guard let pid = (isNumbered ? before[number] : nil) ?? pid(from: property(c, creatorKey) as? String) else { continue }
                if isNumbered { owners[number] = pid }
                if let t = total(use) { known = true; out[pid, default: 0] &+= t } else { bad.insert(pid) }
            }
        }
        lastOwners.withLock { $0 = owners }
        return known ? Times(used: out, unread: bad) : nil
    }
    private static let lastOwners = Mutex<[UInt64: Int32]>([:])
    /// nil when any part cannot be read: the rest alone would be too little.
    /// Read where IOKit put them: made into Swift's own lists and names, one entry cost as much as asking for it.
    static func total(_ use: NSArray) -> UInt64? {
        var sum: UInt64 = 0
        for i in 0..<use.count { guard let n = (use.object(at: i) as? NSDictionary)?.object(forKey: timeKey) as? NSNumber, n.int64Value >= 0 else { return nil }; sum &+= n.uint64Value }
        return use.count == 0 ? nil : sum
    }
    private static let usageKey = "AppUsage" as NSString, creatorKey = "IOUserClientCreator" as NSString, timeKey = "accumulatedGPUTime" as NSString
    /// "pid 428, WindowServer"
    static func pid(from s: String?) -> Int32? {
        guard let s, s.hasPrefix("pid ") else { return nil }
        return Int32(s.dropFirst(4).prefix { $0.isNumber })
    }
    private static func property(_ e: io_registry_entry_t, _ k: NSString) -> Any? { IORegistryEntryCreateCFProperty(e, k, nil, 0)?.takeRetainedValue() }
    private static func each(_ f: (io_object_t) -> Void) {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(it) }
        while case let g = IOIteratorNext(it), g != 0 { f(g); IOObjectRelease(g) }
    }
}
