import Darwin
import Foundation
import HelperCore

/// Only the fixed cache names are ever opened. Names *inside* the document are
/// compared with the transcript inventory and hashed, never used for file I/O.
struct T3Source: Equatable, Sendable {
    let file: URL, version: Int, base: String, delta: String?
    var changes: Bool { delta != nil }
    var stamp: String { "\(version) \(base) \(delta ?? "-")" }
    static func signature(_ s: stat) -> String { "\(s.st_size).\(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)" }
    var patch: URL { file.appendingPathExtension("changes") }
    enum Problem: Error { case broken, changed }

    static func find(_ folder: URL) throws -> Self? {
        func info(_ url: URL, _ kind: mode_t) throws -> String? {
            var s = stat()
            if lstat(url.path, &s) != 0 {
                if errno == ENOENT { return nil }
                throw Problem.broken
            }
            guard s.st_mode & S_IFMT == kind else { throw Problem.broken }
            return signature(s)
        }
        guard try info(folder.deletingLastPathComponent(), mode_t(S_IFDIR)) != nil, try info(folder, mode_t(S_IFDIR)) != nil else { return nil }
        for v in (20...23).reversed() {
            let file = folder.appending(path: "usage-scan-cache-v\(v).json")
            guard let base = try info(file, mode_t(S_IFREG)) else { continue }
            let patch = try info(file.appendingPathExtension("changes"), mode_t(S_IFREG))
            return Self(file: file, version: v, base: base, delta: patch)
        }
        return nil
    }
}

/// A cursor over a single document. Arrays of requests, paths and strings
/// are walked element by element. Foundation decodes only a bounded leaf.
private final class CacheJSON {
    let fd: Int32, decoder = JSONDecoder()
    var bytes = [UInt8](repeating: 0, count: 65536), pos = 0, end = 0, offset = 0
    init(_ url: URL) throws {
        fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw T3Source.Problem.broken }
    }

    func check(_ signature: String?) throws {
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { throw T3Source.Problem.broken }
        guard T3Source.signature(s) == signature else { throw T3Source.Problem.changed }
    }
    deinit { if fd >= 0 { Darwin.close(fd) } }

    private func peek() throws -> UInt8? {
        if pos == end {
            try Task.checkCancellation()
            offset += pos; pos = 0
            end = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
            guard end >= 0 else { throw T3Source.Problem.broken }
            if end == 0 { return nil }
        }
        return bytes[pos]
    }
    func next() throws -> UInt8? {
        while let b = try peek() {
            if b != 32 && b != 10 && b != 13 && b != 9 { return b }
            pos += 1
        }
        return nil
    }
    func expect(_ b: UInt8) throws {
        guard try next() == b else { throw T3Source.Problem.broken }
        pos += 1
    }
    func more(_ close: UInt8, _ first: inout Bool) throws -> Bool {
        if try next() == close { pos += 1; first = true; return false }
        if !first { try expect(44) }
        first = false; return true
    }
    func field() throws -> String { let key = try read(String.self); try expect(58); return key }
    func read<T: Decodable>(_ type: T.Type) throws -> T {
        guard let start = try next() else { throw T3Source.Problem.broken }
        var data = Data(), depth = 0, quoted = false, escaped = false
        var done = false
        while !done, try peek() != nil {
            let from = pos
            while pos < end {
                let b = bytes[pos]
                if !quoted, depth == 0, b == 44 || b == 93 || b == 125 || b <= 32 { done = true; break }
                pos += 1
                if escaped { escaped = false }
                else if quoted && b == 92 { escaped = true }
                else if b == 34 { quoted.toggle() }
                else if !quoted {
                    if b == 91 || b == 123 { depth += 1 }
                    if b == 93 || b == 125 { depth -= 1 }
                }
                if depth == 0, !quoted, start == 34 || start == 91 || start == 123 { done = true; break }
            }
            guard data.count + pos - from <= 32768 else { throw T3Source.Problem.broken }
            data.append(contentsOf: bytes[from..<pos])
        }
        return try decoder.decode(type, from: data)
    }
    func skip(_ depth: Int = 0) throws {
        guard depth < 32, let b = try next() else { throw T3Source.Problem.broken }
        switch b {
        case 91, 123:
            pos += 1; var first = true
            while try more(b == 91 ? 93 : 125, &first) {
                if b == 123 { _ = try field() }
                try skip(depth + 1)
            }
        case 34: _ = try read(String.self)
        case 110: _ = try read(Int?.self)
        case 116, 102: _ = try read(Bool.self)
        default: _ = try read(Double.self)
        }
    }
}

/// This scratch row is entirely numeric. It is written and read in the same
/// process, before the anonymous scratch file is closed and discarded.
private struct CacheRow: Decodable {
    var ms = 0, model = 0, session = 0, key: Int64?, fast = false, advice = false
    var tokens = UsageTokens()
    var codexKey = false, copyCount = 0
    init() {}
    init(from decoder: Decoder) throws {
        var a = try decoder.unkeyedContainer()
        if a.count == 3 {
            key = UsageItem.key(try a.decode(String.self))
            session = try a.decode(Int.self); copyCount = try a.decode(Int.self)
            guard session >= 0, copyCount > 0 else { throw T3Source.Problem.broken }
            return
        }
        guard (11...15).contains(a.count ?? 0) else { throw T3Source.Problem.broken }
        func number() throws -> Int {
            let n = try a.decode(Int.self)
            guard (0...1_000_000_000_000).contains(n) else { throw T3Source.Problem.broken }
            return n
        }
        ms = try a.decode(Int.self); model = try number(); session = try number()
        let fresh = try number(), read = try number(), write = try number(), out = try number(), thinking = try number()
        let id = try a.decodeIfPresent(String.self)
        _ = try a.decodeIfPresent(Double.self)
        let speed = try number()
        guard speed <= 2, ms > 0 else { throw T3Source.Problem.broken }
        fast = speed != 0
        if !a.isAtEnd { _ = try a.decodeIfPresent(Int.self) }
        if !a.isAtEnd { _ = try a.decodeIfPresent(String.self) }
        let hour = a.isAtEnd ? 0 : try number()
        if !a.isAtEnd { _ = try number() }
        guard hour <= write else { throw T3Source.Problem.broken }
        tokens = UsageTokens(newInput: fresh, cacheRead: read, cacheWrite5m: write - hour, cacheWrite1h: hour, output: out, thinking: min(out, thinking))
        guard let id, !id.isEmpty else { return }
        if id.first == "[" {
            if let parts = try? JSONDecoder().decode([String].self, from: Data(id.utf8)), parts.count == 3, parts[0] == "codex", !parts[2].isEmpty {
                codexKey = true; key = UsageItem.key("codex|" + parts[2])
            }
        } else {
            let p = id.split(separator: ":", omittingEmptySubsequences: false)
            guard p.count == 2 || p.count == 4, !p[0].isEmpty || !p[1].isEmpty else { return }
            var name = "claude|\(p[0])|\(p[1])"
            if p.count == 4 {
                guard p[2] == "advisor", let n = Int(p[3]), n >= 0 else { return }
                name += "|advice|\(n)"; advice = true
            }
            key = UsageItem.key(name)
        }
    }
}

/// At most one cursor, on the counter's existing low-priority reader. A slice
/// can stop even in the middle of a single very large conversation.
final class T3Cache {
    typealias Problem = T3Source.Problem
    struct Page: Sendable { var items: [UsageItem] = [], skipped = 0, finished = false, broken = false }
    // This compact index lets a changed .changes file address the original
    // slots without reopening the much larger, unchanged base document.
    private struct Slots: Codable {
        let version: Int, stamp: String, id: Int64?, paths: [Int64]
        var skipped: [Int64: Int] = [:]
    }
    private var slots: Slots?, reused = false
    func savedSlots() throws -> String? {
        guard let slots, !reused else { return nil }
        return String(decoding: try JSONEncoder().encode(slots), as: UTF8.self)
    }
    private struct Entry {
        var path: Int64, file: Int64, offset: Int, count = 0, records = 0
        var provider: Provider? = nil, session: Int? = nil
        var present: Bool, patch: Bool
    }
    private final class Document {
        var id: Int64?, version: Int?, order: [Range<Int>]?
        var files: [Entry] = [], index: [Int64: Int] = [:]
        var sessions: [String] = [], models: [String?] = [], strings = 0
        var highestModel = -1, highestSession = -1
    }
    private enum Phase { case start, root, files, entry, rows, sessions, models, order, replay }
    private(set) var source: T3Source
    let generation: String?
    private let base = Document(), delta = Document(), scratch: UnsafeMutablePointer<FILE>
    private var json: CacheJSON?, patch = false, broken = false, phase = Phase.start
    private var root = Set<String>(), fields = Set<String>(), file: Entry?, tail = false
    private var firstRoot = true, firstFile = true, firstField = true, firstRow = true
    private var selected: [Entry] = [], index = 0, row = 0, written = 0
    private let places = UsagePlaces(home: "")
    private var returned = Set<Int64>()
    func saw(_ path: String) { returned.insert(UsageItem.key(Self.plain(path))) }
    private var doc: Document { patch ? delta : base }
    init(_ source: T3Source, _ generation: String?, index: String? = nil) throws {
        self.source = source; self.generation = generation
        guard let fp = tmpfile() else { throw Problem.broken }
        scratch = fp
        if let index, let prior = try? JSONDecoder().decode(Slots.self, from: Data(index.utf8)),
           prior.version == source.version, prior.stamp == source.base, prior.paths.count <= 48000 {
            slots = prior; reused = true; base.id = prior.id
            for path in prior.paths {
                base.index[path] = base.files.count
                base.files.append(Entry(path: path, file: 0, offset: 0, present: false, patch: false))
            }
            patch = source.changes
            if !patch { try prepareReplay() }
        }
    }
    deinit { fclose(scratch) }

    func step(seen: (String) -> Bool) throws -> Page {
        if phase == .replay { return try replay() }
        do {
            if json == nil {
                json = try CacheJSON(patch ? source.patch : source.file)
                try json?.check(patch ? source.delta : source.base)
            }
            guard let j = json else { throw Problem.broken }
            let stop = j.offset + j.pos + 128 * 1024
            for _ in 0..<1024 {
                if j.offset + j.pos >= stop { break }
                switch phase {
                case .start: try j.expect(123); phase = .root
                case .root:
                    if try !j.more(125, &firstRoot) {
                        guard try j.next() == nil, doc.version == source.version, root.isSuperset(of: ["files", "sessions", "models"]),
                              doc.highestModel < doc.models.count, doc.highestSession < doc.sessions.count else { throw Problem.broken }
                        try j.check(patch ? source.delta : source.base)
                        json = nil
                        if !patch {
                            // A live T3 may replace its changes while the large base is
                            // being read. Use the latest changes for this same base.
                            guard let latest = try T3Source.find(source.file.deletingLastPathComponent()),
                                  latest.version == source.version, latest.base == source.base else { throw Problem.changed }
                            source = latest
                        }
                        if !patch && source.changes { patch = true; root = []; phase = .start }
                        else { try prepareReplay() }
                        return Page()
                    }
                    let k = try j.field()
                    guard k.utf8.count < 128, root.count < 128, root.insert(k).inserted else { throw Problem.broken }
                    switch k {
                    case "files": try j.expect(123); phase = .files
                    case "models": try j.expect(91); phase = .models
                    case "sessions": try j.expect(91); phase = .sessions
                    case "order": try j.expect(91); doc.order = []; phase = .order
                    case "baseId": doc.id = UsageItem.key(try j.read(String.self))
                    case "version": doc.version = try j.read(Int.self)
                    default: try j.skip()
                    }
                case .files:
                    guard try j.more(125, &firstFile) else { phase = .root; continue }
                    let path = try j.field(), hash = UsageItem.key(path), plain = Self.plain(path)
                    guard base.files.count + delta.files.count < 48_000, doc.index[hash] == nil else { throw Problem.broken }
                    file = Entry(path: hash, file: UsageItem.key(plain), offset: written,
                                 present: seen(plain) || seen(plain + ".zst"), patch: patch)
                    try j.expect(123); fields = []; phase = .entry
                case .entry:
                    guard try j.more(125, &firstField) else {
                        guard let f = file, fields.isSuperset(of: ["p", "r", "t"]) else { throw Problem.broken }
                        doc.index[f.path] = doc.files.count; doc.files.append(f); file = nil; phase = .files; continue
                    }
                    let k = try j.field()
                    guard k.utf8.count < 128, fields.count < 128, fields.insert(k).inserted else { throw Problem.broken }
                    switch k {
                    case "p":
                        let p = try j.read(String.self)
                        file?.provider = p == "codex" ? .codex : p == "claude" ? .claude : nil
                    case "r", "t": tail = k == "t"; try j.expect(91); phase = .rows
                    case "session":
                        let n = try j.read(Int.self); guard n >= 0 else { throw Problem.broken }
                        doc.highestSession = max(doc.highestSession, n); file?.session = n
                    default: try j.skip()
                    }
                case .rows:
                    guard try j.more(93, &firstRow) else { phase = .entry; continue }
                    var r = try j.read(CacheRow.self)
                    if r.copyCount > 0 {
                        // Fork references point to earlier, keyed rows already in the spool.
                        guard !tail, let h = r.key, let i = doc.index[h], doc.files[i].provider == .claude,
                              r.copyCount <= doc.files[i].records - r.session,
                              r.copyCount <= 100_000_000 - (file?.records ?? 0) else { throw Problem.broken }
                        file?.records += r.copyCount; continue
                    }
                    if !tail { file?.records += 1 }
                    doc.highestModel = max(doc.highestModel, r.model); doc.highestSession = max(doc.highestSession, r.session)
                    guard withUnsafeBytes(of: &r, { fwrite($0.baseAddress!, $0.count, 1, scratch) }) == 1 else { throw Problem.broken }
                    written += 1; file?.count += 1
                case .sessions, .models:
                    guard try j.more(93, &firstRow) else { phase = .root; continue }
                    let s = try j.read(String.self)
                    doc.strings += s.utf8.count
                    guard base.strings + delta.strings <= 5_000_000, doc.sessions.count < 64_000, doc.models.count < 4096 else { throw Problem.broken }
                    if phase == .sessions { doc.sessions.append(Clean.id(s) ?? "") }
                    else { doc.models.append(Clean.label(s)) }
                case .order:
                    guard try j.more(93, &firstRow) else { phase = .root; continue }
                    let pair = try j.read([Int].self)
                    guard pair.count == 2, (0...48000).contains(pair[0]), (1...48000).contains(pair[1]), (doc.order?.count ?? 0) < 48000 else { throw Problem.broken }
                    doc.order?.append(pair[0]..<(pair[0] + pair[1]))
                case .replay: return Page()
                }
            }
        } catch is CancellationError { throw CancellationError() }
        catch Problem.changed { throw Problem.changed }
        catch {
            guard patch else { throw Problem.broken }
            broken = true; patch = false; json = nil; try prepareReplay()
        }
        return Page()
    }

    static func plain(_ path: String) -> String { path.hasSuffix(".zst") ? String(path.dropLast(4)) : path }

    private func prepareReplay() throws {
        guard fflush(scratch) == 0 else { throw Problem.broken }
        selected = base.files
        if patch, base.id != nil, base.id == delta.id {
            for f in delta.files {
                if let i = base.index[f.path] { selected[i] = f }
                else { selected.append(f) }
            }
            if let order = delta.order {
                var ordered: [Entry] = [], used = Set<Int>()
                for range in order {
                    guard range.upperBound <= selected.count else { throw Problem.broken }
                    for i in range {
                        guard used.insert(i).inserted else { throw Problem.broken }
                        ordered.append(selected[i])
                    }
                }
                selected = ordered
            }
        }
        if !reused {
            slots = Slots(version: source.version, stamp: source.base, id: base.id, paths: base.files.map(\.path))
        }
        base.files = []; delta.files = []; base.index = [:]; delta.index = [:]
        phase = .replay
    }

    private func replay() throws -> Page {
        var page = Page(broken: broken)
        for _ in 0..<384 {
            guard index < selected.count else { page.finished = true; break }
            let f = selected[index], d = f.patch ? delta : base
            if reused && !f.patch { page.skipped += slots?.skipped[f.path] ?? 0 }
            guard let p = f.provider, row < f.count else { index += 1; row = 0; continue }
            if row == 0, fseek(scratch, f.offset * MemoryLayout<CacheRow>.size, SEEK_SET) != 0 { throw Problem.broken }
            var r = CacheRow()
            guard withUnsafeMutableBytes(of: &r, { fread($0.baseAddress!, $0.count, 1, scratch) }) == 1 else { throw Problem.broken }
            row += 1
            let t = r.tokens, chat = d.sessions[f.session ?? r.session], raw = d.models[r.model]
            guard t.total > 0, raw != "<synthetic>" else { continue }
            let at = Double(r.ms / 1000) + Double(r.ms % 1000) / 1000
            let key: Int64
            if let k = r.key {
                guard r.codexKey == (p == .codex) else { continue }
                key = k
            } else {
                guard !f.present, !returned.contains(f.file) else {
                    if !f.patch { slots?.skipped[f.path, default: 0] += 1 }
                    page.skipped += 1; continue
                }
                let run = chat.isEmpty ? String(f.file) : chat
                let n = [t.input, t.cacheRead, t.cacheWrite, t.output, t.thinking]
                key = UsageItem.key(p == .claude ? "claude|\(run)|\(at)|\(t.input)|\(t.output)" : "codex|\(run)|\(at)|\(n)")
            }
            let model = places.claudeModel(raw)
            var i = UsageItem(key: key, at: at, provider: p, model: model.name, project: nil, chat: chat, run: chat,
                              fast: r.fast || model.fast, told: raw != nil, isAdvice: r.advice, grade: 0, tokens: t)
            i.t3 = true; i.t3File = r.key == nil ? f.file : nil
            page.items.append(i)
        }
        return page
    }
}
