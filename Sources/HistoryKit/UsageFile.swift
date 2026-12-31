import Darwin
import Foundation
import HelperCore

/// A folder of chats, and the settings folder whose sign-in they were made with, named as UsageKit names it.
/// `stuck`: its drive does not answer, so nobody knows what is in it.
struct UsageRoot: Sendable, Equatable {
    static let sampleFolder = "codex:t3-sample"
    static let coworkFolder = "claude:cowork"
    static let coworkPath = "/" + CoworkPlace.path
    var url: URL, folder: String, stuck = false, cowork = false

    init(url: URL, folder: String, stuck: Bool = false) {
        self.url = url
        self.stuck = stuck
        // Some callers of the indexer have only URLs.
        self.folder = url.path.hasSuffix(Self.coworkPath) ? Self.coworkFolder : folder
        cowork = self.folder == Self.coworkFolder
    }

    // HistoryEngine only creates sample roots after checking the grant. The
    // encoded directory is the only component exempt from the label check.
    var readable: Bool {
        if folder != Self.sampleFolder { return Clean.canRead(url) && Clean.canRead(url.resolvingSymlinksInPath()) }
        let parent = url.deletingLastPathComponent(), hex = url.lastPathComponent.utf8
        guard parent.path.hasSuffix("/.t3/userdata/usage/codex-samples"), (2...254).contains(hex.count),
              hex.count.isMultiple(of: 2), hex.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              Clean.canRead(parent), Clean.canRead(parent.resolvingSymlinksInPath()) else { return false }
        var s = stat()
        return lstat(url.path, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR
    }

    var gravityDatabases: Bool { folder.hasPrefix("antigravity:") && url.lastPathComponent == "conversations" }
    /// Grok Build's sessions: one folder per chat, of which only `usage.json` is read, whole, by GrokUsage. Not followed as lines of a transcript.
    var grokSessions: Bool { folder.hasPrefix("grok:") }
    /// Gemini CLI's tmp folder holds logs and tool output beside the chats, and only the chats are looked at.
    var gemini: Bool { folder.hasPrefix("gemini:") }
    /// OpenCode's folder, of which only its databases are read.
    var openCodeDatabases: Bool { folder.hasPrefix(Self.openCode) }
    /// Chats kept in databases: their folder is not gone through like one of files, and they are not watched.
    var databases: Bool { gravityDatabases || openCodeDatabases }
    /// Counted for tokens and not read for search: their chats are in a shape the search does not know yet.
    var countsOnly: Bool { databases || grokSessions || gemini || folder.hasPrefix(Self.copilot) }
    static let openCode = "opencode:", copilot = "copilot:"

    static func isAudit(_ name: String) -> Bool { CoworkPlace.isAudit(name) }

    // Before projects, only directories on the way there can be visited.
    func allows(_ relative: String, directory: Bool) -> Bool {
        let parts = relative.split(separator: "/")
        guard !Self.isAudit((relative as NSString).lastPathComponent) else { return false }
        if gemini { return GeminiChats.allows(url.path + "/" + relative, directory: directory) }
        if folder == Self.sampleFolder {
            guard !directory, parts.count == 1, let name = parts.first, name.hasSuffix(".jsonl") else { return false }
            return Clean.id(String(name.dropLast(6))) != nil && !["settings.jsonl", "credentials.jsonl", "auth.jsonl"].contains(name.lowercased())
        }
        guard cowork else { return true }
        return CoworkPlace.allows(parts.map(String.init), directory: directory)
    }
}

/// One chat file by its name. `ChatWalk` finds all of them.
enum UsageFiles {
    struct ID: Hashable, Sendable { let device: dev_t, file: ino_t; init(_ s: stat) { device = s.st_dev; file = s.st_ino } }
    private static func isLink(_ path: String) -> Bool { var s = stat(); return lstat(path, &s) == 0 && s.st_mode & S_IFMT == S_IFLNK }
    /// Where the folders of chats lead and whether they may be read, asked once for all files that are looked at together.
    struct Gate { fileprivate var known: [(prefix: String, isOpen: Bool, root: UsageRoot)] = [] }
    /// One chat that was just written to, if a list of its folder would have it.
    static func one(_ path: String, _ roots: [UsageRoot]) -> (file: TranscriptFile, folder: String)? { var gate = Gate(); return one(path, roots, &gate) }
    static func one(_ path: String, _ roots: [UsageRoot], _ gate: inout Gate) -> (file: TranscriptFile, folder: String)? {
        ReadWork.add(1, to: ReadWork.looked)
        let at: Int
        if let i = gate.known.firstIndex(where: { path.hasPrefix($0.prefix) }) { at = i }
        else { guard let root = roots.first(where: { path.hasPrefix($0.url.path + "/") }) else { return nil }; at = gate.known.count; gate.known.append((root.url.path + "/", root.readable, root)) }
        guard gate.known[at].isOpen else { return nil }; let root = gate.known[at].root
        let relative = String(path.dropFirst(gate.known[at].prefix.count))
        guard root.allows(relative, directory: false) else { return nil }
        let parts = relative.split(separator: "/").map(String.init); var s = stat()
        if root.cowork {
            var parent = root.url.path
            for part in parts.dropLast() {
                parent += "/" + part
                guard Clean.mayOpen(part), !isLink(parent) else { return nil }
            }
        }
        guard let name = parts.last, name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst") || root.gemini && name.hasSuffix(".json"), parts.allSatisfy(Clean.mayOpen), !parts.dropLast().contains("chunks"), lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
        if name == "transcript.jsonl", TranscriptDiscovery.hasFull((path as NSString).deletingLastPathComponent) { return nil }
        return (TranscriptFile(path, s), root.folder)
    }
}
extension TranscriptFile {
    init(_ path: String, _ s: stat) { self.init(url: URL(filePath: path, directoryHint: .notDirectory), size: s.st_size, modified: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9); if compressed { packedID = PackedChat.stamp(s) } }
}
extension Clean {
    /// Places that may hold logins are never opened, whatever they contain.
    static func mayOpen(_ part: String) -> Bool { let n = part.lowercased(); return !(UsageRoot.isAudit(n) || n.contains("token") || n.hasPrefix(".credentials") || n == "secrets" || n == "auth.json") }
}

/// Where reading of one file stopped.
struct UsageMark: Codable, Sendable {
    var offset: Int64 = 0, tail: String?, skipping = false, state = UsageState()
    var size: Int64?, modified: Double?   // of the file it was read from
    var gravity: GravityUsage.Cursor?
    var opencode: OpenCodeUsage.Cursor?
    var repairing: Bool?
    var cleared: Bool?
    var gone: Double?, goneLimits: Double?, goneChats: Double?      // what is not newer than this was cleared by a person, and this file is read from its beginning again
    var long: Int?, inLong: Int?          // lines with usage that were too long to read or made no sense, and what was seen so far of the one being passed over
    func isOf(_ f: TranscriptFile) -> Bool { size == f.size && modified.map { abs($0 - f.modified) < 0.001 } ?? false }
    /// A damaged one is thrown away and the file is read from its start, which counts nothing twice.
    var isSound: Bool { offset >= 0 && [state.total, state.last].allSatisfy { $0.map { $0.count == 5 && $0.allSatisfy { (0...1_000_000_000_000_000).contains($0) } } ?? true } }
}

/// The one block of memory chats are read into. Grows for a long line and shrinks again.
final class UsageBuffer {
    static let usual = 1 << 20, most = 4 << 20
    private(set) var p = UnsafeMutablePointer<UInt8>.allocate(capacity: usual), size = usual
    func resize(_ n: Int, keep: Int) { let q = UnsafeMutablePointer<UInt8>.allocate(capacity: n); memcpy(q, p, keep); p.deallocate(); p = q; size = n }
    deinit { p.deallocate() }
}

/// Reads one file a block at a time, from where it stopped last time.
final class UsageFileReader {
    let file: TranscriptFile, buffer: UsageBuffer
    private(set) var mark: UsageMark, done = false
    var parser: UsageParser
    private let input: TranscriptReader
    private var held = 0, end: Double
    /// A chat of an older Gemini CLI, one JSON object written again whole as it grew: read whole, or not at all.
    private let whole: Bool

    init(_ file: TranscriptFile, last: UsageMark?, gone: (tokens: Double?, limits: Double?, chats: Double?) = (nil, nil, nil), buffer: UsageBuffer, places: UsagePlaces, until: Double, pass: PackedPass? = nil) throws {
        self.file = file; self.buffer = buffer; end = until
        input = try TranscriptReader(file, end: until, pass: pass)
        whole = GeminiChats.isWhole(file.url.path)
        var m = UsageMark()
        // The same file goes on where it stopped. So does one that has grown and whose bytes before this point are still the
        // same, even when sync has put a new copy of it in place. A rewritten or shortened one is read again from the start;
        // its requests keep their keys, so none is counted twice. A compressed file is only ever the same or another one.
        if let last, last.isSound, last.isOf(file) || !whole && !file.compressed && file.size > last.size ?? 0, file.compressed || last.offset <= file.size, try input.fingerprint(at: last.offset) == last.tail { m = last }
        m.repairing = last?.repairing
        if m.offset == 0 { m.gone = gone.tokens; m.goneLimits = gone.limits; m.goneChats = gone.chats }
        let past = m.offset == 0 || m.cleared == true ? m.goneChats : nil
        if m.offset == 0 || m.cleared == true { m.state.routes = []; m.state.tally = RunTally(whole: true); m.cleared = nil }
        m.size = file.size; m.modified = file.modified; mark = m
        parser = UsageParser(state: m.state, path: file.url.path, places: places); parser.gone = past
        try input.position(at: m.offset, end: until)
    }

    /// Reads and searches one block, and says how many bytes that was. It can stop after any call: `mark` is always at the start of a line.
    func step() throws -> Int {
        guard !done else { return 0 }
        if whole { return try readWhole() }
        if held == buffer.size {
            if buffer.size < UsageBuffer.most { buffer.resize(UsageBuffer.most, keep: held) }
            else { mark.skipping = true; mark.inLong = parser.usageSigns(buffer.p, held, front: true); mark.offset += Int64(held); held = 0 }
        }
        // Packed files return one block at a time. The block is filled first, so a long line is not searched again for each of them.
        let old = held; var n = 0, last = 0
        repeat { last = try input.read(into: buffer.p + held, max: buffer.size - held, end: end); held += last; n += last } while last > 0 && held < buffer.size && file.compressed
        if n == 0 { finish(); return 0 }
        var from = 0
        if mark.skipping {
            guard let e = memchr(buffer.p, 10, held) else { mark.inLong = (mark.inLong ?? 0) | parser.usageSigns(buffer.p, held, front: false); mark.offset += Int64(held); held = 0; return n }
            from = UnsafePointer(buffer.p).distance(to: UnsafePointer(e.assumingMemoryBound(to: UInt8.self))) + 1; mark.skipping = false
            if (mark.inLong ?? 0) | parser.usageSigns(buffer.p, from, front: false) == 3 { mark.long = (mark.long ?? 0) + 1 }; mark.inLong = nil
        }
        guard from > 0 || memchr(buffer.p + old, 10, held - old) != nil else { return n }       // still inside one line
        let used = search(from)
        mark.offset += Int64(used); held -= used
        if held > 0, used > 0 { memmove(buffer.p, buffer.p + used, held) }
        if buffer.size > UsageBuffer.usual, held < UsageBuffer.usual / 2 { buffer.resize(UsageBuffer.usual, keep: held) }
        return n
    }
    /// Returns how much was finished with: everything up to the last line break.
    private func search(_ from: Int) -> Int {
        let p = UnsafePointer(buffer.p); var from = from
        while let l = parser.next(p, from: from, held) {
            guard let e = l.end else { return l.start }
            if let b = UsageBytes.scrub(buffer.p + l.start, e - l.start) { parser.line(b) }
            from = e + 1
        }
        var i = held; while i > from, p[i - 1] != 10 { i -= 1 }
        return i
    }
    /// The whole file at once, as the lines a JSONL chat would have. Its replies keep their keys, so reading it again counts nothing twice.
    private func readWhole() throws -> Int {
        done = true; guard mark.offset == 0 else { return 0 }
        var data = Data(), n = 0
        while true {
            let k = try input.read(into: buffer.p, max: buffer.size, end: end); if k == 0 { break }
            n += k; data.append(buffer.p, count: k)
            guard data.count <= GeminiChats.mostWhole else { mark.long = (mark.long ?? 0) + 1; mark.offset += Int64(n); return n }
        }
        mark.offset = Int64(n)
        // Half written, or not a chat after all: its replies are missing, and it is read again when it changes.
        guard let lines = GeminiChats.lines(data) else { if n > 0 { mark.long = (mark.long ?? 0) + 1 }; return n }
        for line in lines {
            var bytes = [UInt8](line)
            bytes.withUnsafeMutableBufferPointer { p in if let base = p.baseAddress, let b = UsageBytes.scrub(base, p.count) { parser.line(b) } }
        }
        return n
    }
    /// The last line may have no line break. It counts only when it is whole; a half-written one is read again later.
    private func finish() {
        done = true; guard held > 0, !mark.skipping else { mark.offset += Int64(held); held = 0; return }
        if let b = UsageBytes.scrub(buffer.p, held), b.isWhole() { if parser.next(b.p, from: 0, held) != nil { parser.line(b) }; mark.offset += Int64(held) }
        held = 0
    }
    func checkpoint(finished: Bool) throws -> UsageStore.Done {
        var saved = UsageStore.Done(file: file, mark: try position(), finished: finished, owners: parser.owners,
                                    links: parser.links, totals: Array(parser.totals.values))
        if finished { saved.mark.repairing = nil }
        saved.job = parser.takeJob()
        parser.owners = []; parser.links = []; parser.totals = [:]
        return saved
    }

    /// The state to save with the requests found so far.
    /// What was read since the last time, without what a person cleared.
    func take(_ folder: String) -> UsageStore.Read {
        defer { parser.items = [:]; parser.seen = [:]; parser.obsolete = [:] }; let m = mark
        return .init(items: parser.items.values.filter { i in m.gone.map { i.at > $0 } ?? true }, folder: folder, seen: parser.seen.filter { s in m.goneLimits.map { s.value.at > $0 } ?? true }, obsolete: m.repairing == true ? parser.obsolete : [:])
    }
    func position() throws -> UsageMark { mark.state = parser.state
        if parser.gone != nil { mark.state.tally = nil; mark.state.routes = nil; mark.cleared = true } else { mark.cleared = nil }          // all of it so far is of a chat that was cleared
        if parser.unread > 0 { mark.long = (mark.long ?? 0) + parser.unread; parser.unread = 0 }; mark.tail = try input.fingerprint(at: mark.offset); return mark }
}
