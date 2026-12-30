import Foundation
import HelperCore

/// What each tool keeps on disk that is safe to move, and what is not.
public struct StoreCatalog: Sendable {
    public var home: String
    public init(home: String = NSHomeDirectory()) { self.home = home }
    static let known: [(id: String, tool: Provider, title: String, rel: String, stays: String)] = [
        ("claude-projects", .claude, "Claude chats", ".claude/projects", "Claude's login and settings stay on this Mac."),
        ("claude-file-history", .claude, "Claude file history", ".claude/file-history", "Claude's login and settings stay on this Mac."),
        ("codex-sessions", .codex, "Codex chats", ".codex/sessions", "Codex's databases, login and settings stay on this Mac. A live database can be damaged on a network drive."),
        ("codex-archive", .codex, "Codex archived chats", ".codex/archived_sessions", "Codex's databases, login and settings stay on this Mac. A live database can be damaged on a network drive."),
        ("codex-images", .codex, "Codex pictures", ".codex/generated_images", "Codex's databases, login and settings stay on this Mac."),
        ("antigravity-brain", .antigravity, "Antigravity work files", ".gemini/antigravity/brain", "Antigravity's chats are live databases, so they stay on this Mac with its login and settings."),
        ("antigravity-cli-brain", .antigravity, "Antigravity command work files", ".gemini/antigravity-cli/brain", "Antigravity's chats are live databases, so they stay on this Mac with its login and settings."),
        ("antigravity-recordings", .antigravity, "Antigravity recordings", ".gemini/antigravity/browser_recordings", "Antigravity's chats are live databases, so they stay on this Mac."),
    ]
    func stays(_ id: String) -> String { Self.known.first { id == $0.id || id.hasPrefix($0.id + "@") }?.stays ?? "" }
    /// Every folder there could be. The ones the owner added may be on a drive, so nothing is looked at here.
    func candidates(extraClaude: [(path: String, names: FolderNames)]) -> (own: [StoreSpec], added: [StoreSpec]) {
        var out: [StoreSpec] = []
        for (dir, names) in extraClaude {
            let d = (dir as NSString).expandingTildeInPath
            guard d.hasPrefix("/"), URL(fileURLWithPath: d).standardizedFileURL.path != home + "/.claude" else { continue }
            let name = Text.safe((d as NSString).lastPathComponent, max: 30)
            out.append(.init(id: "claude-projects@" + names.storage, tool: .claude, title: "Claude chats (\(name))", path: d + "/projects"))
        }
        return (Self.known.map { StoreSpec(id: $0.id, tool: $0.tool, title: $0.title, path: home + "/" + $0.rel) }, out)
    }
    /// Live databases, sockets and lock files must never go to another drive.
    static func isLive(_ rel: String, _ e: Entry) -> Bool {
        if e.kind == .other { return true }; guard e.kind == .file else { return false }
        let n = (rel as NSString).lastPathComponent.lowercased()
        return [".db", ".db3", ".sqlite", ".sqlite3", ".vscdb", "-wal", "-shm", "-journal", ".sock"].contains { n.hasSuffix($0) }
    }
    /// Names that may hold a login, as in docs/CONTRACT.md. These are never opened. A chat is known by its id, so its name says nothing.
    static func isPrivate(_ rel: String, _ e: Entry) -> Bool {
        let parts = rel.lowercased().split(separator: "/"), n = parts.last ?? ""
        if parts.contains("secrets") { return true }; guard e.kind != .dir else { return false }
        if PrivateNames.has(String(n)) || n == "auth.json" || [".credentials", ".env"].contains(where: { n.hasPrefix($0) }) || [".pem", ".key"].contains(where: { n.hasSuffix($0) }) { return true }
        return !FS.isLines(String(n)) && ["token", "credential", "secret"].contains { n.contains($0) }
    }
    /// Why a folder may not be moved, from what is in it. Asked for the plan and again at every pass, because files appear while a copy runs.
    static func barrier(_ all: [(rel: String, e: Entry)], in f: Folder, tool: String, mixesCapitals: Bool) -> String? {
        let live = all.filter { isLive($0.rel, $0.e) }, secret = all.filter { isPrivate($0.rel, $0.e) }
        if let b = live.first { return "It holds \(live.count) live database or socket files, such as \(Text.safe((b.rel as NSString).lastPathComponent, max: 40)). Those can be damaged by moving." }
        if !secret.isEmpty { return "It holds \(secret.count) files with names that logins have, such as auth.json, .env, a secrets folder or a name with “token” in it. Those are never opened or copied. Keep them somewhere else first." }
        for (rel, e) in all where e.kind == .link {
            guard let to = FS.readlink(rel, in: f) else { return "It holds a link that could not be read (\(Text.safe(rel, max: 60)))." }
            if leaves(rel, to) || f.path != tool && (to + "/").hasPrefix(f.path + "/") { return "It holds a link (\(Text.safe(rel, max: 60))) that would open something else from the new place." }
        }
        if mixesCapitals, let x = Probe.caseClash(all).first { return "Two names differ only in capital letters (\(Text.safe(x, max: 60))), and the new place would mix them up." }
        return nil
    }
    /// A relative link that goes up out of the folder. One that goes down and then up again may pass through another link, so it counts too.
    static func leaves(_ rel: String, _ to: String) -> Bool {
        guard !to.hasPrefix("/") else { return false }; var depth = rel.split(separator: "/").count - 1, down = false
        for p in to.split(separator: "/") where p != "." { if p == ".." { depth -= 1; if down || depth < 0 { return true } } else { down = true } }
        return false
    }
}

struct Mount: Sendable { var point: String; var from: String; var type: String; var free: Int64
    var isOurs: Bool { type == "apfs" || type == "hfs" }
    var isNetwork: Bool { ["smbfs", "nfs", "afpfs", "webdav"].contains(type) } }

private typealias VolumeInfo = statfs
enum Mounts {
    private static func text<T>(_ t: T) -> String { var t = t; return withUnsafeBytes(of: &t) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
    private static func make(_ s: VolumeInfo) -> Mount { Mount(point: text(s.f_mntonname), from: text(s.f_mntfromname), type: text(s.f_fstypename), free: Int64(s.f_bavail) * Int64(s.f_bsize)) }
    static func at(_ p: String) -> Mount? { var s = VolumeInfo(); return statfs(p, &s) == 0 ? make(s) : nil }
    /// The nearest folder that exists, going up.
    static func holding(_ p: String) -> Mount? { var x = p; while x != "/" && !x.isEmpty { if let m = at(x) { return m }; x = (x as NSString).deletingLastPathComponent }; return at("/") }
    static func all() -> [Mount] {   // cached table: asking does not touch a hung drive
        let n = getfsstat(nil, 0, MNT_NOWAIT); guard n > 0 else { return [] }
        var a = [VolumeInfo](repeating: VolumeInfo(), count: Int(n) + 4); let got = getfsstat(&a, Int32(a.count * MemoryLayout<VolumeInfo>.stride), MNT_NOWAIT)
        return a.prefix(Int(max(0, got))).map(make)
    }
    /// The lasting name of the drive a mount belongs to, in the same form as DriveInfo.id.
    static func identity(_ m: Mount) -> String? {
        if m.isNetwork { let share = m.from.split(separator: "@").last.map(String.init) ?? m.from; let t = share.trimmingCharacters(in: ["/"]); return "net:" + (t.removingPercentEncoding ?? t) }
        return (try? URL(fileURLWithPath: m.point).resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
    }
    /// Is this very drive attached? Never true for an empty folder left where a drive used to be, or for another drive under the same name.
    static func attached(_ r: StorageRoot) -> Bool {
        guard let m = holding(r.path) else { return false }
        let here = switch r.kind {
        case .network: m.isNetwork
        case .external: m.point.hasPrefix("/Volumes/") && (r.path + "/").hasPrefix(m.point + "/")
        case .local: !r.path.hasPrefix("/Volumes/") || m.point.hasPrefix("/Volumes/")
        }
        guard here, r.kind != .local, let id = r.driveID else { return here }
        return identity(m)?.lowercased() == id.lowercased()
    }
    /// The same drive under another name, for example /Volumes/Archive-1.
    static func moved(_ r: StorageRoot) -> String? {
        guard r.kind != .local, let id = r.driveID else { return nil }
        let parts = r.path.split(separator: "/").map(String.init); guard parts.count >= 2, parts[0] == "Volumes" else { return nil }
        let rest = parts.dropFirst(2).joined(separator: "/")
        for m in all() where m.point.hasPrefix("/Volumes/") {
            let hit = m.isNetwork == id.hasPrefix("net:") && identity(m)?.lowercased() == id.lowercased()
            let p = m.point + (rest.isEmpty ? "" : "/" + rest); if hit, p != r.path { return p }
        }
        return nil
    }
}

/// Tries the target for real, in a small folder of its own that is removed afterwards.
enum Probe {
    static let odd = Set(":*?\"<>|\\")
    /// True of SMB drives. Good for backups and synced copies; not for chats that are in use.
    static let noSafeRename = "This drive can hold backups and copies, but not chats in use: it cannot rename a file without a risk of replacing another."
    static func test(_ folder: String, names: [String]) throws -> [String] {
        let d = folder + "/.agenthelper-test-" + UUID().uuidString.prefix(8); try FS.mkdir(d); defer { try? FileManager.default.removeItem(atPath: d) }
        var bad: [String] = []; let body = Data("agent helper test\n".utf8)
        func put(_ n: String) throws { try body.withUnsafeBytes { try File(d + "/" + n, O_WRONLY | O_CREAT | O_EXCL).write($0, at: 0) } }
        try put("a"); guard try Hash.file(d + "/a", noCache: true).size == Int64(body.count) else { return ["A test file did not read back from this drive."] }
        FS.setDates(d + "/a", mtime: 1_700_000_001_000_000_000)
        if let m = try FS.look(d + "/a")?.mtime, !FS.datesMatch(m, 1_700_000_001_000_000_000, within: 2_000_000_000) { bad.append("This drive does not keep file dates.") }
        do { try FS.mkdir(d + "/x"); try FS.renameNew(d + "/x", d + "/y"); try FS.renameNew(d + "/a", d + "/b") } catch { bad.append(noSafeRename) }
        // Real names that contain unusual characters, in the shape the tools use them.
        for n in names.prefix(40) { do { try put(n); guard try FileManager.default.contentsOfDirectory(atPath: d).contains(where: { $0.precomposedStringWithCanonicalMapping == n.precomposedStringWithCanonicalMapping }) else { throw PosixError(op: "Name", path: n, no: EINVAL) } } catch { bad.append("This drive cannot hold the file name \"\(Text.safe(n, max: 60))\".") } }
        return bad
    }
    static func oddNames(_ all: [(rel: String, e: Entry)]) -> [String] {
        Array(Set(all.map { ($0.rel as NSString).lastPathComponent }.filter { n in n.contains { odd.contains($0) } || n.hasSuffix(".") || n.hasSuffix(" ") || n.utf8.count > 240 })).sorted()
    }
    static func caseClash(_ all: [(rel: String, e: Entry)]) -> [String] {
        var seen: [String: String] = [:], out: [String] = []
        for x in all { let k = x.rel.precomposedStringWithCanonicalMapping.lowercased(); if seen[k] != nil { out.append(x.rel) } else { seen[k] = x.rel } }
        return out
    }
}

/// A copy is tied to the drive it started on, not to a path that may later mean something else.
struct Bound: Sendable {
    let root: StorageRoot?, dir: String, dev: Int32, floor: Int64
    init(_ r: StorageRoot?, dir: String, floor: Int64) throws {
        if let r, !Mounts.attached(r) { throw oops(.notMet, "\(r.title) is not connected.") }
        guard let e = try FS.look(dir), e.kind == .dir else { throw oops(.notMet, "The folder on \(r?.title ?? "this Mac") is not there.") }
        root = r; self.dir = dir; dev = e.dev; self.floor = floor
    }
    func check(writing: Bool = true, adding: Int64 = 0) throws {
        if let root, !Mounts.attached(root) { throw oops(.notMet, "\(root.title) is no longer connected.") }
        guard try FS.look(dir)?.dev == dev else { throw oops(.notMet, "\(root?.title ?? "The disk") changed while it was being used.") }
        if writing, floor > 0, let m = Mounts.at(dir), m.free - adding < floor { throw oops(.notMet, "\(root?.title ?? "This Mac") has \(Text.bytes(m.free)) free, and \(Text.bytes(floor)) must be kept free.") }
    }
}

/// Asks the system which programs of this user have files open.
/// The system itself waits if any program has a file open on a hung share, so the question has its own deadline. No answer is never taken for "none".
enum OpenFiles {
    private final class Ask: @unchecked Sendable { let lock = NSLock(), done = DispatchSemaphore(value: 0); var answer: [Use]?, ended = false, late = false }
    private static let gate = NSLock(); nonisolated(unsafe) private static var stuck = 0
    /// nil if it could not be found out.
    static func under(_ folder: String, writing: Bool, within: TimeInterval = 5) -> [Use]? {
        guard gate.withLock({ stuck }) == 0 else { return nil }        // one unanswered question is enough
        let a = Ask()
        Thread.detachNewThread {
            let r = scan(folder, writing: writing)
            a.lock.withLock { a.answer = r; a.ended = true; if a.late { gate.withLock { stuck -= 1 } } }; a.done.signal()
        }
        _ = a.done.wait(timeout: .now() + within)
        return a.lock.withLock { if !a.ended { a.late = true; gate.withLock { stuck += 1 } }; return a.answer }
    }
    struct Use: Sendable { var pid: Int32; var name: String; var path: String }
    private static func scan(_ folder: String, writing: Bool) -> [Use]? {
        let real = (try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath ?? folder
        let need = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0); guard need > 0 else { return nil }
        var pids = [Int32](repeating: 0, count: Int(need) / 4 + 256); let got = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(pids.count * 4)); guard got > 0 else { return nil }
        var out: [Use] = []; let each = MemoryLayout<proc_fdinfo>.stride
        for pid in pids.prefix(Int(got) / 4) where pid > 0 {
            var size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0); if size <= 0 { continue }
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / each + 64); size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * each)); if size <= 0 { continue }
            for fd in fds.prefix(Int(size) / each) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                var v = vnode_fdinfowithpath(); guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &v, Int32(MemoryLayout<vnode_fdinfowithpath>.size)) > 0 else { continue }
                if writing, v.pfi.fi_openflags & UInt32(FWRITE) == 0 { continue }
                let p = withUnsafeBytes(of: &v.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                if p.hasPrefix(real + "/") || p.hasPrefix(folder + "/") { out.append(Use(pid: pid, name: name(pid), path: p)) }
            }
        }
        return out
    }
    private static func name(_ pid: Int32) -> String {
        var b = [CChar](repeating: 0, count: 4096); let p = proc_pidpath(pid, &b, 4096) > 0 ? String(cString: b) : "", low = p.lowercased()
        for (k, v) in [("claude", "Claude"), ("codex", "Codex"), ("antigravity", "Antigravity")] where low.contains(k) { return v }
        return p.isEmpty ? "a program" : Text.safe((p as NSString).lastPathComponent, max: 30)
    }
    /// "Codex (2) and Claude"
    static func names(_ u: [Use]) -> String {
        let by = Dictionary(grouping: u, by: \.name).mapValues { Set($0.map(\.pid)).count }.sorted { $0.key < $1.key }.prefix(4).map { $0.value > 1 ? "\($0.key) (\($0.value))" : $0.key }
        return by.count < 2 ? by.first ?? "" : by.dropLast().joined(separator: ", ") + " and " + by.last!
    }
}
