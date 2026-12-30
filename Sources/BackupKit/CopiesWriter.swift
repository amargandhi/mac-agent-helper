import Foundation
import CommonCrypto
import HelperCore

/// Why something was not copied. None of these is a fault of the drive.
enum LeftOut: Error { case because(String), notKept(HistoryKind)
    static let secret = LeftOut.because("private") }

/// How to go on with a chat that got longer, without reading again what comes before. It stays in the database of this Mac and is never on the drive.
/// `state` is the fingerprint while it was being made. None of these holds a word of the chat.
struct Resume: Codable, Sendable, Equatable {
    var src: Int64, hash: String, tail: String, state: [UInt32], matched: Date
    static let trusts: TimeInterval = 7 * 86400
    func isFor(_ p: Piece) -> Bool { p.src == src && p.srcHash == hash }
}
/// Turns one file into checked pieces. `gate` is asked before every piece: is the drive still the same one, is there room, was it stopped.
/// `stops` is asked at every line, and only throws when it was stopped.
struct CopyWriter {
    let folder: CopyFolder.Open, isWaiting: Bool
    let gate: (Int64) throws -> Void, stops: () throws -> Void
    var written: [String] = [], bad = Set<String>()      // written: so an unfinished copy can be cleared away. bad: older pieces that no longer match
    private var marks: [LineSource.Mark] = []
    static let redo = 1_000_000             // a last piece smaller than this is written again with what follows

    init(_ f: CopyFolder.Open, waiting: Bool, stops: @escaping () throws -> Void = {}, gate: @escaping (Int64) throws -> Void) { folder = f; isWaiting = waiting; self.gate = gate; self.stops = stops }

    mutating func save(_ d: Data) throws -> Piece {
        try gate(Int64(d.count)); let (p, n) = try folder.save(d); written.append(p.name)
        return Piece(part: p, stored: n)
    }
    mutating func save(whole d: Data) throws -> [Piece] {
        try stride(from: 0, to: max(1, d.count), by: Part.limit).map { try save(d.subdata(in: $0..<min($0 + Part.limit, d.count))) }
    }
    mutating func undo() { for n in written { folder.parts.undo(n) }; written = [] }

    /// `holds`: how far the original still has everything it had before, for each of the fingerprints that were asked about.
    struct Result { var pieces: [Piece], facts: ChatFacts, left: [String: Int], end: LineSource.Mark, tail: String?, holds: Set<Int64>, resume: Resume? }
    /// A chat, line by line. Lines that were copied before are used again, and only what follows them is read.
    mutating func chat(_ item: CopyItem, old: Copy?, resume: Resume? = nil, watch: [Int64: String] = [:], now: Date = Date()) throws -> Result {
        let source = try LineSource(item.url, stops: stops); defer { source.close() }; source.watch = watch; var matched = now; marks = []
        var keep: [Piece] = [], out = Data(), goesOn = false
        if let old, old.rules == ChatFilter.rules, source.canResume, old.size <= item.stamp.size {
            keep = old.pieces; var tail: Data?
            // A piece counts again only after the drive gave it back whole. One that did not is written anew, with all that follows.
            if !isWaiting { for (n, p) in keep.enumerated() { try gate(0); do { tail = try folder.load(p.part) } catch { try gate(0); bad.insert(p.part.name); keep = Array(keep[..<n]); tail = nil; break } } }
            // What waits on this Mac may go on from something that is on the drive.
            else if let l = keep.last, l.part.bytes < Self.redo { tail = try? folder.load(l.part); if tail == nil { keep.removeLast() } }
            while let l = keep.last, l.src == nil || l.srcHash == nil { keep.removeLast(); tail = nil }        // a place without its fingerprint proves nothing
            if let l = keep.last, let src = l.src, let print = l.srcHash {
                // Tools only add to a chat. When it is still the same file, longer, and the last stretch before the new lines is as it was, the rest is not
                // read again, except once a week, in case something wrote over the middle of it.
                if let g = resume, g.isFor(l), item.stamp.inode == old.inode, item.stamp.size > old.size, now.timeIntervalSince(g.matched) < Resume.trusts, now >= g.matched, watch.keys.allSatisfy({ $0 >= g.src }), try source.carryOn(g, l) { matched = g.matched }
                else if try source.match(src, print) == false { keep = []; try source.restart() }      // written over since: from the start again
                goesOn = !keep.isEmpty
                // A short last piece is written again together with the new lines, so that a chat is not cut into crumbs. It is taken from the copy, not from the chat.
                if goesOn, l.part.bytes < Self.redo { if let t = tail { out = t } else if let d = try? folder.load(l.part) { out = d } else { keep = []; goesOn = false; try source.restart() }; if goesOn { keep.removeLast() } }
            }
        }
        var filter = ChatFilter(item.provider, facts: goesOn ? old?.facts ?? ChatFacts() : ChatFacts()), pieces = keep
        while let line = try source.next() {
            let clean = line.isTooLong ? filter.dropped() : filter.line(line.data)
            if !clean.isEmpty {
                if !out.isEmpty, out.count + clean.count + 1 > Part.limit { try flush(&out, &pieces, at: line.start, source) }
                out.append(clean); out.append(10)
                while out.count > Part.limit { pieces.append(try save(Data(out.prefix(Part.limit)))); out = Data(out.dropFirst(Part.limit)) }
            }
            try stops()
        }
        if !out.isEmpty { try flush(&out, &pieces, at: source.mark, source) }
        guard !pieces.isEmpty else { throw LeftOut.because("empty") }
        return Result(pieces: pieces, facts: filter.facts, left: (goesOn ? old?.left ?? [:] : [:]).merging(filter.left, uniquingKeysWith: +), end: source.mark, tail: source.tail(source.mark.end), holds: source.held, resume: next(pieces, resume, matched, source))
    }
    private mutating func flush(_ out: inout Data, _ pieces: inout [Piece], at: LineSource.Mark, _ s: LineSource) throws {
        var p = try save(out); p.src = at.end; p.srcHash = at.print; pieces.append(p); out = Data(); marks = marks.suffix(1) + [at]
    }
    /// Where the next copy goes on: after the last whole line.
    private func next(_ p: [Piece], _ was: Resume?, _ matched: Date, _ s: LineSource) -> Resume? {
        guard s.canResume, let l = p.last(where: { $0.src != nil }), let end = l.src, let h = l.srcHash else { return nil }
        if let m = marks.last(where: { $0.end == end }), let t = s.tail(end) { return Resume(src: end, hash: h, tail: t, state: m.state, matched: matched) }
        return was.flatMap { $0.isFor(l) ? Resume(src: $0.src, hash: $0.hash, tail: $0.tail, state: $0.state, matched: matched) : nil }
    }

    /// What a chat is, from its first lines, before any of it is written.
    static func peek(_ item: CopyItem) throws -> ChatFacts {
        let source = try LineSource(item.url); defer { source.close() }; var f = ChatFilter(item.provider), n = 0
        while n < (item.provider == .codex ? 40 : 5), let l = try source.next() {
            if !l.isTooLong { if l.data.allSatisfy({ [9, 13, 32].contains($0) }) { continue }; _ = f.line(l.data) }
            n += 1; if item.provider == .codex && f.facts.chat != nil || f.facts.parent != nil { break }
        }
        return f.facts
    }
    /// A chat may have grown while it was read. What was read must still be there, up to the same last stretch.
    static func isStill(_ item: CopyItem, _ r: Result) throws -> Bool {
        let now = try Stamp(item.url); if now == item.stamp { return true }
        guard item.url.pathExtension != "zst", now.inode == item.stamp.inode, now.size >= r.end.end, let t = r.tail else { return false }
        // Longer: something was added. Anything else was done to what is there, so all of it is looked at again.
        let s = try LineSource(item.url); defer { s.close() }; return now.size > item.stamp.size ? s.tail(r.end.end) == t : try s.match(r.end.end, r.end.print)
    }

    // MARK: Files that are taken whole or not at all
    static func document(_ item: CopyItem) throws -> Data {
        guard item.stamp.size <= 8 * 1024 * 1024 else { throw LeftOut.because("too_big") }
        if item.form == .settings {
            do { return try CopySettings.read(item.url) } catch is ArchiveError { throw LeftOut.because("unreadable") } catch { throw LeftOut.because("opaque") }
        }
        let d = try readFile(item.url, limit: 8 * 1024 * 1024)
        guard !d.contains(0), let t = String(data: d, encoding: .utf8) else { throw LeftOut.because("opaque") }
        guard !Redact.found(in: t), item.kind != .fileHistory || !Redact.holdsSettings(t) else { throw LeftOut.secret }
        return d
    }
    static func picture(_ item: CopyItem) throws -> Data {
        guard item.stamp.size <= 50 * 1024 * 1024 else { throw LeftOut.because("too_big") }
        let d = try readFile(item.url, limit: 50 * 1024 * 1024); guard kind(of: d) != nil else { throw LeftOut.because("opaque") }
        guard !holdsText(d) else { throw LeftOut.secret }; return d
    }
    static func kind(of d: Data) -> String? {
        let b = [UInt8](d.prefix(12)); func has(_ x: [UInt8], at i: Int = 0) -> Bool { b.count >= i + x.count && Array(b[i..<i + x.count]) == x }
        if has([0x89, 0x50, 0x4E, 0x47]) { return "png" }; if has([0xFF, 0xD8, 0xFF]) { return "jpg" }; if has(Array("GIF8".utf8)) { return "gif" }
        if has(Array("RIFF".utf8)), has(Array("WEBP".utf8), at: 8) { return "webp" }; if has(Array("ftyphei".utf8), at: 4) || has(Array("ftypmif1".utf8), at: 4) { return "heic" }; return nil
    }
    /// A key written into a picture's own notes. What the picture shows cannot be checked.
    static func holdsText(_ d: Data) -> Bool { [Array("sk-".utf8), Array("ghp_".utf8), Array("PRIVATE KEY".utf8), Array("password".utf8), Array("secret".utf8)].contains { d.range(of: Data($0)) != nil } && Redact.found(in: String(decoding: d.filter { (32...126).contains($0) || $0 == 10 }, as: UTF8.self)) }

    /// Pictures a person put into a chat, or the plans an agent marked as one. Pictures that tools took are left out. In a chat that got longer, only
    /// what was added is looked through, once a week all of it.
    static func inside(_ item: CopyItem, resume: Resume? = nil, now: Date = Date(), stops: () throws -> Void = {}, found: (_ name: String, _ data: Data) throws -> Void) throws -> Resume? {
        let source = try LineSource(item.url, prints: false); defer { source.close() }; var seen = Set<String>(), matched = now
        if let r = resume, item.stamp.size > r.src, now.timeIntervalSince(r.matched) < Resume.trusts, source.tail(r.src) == r.tail { try source.skip(to: r.src); matched = r.matched }
        let word = Array((item.kind == .plans ? "<proposed_plan>" : "base64").utf8)
        // Each goes on at once: a chat can hold more of them than this Mac has memory.
        func add(_ d: Data, _ e: String) throws { let h = digest(d); if seen.insert(h).inserted { try found(String(h.prefix(16)) + "." + e, d) } }
        while let line = try source.next() {
            guard !line.isTooLong, line.data.count > 40, line.data.withUnsafeBytes({ memmem($0.baseAddress!, $0.count, word, word.count) }) != nil else { try stops(); continue }
            try autoreleasepool {
                guard let row = try? JSONDepth.safeObject(with: line.data) as? [String: Any] else { return }
                if item.kind == .plans {
                    guard let w = ChatFacts.words(row, item.provider), !w.fromPerson else { return }
                    for m in w.text.components(separatedBy: "<proposed_plan>").dropFirst() { let t = (m.components(separatedBy: "</proposed_plan>").first ?? "").trimmingCharacters(in: .whitespacesAndNewlines); if !t.isEmpty, !Redact.found(in: t) { try add(Data((t + "\n").utf8), "md") } }
                    return
                }
                let m = (item.provider == .claude ? row["message"] : row["payload"]) as? [String: Any]; guard row["toolUseResult"] == nil, m?["role"] as? String == "user" else { return }
                for b in m?["content"] as? [[String: Any]] ?? [] {
                    let s: String? = switch b["type"] as? String { case "image": (b["source"] as? [String: Any])?["data"] as? String; case "input_image": (b["image_url"] as? String).flatMap { $0.hasPrefix("data:") ? $0.components(separatedBy: ";base64,").last : nil }; default: nil }
                    if let s, let d = Data(base64Encoded: s), d.count <= 50 * 1024 * 1024, let e = kind(of: d), !holdsText(d) { try add(d, e) }
                }
                try stops()
            }
        }
        let end = source.mark.end; return source.tail(end).map { Resume(src: end, hash: "", tail: $0, state: [], matched: matched) }
    }
}

/// Whole lines of a file that a tool may still be adding to. What comes after the last line end is left for next time.
final class LineSource {
    /// How far whole lines reach, and the fingerprint of everything up to there. Worked out only when it is wanted.
    struct Mark {
        private var hash: CC_SHA256_CTX = { var h = CC_SHA256_CTX(); CC_SHA256_Init(&h); return h }(); fileprivate(set) var end: Int64 = 0
        var print: String { var h = hash, d = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH)); CC_SHA256_Final(&d, &h); return d.map { String(format: "%02x", $0) }.joined() }
        /// The fingerprint while it is still being made, as far as the last whole block, so that the next run can go on with it. What comes after that
        /// block would be words of the chat, so it is not in here and is read from the chat again.
        var state: [UInt32] { let h = hash.hash; return [h.0, h.1, h.2, h.3, h.4, h.5, h.6, h.7] }
        fileprivate init() {}
        fileprivate init?(_ s: [UInt32], end: Int64, rest: [UInt8]) {
            guard s.count == 8, Int64(rest.count) == end % 64 else { return nil }; let n = UInt64(end - end % 64)
            hash.hash = (s[0], s[1], s[2], s[3], s[4], s[5], s[6], s[7]); hash.count = (UInt32(truncatingIfNeeded: n), UInt32(n >> 32)); rest.withUnsafeBytes { if $0.count > 0 { CC_SHA256_Update(&hash, $0.baseAddress!, CC_LONG($0.count)) } }; self.end = end
        }
        fileprivate mutating func pass(_ p: UnsafeRawBufferPointer) { var at = 0; while at < p.count { let n = min(p.count - at, 1 << 30); CC_SHA256_Update(&hash, p.baseAddress! + at, CC_LONG(n)); at += n }; end += Int64(p.count) }
    }
    struct Line { var data: Data, start: Mark, isTooLong: Bool }
    private let file: FileHandle, packed: ZstdReader?
    /// False: nobody asks for a fingerprint, so none is worked out.
    private let prints: Bool
    private var buffer = [UInt8](), at = 0, isDone = false, longStart: Mark?
    private(set) var mark = Mark()
    private let stops: () throws -> Void, room = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024 * 1024, alignment: 16)
    var canResume: Bool { packed == nil }
    /// Fingerprints from before, by how far they reach, and the ones that are still right.
    var watch: [Int64: String] = [:]; private(set) var held = Set<Int64>()
    private func note() { if let w = watch[mark.end], w == mark.print { held.insert(mark.end) } }
    deinit { room.deallocate() }

    init(_ url: URL, prints: Bool = true, stops: @escaping () throws -> Void = {}) throws {
        self.stops = stops; self.prints = prints; file = try openReader(url)
        packed = url.pathExtension == "zst" ? ZstdReader(file) : nil
    }
    func close() { try? file.close() }
    /// The next megabyte at most. It stays in one place in memory, however long the file is.
    private func more(_ most: Int = 1024 * 1024) throws -> UnsafeRawBufferPointer? {
        if let packed {
            try stops()
            do {
                let n = try packed.read(into: UnsafeMutableRawBufferPointer(rebasing: room.prefix(most)))
                return n == 0 ? nil : UnsafeRawBufferPointer(rebasing: room[..<n])
            } catch ZstdReader.Fault.timeout { throw ZstdReader.Fault.timeout }
            catch is ZstdReader.Fault { throw LeftOut.because("unreadable") }
        }
        while true {
            let n = read(file.fileDescriptor, room.baseAddress!, min(most, room.count)); if n > 0 { return UnsafeRawBufferPointer(rebasing: room[..<n]) }
            if n == 0 { return nil }; guard errno == EINTR else { throw ArchiveError.unreadable }
        }
    }
    /// Reads up to `n` and says whether it is what was there before.
    func match(_ n: Int64, _ was: String) throws -> Bool {
        while mark.end < n { let stop = watch.keys.filter { $0 > mark.end }.min().map { min($0, n) } ?? n
            guard let d = try more(Int(min(1024 * 1024, stop - mark.end))) else { return false }; mark.pass(d); note(); try stops() }
        return mark.print == was
    }
    /// The fingerprint of the last 64 KB up to `end`. Nil: it cannot be known here.
    func tail(_ end: Int64) -> String? { end > 0 ? bytes(before: end, Int(min(end, 65536))).map { digest(Data($0)) } : nil }
    private func bytes(before end: Int64, _ n: Int) -> [UInt8]? {
        guard canResume else { return nil }; var d = [UInt8](repeating: 0, count: n), at = 0
        while at < n { let got = d.withUnsafeMutableBytes { pread(file.fileDescriptor, $0.baseAddress! + at, n - at, end - Int64(n - at)) }; if got < 0, errno == EINTR { continue }; guard got > 0 else { return nil }; at += got }
        return d
    }
    /// Goes on right after a piece that was saved before, without reading what comes before it. False: that stretch is not as it was, or it cannot be told.
    func carryOn(_ r: Resume, _ p: Piece) throws -> Bool {
        guard canResume, r.isFor(p), r.src > 0, tail(r.src) == r.tail, let rest = bytes(before: r.src, Int(r.src % 64)), let m = Mark(r.state, end: r.src, rest: rest), m.print == p.srcHash else { return false }
        try file.seek(toOffset: UInt64(r.src)); mark = m; note(); return true
    }
    /// Only for a source without fingerprints, to the end of a whole line.
    func skip(to end: Int64) throws { try file.seek(toOffset: UInt64(end)); mark.end = end }
    func restart() throws { try file.seek(toOffset: 0); buffer = []; at = 0; mark = Mark(); isDone = false; longStart = nil }

    func next() throws -> Line? {
        var from = at
        while true {
            let i: Int? = buffer.withUnsafeBytes { b in from < b.count ? memchr(b.baseAddress! + from, 10, b.count - from).map { $0 - UnsafeMutableRawPointer(mutating: b.baseAddress!) } : nil }
            if let i { return take(to: i, with: 1) }
            from = buffer.count
            if from - at > ChatFilter.longest { longStart = longStart ?? mark; if prints { buffer.withUnsafeBytes { mark.pass(UnsafeRawBufferPointer(rebasing: $0[at...])) } } else { mark.end += Int64(from - at) }; buffer = []; at = 0; from = 0 }
            if isDone {
                // The last line has no end yet. It counts only when it can be read as it is.
                guard from > at, longStart == nil, (try? JSONDepth.safeObject(with: Data(buffer[at...]))) is [String: Any] else { return nil }
                return take(to: from, with: 0)
            }
            if at > 0 { buffer.removeFirst(at); from -= at; at = 0 }
            if let d = try more() { buffer.append(contentsOf: d) } else { isDone = true }
        }
    }
    private func take(to i: Int, with n: Int) -> Line {
        let start = longStart ?? mark, isLong = longStart != nil, raw = isLong ? Data() : Data(buffer[at..<i])
        if !prints { mark.end += Int64(i + n - at); at = i + n; longStart = nil; return Line(data: raw, start: start, isTooLong: isLong) }
        buffer.withUnsafeBytes { mark.pass(UnsafeRawBufferPointer(rebasing: $0[at..<i])); note(); if n > 0 { mark.pass(UnsafeRawBufferPointer(rebasing: $0[i..<(i + n)])); note() } }; at = i + n; longStart = nil
        return Line(data: raw, start: start, isTooLong: isLong)
    }
}
