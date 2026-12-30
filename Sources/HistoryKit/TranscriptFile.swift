import CryptoKit
import Darwin
import Foundation
import HelperCore

struct TranscriptFile: Sendable {
    let url: URL
    let size: Int64
    let modified: Double
    var packedID: String? = nil
    var compressed: Bool { url.pathExtension == "zst" }
}

final class TranscriptReader {
    private let input: FileHandle
    private let packed: PackedChat?
    let identity: UInt64

    init(_ file: TranscriptFile, limit: Int = 1 << 30, end: Double = .infinity, pass: PackedPass? = nil, noLinks: Bool = false) throws {
        // `noLinks`: no folder on the way may be a link either. Another Mac writes in the shared folder.
        let fd = open(file.url.path, O_RDONLY | (noLinks ? O_NOFOLLOW_ANY : O_NOFOLLOW) | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        ReadWork.add(1, to: ReadWork.opened)
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        self.input = input
        var stat = Darwin.stat()
        guard fstat(fd, &stat) == 0, stat.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
        // A folder on the way may lead elsewhere by now, so what was really opened is judged once more.
        var real = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &real) == 0, URL(fileURLWithPath: String(cString: real)).pathComponents.allSatisfy(Clean.mayOpen) else { throw CocoaError(.fileReadNoPermission) }
        identity = stat.st_ino
        packed = file.compressed ? try PackedChat.open(file, input, stat, limit: limit, end: end, slot: pass) : nil
    }

    func fingerprint(at offset: Int64) throws -> String? {
        if let packed { try packed.check(); return packed.id }
        guard offset > 0 else { return nil }
        let count = Int(min(512, offset)); ReadWork.add(count, to: ReadWork.bytes)
        var bytes = [UInt8](repeating: 0, count: count)
        guard pread(input.fileDescriptor, &bytes, count, offset - Int64(count)) == count
        else { throw CocoaError(.fileReadUnknown) }
        return Data(SHA256.hash(data: bytes)).base64EncodedString()
    }

    func position(at offset: Int64, end: Double) throws {
        guard offset >= 0 else { throw CocoaError(.fileReadCorruptFile) }
        if let packed { try packed.seek(offset, end: end) }
        else { try input.seek(toOffset: UInt64(offset)) }
    }

    /// Reads into memory the caller already has. 0 means the end of the file.
    func read(into p: UnsafeMutableRawPointer, max: Int, end: Double) throws -> Int {
        if let packed {
            let data = try packed.read(max, end: end)
            data.copyBytes(to: UnsafeMutableRawBufferPointer(start: p, count: max))
            return data.count
        }
        let n = Darwin.read(input.fileDescriptor, p, max)
        guard n >= 0 else { throw CocoaError(.fileReadUnknown) }
        ReadWork.add(n, to: ReadWork.bytes); return n
    }

    func read(maxBytes: Int, end: Double) throws -> Data {
        guard maxBytes > 0 else { return Data() }
        if let packed { return try packed.read(maxBytes, end: end) }
        return try input.read(upToCount: maxBytes) ?? Data()
    }

    /// Give the work-history scanner whole lines, with the same file and line caps as its mapped input.
    static func scan(_ path: String, end: Double, _ use: (UnsafeRawBufferPointer) -> Void) throws {
        let file = TranscriptFile(url: URL(fileURLWithPath: path), size: 0, modified: 0)
        guard file.compressed else {
            try Data(contentsOf: file.url, options: .mappedIfSafe).withUnsafeBytes(use)
            return
        }
        let reader = try TranscriptReader(file, limit: 400_000_000, end: end)
        var pending = Data(), skipping = false
        while true {
            let part = try reader.read(maxBytes: 128 << 10, end: end)
            if part.isEmpty { break }
            var start = part.startIndex
            if skipping {
                guard let newline = part.firstIndex(of: 10) else { continue }
                start = newline + 1; skipping = false
            }
            if let newline = part[start...].lastIndex(of: 10) {
                pending.append(part[start...newline])
                pending.withUnsafeBytes(use)
                pending.removeAll(keepingCapacity: true); start = newline + 1
            }
            pending.append(part[start...])
            if pending.count >= 20_000_000 { pending = Data(); skipping = true }
        }
        if !pending.isEmpty { pending.withUnsafeBytes(use) }
    }
}
