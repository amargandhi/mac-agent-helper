import HelperCore
import Foundation
import Compression
import CryptoKit

struct Part: Codable, Sendable {
    static let limit = 4 * 1024 * 1024
    let name: String
    let bytes: Int
    let hash: String

    static func save(_ raw: Data, in folder: OpenFolder, compress: Bool = false) throws -> Part {
        let encoded = raw.isEmpty ? nil : try (raw as NSData).compressed(using: .lzfse) as Data
        let useCompression = encoded.map { compress || $0.count < raw.count } ?? false
        let name = UUID().uuidString + (useCompression ? ".lzfse" : ".raw")
        let data = useCompression ? (encoded ?? raw) : raw
        let part = Part(name: name, bytes: raw.count, hash: digest(raw))
        try folder.room(for: data.count)
        try publish(data, to: name, in: folder) { readBack in
            _ = try part.decode(readBack)
        }
        return part
    }

    func load(from folder: OpenFolder, fresh: Bool = false) throws -> Data {
        guard component(name), bytes >= 0, bytes <= Self.limit else { throw ArchiveError.corrupt }
        return try decode(folder.read(name, limit: Self.limit + 65536, fresh: fresh))
    }

    private func decode(_ data: Data) throws -> Data {
        var raw = data
        if name.hasSuffix(".lzfse") {
            guard !data.isEmpty else { throw ArchiveError.corrupt }
            let capacity = bytes + 1
            raw = Data(count: capacity)
            let length = raw.withUnsafeMutableBytes { dst in
                data.withUnsafeBytes { src in
                    compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                              src.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                              nil, COMPRESSION_LZFSE)
                }
            }
            guard length == bytes else { throw ArchiveError.corrupt }
            raw.count = length
        }
        guard raw.count == bytes, digest(raw) == hash else { throw ArchiveError.corrupt }
        return raw
    }
}

struct Stamp: Codable, Equatable, Sendable {
    let size: Int64
    let modified: Date
    let inode: UInt64
    let changed: Date
    let wal: Date?

    init(_ file: URL) throws {
        var info = stat()
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw ArchiveError.unreadable }
        size = info.st_size
        inode = info.st_ino
        changed = Date(timeIntervalSince1970: Double(info.st_ctimespec.tv_sec) + Double(info.st_ctimespec.tv_nsec) / 1e9)
        modified = Self.date(info)
        wal = file.pathExtension == "db" && lstat(file.path + "-wal", &info) == 0 ? Self.date(info) : nil
    }

    private static func date(_ info: stat) -> Date {
        Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }
}

struct Entry: Codable, Sendable {
    let version: UUID
    let key: String
    let path: String
    let stamp: Stamp?
    let parts: [Part]
    let bytes: Int64
    let hash: String
    let bookmark: Int64?
    let count: Int?
    let shrank: Bool
}

extension Entry {
    /// The same content under a new version, for when it can no longer be shown that this was the newest.
    func again(_ stamp: Stamp?) -> Entry {
        Entry(version: UUID(), key: key, path: path, stamp: stamp, parts: parts, bytes: bytes, hash: hash, bookmark: bookmark, count: count, shrank: shrank)
    }
}

/// Only pieces just published for this entry, never the prefix inherited from another version.
/// Once handed to the manifest, a failed flush can already have landed, so rollback ends there.
final class NewParts {
    private var mine: [(String, stat)] = []
    func save(_ data: Data, in folder: OpenFolder) throws -> Part {
        let part = try Part.save(data, in: folder)
        var s = stat()
        guard fstatat(folder.fd, part.name, &s, AT_SYMLINK_NOFOLLOW) == 0, s.st_mode & S_IFMT == S_IFREG else { throw ArchiveError.unavailable }
        mine.append((part.name, s))
        return part
    }
    func undo(in folder: OpenFolder) {
        for (name, was) in mine {
            var s = stat()
            if fstatat(folder.fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0,
               s.st_dev == was.st_dev, s.st_ino == was.st_ino, s.st_size == was.st_size,
               s.st_ctimespec.tv_sec == was.st_ctimespec.tv_sec, s.st_ctimespec.tv_nsec == was.st_ctimespec.tv_nsec {
                unlinkat(folder.fd, name, 0)
            }
        }
        mine = []
    }
}

// The prefix must match in full, and its pieces must still read back from the drive, before they can be used again.
func saveStream(_ input: FileHandle, old: Entry?, folder: OpenFolder, key: String, path: String,
                stamp: Stamp, packed: Bool = false, made: NewParts = NewParts(), bad: (String) -> Void = { _ in }) throws -> Entry {
    var complete = false
    defer { if !complete { made.undo(in: folder) } }
    let length = packed ? UInt64(Int64.max) : try input.seekToEnd()
    guard length <= UInt64(Int64.max) else { throw ArchiveError.unreadable }
    try input.seek(toOffset: 0)
    let end = Int64(length)
    var reader = packed ? ZstdReader(input) : nil
    func read(_ amount: Int) throws -> Data? {
        guard let reader else { return try input.read(upToCount: amount) }
        var data = Data()
        while data.count < amount, let block = try reader.read(upToCount: amount - data.count) { data.append(block) }
        return data.isEmpty ? nil : data
    }
    var hash = SHA256()
    var total: Int64 = 0
    var parts: [Part] = []
    if let old, old.bytes <= end {
        while total < old.bytes {
            try checkLoad()
            let amount = min(Int64(Part.limit), old.bytes - total)
            guard let data = try read(Int(amount)), !data.isEmpty else { break }
            total += Int64(data.count)
            hash.update(data: data)
        }
        var whole = total == old.bytes && hex(hash.finalize()) == old.hash
        if whole {
            for part in old.parts {
                try checkLoad()
                do { _ = try part.load(from: folder, fresh: true) } catch ArchiveError.corrupt { bad(part.name); whole = false }
                catch where folder.mark(part.name) == nil { try folder.check(); bad(part.name); whole = false }
            }
        }
        if whole {
            parts = old.parts
        } else {
            try input.seek(toOffset: 0)
            if packed { reader = ZstdReader(input) }
            total = 0
            hash = SHA256()
        }
    }
    while total < end {
        try checkLoad()
        let amount = min(Int64(Part.limit), end - total)
        guard let data = try read(Int(amount)), !data.isEmpty else { if packed { break }; throw ArchiveError.changed }
        hash.update(data: data)
        total += Int64(data.count)
        parts.append(try made.save(data, in: folder))
    }
    if parts.isEmpty { parts.append(try made.save(Data(), in: folder)) }
    complete = true
    return Entry(version: UUID(), key: key, path: path, stamp: stamp, parts: parts, bytes: total,
                 hash: hex(hash.finalize()), bookmark: nil, count: nil, shrank: total < (old?.bytes ?? 0))
}
