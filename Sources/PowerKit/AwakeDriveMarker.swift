import Darwin
import Foundation
import HelperCore

/// The public message alone is never proof of ownership. Keep one small receipt per
/// drive on this Mac, so a restarted helper can recognise exactly the file it made.
struct AwakeDriveMarker: Sendable {
    let records: URL
    init(records: URL = Paths.base.appending(path: "awake-drives")) { self.records = records }
    private let name = AwakeDrives.file
    private let notOurs = "A file called \(AwakeDrives.file) is on this drive and is not ours, so the drive can still sleep."
    private let unreachable = "Couldn’t reach this drive."
    private let suffixLength = 20
    private let flags = O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC

    func touch(_ folder: String, drive: String? = nil) -> String? { visit(folder, drive: drive, removing: false) }
    func clear(_ folder: String, drive: String? = nil) { _ = visit(folder, drive: drive, removing: true) }

    private func visit(_ folder: String, drive: String?, removing: Bool) -> String? {
        let dir = open(folder, O_RDONLY | O_DIRECTORY | flags)
        guard dir >= 0 else { return problem(errno) }
        defer { close(dir) }
        var root = stat()
        guard fstat(dir, &root) == 0 else { return unreachable }
        if let drive, !mounted(drive, at: folder, directory: dir) { return "The selected drive is no longer here." }

        let created = removing ? -1 : openat(dir, name, O_RDWR | O_CREAT | O_EXCL | flags, 0o600)
        if created < 0, !removing, errno != EEXIST { return problem(errno) }
        let fresh = created >= 0
        var entry = stat()
        if !fresh {
            guard fstatat(dir, name, &entry, AT_SYMLINK_NOFOLLOW) == 0, regular(entry),
                  entry.st_size == AwakeDrives.mark.utf8.count + suffixLength + 1 else { return notOurs }
        }
        let f = fresh ? created : openat(dir, name, (removing ? O_RDONLY : O_RDWR) | flags)
        guard f >= 0 else { return problem(errno) }
        defer { close(f) }
        var s = stat()
        guard fstat(f, &s) == 0, regular(s), s.st_dev == root.st_dev,
              fresh ? s.st_size == 0 : s.st_ino == entry.st_ino else { return notOurs }

        let volume = drive ?? "device-\(root.st_dev)"
        let key = SmallReply.mark(Data("\(volume)/\(root.st_ino)".utf8))
        let receipt = records.appending(path: key)
        // Backdating a modification can move the creation date on macOS.
        let identity = "\(key)/\(s.st_ino)/\(s.st_gen)/"
        let text: [UInt8]
        if fresh {
            text = Array((AwakeDrives.mark + UUID().uuidString.prefix(suffixLength) + "\n").utf8)
        } else {
            var bytes = [UInt8](repeating: 0, count: Int(entry.st_size))
            guard pread(f, &bytes, bytes.count, 0) == bytes.count, bytes.starts(with: AwakeDrives.mark.utf8) else { return notOurs }
            text = bytes
        }
        let proof = Data(("awake/1/" + SmallReply.mark(Data(identity.utf8) + Data(text))).utf8)
        let marker = Marker(dir: dir, fd: f, info: s)
        if fresh {
            do {
                let old = try readReceipt(receipt, size: proof.count)
                try WholeFile.save(proof, to: receipt, replacing: old)
            } catch {
                marker.remove(name, expecting: [])
                return "Couldn’t record the drive file on this Mac. The drive can still sleep."
            }
        } else {
            guard (try? readReceipt(receipt, size: proof.count)) == proof else { return notOurs }
        }
        if removing { marker.remove(name, expecting: text); return nil }
        guard marker.matches(name, expecting: fresh ? [] : text) else { return notOurs }
        let written = pwrite(f, text, text.count, 0)
        guard written == text.count else {
            let issue = written < 0 ? problem(errno) : unreachable
            if fresh { marker.remove(name, expecting: Array(text.prefix(max(0, written)))) }
            return issue
        }
        guard fcntl(f, F_FULLFSYNC) == 0 || fsync(f) == 0 else { return unreachable }
        // A slow flush may have outlived the mount at this path.
        var current = stat()
        guard lstat(folder, &current) == 0, current.st_dev == root.st_dev,
              current.st_ino == root.st_ino else { return unreachable }
        return marker.matches(name, expecting: text) ? nil : notOurs
    }

    private func readReceipt(_ url: URL, size: Int) throws -> Data? {
        let f = open(url.path, O_RDONLY | flags)
        if f < 0, errno == ENOENT { return nil }
        guard f >= 0 else { throw POSIXError(.EIO) }
        defer { close(f) }
        var s = stat(), bytes = [UInt8](repeating: 0, count: size)
        guard fstat(f, &s) == 0, regular(s), s.st_size == size, pread(f, &bytes, size, 0) == size,
              bytes.starts(with: "awake/1/".utf8) else { throw POSIXError(.EINVAL) }
        return Data(bytes)
    }

    private struct Marker {
        let dir: Int32, fd: Int32, info: stat
        func matches(_ path: String, expecting text: [UInt8]) -> Bool {
            var now = stat()
            guard fstatat(dir, path, &now, AT_SYMLINK_NOFOLLOW) == 0,
                  now.st_mode & S_IFMT == S_IFREG, now.st_nlink == 1, now.st_size == text.count,
                  now.st_dev == info.st_dev, now.st_ino == info.st_ino else { return false }
            if text.isEmpty { return true }
            var bytes = [UInt8](repeating: 0, count: text.count)
            return pread(fd, &bytes, text.count, 0) == text.count && bytes == text
        }
        func remove(_ name: String, expecting text: [UInt8]) {
            // Never unlink the public name. If a different entry won the race with
            // rename, put it back without replacing anything and leave it alone.
            let aside = name + "-" + UUID().uuidString
            guard matches(name, expecting: text),
                  renameatx_np(dir, name, dir, aside, UInt32(RENAME_EXCL)) == 0 else { return }
            guard matches(aside, expecting: text), unlinkat(dir, aside, 0) == 0 else {
                _ = renameatx_np(dir, aside, dir, name, UInt32(RENAME_EXCL))
                return
            }
        }
    }

    private func regular(_ s: stat) -> Bool { s.st_mode & S_IFMT == S_IFREG && s.st_nlink == 1 }

    private func problem(_ code: Int32) -> String {
        switch code {
        case EROFS: "This drive is read-only, so it can still sleep."
        case ENOSPC, EDQUOT: "This drive is full, so it can still sleep."
        case EPERM, EACCES: "macOS does not let Mac Agent Helper write to this drive. Allow it in System Settings, Files & Folders."
        case ELOOP: notOurs
        default: unreachable
        }
    }

    // Check the mount on the worker thread, never on the Mac assertion path.
    private func mounted(_ id: String, at path: String, directory: Int32) -> Bool {
        var mount = statfs()
        guard fstatfs(directory, &mount) == 0 else { return false }
        func string<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        guard string(mount.f_mntonname) == path else { return false }
        if id.hasPrefix("net:") {
            // Same server and share convention as MacKit.DriveReader, without the login.
            let kind = string(mount.f_fstypename)
            guard ["smbfs", "nfs", "afpfs", "webdav"].contains(kind) else { return false }
            var from = string(mount.f_mntfromname)
            if kind == "nfs" { from = from.replacingOccurrences(of: ":/", with: "/") }
            if let r = from.range(of: "://") { from = String(from[r.upperBound...]) }
            let parts = from.split(separator: "/")
            guard let authority = parts.first, var server = authority.split(separator: "@").last else { return false }
            if !server.hasPrefix("["), let port = server.lastIndex(of: ":") { server = server[..<port] }
            let share = parts.dropFirst().joined(separator: "/")
            return id == "net:\(server.lowercased())/\(share.removingPercentEncoding ?? share)"
        }
        guard let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]),
              v.volumeUUIDString?.lowercased() == id.lowercased() else { return false }
        var current = stat(), opened = stat()
        return lstat(path, &current) == 0 && fstat(directory, &opened) == 0 &&
            current.st_dev == opened.st_dev && current.st_ino == opened.st_ino
    }
}
