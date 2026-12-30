import CommonCrypto
import Foundation
import HelperCore
import Synchronization

/// A fingerprint that can be put down and picked up again, so that a file that grew needs only its new bytes read back.
struct RunningHash {
    private var c = CC_SHA256_CTX()
    init() { CC_SHA256_Init(&c) }
    init?(_ saved: Data) { guard saved.count == MemoryLayout<CC_SHA256_CTX>.size else { return nil }; _ = withUnsafeMutableBytes(of: &c) { saved.copyBytes(to: $0) } }
    mutating func add(_ p: UnsafeRawBufferPointer) { var at = 0; while at < p.count { let n = min(p.count - at, 1 << 30); CC_SHA256_Update(&c, p.baseAddress! + at, CC_LONG(n)); at += n } }
    mutating func add(_ d: Data) { d.withUnsafeBytes { add($0) } }
    var state: Data { withUnsafeBytes(of: c) { Data($0) } }
    var text: String { var k = c, out = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH)); CC_SHA256_Final(&out, &k); return out.map { String(format: "%02x", $0) }.joined() }
}

/// What is known of one saved file. `src`: how much of the original is in it. `dst`: how long it is on the drive. The two differ only where logins were masked.
struct SavedOriginal: Codable, Sendable, Equatable {
    var mark: String, src: Int64, srcSum: String, dst: Int64, dstSum: String, state: Data, at: Double, modified: Double
    /// The fingerprint of its last 64 KB on the drive, looked at again before anything is put after it.
    var tail: String
    /// False: the last line had no end yet, so what follows cannot simply be put after it.
    var isWhole = true
    /// Looked at and not saved, and why. Then nothing is on the drive under this name.
    var left: String? = nil
    /// When all of it was last read from the drive and matched. Nil: when it was saved. Empty `mark`: what is on the drive is not what was written.
    var looked: Double? = nil
    var packedRule: Int? = nil
    /// The original as it is now cannot be saved, and why. What is on the drive is the one before, and stays on the list.
    var refused: String? = nil, refusedWhy: String? = nil
    var lastRead: Double { looked ?? at }
}

struct LastStretch { static let length = 65536; private(set) var d = Data()
    mutating func add(_ p: UnsafeRawBufferPointer) { if p.count >= Self.length { d = Data(p.suffix(Self.length)) } else { d.append(contentsOf: p); if d.count > Self.length * 4 { d = Data(d.suffix(Self.length)) } } }
    var text: String { digest(Data(d.suffix(Self.length))) } }

/// The readable folder of this Mac, held open. Every path is looked up from here and no link on the way is followed, so nothing lands in another folder that takes its name.
final class OriginalsFolderOnDrive: @unchecked Sendable {
    let url: URL; private let fd: Int32, id: (dev_t, ino_t), lock = NSLock(), kind: String; private var made = Set<String>(), isLeft = false
    static let partial = ".partial", list = "files.jsonl", owner = ".owner"
    // Several threads write at once, and the one that looks whether anything still moves reads meanwhile. shared: taken over as a clone, so it takes no more space than the tool's own file
    private var counts = (sent: Int64(0), shared: Int64(0), looked: Int64(0))
    var sent: Int64 { lock.withLock { counts.sent } }; var shared: Int64 { lock.withLock { counts.shared } }; var looked: Int64 { lock.withLock { counts.looked } }

    /// Made when it is not there. One that another Mac made, or that nobody marked and that holds something, is refused.
    init(_ root: URL, level: HistoryLevel, mac: String, writer: String) throws {
        guard let top = level.folder, component(mac), !mac.hasPrefix(".") else { throw ArchiveError.unsafePath }; guard !writer.isEmpty else { throw ArchiveError.unavailable }
        try directory(root); let a = root.appending(path: top), b = a.appending(path: mac); try directory(a, create: true); try directory(b, create: true); url = b
        fd = Darwin.open(b.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC); var i = stat(); guard fd >= 0, fstat(fd, &i) == 0 else { if fd >= 0 { close(fd) }; id = (0, 0); kind = ""; throw ArchiveError.unavailable }; id = (i.st_dev, i.st_ino); kind = Self.kind(fd)
        let held = try HeldFolder(b)
        // The power went between making the mark and writing it. With nothing saved beside it, it is nobody's.
        if held.has(Self.owner), try held.read(Self.owner, limit: 200).isEmpty, try FileManager.default.contentsOfDirectory(atPath: b.path).allSatisfy({ [Self.owner, Self.partial, ".DS_Store"].contains($0) || $0.hasPrefix("._") }) { unlinkat(fd, Self.owner, 0) }
        if !held.has(Self.owner) { guard try FileManager.default.contentsOfDirectory(atPath: b.path).allSatisfy({ $0.hasPrefix(".") }) else { throw ArchiveError.taken }; try held.create(Self.owner, Data(writer.utf8)) }
        guard try held.read(Self.owner, limit: 200) == Data(writer.utf8) else { throw ArchiveError.taken }
        fchmod(fd, 0o700)
        // What was never finished has a name of ours in a folder of ours, and nothing else is in there.
        if mkdirat(fd, Self.partial, 0o700) != 0 { guard errno == EEXIST, let i = info(Self.partial), i.st_mode & S_IFMT == S_IFDIR else { throw ArchiveError.unsafePath }
            for n in (try? FileManager.default.contentsOfDirectory(atPath: b.appending(path: Self.partial).path)) ?? [] where UUID(uuidString: n) != nil { unlinkat(fd, Self.partial + "/" + n, 0) } }
    }
    deinit { if fd >= 0 { close(fd) } }
    /// A run gave up on this folder because the drive did not answer. What still hangs in a call must not change anything when it comes back: the next run may be at the same files by then.
    func leave() { lock.withLock { isLeft = true } }
    private var wasLeft: Bool { lock.withLock { isLeft } }
    func isStill() -> Bool { var i = stat(); return !wasLeft && lstat(url.path, &i) == 0 && i.st_dev == id.0 && i.st_ino == id.1 }

    /// macOS keeps the names of a Windows share with each accent as a letter of its own. Asked with the other spelling, it finds a file while it is new and says a few seconds later that there is none.
    static func spelled(_ path: String, on kind: String) -> String { kind == "smbfs" && !path.utf8.allSatisfy { $0 < 128 } ? String(cString: FileManager.default.fileSystemRepresentation(withPath: path)) : path }
    static func kind(_ fd: Int32) -> String { var s = statfs(); return fstatfs(fd, &s) == 0 ? withUnsafeBytes(of: &s.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } : "" }
    private func there(_ path: String) -> String { Self.spelled(path, on: kind) }

    private func open(_ path: String, _ flags: Int32) throws -> Int32 {
        guard path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ component(String($0)) }) else { throw ArchiveError.unsafePath }
        let f = openat(fd, there(path), flags | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600); guard f >= 0 else { throw Self.why() }; return f
    }
    static func why() -> ArchiveError { switch errno { case ENOSPC, EDQUOT: .full; case EEXIST: .exists; case ENOENT: .unreadable; case ELOOP: .unsafePath; case EINVAL, EILSEQ, ENAMETOOLONG: .nameless; default: .unavailable } }
    func info(_ path: String) -> stat? { var i = stat(); return fstatat(fd, there(path), &i, AT_SYMLINK_NOFOLLOW) == 0 ? i : nil }
    /// Certainly not there. A drive that gives no answer says nothing.
    func isGone(_ path: String) -> Bool { var i = stat(); return fstatat(fd, there(path), &i, AT_SYMLINK_NOFOLLOW) != 0 && (errno == ENOENT || errno == ENOTDIR) }
    /// How long each file is, -1 when it is certainly not there, nil when the drive did not say. A share answers each question late, so a few are asked at once.
    func lengths(_ paths: [String], lanes: Int, stops: @Sendable () -> Bool) -> [Int64?] {
        let out = Mutex([Int64?](repeating: nil, count: paths.count)), lanes = max(1, min(lanes, paths.count))
        DispatchQueue.concurrentPerform(iterations: lanes) { l in for n in stride(from: l, to: paths.count, by: lanes) { if stops() { return }
            let p = there(paths[n]); var i = stat(); let is0 = fstatat(fd, p, &i, AT_SYMLINK_NOFOLLOW) == 0, why = errno; let k: Int64? = is0 ? i.st_size : why == ENOENT || why == ENOTDIR ? -1 : nil; out.withLock { $0[n] = k } } }
        return out.withLock { $0 }
    }
    private func parents(_ path: String) throws {
        var now = ""; for p in path.split(separator: "/").dropLast() { now += (now.isEmpty ? "" : "/") + p; if lock.withLock({ made.contains(now) }) { continue }
            if mkdirat(fd, there(now), 0o700) != 0, errno != EEXIST { throw Self.why() }; guard let i = info(now), i.st_mode & S_IFMT == S_IFDIR else { throw ArchiveError.unsafePath }; _ = lock.withLock { made.insert(now) } }
    }
    private func put(_ f: Int32, _ d: UnsafeRawBufferPointer) throws { guard !wasLeft else { throw ArchiveError.unavailable }; var at = 0; while at < d.count { let n = Darwin.write(f, d.baseAddress! + at, d.count - at); if n < 0, errno == EINTR { continue }; guard n > 0 else { throw Self.why() }; at += n }; lock.withLock { counts.sent += Int64(d.count) } }
    /// The time can come from another Mac. One that is no time is left out.
    private static func date(_ f: Int32, _ modified: Double) { guard modified.isFinite, abs(modified) < 1e11 else { return }; var t = [timespec(tv_sec: Int(modified), tv_nsec: Int((modified - modified.rounded(.down)) * 1e9)), timespec(tv_sec: Int(modified), tv_nsec: Int((modified - modified.rounded(.down)) * 1e9))]; futimens(f, &t) }
    /// Reads from the drive, not from memory.
    private func back(_ path: String, from: Int64, into h: inout RunningHash) throws -> Int64 {
        let f = try open(path, O_RDONLY); defer { close(f) }; forget(f); guard lseek(f, from, SEEK_SET) == from else { throw ArchiveError.unavailable }
        let room = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 20, alignment: 16); defer { room.deallocate() }; var n: Int64 = 0
        while true { let k = Darwin.read(f, room.baseAddress!, room.count); if k < 0, errno == EINTR { continue }; guard k >= 0 else { throw ArchiveError.unavailable }; if k == 0 { return n }; h.add(UnsafeRawBufferPointer(rebasing: room[..<k])); n += Int64(k) }
    }
    func sum(_ path: String) throws -> (text: String, state: Data, size: Int64) { var h = RunningHash(); let n = try back(path, from: 0, into: &h); return (h.text, h.state, n) }

    /// The power went after the old file moved and before its new name was noted.
    func before(_ path: String, _ was: SavedOriginal, excluding listed: Set<String>) throws -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let file = parts.last, parts.allSatisfy({ component(String($0)) }) else { throw ArchiveError.unsafePath }
        let parent = parts.dropLast().joined(separator: "/"), prefix = file + ".before-"
        let f = openat(fd, there(parent.isEmpty ? "." : parent), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard f >= 0 else { if errno == ENOENT || errno == ENOTDIR { return nil }; throw Self.why() }
        guard let d = fdopendir(f) else { let e = Self.why(); close(f); throw e }; defer { closedir(d) }
        while true {
            errno = 0; guard let p = readdir(d) else { guard errno == 0 else { throw Self.why() }; return nil }
            let n = Int(p.pointee.d_namlen); guard let leaf = withUnsafeBytes(of: &p.pointee.d_name, { String(bytes: $0.prefix(n), encoding: .utf8) }), leaf.hasPrefix(prefix) else { continue }
            let name = parent.isEmpty ? leaf : parent + "/" + leaf; if listed.contains(name) { continue }
            var i = stat(); guard fstatat(f, there(leaf), &i, AT_SYMLINK_NOFOLLOW) == 0 else { throw Self.why() }
            guard i.st_mode & S_IFMT == S_IFREG, i.st_size == was.dst else { continue }
            let x = try sum(name); if x.size == was.dst, x.text == was.dstSum { return name }
        }
    }

    /// A whole file: written under a name nobody reads, sent to the disk, read back, compared, and only then given its own name.
    /// What had that name before keeps standing beside it, under its name and the moment it was put aside. Nothing is written over. Returns the older one's new name.
    /// `clone`: the open original, when what is written is that very file. On one APFS disk the two then share their blocks. It is read and compared all the same.
    func place(_ path: String, modified: Double, stamp: Date, clone: Int32? = nil, _ write: ((UnsafeRawBufferPointer) throws -> Void) throws -> Void) throws -> (size: Int64, sum: String, state: Data, tail: String, aside: String?) {
        let temp = Self.partial + "/" + UUID().uuidString, isClone = share(clone, temp), f = try open(temp, isClone ? O_WRONLY : O_WRONLY | O_CREAT | O_EXCL); var isOpen = true, landed = false; defer { if isOpen { close(f) }; if !landed { unlinkat(fd, temp, 0) } }
        var h = RunningHash(), n: Int64 = 0, last = LastStretch(); try write { d in h.add(d); last.add(d); n += Int64(d.count); if !isClone { try self.put(f, d) } }
        if isClone { fchmod(f, 0o600); guard ftruncate(f, n) == 0 else { throw Self.why() }; lock.withLock { counts.shared += n } }          // what the tool wrote since belongs to the next time
        guard fsync(f) == 0 else { throw Self.why() }; _ = fcntl(f, F_BARRIERFSYNC); isOpen = false; guard close(f) == 0 else { throw Self.why() }
        var b = RunningHash(); guard try back(temp, from: 0, into: &b) == n, b.text == h.text, isStill() else { throw isClone ? ArchiveError.changed : .corrupt }
        let g = try open(temp, O_WRONLY); Self.date(g, modified); close(g)              // after the reading back, and on a network drive only this lasts
        try parents(path); var aside: String?
        if info(path) != nil {
            // The same bytes, saved before and not written down: a run that was cut off.
            if let i = info(path), i.st_size == n, try sum(path).text == h.text { return (n, h.text, h.state, last.text, nil) }
            let day = DateFormatter(); day.locale = Locale(identifier: "en_US_POSIX"); day.timeZone = TimeZone(identifier: "UTC"); day.dateFormat = "yyyyMMdd'T'HHmmss'Z'"; let s = path + ".before-" + day.string(from: stamp)
            var k = 1, name = s; while info(name) != nil { k += 1; name = s + "-\(k)" }; try move(path, to: name); aside = name
        }
        try move(temp, to: path); landed = true; return (n, h.text, h.state, last.text, aside)
    }
    private func move(_ a: String, to b: String) throws {
        let a = there(a), b = there(b); if renameatx_np(fd, a, fd, b, UInt32(RENAME_EXCL)) == 0 { return }; guard errno == ENOTSUP || errno == EINVAL else { throw Self.why() }
        // A drive that cannot do it in one step can still refuse to make a file twice. Only the empty one made here is replaced.
        let f = try open(b, O_WRONLY | O_CREAT | O_EXCL); close(f); guard renameat(fd, a, fd, b) == 0 else { let e = Self.why(); if let i = info(b), i.st_size == 0 { unlinkat(fd, b, 0) }; throw e }
    }
    /// Puts new bytes after what is there. Whatever goes wrong, the file is as long again as it was, now or at the next run.
    func extend(_ path: String, _ was: SavedOriginal, modified: Double, _ write: ((UnsafeRawBufferPointer) throws -> Void) throws -> Void) throws -> (size: Int64, sum: String, state: Data, tail: String) {
        guard var h = RunningHash(was.state), h.text == was.dstSum, var back = RunningHash(was.state) else { throw ArchiveError.corrupt }
        let f = try open(path, O_RDWR); var isOpen = true, fine = false; defer { if isOpen { if !fine, !wasLeft { ftruncate(f, was.dst); fsync(f) }; close(f) } }
        let k = min(LastStretch.length, Int(was.dst)); var old = [UInt8](repeating: 0, count: k), at = 0, last = LastStretch(); forget(f)
        while at < k { let got = old.withUnsafeMutableBytes { pread(f, $0.baseAddress! + at, k - at, was.dst - Int64(k - at)) }; if got < 0, errno == EINTR { continue }; guard got > 0 else { fine = true; throw ArchiveError.unavailable }; at += got }
        old.withUnsafeBytes { last.add($0) }; guard last.text == was.tail else { fine = true; throw ArchiveError.exists }
        guard lseek(f, was.dst, SEEK_SET) == was.dst else { throw ArchiveError.unavailable }; var n: Int64 = 0
        try write { d in h.add(d); last.add(d); n += Int64(d.count); try self.put(f, d) }; guard fsync(f) == 0 else { throw Self.why() }; _ = fcntl(f, F_BARRIERFSYNC)
        guard try self.back(path, from: was.dst, into: &back) == n, back.text == h.text, isStill() else { throw ArchiveError.corrupt }
        fine = true; Self.date(f, modified); return (was.dst + n, h.text, h.state, last.text)
    }
    /// Nobody wrote to it since: its time is the one it was given, and it ends as it did. With another time all of it is read.
    func isUntouched(_ path: String, _ was: SavedOriginal) throws -> Bool {
        guard let i = info(path), i.st_mode & S_IFMT == S_IFREG, i.st_size == was.dst, try tail(path, was.dst) == was.tail else { return false }
        return abs(Double(i.st_mtimespec.tv_sec) + Double(i.st_mtimespec.tv_nsec) / 1e9 - was.modified) < 0.001 ? true : try sum(path).text == was.dstSum
    }
    private func share(_ from: Int32?, _ temp: String) -> Bool { from.map { fclonefileat($0, fd, temp, 0) == 0 } ?? false }
    /// The same on one APFS disk: a new clone of the original, which begins with all that is here already, takes the place of the shorter one. Nil: this disk cannot, or the two are on different ones.
    func regrow(_ path: String, _ was: SavedOriginal, modified: Double, clone: Int32, _ write: ((UnsafeRawBufferPointer) throws -> Void) throws -> Void) throws -> (size: Int64, sum: String, state: Data, tail: String)? {
        guard var h = RunningHash(was.state), h.text == was.dstSum else { throw ArchiveError.corrupt }
        // Swap with a sibling. Even a crash immediately after the swap must leave the displaced file outside .partial.
        guard let original = info(path), original.st_mode & S_IFMT == S_IFREG, try isUntouched(path, was) else { throw ArchiveError.exists }
        let temp = path + ".before-" + UUID().uuidString
        guard share(clone, temp) else { return nil }
        var exchanged = false
        let f = try open(temp, O_RDWR); defer { close(f) }
        var made = stat(); guard fstat(f, &made) == 0 else { throw Self.why() }
        defer { if !exchanged, info(temp)?.st_ino == made.st_ino { unlinkat(fd, temp, 0) } }
        var n: Int64 = 0; try write { d in h.add(d); n += Int64(d.count) }
        fchmod(f, 0o600); guard ftruncate(f, was.dst + n) == 0, fsync(f) == 0 else { throw Self.why() }
        // The source may have grown over an edited prefix between inspection and cloning.
        let verified = try sum(temp)
        guard verified.size == was.dst + n, verified.text == h.text, isStill() else { throw ArchiveError.changed }
        Self.date(f, modified)
        guard info(temp)?.st_ino == made.st_ino, isStill() else { throw ArchiveError.changed }
        guard renameatx_np(fd, temp, fd, path, UInt32(RENAME_SWAP)) == 0 else { throw Self.why() }
        exchanged = true
        // Neither an intervening replacement nor an edit with the old length and date is ours to discard.
        let old = info(temp)
        var ours = false
        if let old, old.st_ino == original.st_ino, old.st_dev == original.st_dev,
           old.st_mode & S_IFMT == S_IFREG, old.st_size == was.dst { ours = try sum(temp).text == was.dstSum }
        guard let saved = info(path), saved.st_ino == made.st_ino, saved.st_size == verified.size,
              try sum(path).text == verified.text, isStill(), let current = info(path), current.st_ino == made.st_ino,
              current.st_ctimespec.tv_sec == saved.st_ctimespec.tv_sec,
              current.st_ctimespec.tv_nsec == saved.st_ctimespec.tv_nsec else { throw ArchiveError.changed }
        if ours, let old, let after = info(temp), after.st_ino == old.st_ino, after.st_size == old.st_size,
           after.st_ctimespec.tv_sec == old.st_ctimespec.tv_sec, after.st_ctimespec.tv_nsec == old.st_ctimespec.tv_nsec {
            guard unlinkat(fd, temp, 0) == 0 else { throw Self.why() }
        }
        lock.withLock { counts.shared += was.dst + n }
        return (was.dst + n, h.text, h.state, try tail(path, was.dst + n))
    }
    /// Every byte of a file in here, in order.
    func each(_ path: String, _ use: (UnsafeRawBufferPointer) throws -> Void) throws {
        let f = try open(path, O_RDONLY); defer { close(f) }; let room = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 20, alignment: 16); defer { room.deallocate() }
        while true { let k = Darwin.read(f, room.baseAddress!, room.count); if k < 0, errno == EINTR { continue }; guard k >= 0 else { throw ArchiveError.unavailable }; if k == 0 { return }; lock.withLock { counts.looked += Int64(k) }; try use(UnsafeRawBufferPointer(rebasing: room[..<k])) }
    }
    /// Whether it still is what was written. What follows after that belongs to a run that was cut off. Nil: stopped. A place on the drive that cannot be read is damage.
    /// One that cannot be opened now says nothing of what is in it, and is thrown: a busy Mac can have too many files open.
    func matches(_ path: String, _ was: SavedOriginal, stops: () -> Bool) throws -> Bool? {
        let f = try open(path, O_RDONLY); defer { close(f) }; forget(f); let room = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 20, alignment: 16); defer { room.deallocate() }
        var h = RunningHash(), left = was.dst
        while left > 0 { if stops() { return nil }; let k = Darwin.read(f, room.baseAddress!, Int(min(left, Int64(room.count)))); if k < 0, errno == EINTR { continue }; if k < 0, errno == EIO, isStill() { return false }; guard k >= 0 else { throw ArchiveError.unavailable }
            if k == 0 { return false }; left -= Int64(k); lock.withLock { counts.looked += Int64(k) }; h.add(UnsafeRawBufferPointer(rebasing: room[..<k])) }
        return h.text == was.dstSum
    }
    var moved: Int64 { lock.withLock { counts.sent + counts.looked } }
    func isSame(_ o: OriginalsFolderOnDrive) -> Bool { id.0 == o.id.0 && id.1 == o.id.1 }
    /// Both on one APFS disk, so files can share their blocks.
    func isOnDisk(of o: OriginalsFolderOnDrive) -> Bool { id.0 == o.id.0 && canClone }
    func isOnDisk(of u: URL) -> Bool { var i = stat(); return stat(u.path, &i) == 0 && i.st_dev == id.0 }
    var canClone: Bool { (try? url.resourceValues(forKeys: [.volumeSupportsFileCloningKey]).volumeSupportsFileCloning) == true }
    func hold(_ path: String) throws -> Int32 { try open(path, O_RDONLY) }
    /// How much longer it is than it was written. Nil: it is not there, or shorter.
    func longer(_ path: String, _ was: SavedOriginal) -> Int64? { guard let i = info(path), i.st_mode & S_IFMT == S_IFREG, was.dst >= 0, i.st_size >= was.dst else { return nil }; return i.st_size - was.dst }
    func tail(_ path: String, _ size: Int64) throws -> String { let f = try open(path, O_RDONLY); defer { close(f) }; let k = min(LastStretch.length, Int(size)); var d = [UInt8](repeating: 0, count: k); guard k == 0 || pread(f, &d, k, size - Int64(k)) == k else { throw ArchiveError.unavailable }; return digest(Data(d)) }
    /// Our own list, made anew. It is the one file here that takes the place of the one before it.
    func write(list lines: Data) throws {
        let temp = Self.partial + "/" + UUID().uuidString, f = try open(temp, O_WRONLY | O_CREAT | O_EXCL); do { try lines.withUnsafeBytes { try put(f, $0) } } catch { close(f); unlinkat(fd, temp, 0); throw error }
        guard fsync(f) == 0, close(f) == 0 else { unlinkat(fd, temp, 0); throw Self.why() }; var b = RunningHash(), h = RunningHash(); h.add(lines); guard try back(temp, from: 0, into: &b) == Int64(lines.count), b.text == h.text else { unlinkat(fd, temp, 0); throw ArchiveError.corrupt }
        guard renameat(fd, temp, fd, Self.list) == 0 else { unlinkat(fd, temp, 0); throw Self.why() }
    }
    /// One earlier state of a very large database that this Mac put aside itself, still exactly what it was then.
    func removeAside(_ path: String, size: Int64, sum was: String) -> Bool { guard path.contains(".before-"), let i = info(path), i.st_size == size, i.st_mode & S_IFMT == S_IFREG, (try? sum(path).text) == was, let k = info(path), k.st_ino == i.st_ino else { return false }; return unlinkat(fd, there(path), 0) == 0 }
}

/// Takes the recognised logins and keys out of a line and leaves everything else as it is, byte for byte where there is nothing to take out.
enum MaskedLine {
    static let picture = Data("[image removed]".utf8), base64 = Data(";base64,".utf8), field = Data("\"data\":\"".utf8), kind = Data("\"base64\"".utf8)
    /// Pictures pasted into a chat, by where their bytes begin. They are most of a long chat and no text.
    static func plain(_ d: Data) -> Data {
        guard d.count > 1000 else { return d }; var out = Data(), from = d.startIndex, at = d.startIndex; let hasKind = d.range(of: kind) != nil
        func next(_ i: Int) -> Range<Data.Index>? { let a = d.range(of: base64, in: i..<d.endIndex), b = hasKind ? d.range(of: field, in: i..<d.endIndex) : nil; guard let a else { return b }; guard let b else { return a }; return a.lowerBound < b.lowerBound ? a : b }
        while let r = next(at) { var e = r.upperBound; while e < d.endIndex, case let c = d[e], c >= 48 && c <= 57 || c >= 65 && c <= 90 || c >= 97 && c <= 122 || c == 43 || c == 47 || c == 61 || c == 95 || c == 45 { e += 1 }
            if e - r.upperBound > 200 { out += d[from..<r.upperBound]; out += picture; from = e }; at = max(e, r.upperBound) }
        return from == d.startIndex ? d : out + d[from...]
    }
    /// Until nothing more is found: what is taken out in one place can bring another one into view.
    /// A very long line takes a few times its own size while it is looked through, so there is one of them at a time.
    static func mask(_ line: Data) -> Data { line.count > 8 << 20 ? alone.withLock { through(line) } : through(line) }
    private static let alone = NSLock()
    private static func through(_ line: Data) -> Data { let first = plain(line); var d = first; for _ in 0..<4 { let m = once(d); if m == d { break }; d = m }; return d }
    private static func once(_ line: Data) -> Data {
        if (line.withUnsafeBytes { raw in raw.withMemoryRebound(to: UInt8.self) { b in (try? UTF8Span(validating: Span(_unsafeElements: b))) != nil && !Redact.couldChange(b) } }) { return line }
        let s = String(decoding: line, as: UTF8.self)
        guard s.utf8.first(where: { $0 > 32 }).map({ $0 == 123 || $0 == 91 }) == true, let v = try? JSONDepth.safeObject(with: line, options: .fragmentsAllowed) else { return Data(Redact.text(s).utf8) }
        // The words are masked where they stand. When that would no longer be a line a program can read, it is put together again from its parts.
        let d = Data(Redact.text(s).utf8); if d == line { return line }; if (try? JSONDepth.safeObject(with: d, options: .fragmentsAllowed)) != nil { return d }
        return (try? JSONSerialization.data(withJSONObject: inside(v), options: [.withoutEscapingSlashes, .sortedKeys, .fragmentsAllowed])) ?? d
    }
    private static func inside(_ v: Any) -> Any {
        if let s = v as? String { return Redact.text(s) }; if let a = v as? [Any] { return a.map(inside) }
        if let o = v as? [String: Any] { return o.reduce(into: [String: Any]()) { r, x in r[x.key] = x.value is String && Redact.isSecret(x.key) ? Redact.mark : inside(x.value) } }; return v
    }
}
