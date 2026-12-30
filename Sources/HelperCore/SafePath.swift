import Darwin
import Foundation

/// Finds where a path really leads without touching a place that could make macOS ask the owner, or hang.
/// Every step is checked before the disk is asked about it, and links are followed one at a time by the same rules.
public struct SafePath: Sendable {
    public enum Refusal: String, Error, Sendable {
        case relative, personal, drive, loop, denied
        /// Ends "It is …".
        public var words: String { switch self { case .relative: "not a full path"; case .personal: "in a folder macOS protects"; case .drive: "on another drive"; case .loop: "a link that never ends"; case .denied: "in a folder that could not be opened" } }
    }
    /// Folders in the home folder that macOS guards.
    public static let personal = ["Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music", ".Trash", "Library/Mobile Documents", "Library/CloudStorage", "Library/Containers", "Library/Group Containers"]
    private let guarded: [String], drives: [String]
    /// One question to the disk about one path, itself and not what it links to. Tests count these.
    public var look: @Sendable (String) -> Kind = SafePath.look
    public enum Kind: Sendable, Equatable { case missing, denied, link(String), other }

    /// `drives`: where drives that are not part of this Mac are mounted.
    public init(home: String, personal: [String] = SafePath.personal, drives: [String] = SafePath.away()) {
        let homes = Set([home, realpath(home, nil).map { p in defer { free(p) }; return String(cString: p) } ?? home])
        guarded = homes.flatMap { h in personal.map { (h + "/" + $0).lowercased() } }; self.drives = (["/Volumes"] + drives).map { $0.lowercased() }
    }
    /// From the kernel's own list, so no drive is touched.
    public static func away() -> [String] {
        let n = getfsstat(nil, 0, MNT_NOWAIT); guard n > 0 else { return [] }
        var all = Array(repeating: statfs(), count: Int(n) + 8); let got = getfsstat(&all, Int32(all.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        return all.prefix(max(0, Int(got))).filter { $0.f_flags & UInt32(MNT_LOCAL) == 0 }.map { m in withUnsafeBytes(of: m.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
    }
    public static let look: @Sendable (String) -> Kind = { p in
        var s = stat(); guard lstat(p, &s) == 0 else { return errno == EACCES || errno == EPERM ? .denied : .missing }
        guard s.st_mode & S_IFMT == S_IFLNK else { return .other }
        var b = [UInt8](repeating: 0, count: 4096); let n = readlink(p, &b, b.count); return n > 0 ? .link(String(decoding: b.prefix(n), as: UTF8.self)) : .missing
    }
    /// Why this place must not be touched. Nothing is asked of the disk.
    public func refusal(_ path: String) -> Refusal? {
        guard path.hasPrefix("/") else { return .relative }
        var p = path.lowercased(); let data = "/system/volumes/data"; if p == data { p = "/" } else if p.hasPrefix(data + "/") { p = String(p.dropFirst(data.count)) }
        func inside(_ d: String) -> Bool { p == d || p.hasPrefix(d + "/") }
        return drives.contains(where: inside) ? .drive : guarded.contains(where: inside) ? .personal : nil
    }
    /// The path with every link followed, or nil when nothing is there.
    public func resolve(_ path: String) throws(Refusal) -> String? {
        guard path.hasPrefix("/") else { throw .relative }
        var at: [String] = [], left = Array(path.split(separator: "/").map(String.init).reversed()), hops = 0
        while let c = left.popLast() {
            if c == "." { continue }; if c == ".." { _ = at.popLast(); continue }
            let p = "/" + (at + [c]).joined(separator: "/"); if let r = refusal(p) { throw r }
            switch look(p) {
            case .missing: return nil
            case .denied: throw .denied
            case .other: at.append(c)
            case .link(let to):
                hops += 1; guard hops <= 32 else { throw .loop }
                if to.hasPrefix("/") { at = [] }; left += to.split(separator: "/").map(String.init).reversed()
            }
        }
        return "/" + at.joined(separator: "/")
    }
}
