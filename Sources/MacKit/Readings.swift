import Foundation
import HelperCore

/// Turns two looks at the counters into rates. Pure, so sleep, wrap-around and missing interfaces can be tested.
struct ReadingsMaker: Sendable {
    private var last: RawLook?
    static let pageSize = Double(getpagesize())
    /// More than this between two looks, asleep or not, and a rate over it would describe the past, not now.
    static let longest: TimeInterval = 150

    /// `slept` is true for the first look after a sleep or a long gap, when every rate is unknown.
    mutating func make(_ now: RawLook) -> (readings: MacReadings, slept: Bool) {
        var r = MacReadings(at: now.at); defer { last = now }
        r.memoryFreePercent = now.memoryFreePercent; r.swapUsedBytes = now.swapUsedBytes.map(Self.coarse); r.compressedBytes = now.compressedBytes.map(Self.coarse)
        r.memoryAvailableBytes = now.memoryAvailableBytes.map(Self.coarse)
        r.performanceCores = now.performance.map { $0.count { $0 } }; r.efficiencyCores = now.performance.map { $0.count { !$0 } }
        r.heat = now.heat; r.lowPower = now.lowPower
        r.gpuPercent = now.gpuPercent; r.gpuMemoryBytes = now.gpuMemoryBytes.map(Self.coarse)
        r.openFilesPercent = now.openFilesPercent?.rounded(); r.processesPercent = now.processesPercent?.rounded()
        for (name, missing) in [("memory pressure", now.pressure == nil), ("memory left", now.memoryFreePercent == nil), ("swap", now.swapPages == nil), ("cores", now.cores == nil), ("core kinds", now.performance == nil),
                                ("graphics", now.gpuPercent == nil), ("heat", now.heat == nil), ("disk wait", now.disks == nil),
                                ("process count", now.processesPercent == nil), ("open files", now.openFilesPercent == nil)] where missing { r.unread.append(name) }
        guard let old = last else { r.warming = true; return (r, false) }
        let awake = now.awake - old.awake
        guard now.follows(sinceStart: old.sinceStart, awake: old.awake) else { r.warming = true; return (r, true) }
        r.everySeconds = (now.sinceStart - old.sinceStart).rounded()
        if let a = old.cores, let b = now.cores, a.count == b.count {
            if let kinds = now.performance, kinds.count == b.count {
                r.performanceCorePercent = Self.percent(a, b, kinds, true); r.efficiencyCorePercent = Self.percent(a, b, kinds, false)
            }
        }
        if let a = old.swapPages, let b = now.swapPages, b >= a { r.swapBytesPerSecond = (Double(b - a) * Self.pageSize / awake / 1e6).rounded() * 1e6 }
        if let a = old.disks, let b = now.disks, let rates = Self.diskRates(from: a, to: b, over: awake) {
            r.diskBytesPerSecond = rates.bytes; r.diskWaitMS = rates.wait
        } else if now.disks != nil { r.unread.append("disk wait") }
        return (r, false)
    }
    private static func diskRates(from a: [String: RawLook.DiskCount], to b: [String: RawLook.DiskCount], over: Double) -> (bytes: Double, wait: Double)? {
        guard !a.isEmpty, a.count == b.count else { return nil }
        var bytes = 0.0, wait = 0.0
        for (id, n) in b {
            guard let o = a[id], let transferred = n.bytes.change(from: o.bytes),
                  let ops = n.operations.change(from: o.operations), let time = n.waitNS.change(from: o.waitNS) else { return nil }
            bytes += transferred.total
            // A handful of slow reads is a drive waking up, not a slow Mac.
            if ops.total / over >= 20 { wait = max(wait, time.total / ops.total / 1e6) }
        }
        return ((bytes / over / 1e6).rounded() * 1e6, (wait * 10).rounded() / 10)
    }
    private static func percent(_ a: [[UInt32]], _ b: [[UInt32]], _ kinds: [Bool], _ want: Bool) -> Double? {
        var used = 0.0, all = 0.0
        for i in kinds.indices where kinds[i] == want {
            let d = zip(b[i], a[i]).map { Double($0 &- $1) }, sum = d.reduce(0, +); all += sum; used += sum - d[2]   // the counters are 32 bits and go round
        }
        return all >= 20 ? min(100, used / all * 100).rounded() : nil
    }
    /// To 0.1 GB, so a snapshot does not change every time it is read.
    static func coarse(_ b: Int64) -> Int64 { Int64((Double(b) / 1e8).rounded()) * 100_000_000 }
}

/// When the internal disk reaches its floor, from how fast it fell in the last half hour.
struct DiskTrend: Sendable {
    private var looks: [(at: Date, spare: Double)] = [], disk = ""
    static let span: TimeInterval = 1800, least: TimeInterval = 600
    mutating func add(_ spare: Int64, disk new: String = "", at: Date = Date()) {
        if new != disk { looks = []; disk = new }                                               // another disk's rate says nothing about this one
        if let l = looks.last, at.timeIntervalSince(l.at) > 300 || at < l.at { looks = [] }     // asleep or away: the old rate is over
        if let l = looks.last, at.timeIntervalSince(l.at) < 55 { return }
        looks.append((at, Double(spare))); looks.removeAll { at.timeIntervalSince($0.at) > Self.span }
    }
    /// Watched for long enough, and lately, so that no date from `fullAt` means it is not filling.
    func isKnown(now: Date = Date()) -> Bool {
        guard let a = looks.first, let b = looks.last else { return false }
        return b.at.timeIntervalSince(a.at) >= Self.least && (0...300).contains(now.timeIntervalSince(b.at))
    }
    /// nil when it is not falling, is falling too slowly to matter (under 1 GB an hour), or has not been watched for 10 minutes.
    func fullAt(now: Date = Date()) -> Date? {
        guard let a = looks.first, let b = looks.last, b.at.timeIntervalSince(a.at) >= Self.least, b.spare > 0 else { return nil }
        let mid = looks[looks.count / 2]
        func fall(_ x: (at: Date, spare: Double), _ y: (at: Date, spare: Double)) -> Double { let t = y.at.timeIntervalSince(x.at); return t > 0 ? (x.spare - y.spare) / t : 0 }
        // Both halves must be falling, so one large file written earlier does not count as a trend.
        let rate = min(fall(a, mid), fall(mid, b)); guard rate * 3600 >= 1e9 else { return nil }
        let left = b.spare / rate, due = b.at.addingTimeInterval(left); guard left < 48 * 3600 else { return nil }
        return (0...300).contains(now.timeIntervalSince(b.at)) && due > now ? due : nil        // an old look says nothing about now
    }
}
