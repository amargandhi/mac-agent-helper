import Darwin
import DiskArbitration
import Foundation
import HelperCore
import IOKit

/// One mounted volume, as the kernel lists it.
struct Mount: Sendable, Equatable {
    var from: String; var path: String; var type: String; var hidden: Bool; var total: Int64; var free: Int64; var known = true, readOnly = false      // known false: it did not say how much space there is just now
}
struct VolumeFacts: Equatable, Sendable { var uuid: String?; var name: String?; var isInternal: Bool; var isImage: Bool; var medium: DriveInfo.Medium? = nil }

struct DriveReader {
    /// The kernel's own list. MNT_NOWAIT means a dead network drive cannot hold it up.
    /// nil when the list could not be read, or not all of it. That is not the same as no drives.
    static func mounts(_ list: (UnsafeMutablePointer<statfs>?, Int32, Int32) -> Int32 = getfsstat) -> [Mount]? {
        var room = Int(list(nil, 0, MNT_NOWAIT)) + 8
        for _ in 0..<2 {
            guard room > 8 else { return nil }
            var all = Array(repeating: statfs(), count: room)
            let got = Int(list(&all, Int32(room * MemoryLayout<statfs>.stride), MNT_NOWAIT)); guard got > 0 else { return nil }
            if got < room { return all.prefix(got).map(Mount.init) }
            room *= 2          // full: there may be more
        }
        return nil
    }

    static func drives(_ mounts: [Mount], labels: [String: Config.DriveLabel], defaultFloorGB: Double, facts: (String) -> VolumeFacts?) -> [DriveInfo] {
        var out: [DriveInfo] = []; var seen: Set<String> = []
        for m in mounts.filter({ $0.known && $0.total > 0 }) + mounts.filter({ !$0.known || $0.total <= 0 }) {   // mounted twice: the one that answers counts
            var d: DriveInfo
            if let id = networkID(m) {
                guard !m.hidden, !isTimeMachine(m) else { continue }
                d = DriveInfo(id: id, name: Text.safe((m.path as NSString).lastPathComponent), kind: .network, mountPath: m.path, totalBytes: m.total, freeBytes: m.free, keepFreeBytes: 0)
            } else if m.path == "/System/Volumes/Data" {
                // The startup disk is several volumes. This is the one that holds the owner's files.
                guard let f = facts(m.from) else { continue }
                // Its own name can be just "Data"; Finder shows the name of the system volume.
                let name = mounts.first { $0.path == "/" }.flatMap { facts($0.from)?.name } ?? (f.name ?? "Macintosh HD").replacingOccurrences(of: " - Data", with: "")
                d = DriveInfo(id: f.uuid ?? "internal", name: Text.safe(name), kind: .internal, mountPath: "/", totalBytes: m.total, freeBytes: m.free, keepFreeBytes: 0); d.medium = f.medium
            } else {
                guard m.path.hasPrefix("/Volumes/"), !m.hidden, !isTimeMachine(m), let f = facts(m.from), !f.isImage, let id = f.uuid else { continue }
                d = DriveInfo(id: id, name: Text.safe(f.name ?? (m.path as NSString).lastPathComponent), kind: f.isInternal ? .internal : .external, mountPath: m.path, totalBytes: m.total, freeBytes: m.free, keepFreeBytes: 0); d.medium = f.medium
            }
            guard seen.insert(d.id).inserted else { continue }
            if !m.known || m.total <= 0 { d.spaceKnown = false }          // still here, but how full is not known
            d.readOnly = m.readOnly; let l = labels[d.id]
            d.label = l.flatMap { $0.label.isEmpty ? nil : Text.safe($0.label) }; d.purpose = l?.purpose.map { Text.safe($0) }; d.labelBy = l?.by
            d.keepFreeBytes = Int64((l?.keepFreeGB ?? defaultFloorGB) * 1e9)
            out.append(d)
        }
        let rank: [DriveInfo.Kind: Int] = [.internal: 0, .external: 1, .network: 2]
        return out.sorted { (rank[$0.kind]!, $0.name) < (rank[$1.kind]!, $1.name) }
    }

    /// Whether this one is worth asking for fresh figures. What the kernel lists can be old.
    static func isShown(_ m: Mount) -> Bool { m.path == "/System/Volumes/Data" || (!m.hidden && !isTimeMachine(m) && (m.path.hasPrefix("/Volumes/") || networkTypes.contains(m.type))) }
    /// The disk service says which volume it is without anybody opening it.
    static func mayAsk(_ m: Mount, _ watch: DriveWatch, _ facts: (String) -> VolumeFacts?) -> Bool {
        if m.path == "/System/Volumes/Data" { return true }
        if networkTypes.contains(m.type) { return watch.has(networkID(m), at: m.path) }
        let f = facts(m.from); return f?.isInternal == true || watch.has(f?.uuid, at: m.path)
    }
    static let networkTypes: Set<String> = ["smbfs", "nfs", "afpfs", "webdav"]
    /// "net:<server>/<share>", without the user name that macOS puts in front.
    static func networkID(_ m: Mount) -> String? {
        guard networkTypes.contains(m.type), let server = server(of: m) else { return nil }
        var rest = m.from
        if m.type == "nfs" { rest = String(rest.drop { $0 != ":" }.dropFirst()) }
        else { if let r = rest.range(of: "://") { rest = String(rest[r.upperBound...]) }; rest = String(rest.drop { $0 == "/" }.drop { $0 != "/" }) }
        let share = rest.split(separator: "/").joined(separator: "/")
        return "net:\(server)/\(share.removingPercentEncoding ?? share)"
    }
    static func server(of m: Mount) -> String? {
        guard networkTypes.contains(m.type) else { return nil }
        if m.type == "nfs" { return m.from.split(separator: ":").first.map { $0.lowercased() } }
        var rest = Substring(m.from); if let r = rest.range(of: "://") { rest = rest[r.upperBound...] }
        guard let authority = rest.drop(while: { $0 == "/" }).split(separator: "/").first else { return nil }
        var host = String(authority.split(separator: "@").last ?? authority)
        if !host.hasPrefix("["), let colon = host.lastIndex(of: ":") { host = String(host[..<colon]) }
        return host.isEmpty ? nil : host.lowercased()
    }
    static func isTimeMachine(_ m: Mount) -> Bool {
        let n = (m.path as NSString).lastPathComponent
        return m.path.contains("/.timemachine/") || m.path.contains("com.apple.TimeMachine") || n.hasPrefix("Backups of ") || n.hasPrefix("TimeMachine")
    }

    /// Asks the disk service, not the disk, so no folder is opened and macOS has nothing to ask permission for.
    static func volumeFacts(_ device: String) -> VolumeFacts? {
        guard let s = DASessionCreate(nil), let d = DADiskCreateFromBSDName(nil, s, (device as NSString).lastPathComponent), let x = DADiskCopyDescription(d) as? [CFString: Any] else { return nil }
        let uuid = x[kDADiskDescriptionVolumeUUIDKey].flatMap { v -> String? in
            guard CFGetTypeID(v as CFTypeRef) == CFUUIDGetTypeID() else { return nil }
            return CFUUIDCreateString(nil, (v as! CFUUID)) as String
        }
        let image = x[kDADiskDescriptionDeviceModelKey] as? String == "Disk Image" || x[kDADiskDescriptionDeviceProtocolKey] as? String == "Virtual Interface"
        return .init(uuid: uuid, name: x[kDADiskDescriptionVolumeNameKey] as? String, isInternal: x[kDADiskDescriptionDeviceInternalKey] as? Bool ?? false, isImage: image, medium: image ? nil : medium(mediumTypes(device)))
    }
    /// One clear word, or not known. A volume over two kinds of disk is neither.
    static func medium(_ types: Set<String>) -> DriveInfo.Medium? { types.count == 1 ? ["Solid State": .ssd, "Rotational": .hdd][types.first!] : nil }
    /// What each disk under this volume says of itself. Nothing on the disk is read, so one that is asleep stays asleep.
    static func mediumTypes(_ device: String) -> Set<String> {
        let e = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, (device as NSString).lastPathComponent)); guard e != 0 else { return [] }
        defer { IOObjectRelease(e) }; var up: io_iterator_t = 0, out: Set<String> = []
        guard IORegistryEntryCreateIterator(e, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents), &up) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(up) }
        while case let x = IOIteratorNext(up), x != 0 {
            defer { IOObjectRelease(x) }
            if let c = IORegistryEntryCreateCFProperty(x, "Device Characteristics" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any], let t = c["Medium Type"] as? String { out.insert(t) }
        }
        return out
    }
}
/// What the disk service said about each volume, kept while the same drives are mounted. Asking costs more than everything else about drives together.
struct VolumeBook: Sendable {
    private var facts: [String: VolumeFacts] = [:], mounted: [String] = [], at = Date.distantPast
    static let longest: TimeInterval = 300          // a volume can be given a new name without being mounted again
    mutating func note(_ mounts: [Mount], now: Date) { let m = mounts.map { "\($0.from) \($0.path)" }; if m != mounted || !(0..<Self.longest).contains(now.timeIntervalSince(at)) { facts = [:]; mounted = m; at = now } }
    mutating func of(_ device: String, ask: (String) -> VolumeFacts? = DriveReader.volumeFacts) -> VolumeFacts? { if let f = facts[device] { return f }; let f = ask(device); if let f { facts[device] = f }; return f }
}
extension Mount {
    init(_ s: statfs) {
        func text<T>(_ t: T) -> String { withUnsafeBytes(of: t) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
        self.init(from: text(s.f_mntfromname), path: text(s.f_mntonname), type: text(s.f_fstypename), hidden: s.f_flags & UInt32(MNT_DONTBROWSE) != 0,
                  total: Int64(clamping: s.f_blocks) * Int64(s.f_bsize), free: Int64(clamping: s.f_bavail) * Int64(s.f_bsize), readOnly: s.f_flags & UInt32(MNT_RDONLY) != 0)
    }
}

/// Fresh space figures. A drive that hangs leaves one stuck thread, never a queue of them.
final class SpaceProbe: @unchecked Sendable {
    private let lock = NSLock(); private var stuck: Set<String> = []
    let ask: @Sendable (Mount) -> Mount?
    init(ask: @escaping @Sendable (Mount) -> Mount? = { SpaceProbe.now($0) }) { self.ask = ask }
    /// The same drives with fresh figures. One that failed, hangs, or is something else by now keeps its place, marked as not known.
    /// All of them share one thread.
    func refresh(_ all: [Mount], timeout: TimeInterval) async -> [Mount] {
        let free = all.filter { m in lock.withLock { stuck.insert(m.path).inserted } }, got = Answers()
        if !free.isEmpty {
            let done: Void? = await withDeadline(timeout) { [self] in
                for m in free { guard got.begin(m.path) else { return }; let a = ask(m); got.add(m.path, a); lock.withLock { _ = stuck.remove(m.path) } }
            }
            // Only the one that hangs stays out. Those that waited behind it are asked again next time.
            if done == nil { let left = got.stop(free.map(\.path)); lock.withLock { stuck.subtract(left) } }
        }
        let fresh = got.all
        return all.map { m in
            if let a = fresh[m.path] ?? nil, a.path == m.path, a.from == m.from, a.type == m.type, a.total > 0 { return a }
            var m = m; m.known = false; return m
        }
    }
    private final class Answers: @unchecked Sendable {
        private let lock = NSLock(); private var a: [String: Mount?] = [:], begun: Set<String> = [], isOver = false
        func begin(_ p: String) -> Bool { lock.withLock { if !isOver { begun.insert(p) }; return !isOver } }
        /// Nobody waits any more. Those that were never asked.
        func stop(_ all: [String]) -> Set<String> { lock.withLock { isOver = true; return Set(all).subtracting(begun) } }
        func add(_ p: String, _ m: Mount?) { lock.withLock { a[p] = .some(m) } }
        var all: [String: Mount?] { lock.withLock { a } }
    }
    static func now(_ m: Mount) -> Mount? {
        // macOS answers for a share from memory, even when the server is gone. A name nobody has asked for before it cannot know.
        if DriveReader.networkTypes.contains(m.type) {
            var x = stat(); guard stat("\(m.path)/.agenthelper-\(UInt64.random(in: 0..<UInt64.max))", &x) != 0, errno == ENOENT else { return nil }
        }
        var s = statfs(); return statfs(m.path, &s) == 0 ? Mount(s) : nil
    }
}

/// Runs blocking work on its own thread and stops waiting at the deadline.
func withDeadline<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () -> T) async -> T? {
    let once = Once()
    return await withCheckedContinuation { c in
        // A timer that is called off, so no late wake-up is left behind when the work was quick.
        let late = Deadlines.shared.after(seconds) { if once.first() { c.resume(returning: nil) } }
        Thread.detachNewThread { let v = work(); Deadlines.shared.cancel(late); if once.first() { c.resume(returning: v) } }
    }
}
/// True for the first caller only.
private final class Once: @unchecked Sendable {
    private let lock = NSLock(); private var done = false
    func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

/// Lets one file-reading job run at a time and gives up on it at the deadline. While one is stuck, later ones are skipped, not queued.
final class FileGate: @unchecked Sendable {
    private let lock = NSLock(); private var working = false
    func run<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () -> T) async -> T? {
        guard lock.withLock({ if working { return false }; working = true; return true }) else { return nil }
        return await withDeadline(seconds) { [self] in defer { lock.withLock { working = false } }; return work() }
    }
}
