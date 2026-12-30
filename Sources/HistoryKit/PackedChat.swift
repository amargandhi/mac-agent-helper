import Darwin
import Foundation
import HelperCore

/// One slot per serial scanner. Keep a partial verification or decoder across short passes.
/// No timer, background work or uncompressed file. A stuck worker loses its slot.
final class PackedPass {
    struct Rest: Error {}
    var paced = false
    var beforeVerify: (@Sendable (ZstdReader) throws -> Void)?      // tests can stop after a known part of a frame
    fileprivate var saved: PackedChat?
    fileprivate(set) var replayed: Int64 = 0
    var path: String? { saved?.path }
    func clear() { saved = nil }
}

final class PackedChat {
    let path: String, id: String
    private let input: FileHandle, limit: Int
    private var decoder: ZstdReader?, verified = false
    private static let most = 16 << 20
    private var text: Data?, filled = 0
    var keepsText: Bool { verified && text != nil }
    private weak var slot: PackedPass?
    private var position: Int64 = 0, through: Int64 = 0
    // A checkpoint can be up to one unfinished line behind the decoder. Keep that
    // suffix in MiB pieces so many one-byte blocks cannot grow the array of pieces.
    private var recent: [Data] = []
    private static let piece = 1 << 20

    static func stamp(_ s: stat) -> String {
        "z1/\(s.st_dev)/\(s.st_ino)/\(s.st_ctimespec.tv_sec)/\(s.st_ctimespec.tv_nsec)/\(s.st_size)"
    }

    private init(_ path: String, _ id: String, _ input: FileHandle, _ limit: Int, _ slot: PackedPass?) {
        self.path = path; self.id = id; self.input = input; self.limit = limit; self.slot = slot
        decoder = ZstdReader(input, limit: limit)
        if let size = ZstdReader.declared(input.fileDescriptor), size <= Self.most, size <= limit {
            text = Data(count: size + 1)
        }
    }

    /// Verify every frame before the first batch can replace history or enter the totals.
    /// Keep the same descriptor and check it again before each checkpoint.
    static func open(_ file: TranscriptFile, _ input: FileHandle, _ s: stat, limit: Int, end: Double, slot: PackedPass?) throws -> PackedChat {
        let id = stamp(s)
        guard file.packedID == nil || file.packedID == id else { throw CocoaError(.fileReadUnknown) }
        let chat: PackedChat
        if let old = slot?.saved, old.path == file.url.path, old.id == id, old.limit == limit { chat = old }
        else { chat = PackedChat(file.url.path, id, input, limit, slot) }
        slot?.saved = chat
        // Let the same scanner pace verification and parsing. No sleeping inside the reader.
        let slice = slot?.paced == true ? min(end, ProcessInfo.processInfo.systemUptime + 0.04) : end
        do {
            if !chat.verified { try chat.verify(end: slice) }
            try chat.check()
            return chat
        } catch is CancellationError {
            if slice < end, !Task.isCancelled { throw PackedPass.Rest() }
            throw CancellationError()
        }
        catch { slot?.clear(); throw error }
    }

    private func verify(end: Double) throws {
        guard let decoder else { throw ZstdReader.Fault.corrupt }
        try slot?.beforeVerify?(decoder)
        // Leave one byte for the read that proves the file ends here.
        let complete = try text?.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            while filled < bytes.count {
                let n = try decoder.read(into: .init(rebasing: bytes[filled...]), end: end)
                if n == 0 { return filled == bytes.count - 1 && filled == decoder.decoded }
                filled += n
            }
            return false
        }
        if complete == true { self.decoder = nil }
        else {
            text = nil
            try decoder.verify(end: end)
            try restart()
        }
        verified = true
    }

    func check() throws {
        var s = stat(), named = stat()
        guard fstat(input.fileDescriptor, &s) == 0, Self.stamp(s) == id,
              lstat(path, &named) == 0, Self.stamp(named) == id else { slot?.clear(); throw CocoaError(.fileReadUnknown) }
    }

    private func restart() throws {
        try input.seek(toOffset: 0)
        decoder = ZstdReader(input, limit: limit)
        position = 0; through = 0; recent = []
    }

    func seek(_ offset: Int64, end: Double) throws {
        guard offset >= 0 else { throw ZstdReader.Fault.corrupt }
        if keepsText {
            guard offset <= Int64(filled) else { throw ZstdReader.Fault.corrupt }
            position = offset; return
        }
        if offset < through - Int64(recent.reduce(0) { $0 + $1.count }) { try restart() }
        position = min(offset, through)
        while position < offset {
            let piece = try read(Int(min(offset - position, 128 << 10)), end: end)
            guard !piece.isEmpty else { throw ZstdReader.Fault.corrupt }
            slot?.replayed += Int64(piece.count)
        }
    }

    func read(_ count: Int, end: Double) throws -> Data {
        if verified, let text {
            guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < end else { throw CancellationError() }
            let start = Int(position)
            if start == filled { try check(); return Data() }
            let n = min(max(0, count), 128 << 10, filled - start)
            position += Int64(n)
            return text.subdata(in: start..<start + n)
        }
        if position < through {
            guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < end else { throw CancellationError() }
            let behind = Int(through - position)
            var n = behind
            for d in recent.reversed() {
                if n > d.count { n -= d.count; continue }
                let part = d.dropFirst(d.count - n).prefix(count)
                position += Int64(part.count)
                return Data(part)
            }
            throw ZstdReader.Fault.corrupt
        }
        let data: Data
        do {
            guard let decoder else { throw ZstdReader.Fault.corrupt }
            guard let part = try decoder.read(upToCount: count, end: end) else {
                try check(); return Data()
            }
            data = part
        } catch is CancellationError { throw CancellationError() }
        catch { slot?.clear(); throw error }
        if slot != nil {
            if recent.isEmpty || recent[recent.count - 1].count >= Self.piece {
                if recent.count == 7 { recent.removeFirst() }
                recent.append(Data())
            }
            recent[recent.count - 1].append(data)
        }
        through += Int64(data.count); position = through
        return data
    }
}
