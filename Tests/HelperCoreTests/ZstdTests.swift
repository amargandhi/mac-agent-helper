import Foundation
@testable import HelperCore
import Testing

// Made from synthetic text with zstd -qc. No encoder is needed to run the tests.
private let manyBlocks = "KLUv/QRYxAAAgGFiY2RlZjAxMjM0NTY3ODkBANr/J59LTAAACGEBAPz/ORACTQAACGEBAPxhHQgB3kcHLQ=="
private let huffman = "KLUv/QRYRQMAAkcWGnBp0wFAte+Skl42qjSyxXcAWIWrEwoAVecFmM0ZLsdG1HZ2g7Q2NmAje0dlWnGyh2bnXHL2VODs2VujOTYIabBicWc07YVLmimkFE6k5ESkJdiAVDmM5ggDAF56KKAm4DuzVWbNsxut"

private func withPacked<T>(_ data: Data, _ body: (FileHandle) throws -> T) throws -> T {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try data.write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
    return try body(file)
}

@Suite struct ZstdTests {
    private let magic = Data([0x28,0xb5,0x2f,0xfd])
    private func unpack(_ data: Data, limit: Int = 1 << 30, end: Double = .infinity) throws -> Data {
        try withPacked(data) { file in
            let reader = ZstdReader(file, limit: limit)
            var output = Data()
            while let part = try reader.read(upToCount: 997, end: end) { output.append(part) }
            return output
        }
    }

    @Test func declaredSizeLeavesTheReaderAlone() throws {
        let run = magic + Data([0x20,4,35,0,0,33])
        try withPacked(run + run) { file in
            var clock = 0.0
            let reader = ZstdReader(file, limit: 8) { defer { clock += 1 }; return clock }
            #expect(ZstdReader.declared(file.fileDescriptor) == 4)
            #expect(try file.offset() == 0)
            #expect(throws: CancellationError.self) { try reader.verify(end: 2) }
            let offset = try file.offset()
            #expect(ZstdReader.declared(file.fileDescriptor) == 4)
            #expect(try file.offset() == offset)
            #expect(try reader.read(upToCount: 4) == Data("!!!!".utf8))
            try reader.verify(end: .infinity)
        }
        let sizes: [([UInt8], Int)] = [([0x20,0], 0), ([0x60,1,2], 769), ([0x80,56,1,2,3,0], 197121),
                                        ([0xc0,56,1,2,3,4,5,0,0,0], 0x504030201)]
        for (header, size) in sizes {
            try withPacked(magic + Data(header) + Data([1,0,0])) { file in
                #expect(ZstdReader.declared(file.fileDescriptor) == size)
            }
        }
    }

    @Test func missingOrInvalidSizeLeavesChecksToTheReader() throws {
        let skip = Data([0x50,0x2a,0x4d,0x18,0,0,0,0])
        let run = magic + Data([0x20,4,35,0,0,33])
        for data in [skip + run, magic + Data([0,56,1,0,0])] {
            try withPacked(data) { file in
                #expect(ZstdReader.declared(file.fileDescriptor) == nil)
                try ZstdReader(file).verify(end: .infinity)
            }
        }
        let invalid: [([UInt8], ZstdReader.Fault)] = [([0x80,56,1], .corrupt), ([0x28,4], .corrupt),
                                                     ([0x21,1,0], .dictionary), ([0xe0] + Array(repeating: 255, count: 8), .limit)]
        for (header, fault) in invalid {
            try withPacked(magic + Data(header)) { file in
                #expect(ZstdReader.declared(file.fileDescriptor) == nil)
                #expect(throws: fault) { try ZstdReader(file).verify(end: .infinity) }
            }
        }
    }

    @Test func pausesDoNotSpendTheDecoderAllowance() throws {
        let data = try #require(Data(base64Encoded: manyBlocks))
        try withPacked(data) { file in
            var clock = 0.0
            let reader = ZstdReader(file, limit: 1 << 20) { defer { clock += 1 }; return clock }
            // Interrupt verification just after the first block. An hour of caller work is free.
            #expect(throws: CancellationError.self) { try reader.verify(end: 2) }
            clock += 3600
            try reader.verify(end: clock + 30)
            #expect(try reader.read(upToCount: 1) == nil)
        }
        try withPacked(data) { file in
            var clock = 0.0
            let reader = ZstdReader(file, limit: 1 << 20) { defer { clock += 65 }; return clock }
            #expect(throws: ZstdReader.Fault.timeout) { try reader.verify(end: .infinity) }
        }
    }

    @Test func framesResetHistoryAndShareTheLimit() throws {
        let raw = try #require(Data(base64Encoded: "KLUv/QRYKQAAaGVsbG+jbZ+I"))
        let skip = Data([0x5f,0x2a,0x4d,0x18,3,0,0,0,4,5,6])
        let run = magic + Data([0x20,4,35,0,0,33])
        let data = raw + skip + run
        #expect(try unpack(data) == Data("hello!!!!".utf8))
        #expect(throws: ZstdReader.Fault.limit) { try unpack(data, limit: 8) }
        #expect(throws: ZstdReader.Fault.corrupt) { try unpack(raw + skip.dropLast()) }
        #expect(throws: CancellationError.self) { try unpack(data, end: 0) }
    }

    @Test func compressedLiteralsAndOverlappingMatches() throws {
        let data = try #require(Data(base64Encoded: huffman))
        let text = "The quick brown fox jumps over the lazy dog. The rain in Spain falls mainly on the plain. A stitch in time saves nine. "
        #expect(try unpack(data) == Data(String(repeating: text, count: 4).utf8))
        // All three sequence tables are transmitted. The same offsets recur throughout.
        let dynamic = try #require(Data(base64Encoded: "KLUv/QRY3QIAAsUMD8C1GA+2VWS7OzMzWVVPCGH8////tm3bdtu2bUuSJElu27ZtkiRJGgFwl5MphwRhyiEBRKggvt4BsJPSARAqflarm+1KQOZog2JEDwibQSeQBoAABxFgU3P4D4I="))
        let rows = (0..<70).map { "code\($0)\n" }.joined()
        #expect(try unpack(dynamic) == Data(rows.utf8))
        let large = try #require(Data(base64Encoded: manyBlocks))
        #expect(try unpack(large) == Data(String(repeating: "abcdef0123456789", count: 20_000).utf8))
        #expect(throws: ZstdReader.Fault.limit) { try unpack(large, limit: 1024) }
    }

    @Test func fourHuffmanStreamsThenReuseTheTree() throws {
        // Two symbols of weight one. Four streams each produce 0,1.
        let streams = Data([1,0,1,0,1,0,5,5,5,5,0])
        let first = Data([0x84,0,0,0x86,0,3,128,0x10]) + streams
        let second = Data([0x75,0,0,0x87,0x80,2]) + streams
        let data = magic + Data([0x20,16]) + first + second
        #expect(try unpack(data) == Data((0..<16).map { UInt8($0 % 2) }))
        #expect(throws: ZstdReader.Fault.corrupt) { try unpack(magic + Data([0x20,16]) + second) }
    }

    @Test func matchAcrossTheWindowBoundary() throws {
        // One KiB window. The final match starts two bytes before the ring wraps.
        let prefix = magic + Data([0,0,0x42,31,0,120,216,0,0]) + Data("abcdefghijklmnopqrstuvwxyza".utf8)
        let match = Data([61,0,0,0,1,0x54,0,3,2,8])
        let expected = Data(repeating: 120, count: 1000) + Data("abcdefghijklmnopqrstuvwxyzawxyza".utf8)
        #expect(try unpack(prefix + match) == expected)
        #expect(throws: ZstdReader.Fault.corrupt) { try unpack(magic + Data([0,0]) + match) }
    }

    @Test func damagedOrUnsupportedFrames() throws {
        let good = try #require(Data(base64Encoded: "KLUv/QRYVQAAGGFiYwEAJqpuCCusnY8="))
        #expect(try unpack(good) == Data(String(repeating: "abc", count: 100).utf8))
        var flipped = good; flipped[10] ^= 1
        #expect(throws: ZstdReader.Fault.checksum) { try unpack(flipped) }
        for cut in good.indices {
            #expect(throws: ZstdReader.Fault.corrupt) { try unpack(Data(good.prefix(cut))) }
        }
        #expect(throws: ZstdReader.Fault.dictionary) { try unpack(magic + Data([0x21,1,0])) }
        #expect(throws: ZstdReader.Fault.limit) { try unpack(magic + Data([0,0xff])) }
        #expect(throws: ZstdReader.Fault.limit) { try unpack(magic + Data([0xe0]) + Data(repeating: 255, count: 8)) }
        #expect(throws: ZstdReader.Fault.corrupt) { try unpack(magic + Data([0x20,5,7,0,0])) }
    }
}

#if !DEBUG
extension CoreSpeedTests {
    @Test func packedChats() async throws {
        let frame = try #require(Data(base64Encoded: manyBlocks))
        var data = Data()
        for _ in 0..<32 { data.append(frame) }
        try await Self.time("decode 10.24 MB of packed chats", 5) {
            let count = try withPacked(data) { file in
                let reader = ZstdReader(file)
                var n = 0
                while let block = try reader.read(upToCount: 65536) { n += block.count }
                return n
            }
            #expect(count == 10_240_000)
        }
    }
}
#endif
