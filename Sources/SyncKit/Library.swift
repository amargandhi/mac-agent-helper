import Foundation
import HelperCore

/// The room on one drive, shared by everything this helper copies to it at the same time. Two that each fit alone may not fit together.
final class Space: Sendable {
    private let l = NSLock(), free: @Sendable () -> Int64?, floor: Int64
    private nonisolated(unsafe) var held: [String: Int64] = [:]
    init(floor: Int64, free: @escaping @Sendable () -> Int64?) { self.floor = floor; self.free = free }
    /// What is being written counts twice for a moment, once held and once on the drive. That errs on the side of room.
    func reserve(_ bytes: Int64, for what: String) throws {
        guard bytes > 0 else { return }; l.lock(); defer { l.unlock() }
        guard let f = free(), f - held.values.reduce(0, +) - bytes >= floor else { throw Stopped("The drive is down to the space it must keep free. The rest was not copied.") }
        held[what, default: 0] += bytes
    }
    func release(_ bytes: Int64, for what: String) { guard bytes > 0 else { return }; l.lock(); defer { l.unlock() }; held[what] = nil }
}

/// A chat folder on some Mac. "~/" is filled in on the Mac that owns it.
struct ChatStore: Codable, Sendable, Hashable {
    var id: String; var path: String
    static let usual: [ChatStore] = ProviderStores.usual
    static let transcripts = ProviderSpec.transcripts
    /// Whose chats these are. Both Macs must name the kind before any of it is copied.
    var kind: String { ProviderStores.kind(id) }
    static func all(_ c: Config) -> [ChatStore] {
        // Two folders can share a last name, so each id carries a short code for its whole path.
        var o = usual
        for d in c.extraClaudeConfigDirs {
            let p = (d as NSString).standardizingPath, s = ChatStore(id: [ProviderSpec.claudeProjects.id, Text.slug((p as NSString).lastPathComponent), FileCopy.short(p)].filter { !$0.isEmpty }.joined(separator: "-"), path: p + "/projects")
            if !o.contains(where: { $0.id == s.id }) { o.append(s) }
        }
        return o
    }
}
struct Tally: Sendable {
    /// `checked`: files whose two copies were both read and agree. Only a full check counts them.
    var files = 0, checked = 0, bytes: Int64 = 0, conflicts = 0, problems: [String] = [], failed = 0, left = Left()
    /// Exclusions are final. An hourly rewrite is still owed, even if every attempted copy worked.
    var incomplete: String? {
        if failed > 0 { return problems.first ?? "Not everything was copied." }
        return left.waiting > 0 ? "The copy is incomplete. Some files are waiting for their hourly copy." : nil
    }
    mutating func add(_ t: Tally) { files += t.files; checked += t.checked; bytes += t.bytes; conflicts += t.conflicts; failed += t.failed; problems += t.problems.prefix(3); left.add(t.left) }
    mutating func fail(_ e: Error) { failed += 1; if problems.count < 3 { problems.append((e as? Failure)?.message ?? String(describing: e)) } }
}

/// What was passed over on purpose, so that "synced" never claims more than it did.
struct Left: Sendable {
    var databases = 0, logins = 0, names = 0, links = 0, waiting = 0
    mutating func add(_ l: Left) { databases += l.databases; logins += l.logins; names += l.names; links += l.links; waiting += l.waiting }
    var text: String? {
        func n(_ c: Int, _ one: String, _ many: String) -> String? { c == 0 ? nil : c == 1 ? "1 \(one)" : "\(c) \(many)" }
        let out = [n(databases, "live database", "live databases"), n(logins, "file that may hold a login", "files that may hold logins"), n(links, "link", "links"), n(names, "name that cannot be copied", "names that cannot be copied")].compactMap { $0 }
        let later = n(waiting, "file that is written again each time waits for its hourly copy.", "files that are written again each time wait for their hourly copy.")
        let s = [out.isEmpty ? nil : "Not included, left out on purpose: " + out.joined(separator: ", ") + ".", later].compactMap { $0 }; return s.isEmpty ? nil : s.joined(separator: " ")
    }
}

/// Held for a whole sync, and by any copy that hung and was left behind, so that two never write at once. It ends with the process.
final class SyncLock: Sendable {
    private let fd: Int32
    init?(_ u: URL) {
        fd = open(u.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600); guard fd >= 0 else { return nil }
        for _ in 0..<20 { if flock(fd, LOCK_EX | LOCK_NB) == 0 { return }; usleep(100_000) }; return nil }        // the last one may be just ending

    deinit { if fd >= 0 { close(fd) } }
}

/// Which drives are being looked at now, and since when. While a look hangs, no other is sent after it.
final class Looks: Sendable {
    private let l = NSLock(); private nonisolated(unsafe) var out: [String: [UUID: Date]] = [:]
    func begin(_ p: String, now: Date = Date(), limit: Double = 8) -> UUID? { l.withLock { if let o = out[p]?.values.min(), now.timeIntervalSince(o) >= limit { return nil }; let id = UUID(); out[p, default: [:]][id] = now; return id } }
    func end(_ p: String, _ id: UUID) { l.withLock { out[p]?[id] = nil } }
}

/// The one place all chats end up: `<library root>/chats/<mac>/<store>/`. Each folder below `chats` is written by one Mac only.
/// An earlier version used `library`, where two Macs could write to one folder. Nothing here reads or changes that.
struct Library: Sendable {
    static let name = "chats", looks = Looks(), noting = NSLock()
    let id: String; let folder: URL; let root: URL; let floor: Int64; let onInternalDisk: Bool; let device: dev_t; var writer = "test"; var lock: SyncLock? = nil; var stages: URL? = nil
    let space: Space

    /// Nil when the owner has not chosen one. Throws a plain reason when it is chosen but cannot be used now.
    static func open(_ c: Config, base: URL, limit: Double = 8) async throws -> Library? {
        guard let rid = c.libraryRootID else { return nil }
        guard let r = c.roots.first(where: { $0.id == rid }) else { throw SyncProblem("The place chosen for chats is no longer in the list. No chats were copied.") }
        let gb = r.driveID.flatMap { c.driveLabels[$0]?.keepFreeGB } ?? c.defaultKeepFreeGB
        guard isMinimum(gb) else { throw SyncProblem("The space to keep free on \(Text.safe(r.title)) is not a number from 0 to 100,000 GB. No chats were copied. Set it again.") }
        let floor = Int64(gb * 1e9)
        // A share that has hung blocks every call on it for minutes, so look from a thread that can be left behind.
        // While one look hangs, no other is sent after it, or a share that is down for a week would hold thousands of threads.
        let slow = SyncProblem("\(Text.safe(r.title)) is not responding. No chats were copied. Check the drive.")
        guard let look = looks.begin(r.path, limit: limit) else { throw slow }
        guard let found = await within(limit, { defer { looks.end(r.path, look) }; return try Self.check(r, floor: floor, base: base) }) else { throw slow }
        return try found.get()
    }
    /// A permission request may arrive while this Mac holds the writer lock. Only read the marker.
    static func currentID(_ c: Config, limit: Double) async throws -> String? {
        guard let rid = c.libraryRootID else { return nil }
        let away = SyncProblem("The chat library could not be confirmed.")
        guard let root = c.roots.first(where: { $0.id == rid }),
              let ticket = looks.begin(root.path, limit: limit) else { throw away }
        return try await blocking(limit: limit) {
            defer { looks.end(root.path, ticket) }
            let dir = URL(fileURLWithPath: root.path).appending(path: name), mark = dir.appending(path: ".library-id")
            try mustBeFolder(dir)
            guard let seen = try FileCopy.look(mark), seen.regular, (1...1024).contains(seen.size),
                  let id = try? text(mark), !id.isEmpty else { throw away }
            return id
        }
    }
    private static func check(_ r: StorageRoot, floor: Int64, base: URL) throws -> Library {
        let fm = FileManager.default, away = SyncProblem("\(Text.safe(r.title)) is not connected. No chats were copied.")
        let parts = r.path.split(separator: "/")
        // Everything here only looks. Nothing is made, cleared or written until the drive is known to be the chosen one.
        // An unplugged drive can leave an empty folder behind. Never write into that.
        if parts.count >= 2, parts[0] == "Volumes" { guard isMountPoint("/Volumes/\(parts[1])") else { throw away } }
        guard fm.fileExists(atPath: r.path), let device = Self.device(r.path) else { throw away }
        if r.kind == .network { guard let t = fileSystem(r.path)?.type, networks.contains(t) else { throw away } }
        // Another drive can have the same name. One that does not say which it is, is not taken for the right one.
        if r.kind != .local, let want = r.driveID {
            guard let have = driveID(r.path) else { throw SyncProblem("\(Text.safe(r.title)) does not say which drive it is. No chats were copied.") }
            guard have.lowercased() == want.lowercased() else { throw away }
        }
        guard let lock = SyncLock(base.appending(path: "sync.lock")) else { throw SyncProblem("Another sync is still running on this Mac. No chats were copied.") }
        let root = URL(fileURLWithPath: r.path), folder = root.appending(path: name)
        // Where a drive was used before, an ordinary folder on this Mac's own disk is what an absent drive leaves behind, not the drive.
        let mark = folder.appending(path: ".library-id"), last = base.appending(path: "sync-library")
        // Two lines: the folder, and the library that was in it. An earlier version kept only the first.
        let before = ((try? String(contentsOf: last, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init), known = before.first == r.path
        let there = fm.fileExists(atPath: mark.path)
        if r.kind != .local, !there, known, device == Self.device(base.path) { throw away }
        // Without a drive id to go by, the library's own id is the only sign that this is the same drive.
        if r.kind != .local, r.driveID == nil, known, before.count > 1, !there || (try? text(mark)) != before[1] { throw SyncProblem("\(Text.safe(r.title)) is not the drive the chats were on, or their folder has gone. No chats were copied. Choose the folder again.") }
        try mustBeFolder(folder)
        do { try FileCopy.makeFolder(folder, on: device) } catch { throw SyncProblem("Could not write to \(Text.safe(r.title)). No chats were copied.") }
        // withoutOverwriting: if two Macs get here together, both end up reading the same one.
        if !fm.fileExists(atPath: mark.path) { try? Data(UUID().uuidString.utf8).write(to: mark, options: .withoutOverwriting) }
        guard let id = try? text(mark), !id.isEmpty else { throw SyncProblem("Could not read \(Text.safe(r.title)). No chats were copied.") }
        guard Self.device(r.path) == device, Self.device(folder.path) == device else { throw away }; if before != [r.path, id] { try Data((r.path + "\n" + id).utf8).write(to: last, options: .atomic) }
        return .init(id: id, folder: folder, root: URL(fileURLWithPath: real(r.path)), floor: floor, onInternalDisk: r.kind == .local, device: device, writer: try writer(base), lock: lock, stages: base.appending(path: "sync-stages"))
    }
    init(id: String, folder: URL, root: URL, floor: Int64, onInternalDisk: Bool, device: dev_t, writer: String = "test", lock: SyncLock? = nil, stages: URL? = nil) {
        self.id = id; self.folder = folder; self.root = root; self.floor = floor; self.onInternalDisk = onInternalDisk; self.device = device; self.writer = writer; self.lock = lock; self.stages = stages
        space = Space(floor: floor) { Self.fileSystem(root.path)?.free }
    }
    static let networks: Set<String> = ["smbfs", "nfs", "afpfs", "webdav"]
    static func isMinimum(_ gb: Double) -> Bool { Config.keepFree.contains(gb) }
    private static func text(_ u: URL) throws -> String { try String(contentsOf: u, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) }
    /// This copy of the app on this very Mac. The Mac's name is not enough: moving to a new Mac takes the settings along, and then two Macs share it.
    static func writer(_ base: URL) throws -> String {
        var id = [UInt8](repeating: 0, count: 16), wait = timespec(tv_sec: 5, tv_nsec: 0); guard gethostuuid(&id, &wait) == 0 else { throw SyncProblem("macOS did not say which Mac this is. No chats were copied. Restart this Mac.") }
        return FileCopy.short(id.map { String(format: "%02x", $0) }.joined() + " \(getuid()) " + base.path)
    }
    /// The folder for `name` that this Mac alone writes to. Creating the mark is the claim, as every drive can refuse to create a file twice.
    func claim(_ name: String) throws -> String {
        for n in [name, name + "-" + writer] {
            let dir = folder.appending(path: n), mark = dir.appending(path: ".written-by"); try stillThere(); try Self.mustBeFolder(dir)
            try FileCopy.makeFolder(dir, on: device)
            do { try Data(writer.utf8).write(to: mark, options: .withoutOverwriting) } catch let e as CocoaError where e.code == .fileWriteFileExists {}
            if try String(contentsOf: mark, encoding: .utf8) == writer { return n }
        }
        throw SyncProblem("The folder for \(name) could not be set up. None of its chats were copied.")
    }
    /// The drive may have gone away while a listing or a transfer was in progress.
    /// Check the writer and library again before issuing a receipt, even for an empty batch.
    func verifyClaim(_ name: String) throws {
        try stillThere()
        let dir = folder.appending(path: name), mark = dir.appending(path: ".written-by")
        let library = folder.appending(path: ".library-id")
        try Self.mustBeFolder(folder); try Self.mustBeFolder(dir)
        guard let l = try FileCopy.look(library), l.regular, l.dev == device, (1...1024).contains(l.size),
              let w = try FileCopy.look(mark), w.regular, w.dev == device, w.size == writer.utf8.count,
              (try? Self.text(library)) == id, (try? String(contentsOf: mark, encoding: .utf8)) == writer else {
            throw Stopped("The chat library or its writer changed. The copy could not be confirmed.")
        }
    }
    /// A link in the place of one of our folders could lead anywhere, also into somebody's own files.
    private static func mustBeFolder(_ u: URL) throws { var s = stat(); if lstat(u.path, &s) == 0, s.st_mode & S_IFMT != S_IFDIR { throw SyncProblem("Something that is not a folder is in the place of \(u.lastPathComponent). It was left alone, and no chats were copied there.") } }
    /// A chat folder that holds the library would be copied into itself, one level deeper each time.
    func isInside(_ c: Config, home: String) -> Bool {
        let me = Self.real(folder.path)
        return ChatStore.all(c).contains { let p = Self.real($0.path.hasPrefix("~/") ? home + $0.path.dropFirst(1) : $0.path); return me.isBelow(p) && !holds(URL(fileURLWithPath: p)) }
    }
    /// Is this missing because the drive behind a link on the way to it is not connected?
    static func leadsAway(_ path: String) -> Bool {
        var p = path, s = stat()
        while p != "/", !p.isEmpty { if lstat(p, &s) == 0 { return s.st_mode & S_IFMT == S_IFLNK && stat(p, &s) != 0 }; p = (p as NSString).deletingLastPathComponent }
        return false
    }
    /// The true path behind any links. Foundation's own version shortens /private/var, which breaks comparisons.
    static func real(_ p: String) -> String { guard let c = realpath(p, nil) else { return p }; defer { free(c) }; return String(cString: c) }
    static func isMountPoint(_ p: String) -> Bool { var a = stat(), b = stat(); return stat(p, &a) == 0 && stat("/Volumes", &b) == 0 && a.st_dev != b.st_dev }
    /// The lasting name of the drive that holds a folder, in the same form as DriveInfo.id. Nil if it has none.
    static func driveID(_ p: String) -> String? {
        var s = statfs(); guard statfs(p, &s) == 0 else { return nil }; func text<T>(_ t: T) -> String { withUnsafeBytes(of: t) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
        guard networks.contains(text(s.f_fstypename)) else { return (try? URL(fileURLWithPath: text(s.f_mntonname)).resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString }
        let from = text(s.f_mntfromname), share = (from.split(separator: "@").last.map(String.init) ?? from).trimmingCharacters(in: ["/"]); return "net:" + (share.removingPercentEncoding ?? share)
    }
    static func fileSystem(_ p: String) -> (type: String, free: Int64)? {
        var s = statfs(); guard statfs(p, &s) == 0 else { return nil }
        let t = withUnsafeBytes(of: s.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (t, Int64(s.f_bavail) * Int64(s.f_bsize))
    }
    func checkRoom(for bytes: Int64) throws {
        guard let free = Self.fileSystem(folder.path)?.free else { throw SyncProblem("Could not read the free space where chats are kept. Nothing was copied.") }
        guard free - bytes >= floor else { throw SyncProblem("Not enough room: \(Text.bytes(bytes)) to copy, \(Text.bytes(max(0, free - floor))) to spare. Nothing was copied.") }
    }
    static func device(_ p: String) -> dev_t? { var s = stat(); return stat(p, &s) == 0 ? s.st_dev : nil }
    /// Asked before every file. A share mounted inside the home folder leaves an ordinary folder behind when it goes,
    /// and other work (a backup, another Mac) may be using up the same space.
    func stillFits(_ bytes: Int64) throws {
        try stillThere()
        guard let free = Self.fileSystem(root.path)?.free, free - bytes >= floor else { throw Stopped("The drive is down to the space it must keep free. The rest was not copied.") }
    }
    func stillThere() throws { guard Self.device(root.path) == device else { throw Stopped("The drive was disconnected. The rest was not copied and will be tried again.") } }
    private var incoming: URL { folder.appending(path: ".incoming") }
    /// A new folder in the library for a copy on its way. It is noted on this Mac before it is made, so that only our own are ever cleared.
    func stage() throws -> URL {
        let n = writer + "-" + UUID().uuidString.lowercased(), u = incoming.appending(path: n)
        try stillThere(); Self.noting.lock(); defer { Self.noting.unlock() }
        guard let stages else { throw SyncProblem("There is nowhere to note a temporary folder. Nothing was copied.") }
        let old = (try? String(contentsOf: stages, encoding: .utf8)) ?? ""; try Data((old + "\(id)\t\(n)\n").utf8).write(to: stages, options: .atomic)
        try FileCopy.makeFolder(u, on: device); return u
    }
    /// Takes away a stage of this run once it is empty. Its note goes at the next tidy.
    func clear(_ u: URL) { rmdir(u.path) }
    /// Removes temp copies this Mac left in the library when the helper was killed. Only one sync runs at a time, so none is in use.
    /// Only folders in this Mac's own notes go. One that merely looks like ours stays.
    func tidy() {
        guard let stages, let notes = try? String(contentsOf: stages, encoding: .utf8), (try? stillThere()) != nil else { return }
        var keep: [Substring] = []
        for l in notes.split(separator: "\n") {
            let p = l.split(separator: "\t"); guard p.count == 2, p[1].hasPrefix(writer + "-"), !p[1].contains("/") else { continue }
            guard p[0] == id else { keep.append(l); continue }                      // on another drive, for when that is back
            let u = incoming.appending(path: String(p[1])); try? FileManager.default.removeItem(at: u)
            if ((try? FileCopy.look(u)) ?? nil) != nil { keep.append(l) }
        }
        try? Data(keep.map { $0 + "\n" }.joined().utf8).write(to: stages, options: .atomic)
    }
    func place(_ mac: String, _ store: String) -> URL { folder.appending(path: mac).appending(path: store) }
    func holds(_ u: URL) -> Bool { u.path == root.path || u.path.isBelow(root.path) }
}

/// Nothing more can be copied in this run.
struct Stopped: Error, CustomStringConvertible { var description: String; init(_ d: String) { description = d } }
/// Runs blocking work off the actor. A share that hangs must not leave the sync "running" for ever, so there is a generous limit.
func blocking<T: Sendable>(limit: Double = 900, _ f: @escaping @Sendable () throws -> T) async throws -> T {
    guard let r = await within(limit, f) else { throw Stopped("The drive stopped responding. The rest was not copied and will be tried again.") }
    return try r.get()
}
private final class Once: @unchecked Sendable { let l = NSLock(); var done = false; func first() -> Bool { l.lock(); defer { l.unlock() }; if done { return false }; done = true; return true } }
/// Nil if it takes longer than `seconds`. The work itself cannot be stopped, only left behind.
func within<T: Sendable>(_ seconds: Double, _ f: @escaping @Sendable () throws -> T) async -> Swift.Result<T, Error>? {
    let once = Once()
    return await withCheckedContinuation { c in
        // The timer goes as soon as the work is done: a sync of many small files would otherwise leave one behind for each, for 15 minutes.
        // Neither the timer nor the work depends on the threads that queues share: work that hangs would hold those one by one, until no time limit passed any more.
        let limit = Deadlines.shared.after(seconds) { if once.first() { c.resume(returning: nil) } }
        OwnThread.run { let r = Swift.Result { try f() }; if once.first() { Deadlines.shared.cancel(limit); c.resume(returning: r) } }
    }
}
