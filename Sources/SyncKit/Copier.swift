import Foundation
import HelperCore

/// Remembers what was checked, so an ordinary sync only touches chats that changed.
struct SyncLedger: Sendable {
    let db: Database; let library: String
    /// `source` is the stamp of the live file when it was copied. `name` is where it went.
    struct Entry: Sendable { var source: String; var name: String; var dest: FileRecord }
    /// Names are compared by their bytes. Swift calls two spellings of an accent equal, and a drive may not.
    static func key(_ rel: String) -> Data { Data(rel.utf8) }
    static func prepare(_ db: Database) async throws {
        try await db.run("CREATE TABLE IF NOT EXISTS sync_copy(library TEXT NOT NULL, mac TEXT NOT NULL, store TEXT NOT NULL, rel TEXT NOT NULL, source TEXT NOT NULL, name TEXT NOT NULL, dest TEXT NOT NULL, sha TEXT NOT NULL, at INTEGER NOT NULL, PRIMARY KEY(library, mac, store, rel)) WITHOUT ROWID")
        try await db.run("CREATE TABLE IF NOT EXISTS sync_snapshot(peer TEXT PRIMARY KEY, at REAL NOT NULL, json TEXT NOT NULL)")
        try await db.run("UPDATE sync_snapshot SET json=json_remove(json,'$.blocked') WHERE json_valid(json) AND json_type(json,'$.blocked') IS NOT NULL")   // kept by an older version
        try await db.run("CREATE TABLE IF NOT EXISTS sync_name(id TEXT PRIMARY KEY, name TEXT NOT NULL, at REAL NOT NULL)")
    }
    func all(_ mac: String, _ store: String) async throws -> [Data: Entry] {
        var o: [Data: Entry] = [:]
        for r in try await db.run("SELECT * FROM sync_copy WHERE library=? AND mac=? AND store=?", [.text(library), .text(mac), .text(store)]) {
            guard let rel = r["rel"]?.string, let name = r["name"]?.string, let from = r["source"]?.string else { continue }
            o[Self.key(rel)] = .init(source: from, name: name, dest: .init(stamp: r["dest"]?.string ?? "", sha: r["sha"]?.string ?? "", at: r["at"]?.int ?? 0))
        }
        return o
    }
    func save(_ mac: String, _ store: String, _ f: FileMeta, _ d: FileRecord) async throws {
        try await db.run("INSERT OR REPLACE INTO sync_copy VALUES(?,?,?,?,?,?,?,?,?)", [.text(library), .text(mac), .text(store), .text(f.rel), .text(f.stamp), .text(f.name), .text(d.stamp), .text(d.sha), .int(d.at)])
    }
    /// Once a day the library's own copies are looked at too, in case one has gone or changed there.
    func dueForFullLook(_ mac: String, _ store: String) async throws -> Bool {
        guard let last = try await db.get(key(mac, store)).flatMap(Double.init) else { return false }; return !(0..<86400).contains(Date().timeIntervalSince1970 - last)
    }
    /// Noted only when all of it went well, so what could not be repaired is looked at again the next time.
    func looked(_ mac: String, _ store: String) async throws {
        if let last = try await db.get(key(mac, store)).flatMap(Double.init), (0..<86400).contains(Date().timeIntervalSince1970 - last) { return }; try await db.set(key(mac, store), String(Date().timeIntervalSince1970))
    }
    private func key(_ mac: String, _ store: String) -> String { "sync.looked.\(library).\(mac).\(store)" }
}

/// `folder` is the folder in the library, claimed for this Mac alone. `mac` is the Mac the chats are from.
struct Copier: Sendable {
    let library: Library; let ledger: SyncLedger; let mac: String; let folder: String; let force: Bool
    /// Asked again during a copy: nil to go on, or why it must stop, because the Mac was removed or copying was turned off.
    var stop: @Sendable () async -> String? = { nil }
    /// The same, asked every `watch` seconds while bytes are on their way. Only a known no ends them here. No answer is not one, and nothing is put in place before `stop` was asked.
    var peek: @Sendable () async -> String? = { nil }
    var watch = 1.0, pauses = [2.0, 10.0]                  // pauses: seconds before a large chat is gone on with after the connection broke
    var parts = "test"                                     // whose broken fetches these are, see Library.part
    var later = Later()
    typealias Say = @Sendable (String) -> Void

    // MARK: this Mac's own chats
    func copyOwn(_ store: ChatStore, home: String, say: Say) async -> Tally {
        var t = Tally()
        do {
            let path = store.path.hasPrefix("~/") ? home + store.path.dropFirst(1) : store.path
            // Every look at a drive is made from a thread that can be left behind, as one that hangs would otherwise hold up everything.
            let real = try await blocking(limit: 60) { () -> String? in
                let away = SyncProblem("\(store.id) is on a drive that is not connected."); var info = stat()
                guard let there = try FileCopy.look(URL(fileURLWithPath: path)) else { if Library.leadsAway(path) { throw away }; return nil }
                let real = Library.real(path)
                guard stat(real, &info) == 0 else { throw there.regular || errno != ENOENT ? SyncProblem("Could not read \(store.id).") : away }
                try Self.checkPlace(real, store); return real
            }
            guard let real else { return t }; let source = URL(fileURLWithPath: real)
            // The owner already keeps this store on the library drive: note where, rather than store it twice.
            if library.holds(source) { try await blocking(limit: 60) { try note(store, at: source) }; return t }
            let drive = Library.device(real)
            let found = try await blocking { try Self.list(source, store.id) }; t.add(found.tally)
            let seen = try await ledger.all(folder, store.id)
            let (todo, idle) = try await changed(found.files, store.id, seen); t.left.add(idle)
            guard !todo.isEmpty else { if t.failed == 0 { try await ledger.looked(folder, store.id) }; return t }
            let need = Self.need(todo, seen); if need > 0 { try await blocking(limit: 60) { [library] in try library.checkRoom(for: need) } }
            t.add(await merge(todo, store.id, seen, say: say) { source.appending(path: $0.rel) })
            // A chat that went away was deleted. All of them at once is a drive that did.
            if try await blocking(limit: 60, { Library.device(real) }) != drive { throw SyncProblem("\(store.id) is on a drive that was disconnected during the copy.") }
            if t.failed == 0 { try await ledger.looked(folder, store.id) }
        } catch { t.fail(error) }
        return t
    }
    /// What may have to be written. A full check reads everything, but only what changed needs room.
    static func need(_ todo: [FileMeta], _ seen: [Data: SyncLedger.Entry]) -> Int64 { todo.reduce(0) { $0 + (seen[SyncLedger.key($1.rel)]?.source == $1.stamp ? 0 : $1.size) } }
    /// A chat folder that a link leads into a folder for logins is not a chat folder.
    static func checkPlace(_ real: String, _ store: ChatStore) throws {
        if real.parts.contains(where: FileCopy.isShut) { throw SyncProblem("\(store.id) is inside a folder for logins, so it was not copied.") }
    }
    /// A folder that cannot be read is a problem to report, never a shorter list. The rest is still copied.
    static func list(_ root: URL, _ store: String = "") throws -> (files: [FileMeta], tally: Tally) {
        var o: [FileMeta] = [], t = Tally()
        func walk(_ dir: String) throws {
            for n in try FileManager.default.contentsOfDirectory(atPath: root.path + "/" + dir) {
                let rel = dir.isEmpty ? n : dir + "/" + n; var s = stat()
                if lstat(root.path + "/" + rel, &s) != 0 { if errno != ENOENT { t.fail(SyncProblem("Could not read \(Text.safe(n)).")) }; continue }
                switch s.st_mode & S_IFMT {
                case S_IFDIR where FileCopy.isShut(n): t.left.logins += 1                  // not even listed
                case S_IFDIR: do { try walk(rel) } catch { if (try? FileCopy.look(root.appending(path: rel))) != nil { t.fail(SyncProblem("Could not read the folder \(Text.safe(n)). Its chats were not copied.")) } }
                case S_IFLNK: t.left.links += 1
                case S_IFREG: let x = FileCopy.Seen(s); if usable(rel, &t.left, store) { o.append(.init(rel: rel, size: x.size, mtime: x.mtime, stamp: x.stamp)) }
                default: break
                }
            }
        }
        try walk(""); return (o, t)
    }
    /// A listing is one name per line, so names with line breaks or tabs cannot be carried. No tool here makes such names.
    /// Antigravity keeps pictures and web pages beside its transcripts, and Gemini CLI logs, tool output and checkpoints beside its chats.
    /// Only those are chats. The rules are PeerScripts.kept, which the gate on the other Mac keeps to as well.
    static func usable(_ rel: String, _ left: inout Left, _ store: String = "") -> Bool {
        switch PeerScripts.kept(rel, store: store) { case nil: return true; case .notChat?: break; case .name?: left.names += 1; case .database?: left.databases += 1; case .login?: left.logins += 1; case .ours?: break }
        return false
    }
    static func lines(_ s: String) -> [String] { s.utf8.split(separator: 10).map { String(decoding: $0, as: UTF8.self) } }      // by bytes: "\r\n" is one character to Swift
    /// The list is that Mac's word. A size or a count nobody can have is not added up: a sum that is too large would end the helper.
    private static let largest: Int64 = 1 << 40
    private static func count(_ s: Substring) -> Int { min(max(Int(s) ?? 0, 0), 1_000_000) }
    static func fields(_ line: String, _ most: Int) -> [String] { line.utf8.split(separator: 9, maxSplits: most - 1).map { String(decoding: $0, as: UTF8.self) } }

    // MARK: another Mac's chats, carried by this Mac over ssh
    static let listScript = PeerScripts.list
    static let hashScript = PeerScripts.hash
    func relay(_ store: ChatStore, from host: String, over link: PeerTransport, say: Say) async -> Tally {
        var t = Tally(); let fm = FileManager.default
        do {
            if let why = await stop() { throw SyncProblem(why) }
            guard !library.onInternalDisk else { throw SyncProblem("The chat library is on this Mac's own disk, so other Macs' chats are not copied to it. Choose a network drive or SSD.") }
            let (r, no) = await watched { await link.run(host, PeerScripts.listing(store.path), input: nil, timeout: 180) }
            if let no { throw SyncProblem(no) }
            var lines = Self.lines(r.out)
            if lines == ["NONE"], r.ok { return t }
            if lines == ["AWAY"], r.ok { throw SyncProblem("\(store.id) there is on a drive that is not connected.") }
            // Without a last word the list was cut short, and acting on half a list would look like success.
            guard r.ok, let end = lines.popLast(), end == "END" || end == "PART", let first = lines.first, first.hasPrefix("ROOT\t") else { throw SyncProblem("Could not list \(store.id) there. None of it was copied.") }
            if end == "PART" { t.fail(SyncProblem("Some of \(store.id) on \(mac) could not be read, so not all of it was copied.")) }
            let root = String(first.dropFirst(5)); var list: [FileMeta] = [], names = Set<Data>(), bad = 0; try Self.checkPlace(root, store)
            for l in lines.dropFirst() {
                if l.hasPrefix("LINKS\t") { t.left.links += Self.count(l.dropFirst(6)); continue }
                if l.hasPrefix("SHUT\t") { t.left.logins += Self.count(l.dropFirst(5)); continue }
                let p = Self.fields(l, 5), rel = p.count == 5 ? String(decoding: p[4].utf8.dropFirst(2), as: UTF8.self) : ""
                guard p.count == 5, p[4].utf8.starts(with: "./".utf8), let n = Int64(p[0]), (0...Self.largest).contains(n), let m = Double(p[1]), names.insert(SyncLedger.key(rel)).inserted else { bad += 1; continue }
                if Self.usable(rel, &t.left, store.id) { list.append(.init(rel: rel, size: n, mtime: Int64(exactly: m.rounded(.down)) ?? 0, stamp: p[0..<4].joined(separator: " "))) }
            }
            if bad > 0 { t.fail(SyncProblem("Part of the list of \(store.id) on \(mac) could not be read, so not all of it was copied.")) }
            let seen = try await ledger.all(folder, store.id)
            var (todo, idle) = try await changed(list, store.id, seen, fetched: true); t.left.add(idle)
            if force { let same = try await alike(todo, store.id, seen, root, host, link); t.checked += same.count; todo.removeAll { same.contains(SyncLedger.key($0.rel)) } }
            guard !todo.isEmpty else { if t.failed == 0 { try await ledger.looked(folder, store.id) }; return t }
            let large = todo.filter { $0.size >= Self.largeBytes }, small = todo.filter { $0.size < Self.largeBytes }
            let need = todo.reduce(0) { $0 + $1.size } - (await alreadyThere(large, store.id, root)); try await blocking(limit: 60) { [library] in try library.checkRoom(for: need) }
            var stage: URL?; let near = fm.temporaryDirectory.appending(path: "agenthelper-\(UUID().uuidString)")
            defer { if let stage { try? fm.removeItem(at: stage) }; try? fm.removeItem(at: near) }       // our own temp copies only
            var done = 0, slow = 0
            for batch in Self.batches(small) {
                guard !Task.isCancelled else { throw SyncProblem("\(mac) was removed from the list, so its copy was stopped.") }
                let size = batch.reduce(0) { $0 + $1.size }
                if let why = await stop() { throw SyncProblem(why) }
                try await blocking(limit: 60) { [library] in try library.stillFits(size) }
                // rsync writes one file at a time, which crawls on a network drive. A small batch passes through this
                // Mac's own disk (200 MB at most, removed straight after) and is then written several at once.
                let viaHere = size <= Self.batchBytes && (Library.fileSystem(fm.temporaryDirectory.path)?.free ?? 0) > 3_000_000_000 + size
                if !viaHere, stage == nil { stage = try await blocking(limit: 60) { [library] in try library.stage() } }
                let dir = (viaHere ? near : stage ?? near).appending(path: "\(done)")
                if viaHere { try fm.createDirectory(at: dir, withIntermediateDirectories: true) } else {
                    try await blocking(limit: 60) { [library] in try library.space.reserve(size, for: dir.path); try FileCopy.makeFolder(dir, on: library.device) }
                }
                defer { try? fm.removeItem(at: dir); if !viaHere { library.space.release(size, for: dir.path) } }
                say("\(store.id) from \(mac): \(done) of \(todo.count) files")
                let (f, no) = await watched { await link.fetch(host, folder: root, files: batch.map(\.rel), into: dir, timeout: 120 + Double(size) / 1e6) }
                if let no { throw SyncProblem(no) }
                // rsync 23 and 24 mean some files went away meanwhile. What did arrive is still checked below, each by itself. One shorter than
                // it was listed did not arrive: it was cut off, or written again meanwhile, and the next list will say what it is now.
                let arrived = try await blocking(limit: 60) { batch.compactMap { b -> FileMeta? in (try? FileCopy.look(dir.appending(path: b.rel))).flatMap { $0 }.flatMap { guard $0.regular, $0.size >= b.size else { return nil }; var a = b; a.size = $0.size; return a } } }
                slow = f.timedOut ? slow + 1 : 0
                if arrived.isEmpty {
                    // One file that cannot be read, or is too large for this connection, must not hold up all the others.
                    let there = slow < 2 ? await link.run(host, PeerScripts.alive, input: nil, timeout: 10).ok : false
                    if !there { throw SyncProblem(f.timedOut ? "The copy from \(mac) was too slow and was stopped. It will carry on next time." : "The copy from \(mac) stopped. \(Text.safe(f.err, max: 120))") }
                }
                if arrived.count < batch.count { t.failed += batch.count - arrived.count; t.problems.append("\(batch.count - arrived.count) files on \(mac) could not be fetched in full. They will be tried again.") }
                if arrived.isEmpty { done += batch.count; continue }
                let good = try await hashes(arrived, root, host, link)
                let checked = try await blocking(limit: 900 + Double(size) / 2e5) { [library] in _ = library.lock
                    return arrived.filter { a in good[SyncLedger.key(a.rel)].map { g in (try? FileCopy.hash(dir.appending(path: a.rel), a.size)) == g } ?? false } }
                if checked.count < arrived.count { t.failed += arrived.count - checked.count; t.problems.append("\(arrived.count - checked.count) files from \(mac) did not match after copying. They were not kept and will be tried again.") }
                // The stamp is the listed one: if the file grew since, the next sync sees a difference and fetches it again.
                t.add(await merge(checked, store.id, seen, staged: !viaHere, expect: good, say: { _ in }) { dir.appending(path: $0.rel) })
                done += batch.count
            }
            // After the small ones, so that one that takes long holds up none of them.
            for f in large.sorted(by: { $0.mtime > $1.mtime }) {
                guard !Task.isCancelled else { throw SyncProblem("\(mac) was removed from the list, so its copy was stopped.") }
                say("\(store.id) from \(mac): \(done) of \(todo.count) files")
                done += 1; if !force, later.isTooSoon(laterID(f, store.id)) { t.left.waiting += 1; continue }
                t.add(try await relayLarge(f, store.id, seen, root, host, link))
            }
            if t.failed == 0 { try await ledger.looked(folder, store.id) }
        } catch { t.fail(error) }
        return t
    }
    /// What the other Mac says each file holds, up to the length given. An answer that was cut short proves nothing.
    func hashes(_ files: [FileMeta], _ root: String, _ host: String, _ link: PeerTransport) async throws -> [Data: String] {
        let input = PeerScripts.hashInput(files.map { ($0.size, $0.rel) }), size = files.reduce(0) { $0 + $1.size }
        let (h, no) = await watched { await link.run(host, PeerScripts.hashing(root), input: input, timeout: 120 + Double(size) / 5e6) }
        if let no { throw SyncProblem(no) }
        guard h.ok else { throw SyncProblem("\(mac) stopped answering while its chats were checked. The rest was not copied and will be tried again.") }
        var o: [Data: String] = [:]
        for l in Self.lines(h.out) { let p = Self.fields(l, 2); if p.count == 2, p[0].utf8.count == 64 { o[SyncLedger.key(p[1])] = p[0] } }
        return o
    }
    /// The full check: which library copies hold just what the other Mac has now, both read afresh. Only the others are fetched.
    private func alike(_ files: [FileMeta], _ store: String, _ seen: [Data: SyncLedger.Entry], _ root: String, _ host: String, _ link: PeerTransport) async throws -> Set<Data> {
        let place = library.place(folder, store), lib = library; var o = Set<Data>()
        let have = try await blocking { _ = lib.lock; return files.filter { f in
            guard let d = (try? FileCopy.look(place.appending(path: f.name))) ?? nil, d.regular else { return false }
            return d.size == f.size || d.size > f.size && f.rel.hasSuffix(".jsonl")
        } }
        for b in Self.batches(have, count: 2000, bytes: 4_000_000_000) {
            if let why = await stop() { throw SyncProblem(why) }
            let theirs = try await hashes(b, root, host, link), size = b.reduce(0) { $0 + $1.size }, now = Int64(Date().timeIntervalSince1970)
            let same = try await blocking(limit: 900 + Double(size) / 2e5) { _ = lib.lock; return try b.compactMap { f -> (FileMeta, FileRecord)? in
                let u = place.appending(path: f.name); guard let g = theirs[SyncLedger.key(f.rel)], let d = try FileCopy.look(u) else { return nil }
                let r = try FileCopy.read(u, d.size, mark: f.size, fresh: true); guard r.mark == g, try FileCopy.look(u)?.stamp == d.stamp else { return nil }
                return (f, .init(stamp: d.stamp, sha: r.sha, at: seen[SyncLedger.key(f.rel)]?.dest.at ?? now))
            } }
            for (f, r) in same { try await ledger.save(folder, store, f, r); o.insert(SyncLedger.key(f.rel)) }
        }
        return o
    }
    static let batchBytes: Int64 = 200_000_000
    static func batches(_ files: [FileMeta], count: Int = 400, bytes: Int64 = batchBytes) -> [[FileMeta]] {
        var o: [[FileMeta]] = [], b: [FileMeta] = [], n: Int64 = 0, names = Set<String>()
        // Two names that this Mac's disk takes for one go in different batches.
        for f in files.sorted(by: { $0.mtime > $1.mtime }) { if !b.isEmpty, b.count >= count || n + f.size > bytes || names.contains(fold(f.rel)) { o.append(b); b = []; n = 0; names = [] }; b.append(f); n += f.size; names.insert(fold(f.rel)) }
        if !b.isEmpty { o.append(b) }; return o
    }

    // MARK: shared
    /// Ordinary sync trusts the ledger. One a day also looks at every library copy and re-checks any that is not as left. A forced one reads everything.
    /// `fetched`: one that is written again each time and had its copy within the hour is not even fetched.
    private func changed(_ list: [FileMeta], _ store: String, _ seen: [Data: SyncLedger.Entry], fetched: Bool = false) async throws -> ([FileMeta], Left) {
        let place = library.place(folder, store), now = Int64(Date().timeIntervalSince1970), force = force
        let look = try await ledger.dueForFullLook(folder, store) || force, lib = library
        return try await blocking { _ = lib.lock
            var left = Left()
            let todo = Self.named(list, seen).filter { f in
                guard let e = seen[SyncLedger.key(f.rel)] else { return true }
                if e.source != f.stamp {
                    guard fetched, !force, !f.rel.hasSuffix(".jsonl"), !e.dest.stamp.isEmpty, (0..<3600).contains(now - e.dest.at) else { return true }
                    left.waiting += 1; return false
                }
                if e.dest.stamp.isEmpty { left.databases += 1; return false }        // looked inside before, and not copied
                return force || look && (try? FileCopy.look(place.appending(path: f.name)))??.stamp != e.dest.stamp
            }
            return (todo.sorted { $0.mtime > $1.mtime }, left)          // newest chats first, in case the drive goes away halfway
        }
    }
    /// How a drive that ignores case and accents' spelling sees a name.
    static func fold(_ s: String) -> String { s.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping }
    /// Gives each file its place. Where two names would be one on the drive, the later one gets a name of its own, the same each time.
    static func named(_ list: [FileMeta], _ seen: [Data: SyncLedger.Entry]) -> [FileMeta] {
        // Every place given before is taken, and every one given now, also the made-up ones.
        var taken = Set(seen.values.map { fold($0.name) })
        return list.sorted { $0.rel.utf8.lexicographicallyPrecedes($1.rel.utf8) }.map { f in
            var f = f, n = 1; if let e = seen[SyncLedger.key(f.rel)] { f.name = e.name; return f }
            f.name = f.rel; while !taken.insert(fold(f.name)).inserted { f.name = f.rel + ".same-name-" + FileCopy.short(f.rel) + (n > 1 ? "-\(n)" : ""); n += 1 }
            return f
        }
    }
    func merge(_ files: [FileMeta], _ store: String, _ seen: [Data: SyncLedger.Entry], staged: Bool = false, expect: [Data: String]? = nil, say: Say, source: @escaping @Sendable (FileMeta) -> URL) async -> Tally {
        var t = Tally(), done = 0; if let why = await stop() { t.fail(SyncProblem(why)); return t }
        let place = library.place(folder, store), mac = mac, library = library, force = force; var work: URL?
        if !staged { do { work = try await blocking(limit: 60) { try library.stage() } } catch { t.fail(error); return t } }
        let ours = work, leaving = Leaving(), halt = Halt(), eye = watcher(halt); defer { eye.cancel() }
        func clear() async { t.conflicts += (try? await blocking(limit: 60) { leaving.clear() }) ?? 0 }
        await withTaskGroup(of: (FileMeta, Swift.Result<FileCopy.Result, Error>).self) { g in
            var it = files.makeIterator()
            func next() { guard let f = it.next() else { return }
                g.addTask { do { return (f, .success(try await blocking(limit: 900 + Double(f.size) / 2e5) {
                    try library.stillThere()
                    let dest = place.appending(path: f.name)
                    if staged { try FileCopy.makeFolder(dest.deletingLastPathComponent(), on: library.device) }
                    return try FileCopy.put(source(f), f, to: dest, record: seen[SyncLedger.key(f.rel)]?.dest, mac: mac, device: library.device, staged: staged, force: force, expect: expect.map { $0[SyncLedger.key(f.rel)] ?? "" }, space: library.space, work: ours, leaving: leaving, halt: halt)
                })) } catch { return (f, .failure(error)) } } }
            for _ in 0..<16 { next() }
            while let (f, r) = await g.next() {
                next(); done += 1; if let why = await stop() { t.fail(SyncProblem(why)); halt.set(why); g.cancelAll(); it = [FileMeta]().makeIterator() }
                if done % 100 == 0 { say("\(store): \(done) of \(files.count) files") }
                do {
                    var rec: FileRecord
                    switch try r.get() {
                    case .same(let d), .kept(let d): rec = d; if force { t.checked += 1 }
                    case .copied(let d, let c): rec = d; if force { t.checked += 1 }; t.files += 1; t.bytes += f.size; if c { t.conflicts += 1 }; if leaving.isMany { await clear() }
                    case .database: t.left.databases += 1; rec = .init(stamp: "", sha: "", at: 0)
                    case .waits: t.left.waiting += 1; continue
                    case .gone: continue
                    }
                    try await ledger.save(folder, store, f, rec)
                } catch { t.fail(error); let e = String(describing: error); if error is Stopped || e.contains("No space") || e.contains("Device not configured") { g.cancelAll(); it = [FileMeta]().makeIterator() } }
            }
        }
        await clear()
        if let ours { _ = await within(60) { library.clear(ours) } }
        return t
    }
    private func note(_ store: ChatStore, at source: URL) throws {
        let u = library.folder.appending(path: folder).appending(path: store.id + ".location.json")
        let d = try JSONSerialization.data(withJSONObject: ["path_from_root": String(source.path.dropFirst(library.root.path.count + 1))], options: [.sortedKeys, .withoutEscapingSlashes])
        try FileCopy.makeFolder(u.deletingLastPathComponent(), on: library.device)
        if try FileCopy.look(u) != nil {
            if (try? Data(contentsOf: u)) == d { return }
            try FileCopy.move(u, toNew: FileCopy.beside(u, "previous", Date()))         // what an earlier note said is kept
        }
        try d.write(to: u, options: .withoutOverwriting)
    }
}
