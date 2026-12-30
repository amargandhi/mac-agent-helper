import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes one new picture file of a replay, on this Mac only.
///
/// Call it away from the main thread. It stops with `CancellationError` when its task is cancelled. Everything is
/// made in memory first and checked, so the folder holds at most a complete copy under a hidden name for a moment.
/// A name that is taken is never replaced, whether by a file, a folder or an alias: that is `ReplayError.fileExists`.
/// What the system refuses, such as a full disk or a folder it may not write in, is a `POSIXError`. No error holds a path.
public enum ReplayFile {
    /// Below the 5 MB that chats and X take for a picture that moves.
    static let mostBytes = 4_500_000

    public static func write(_ card: ReplayCard, to url: URL, format: ReplayFormat = .gif) throws {
        try write(to: url, format: format) { try ReplayArt.frame(card, progress: $0, width: $1, height: $2) }
    }

    /// Draws the replay at a progress of 0...1 in a width and height.
    typealias Draw = (_ progress: Double, _ width: Int, _ height: Int) throws -> CGImage

    /// One way to make the animation. All of them take four seconds.
    struct Take: Equatable {
        /// In hundredths of a second, as in a GIF. With a step below 2 many viewers slow a picture down.
        static let length = 400
        var width = 960, height = 540, step = 4
        var frames: Int { Self.length / step }
        /// Even steps from 0 to 1. `ReplayArt` has the finished picture at both ends and does its own timing between them, with the rest on the end.
        func progress(_ frame: Int) -> Double { Double(frame) / Double(frames - 1) }

        /// Fewer frames first, as the size of the words matters more. Then a smaller picture, and no more tries.
        static let all = [Take(), Take(step: 8), Take(width: 768, height: 432, step: 8), Take(width: 640, height: 360, step: 10)]
    }

    static func write(to url: URL, format: ReplayFormat, takes: [Take] = Take.all, most: Int = mostBytes, draw: Draw) throws {
        // Before any work, so that a name that is taken costs nothing.
        let place = try Place(url)
        let data = switch format {
        case .gif: try gif(takes, most: most, draw: draw)
        case .png: try png(takes, most: most, draw: draw)
        }
        try place.put(data)
    }

    // MARK: - Pictures

    private static func gif(_ takes: [Take], most: Int, draw: Draw) throws -> Data {
        for take in takes {
            if let data = try autoreleasepool(invoking: { try gif(take, most: most, draw: draw) }) { return data }
        }
        throw ReplayError.tooLarge
    }

    /// nil when it is larger than `most`. That is seen as soon as it is, and no more frames are made.
    ///
    /// ImageIO encodes each frame on its own and they are joined here. Given all of them at once it keeps every one in memory (300 MB for 66 of
    /// them), takes 128 colours of its own choice, and cannot be stopped.
    private static func gif(_ take: Take, most: Int, draw: Draw) throws -> Data? {
        let canvas = try Canvas(take.width, take.height)
        // One set of colours for all frames. With one for each, still parts would flicker.
        var histogram = Histogram()
        for progress in [0, 0.2, 0.5, 0.8] {
            try autoreleasepool { histogram.add(try canvas.pixels(of: frame(draw, progress, take))) }
        }
        let film = Film(histogram.palette(), take.width, take.height)
        var out = GIF(film.table, take.width, take.height)
        for i in 0..<take.frames {
            try autoreleasepool {
                if let change = film.next(try canvas.pixels(of: frame(draw, take.progress(i), take))) {
                    try out.add(change, asBefore: i > 0 ? film.asBefore : nil, time: take.step)
                } else {
                    out.wait(take.step)
                }
            }
            guard out.data.count < most else { return nil }
        }
        try Task.checkCancellation()
        let data = out.finished()
        try check(data, frames: out.frames, take)
        return data
    }

    private static func png(_ takes: [Take], most: Int, draw: Draw) throws -> Data {
        for take in takes {
            // Through the same canvas as the GIF, so that it is plain sRGB whatever the renderer drew in.
            let canvas = try Canvas(take.width, take.height)
            _ = try canvas.pixels(of: frame(draw, 1, take))
            let out = NSMutableData()
            guard let image = canvas.context.makeImage(),
                  let made = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { throw ReplayError.encodingFailed }
            CGImageDestinationAddImage(made, image, nil)
            guard CGImageDestinationFinalize(made) else { throw ReplayError.encodingFailed }
            try Task.checkCancellation()
            let data = try plain(png: out as Data)
            guard data.count <= most else { continue }
            try check(data, frames: 1, take)
            return data
        }
        throw ReplayError.tooLarge
    }

    private static func frame(_ draw: Draw, _ progress: Double, _ take: Take) throws -> CGImage {
        try Task.checkCancellation()
        let image: CGImage
        do { image = try draw(progress, take.width, take.height) } catch let e as ReplayError { throw e } catch let e as CancellationError { throw e } catch { throw ReplayError.renderFailed }
        guard image.width == take.width, image.height == take.height else { throw ReplayError.renderFailed }
        return image
    }

    /// Keeps only what is needed to show the picture. ImageIO adds an Exif part to each PNG.
    static func plain(png: Data) throws -> Data {
        let bytes = [UInt8](png), keep: Set<String> = ["IHDR", "PLTE", "tRNS", "sRGB", "gAMA", "cHRM", "iCCP", "IDAT", "IEND"]
        guard bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else { throw ReplayError.encodingFailed }
        var out = Data(bytes[..<8]), at = 8
        while at < bytes.count {
            // Length, four letters, the content and a checksum of these two.
            guard at + 12 <= bytes.count else { throw ReplayError.encodingFailed }
            let end = at + 12 + bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
            guard end <= bytes.count else { throw ReplayError.encodingFailed }
            if keep.contains(String(decoding: bytes[at + 4..<at + 8], as: UTF8.self)) { out.append(contentsOf: bytes[at..<end]) }
            at = end
        }
        return out
    }

    /// Reads the finished bytes as a viewer would, before anything is given a name.
    private static func check(_ data: Data, frames: Int, _ take: Take) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == frames,
              let first = CGImageSourceCreateImageAtIndex(source, 0, nil), first.width == take.width, first.height == take.height else { throw ReplayError.encodingFailed }
    }
}

// MARK: - GIF

/// The part of a frame that is not as in the one before it.
private struct Change {
    var x = 0, y = 0, width = 0, height = 0
    var bytes = Data(), table: [UInt8]
}

private struct GIF {
    private(set) var data = Data("GIF89a".utf8), frames = 0
    private let table: [UInt8]
    /// Where the time of the last frame is.
    private var clock = 0, time = 0

    init(_ table: [UInt8], _ width: Int, _ height: Int) {
        self.table = table
        // The size of the table is a power of two, from 2 to 256.
        var bits = 0
        while 2 << bits < table.count / 3 { bits += 1 }
        append(width); append(height)
        data.append(contentsOf: [0xF0 | UInt8(bits), 0, 0] + table + [UInt8](repeating: 0, count: 3 * (2 << bits) - table.count))
        // It starts again without end.
        data.append(contentsOf: [0x21, 0xFF, 11] + Array("NETSCAPE2.0".utf8) + [3, 1, 0, 0, 0])
    }

    /// `asBefore` is the colour that leaves what is there.
    mutating func add(_ change: Change, asBefore: Int?, time: Int) throws {
        let picture = try Self.encoded(change)
        // The next frame is drawn over this one.
        data.append(contentsOf: [0x21, 0xF9, 4, asBefore == nil ? 4 : 5])
        clock = data.count; self.time = time
        append(time)
        data.append(contentsOf: [UInt8(asBefore ?? 0), 0, 0x2C])
        append(change.x); append(change.y); append(change.width); append(change.height)
        data.append(0)
        data.append(picture)
        frames += 1
    }
    /// Nothing moved, so the last frame stays longer.
    mutating func wait(_ more: Int) {
        time += more
        data[clock] = UInt8(time & 0xFF); data[clock + 1] = UInt8(time >> 8)
    }
    func finished() -> Data { data + [0x3B] }

    private mutating func append(_ n: Int) { data.append(contentsOf: [UInt8(n & 0xFF), UInt8(n >> 8 & 0xFF)]) }

    /// The compressed pixels from a GIF of one frame that ImageIO makes.
    private static func encoded(_ change: Change) throws -> Data {
        let table = change.table, map = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFImageColorMap: Data(table)]] as CFDictionary, out = NSMutableData()
        guard let base = CGColorSpace(name: CGColorSpace.sRGB), let space = CGColorSpace(indexedBaseSpace: base, last: table.count / 3 - 1, colorTable: table),
              let provider = CGDataProvider(data: change.bytes as CFData),
              let image = CGImage(width: change.width, height: change.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: change.width, space: space, bitmapInfo: [], provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let made = CGImageDestinationCreateWithData(out, UTType.gif.identifier as CFString, 1, nil) else { throw ReplayError.encodingFailed }
        // Without the colours named here too, ImageIO writes an empty line to standard output for every row.
        CGImageDestinationSetProperties(made, map)
        CGImageDestinationAddImage(made, image, map)
        guard CGImageDestinationFinalize(made) else { throw ReplayError.encodingFailed }

        let b = [UInt8](out as Data)
        // It must have kept our colours in our order, or the numbers of the pixels mean something else.
        guard b.count > 13, b[10] & 0x80 != 0, b.count > 13 + table.count, b[13..<13 + table.count].elementsEqual(table) else { throw ReplayError.encodingFailed }
        var at = 13 + 3 * (2 << Int(b[10] & 7))
        func skipBlocks() { while at < b.count, b[at] != 0 { at += Int(b[at]) + 1 }; at += 1 }
        while at < b.count, b[at] == 0x21 { at += 2; skipBlocks() }
        // One picture of the whole size, with no table of its own and its rows in order.
        guard at + 11 < b.count, b[at] == 0x2C, b[at + 9] & 0xC0 == 0, Int(b[at + 5]) | Int(b[at + 6]) << 8 == change.width, Int(b[at + 7]) | Int(b[at + 8]) << 8 == change.height else { throw ReplayError.encodingFailed }
        let start = at + 10
        at = start + 1
        skipBlocks()
        guard at <= b.count else { throw ReplayError.encodingFailed }
        return Data(b[start..<at])
    }
}

// MARK: - Colours

/// One picture's worth of memory that every frame is drawn into, always in sRGB with blue first.
private final class Canvas {
    let context: CGContext, area: CGRect, bytes: UnsafeRawBufferPointer

    init(_ width: Int, _ height: Int) throws {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let data = c.data else { throw ReplayError.encodingFailed }
        context = c
        area = CGRect(x: 0, y: 0, width: width, height: height)
        bytes = UnsafeRawBufferPointer(start: data, count: width * height * 4)
    }

    /// These are the pixels until the next call.
    func pixels(of image: CGImage) throws -> UnsafeRawBufferPointer {
        context.setBlendMode(.normal)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(area)
        context.draw(image, in: area)
        context.flush()
        return bytes
    }
}

/// Seven bits of each colour: finer than can be seen, and small enough for a table.
private let shades = 1 << 21
@inline(__always) private func shade(_ r: Int, _ g: Int, _ b: Int) -> Int { (r >> 1) << 14 | (g >> 1) << 7 | b >> 1 }

private struct Histogram {
    struct Colour {
        var red = 0, green = 0, blue = 0, count = 0
        /// The root, so that a thin line or small words get colours beside a large background.
        var weight: Double { Double(count).squareRoot() }
        func channel(_ i: Int) -> Double { Double(i == 0 ? red : i == 1 ? green : blue) / Double(count) }
    }
    private var slots = [UInt32](repeating: 0, count: shades)
    private var colours: [Colour] = []

    mutating func add(_ pixels: UnsafeRawBufferPointer) {
        slots.withUnsafeMutableBufferPointer { slots in
            var i = 0
            while i < pixels.count {
                let b = Int(pixels[i]), g = Int(pixels[i + 1]), r = Int(pixels[i + 2]), key = shade(r, g, b)
                if slots[key] == 0 { colours.append(Colour()); slots[key] = UInt32(colours.count) }
                let at = Int(slots[key]) - 1
                colours[at].red += r; colours[at].green += g; colours[at].blue += b; colours[at].count += 1
                i += 4
            }
        }
    }

    /// Halves the group with the largest error until there are 255. The 256th is for "as before", which keeps a GIF small.
    func palette() -> [[UInt8]] {
        struct Group { var members: ArraySlice<Colour>, mean: [Double], error: Double, widest: Int }
        func group(_ members: ArraySlice<Colour>) -> Group {
            var sum = [0.0, 0, 0], squares = [0.0, 0, 0], weight = 0.0
            for c in members { let w = c.weight; weight += w; for i in 0..<3 { let v = c.channel(i); sum[i] += v * w; squares[i] += v * v * w } }
            let mean = sum.map { $0 / weight }, errors = (0..<3).map { max(0, squares[$0] - mean[$0] * mean[$0] * weight) }
            return Group(members: members, mean: mean, error: members.count > 1 ? errors.reduce(0, +) : 0, widest: errors.firstIndex(of: errors.max()!)!)
        }
        var groups = [group(colours[...])]
        while groups.count < 255, let i = groups.indices.max(by: { groups[$0].error < groups[$1].error }), groups[i].error > 0 {
            let old = groups[i], middle = old.mean[old.widest]
            let low = old.members.filter { $0.channel(old.widest) <= middle }, high = old.members.filter { $0.channel(old.widest) > middle }
            guard !low.isEmpty, !high.isEmpty else { groups[i].error = 0; continue }
            groups[i] = group(low[...]); groups.append(group(high[...]))
        }
        return groups.map { g in g.mean.map { UInt8(min(255, max(0, $0.rounded()))) } }
    }
}

/// Turns each frame into colours of the set and keeps only what changed.
private final class Film {
    /// Red, green and blue of each colour. The last one is never seen: it stands for what was there before.
    let table: [UInt8], asBefore: Int
    private let colours: [(red: Int, green: Int, blue: Int)], width: Int, height: Int
    /// The nearest colour of each shade, found when it is first needed. 256 is not known yet.
    private var nearest = [UInt16](repeating: 256, count: shades)
    /// The frame before, as it was drawn and in colours of the set.
    private var drawn: [UInt8], shown: [UInt8], isFirst = true
    /// -7...7, mixed so that no pattern is seen. It hangs on the place alone, so what stands still is the same in every frame.
    private static let grain: [Int] = (0..<64).map { i in
        let x = i % 8, y = i / 8, z = x ^ y
        let rank = (z & 1) << 5 | (y & 1) << 4 | (z & 2) << 2 | (y & 2) << 1 | (z & 4) >> 1 | (y & 4) >> 2
        return (rank * 2 - 63) / 9
    }

    init(_ palette: [[UInt8]], _ width: Int, _ height: Int) {
        var unused: [UInt8] = [255, 0, 255]
        while palette.contains(unused) { unused[1] += 1 }
        table = (palette + [unused]).flatMap { $0 }
        asBefore = palette.count
        colours = palette.map { (Int($0[0]), Int($0[1]), Int($0[2])) }
        self.width = width; self.height = height
        drawn = [UInt8](repeating: 0, count: width * height * 4)
        shown = [UInt8](repeating: 0, count: width * height)
    }

    /// nil when it looks the same as the frame before.
    func next(_ pixels: UnsafeRawBufferPointer) -> Change? {
        var left = width, right = -1, top = height, bottom = -1
        var now = shown
        let first = isFirst, row = width * 4, width = width
        guard let new = pixels.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
        drawn.withUnsafeMutableBufferPointer { drawn in shown.withUnsafeBufferPointer { shown in now.withUnsafeMutableBufferPointer { now in
            nearest.withUnsafeMutableBufferPointer { nearest in Self.grain.withUnsafeBufferPointer { grain in colours.withUnsafeBufferPointer { colours in
                for y in 0..<height {
                    // Most rows are as they were.
                    guard first || memcmp(new + y * row, drawn.baseAddress! + y * row, row) != 0 else { continue }
                    for x in 0..<width {
                        let at = y * width + x, p = at * 4
                        if !first, new[p] == drawn[p], new[p + 1] == drawn[p + 1], new[p + 2] == drawn[p + 2] { continue }
                        let b = Int(new[p]), g = Int(new[p + 1]), r = Int(new[p + 2])
                        var i = Self.find(r, g, b, nearest, colours)
                        let c = colours[i]
                        // Plain areas and words stay clean. Only a colour we do not have is mixed from those that we have.
                        if abs(c.red - r) > 1 || abs(c.green - g) > 1 || abs(c.blue - b) > 1 {
                            let d = grain[(y & 7) << 3 | x & 7]
                            i = Self.find(min(255, max(0, r + d)), min(255, max(0, g + d)), min(255, max(0, b + d)), nearest, colours)
                        }
                        guard first || i != Int(shown[at]) else { continue }
                        now[at] = UInt8(i)
                        left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
                    }
                    memcpy(drawn.baseAddress! + y * row, new + y * row, row)
                }
            } } }
        } } }
        guard right >= left else { return nil }
        var change = Change(x: left, y: top, width: right - left + 1, height: bottom - top + 1, table: table)
        change.bytes = Data(count: change.width * change.height)
        let same = UInt8(asBefore)
        change.bytes.withUnsafeMutableBytes { out in shown.withUnsafeBufferPointer { shown in now.withUnsafeBufferPointer { now in
            var o = 0
            for y in top...bottom { for at in (y * width + left)...(y * width + right) { out[o] = !first && now[at] == shown[at] ? same : now[at]; o += 1 } }
        } } }
        shown = now
        isFirst = false
        return change
    }

    @inline(__always) private static func find(_ r: Int, _ g: Int, _ b: Int, _ nearest: UnsafeMutableBufferPointer<UInt16>, _ colours: UnsafeBufferPointer<(red: Int, green: Int, blue: Int)>) -> Int {
        let key = shade(r, g, b), known = nearest[key]
        if known < 256 { return Int(known) }
        var best = 0, least = Int.max
        for (i, c) in colours.enumerated() {
            let x = c.red - r, y = c.green - g, z = c.blue - b, far = 2 * x * x + 4 * y * y + z * z
            if far < least { least = far; best = i }
        }
        nearest[key] = UInt16(best)
        return best
    }
}

// MARK: - The file

/// A name that is free, in a folder that is held open. So a folder that is swapped for another during the work changes nothing.
private final class Place {
    private let folder: Int32, name: String

    init(_ url: URL) throws {
        let name = url.lastPathComponent
        guard url.isFileURL, !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else { throw POSIXError(.EINVAL) }
        self.name = name
        // Only to reach a name in it. The list of what is in the folder is never read.
        folder = open(url.deletingLastPathComponent().path(percentEncoded: false), O_SEARCH | O_CLOEXEC)
        guard folder >= 0 else { throw Self.reason() }
        var s = stat()
        if fstatat(folder, name, &s, AT_SYMLINK_NOFOLLOW) == 0 { throw ReplayError.fileExists }
        guard errno == ENOENT else { throw Self.reason() }
    }
    deinit { if folder >= 0 { close(folder) } }

    /// Written whole beside its place and sent to the disk, and only then given its name.
    func put(_ data: Data) throws {
        let part = ".agenthelper-part-" + UUID().uuidString
        let file = openat(folder, part, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Self.reason() }
        var named = false
        defer { close(file); if !named { unlinkat(folder, part, 0) } }
        try data.withUnsafeBytes { bytes in
            var at = 0
            while at < bytes.count {
                try Task.checkCancellation()
                let n = Darwin.write(file, bytes.baseAddress! + at, min(1 << 20, bytes.count - at))
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw n < 0 ? Self.reason() : POSIXError(.EIO) }
                at += n
            }
        }
        guard fsync(file) == 0 else { throw Self.reason() }
        try Task.checkCancellation()
        // Both refuse a name that was taken in the meantime, also by an alias to nowhere.
        if renameatx_np(folder, part, folder, name, UInt32(RENAME_EXCL)) == 0 { named = true; return }
        if errno == ENOTSUP || errno == EINVAL, linkat(folder, part, folder, name, 0) == 0 { return }
        throw errno == EEXIST ? ReplayError.fileExists : Self.reason()
    }

    private static func reason() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
