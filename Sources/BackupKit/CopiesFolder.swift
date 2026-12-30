import Foundation
import CryptoKit
import Compression
import HelperCore

/// The fingerprint of something written bit by bit.
struct Hasher256 { private var h = SHA256(); mutating func add(_ d: Data) { h.update(data: d) }; func end() -> String { hex(h.finalize()) } }

/// Pending writes only. Older rows have no writing flag and prove creation, never that a list was incomplete.
final class CopyJournal: @unchecked Sendable {
    struct Made: Codable, Equatable { var n: String, i: UInt64, b: Double, writing: Bool?
        init(_ n: String, _ s: stat) { self.n = n; i = s.st_ino; b = Double(s.st_birthtimespec.tv_sec) + Double(s.st_birthtimespec.tv_nsec) / 1e9; writing = true }
        /// Such a drive also gives back the time in steps of ten milliseconds, and not always the same one.
        static func == (a: Made, b: Made) -> Bool { a.n == b.n && a.i == b.i && abs(a.b - b.b) < 0.05 } }
    private let lock = NSLock(), url: URL
    private var all: [String: Made]?, dirty = false, damaged = false
    var isDamaged: Bool { lock.withLock { damaged } }
    init(_ u: URL) { url = u }

    /// Do not cache a partial read, or replace a journal that could not be read.
    private func load() throws {
        guard all == nil else { return }
        if absent(url) { all = [:]; damaged = false; return }
        let h = try openReader(url), decoder = JSONDecoder(); defer { try? h.close() }
        var rows = [String: Made](), line = Data(), prune = false
        // A torn or oversized line cannot vouch for a file. Keep the original journal intact.
        var skipping = false, torn = false
        func append(_ bytes: Data) {
            if bytes.count + line.count > 64 * 1024 { skipping = true; torn = true }
            if !skipping { line.append(bytes) }
        }
        func take() {
            defer { skipping = false; line.removeAll(keepingCapacity: true) }
            guard !skipping, !line.isEmpty else { return }
            guard let m = try? decoder.decode(Made.self, from: line) else { torn = true; return }
            if m.writing == nil && CopyFolder.isList(m.n) { prune = true } // old list notes were never proof of an unfinished write
            else if rows.updateValue(m, forKey: m.n) != nil { prune = true }
        }
        while let block = try h.read(upToCount: 64 * 1024), !block.isEmpty {
            var start = block.startIndex
            while let i = block[start...].firstIndex(of: 10) {
                append(block[start..<i]); take(); start = i + 1
            }
            append(block[start...])
        }
        take(); all = rows; dirty = prune; damaged = torn
    }
    func prepare() { lock.withLock {
        do { try load() } catch { damaged = true } // saves can proceed without orphan cleanup
    } }
    func add(_ m: Made) throws { try lock.withLock {
        guard !damaged else { return }; try load(); guard !damaged else { return }
        let f = Darwin.open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard f >= 0 else { throw ArchiveError.unavailable }
        let h = FileHandle(fileDescriptor: f, closeOnDealloc: true)
        var d = try JSONEncoder().encode(m); d.insert(10, at: 0); d.append(10)
        do { try h.write(contentsOf: d); try h.close() } catch { all = nil; throw error }
        all?[m.n] = m
    } }
    func has(_ m: Made, forCleanup: Bool = false) throws -> Bool { try lock.withLock {
        if forCleanup && damaged { return false }
        try load(); guard !forCleanup || !damaged, let old = all?[m.n] else { return false }
        return old == m
    } }
    func finished(_ name: String) { lock.withLock { if all?.removeValue(forKey: name) != nil { dirty = true } } }
    /// A list read back and recorded in SQLite accounts for its pieces, even when all versions are kept.
    func committed(_ copies: [Copy], lists: [String]) throws { try lock.withLock {
        guard !damaged else { return }; try load()
        guard !damaged, all?.isEmpty == false else { return }
        for name in lists where all?.removeValue(forKey: name) != nil { dirty = true }
        for c in copies { for p in c.pieces where all?.removeValue(forKey: p.part.name) != nil { dirty = true } }
    } }
    func compact() throws { try lock.withLock {
        guard !damaged else { return }; try load(); guard !damaged, dirty, let all else { return }
        var data = Data(); let encoder = JSONEncoder()
        for m in all.values { data.append(try encoder.encode(m)); data.append(10) }
        try WholeFile.save(data, to: url)
        if all.isEmpty { self.all = [:] }
        dirty = false
    } }
}

/// A folder held open, so that everything lands in the folder that was checked, even if another one takes its name.
final class HeldFolder: @unchecked Sendable {
    private let fd: Int32, url: URL, id: (dev_t, ino_t), journal: CopyJournal?
    private let lock = NSLock(); private var mine: [String: CopyJournal.Made] = [:]          // made through here
    init(_ u: URL, journal: CopyJournal? = nil) throws {
        self.journal = journal; fd = Darwin.open(u.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC); url = u; var i = stat()
        guard fd >= 0, fstat(fd, &i) == 0 else { if fd >= 0 { close(fd) }; id = (0, 0); throw ArchiveError.unavailable }
        id = (i.st_dev, i.st_ino)
    }
    deinit { if fd >= 0 { close(fd) } }
    /// The name still leads to this folder.
    func isStill() -> Bool { var i = stat(); return lstat(url.path, &i) == 0 && i.st_dev == id.0 && i.st_ino == id.1 }

    /// Makes a new file under its final name, or refuses. Nothing is renamed, so nothing can be replaced, on any kind of drive.
    /// It is read back from the drive, not from memory, before this returns. A failure takes away only what this call made.
    @discardableResult func create(_ name: String, _ write: ((Data) throws -> Void) throws -> Void) throws -> Int64 {
        guard component(name) else { throw ArchiveError.unsafePath }
        let f = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600); guard f >= 0 else { throw errno == EEXIST ? ArchiveError.unsafePath : [ENOSPC, EDQUOT].contains(errno) ? .full : .unavailable }
        let out = FileHandle(fileDescriptor: f, closeOnDealloc: true); var made = stat()
        guard fstat(f, &made) == 0 else { throw ArchiveError.unavailable }
        let note = CopyJournal.Made(name, made)
        if CopyFolder.isOurs(name) || CopyFolder.isList(name) { try journal?.add(note) }
        lock.withLock { mine[name] = note }
        var done = false
        defer { if !done && !CopyFolder.isList(name) { undo(name) } }
        var h = Hasher256(), n: Int64 = 0
        // Kept as what it is: once the unfinished file is gone there may be room again, and nobody could tell why it failed.
        // On exFAT an empty file has no number of its own yet. It gets one with its first bytes, and only that one tells it from another file.
        func again() throws { var now = stat(); guard fstat(f, &now) == 0 else { throw ArchiveError.unavailable }; guard now.st_ino != made.st_ino else { return }; made = now; let note = CopyJournal.Made(name, now)
            if CopyFolder.isOurs(name) || CopyFolder.isList(name) { try journal?.add(note) }; lock.withLock { mine[name] = note } }
        do { try write { d in h.add(d); n += Int64(d.count); try out.write(contentsOf: d); if n == d.count { try again() } }; try out.synchronize() } catch { throw Self.isFull(error) ? ArchiveError.full : error }
        _ = fcntl(f, F_BARRIERFSYNC); try out.close()
        var back = Hasher256(), m: Int64 = 0; let input = try reader(name); defer { try? input.close() }
        while let d = try input.read(upToCount: 1024 * 1024), !d.isEmpty { back.add(d); m += Int64(d.count) }
        guard m == n, back.end() == h.end(), isStill() else { throw ArchiveError.corrupt }
        done = true
        if CopyFolder.isList(name) { journal?.finished(name) }
        return n
    }
    /// The verified proposal has no effect until it has a list name. Never replace a file that appeared meanwhile.
    func publish(_ staged: String, as name: String, data: Data) throws {
        guard component(name), let i = info(staged), lock.withLock({ mine[staged] }) == .init(staged, i) else { throw ArchiveError.changed }
        if renameatx_np(fd, staged, fd, name, UInt32(RENAME_EXCL)) == 0 { return }
        guard errno == ENOTSUP || errno == EINVAL else { throw ArchiveError.unavailable }
        if Self.triesLinks(fd), linkat(fd, staged, fd, name, 0) == 0 { return }
        // Some shares support only exclusive creation. An interrupted fallback can never pass the fingerprint check.
        try create(name, data)
    }
    /// A Windows share has no such links, and macOS can take four minutes to say so (232 seconds, measured on a NAS). That was the time of every list.
    static func triesLinks(_ fd: Int32) -> Bool { var s = statfs(); return fstatfs(fd, &s) != 0 || Self.hasLinks(withUnsafeBytes(of: &s.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }) }
    static func hasLinks(_ kind: String) -> Bool { !["smbfs", "afpfs", "webdav", "msdos", "exfat"].contains(kind) }
    private static func isFull(_ e: Error) -> Bool {
        let n = e as NSError; if n.domain == NSPOSIXErrorDomain { return [ENOSPC, EDQUOT].contains(Int32(n.code)) }
        return (e as? CocoaError)?.code == .fileWriteOutOfSpace || (n.userInfo[NSUnderlyingErrorKey] as? NSError).map(isFull) == true
    }
    func create(_ name: String, _ d: Data) throws { try create(name) { try $0(d) } }
    /// Opens an ordinary file, never a link, and asks the drive for it.
    func reader(_ name: String) throws -> FileHandle {
        guard component(name) else { throw ArchiveError.unsafePath }
        let f = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC); var i = stat(); guard f >= 0 else { throw ArchiveError.unreadable }
        guard fstat(f, &i) == 0, i.st_mode & S_IFMT == S_IFREG else { close(f); throw ArchiveError.unsafePath }
        _ = fcntl(f, F_NOCACHE, 1)
        if i.st_size > 0, let m = mmap(nil, Int(i.st_size), PROT_READ, MAP_SHARED, f, 0), m != MAP_FAILED { msync(m, Int(i.st_size), MS_INVALIDATE); munmap(m, Int(i.st_size)) }      // drops what is still in memory from writing it
        return FileHandle(fileDescriptor: f, closeOnDealloc: true)
    }
    func read(_ name: String, limit: Int) throws -> Data {
        let h = try reader(name); defer { try? h.close() }
        let d = try h.read(upToCount: limit + 1) ?? Data(); var i = stat()
        guard fstat(h.fileDescriptor, &i) == 0, i.st_size == Int64(d.count), d.count <= limit else { throw ArchiveError.unreadable }
        return d
    }
    private func info(_ name: String) -> stat? { var i = stat(); return component(name) && fstatat(fd, name, &i, AT_SYMLINK_NOFOLLOW) == 0 && i.st_mode & S_IFMT == S_IFREG ? i : nil }
    /// Takes away a file that was made through this very folder, and nothing that has its name since.
    func undo(_ name: String) { if let i = info(name), lock.withLock({ mine[name] }) == .init(name, i), unlinkat(fd, name, 0) == 0 { journal?.finished(name) } }
    /// Takes away a file this Mac made and never finished, when nothing touched it for a day.
    func clear(_ name: String, before: Date) throws {
        guard CopyFolder.isOurs(name), let i = info(name), Double(i.st_mtimespec.tv_sec) < before.timeIntervalSince1970,
              try journal?.has(.init(name, i), forCleanup: true) == true, info(name)?.st_ino == i.st_ino else { return }
        if unlinkat(fd, name, 0) == 0 { journal?.finished(name) }
    }
    /// `isOurs` has read what is in it.
    func remove(_ name: String, isOurs: () throws -> Void) { if let a = info(name), (try? isOurs()) != nil, let b = info(name), a.st_ino == b.st_ino { unlinkat(fd, name, 0) } }
    func has(_ name: String) -> Bool { info(name) != nil }
}

/// `<place>/history/<mac>`: `parts` hold the data, `lists` say which parts make which copy. A list is written last and carries
/// its own fingerprint in its name, so an unfinished set is never taken for a copy. `owner` says which Mac writes here.
struct CopyFolder: Sendable {
    let url: URL
    var parts: URL { url.appending(path: "parts") }
    var lists: URL { url.appending(path: "lists") }
    struct Open: Sendable { let folder: CopyFolder, parts: HeldFolder, lists: HeldFolder }
    func open(create: Bool = true, journal: CopyJournal? = nil) throws -> Open {
        if create { for u in [url.deletingLastPathComponent(), url, parts, lists] { try directory(u, create: true) } }
        return Open(folder: self, parts: try HeldFolder(parts, journal: journal), lists: try HeldFolder(lists, journal: journal))
    }
    /// The name of a list: its time and its fingerprint. Anything else in the folder is not looked at.
    static func isList(_ n: String) -> Bool {
        guard n.hasSuffix(".json"), let i = n.lastIndex(of: "-") else { return false }; let hash = n[n.index(after: i)...].dropLast(5), time = n[..<i].drop { $0 == "-" }
        return hash.count == 64 && hash.allSatisfy { $0.isHexDigit && !$0.isUppercase } && (14...20).contains(time.count) && time.allSatisfy { $0.isASCII && $0.isNumber }
    }
    static func isOurs(_ n: String) -> Bool { ["raw", "lzfse"].contains((n as NSString).pathExtension) && UUID(uuidString: (n as NSString).deletingPathExtension) != nil }
}
extension CopyFolder.Open {
    func isStill() -> Bool { parts.isStill() && lists.isStill() }
    func listNames() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.lists.path).filter(CopyFolder.isList).sorted() }
    /// Always from the drive. What this Mac remembers of a list says nothing about the drive.
    func read(_ name: String) throws -> CopyList {
        let d = try lists.read(name, limit: 256 * 1024 * 1024)
        guard name.hasSuffix("-" + digest(d) + ".json") else {
            // A complete but changed list may still be the only record of its pieces.
            if (try? CopyCode.read.decode(CopyList.self, from: d)) != nil { throw ArchiveError.unreadable }
            throw ArchiveError.corrupt
        }
        return try CopyCode.read.decode(CopyList.self, from: d)
    }
    /// Named by its time, so that no folder has to be read first. The fingerprint keeps two of one moment apart.
    @discardableResult func write(_ l: CopyList) throws -> String {
        var l = l
        while true {
            let (name, d) = try l.file()
            guard lists.has(name) else {
                let staged = ".pending-" + UUID().uuidString
                try lists.create(staged, d); defer { lists.undo(staged) }
                try lists.publish(staged, as: name, data: d)
                guard try lists.read(name, limit: 256 * 1024 * 1024) == d, isStill() else { throw ArchiveError.corrupt }
                return name
            }
            if (try? read(name)) != nil { return name }; l.at += 0.001                  // the same list, damaged: it stays as it is, beside a sound one
        }
    }
    func save(_ d: Data) throws -> (Part, Int64) {
        let small = d.isEmpty ? nil : try (d as NSData).compressed(using: .lzfse) as Data, isSmaller = small.map { $0.count < d.count } ?? false
        let p = Part(name: UUID().uuidString + (isSmaller ? ".lzfse" : ".raw"), bytes: d.count, hash: digest(d)), data = isSmaller ? small! : d
        try parts.create(p.name, data)
        do { _ = try load(p) } catch { parts.undo(p.name); throw error }              // unpacked as well as read back
        return (p, Int64(data.count))
    }
    func load(_ p: Part) throws -> Data {
        guard p.bytes >= 0, p.bytes <= Part.limit else { throw ArchiveError.corrupt }
        return try Self.unpack(try parts.read(p.name, limit: Part.limit + 65536), p)
    }
    static func unpack(_ d: Data, _ p: Part) throws -> Data {
        var raw = d
        if p.name.hasSuffix(".lzfse") {                                                 // never more than the list says, whatever the file claims
            raw = Data(count: p.bytes + 1); let n = raw.withUnsafeMutableBytes { o in d.withUnsafeBytes { i in i.isEmpty ? 0 : compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, p.bytes + 1, i.bindMemory(to: UInt8.self).baseAddress!, d.count, nil, COMPRESSION_LZFSE) } }; raw.count = n
        }
        guard raw.count == p.bytes, digest(raw) == p.hash else { throw ArchiveError.corrupt }; return raw
    }
    /// The same piece from another folder, under the same name.
    /// Something else under that name stays as it is, and the copy is not made.
    func bring(_ p: Part, from other: CopyFolder.Open) throws {
        if parts.has(p.name) { _ = try load(p); return }
        _ = try other.load(p); try parts.create(p.name, try other.parts.read(p.name, limit: Part.limit + 65536))
        do { _ = try load(p) } catch { parts.undo(p.name); throw error }
    }
    /// A piece that was listed. It goes only when it is that very piece: read first, compared with its fingerprint.
    func drop(_ p: Part) { if CopyFolder.isOurs(p.name) { parts.remove(p.name) { _ = try load(p) } } }
    /// Every piece there is, with its size.
    func sizes() throws -> [String: Int64] {
        try FileManager.default.contentsOfDirectory(at: folder.parts, includingPropertiesForKeys: [.fileSizeKey]).reduce(into: [:]) { $0[$1.lastPathComponent] = Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1) }
    }
}
/// This user on this very Mac. Two Macs can have the same name, and must not write into one folder. A helper with a home of its own, in a test or a second copy, is not the real one either.
let copiesWriter: String = ProcessInfo.processInfo.environment["AGENTHELPER_HOME"].map { thisWriter.isEmpty ? "" : String(digest(Data((thisWriter + $0).utf8)).prefix(12)) } ?? thisWriter
