import CZstd
import Foundation

/// Packs text into one Zstandard frame with its checksum, as the zstd program does with `-3`, and writes it to a file.
/// Zstandard's own compressor is built into the app (Sources/CZstd), so a Mac needs no zstd program to save a masked Codex chat.
final class ZstdPacker {
    private let context: OpaquePointer, out: FileHandle, room: UnsafeMutableRawPointer, roomSize: Int
    private var isDone = false

    init(_ out: FileHandle, level: Int32 = 3) throws {
        guard let c = ZSTD_createCCtx() else { throw ArchiveError.scratchFull }
        context = c; self.out = out; roomSize = ZSTD_CStreamOutSize(); room = .allocate(byteCount: roomSize, alignment: 16)
        guard ZSTD_isError(ZSTD_CCtx_setParameter(c, ZSTD_c_compressionLevel, level)) == 0,
              ZSTD_isError(ZSTD_CCtx_setParameter(c, ZSTD_c_checksumFlag, 1)) == 0 else { throw ArchiveError.scratchFull }
    }
    deinit { ZSTD_freeCCtx(context); room.deallocate() }

    func write(_ d: Data) throws {
        guard !d.isEmpty else { return }
        try d.withUnsafeBytes { b in
            var input = ZSTD_inBuffer(src: b.baseAddress, size: b.count, pos: 0)
            while input.pos < input.size { try step(&input, ZSTD_e_continue) }
        }
    }
    /// Ends the frame. Nothing is complete on disk before this.
    func finish() throws {
        guard !isDone else { return }; isDone = true
        var input = ZSTD_inBuffer(src: nil, size: 0, pos: 0)
        while try step(&input, ZSTD_e_end) != 0 {}
    }
    @discardableResult private func step(_ input: inout ZSTD_inBuffer, _ end: ZSTD_EndDirective) throws -> Int {
        var output = ZSTD_outBuffer(dst: room, size: roomSize, pos: 0)
        let left = ZSTD_compressStream2(context, &output, &input, end)
        guard ZSTD_isError(left) == 0 else { throw ArchiveError.scratchFull }
        if output.pos > 0 { do { try out.write(contentsOf: Data(bytesNoCopy: room, count: output.pos, deallocator: .none)) } catch { throw ArchiveError.scratchFull } }
        return left
    }
}
