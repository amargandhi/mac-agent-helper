import Darwin
import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct PackedChatTests {
    // Raw blocks in a frame with a 128 KiB window. The optional final checksum is deliberately wrong.
    static func frame(_ text: String, damaged: Bool = false, declared: Int? = nil) -> Data {
        let bytes = Data(text.utf8)
        var out = Data([0x28,0xb5,0x2f,0xfd,damaged ? 4 : 0,56])
        if let declared {
            out[4] |= 0x80
            withUnsafeBytes(of: UInt32(declared).littleEndian) { out.append(contentsOf: $0) }
        }
        for start in stride(from: 0, to: max(1, bytes.count), by: 131072) {
            let end = min(start + 131072, bytes.count)
            let h = ((end - start) << 3) | (end == bytes.count ? 1 : 0)
            out.append(contentsOf: [UInt8(h & 255), UInt8((h >> 8) & 255), UInt8(h >> 16)])
            out.append(bytes[start..<end])
        }
        if damaged { out.append(Data(repeating: 0, count: 4)) }
        return out
    }

    private final class Sample {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".jsonl.zst")
        let slot = PackedPass()
        init(_ data: Data) throws { try data.write(to: url, options: .withoutOverwriting) }
        deinit { try? FileManager.default.removeItem(at: url) }
        func open(limit: Int = 1 << 30, end: Double = .infinity) throws -> PackedChat {
            let input = try FileHandle(forReadingFrom: url)
            var s = stat()
            try #require(fstat(input.fileDescriptor, &s) == 0)
            return try PackedChat.open(TranscriptFile(url.path, s), input, s, limit: limit, end: end, slot: slot)
        }
    }

    private func rest(_ chat: PackedChat) throws -> Data {
        var data = Data()
        while true {
            let part = try chat.read(1 << 20, end: .infinity)
            if part.isEmpty { return data }
            if chat.keepsText { try #require(part.count <= 128 << 10) }
            data.append(part)
        }
    }

    @Test(arguments: [0, 1, 127, 131071, 131072, 131073, 1048583])
    func checkedTextAndSecondPassAgree(_ size: Int) throws {
        let text = String(String(repeating: "orchard", count: size / 7 + 1).prefix(size)), bytes = Data(text.utf8)
        for keep in [true, false] {
            let sample = try Sample(Self.frame(text, declared: keep ? size : nil))
            let chat = try sample.open(limit: size)
            #expect(chat.keepsText == keep)
            try chat.seek(Int64(size / 2), end: .infinity)
            #expect(throws: CancellationError.self) { try chat.read(13, end: 0) }
            #expect(try chat.read(13, end: .infinity) == bytes.dropFirst(size / 2).prefix(13))
            try chat.seek(0, end: .infinity)
            #expect(try rest(chat) == bytes)
            try chat.seek(Int64(size / 3), end: .infinity)
            #expect(try rest(chat) == bytes.dropFirst(size / 3))
            try chat.seek(Int64(size), end: .infinity)
            #expect(try chat.read(1, end: .infinity).isEmpty)
            #expect(throws: ZstdReader.Fault.corrupt) { try chat.seek(Int64(size + 1), end: .infinity) }
            if keep { #expect(sample.slot.replayed == 0) }
        }
    }

    @Test func followingFrameNeedsASecondPass() throws {
        let first = Self.frame("one", declared: 3)
        let sample = try Sample(first + Self.frame("two", declared: 3))
        let chat = try sample.open()
        #expect(chat.keepsText == false)
        #expect(try rest(chat) == Data("onetwo".utf8))
        // A later frame can make up exactly what the hook took.
        let extra = try Sample(first + Self.frame("!"))
        extra.slot.beforeVerify = { _ = try $0.read(upToCount: 1) }
        let resumed = try extra.open()
        #expect(resumed.keepsText == false)
        #expect(try rest(resumed) == Data("one!".utf8))
        let damaged = try Sample(first + Self.frame("two", damaged: true, declared: 3))
        #expect(throws: ZstdReader.Fault.checksum) { try damaged.open() }
        #expect(damaged.slot.path == nil)
    }

    @Test func wrongLengthsAndLimitsClearTheSlot() throws {
        for size in [2, 4] {
            let sample = try Sample(Self.frame("one", declared: size))
            #expect(throws: ZstdReader.Fault.corrupt) { try sample.open() }
            #expect(sample.slot.path == nil)
        }
        let sample = try Sample(Self.frame("one", declared: 3))
        #expect(throws: ZstdReader.Fault.limit) { try sample.open(limit: 2) }
        #expect(sample.slot.path == nil)
    }

    // Made-up lines, packed by zstd with their length and a checksum.
    private static let lines = "KLUv/WR+AUUHAHIIGxhweQOY/ifqcCsKpynDgf9ffyil3676/po8CEshO3WR75Uq/LCtZDrSXam0zln9w2CsOrTRa/QUz21N7u95VSsdnw3BUJwO12FkZwC659xMvO2QqeWm4LTwm+Nu/xytfMjyMe81/hcIzKOPC0SocbZJ18Z+B4AkGDm7AxAQQwpZyHAkYDS2fF/QkwS6Qi6CO3MVW5bFBiY4kRJN5iWqcbyXMHWhZqM3WIzzWPmKV5HO6nYg93NNWxb9ELpw0bbr+sAzj3nLm+BiHcQYID/Dy2FanHoORCLP85YJGryqBmTQMajwhVX6coUH"
    /// Cut off after every byte, with every byte damaged, and with something after the end: the same refusal as the two passes give, or the same text.
    @Test func damageAndCutsAreRefusedAsBefore() throws {
        let packed = try #require(Data(base64Encoded: Self.lines)), raw = Self.frame("amber birch cedar", declared: 17)
        func before(_ data: Data, _ limit: Int) throws -> Result<Data, ZstdReader.Fault> {
            let sample = try Sample(data)
            do {
                try ZstdReader(FileHandle(forReadingFrom: sample.url), limit: limit).verify(end: .infinity)
                let second = ZstdReader(try FileHandle(forReadingFrom: sample.url), limit: limit); var text = Data()
                while let part = try second.read(upToCount: 1 << 20) { text.append(part) }
                return .success(text)
            } catch let fault as ZstdReader.Fault { return .failure(fault) }
        }
        var refused = 0, kept = 0
        for whole in [packed, raw] {
            var all: [(String, Data)] = [("whole", whole), ("twice", whole + whole), ("one more byte", whole + Data([0])), ("skipped part after it", whole + Data([0x50,0x2a,0x4d,0x18,2,0,0,0,1,2]))]
            for i in 0..<whole.count {
                all.append(("cut at \(i)", whole.prefix(i)))
                for bits in [UInt8(1), 0x10, 0x80, 0xFF] { var d = whole; d[i] ^= bits; all.append(("byte \(i) ^ \(bits)", d)) }
            }
            for (what, data) in all {
                for limit in [1 << 30, 600] {
                    let old = try before(data, limit), sample = try Sample(data), new: Result<Data, ZstdReader.Fault>
                    do { let chat = try sample.open(limit: limit); if chat.keepsText { kept += 1 }; new = .success(try rest(chat)) }
                    catch let fault as ZstdReader.Fault { new = .failure(fault); refused += 1; #expect(sample.slot.path == nil, "\(what)") }
                    #expect(new == old, "\(what), limit \(limit)")
                }
            }
        }
        #expect(refused > 1000 && kept > 5, "\(refused) \(kept)")
    }

    @Test func pausedCheckKeepsTheDecoder() throws {
        let text = "ab" + String(repeating: "c", count: 131072)
        let sample = try Sample(Self.frame(text, declared: text.utf8.count))
        #expect(throws: CancellationError.self) { try sample.open(end: 0) }
        #expect(sample.slot.path == sample.url.path)
        let chat = try sample.open()
        #expect(chat.keepsText)
        #expect(try rest(chat) == Data(text.utf8))

        // The test hook takes two bytes across a pause. The rest alone cannot stand for the chat.
        sample.slot.clear()
        sample.slot.paced = true
        sample.slot.beforeVerify = { reader in
            let byte = try reader.read(upToCount: 1); #expect(byte == Data("a".utf8))
            throw CancellationError()
        }
        #expect(throws: PackedPass.Rest.self) { try sample.open() }
        sample.slot.paced = false
        sample.slot.beforeVerify = { reader in
            let byte = try reader.read(upToCount: 1); #expect(byte == Data("b".utf8))
        }
        let resumed = try sample.open()
        #expect(resumed.keepsText == false)
        #expect(try rest(resumed) == Data(text.utf8))
    }

    @Test func checkedTextRefusesAReplacementAtEOF() throws {
        let sample = try Sample(Self.frame("one", declared: 3))
        let chat = try sample.open()
        try #require(chat.keepsText)
        #expect(try chat.read(3, end: .infinity) == Data("one".utf8))
        try Self.frame("two", declared: 3).write(to: sample.url, options: .atomic)
        #expect(throws: CancellationError.self) { try chat.read(1, end: 0) }
        #expect(throws: CocoaError.self) { try chat.read(1, end: .infinity) }
        #expect(sample.slot.path == nil)
    }

    @Test(arguments: [false, true])
    func keepsUpToSixteenMiB(_ extra: Bool) throws {
        // 128 full RLE blocks, with or without one more letter.
        var data = Data([0x28,0xb5,0x2f,0xfd,0x80,56,extra ? 1 : 0,0,0,1])
        for _ in 0..<127 { data.append(contentsOf: [2,0,16,97]) }
        data.append(contentsOf: [extra ? 2 : 3,0,16,97])
        if extra { data.append(contentsOf: [11,0,0,97]) }
        let sample = try Sample(data), chat: PackedChat
        sample.slot.paced = true
        do { chat = try sample.open() }
        catch is PackedPass.Rest { sample.slot.paced = false; chat = try sample.open() }
        #expect(chat.keepsText == !extra)
        try chat.seek(1, end: .infinity)
        #expect(sample.slot.replayed == (extra ? 1 : 0))
        #expect(try chat.read(2, end: .infinity) == Data("aa".utf8))
        if !extra {
            try chat.seek((16 << 20) - 1, end: .infinity)
            #expect(try rest(chat) == Data("a".utf8))
        }
    }

    @Test func declaredSizeCannotPublishBeforeTheChecksum() async throws {
        let m = try await UsageMac(), z = m.chats.appending(path: "other.jsonl.zst")
        try m.write([prompt]); try m.date("a.jsonl", at("2026-05-01T08:00:00Z"))
        _ = await m.engine.index(deadline: 60)
        let rows = (0..<3500).map { reply("m\($0)", "2026-05-01T10:00:00Z", out: 1, session: "s") }
        let text = prompt.replacingOccurrences(of: "orchard", with: "viaduct") + rows.joined(separator: "\n") + "\n"
        let bad = Self.frame(text, damaged: true, declared: text.utf8.count)
        try bad.write(to: z); try m.date("other.jsonl.zst", at("2026-05-01T09:00:00Z"))
        _ = await m.engine.index(deadline: 60)
        #expect(try await m.report().total.tokens.output == 0)
        #expect(try await m.engine.search("orchard", limit: 5).count == 1)
        #expect(try await m.engine.search("viaduct", limit: 5).isEmpty)
        #expect(try await m.engine.pastRead() == false)
    }

    @Test func lateDamageCannotPublishABatchOrReplaceSearchResults() async throws {
        let m = try await UsageMac()
        try m.write([prompt]); try m.date("a.jsonl", at("2026-05-01T08:00:00Z"))
        _ = await m.engine.index(deadline: 60)
        let z = m.chats.appending(path: "other.jsonl.zst")
        let rows = (0..<3500).map { reply("m\($0)", "2026-05-01T10:00:00Z", out: 1, session: "s") }
        let replacement = prompt.replacingOccurrences(of: "orchard", with: "viaduct") + rows.joined(separator: "\n") + "\n"
        let bad = Self.frame(replacement + String(repeating: " ", count: 1 << 20), damaged: true)
        try bad.write(to: z); try m.date("other.jsonl.zst", at("2026-05-01T09:00:00Z"))
        _ = await m.engine.index(deadline: 60)
        #expect(try await m.report().total.tokens.output == 0)
        #expect(try await m.engine.search("orchard", limit: 5).count == 1)
        #expect(try await m.engine.search("viaduct", limit: 5).isEmpty)
        #expect(try await !m.engine.pastRead())
        try Self.frame(replacement).write(to: z, options: .atomic)
        _ = await m.engine.index(deadline: 60)
        #expect(try await m.engine.pastRead())
    }

    @Test func replacementWithSameSizeAndDateRestarts() async throws {
        let m = try await UsageMac(), z = m.chats.appending(path: "a.jsonl.zst")
        let first = Self.frame(reply("a", "2026-05-01T10:00:00Z", out: 5) + "\n")
        let next = Self.frame(reply("b", "2026-05-01T10:00:00Z", out: 6) + "\n")
        try #require(first.count == next.count)
        let date = at("2026-05-01T12:00:00Z")
        try first.write(to: z); try m.date("a.jsonl.zst", date)
        let file = TranscriptFile(url: z, size: Int64(first.count), modified: date.timeIntervalSince1970)
        let reader = try UsageFileReader(file, last: nil, buffer: UsageBuffer(), places: UsagePlaces(), until: .infinity)
        _ = try reader.step()
        let mark = try reader.position()
        try #require(mark.offset > 0)
        #expect(try await m.total().output == 5)
        try next.write(to: z, options: .atomic); try m.date("a.jsonl.zst", date)
        let changed = try UsageFileReader(file, last: mark, buffer: UsageBuffer(), places: UsagePlaces(), until: .infinity)
        #expect(changed.mark.offset == 0)
        #expect(try await m.total().output == 11)
    }

    @Test func workCombinesBothFormsOfOneRun() async throws {
        let m = try await UsageMac(folderName: "codex:default")
        let head = [meta("c1", "2026-05-01T10:00:00Z"), record("resp_1", "2026-05-01T10:00:05Z", [100,0,0,10,0])]
        let one = #"{"type":"pr-link","prUrl":"https://github.com/sample/test/pull/1"}"#
        let two = #"{"type":"pr-link","prUrl":"https://github.com/sample/test/pull/2"}"#
        try m.write(head + [one])
        try Self.frame((head + [one, two]).joined(separator: "\n") + "\n").write(to: m.chats.appending(path: "a.jsonl.zst"))
        try await m.count()
        let found = await m.engine.made(since: .distantPast, runs: nil, seconds: 10)
        #expect(found.chats.count == 1)
        #expect(found.chats.first?.pulls.count == 2)
    }
}
