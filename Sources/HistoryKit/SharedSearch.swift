import Darwin
import Foundation
import HelperCore

/// Finds the shared chats of a Mac that does not answer. Each Mac has a file of its own beside the helper's database, with the places of words and no text.
/// What is quoted is read from the shared copy at that moment. So nothing is kept twice, no token is counted twice, the daily copies of the database know nothing of it,
/// and taking back a yes is deleting one file.
public actor SharedSearch: SharedChatSearching {
    private struct Line: Sendable { var place: Int64, length: Int, at: Double, body: String }
    private struct Slice: Sendable { var lines: [Line] = [], state = Checkpoint(), reset = false, done = false }
    private struct Seen: Sendable { var path: String, size: Int64, modified: Double }
    private struct Hit: Sendable { var path: String, place: Int64, length: Int, state: Data, matched: Int }
    private struct Told: Sendable { var title: String?, body: String }

    private let context: HelperContext, base: URL, rest: Double, folders = FolderWork()
    private var open: [String: Database] = [:], isIndexing = false
    /// How much one step reads. A step is one save, so sharing that ends stops the reading after it at the latest.
    private let step: Int

    public init(_ context: HelperContext) { self.init(context, base: Paths.base) }
    init(_ context: HelperContext, base: URL, rest: Double = Pace.rest, step: Int = 2 << 20) { self.context = context; self.base = base.appending(path: "shared-search"); self.rest = rest; self.step = step }

    // MARK: What may be searched
    private func places() async -> [SharedChats.Place] { (try? await SharedChats(context.db).now(await context.config.value)) ?? [] }
    private func isAllowed(_ p: SharedChats.Place) async -> Bool { await places().contains { $0.folder.mac == p.folder.mac && Self.source($0) == Self.source(p) } }
    public func settle() async { drop(but: Set(await places().map(\.folder.mac))) }
    private func drop(but keep: Set<String>) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? [] {
            let mac = String(name.prefix(36)); if !keep.contains(mac) { remove(mac) }
        }
        for mac in open.keys where !keep.contains(mac) { open[mac] = nil }
    }
    private func remove(_ mac: String) {
        open[mac] = nil; guard UUID(uuidString: mac) != nil else { return }
        for end in ["", "-wal", "-shm", "-journal"] { unlink(base.appending(path: mac + ".sqlite" + end).path) }
    }
    /// Another folder, another library or other rules for reading: what was read is dropped.
    private static func source(_ p: SharedChats.Place) -> String {
        ([p.root.id, p.root.path, p.folder.library, p.folder.folder, "1"] + ReaderRules.table.filter(\.copies).map { "\($0.name):\($0.version)" }).joined(separator: "\n")
    }
    private func database(_ p: SharedChats.Place) async throws -> Database {
        let mac = p.folder.mac, source = Self.source(p)
        for isLast in [false, true] {
            do {
                if open[mac] == nil {
                    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    let db = try Database(path: base.appending(path: mac + ".sqlite").path)
                    try await db.run("CREATE TABLE IF NOT EXISTS file(id INTEGER PRIMARY KEY,path TEXT NOT NULL UNIQUE,size INTEGER NOT NULL,modified REAL NOT NULL,done INTEGER NOT NULL DEFAULT 0,state BLOB)")
                    try await db.run("CREATE TABLE IF NOT EXISTS line(seq INTEGER PRIMARY KEY,file INTEGER NOT NULL,place INTEGER NOT NULL,length INTEGER NOT NULL,at REAL)")
                    try await db.run("CREATE INDEX IF NOT EXISTS line_file ON line(file)")
                    try await db.run("CREATE VIRTUAL TABLE IF NOT EXISTS words USING fts5(body,content='',contentless_delete=1,tokenize='\(SearchText.name)')")
                    try await db.run("CREATE TRIGGER IF NOT EXISTS line_gone AFTER DELETE ON line BEGIN DELETE FROM words WHERE rowid=old.seq; END")
                    open[mac] = db
                }
                guard let db = open[mac] else { continue }
                let was = try await db.get("source")
                if was == source { return db }
                if was == nil { try await db.set("source", source); return db }
            } catch { if isLast { throw error } }
            // Damaged, or about something else. It is only an index, and is made anew.
            remove(mac)
        }
        throw Failure(.failed, "The index of shared chats could not be opened.")
    }

    // MARK: Reading the folder. Everything that touches it runs apart, with a limit, as a network drive can stop answering
    /// The true path of the folder, when it is still the one that was noted.
    private static func folder(_ p: SharedChats.Place) -> String? {
        guard let r = realpath(p.root.path, nil) else { return nil }; defer { free(r) }
        let chats = String(cString: r) + "/chats", dir = chats + "/" + p.folder.folder
        func isFolder(_ s: String) -> Bool { var x = stat(); return lstat(s, &x) == 0 && x.st_mode & S_IFMT == S_IFDIR }
        guard isFolder(chats), isFolder(dir) else { return nil }
        let fd = Darwin.open(chats + "/.library-id", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK); guard fd >= 0 else { return nil }; defer { close(fd) }
        var bytes = [UInt8](repeating: 0, count: 1025), n = read(fd, &bytes, 1025); if n < 0 { n = 0 }
        return n <= 1024 && String(decoding: bytes.prefix(n), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == p.folder.library ? dir : nil
    }
    /// Every chat in it. No link is followed, and no other drive entered. nil: not all of it could be looked at.
    private static func list(_ p: SharedChats.Place) -> [Seen]? {
        guard let dir = folder(p), let top = strdup(dir) else { return nil }; defer { free(top) }
        var paths: [UnsafeMutablePointer<CChar>?] = [top, nil]
        guard let walk = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return nil }; defer { fts_close(walk) }
        var out: [Seen] = []
        while true {
            errno = 0; guard let e = fts_read(walk) else { return errno == 0 ? out : nil }
            switch Int32(e.pointee.fts_info) {
            case FTS_DNR, FTS_ERR, FTS_NS: return nil
            case FTS_F:
                let path = String(cString: e.pointee.fts_path)
                guard path.hasSuffix(".jsonl") || path.hasSuffix(".jsonl.zst"), path.hasPrefix(dir + "/"), Clean.canRead(URL(fileURLWithPath: path)), let s = e.pointee.fts_statp?.pointee else { continue }
                out.append(Seen(path: String(path.dropFirst(dir.count + 1)), size: s.st_size, modified: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9))
            default: continue
            }
        }
    }
    /// The next part of one chat. nil: it cannot be read now.
    private static func slice(_ p: SharedChats.Place, _ f: Seen, _ kept: Data?, _ step: Int) -> Slice? {
        guard let dir = folder(p) else { return nil }
        let file = TranscriptFile(url: URL(fileURLWithPath: dir + "/" + f.path), size: f.size, modified: f.modified), end = ProcessInfo.processInfo.systemUptime + 100
        do {
            let reader = try TranscriptReader(file, end: end, noLinks: true); var out = Slice(), state = Checkpoint()
            if let kept, let was = try? JSONDecoder().decode(Checkpoint.self, from: kept), file.compressed || was.offset <= f.size, try reader.fingerprint(at: was.offset) == was.tail { state = was }
            else { out.reset = true }
            try reader.position(at: state.offset, end: end)
            var parser = TranscriptParser(state: state, file: file), position = state.offset, start = state.offset, count = 0, bytes = 0
            let line = LineBuffer(LineBuffer.longest), block = LineBuffer(65536)
            func take(_ ended: Bool) {
                let before = parser.batch.messages.count
                if line.count > 1 << 15 { line.dropPictures() }
                let isWhole = autoreleasepool { parser.consume(line.data, ended: ended) }; guard ended || isWhole else { return }
                for m in parser.batch.messages.dropFirst(before) { if let b = m.body, !b.isEmpty { out.lines.append(Line(place: start, length: Int(position - start), at: m.at, body: b)); bytes += b.utf8.count } }
                parser.batch = Batch(); parser.state.offset = position; start = position
            }
            // A packed chat is unpacked from its beginning each time it is opened, so it is read in one go.
            reading: while count < step || file.compressed && bytes < 64 << 20 {
                let n = try reader.read(into: block.p, max: 65536, end: end)
                if n == 0 { if line.count > 0, !parser.state.skipping { take(false) }; out.done = true; break }
                count += n; var from = 0
                while from < n {
                    let newline = memchr(block.p + from, 10, n - from).map { UnsafeMutableRawPointer(block.p).distance(to: $0) }, stop = newline ?? n, next = newline.map { $0 + 1 } ?? n
                    position += Int64(next - from)
                    if line.count + stop - from > LineBuffer.longest { parser.state.skipping = true; line.count = 0 }
                    if parser.state.skipping { parser.state.offset = position; start = position; if newline != nil { parser.state.skipping = false } }
                    else { line.add(block.p + from, stop - from); if newline != nil { if line.count > 0 { take(true) } else { parser.state.offset = position; start = position }; line.count = 0 } }
                    from = next
                }
            }
            if file.compressed { out.done = true }
            // A line longer than a step: it is read whole the next time, with a larger one.
            parser.state.tail = try reader.fingerprint(at: parser.state.offset); out.state = parser.state
            return out
        } catch { return nil }
    }

    // MARK: The index
    @discardableResult public func index(deadline: TimeInterval) async -> Bool {
        guard !isIndexing else { return false }; isIndexing = true; defer { isIndexing = false }
        let end = ProcessInfo.processInfo.systemUptime + deadline, all = await places(); drop(but: Set(all.map(\.folder.mac))); var isDone = true
        for p in all { do { if try await index(p, until: end) == false { isDone = false } } catch { isDone = false } }
        return isDone
    }
    private func index(_ p: SharedChats.Place, until end: Double) async throws -> Bool {
        let db = try await database(p); var pace = Pace(rest: rest, end: end)
        guard let seen = await folders.ask(p.root.path, within: 60, { Self.list(p) }) ?? nil else { return false }
        var known: [String: (size: Int64, modified: Double, done: Bool)] = [:]
        for r in try await db.run("SELECT path,size,modified,done FROM file") { if let k = r["path"]?.string { known[k] = (r["size"]?.int ?? -1, r["modified"]?.double ?? 0, r["done"]?.int == 1) } }
        let gone = Set(known.keys).subtracting(seen.map(\.path))
        if !gone.isEmpty { try await db.transaction { d in for k in gone { try Self.delete(k, d) } } }
        var isDone = true
        for f in seen.filter({ f in known[f.path].map { !$0.done || $0.size != f.size || abs($0.modified - f.modified) > 0.001 } ?? true }).sorted(by: { $0.modified > $1.modified }) {
            var step = step
            while true {
                guard ProcessInfo.processInfo.systemUptime < end, !Task.isCancelled, await isAllowed(p) else { try await note(db); return false }
                let kept: Data? = if case .blob(let d)? = try await db.run("SELECT state FROM file WHERE path=?", [.text(f.path)]).first?["state"] { d } else { nil }, size = step
                guard let s = await folders.ask(p.root.path, within: 120, { Self.slice(p, f, kept, size) }) ?? nil else { isDone = false; break }
                // The answer may be no by now.
                guard await isAllowed(p), open[p.folder.mac] === db else { return false }
                try await Self.save(f, s, db)
                await pace.breathe()
                if s.done { break }
                if s.lines.isEmpty, !s.reset || kept == nil { step = min(step * 2, LineBuffer.longest * 2) }
            }
        }
        if isDone { try await db.set("done", "1") } else { try await note(db) }
        return isDone
    }
    private func note(_ db: Database) async throws { try await db.set("done", "0") }
    private static func delete(_ path: String, _ d: isolated Database) throws {
        try d.run("DELETE FROM line WHERE file=(SELECT id FROM file WHERE path=?)", [.text(path)]); try d.run("DELETE FROM file WHERE path=?", [.text(path)])
    }
    private static func save(_ f: Seen, _ s: Slice, _ db: Database) async throws {
        let state = try JSONEncoder().encode(s.state)
        try await db.transaction { d in
            if s.reset { try delete(f.path, d) }
            try d.run("INSERT INTO file(path,size,modified,done,state) VALUES(?1,?2,?3,?4,?5) ON CONFLICT(path) DO UPDATE SET size=?2,modified=?3,done=?4,state=?5", [.text(f.path), .int(f.size), .real(f.modified), .int(s.done ? 1 : 0), .blob(state)])
            guard let id = try d.run("SELECT id FROM file WHERE path=?", [.text(f.path)]).first?["id"] else { return }
            for l in s.lines {
                try d.run("INSERT INTO line(file,place,length,at) VALUES(?,?,?,?)", [id, .int(l.place), .int(Int64(l.length)), .real(l.at)])
                try d.run("INSERT INTO words(rowid,body) VALUES(last_insert_rowid(),?)", [.text(l.body)])
            }
        }
    }

    // MARK: The search
    /// The same words and the same order as for the chats of this Mac: all of them in one message first, then one fewer, down to half.
    public func past(_ words: String, of peer: String, project: String?, skip: String?, limit: Int) async throws -> SharedFound? {
        guard let p = await places().first(where: { $0.peer.id == peer }) else { await settle(); return nil }
        let stems = HistoryEngine.stems(words), k = stems.count; guard k > 0, limit > 0 else { return nil }
        let db = try await database(p), cut = stems.map(SearchText.words), lowest = SearchText.needsMore(words) ? (k + 2) / 3 : max(1, (k + 1) / 2)
        var hits: [Hit] = [], seen = Set<String>()
        for n in stride(from: k, through: lowest, by: -1) where hits.count < limit * 3 {
            let match = Self.some(n, of: cut[...]).map { "(" + $0.map { "\"\($0.text)\"*" }.joined(separator: " AND ") + ")" }.joined(separator: " OR ")
            for r in try await db.run("SELECT f.path,l.place,l.length,f.state FROM (SELECT rowid id,rank r FROM words WHERE words MATCH ? ORDER BY rank LIMIT 300) w JOIN line l ON l.seq=w.id JOIN file f ON f.id=l.file ORDER BY w.r,l.at DESC", [.text(match)]) {
                guard let path = r["path"]?.string, let place = r["place"]?.int, let length = r["length"]?.int, case .blob(let state)? = r["state"], seen.insert(path).inserted else { continue }
                hits.append(Hit(path: path, place: place, length: Int(length), state: state, matched: n)); if hits.count >= limit * 3 { break }
            }
        }
        let list = hits, end = ProcessInfo.processInfo.systemUptime + 4
        // What is not there any more, or says something else by now, is not an answer.
        guard let told = await folders.ask(p.root.path, within: 5, patient: false, { () -> [Told?]? in
            guard let dir = Self.folder(p) else { return nil }
            return list.map { ProcessInfo.processInfo.systemUptime < end ? Self.quote($0, dir, stems) : nil }
        }) ?? nil else { return nil }
        var chats: [PastChat] = [], runs: Set<String> = skip.map { [$0] } ?? []
        for (h, t) in zip(list, told) where chats.count < limit {
            guard let t, let s = try? JSONDecoder().decode(Checkpoint.self, from: h.state), let run = s.id, !runs.contains(run) else { continue }
            if let project, s.project.map({ $0.caseInsensitiveCompare(project) == .orderedSame }) != true { continue }
            runs.insert(run)
            var c = PastChat(mac: p.peer.id, run: Text.safe(run, max: 160), title: Text.safe(t.title ?? "Untitled", max: 80), snippet: Text.safe(SearchText.excerpt(t.body, stems, isLoose: true), max: 200), tool: s.tool ?? "", matched: h.matched, asked: k)
            c.macTitle = Text.safe(p.peer.title, max: 40); c.project = s.project; c.at = (s.last ?? s.ended).map(Date.init(timeIntervalSince1970:)); c.ended = s.ended.map(Date.init(timeIntervalSince1970:))
            c.sharedAt = p.folder.at; chats.append(c)
        }
        // Taken back while it was looking.
        guard await isAllowed(p) else { await settle(); return nil }
        return SharedFound(chats: chats, at: p.folder.at, root: Text.safe(p.root.title, max: 40), isComplete: try await db.get("done") == "1")
    }
    private static func some(_ n: Int, of s: ArraySlice<[SearchText.Word]>) -> [[SearchText.Word]] {
        if n == 0 { return [[]] }; guard s.count >= n, let first = s.first else { return [] }
        return some(n - 1, of: s.dropFirst()).map { first + $0 } + some(n, of: s.dropFirst())
    }
    /// The message itself, from the shared copy, and what its chat is called.
    private static func quote(_ h: Hit, _ dir: String, _ stems: [String]) -> Told? {
        var s = stat(); let path = dir + "/" + h.path
        guard lstat(path, &s) == 0, var state = try? JSONDecoder().decode(Checkpoint.self, from: h.state), (1...LineBuffer.longest + 1).contains(h.length) else { return nil }
        let named = state.named ?? state.title ?? state.suggested, file = TranscriptFile(url: URL(fileURLWithPath: path), size: s.st_size, modified: 0), end = ProcessInfo.processInfo.systemUptime + 3
        state.forget()
        func messages(at place: Int64, _ length: Int, _ from: Checkpoint) throws -> [Batch.Message] {
            let reader = try TranscriptReader(file, end: end, noLinks: true); try reader.position(at: place, end: end)
            let b = LineBuffer(length), block = LineBuffer(65536)
            while b.count < length { let n = try reader.read(into: block.p, max: min(65536, length - b.count), end: end); if n == 0 { break }; b.add(block.p, n) }
            var parser = TranscriptParser(state: from, file: file)
            for part in b.data.split(separator: 10) { let l = LineBuffer(part.count); part.withUnsafeBytes { if let p = $0.bindMemory(to: UInt8.self).baseAddress { l.add(p, part.count) } }; if l.count > 1 << 15 { l.dropPictures() }; autoreleasepool { _ = parser.consume(l.data, ended: false) } }
            return parser.batch.messages
        }
        let forms = stems.map(SearchText.folded)
        func held(_ b: String) -> Int { let t = SearchText.folded(b); return forms.filter { t.contains($0) }.count }
        guard let said = try? messages(at: h.place, h.length, state).compactMap(\.body).max(by: { held($0) < held($1) }), held(said) > 0 else { return nil }
        return Told(title: named, body: said)
    }
}
