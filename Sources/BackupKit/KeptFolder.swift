import Foundation
import HelperCore

/// One of this Mac's three folders on a place (`history`, `core`, `originals`), held open. What is cleared goes from its place in here to `.deleted/<clear>/…` in here and back,
/// by renaming, so it takes no time and no room. No link on the way is followed.
final class KeptFolder: @unchecked Sendable {
    static let deleted = ".deleted"
    let url: URL, level: HistoryLevel; private let fd: Int32, id: (dev_t, ino_t), lock = NSLock(), kind: String; private var made = Set<String>()
    static func url(_ root: URL, _ level: HistoryLevel, _ mac: String) -> URL { root.appending(path: level.folder ?? "history").appending(path: mac) }
    /// Nil: there is none. Refused: another Mac made it, or nobody knows who.
    init?(_ root: URL, level: HistoryLevel, mac: String, writer: String) throws {
        guard component(mac), !mac.hasPrefix(".") else { throw ArchiveError.unsafePath }; let u = Self.url(root, level, mac); self.url = u; self.level = level; if absent(u) { return nil }
        try directory(root); try directory(u.deletingLastPathComponent()); try directory(u)
        fd = Darwin.open(u.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC); var i = stat(); guard fd >= 0, fstat(fd, &i) == 0 else { if fd >= 0 { close(fd) }; id = (0, 0); kind = ""; throw ArchiveError.unavailable }; id = (i.st_dev, i.st_ino); kind = OriginalsFolderOnDrive.kind(fd)
        guard (try? HeldFolder(u).read(level == .light ? "owner" : OriginalsFolderOnDrive.owner, limit: 200)) == Data(writer.utf8) else { throw ArchiveError.taken }
    }
    deinit { if fd >= 0 { close(fd) } }
    func isStill() -> Bool { var i = stat(); return lstat(url.path, &i) == 0 && i.st_dev == id.0 && i.st_ino == id.1 }

    /// The folder a path lies in, opened without following a link, and its last name. So a folder that was put in the way as a link leads nowhere.
    private func at<T>(_ path: String, make: Bool = false, _ f: (Int32, String) throws -> T) throws -> T {
        let p = OriginalsFolderOnDrive.spelled(path, on: kind).split(separator: "/", omittingEmptySubsequences: false).map(String.init); guard p.allSatisfy(component), let leaf = p.last else { throw ArchiveError.unsafePath }
        let up = p.dropLast().joined(separator: "/"); if up.isEmpty { return try f(fd, leaf) }
        // One folder after the other, each opened as what it is, so nothing is made on the other side of a link.
        if make, !lock.withLock({ made.contains(up) }) { var now = dup(fd); defer { close(now) }; for x in p.dropLast() { if mkdirat(now, x, 0o700) != 0, errno != EEXIST { throw OriginalsFolderOnDrive.why() }
            let next = openat(now, x, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC); guard next >= 0 else { throw ArchiveError.unsafePath }; close(now); now = next }; _ = lock.withLock { made.insert(up) } }
        let d = openat(fd, up, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC); guard d >= 0 else { throw errno == ENOENT ? ArchiveError.unreadable : errno == ELOOP || errno == ENOTDIR ? .unsafePath : .unavailable }; defer { close(d) }; return try f(d, leaf)
    }
    /// Whether anything has that name. A drive that does not say is not the same as nothing there.
    func has(_ path: String) throws -> Bool {
        do { return try at(path) { d, n in var i = stat(); if fstatat(d, n, &i, AT_SYMLINK_NOFOLLOW) == 0 { return true }; guard errno == ENOENT else { throw ArchiveError.unavailable }; return false } } catch ArchiveError.unreadable { guard isStill() else { throw ArchiveError.unavailable }; return false }
    }
    func data(_ path: String, limit: Int) throws -> Data {
        try at(path) { d, n in let f = openat(d, n, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC); guard f >= 0 else { throw errno == ENOENT ? ArchiveError.unreadable : errno == ELOOP ? .unsafePath : .unavailable }; let h = FileHandle(fileDescriptor: f, closeOnDealloc: true); _ = fcntl(f, F_NOCACHE, 1)
            var i = stat(); guard fstat(f, &i) == 0, i.st_mode & S_IFMT == S_IFREG, i.st_size <= limit else { throw ArchiveError.unsafePath }; do { return try h.readToEnd() ?? Data() } catch { throw ArchiveError.unavailable } }
    }
    /// All of a file, a piece at a time. It throws at the end when it was not the file our list has.
    func read(_ path: String, bytes: Int64, sum: String, _ put: (Data) throws -> Void) throws {
        try at(path) { d, n in let f = openat(d, n, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC); guard f >= 0 else { throw ArchiveError.unreadable }; let h = FileHandle(fileDescriptor: f, closeOnDealloc: true); _ = fcntl(f, F_NOCACHE, 1)
            var i = stat(); guard fstat(f, &i) == 0, i.st_mode & S_IFMT == S_IFREG, i.st_size == bytes else { throw ArchiveError.unsafePath }; var all = RunningHash()
            while let x = try autoreleasepool(invoking: { try h.read(upToCount: 1 << 20) }), !x.isEmpty { x.withUnsafeBytes { all.add($0) }; try put(x) }; guard all.text == sum else { throw ArchiveError.corrupt } }
    }
    enum Fit { case yes, missing, other }
    /// Whether it is that very file: a plain one, as long as our list says, with the sum our list has.
    func fits(_ path: String, bytes: Int64, sum: String) throws -> Fit {
        try at(path) { d, n in var i = stat(); guard fstatat(d, n, &i, AT_SYMLINK_NOFOLLOW) == 0 else { if errno == ENOENT { return .missing }; throw ArchiveError.unavailable }; guard i.st_mode & S_IFMT == S_IFREG, i.st_size == bytes else { return .other }
            let f = openat(d, n, O_RDONLY | O_NOFOLLOW | O_CLOEXEC); guard f >= 0 else { throw ArchiveError.unavailable }; defer { close(f) }; _ = fcntl(f, F_NOCACHE, 1); var h = RunningHash(); let room = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 20, alignment: 16); defer { room.deallocate() }
            while true { let k = Darwin.read(f, room.baseAddress!, room.count); if k < 0, errno == EINTR { continue }; guard k >= 0 else { throw ArchiveError.unavailable }; if k == 0 { break }; h.add(UnsafeRawBufferPointer(rebasing: room[..<k])) }
            return h.text == sum ? .yes : .other }
    }
    /// Never over anything.
    func move(_ a: String, to b: String) throws {
        try at(a) { x, m in try at(b, make: true) { y, n in
            if renameatx_np(x, m, y, n, UInt32(RENAME_EXCL)) == 0 { return }; guard errno == ENOTSUP || errno == EINVAL else { throw OriginalsFolderOnDrive.why() }
            let f = openat(y, n, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600); guard f >= 0 else { throw OriginalsFolderOnDrive.why() }; close(f)      // a drive that cannot do it in one step
            guard renameat(x, m, y, n) == 0 else { let e = OriginalsFolderOnDrive.why(); var i = stat(); if fstatat(y, n, &i, AT_SYMLINK_NOFOLLOW) == 0, i.st_size == 0 { unlinkat(y, n, 0) }; throw e } } }
    }
    /// Only from the folder of deleted things: nothing else is ever deleted through here.
    func delete(_ path: String) throws { guard path.hasPrefix(Self.deleted + "/") else { throw ArchiveError.unsafePath }; try at(path) { d, n in guard unlinkat(d, n, 0) == 0 || errno == ENOENT else { throw ArchiveError.unavailable } } }
    /// Folders that hold nothing any more, from the innermost out. `top` itself goes too.
    func tidy(_ top: String) {
        guard let w = FileManager.default.enumerator(atPath: url.appending(path: top).path) else { return }; var all: [String] = [top]
        while let p = w.nextObject() as? String { if w.fileAttributes?[.type] as? FileAttributeType == .typeDirectory { all.append(top + "/" + p) } }
        for p in all.sorted(by: { $0.count > $1.count }) { _ = try? at(p) { d, n in unlinkat(d, n, AT_REMOVEDIR) } }
    }
    /// Files in here that `known` does not name. Our own marks and the list do not count.
    func strangers(_ known: Set<String>) -> Int {
        guard let w = FileManager.default.enumerator(atPath: url.path) else { return 0 }; var n = 0
        while let p = w.nextObject() as? String { if p == Self.deleted || p == OriginalsFolderOnDrive.partial { w.skipDescendants(); continue }
            let leaf = (p as NSString).lastPathComponent; guard w.fileAttributes?[.type] as? FileAttributeType != .typeDirectory, !["owner", ".owner", ".DS_Store", OriginalsFolderOnDrive.list].contains(p), !leaf.hasPrefix("._"), leaf != ".DS_Store" else { continue }
            if !known.contains(p.precomposedStringWithCanonicalMapping) { n += 1 } }
        return n
    }
}
