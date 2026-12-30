import Darwin
import Foundation
import IOKit
import IOKit.ps

/// One look at this Mac's counters, before any sums. nil means the interface did not answer.
struct RawLook: Sendable {
    var at = Date()
    var awake: TimeInterval = 0           // seconds this Mac has been awake since it started. It stands still during sleep.
    var sinceStart: TimeInterval = 0      // seconds since it started, sleep included. Setting the clock does not move it.
    var cores: [[UInt32]]?                // user, system, idle, nice for each core
    var performance: [Bool]?              // which cores are performance cores
    var swapPages: UInt64?                // in and out since start
    var compressedBytes: Int64?, swapUsedBytes: Int64?, memoryFreePercent: Double?, memoryUsedPercent: Double?, memoryAvailableBytes: Int64?
    var pressure: String?                 // normal, warning, critical
    var load1: Double?
    var heat: String?, lowPower: Bool?
    var battery: Battery?
    var gpuPercent: Double?, gpuMemoryBytes: Int64?
    var disks: [String: DiskCount]?
    var openFilesPercent: Double?, processesPercent: Double?
    /// Whether what happened since `old` can be told as happening now: a short time, and awake for nearly all of it. Neither clock moves when the owner sets the time.
    func follows(sinceStart old: TimeInterval, awake was: TimeInterval) -> Bool {
        let all = sinceStart - old, up = awake - was; return up > 0 && all < ReadingsMaker.longest && all - up < 10
    }
    struct Battery: Sendable, Equatable { var onBattery: Bool; var percent: Int? }
    struct DiskCount: Sendable, Equatable {
        var operations, bytes, waitNS: DiskPair

        static func read(_ s: [String: Any]) -> Self? {
            guard let bytes = DiskPair.bytes(s),
                  let r = s["Operations (Read)"] as? UInt64, let w = s["Operations (Write)"] as? UInt64,
                  let tr = s["Total Time (Read)"] as? UInt64, let tw = s["Total Time (Write)"] as? UInt64 else { return nil }
            return Self(operations: .init(read: r, written: w), bytes: bytes, waitNS: .init(read: tr, written: tw))
        }
    }
}

/// Keep the directions separate until subtraction. A rise in writes can hide a reset in reads.
struct DiskPair: Sendable, Equatable {
    var read, written: UInt64

    static func bytes(_ s: [String: Any]) -> Self? {
        guard let r = s["Bytes (Read)"] as? UInt64, let w = s["Bytes (Write)"] as? UInt64 else { return nil }
        return Self(read: r, written: w)
    }

    func change(from old: Self) -> Self? {
        guard read >= old.read, written >= old.written else { return nil }
        return Self(read: read - old.read, written: written - old.written)
    }

    var total: Double { Double(read) + Double(written) }
}

/// Public interfaces, no administrator rights. The two private ones are in PrivateGPU.
enum Sensors {
    static func look() -> RawLook {
        var r = RawLook()
        (r.sinceStart, r.awake) = clocks()
        r.cores = cores(); r.performance = clusters
        if let v = memory() { r.swapPages = v.swap; r.compressedBytes = v.compressed; r.memoryUsedPercent = v.usedPercent; r.memoryAvailableBytes = v.available }
        var swap = xsw_usage(), n = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &n, nil, 0) == 0 { r.swapUsedBytes = Int64(clamping: swap.xsu_used) }
        r.memoryFreePercent = HostReader.sysctlInt("kern.memorystatus_level").flatMap { (0...100).contains($0) ? Double($0) : nil }
        let p = HostReader.pressure(); r.pressure = p == "unknown" ? nil : p
        var load = [0.0, 0.0, 0.0]; r.load1 = getloadavg(&load, 3) > 0 ? load[0] : nil
        r.heat = heatWord(ProcessInfo.processInfo.thermalState); r.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        r.battery = HostReader.battery()
        if let g = PrivateGPU.whole() { r.gpuPercent = g.percent; r.gpuMemoryBytes = g.memory }
        r.disks = disks(by: { String($0) }, reading: RawLook.DiskCount.read)
        r.openFilesPercent = share("kern.num_files", of: "kern.maxfiles")
        var most = rlimit()     // what macOS holds a program this helper starts to, which can be lower than what the Mac allows
        r.processesPercent = processShare(processCount { proc_listpids(UInt32(PROC_RUID_ONLY), getuid(), $0, $1) }, of: getrlimit(RLIMIT_NPROC, &most) == 0 ? most.rlim_cur : nil)
        return r
    }
    static func processShare(_ count: Int?, of most: rlim_t?) -> Double? {
        guard let count, let most, most > 0, most != rlim_t.max >> 1, most != rlim_t.max else { return nil }     // RLIM_INFINITY is the largest signed number
        return 100 * Double(count) / Double(most)
    }
    /// How many processes are this user's. Asked without a buffer, macOS answers with room for everyone's, so only the filled part is counted.
    static func processCount(_ list: (UnsafeMutableRawPointer?, Int32) -> Int32) -> Int? {
        let one = Int32(MemoryLayout<Int32>.stride); var bytes = list(nil, 0)
        for _ in 0..<3 {
            guard bytes > 0, bytes <= 4 << 20, bytes % one == 0 else { return nil }
            let used = withUnsafeTemporaryAllocation(byteCount: Int(bytes), alignment: 4) { list($0.baseAddress, bytes) }
            if used == bytes { bytes *= 2; continue }          // full: some may be missing
            return used > 0 && used < bytes && used % one == 0 ? Int(used / one) : nil
        }
        return nil
    }
    static func clocks() -> (sinceStart: TimeInterval, awake: TimeInterval) { (sinceStart(), Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9) }
    static func sinceStart() -> TimeInterval { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }
    static func heatWord(_ s: ProcessInfo.ThermalState) -> String? {
        switch s { case .nominal: "normal"; case .fair: "warm"; case .serious: "hot"; case .critical: "critical"; @unknown default: nil }
    }
    private static func share(_ used: String, of most: String) -> Double? {
        guard let u = HostReader.sysctlInt(used), let m = HostReader.sysctlInt(most), m > 0, u >= 0 else { return nil }
        return Double(u) / Double(m) * 100
    }
    static func cores() -> [[UInt32]]? {
        var n: natural_t = 0, info: processor_info_array_t?, count: mach_msg_type_number_t = 0
        let host = mach_host_self(); defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &n, &info, &count) == KERN_SUCCESS, let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.size)) }
        return (0..<Int(n)).map { c in (0..<4).map { UInt32(bitPattern: info[c * 4 + $0]) } }
    }
    /// The device tree lists the cores in the kernel's order. If the names are not the ones known here, the split is unknown.
    static let clusters: [Bool]? = {
        let e = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus"); guard e != 0 else { return nil }
        defer { IOObjectRelease(e) }
        var it: io_iterator_t = 0; guard IORegistryEntryGetChildIterator(e, "IODeviceTree", &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var out: [String] = []
        while case let c = IOIteratorNext(it), c != 0 {
            defer { IOObjectRelease(c) }
            guard let d = IORegistryEntryCreateCFProperty(c, "cluster-type" as CFString, nil, 0)?.takeRetainedValue() as? Data else { return nil }
            out.append(String(decoding: d.prefix { $0 != 0 }, as: UTF8.self))
        }
        return performanceCores(out)
    }()
    /// E is the efficiency kind and P the performance kind. A name not known here makes the split unknown rather than wrong.
    static func performanceCores(_ kinds: [String]) -> [Bool]? {
        guard kinds.contains("P"), kinds.allSatisfy({ $0 == "E" || $0 == "P" }) else { return nil }
        return kinds.map { $0 == "P" }
    }
    /// `usedPercent` is the same sum as "Memory used" in Activity Monitor.
    typealias Memory = (swap: UInt64, compressed: Int64, usedPercent: Double, available: Int64)
    static func memory() -> Memory? {
        var s = vm_statistics64(); var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self(); defer { mach_port_deallocate(mach_task_self_, host) }
        let ok = withUnsafeMutablePointer(to: &s) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(host, HOST_VM_INFO64, $0, &n) } }
        guard ok == KERN_SUCCESS else { return nil }
        let page = Int64(getpagesize()), app = max(0, Int64(s.internal_page_count) - Int64(s.purgeable_count))
        let used = Double((app + Int64(s.wire_count) + Int64(s.compressor_page_count)) * page) / Double(ProcessInfo.processInfo.physicalMemory)
        return (s.swapins &+ s.swapouts, Int64(s.compressor_page_count) * page, min(100, (used * 1000).rounded() / 10),
                available(free: s.free_count, speculative: s.speculative_count, purgeable: s.purgeable_count, fileBacked: s.external_page_count) * page)
    }
    /// Pages a new job can have without anything being swapped out. macOS counts pages read ahead both as free and as file-backed, so they are taken out once.
    static func available(free: UInt32, speculative: UInt32, purgeable: UInt32, fileBacked: UInt32) -> Int64 {
        max(0, Int64(free) - Int64(speculative)) + Int64(purgeable) + Int64(fileBacked)
    }
    /// A missing driver or counter makes the whole sample incomplete. Registry IDs stay local to this boot.
    static func disks<Key: Hashable, Count>(by key: (UInt64) -> Key, reading: ([String: Any]) -> Count?) -> [Key: Count]? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var out: [Key: Count] = [:]
        while case let d = IOIteratorNext(it), d != 0 {
            defer { IOObjectRelease(d) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(d, &id) == KERN_SUCCESS, id != 0,
                  let s = IORegistryEntryCreateCFProperty(d, "Statistics" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any],
                  let count = reading(s), out.updateValue(count, forKey: key(id)) == nil else { return nil }
        }
        return !out.isEmpty && IOIteratorIsValid(it) != 0 ? out : nil
    }
}
