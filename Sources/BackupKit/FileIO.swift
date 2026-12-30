import Foundation
import CryptoKit
import HelperCore

enum ArchiveError: Error {
    case unavailable, unsafePath, unreadable, changed, corrupt, schema, missingDecoder, sensitiveSetup, full, scratchFull, taken, busy, exists, stuckDecoder, nameless, tooLong
    var reason: String {
        switch self {
        case .unavailable: "The drive for saved chats is away or unavailable. Reconnect it and check access."
        case .unsafePath: "Unsafe folder or link. Choose a different folder."
        case .unreadable, .missingDecoder, .stuckDecoder, .tooLong: "Could not read the source. Check access and try again."
        case .changed: "Changed while it was being saved. Try again when writing finishes."
        case .corrupt: "A saved file failed its check. Check the drive."
        case .schema: "Could not read the message tables. Check the database and try again."
        case .sensitiveSetup: "A set-up file may contain sign-in details. It was left out."
        case .full: "The drive for saved chats is down to the space it must keep free. Free some space, then save again."
        case .scratchFull: "Not enough free space on this Mac to prepare a file for saving."
        case .taken: "Another Mac with the same name started saving in this folder. Save again to use a folder of its own."
        case .busy: "This Mac is still saving. Nothing was saved this time."
        case .exists: "A file with that name is already there. It was not changed. Choose another folder."
        case .nameless: "macOS did not say which Mac this is, so nothing was saved. Restart this Mac, then save again."
        }
    }
}

func digest(_ data: Data) -> String {
    hex(SHA256.hash(data: data))
}

func hex(_ hash: SHA256.Digest) -> String {
    hash.map { String(format: "%02x", $0) }.joined()
}

func component(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.utf8.contains(47) && !name.utf8.contains(0)       // by bytes: a slash followed by an accent is another letter to Swift
}

func checkLoad() throws { try Task.checkCancellation(); Pace.rest() }

func freeBytes(_ url: URL) -> Int64? {
    var info = statfs()
    return statfs(url.path, &info) == 0 ? Int64(info.f_bavail) * Int64(info.f_bsize) : nil
}

/// Only a path that is really absent. No permission, or a link to a drive that is away, is not "absent".
func absent(_ url: URL) -> Bool {
    var info = stat()
    return lstat(url.path, &info) != 0 && errno == ENOENT
}

func device(_ url: URL) -> dev_t? {
    var info = stat()
    return stat(url.path, &info) == 0 ? info.st_dev : nil
}

func checkMount(_ url: URL) throws {
    for candidate in [url.standardizedFileURL, url.resolvingSymlinksInPath()] {
        let path = candidate.pathComponents
        if path.count >= 2 && path[1].lowercased() == "volumes" {
            guard path.count > 2, let id = device(URL(fileURLWithPath: "/Volumes/" + path[2])),
                  id != device(URL(fileURLWithPath: "/Volumes")) else { throw ArchiveError.unavailable }
        }
    }
}

func directory(_ url: URL, create: Bool = false, exclusive: Bool = false) throws {
    try checkMount(url)
    if create && mkdir(url.path, 0o700) != 0 && (exclusive || errno != EEXIST) {
        throw ArchiveError.unavailable
    }
    var info = stat()
    guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
        throw ArchiveError.unavailable
    }
}

/// This user on this very Mac. A Mac's name is not enough: moving to a new Mac takes the settings along, and then two Macs share it.
/// Empty when macOS does not say. Two Macs that do not know must not be taken for one.
let thisWriter: String = {
    var id = [UInt8](repeating: 0, count: 16), wait = timespec(tv_sec: 5, tv_nsec: 0)
    guard gethostuuid(&id, &wait) == 0 else { return "" }
    return String(digest(Data(id) + Data("\(getuid())".utf8)).prefix(12))
}()

/// One backup at a time to a folder, whichever program on this Mac started it. It ends with the process.
final class BackupLock {
    private let fd: Int32
    init(_ destination: URL) throws {
        var folder = [CChar](repeating: 0, count: Int(PATH_MAX))
        confstr(_CS_DARWIN_USER_TEMP_DIR, &folder, folder.count)
        fd = open(String(cString: folder) + "/agenthelper-backup-" + digest(Data(destination.path.utf8)).prefix(16), O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ArchiveError.busy }
        for _ in 0..<20 {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return }
            usleep(100_000)                               // the last one may be just ending
        }
        throw ArchiveError.busy
    }
    deinit { if fd >= 0 { close(fd) } }
}

/// Only for our own finished copies. Drops what macOS still holds in memory from writing a file, so that reading it back asks the drive.
func forget(_ fd: Int32) {
    var info = stat()
    _ = fcntl(fd, F_NOCACHE, 1)
    guard fstat(fd, &info) == 0, info.st_size > 0,
          let map = mmap(nil, Int(info.st_size), PROT_READ, MAP_SHARED, fd, 0), map != MAP_FAILED else { return }
    msync(map, Int(info.st_size), MS_SYNC | MS_INVALIDATE)
    munmap(map, Int(info.st_size))
}

func openReader(_ file: URL) throws -> FileHandle {
    let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    var info = stat()
    guard fd >= 0 else { throw ArchiveError.unreadable }
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
        close(fd)
        throw ArchiveError.unsafePath
    }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
}

func readFile(_ file: URL, limit: Int = 64 * 1024 * 1024) throws -> Data {
    try readAll(open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC), limit: limit, fresh: false)
}

/// The space to keep free can come from another Mac's label. One that makes no sense must stop the copy, not the helper.
func keepFree(_ gigabytes: Double) throws -> Int64 {
    guard gigabytes.isFinite, (0...100_000).contains(gigabytes) else {
        throw Failure(.notMet, "The space to keep free on the drive is not a sensible number. Nothing was saved.", fix: "Set it again in the main window → History → History Settings.")
    }
    return Int64(gigabytes * 1e9)
}

/// A folder held open, so that what is written lands in the very folder that was checked, even if the path comes to mean another one.
final class OpenFolder: Sendable {
    let url: URL, fd: Int32
    private let id: ino_t, drive: dev_t, floor: Int64

    convenience init(_ url: URL) throws { try self.init(url, open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC), floor: 0) }
    /// A folder inside one that is held open. By its path alone it could be one inside another folder that has taken that place.
    /// `floor`: the space to keep free on the drive, asked before every piece.
    convenience init(_ name: String, in parent: OpenFolder, create: Bool, floor: Int64) throws {
        guard component(name) else { throw ArchiveError.unsafePath }
        if create, mkdirat(parent.fd, name, 0o700) != 0, errno != EEXIST { throw ArchiveError.unavailable }
        try self.init(parent.url.appending(path: name), openat(parent.fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC), floor: floor)
        try parent.check()
    }
    private init(_ url: URL, _ handle: Int32, floor: Int64) throws {
        self.url = url
        self.floor = floor
        fd = handle
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0 else {
            if fd >= 0 { close(fd) }
            throw ArchiveError.unavailable
        }
        id = info.st_ino
        drive = info.st_dev
    }
    deinit { close(fd) }

    func room(for bytes: Int) throws {
        var info = statfs()
        guard floor > 0 else { return }
        guard fstatfs(fd, &info) == 0 else { throw ArchiveError.unavailable }
        guard Int64(info.f_bavail) * Int64(info.f_bsize) - Int64(bytes) >= floor else { throw ArchiveError.full }
    }

    /// The path still leads here. If not, the drive went away or somebody put another folder in its place.
    func check() throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_ino == id, info.st_dev == drive else { throw ArchiveError.unavailable }
    }

    func read(_ name: String, limit: Int = 64 * 1024 * 1024, fresh: Bool = false) throws -> Data {
        guard component(name) else { throw ArchiveError.corrupt }
        return try readAll(openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC), limit: limit, fresh: fresh)
    }

    /// Every file, with what shows that it changed. One question to the drive, however many there are.
    func list() throws -> [String: String] {
        var result: [String: String] = [:]
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        for file in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys) {
            let info = try? file.resourceValues(forKeys: Set(keys))
            result[file.lastPathComponent] = Self.mark(info?.fileSize ?? -1, info?.contentModificationDate?.timeIntervalSince1970 ?? 0)
        }
        try check()
        return result
    }
    func mark(_ name: String) -> String? {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return Self.mark(Int(info.st_size), Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }
    private static func mark(_ size: Int, _ time: Double) -> String { "\(size) \(Int64((time * 1000).rounded()))" }
}

private func readAll(_ fd: Int32, limit: Int, fresh: Bool) throws -> Data {
    var info = stat()
    guard fd >= 0 else { throw ArchiveError.unreadable }
    let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw ArchiveError.unsafePath }
    if fresh { forget(fd) }
    let bytes = try input.read(upToCount: limit + 1) ?? Data()
    guard bytes.count <= limit else { throw ArchiveError.corrupt }
    return bytes
}

/// Gives a finished copy its name, which must be free. Nothing that is there, or appears meanwhile, is ever replaced.
private func place(_ temp: String, _ name: String, _ folder: OpenFolder, exclusive: Bool, direct: Bool, hash: String) throws {
    if exclusive {
        if renameatx_np(folder.fd, temp, folder.fd, name, UInt32(RENAME_EXCL)) == 0 { return }
        guard errno == ENOTSUP || errno == EINVAL else { throw errno == EEXIST ? ArchiveError.exists : .unavailable }
    }
    // SMB shares and exFAT disks cannot do that in one step and have no hard links, but every drive can refuse to create a file twice.
    let fd = openat(folder.fd, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw errno == EEXIST ? ArchiveError.exists : .unavailable }
    let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    guard direct else {
        // Only the empty file just made is replaced, so the name never shows half a file.
        var info = stat()
        guard fstatat(folder.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_size == 0 else { throw ArchiveError.exists }
        guard renameat(folder.fd, temp, folder.fd, name) == 0 else {
            if fstatat(folder.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_size == 0 { unlinkat(folder.fd, name, 0) }
            throw ArchiveError.unavailable
        }
        return
    }
    // In a folder the owner can see, somebody could write into even that empty file. So fill it ourselves and replace nothing at all.
    let input = FileHandle(fileDescriptor: openat(folder.fd, temp, O_RDONLY | O_NOFOLLOW | O_CLOEXEC), closeOnDealloc: true)
    func isOurs() -> Bool {
        var made = stat(), now = stat()
        return fstat(fd, &made) == 0 && fstatat(folder.fd, name, &now, AT_SYMLINK_NOFOLLOW) == 0 && made.st_ino == now.st_ino && made.st_dev == now.st_dev
    }
    do {
        while let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty { try output.write(contentsOf: data) }
        try output.synchronize()
    } catch {
        if isOurs() { unlinkat(folder.fd, name, 0) }     // our own half file, not one that took its name meanwhile
        throw error
    }
    forget(fd)
    try output.seek(toOffset: 0)
    var check = SHA256()
    while let data = try output.read(upToCount: 1024 * 1024), !data.isEmpty { check.update(data: data) }
    guard hex(check.finalize()) == hash else { throw ArchiveError.corrupt }
    guard isOurs() else { throw ArchiveError.exists }
    unlinkat(folder.fd, temp, 0)
}

// Publish only complete files, read back from the drive. `direct`: for a folder the owner chose.
func publish(_ name: String, in folder: OpenFolder, exclusive: Bool = true, direct: Bool = false,
             verify: ((Data) throws -> Void)? = nil, write: (FileHandle) throws -> String) throws {
    guard component(name) else { throw ArchiveError.unsafePath }
    let temp = ".\(UUID()).partial"
    let fd = openat(folder.fd, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw ArchiveError.unavailable }
    _ = fcntl(fd, F_NOCACHE, 1)
    let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var landed = false
    defer { if !landed { unlinkat(folder.fd, temp, 0) } }          // our own unfinished copy
    let expected = try write(output)
    try output.synchronize()
    _ = fcntl(fd, F_BARRIERFSYNC)                       // the piece before its name, however suddenly the drive is pulled out
    try output.close()
    let back = openat(folder.fd, temp, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard back >= 0 else { throw ArchiveError.unavailable }
    let input = FileHandle(fileDescriptor: back, closeOnDealloc: true)
    forget(back)
    var hash = SHA256()
    var encoded = Data()
    while let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty {
        hash.update(data: data)
        if verify != nil {
            guard encoded.count + data.count <= Part.limit + 65536 else { throw ArchiveError.corrupt }
            encoded += data
        }
    }
    try verify?(encoded)
    try input.close()
    guard hex(hash.finalize()) == expected else { throw ArchiveError.corrupt }
    try folder.check()
    try place(temp, name, folder, exclusive: exclusive, direct: direct, hash: expected)
    landed = true
}

func publish(_ data: Data, to name: String, in folder: OpenFolder, exclusive: Bool = true, direct: Bool = false,
             verify: ((Data) throws -> Void)? = nil) throws {
    try publish(name, in: folder, exclusive: exclusive, direct: direct, verify: verify) { try $0.write(contentsOf: data); return digest(data) }
}
