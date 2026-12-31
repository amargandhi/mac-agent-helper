import Foundation
import Darwin

enum PrivateFile {
    static func prepare(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw ProxyError.invalidFile }
    }

    static func read(_ url: URL, requirePrivate: Bool = true, limit: Int = 1_048_576) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw errno == EPERM || errno == EACCES ? ProxyError.notAllowed : ProxyError.invalidFile }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
              !requirePrivate || (info.st_uid == getuid() && info.st_mode & 0o777 == 0o600),
              let data = try handle.read(upToCount: limit + 1), data.count <= limit else {
            throw ProxyError.invalidFile
        }
        return data
    }

    /// Nil only when there is certainly no such file. Not being allowed to look is an error.
    static func readIfPresent(_ url: URL) throws -> Data? {
        var info = stat(); if lstat(url.path, &info) != 0 { guard errno == ENOENT else { throw ProxyError.invalidFile }; return nil }
        return try read(url)
    }

    static func write(_ data: Data, to url: URL, replace: Bool = false) throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".proxy-" + UUID().uuidString)
        let fd = open(temp.path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ProxyError.invalidFile }
        defer { unlink(temp.path) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.synchronize()
        try file.close()
        guard try read(temp, limit: max(data.count, 1)) == data else { throw ProxyError.invalidFile }
        let result = replace ? rename(temp.path, url.path) : renamex_np(temp.path, url.path, UInt32(RENAME_EXCL))
        guard result == 0 else { throw ProxyError.invalidFile }
    }
}
