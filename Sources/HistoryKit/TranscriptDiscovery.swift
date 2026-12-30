import Darwin
import Foundation
import HelperCore

/// Which chats were as they had been read when they were last compared: 8 bytes for each, made of its path, size and dates. The next look at everything
/// asks the database only about the others. It holds as long as nothing of them was saved again, set back or cleared, which the database says in a few rows.
struct SettledChats {
    private var numbers: [Int] = [], next: [Int] = [], again: Set<Int> = [], last: Int64 = -1, start: Int64 = -1, count: Int64 = 0, change: String?
    /// What the walk before left behind, see `HistoryStore.finish`.
    var left = LeftOut()

    private static func number(_ c: ChatSeen) -> Int { var h = Hasher(); h.combine(c.path); h.combine(c.size); h.combine(c.modified); h.combine(c.packed); return h.finalize() }
    /// Before a walk. Every save gives the row of a chat a new, higher rowid.
    mutating func begin(_ db: Database) async throws {
        let now = try await db.get("records.change"), row = try await db.run("SELECT (SELECT max(rowid) FROM history_files) last,(SELECT count(*) FROM history_files) n").first
        let n = row?["n"]?.int ?? 0; next = []; again = []
        if now != change || n < count { numbers = []; left = LeftOut() }
        if !numbers.isEmpty { again = Set(try await db.run("SELECT path FROM history_files WHERE rowid>? UNION ALL SELECT path FROM history_files WHERE complete IS NOT 1", [.int(last)]).compactMap { $0["path"]?.string }.map(ChatPath.number)) }
        change = now; count = n; start = row?["last"]?.int ?? -1
    }
    /// True for one that need not be asked for. It stays in the list.
    mutating func has(_ c: ChatSeen) -> Bool {
        guard !numbers.isEmpty, !again.contains(c.path) else { return false }
        let n = Self.number(c); var a = 0, b = numbers.count; while a < b { let m = (a + b) / 2; if numbers[m] < n { a = m + 1 } else { b = m } }
        guard a < numbers.count, numbers[a] == n else { return false }; next.append(n); return true
    }
    mutating func add(_ c: ChatSeen) { next.append(Self.number(c)) }
    /// The walk went through everything.
    mutating func end() { next.sort(); numbers = next; next = []; again = []; last = start }
    /// A chat that is gone was given up on: should it come back, it is asked for.
    mutating func forget() { numbers = [] }
    /// For measuring.
    var size: Int { numbers.capacity * 8 }
}

// A root is looked at in one go, with the names the count has just read, so a folder that is as it was is not opened. SQLite sorts the candidates,
// so the chats themselves need not fit in memory.
final class TranscriptDiscovery {
    private static let keys: Set<URLResourceKey> = [
        .isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey
    ]
    /// `named` is the path the tool uses, `real` where it leads. Files are remembered under the tool's path,
    /// so moving the folder to another drive does not make every chat look new.
    private var remaining: [(named: UsageRoot, real: URL)]
    private var current: UsageRoot?
    private var place = ""
    private var cursor: FileManager.DirectoryEnumerator?
    private(set) var failures = 0
    private(set) var done = false
    let roots: [UsageRoot]
    private let work: FolderWork
    private var look: ChatLook?, at = 0
    /// For measuring: folders whose names had to be read.
    private(set) var opened = 0

    init(_ roots: [UsageRoot], _ work: FolderWork) {
        self.roots = roots; self.work = work
        var seen: Set<URL> = []
        remaining = roots.filter { Clean.canRead($0.url) }.map { ($0, $0.url.resolvingSymlinksInPath()) }.filter { seen.insert($0.real).inserted }
    }
    /// Antigravity keeps a full transcript beside the short one. An empty one, or something else by that name, does not count.
    static func hasFull(_ folder: String) -> Bool { var s = stat(); return lstat(folder + "/transcript_full.jsonl", &s) == 0 && s.st_mode & S_IFMT == S_IFREG && s.st_size > 0 }
    private func named(_ url: URL) -> URL {
        guard let depth = cursor?.level, depth > 0 else { return url }
        return URL(fileURLWithPath: ([place] + url.pathComponents.suffix(depth)).joined(separator: "/"))
    }

    /// A look says the same as the walk below, but that it goes into folders behind a link, and that it cannot say what it could not read.
    private static func isPlain(_ l: ChatLook) -> Bool {
        l.failed == 0 && !l.folders.entries.contains { $0.what & ChatFolders.Entry.link != 0 && $0.what & ChatFolders.Entry.number != 0 }
    }
    /// Chats that may not be opened for their name. A look leaves them out and says only in which folders they are. Whoever reads them says that they could not be read.
    private static func refused(_ l: ChatLook) -> [TranscriptFile] {
        l.folders.folders.indices.filter { l.folders.folders[$0].refused > 0 }.flatMap { i -> [TranscriptFile] in
            var parts: [UInt32] = [], up = i; while up > 0 { parts.append(l.folders.folders[up].name); up = Int(l.folders.folders[up].parent) }
            let folder = l.folders.names.withUnsafeBufferPointer { b in parts.reversed().reduce(into: l.root.url.path) { $0 += "/"; $0 += String(cString: b.baseAddress! + Int($1)) } }
            let inside = String(folder.dropFirst(l.root.url.path.count))
            return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).compactMap { name in
                guard name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst"), !Clean.mayOpen(name), !UsageRoot.isAudit(name), l.root.allows(inside + "/" + name, directory: false) else { return nil }; var s = stat()
                return lstat(folder + "/" + name, &s) == 0 && s.st_mode & S_IFMT == S_IFREG ? TranscriptFile(folder + "/" + name, s) : nil
            }
        }
    }
    /// The next chats that `settled` does not know, up to 128 of them. `seen` is what a look said of one, for the list of those that turn out to be as they were read.
    func next(_ settled: inout SettledChats, until end: Double, now: @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }, on actor: isolated (any Actor)? = #isolation) async -> [(file: TranscriptFile, seen: ChatSeen?)] {
        var result = [(file: TranscriptFile, seen: ChatSeen?)]()
        while result.count < 128, now() < end, !Task.isCancelled {
            if let l = look {
                while at < l.chats.count, result.count < 128 { let c = l.chats[at]; at += 1; if !settled.has(c) { result.append((l.file(c), c)) } }
                if at == l.chats.count { look = nil }; continue
            }
            if cursor == nil {
                guard let root = remaining.popLast() else { done = true; break }
                guard Clean.canRead(root.real), FileManager.default.fileExists(atPath: root.real.path) else { continue }
                guard let l = await work.look(root.named) else { failures += 1; continue }       // a drive that does not answer
                opened += l.opened; if Self.isPlain(l) { look = l; at = 0; for f in Self.refused(l) { result.append((f, nil)) }; continue }
                current = root.named; place = root.named.url.path
                cursor = FileManager.default.enumerator(at: root.real, includingPropertiesForKeys: Array(Self.keys),
                    errorHandler: { [weak self] _, _ in self?.failures += 1; return true })
                if cursor == nil { failures += 1 }
            }
            autoreleasepool {
            guard let url = cursor?.nextObject() as? URL else { cursor = nil; return }
            ReadWork.add(1, to: ReadWork.looked)
            do {
                let values = try url.resourceValues(forKeys: Self.keys)
                if UsageRoot.isAudit(url.lastPathComponent) { return }
                if let current, current.cowork {
                    let relative = url.pathComponents.suffix(cursor?.level ?? 0).joined(separator: "/")
                    guard current.allows(relative, directory: values.isDirectory == true) else {
                        if values.isDirectory == true { cursor?.skipDescendants() }
                        return
                    }
                }
                if values.isDirectory == true {
                    if values.isSymbolicLink == true || url.lastPathComponent == "chunks" || !Clean.mayOpen(url.lastPathComponent) {
                        cursor?.skipDescendants()
                    }
                    return
                }
                let name = url.lastPathComponent
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst"),       // its whole name is judged before it is opened, and only when it changed
                      let size = values.fileSize, let date = values.contentModificationDate else { return }
                if name == "transcript.jsonl", Self.hasFull(url.deletingLastPathComponent().path) { return }
                if name.hasSuffix(".zst") {
                    var info = stat()
                    guard lstat(url.path, &info) == 0 else { failures += 1; return }
                    result.append((TranscriptFile(named(url).path, info), nil))
                } else { result.append((.init(url: named(url), size: Int64(size), modified: date.timeIntervalSince1970), nil)) }
            } catch { failures += 1 }
            }
        }
        return result
    }

    static func start(_ db: Database) async throws {
        // What undoes a change to this list need not outlive the helper, so it stays in memory instead of a file for each chat that leaves the list.
        try await db.run("PRAGMA temp.journal_mode=MEMORY")
        try await db.transaction { db in
            try db.run("CREATE TEMP TABLE IF NOT EXISTS history_queue(path TEXT PRIMARY KEY,size INTEGER,modified REAL,packed INTEGER NOT NULL,turn INTEGER NOT NULL,given INTEGER NOT NULL DEFAULT 0)")
            try db.run("CREATE INDEX IF NOT EXISTS temp.history_queue_turn ON history_queue(packed,turn,modified DESC,path DESC)")
            try db.run("DELETE FROM history_queue")
        }
    }

    /// The first save of a chat that is read from its beginning takes away what was known of it. So a long one begins only when no short
    /// one waits and none before it is half read: turn 0 is for all others, also a long one that only grew, 1 for a begun one, 2 for a new one.
    /// Says which of them were read as they are, by their place in the list.
    @discardableResult static func enqueue(_ files: [TranscriptFile], long: Int64, last: Bool, in db: Database) async throws -> [Int] {
        guard !files.isEmpty || last else { return [] }
        return try await db.atomically { db in
            var same: [Int] = []
            // One statement that changes something: a question would end early for somebody who has gone, and these chats would be missing from the walk.
            for (i, file) in files.enumerated() {
                let waits = try db.run("""
                    INSERT INTO history_queue(path,size,modified,packed,turn) SELECT ?1,?2,?3,?5,
                      CASE WHEN ?5=0 AND ?2<=?6 THEN 0 ELSE coalesce(
                        (SELECT CASE WHEN state IS NOT NULL THEN complete IS NOT 1 END FROM history_files WHERE path=?1),
                        CASE WHEN ?2>?6 THEN 2 ELSE 0 END) END
                    WHERE NOT EXISTS (SELECT 1 FROM history_files
                        WHERE path=?1 AND size=?2 AND abs(modified-?3)<0.001 AND complete=1 AND state IS NOT NULL
                          AND (?4 IS NULL OR CASE WHEN json_valid(CAST(state AS TEXT)) THEN json_extract(CAST(state AS TEXT),'$.tail') END=?4))
                    ON CONFLICT(path) DO UPDATE SET given=given RETURNING 1 x
                    """, [.text(file.url.path), .int(file.size), .real(file.modified), .optional(file.packedID), .int(file.compressed ? 1 : 0), .int(long)])
                if waits.isEmpty { same.append(i) }
            }
            // Of two copies of a chat with the same date, the first one saved is kept for good. So files with the same date wait in the
            // same lane, with the later path first. Only short files behind a long file need to wait for it.
            if last {
                try db.run("""
                    UPDATE history_queue SET packed=lane,turn=CASE WHEN turn=1 THEN 1 WHEN path<=firstLong THEN 2 ELSE 0 END FROM
                      (SELECT modified same,max(packed) lane,max(CASE WHEN turn=2 THEN path END) firstLong FROM history_queue GROUP BY modified
                       HAVING min(packed)<>max(packed) OR min(turn)<>max(turn))
                    WHERE modified=same
                    """)
            }
            return same
        }
    }

    /// Only two rows compete. A packed chat keeps its decoder until it leaves the queue, and one that was begun goes before the others.
    /// Once both have given way, the two take turns.
    static func next(_ db: Database, slot: String?) async throws -> TranscriptFile? {
        let row = try await db.run("""
            SELECT * FROM history_queue WHERE rowid IN (
              (SELECT rowid FROM history_queue WHERE packed=0 ORDER BY turn,modified DESC,path DESC LIMIT 1),
              coalesce((SELECT rowid FROM history_queue WHERE path=?),
                       (SELECT rowid FROM history_queue WHERE packed=1 AND turn=1 ORDER BY modified DESC,path DESC LIMIT 1),
                       (SELECT rowid FROM history_queue WHERE packed=1 ORDER BY turn,modified DESC,path DESC LIMIT 1)))
            ORDER BY turn>0,given,modified DESC,path DESC LIMIT 1
            """, [.optional(slot)]).first
        guard let path = row?["path"]?.string, let size = row?["size"]?.int, let modified = row?["modified"]?.double else { return nil }
        return TranscriptFile(url: URL(filePath: path, directoryHint: .notDirectory), size: size, modified: modified)
    }

    /// Another packed chat cannot use the turn of a packed one.
    static func isAlone(_ db: Database, _ file: TranscriptFile) async throws -> Bool {
        try await db.run("""
            SELECT 1 WHERE EXISTS (SELECT 1 FROM history_queue WHERE packed=0 AND path<>?1)
                OR (?2 AND EXISTS (SELECT 1 FROM history_queue WHERE packed=1 AND path<>?1))
            """, [.text(file.url.path), .int(file.compressed ? 0 : 1)]).isEmpty
    }

    /// `n` grows with every turn given up.
    static func yield(_ db: Database, _ file: TranscriptFile, _ n: Int) async throws {
        try await db.run("UPDATE history_queue SET turn=1,given=? WHERE path=?", [.int(Int64(n)), .text(file.url.path)])
    }
    static func drop(_ db: Database, _ file: TranscriptFile) async throws {
        try await db.run("DELETE FROM history_queue WHERE path=?", [.text(file.url.path)])
    }
}
