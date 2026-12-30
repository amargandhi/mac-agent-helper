import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Testing
@testable import ReplayKit

/// Every file here is made of drawn shapes, in a folder of its own that goes away again.
@Suite struct ReplayFileTests {
    final class Folder {
        let url = FileManager.default.temporaryDirectory.appending(path: "replay-file-\(UUID().uuidString)", directoryHint: .isDirectory)
        init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: url) }
        /// Hidden ones too, so a part that was left behind is seen.
        var names: [String] { (try? FileManager.default.contentsOfDirectory(atPath: url.path).sorted()) ?? ["cannot be read"] }
    }
    struct Private: Error { let path = "very-private-name" }

    /// Four seconds as in the real one, but small and with few frames.
    private let small = ReplayFile.Take(width: 160, height: 90, step: 20)

    /// A graph that grows over a dark gradient.
    private static func graph(_ progress: Double, _ width: Int, _ height: Int) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB)), w = Double(width), h = Double(height)
        let c = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let back = try #require(CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: 0.05, green: 0.06, blue: 0.12, alpha: 1), CGColor(srgbRed: 0.12, green: 0.08, blue: 0.2, alpha: 1)] as CFArray, locations: nil))
        c.drawLinearGradient(back, start: .zero, end: CGPoint(x: w, y: h), options: [])
        c.setFillColor(CGColor(srgbRed: 1, green: 0.6, blue: 0.3, alpha: 1))
        for i in 0..<40 where Double(i) / 40 < progress { c.fill(CGRect(x: w * Double(i) / 40, y: 0, width: w / 50, height: h * Double(i + 4) / 60)) }
        return try #require(c.makeImage())
    }
    /// Nothing in it can be made small.
    private static func noise(_ progress: Double, _ width: Int, _ height: Int) throws -> CGImage {
        var random = SystemRandomNumberGenerator(), bytes = Data(capacity: width * height * 4)
        for _ in 0..<width * height { withUnsafeBytes(of: UInt32.random(in: .min ... .max, using: &random)) { bytes.append(contentsOf: $0) } }
        let provider = try #require(CGDataProvider(data: bytes as CFData)), space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space, bitmapInfo: .init(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }
    /// The colour of one point from the lower left, both 0...1.
    private func colour(_ image: CGImage, _ x: Double, _ y: Double) throws -> [Int] {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let c = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try #require(c.data).assumingMemoryBound(to: UInt8.self), at = (Int((1 - y) * Double(image.height - 1)) * image.width + Int(x * Double(image.width - 1))) * 4
        return (0..<3).map { Int(data[at + $0]) }
    }
    private func near(_ a: [Int], _ b: [Int], _ most: Int) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= most } }

    struct Parts { var version = "", delays: [Int] = [], loops: Int?, others = 0, complete = false }
    /// Reads the bytes by the GIF rules and not with ImageIO, which also wrote them.
    private func parts(_ data: Data) throws -> Parts {
        let b = [UInt8](data); var p = Parts(), at = 13
        p.version = String(decoding: b[..<6], as: UTF8.self)
        if b[10] & 0x80 != 0 { at += 3 * (2 << Int(b[10] & 7)) }
        func blocks() -> [UInt8] { var all: [UInt8] = []; while at < b.count, b[at] != 0 { let n = Int(b[at]); all += b[(at + 1)...min(b.count - 1, at + n)]; at += n + 1 }; at += 1; return all }
        while at < b.count {
            switch b[at] {
            case 0x3B: p.complete = at == b.count - 1; return p
            case 0x21:
                let kind = b[at + 1]; at += 2; let x = blocks()
                if kind == 0xF9 { p.delays.append(Int(x[1]) | Int(x[2]) << 8) }
                else if kind == 0xFF, x.starts(with: Array("NETSCAPE2.0".utf8)) { p.loops = Int(x[12]) | Int(x[13]) << 8 }
                else { p.others += 1 }
            case 0x2C:
                let flags = b[at + 9]; at += 10
                if flags & 0x80 != 0 { at += 3 * (2 << Int(flags & 7)) }
                at += 1; _ = blocks()
            default: p.others += 1; return p
            }
        }
        return p
    }

    // MARK: - What is in it

    /// The real size and number of frames, read back from the disk.
    @Test func aWholeReplayIsSmallLoopsAndTakesFourSeconds() throws {
        let folder = try Folder(), url = folder.url.appending(path: "replay.gif")
        try ReplayFile.write(to: url, format: .gif, draw: Self.graph)
        let data = try Data(contentsOf: url), p = try parts(data)
        #expect(data.count < 4_500_000 && data.count > 10_000)
        #expect(p.version == "GIF89a" && p.loops == 0 && p.others == 0 && p.complete)
        // A column comes up in 40 of the 100 frames, and the others only make the one before stay longer.
        #expect(p.delays.count == 41 && p.delays.allSatisfy { $0 >= 4 } && p.delays.reduce(0, +) == 400)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil)), n = CGImageSourceGetCount(source), orange = [255, 153, 77]
        #expect(n == 41)
        let first = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)), middle = try #require(CGImageSourceCreateImageAtIndex(source, 20, nil)), last = try #require(CGImageSourceCreateImageAtIndex(source, n - 1, nil))
        for i in [first, middle, last] { #expect(i.width == 960 && i.height == 540) }
        #expect(!near(try colour(first, 0.108, 0.02), orange, 60)); #expect(near(try colour(middle, 0.108, 0.02), orange, 3)); #expect(!near(try colour(middle, 0.983, 0.02), orange, 60)); #expect(near(try colour(last, 0.983, 0.02), orange, 3))
        let truth = try Self.graph(1, 960, 540)
        for (x, y) in [(0.02, 0.95), (0.5, 0.9), (0.97, 0.97)] { #expect(near(try colour(last, x, y), try colour(truth, x, y), 10)) }
    }
    @Test func everyWayTakesFourSecondsInEvenSteps() {
        for t in ReplayFile.Take.all {
            #expect(t.frames * t.step == 400 && t.step >= 2 && t.width * 9 == t.height * 16)
            let all = (0..<t.frames).map(t.progress); #expect(all.first == 0 && all.last == 1); #expect(zip(all, all.dropFirst()).allSatisfy { abs($1 - $0 - 1 / Double(t.frames - 1)) < 1e-9 })
        }
    }
    @Test func whatNeverMovesIsOnePicture() throws {
        let folder = try Folder(), url = folder.url.appending(path: "a.gif"); try ReplayFile.write(to: url, format: .gif, takes: [small]) { _, w, h in try Self.graph(0.5, w, h) }
        let p = try parts(Data(contentsOf: url)); #expect(p.delays == [400] && p.complete)
    }
    /// Each frame is put together from what changed. So one mistake would stay to the end.
    @Test func everyFrameLooksAsItWasDrawn() throws {
        let folder = try Folder(), url = folder.url.appending(path: "a.gif"), take = ReplayFile.Take(width: 160, height: 90, step: 10); var bright = 0
        // A block that moves over what was there and off it again.
        let draw: ReplayFile.Draw = { p, w, h in
            let c = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            c.draw(try Self.graph(0.7, w, h), in: CGRect(x: 0, y: 0, width: w, height: h)); c.setFillColor(CGColor(srgbRed: 0.2, green: 0.8, blue: 1, alpha: 1)); c.fill(CGRect(x: (p * Double(w - 20)).rounded(), y: 30, width: 20, height: 20)); return c.makeImage()!
        }
        try ReplayFile.write(to: url, format: .gif, takes: [take], draw: draw)
        let source = try #require(CGImageSourceCreateWithData(Data(contentsOf: url) as CFData, nil)); #expect(CGImageSourceGetCount(source) == take.frames)
        for i in 0..<take.frames {
            let seen = try #require(CGImageSourceCreateImageAtIndex(source, i, nil)), was = try draw(take.progress(i), 160, 90)
            for (x, y) in [(0.05, 0.4), (0.3, 0.45), (0.5, 0.5), (0.7, 0.4), (0.9, 0.45), (0.5, 0.95)] { let a = try colour(seen, x, y), b = try colour(was, x, y); #expect(near(a, b, 10)); if near(b, [51, 204, 255], 1) { bright += 1 } }
        }
        #expect(bright > 5)
    }
    @Test func theStillOneIsTheEndWithoutMetadata() throws {
        let folder = try Folder(), url = folder.url.appending(path: "replay.png"); var asked: [Double] = []
        try ReplayFile.write(to: url, format: .png) { asked.append($0); return try Self.graph($0, $1, $2) }
        #expect(asked == [1])
        let data = try Data(contentsOf: url), source = try #require(CGImageSourceCreateWithData(data as CFData, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 960 && image.height == 540 && CGImageSourceGetCount(source) == 1); #expect(near(try colour(image, 0.983, 0.02), [255, 153, 77], 1))
        for word in ["eXIf", "tEXt", "iTXt", "zTXt", "tIME"] { #expect(data.range(of: Data(word.utf8)) == nil) }
    }
    @Test func aPngThatIsCutShortIsRefused() throws {
        #expect(throws: ReplayError.encodingFailed) { try ReplayFile.plain(png: Data("no picture".utf8)) }
        #expect(throws: ReplayError.encodingFailed) { try ReplayFile.plain(png: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xFF, 0xFF, 0xFF, 0xFF, 0x49, 0x44, 0x41, 0x54, 0, 0, 0, 0])) }
    }
    /// Through the renderer that the app has. What a chat shows before a click is the finished picture, and so is the end.
    @Test(arguments: ReplayMetric.allCases) func aCardBecomesAFile(_ metric: ReplayMetric) throws {
        let folder = try Folder(), samples = (0...30).map { ReplayCard.Sample(seconds: Double($0) * 60, tokens: $0 * $0 * 1000, subagents: $0 * 9000, usd: Double($0) / 25, used: Double($0 * 3)) }
        let card = try ReplayCard(metric: metric, samples: samples, branches: metric == .branches ? [.init(parent: nil, start: 0, end: 1800, tokens: 900_000), .init(parent: 0, start: 300, end: 900, tokens: 270_000)] : [], totalTokens: 1_170_000, estimatedUSD: 1.2, partial: true, duration: 1800)
        for format in ReplayFormat.allCases { try ReplayFile.write(card, to: folder.url.appending(path: "card.\(format.rawValue)"), format: format) }
        #expect(folder.names == ["card.gif", "card.png"])
        let data = try Data(contentsOf: folder.url.appending(path: "card.gif")), p = try parts(data); #expect(data.count < 1_000_000 && p.complete && p.others == 0 && p.delays.reduce(0, +) == 400 && p.delays.count > 50)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil)), first = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)), last = try #require(CGImageSourceCreateImageAtIndex(source, p.delays.count - 1, nil)), truth = try ReplayArt.frame(card, progress: 1, width: 960, height: 540)
        for i in 0..<60 { let x = Double(i % 10) / 9, y = Double(i / 10) / 5, t = try colour(truth, x, y); #expect(near(try colour(first, x, y), t, 10)); #expect(near(try colour(last, x, y), t, 10)) }
    }

    // MARK: - Size

    @Test func whatIsTooLargeIsMadeSmallerAndThenRefused() throws {
        let folder = try Folder(), url = folder.url.appending(path: "a.gif"), big = ReplayFile.Take(width: 80, height: 45, step: 200), tiny = ReplayFile.Take(width: 32, height: 18, step: 200)
        try ReplayFile.write(to: url, format: .gif, takes: [big, tiny], most: 5_000, draw: Self.noise)
        let data = try Data(contentsOf: url), source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(data.count <= 5_000); #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 32)
        for format in ReplayFormat.allCases {
            #expect(throws: ReplayError.tooLarge) { try ReplayFile.write(to: folder.url.appending(path: "b"), format: format, takes: [big, tiny], most: 100, draw: Self.noise) }
        }
        #expect(folder.names == ["a.gif"])
    }

    // MARK: - The name

    @Test(arguments: ReplayFormat.allCases) func aNameThatIsTakenIsLeftAlone(_ format: ReplayFormat) throws {
        let folder = try Folder(), files = FileManager.default, old = Data("mine".utf8)
        let file = folder.url.appending(path: "file"), alias = folder.url.appending(path: "alias"), nowhere = folder.url.appending(path: "nowhere"), inner = folder.url.appending(path: "inner")
        try old.write(to: file); try files.createSymbolicLink(at: alias, withDestinationURL: file)
        try files.createSymbolicLink(atPath: nowhere.path, withDestinationPath: folder.url.path + "/missing"); try files.createDirectory(at: inner, withIntermediateDirectories: false)
        var drawn = 0
        for url in [file, alias, nowhere, inner] {
            #expect(throws: ReplayError.fileExists) { try ReplayFile.write(to: url, format: format, takes: [small]) { drawn += 1; return try Self.graph($0, $1, $2) } }
        }
        #expect(drawn == 0); #expect(try Data(contentsOf: file) == old); #expect(folder.names == ["alias", "file", "inner", "nowhere"])
    }
    /// It was free at the start and is taken while the frames are drawn.
    @Test(arguments: [false, true]) func aNameTakenDuringTheWorkIsLeftAlone(_ alias: Bool) throws {
        let folder = try Folder(), url = folder.url.appending(path: "a.gif"), missing = folder.url.path + "/missing"
        #expect(throws: ReplayError.fileExists) {
            try ReplayFile.write(to: url, format: .gif, takes: [small]) {
                if $0 == 1 { if alias { symlink(missing, url.path) } else { try? Data("mine".utf8).write(to: url, options: .withoutOverwriting) } }
                return try Self.graph($0, $1, $2)
            }
        }
        #expect(folder.names == ["a.gif"])
        if alias { #expect(try FileManager.default.destinationOfSymbolicLink(atPath: url.path) == missing) } else { #expect(try Data(contentsOf: url) == Data("mine".utf8)) }
    }
    /// The folder's own name now leads somewhere else. The file goes where it was asked for.
    @Test func aFolderSwappedDuringTheWorkIsNotFollowed() throws {
        let top = try Folder(), files = FileManager.default, a = top.url.appending(path: "a"), moved = top.url.appending(path: "moved"), other = top.url.appending(path: "other")
        for u in [a, other] { try files.createDirectory(at: u, withIntermediateDirectories: false) }
        var done = false
        try ReplayFile.write(to: a.appending(path: "x.gif"), format: .gif, takes: [small]) {
            if !done { done = true; try files.moveItem(at: a, to: moved); try files.createSymbolicLink(at: a, withDestinationURL: other) }
            return try Self.graph($0, $1, $2)
        }
        #expect(try files.contentsOfDirectory(atPath: other.path).isEmpty); #expect(try files.contentsOfDirectory(atPath: moved.path) == ["x.gif"])
    }
    @Test func onlyThePersonMayReadIt() throws {
        let folder = try Folder(), url = folder.url.appending(path: "a.gif"); try ReplayFile.write(to: url, format: .gif, takes: [small], draw: Self.graph)
        var s = stat(); #expect(lstat(url.path, &s) == 0 && s.st_mode & 0o777 == 0o600 && s.st_mode & S_IFMT == S_IFREG && s.st_nlink == 1)
    }

    // MARK: - What goes wrong

    @Test func noErrorSaysAPath() throws {
        let folder = try Folder(), secret = "very-private-name", locked = folder.url.appending(path: "locked-\(secret)")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o500])
        let file = folder.url.appending(path: "file-\(secret)"); try Data().write(to: file)
        let all: [(URL, POSIXErrorCode)] = [(folder.url.appending(path: "\(secret)/a.gif"), .ENOENT), (locked.appending(path: "a.gif"), .EACCES), (file.appending(path: "a.gif"), .ENOTDIR),
                                            (folder.url.appending(path: String(repeating: "a", count: 300)), .ENAMETOOLONG), (try #require(URL(string: "https://example.com/\(secret).gif")), .EINVAL)]
        for (url, code) in all {
            let e = #expect(throws: POSIXError.self) { try ReplayFile.write(to: url, format: .gif, takes: [small], draw: Self.graph) }
            let says = try #require(e.map { "\($0) \(String(reflecting: $0)) \($0.localizedDescription) \(($0 as NSError).userInfo)" })
            #expect(e?.code == code); #expect(!says.contains(secret), "\(says)")
        }
        let e = #expect(throws: ReplayError.self) { try ReplayFile.write(to: folder.url.appending(path: "a.gif"), format: .gif, takes: [small]) { _, _, _ in throw Private() } }
        #expect(e == .renderFailed); #expect(folder.names == ["file-\(secret)", "locked-\(secret)"])
    }
    @Test func aFrameOfAnotherSizeIsRefused() throws {
        let folder = try Folder()
        for format in ReplayFormat.allCases { #expect(throws: ReplayError.renderFailed) { try ReplayFile.write(to: folder.url.appending(path: "a"), format: format, takes: [small]) { p, _, _ in try Self.graph(p, 20, 20) } } }
        #expect(throws: ReplayError.noData) { try ReplayFile.write(to: folder.url.appending(path: "a"), format: .gif, takes: [small]) { _, _, _ in throw ReplayError.noData } }
        #expect(folder.names == [])
    }

    // MARK: - Stopping, and several at once

    /// Cancelled while a frame is drawn: no other frame is, and nothing is in the folder. Four are drawn for the colours, and 24 is the last.
    @Test(arguments: [1, 4, 5, 12, 24]) func stoppedAtOnceWithoutATrace(_ at: Int) async throws {
        let folder = try Folder(), url = folder.url.appending(path: "a.gif"), take = small
        let drawn = await Task.detached { () -> Int in
            var n = 0
            _ = #expect(throws: CancellationError.self) {
                try ReplayFile.write(to: url, format: .gif, takes: [take]) { n += 1; if n == at { withUnsafeCurrentTask { $0?.cancel() } }; #expect(!Thread.isMainThread); return try Self.graph($0, $1, $2) }
            }
            return n
        }.value
        #expect(take.frames + 4 == 24); #expect(drawn == at); #expect(folder.names == [])
    }
    @Test func aStillOneStopsToo() async throws {
        let folder = try Folder(), url = folder.url.appending(path: "a.png"), take = small
        await Task.detached { _ = #expect(throws: CancellationError.self) { try ReplayFile.write(to: url, format: .png, takes: [take]) { withUnsafeCurrentTask { $0?.cancel() }; return try Self.graph($0, $1, $2) } } }.value
        #expect(folder.names == [])
    }
    @Test func ofManyAtOnceWithOneNameOneWins() async throws {
        let folder = try Folder(), url = folder.url.appending(path: "a.gif"), take = small
        let won = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 { group.addTask {
                do { try ReplayFile.write(to: url, format: .gif, takes: [take], draw: Self.graph); return true } catch { #expect(error as? ReplayError == .fileExists); return false }
            } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(won == 1); #expect(folder.names == ["a.gif"]); #expect(try parts(Data(contentsOf: url)).complete)
    }
    @Test func manyAtOnceWithTheirOwnNamesAreAllWhole() async throws {
        let folder = try Folder(), base = folder.url, take = small
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<8 { group.addTask { try ReplayFile.write(to: base.appending(path: "\(i).gif"), format: .gif, takes: [take], draw: Self.graph) } }
            try await group.waitForAll()
        }
        #expect(folder.names == (0..<8).map { "\($0).gif" })
        let all = try folder.names.map { try Data(contentsOf: base.appending(path: $0)) }; #expect(Set(all).count == 1); #expect(try parts(all[0]).delays.count == take.frames)
    }
}
