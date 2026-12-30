import Foundation
import HelperCore
import CryptoKit

// Each list is immutable on the drive, its name holds its place in the order and its own hash, and SQLite keeps a copy.
// The drive is what counts: this Mac's copy can help to repair a list there, but never vouches for one.
// One damaged or missing file must never lock away the others, so trouble is counted here and reported, not thrown.
struct Manifest {
    let folder: OpenFolder
    let db: Database
    var entries: [Entry] = []
    private(set) var damagedLists = 0
    /// Lists that were on the drive once, by number, and cannot be read any more. What they held is not known.
    private(set) var missing: [ClosedRange<Int>] = []
    private var lost: Set<String> = []                    // pieces that did not read back, or are not there
    private var seen: [String: String] = [:]              // file on the drive: what it looked like when it was last read in full
    private var proved: [String: Date] = [:]              // when a piece was last read back in full
    private var listing: [String: String] = [:]
    private var place: [UUID: Int] = [:]                  // version: number of its list
    private var sequence = 0
    private var finished: Finished?
    private var doubt = 0                                 // the last list that a note which cannot be read was about
    private var pending: [Entry] = []
    private var unread: Set<UUID> = []                    // saved again under a new version without reading its pieces

    /// Left on the drive when a run has saved all it could, so that a run that broke off can be told from one that did not.
    /// `attempt` tells a later run from an earlier one that ended at the same list. `known`: the lists that were already missing,
    /// so that whatever they held and is still on this Mac was saved again by that run.
    struct Finished: Codable {
        let last: Int; let complete: Bool; let at: Date; var attempt: Int?; var known: [ClosedRange<Int>]?
        func isBefore(_ other: Finished) -> Bool { (last, attempt ?? 0, at) < (other.last, other.attempt ?? 0, other.at) }
    }

    /// The number and hash in the name of a file of ours. Anything else in the folder is somebody's own and is left alone.
    static func parse(_ name: String, _ kind: String) -> (number: Int, hash: Substring)? {
        guard name.hasSuffix(kind), name.utf8.count == 77 + kind.utf8.count else { return nil }
        let part = name.dropLast(kind.count).split(separator: "-", omittingEmptySubsequences: false)
        guard part.count == 2, part[0].utf8.count == 12, part[0].utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(part[0]), number > 0,
              part[1].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return (number, part[1])
    }
    static let leap = 1_000_000
    static func name(_ number: Int, _ hash: String, _ kind: String) throws -> String {
        guard (1...999_999_999_999).contains(number) else { throw ArchiveError.corrupt }
        let digits = String(number)
        return String(repeating: "0", count: 12 - digits.count) + digits + "-" + hash + kind
    }
    static func gaps(in read: [Int], through last: Int) -> [ClosedRange<Int>] {
        var result: [ClosedRange<Int>] = [], next = 1
        for number in read.sorted() where number >= next { if number > next { result.append(next...(number - 1)) }; next = number + 1 }
        if next <= last { result.append(next...last) }
        return result
    }

    init(folder url: URL, in home: OpenFolder? = nil, db: Database, create: Bool, floor: Int64 = 0) async throws {
        self.db = db
        if let home {
            folder = try OpenFolder(url.lastPathComponent, in: home, create: create, floor: floor)
        } else {
            try directory(url, create: create)
            folder = try OpenFolder(url)
        }
        listing = try folder.list()
        // Restoring needs only the drive. A Mac that cannot write its own notes must still be able to do it.
        if create { try await Self.prepare(db) }
        let source = Database.Value.text(url.path)
        var cached: [String: Data] = [:]
        do {
            for row in try await db.run("SELECT name,batch FROM backup_manifest WHERE source=?", [source]) {
                if let name = row["name"]?.string, case let .blob(batch) = row["batch"] { cached[name] = batch }
            }
            for row in try await db.run("SELECT name,mark FROM backup_seen WHERE source=?", [source]) { seen[row["name"]?.string ?? ""] = row["mark"]?.string }
            for row in try await db.run("SELECT name,at FROM backup_proved WHERE source=?", [source]) { proved[row["name"]?.string ?? ""] = row["at"]?.double.map(Date.init(timeIntervalSince1970:)) }
            lost = try await Self.bad(url, db)
        } catch { if create { throw error } }

        var read = Set<Int>()
        func setAside(_ name: String) throws {
            // The new name is one that nobody can have used, so nothing is replaced even where the drive cannot promise it.
            let aside = name + ".damaged-" + UUID().uuidString
            if renameatx_np(folder.fd, name, folder.fd, aside, UInt32(RENAME_EXCL)) != 0, renameat(folder.fd, name, folder.fd, aside) != 0 { throw ArchiveError.unavailable }
        }
        for name in Set(listing.keys).union(cached.keys).sorted() {
            guard let (number, hash) = Self.parse(name, ".manifest") else { continue }
            // Nobody saves this many lists between two runs, so a number so far ahead is damage. What the list holds can still be good.
            let astray = number - sequence > Self.leap
            if !astray { sequence = number }
            func good(_ data: Data?) -> [Entry]? {
                guard let data, digest(data) == hash else { return nil }
                return try? JSONDecoder().decode([Entry].self, from: data)
            }
            func take(_ batch: [Entry]) { entries += batch; if !astray { read.insert(number) }; for entry in batch { place[entry.version] = astray ? 0 : number } }
            let copy = good(cached[name])
            // Read every time. This Mac's copy may be fine while the one on the drive, all that another Mac would have, is not.
            if listing[name] != nil {
                let data: Data
                do { data = try folder.read(name, fresh: true) } catch {
                    try folder.check()
                    if create { throw error }              // only out of reach just now: neither good nor bad
                    if let copy { take(copy) } else { damagedLists += 1 }
                    continue
                }
                if let batch = good(data) {
                    take(batch)
                    if astray { damagedLists += 1; doubt = max(doubt, 1); if create { try setAside(name) }; continue }
                    if create {
                        if copy == nil { try await cache(name, number, data) }
                        try await saw([name])
                    }
                    continue
                }
                if create { try setAside(name) }
            }
            damagedLists += 1
            if let copy, let data = cached[name] {
                take(copy)
                if create {
                    try publish(data, to: name, in: folder)
                    try await saw([name])
                }
            }
        }
        for name in listing.keys {
            guard let (number, hash) = Self.parse(name, ".run") else { continue }
            let data: Data
            do { data = try folder.read(name, fresh: true) } catch { try folder.check(); if create { throw error }; doubt = max(doubt, number); continue }
            guard digest(data) == hash, let run = try? JSONDecoder().decode(Finished.self, from: data), run.last == number, number - sequence <= Self.leap else {
                if create { try setAside(name) }
                doubt = max(doubt, min(number, sequence + 1))
                continue
            }
            if finished.map({ $0.isBefore(run) }) ?? true { finished = run }
        }
        sequence = max(sequence, finished?.last ?? 0)
        missing = Self.gaps(in: Array(read), through: sequence)
        for entry in entries { for part in entry.parts where listing[part.name] == nil { lost.insert(part.name) } }
    }

    static func prepare(_ db: Database) async throws {
        try await db.run("""
            CREATE TABLE IF NOT EXISTS backup_manifest(
            source TEXT NOT NULL, seq INTEGER NOT NULL, name TEXT NOT NULL, batch BLOB NOT NULL,
            PRIMARY KEY(source,seq))
            """)
        try await db.run("CREATE TABLE IF NOT EXISTS backup_seen(source TEXT NOT NULL, name TEXT NOT NULL, mark TEXT NOT NULL, PRIMARY KEY(source,name)) WITHOUT ROWID")
        try await db.run("CREATE TABLE IF NOT EXISTS backup_proved(source TEXT NOT NULL, name TEXT NOT NULL, at REAL NOT NULL, PRIMARY KEY(source,name)) WITHOUT ROWID")
    }
    private static func key(_ what: String, _ folder: URL) -> String { "backup.\(what)." + digest(Data(folder.path.utf8)) }
    /// Pieces that were read and found damaged. Once found, a piece is never trusted again.
    static func bad(_ folder: URL, _ db: Database) async throws -> Set<String> {
        guard let text = try await db.get(key("bad", folder)) else { return [] }
        return try JSONDecoder().decode(Set<String>.self, from: Data(text.utf8))
    }
    static func spoil(_ names: Set<String>, _ folder: URL, _ db: Database) async throws {
        let all = try await bad(folder, db).union(names)
        try await db.set(key("bad", folder), String(decoding: JSONEncoder().encode(all), as: UTF8.self))
    }
    mutating func spoil(_ names: Set<String>) async throws {
        guard !names.isEmpty else { return }
        lost.formUnion(names)
        try await Self.spoil(names, folder.url, db)
    }

    func whole(_ entry: Entry) -> Bool { !entry.parts.isEmpty && entry.parts.allSatisfy { !lost.contains($0.name) } }
    /// No list that came after this one is missing, so nothing newer can have been in it.
    func confirmed(_ entry: Entry) -> Bool {
        guard let number = place[entry.version] else { return true }
        return missing.last.map { $0.upperBound < number } ?? true
    }
    /// The last run saved everything there was, and nothing has gone since.
    var isComplete: Bool {
        guard let finished else { return entries.isEmpty && missing.isEmpty && doubt == 0 }
        return finished.complete && sequence == finished.last && doubt < finished.last && accounted
    }
    /// No list is missing that was still there when the last run ended.
    private var accounted: Bool {
        missing.allSatisfy { gap in (finished?.known ?? []).contains { $0.lowerBound <= gap.lowerBound && $0.upperBound >= gap.upperBound } }
    }
    /// How many lists are gone from the drive.
    static func count(_ ranges: [ClosedRange<Int>]) -> Int { ranges.reduce(0) { $0 + $1.count } }
    /// When every piece of what a restore would give had been read back: the date of the one that was read longest ago. Nil if one never was.
    var provedTo: Date? {
        var last: [String: Entry] = [:], oldest = Date()
        for entry in entries { last["\(entry.key) \(entry.bookmark ?? 0)"] = entry }
        for entry in last.values { for part in entry.parts { guard let at = proved[part.name] else { return nil }; oldest = min(oldest, at) } }
        return oldest
    }

    /// The newest copy of each file that is all there, and the files whose newest copy is not.
    func newest() -> (whole: [String: Entry], broken: Set<String>) {
        var good: [String: Entry] = [:], broken = Set<String>()
        for entry in entries {
            if whole(entry) { good[entry.key] = entry; broken.remove(entry.key) } else { broken.insert(entry.key) }
        }
        return (good, broken)
    }
    /// Copies that something newer has replaced, and that cannot be restored any more.
    var damagedEarlier: Int {
        var last: [String: UUID] = [:]
        for entry in entries { last["\(entry.key) \(entry.bookmark ?? 0)"] = entry.version }
        return entries.filter { !whole($0) && last["\($0.key) \($0.bookmark ?? 0)"] != $0.version }.count
    }

    /// Reads back what this Mac has not yet seen in full or that looks different since, and some of the rest, carrying on where
    /// the last run stopped. So a drive that spoils files is noticed while the chats are still on this Mac.
    mutating func recheck(bytes: Int = 1024 * 1024 * 1024, count: Int = 4000) async throws {
        var parts: [String: Part] = [:]
        for entry in entries { for part in entry.parts where !lost.contains(part.name) { parts[part.name] = part } }
        let key = Self.key("checked", folder.url)
        let names = parts.keys.sorted(), last = try await db.get(key) ?? ""
        let new = names.filter { seen[$0] != listing[$0] || proved[$0] == nil }, done = Set(new)
        let order = (names.filter { $0 > last } + names.filter { $0 <= last }).filter { !done.contains($0) }
        var left = bytes, at = last, good: [String] = []
        for (index, name) in (new + order.prefix(count)).enumerated() {
            guard let part = parts[name] else { continue }
            if index >= new.count { guard left > 0 else { break }; left -= max(part.bytes, 4096); at = name }
            try checkLoad()
            do {
                _ = try part.load(from: folder, fresh: true)
                good.append(name)
            } catch ArchiveError.corrupt { try await spoil([name]) }
            if good.count >= 100 { try await saw(good); good = [] }
        }
        try await saw(good)
        try await db.set(key, at)
    }

    /// Remembers what these files look like now that they were read in full.
    private mutating func saw(_ names: [String]) async throws {
        for name in names {
            guard let mark = listing[name] ?? folder.mark(name) else { continue }
            if !name.hasSuffix(".manifest") {
                let now = Date()
                proved[name] = now
                try await db.run("INSERT OR REPLACE INTO backup_proved VALUES (?,?,?)", [.text(folder.url.path), .text(name), .real(now.timeIntervalSince1970)])
            }
            guard seen[name] != mark else { continue }
            seen[name] = mark
            try await db.run("INSERT OR REPLACE INTO backup_seen VALUES (?,?,?)", [.text(folder.url.path), .text(name), .text(mark)])
        }
    }

    private func cache(_ name: String, _ number: Int, _ data: Data) async throws {
        try await db.run("INSERT OR REPLACE INTO backup_manifest VALUES (?,?,?,?)",
                         [.text(folder.url.path), .int(Int64(number)), .text(name), .blob(data)])
    }

    /// `read`: its pieces were written or read back just now.
    mutating func add(_ entry: Entry, read: Bool = true) async throws {
        pending.append(entry)
        if !read { unread.insert(entry.version) }
        if pending.count >= 32 { try await flush() }
    }

    mutating func flush() async throws {
        guard !pending.isEmpty else { return }
        let data = try JSONEncoder().encode(pending)
        let name = try Self.name(sequence + 1, digest(data), ".manifest")
        try publish(data, to: name, in: folder)
        try folder.check()
        sequence += 1
        try await cache(name, sequence, data)
        for entry in pending { place[entry.version] = sequence }
        try await saw([name] + pending.filter { !unread.contains($0.version) }.flatMap { $0.parts.map(\.name) })
        entries += pending
        pending.removeAll()
    }

    /// Notes how the run ended. Returns how many lists are newly known to be missing.
    mutating func finish(complete: Bool) async throws -> Int {
        try await flush()
        if sequence > 0, finished?.last != sequence || finished?.complete != complete || !accounted || doubt >= sequence {
            let run = Finished(last: sequence, complete: complete, at: Date(), attempt: (finished?.attempt ?? 0) + 1, known: missing), data = try JSONEncoder().encode(run)
            try publish(data, to: Self.name(sequence, digest(data), ".run"), in: folder)
            finished = run
            doubt = 0
        }
        try folder.check()
        let key = Self.key("missing", folder.url)
        let known = try await db.get(key).flatMap { try? JSONDecoder().decode([ClosedRange<Int>].self, from: Data($0.utf8)) } ?? []
        let new = missing.filter { gap in !known.contains { $0.lowerBound <= gap.lowerBound && $0.upperBound >= gap.upperBound } }
        if !new.isEmpty { try await db.set(key, String(decoding: JSONEncoder().encode(missing), as: UTF8.self)) }
        return Self.count(new)
    }
}

/// The messages of one table between two bookmarks, in every version that was saved.
struct MessageRange {
    let end: Int64
    var versions: [Entry] = []
    static func of(_ entries: [Entry]) -> [MessageRange] {
        Dictionary(grouping: entries, by: { $0.bookmark ?? 0 }).map { MessageRange(end: $0.key, versions: $0.value) }.sorted { $0.end < $1.end }
    }
}

extension Entry {
    func matches(_ id: String, source: String) -> Bool {
        let leaf = (path as NSString).lastPathComponent
        let stem = (leaf as NSString).deletingPathExtension
        return [key, path, source + "/" + path, leaf, stem, version.uuidString].contains(id)
            || (UUID(uuidString: id) != nil && id.lowercased() == key)
    }

    func restore(from source: OpenFolder, to folder: URL) throws -> URL {
        let name = (path as NSString).lastPathComponent
        guard component(name), !parts.isEmpty else { throw ArchiveError.unsafePath }
        try directory(folder, create: true, exclusive: true)
        try publish(name, in: OpenFolder(folder), direct: true) { handle in
            var check = SHA256()
            var length: Int64 = 0
            for part in parts {
                let raw = try part.load(from: source)
                try handle.write(contentsOf: raw)
                length += Int64(raw.count)
                check.update(data: raw)
            }
            guard length == bytes, hex(check.finalize()) == hash else { throw ArchiveError.corrupt }
            return hash
        }
        return folder.appending(path: name)
    }
}
