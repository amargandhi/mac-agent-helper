import Foundation
import CryptoKit
import HelperCore

/// The message always says what did not happen.
func oops(_ code: ErrorCode, _ message: String, fix: String? = nil) -> Failure { Failure(code, message, fix: fix) }

struct PosixError: Error, LocalizedError, CustomStringConvertible { var op: String; var path: String; var no: Int32
    var description: String { "\(op) failed for \(Text.safe((path as NSString).lastPathComponent)): \(String(cString: strerror(no)))" }
    var errorDescription: String? { description } }

struct Entry: Sendable, Equatable { enum Kind: Sendable { case file, dir, link, other }
    var kind: Kind; var size: Int64; var mtime: Int64; var mode: UInt16; var dev: Int32; var ctime: Int64 = 0; var born: Int64 = 0; var ino: Int64 = 0 }

/// Thin wrappers over the file calls that matter here. None of them follows a link at the last step unless it says so.
enum FS {
    /// Where a path leads through every link on the way. The last parts need not be there yet.
    static func whereabouts(_ p: String) -> String {
        var there = URL(fileURLWithPath: p).standardizedFileURL.path, rest: [String] = []
        while there != "/" {
            if let r = realpath(there, nil) { defer { free(r) }; return ([String(cString: r)] + rest.reversed()).joined(separator: "/") }
            rest.append((there as NSString).lastPathComponent); there = (there as NSString).deletingLastPathComponent
        }
        return "/" + rest.reversed().joined(separator: "/")
    }
    /// The folder itself or anything below it, by whole names. Most drives take capitals and small letters for the same.
    static func isIn(_ p: String, _ folder: String) -> Bool { (p + "/").lowercased().hasPrefix((folder + "/").lowercased()) }
    /// Runs a call on the last name of a path. In a `Folder`, every step starts from that open folder, never follows a link and never leaves its drive.
    static func at<T: SignedInteger>(_ p: String, in f: Folder? = nil, _ call: (Int32, String) -> T) -> T {
        if f == nil, p.utf8.count <= 1000 { return call(AT_FDCWD, p) }
        var parts = p.split(separator: "/").map(String.init); let last = parts.popLast() ?? "."
        let start = f?.fd ?? open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC); var dir = start
        defer { if dir >= 0, dir != f?.fd { let e = errno; Darwin.close(dir); errno = e } }
        for part in parts {
            let n = openat(dir, part, O_RDONLY | O_DIRECTORY | O_CLOEXEC | (f == nil ? 0 : O_NOFOLLOW)), e = errno
            if dir != f?.fd { Darwin.close(dir) }; dir = n; guard n >= 0 else { errno = e; return -1 }
        }
        if let f, dir != f.fd { var s = stat(); guard fstat(dir, &s) == 0 else { return -1 }; guard s.st_dev == f.dev else { errno = EXDEV; return -1 } }
        return call(dir, last)
    }
    /// nil means it is not there. Any other trouble is an error, never taken for absence.
    static func look(_ p: String, in f: Folder? = nil) throws -> Entry? {
        var s = stat(); if at(p, in: f, { fstatat($0, $1, &s, AT_SYMLINK_NOFOLLOW) }) == 0 { return try entry(s, path: p) }
        if errno == ENOENT || errno == ENOTDIR { return nil }; throw PosixError(op: "Reading", path: p, no: errno)
    }
    static func lstat(_ p: String) -> Entry? { try? look(p) }
    /// Two valid dates can be more than Int64.max nanoseconds apart.
    static func datesMatch(_ actual: Int64, _ expected: Int64, within slack: Int64, mayBeNewer: Bool = false) -> Bool {
        let difference = Int128(actual) - Int128(expected)
        return (mayBeNewer && difference > 0) || abs(difference) <= Int128(slack)
    }
    // Only for the preliminary folder identity comparison in Switch.opens. Its walk checks the dates before accepting the folder.
    static func entry(_ s: stat) -> Entry { entry(s) { _, value in Int64(clamping: value) } }
    static func entry(_ s: stat, path: String) throws -> Entry {
        try entry(s) { field, _ in throw PosixError(op: "Reading \(field)", path: path, no: EOVERFLOW) }
    }
    // Even the most negative representable time can overflow Int64 before the fractional second is added.
    private static func ns(_ t: timespec, _ field: String, _ overflow: (String, Int128) throws -> Int64) rethrows -> Int64 {
        let value = Int128(t.tv_sec) * 1_000_000_000 + Int128(t.tv_nsec)
        if let n = Int64(exactly: value) { return n }
        return try overflow(field, value)
    }
    private static func entry(_ s: stat, overflow: (String, Int128) throws -> Int64) rethrows -> Entry {
        let k: Entry.Kind = switch s.st_mode & S_IFMT { case S_IFREG: .file; case S_IFDIR: .dir; case S_IFLNK: .link; default: .other }
        let m = try ns(s.st_mtimespec, "st_mtimespec", overflow), c = try ns(s.st_ctimespec, "st_ctimespec", overflow), b = try ns(s.st_birthtimespec, "st_birthtimespec", overflow)
        return Entry(kind: k, size: Int64(s.st_size), mtime: m, mode: UInt16(s.st_mode & 0o7777), dev: s.st_dev, ctime: c, born: b, ino: Int64(bitPattern: UInt64(s.st_ino)))
    }
    static func readlink(_ p: String, in f: Folder? = nil) -> String? { var b = [CChar](repeating: 0, count: 4096); let n = at(p, in: f) { readlinkat($0, $1, &b, 4095) }; return n < 0 ? nil : String(decoding: b[0..<n].map { UInt8(bitPattern: $0) }, as: UTF8.self) }
    static func symlink(_ dest: String, at p: String, in f: Folder? = nil) throws { guard at(p, in: f, { symlinkat(dest, $0, $1) }) == 0 else { throw PosixError(op: "Making a link", path: p, no: errno) } }
    private static func ren(_ a: String, _ b: String, _ flags: Int32, _ fa: Folder? = nil, _ fb: Folder? = nil) -> Int32 { at(a, in: fa) { da, na in at(b, in: fb) { db, nb in renameatx_np(da, na, db, nb, UInt32(flags)) } } }
    static func rename(_ a: String, _ b: String) throws { guard ren(a, b, 0) == 0 else { throw PosixError(op: "Rename", path: a, no: errno) } }
    static func swap(_ a: String, _ b: String) throws { guard ren(a, b, RENAME_SWAP) == 0 else { throw PosixError(op: "Switching", path: b, no: errno) } }
    /// Rename that refuses to replace anything, in one step. A drive that cannot promise that is refused when it is added.
    static func renameNew(_ a: String, in fa: Folder? = nil, _ b: String, in fb: Folder? = nil) throws { guard ren(a, b, RENAME_EXCL, fa, fb) == 0 else { throw PosixError(op: "Rename", path: a, no: errno) } }
    static func unlink(_ p: String, in f: Folder? = nil) throws { guard at(p, in: f, { unlinkat($0, $1, 0) }) == 0 || errno == ENOENT else { throw PosixError(op: "Removing", path: p, no: errno) } }
    /// Only an empty folder can go this way.
    static func rmdir(_ p: String, in f: Folder? = nil) throws { guard at(p, in: f, { unlinkat($0, $1, AT_REMOVEDIR) }) == 0 else { throw PosixError(op: "Removing a folder", path: p, no: errno) } }
    static func mkdir(_ p: String, in f: Folder? = nil, new: Bool = false) throws { guard at(p, in: f, { mkdirat($0, $1, 0o700) }) == 0 || errno == EEXIST && !new else { throw PosixError(op: "Making a folder", path: p, no: errno) } }
    static func mode(_ p: String, in f: Folder? = nil, _ m: UInt16) { _ = at(p, in: f) { fchmodat($0, $1, mode_t(m), AT_SYMLINK_NOFOLLOW) } }
    static func isLines(_ rel: String) -> Bool { rel.hasSuffix(".jsonl") || rel.hasSuffix(".ndjson") || rel.hasSuffix(".log") }
    static func setDates(_ p: String, in f: Folder? = nil, mtime: Int64) { var t = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), timespec(tv_sec: Int(mtime / 1_000_000_000), tv_nsec: Int(mtime % 1_000_000_000))]; _ = at(p, in: f) { utimensat($0, $1, &t, AT_SYMLINK_NOFOLLOW) } }
    /// Can this place hold both `a` and `A`? Not knowing counts as no.
    static func tellsCapitalsApart(_ p: String) -> Bool { pathconf(p, _PC_CASE_SENSITIVE) == 1 }

    /// Every entry below `root`, relative paths. Only what vanished while walking is left out. Anything that cannot be read throws and is named.
    static func walk(_ root: String, job: Job? = nil) throws -> [(rel: String, e: Entry)] {
        guard try look(root)?.kind == .dir else { throw PosixError(op: "Reading a folder", path: root, no: ENOENT) }
        return try list(open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC), root, job)
    }
    /// How much is below `root`, without keeping the names.
    static func total(_ root: String, job: Job? = nil) throws -> (bytes: Int64, files: Int) {
        guard let start = try look(root), start.kind == .dir else { throw PosixError(op: "Reading a folder", path: root, no: ENOENT) }
        var bytes: Int64 = 0, files = 0
        try visit(open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW), root, job) { if $1.kind == .file { bytes += $1.size; files += 1 } }
        // A replacement folder under the same name cannot inherit the old folder's count.
        guard let end = try look(root), end.kind == .dir, end.dev == start.dev, FolderID(end) == FolderID(start) else { throw Folder.Replaced() }
        return (bytes, files)
    }
    static func walk(_ f: Folder, job: Job? = nil) throws -> [(rel: String, e: Entry)] { try list(openat(f.fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC), f.path, job) }
    /// The first name that Swift, or the drive, would take for one already there: the same accent spelled two ways.
    static func twin(_ names: [String]) -> String? { var seen = Set<String>(); return names.first { !seen.insert($0).inserted } }
    /// The names in one folder.
    static func list(_ rel: String, in f: Folder) throws -> [String] {
        let d = at(rel.isEmpty ? "." : rel, in: f) { openat($0, $1, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }; guard d >= 0, let o = fdopendir(d) else { throw PosixError(op: "Reading a folder", path: rel, no: errno) }
        defer { closedir(o) }; var out: [String] = []
        while let p = readdir(o) { out.append(withUnsafeBytes(of: &p.pointee.d_name) { String(decoding: $0.prefix(Int(p.pointee.d_namlen)), as: UTF8.self) }) }
        return out
    }
    private static func list(_ top: Int32, _ root: String, _ job: Job?) throws -> [(rel: String, e: Entry)] {
        var out: [(rel: String, e: Entry)] = []; try visit(top, root, job) { out.append(($0, $1)) }; return out
    }
    private static func visit(_ top: Int32, _ root: String, _ job: Job?, _ take: (String, Entry) -> Void) throws {
        let own = Mounts.at(root)?.isOurs ?? true      // elsewhere macOS keeps tags in files of its own called ._name; they are part of the file they belong to
        func go(_ fd: Int32, _ rel: String) throws {
            guard let d = fdopendir(fd) else { let e = errno; Darwin.close(fd); throw PosixError(op: "Reading a folder", path: root + "/" + rel, no: e) }
            defer { closedir(d) }; try job?.check(); job?.did(); var names: [String] = []
            while true {
                errno = 0
                guard let p = readdir(d) else {
                    if errno != 0 { throw PosixError(op: "Reading a folder", path: root + "/" + rel, no: errno) }
                    if let x = twin(names) { throw oops(.notMet, "Two files are both called \(Text.safe(x, max: 60)), with the accent stored in two ways. They cannot be told apart safely.") }
                    return
                }
                let bytes = withUnsafeBytes(of: &p.pointee.d_name) { Array($0.prefix(Int(p.pointee.d_namlen))) }
                let name = String(decoding: bytes, as: UTF8.self); if name == "." || name == ".." || !own && name.hasPrefix("._") { continue }
                let r = rel.isEmpty ? name : rel + "/" + name; guard Array(name.utf8) == bytes else { throw PosixError(op: "Reading the name", path: r, no: EILSEQ) }
                var s = stat(); guard fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { if errno == ENOENT { continue }; throw PosixError(op: "Reading", path: r, no: errno) }
                let e = try entry(s, path: r); take(r, e); names.append(name)
                if e.kind == .dir {
                    let n = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC); if n < 0 { if errno == ENOENT { continue }; throw PosixError(op: "Reading a folder", path: r, no: errno) }
                    try go(n, r)
                }
            }
        }
        guard top >= 0 else { throw PosixError(op: "Reading a folder", path: root, no: errno) }
        try go(top, "")
    }
}

/// Which folder it is, whatever it is called. The number of a drive can change when it is attached again, so it is not part of this.
struct FolderID: Codable, Sendable, Equatable { var ino: Int64; var born: Int64; init(_ e: Entry) { ino = e.ino; born = e.born } }

/// A folder held open. Work inside it stays in that very folder, on that drive, whatever happens to its name.
final class Folder: Sendable {
    let path: String, fd: Int32, dev: Int32, id: FolderID
    struct Replaced: Error {}
    init(_ p: String, is want: FolderID? = nil) throws {
        let f = FS.at(p) { openat($0, $1, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }; guard f >= 0 else { throw PosixError(op: "Opening", path: p, no: errno) }
        var s = stat(); guard fstat(f, &s) == 0 else { let e = errno; Darwin.close(f); throw PosixError(op: "Reading", path: p, no: e) }
        let e: Entry
        do { e = try FS.entry(s, path: p) } catch { Darwin.close(f); throw error }
        path = p; fd = f; dev = e.dev; id = FolderID(e); if let want, want != id { throw Replaced() }
    }
    deinit { Darwin.close(fd) }
    /// Its name must still lead to it.
    func check() throws { guard let e = try FS.look(path), e.dev == dev, FolderID(e) == id else { throw oops(.notMet, "The folder \(Text.safe((path as NSString).lastPathComponent, max: 60)) was moved or replaced by something else.") } }
}

/// An open file. Closes itself.
final class File {
    let fd: Int32, path: String
    /// `ours`: a finished copy of our own, about to be read back. What macOS still holds in memory from writing it is saved and dropped, so the bytes
    /// come from the drive. Never for a file that a tool may be writing.
    init(_ p: String, in f: Folder? = nil, _ flags: Int32, mode: mode_t = 0o600, noCache: Bool = false, ours: Bool = false) throws {
        path = p; fd = FS.at(p, in: f) { openat($0, $1, flags | O_CLOEXEC | O_NOFOLLOW, mode) }
        guard fd >= 0 else { throw PosixError(op: "Opening", path: p, no: errno) }
        if noCache { _ = fcntl(fd, F_NOCACHE, 1) }
        if ours, let n = try? Int(info.size), n > 0, let m = mmap(nil, n, PROT_READ, MAP_SHARED, fd, 0), m != MAP_FAILED {
            let r = msync(m, n, MS_SYNC | MS_INVALIDATE), no = errno; munmap(m, n); guard Self.isWritten(r, no) else { throw PosixError(op: "Writing", path: p, no: no) } }
    }
    /// A drive can take the bytes and fail later to write them. A drive that does not know the question says nothing about them: what is read back decides.
    static func isWritten(_ r: Int32, _ no: Int32) -> Bool { r == 0 || no == EINVAL || no == ENOTSUP }
    deinit { Darwin.close(fd) }
    var info: Entry { get throws { var s = stat(); guard fstat(fd, &s) == 0 else { throw PosixError(op: "Reading", path: path, no: errno) }; return try FS.entry(s, path: path) } }
    func read(_ buf: UnsafeMutableRawBufferPointer, at off: Int64) throws -> Int {
        while true { let n = pread(fd, buf.baseAddress, buf.count, off); if n >= 0 { return n }; if errno != EINTR { throw PosixError(op: "Reading", path: path, no: errno) } }
    }
    func write(_ buf: UnsafeRawBufferPointer, at off: Int64?) throws {
        var done = 0
        while done < buf.count {
            let p = buf.baseAddress! + done, n = off.map { pwrite(fd, p, buf.count - done, $0 + Int64(done)) } ?? Darwin.write(fd, p, buf.count - done)
            if n < 0 { if errno == EINTR { continue }; throw PosixError(op: "Writing", path: path, no: errno) }
            done += n
        }
    }
    /// For a new file only: a stretch of nothing is left out, and takes no space on drives that can do that. Say the full length afterwards.
    func fill(_ b: UnsafeRawBufferPointer, at off: Int64) throws { if b.count < Hash.chunk || !b.allSatisfy({ $0 == 0 }) { try write(b, at: off) } }
    func length(_ n: Int64) throws { guard ftruncate(fd, off_t(n)) == 0 else { throw PosixError(op: "Writing", path: path, no: errno) } }
    /// Closing can report a write that failed late on a network drive, so ask before relying on it.
    func settle() throws { guard fsync(fd) == 0 || errno == ENOTSUP || errno == EINVAL else { throw PosixError(op: "Saving", path: path, no: errno) } }
    func setBorn(_ ns: Int64) {
        var l = attrlist(); l.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT); l.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var t = timespec(tv_sec: Int(ns / 1_000_000_000), tv_nsec: Int(ns % 1_000_000_000)); _ = fsetattrlist(fd, &l, &t, MemoryLayout<timespec>.size, 0)
    }
    func bytes(from: Int64, to: Int64) throws -> Data {
        var d = Data(count: Int(max(0, to - from))), got = 0
        try d.withUnsafeMutableBytes { b in while got < b.count { let n = try read(.init(rebasing: b[got...]), at: from + Int64(got)); if n == 0 { break }; got += n } }
        return d.prefix(got)
    }
}

enum Hash {
    static let chunk = 4 << 20
    static func hex(_ h: SHA256) -> String { h.finalize().map { String(format: "%02x", $0) }.joined() }
    /// Feeds bytes from..<to into `h`. Throws if the file is shorter than expected.
    static func feed(_ f: File, _ h: inout SHA256, from: Int64, to: Int64, job: Job? = nil, each: ((UnsafeRawBufferPointer, Int64) throws -> Void)? = nil) throws {
        let len = Int(min(Int64(chunk), max(1, to - from))), b = UnsafeMutableRawBufferPointer.allocate(byteCount: len, alignment: 16384); defer { b.deallocate() }
        var off = from
        while off < to {
            try job?.check()
            let n = try f.read(.init(rebasing: b[0..<min(len, Int(to - off))]), at: off)
            guard n > 0 else { throw PosixError(op: "Reading", path: f.path, no: ESTALE) }
            let part = UnsafeRawBufferPointer(rebasing: b[0..<n]); h.update(bufferPointer: part); try each?(part, off); off += Int64(n); job?.moved(n)
        }
    }
    /// Byte for byte, in order.
    static func same(_ a: File, _ ao: Int64, _ b: File, _ bo: Int64, _ len: Int64, job: Job? = nil) throws -> Bool {
        var off: Int64 = 0
        while off < len {
            try job?.check(); let n = min(Int64(chunk), len - off), x = try a.bytes(from: ao + off, to: ao + off + n), y = try b.bytes(from: bo + off, to: bo + off + n)
            guard x.count == Int(n), x == y else { return false }; off += n; job?.moved(Int(n))
        }
        return true
    }
    static func file(_ p: String, upTo: Int64? = nil, noCache: Bool = false, job: Job? = nil) throws -> (sha: String, size: Int64) {
        let f = try File(p, O_RDONLY, noCache: noCache), n = try upTo ?? f.info.size; var h = SHA256(); try feed(f, &h, from: 0, to: n, job: job); return (hex(h), n)
    }
}

/// Finder tags and the like. The ones macOS manages itself are left alone.
enum Attrs {
    static let system: Set<String> = ["com.apple.provenance", "com.apple.macl", "com.apple.quarantine", "com.apple.lastuseddate#PS"]
    /// A drive that has no such thing answers "none". Any other trouble is an error, never taken for none.
    static func read(_ f: File) throws -> [String: Data] {
        let fd = f.fd, n = flistxattr(fd, nil, 0, 0); if n == 0 || n < 0 && errno == ENOTSUP { return [:] }
        var b = [CChar](repeating: 0, count: max(1, n)); let got = n < 0 ? -1 : flistxattr(fd, &b, n, 0); guard got >= 0 else { throw PosixError(op: "Reading the tags", path: f.path, no: errno) }
        var out: [String: Data] = [:]
        for part in b.prefix(got).split(separator: 0) {
            let k = String(decoding: part.map { UInt8(bitPattern: $0) }, as: UTF8.self); if system.contains(k) { continue }
            let size = fgetxattr(fd, k, nil, 0, 0, 0); var d = Data(count: max(0, size))
            guard size >= 0, size == 0 || d.withUnsafeMutableBytes({ fgetxattr(fd, k, $0.baseAddress, size, 0, 0) }) == size else { throw PosixError(op: "Reading the tags", path: f.path, no: errno) }
            out[k] = d
        }
        return out
    }
    /// False if any of them did not arrive.
    static func copy(_ a: File, _ b: File) throws -> Bool {
        let want = try read(a); guard !want.isEmpty else { return true }
        for (k, v) in want { _ = v.withUnsafeBytes { fsetxattr(b.fd, k, $0.baseAddress, v.count, 0, 0) } }
        let got = try read(b); return want.allSatisfy { got[$0.key] == $0.value }
    }
}
