import Foundation
import HelperCore

/// Keeping on this Mac, backing that up to a place, moving, clearing and putting back.
extension CopiesEngine: KeptHistoryService {
    /// This Mac's own folder for saved chats. It is not in iCloud, and Time Machine takes it along like everything else.
    static func here(_ base: URL) -> StorageRoot { StorageRoot(id: HistoryPlan.here, title: "This Mac", kind: .local, driveID: nil, path: base.appending(path: "SavedHistory").path) }
    /// The places as this part sees them: the list the owner made, and this Mac's own folder.
    func conf() async -> Config { var c = await context.config.value; c.roots.removeAll { $0.id == HistoryPlan.here }; c.roots.append(Self.here(base)); return c }
    func makeHere() throws { try directory(base.appending(path: "SavedHistory"), create: true) }

    // MARK: Which place, and when it changes
    static let request = "history.move.to"
    public func wantsMove(to place: String?) async throws { try await context.db.set(Self.request, place ?? "") }
    /// Keeping on this Mac begins at once, and the drive that was in use becomes its back-up, with everything it holds. Only when a move was asked for does everything come here first.
    /// The other way round, everything kept here goes to the drive first, as with any change of folder.
    func turn(_ plan: HistoryPlan) async throws -> CopyState {
        var s = await state(), b = await state(Self.second); let names = (b.names ?? [:]).merging(s.names ?? [:]) { _, a in a }; s.names = names
        guard plan.keepsHere, let a = s.active, a != HistoryPlan.here, try await context.db.get(Self.request) != HistoryPlan.here else { return s }
        if b.active == nil { b = s; b.move = nil; b.wait = nil }; b.names = names; try await save(b, Self.second)
        // The drive's last check and space belong to it alone.
        s.lastChecked = nil; s.free = nil
        s.active = HistoryPlan.here; s.move = nil; s.moveDone = 0; s.moveOf = 0; s.wait = nil; s.problems = []; s.connected = nil; s.calm = nil; try await ledger.forgetSeen(); try await save(s); return s
    }
    /// The back-up: what was kept here, once more on the drive.
    /// Return this attempt's result for the job record. A skipped phase has no result.
    @discardableResult
    func backUp(_: HistoryPlan, _ main: CopyState, _ why: String, _ all: Bool, _ c: Config, _ tell: @escaping @Sendable (String) -> Void) async throws -> CopyState? {
        guard main.active == HistoryPlan.here, !flag.isSet, all || why == "asked" else { return nil }
        // A smaller level or switching saving off during the first pass takes effect here too.
        over.isSet = false
        let (current, _) = await choices(); whole = current
        guard let place = current.backup, let raw = c.roots.first(where: { $0.id == HistoryPlan.here }),
              let here = try await run(current, nil, why, c, tell).placed(raw) else { return nil }
        var p = current; p.place = place; p.backup = nil
        var following = run(p, nil, why, c, tell); following.over = over
        let job = following, from = CopyDrive(here, mac: name(main, here.id, c), config: c)
        var s = try await secondState()
        s.names = (s.names ?? [:]).merging(main.names ?? [:]) { a, _ in a }
        let began = now(); s.lastStarted = began
        let before = s
        // The drive may take a while to answer, even if no files need sending.
        job.tell(CopyProgress(step: "Saving to the drive", startedAt: began))
        if !flag.isSet, !over.isSet {
            s = await Task.detached(priority: .utility) { var s = before
                do { try await job.follow(from: from, &s) } catch { s.problems.append(CopyProblem("copy", "Saving stopped. Earlier versions are kept. Check the drive.", fix: "MacAgentHelper backup")) }; return s }.value
        }
        if before.active != s.active || name(before, s.active, c) != name(s, s.active, c) {
            s.lastChecked = nil
        }
        let interrupted = flag.isSet || over.isSet
        if interrupted, s.wait == nil, s.problems.isEmpty {
            s.problems.append(CopyProblem("interrupted", "The second copy stopped before its check finished.", fix: "MacAgentHelper backup"))
        }
        s.failed = interrupted || s.wait != nil || !s.problems.isEmpty || s.uncopied > 0 || s.connected != true
        if !s.failed { s.lastChecked = now() }
        try await save(s, Self.second)
        return s
    }

    private func secondState() async throws -> CopyState {
        guard let text = try await context.db.get(Self.second) else { return CopyState() }
        return try CopyCode.read.decode(CopyState.self, from: Data(text.utf8))
    }

    func backup(_ plan: HistoryPlan, _ c: Config) async -> BackupState? {
        guard let place = plan.backup else { return nil }
        var o = BackupState()
        guard let s = try? await secondState() else {
            o.problems = [CopyProblem("state", "The second copy’s status could not be read. Check the backup history.", fix: "MacAgentHelper history")]
            return o
        }
        let id = s.active ?? place, mac = name(s, id, c)
        if let r = c.roots.first(where: { $0.id == id }) { let d = CopyDrive(r, mac: mac, config: c); o.place = CopyPlace(id: r.id, title: Text.safe(r.title, max: 40), kind: r.kind.rawValue, path: d.folder.url.path, connected: s.connected, freeBytes: s.free, keepFreeBytes: d.floor) }
        o.lastChecked = s.lastChecked; o.behind = s.uncopied; o.waitingFor = s.wait; o.problems = s.problems
        o.counts.uncopied = s.uncopied
        if o.behind > 0, o.waitingFor == nil, o.problems.isEmpty {
            let left = o.behind == 1 ? "1 file still needs" : "\(o.behind) files still need"
            o.problems.append(CopyProblem("behind", "\(left) a second copy.", fix: "MacAgentHelper backup"))
        }
        let totals = await KeptTotals.read(context.db, id, mac)
        if let chats = totals.chats { o.chats = Int(chats) }
        if let items = totals.items { o.counts.items = Int(items) }
        if let versions = totals.versions { o.counts.versions = Int(versions) }
        if let bytes = totals.bytes { o.counts.bytes = bytes }
        if !totals.complete {
            o.problems.append(CopyProblem("counts", String(localized: "Helper.hist.counts", defaultValue: "Some saved chat counts could not be checked. Figures may be missing or out of date."), fix: "MacAgentHelper history"))
        }
        if let m = s.move, id != place { o.move = CopyMove(id: m, from: id, to: place, done: s.moveDone, of: s.moveOf, message: s.moveText) }; return o
    }

    // MARK: Places that cannot be one
    /// A place inside what is saved already would save itself, and this Mac's own folder is not a place for a back-up.
    func refuse(_ r: StorageRoot, _ c: Config) throws {
        let new = CopyDrive.real(URL(fileURLWithPath: r.path)).lowercased(); func bad(_ s: String) -> Failure { Failure(.notMet, s) }
        for o in c.roots { let top = URL(fileURLWithPath: o.path); if o.id == HistoryPlan.here, new.hasPrefix(CopyDrive.real(top).lowercased()) || r.id == o.id { throw bad(KeptWords.placeIsThisMac) }
            for f in ["history", "core", "originals"] where new.hasPrefix(CopyDrive.real(top.appending(path: f)).lowercased()) { throw bad(KeptWords.placeInside) } }
    }
    static func isInCloud(_ path: String) -> Bool { let p = CopyDrive.real(URL(fileURLWithPath: path)); return p.contains("/Library/Mobile Documents/") || p.contains("/Library/CloudStorage/") || (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true }

    // MARK: Before a move
    /// How long is measured, not guessed: small files and a longer one are written there and read back. Only our own test files are made, and they go again.
    public func movePlan(to place: String) async throws -> KeptMovePlan {
        try await ready(); if !isRunning { await follow() }; let (plan, _) = await choices(), c = await conf(), main = await state(), back = await state(Self.second), key = plan.backup != nil && place != HistoryPlan.here ? Self.second : Self.main, s = key == Self.second ? back : main
        // A folder that is not on the list yet can be looked at too. It is put on the list only when it is chosen.
        let new: StorageRoot? = place.hasPrefix("/") ? StorageRoot(id: "new", title: (place as NSString).lastPathComponent, kind: .local, driveID: nil, path: place) : nil
        guard let fromID = s.active ?? (key == Self.second ? plan.backup : plan.place), let from = c.roots.first(where: { $0.id == fromID }), let to = c.roots.first(where: { $0.id == place || $0.path == place }) ?? new else { throw Failure(.notFound, KeptWords.placeUnknown, fix: "MacAgentHelper storage") }
        var o = KeptMovePlan(from: from.path, to: to.path, fromTitle: Text.safe(from.title, max: 40), toTitle: Text.safe(to.title, max: 40)); if place == HistoryPlan.here { try makeHere() }
        if from.id == to.id { o.problem = "same"; return o }; if place != HistoryPlan.here { do { try refuse(to, c) } catch let f as Failure { o.problem = f.message == KeptWords.placeInside ? "inside" : "same"; return o } }
        guard await answers(to, 5), await answers(from, 5) else { o.problem = "away"; return o }
        let job = run(plan, nil, "asked", c, { _ in }), a = try await ledger.known(from, base: base) ?? from, b = try await ledger.known(to, base: base) ?? to, old = CopyDrive(a, mac: name(s, a.id, c), config: c), there = CopyDrive(b, mac: name(s, b.id, c), config: c)
        let sound = try await job.sound(old), have = Set(try await job.sound(there).map(\.id)); for v in sound { if have.contains(v.id) { o.already += 1 } else { o.files += v.pieces.count; o.bytes += v.pieces.reduce(0) { $0 + $1.stored } } }
        var names: [String] = []; for l in CopyRun.trees { let w = try await job.carry(old, to: there, l, "", since: now()).waits(); o.files += w.files; o.bytes += w.bytes; o.already += w.all - w.files; names += try await OriginalsLedger(db: context.db, place: a.id, mac: old.mac, level: l).files().filter { $0.value.left == nil }.keys }
        let root = URL(fileURLWithPath: b.path), source = URL(fileURLWithPath: a.path), files = o.files, bytes = o.bytes, list = names, floor = there.floor, writer = writer; o.free = free(root); o.keepFree = floor
        // On one APFS disk the readable files share their blocks. The small copies are written anew.
        let fresh = sound.filter { !have.contains($0.id) }.flatMap(\.pieces).reduce(0) { $0 + $1.stored }; func isFull(_ need: Int64) -> Bool { o.free.map { $0 - need < floor } == true }
        if isFull(fresh) || isFull(o.bytes) && !MoveProbe.isShared(root, source) { o.problem = "full"; o.others = MoveProbe.others(root, writer); return o }              // nothing is tried out on a drive without room
        let probe = await Task.detached(priority: .utility) { MoveProbe(root, from: source, files: files, bytes: bytes, names: list, writer: writer) }.value
        o.seconds = probe.seconds; o.refused = probe.refused; o.sharesBlocks = probe.shares; o.others = probe.others
        o.problem = probe.seconds == nil ? "away" : o.refused > 0 ? "names" : isFull(probe.shares ? fresh : o.bytes) ? "full" : plan.maxBytes.map { o.bytes > $0 } == true ? "limit" : Self.isInCloud(b.path) ? "cloud" : nil; return o
    }

    // MARK: Clearing
    private func clearing(_ place: String?, _ plan: HistoryPlan, _ c: Config) async throws -> KeptClear {
        let s = await state(), b = await state(Self.second); guard let id = place ?? s.active ?? plan.place, let raw = c.roots.first(where: { $0.id == id }) else { throw Failure(.notFound, KeptWords.placeUnknown, fix: "MacAgentHelper storage") }
        guard await answers(raw, 5) else { throw Failure(.notMet, KeptWords.fill(KeptWords.clearAway, ["place": Text.safe(raw.title, max: 40)])) }
        guard let r = try await ledger.known(raw, base: base) else { throw Failure(.notMet, KeptWords.clearNothing) }; let names = (b.names ?? [:]).merging(s.names ?? [:]) { _, a in a }
        return KeptClear(run: run(plan, nil, "clear", c, { _ in }), drive: CopyDrive(r, mac: names[id] ?? c.macID, config: c), title: Text.safe(raw.title, max: 40))
    }
    private func apart<T: Sendable>(_ f: @escaping @Sendable () async throws -> T) async throws -> T { try await Task.detached(priority: .utility) { try await f() }.value }
    public func clearPlan(_ c: ClearChoice) async throws -> ClearPlan {
        try await ready(); let (plan, _) = await choices(), k = try await clearing(c.place, plan, await conf()); return try await apart { var p = try await k.pick(c).plan; p.unknown = try await k.strangers(); return p }
    }
    /// Everything that is done to files here is done alone: no save runs meanwhile, and one that is asked for waits.
    private func alone<T>(_ f: () async throws -> T) async throws -> T {
        guard removes else { throw Failure(.notMet, KeptWords.clearBusy) }; guard !isRunning, accepted == nil else { throw Failure(.notMet, KeptWords.clearBusy, fix: "MacAgentHelper history") }
        isRunning = true; isRemoving = true; flag.isSet = false; defer { isRunning = false; isRemoving = false; board.progress = nil }; return try await f()
    }
    public func clear(_ c: ClearChoice, mark: String, now isNow: Bool) async throws -> ClearedHistory {
        try await ready(); let (plan, _) = await choices(), conf = await conf()
        return try await alone {
            await settleCleared(conf); let k = try await clearing(c.place, plan, conf)
            let p = try await apart { try await k.pick(c) }; guard p.plan.mark == mark else { throw Failure(.notMet, KeptWords.clearChanged) }; guard !p.things.isEmpty else { throw Failure(.notMet, KeptWords.clearNothing) }
            // The lists of what was saved are in the daily copy of the database too. A repair must not bring back what was cleared. A clear that is refused takes no copy away.
            return try await DatabaseCare.withoutCopies(await context.db.file()) {
            let one = try await apart { try await k.begin(p, now: isNow) }
            // Written down whole. Whatever stops it from here on, it is finished the next time the place is there.
            var s = await state(); s.calm = nil; try await save(s); try? await apart { try await k.go(one) }; return try await KeptLedger(db: context.db).one(one.id)?.0 ?? done(one)
            }
        }
    }
    private func done(_ c: ClearedHistory) -> ClearedHistory { var c = c; c.state = "deleted"; return c }
    public func cleared() async -> [ClearedHistory] { guard (try? await ready()) != nil else { return [] }; return ((try? await KeptLedger(db: context.db).all()) ?? []).map(\.0) }
    private func held(_ id: String) async throws -> ClearedHistory {
        try await ready(); guard let x = try await KeptLedger(db: context.db).one(id)?.0 else { throw Failure(.notFound, KeptWords.clearedUnknown, fix: "MacAgentHelper history cleared") }; return x
    }
    private func finish(_ id: String, _ state: String) async throws -> ClearedHistory {
        let x = try await held(id), (plan, _) = await choices(), conf = await conf(), notes = KeptLedger(db: context.db)
        return try await alone {
            let k = try await clearing(x.place, plan, conf); guard x.state == "held" || x.state == state || x.state == "moving" && state == "restoring" else { throw Failure(.notMet, KeptWords.clearBusy) }
            if x.state != "held", x.state != state { try await apart { try await k.go(x) } }; let y = try await DatabaseCare.withoutCopies(await context.db.file()) { try await notes.set(id, state); let y = try await held(id); try? await apart { try await k.go(y) }; return y }
            guard let left = try await notes.one(id)?.0 else { var z = y; z.state = state == "deleting" ? "deleted" : "restored"; return z }; return left
        }
    }
    public func tidyCleared() async {
        guard !isRunning, accepted == nil else { return }; let all = await cleared(), due = await dueNow(all); guard all.contains(where: { $0.state != "held" || due.contains($0.id) }) else { return }
        let c = await conf(); try? await alone { await settleCleared(c) }
    }
    public func putBack(_ id: String) async throws -> ClearedHistory { try await finish(id, "restoring") }
    public func deleteNow(_ id: String) async throws -> ClearedHistory { try await finish(id, "deleting") }
    private func dueNow(_ all: [ClearedHistory]) async -> Set<String> { (try? await context.db.due("kept.due", Dictionary(all.filter { $0.state == "held" }.map { ($0.id, $0.until) }) { a, _ in a }, now: now())) ?? [] }
    /// Whatever was cut off is finished, and what has lain for 30 days goes. A place that is away is left for later.
    func settleCleared(_ c: Config) async {
        guard removes else { return }; let notes = KeptLedger(db: context.db), (plan, _) = await choices(), all = ((try? await notes.all()) ?? []).map(\.0), due = await dueNow(all); for x in all {
            var x = x; if x.state == "held" { guard due.contains(x.id) else { continue } }; guard !flag.isSet, let k = try? await clearing(x.place, plan, c) else { continue }
            
            guard await answers(k.drive.root, 5) else { continue }
            // A daily copy that is made after this knows that it is to go, and a repair with it goes on with that.
            if x.state == "held" { guard (try? await DatabaseCare.withoutCopies(await context.db.file(), { try await notes.set(x.id, "deleting") })) != nil else { continue }; x.state = "deleting" }; let y = x; try? await apart { try await k.go(y) } }
    }
}

/// Files of our own, written on the new place and read back, to tell how long a move takes and which names it refuses.
struct MoveProbe: Sendable {
    var seconds: Double?, refused = 0, shares = false, others: [String] = []
    static let small = 24, large = 32 << 20
    /// The same disk, and one that can share blocks.
    static func isShared(_ a: URL, _ b: URL) -> Bool { var x = stat(), y = stat(); return stat(a.path, &x) == 0 && stat(b.path, &y) == 0 && x.st_dev == y.st_dev && (try? a.resourceValues(forKeys: [.volumeSupportsFileCloningKey]).volumeSupportsFileCloning) == true }
    init(_ to: URL, from: URL, files: Int, bytes: Int64, names: [String], writer: String) {
        let top = to.appending(path: ".agenthelper-test-" + UUID().uuidString); guard (try? directory(top, create: true, exclusive: true)) != nil, let held = try? HeldFolder(top) else { return }
        var made: [String] = []; defer { for n in made { held.undo(n) }; rmdir(top.path) }
        func put(_ n: String, _ d: Data) -> Bool { guard (try? held.create(n, d)) != nil else { return false }; made.append(n); return true }
        func random(_ n: Int) -> Data { var d = Data(count: n); d.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, n) }; return d }
        let clock = ContinuousClock(); func time(_ f: () -> Bool) -> Double? { let t = clock.now; guard f() else { return nil }; let d = clock.now - t; return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
        let bits = (0..<Self.small).map { _ in random(4096) }, block = random(min(Self.large, max(1 << 20, Int(min(bytes, Int64(Self.large))))))
        guard let a = time({ for (i, d) in bits.enumerated() where !put("s\(i)", d) { return false }; return true }), let b = time({ put("l", block) }) else { return }
        let each = a / Double(Self.small), rate = Double(block.count) / max(b - each, 0.000_1); seconds = Double(files) * each + Double(bytes) / rate
        shares = { let f = Darwin.open(top.appending(path: "l").path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC); guard f >= 0 else { return false }; defer { close(f) }; var x = stat(), y = stat(); return fstat(f, &x) == 0 && stat(from.path, &y) == 0 && x.st_dev == y.st_dev && (try? to.resourceValues(forKeys: [.volumeSupportsFileCloningKey]).volumeSupportsFileCloning) == true }()
        // Each unusual character and each long name once. The rest of a name is the same everywhere.
        var odd = Set<String>(), bad = Set<String>(); func strange(_ n: Substring) -> [String] { n.unicodeScalars.filter { !($0.isASCII && $0.value > 32 && !"\"*:<>?|\\".unicodeScalars.contains($0)) && !(0x4E00...0x9FFF).contains($0.value) && !(0x3040...0x30FF).contains($0.value) }.map { String($0) } }
        for p in names { for n in p.split(separator: "/") { odd.formUnion(strange(n)); if n.utf8.count > 143 || n.hasSuffix(".") || n.hasSuffix(" ") { odd.insert("=" + n) } } }
        for (i, o) in odd.enumerated().prefix(400) { let n = o.hasPrefix("=") && o.count > 1 ? String(o.dropFirst()) : "x\(i)" + o + "x"; if !put(n, Data([1])) { bad.insert(o) } }
        let isBlind = (try? to.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) != true, wasBlind = (try? from.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) != true
        refused = names.filter { p in p.split(separator: "/").contains { n in bad.contains("=" + n) || strange(n).contains { bad.contains($0) } } }.count
        if isBlind, !wasBlind { refused += names.count - Set(names.map { $0.lowercased().precomposedStringWithCanonicalMapping }).count }
        others = Self.others(to, writer)
    }
    /// The names of other Macs that have a folder there.
    static func others(_ to: URL, _ writer: String) -> [String] {
        var macs = Set<String>(); for f in ["history", "core", "originals"] { for m in (try? FileManager.default.contentsOfDirectory(atPath: to.appending(path: f).path)) ?? [] where !m.hasPrefix(".") {
            let u = to.appending(path: f).appending(path: m); if let h = try? HeldFolder(u), let o = try? h.read(f == "history" ? "owner" : OriginalsFolderOnDrive.owner, limit: 200), o != Data(writer.utf8) { macs.insert(m) } } }; return macs.sorted()
    }
}

/// One row on this connection only. A look always reads the live drive state and the outstanding work.
private struct KeptTotals: Sendable {
    var chats: Int64?, items: Int64?, versions: Int64?, bytes: Int64?
    var complete = true
    private typealias Row = [String: Database.Value]

    // Share the existing archive triggers. Readable files have their own revision so they
    // don't invalidate the first copy's counts. Both revisions roll back with a failed write.
    private static func snapshot(_ db: Database) async throws -> Row? {
        let sql = """
            SELECT k.*, revision, data_version FROM temp.kept_totals k, temp.copies_change, pragma_data_version
            """
        if let row = try? await db.run(sql).first { return row }
        try Task.checkCancellation()
        try await CopyTotals.watch(db)
        try await db.run("""
            CREATE TEMP TABLE IF NOT EXISTS kept_totals(
              id INTEGER PRIMARY KEY, originals INTEGER NOT NULL, place TEXT, mac TEXT,
              archive INTEGER, readable INTEGER, external INTEGER, chats INTEGER, items INTEGER, versions INTEGER, bytes INTEGER)
            """)
        for action in ["INSERT", "UPDATE", "DELETE"] {
            try await db.run("CREATE TEMP TRIGGER IF NOT EXISTS kept_totals_\(action) AFTER \(action) ON main.originals_file BEGIN UPDATE kept_totals SET originals=originals+1; END")
        }
        try await db.run("INSERT OR IGNORE INTO temp.kept_totals(id,originals) VALUES(1,0)")
        return try await db.run(sql).first
    }

    static func read(_ db: Database, _ place: String, _ mac: String) async -> Self {
        let key: [Database.Value] = [.text(place), .text(mac)]
        let row = try? await snapshot(db)
        let old = row?["place"]?.string == place && row?["mac"]?.string == mac ? row : nil
        let archive = row?["revision"]?.int, readable = row?["originals"]?.int, external = row?["data_version"]?.int
        if let old, let archive, let readable, let external, old["archive"]?.int == archive,
           old["readable"]?.int == readable, old["external"]?.int == external {
            return Self(chats: old["chats"]?.int, items: old["items"]?.int, versions: old["versions"]?.int, bytes: old["bytes"]?.int)
        }

        // Leave room for other requests between scans. A failed sum must not count just one folder.
        func number(_ sql: String) async -> Int64? { try? await db.run(sql, key).first?["n"]?.int }
        let saved = " FROM copies_version WHERE place=? AND mac=? AND waiting=0 AND damaged=0"
        let chats = await number("SELECT COUNT(DISTINCT chat) AS n" + saved + " AND kind IN ('chats','archived')")
        let items = await number("SELECT COUNT(DISTINCT key) AS n" + saved)
        let versions = await number("SELECT COUNT(*) AS n" + saved)
        let parts = await number("SELECT COALESCE(SUM(bytes),0) AS n FROM copies_part WHERE place=? AND mac=?")
        let files = await number("""
            SELECT CASE WHEN COUNT(dst)=COUNT(*) THEN COALESCE(SUM(dst),0) END AS n
            FROM (SELECT json_extract(record,'$.dst') AS dst FROM originals_file WHERE place=? AND mac=?)
            """)
        var bytes: Int64?
        if let parts, let files, parts >= 0, files >= 0, parts <= Int64.max - files { bytes = parts + files }
        guard let chats, let items, let versions, let bytes else {
            return Self(chats: chats ?? old?["chats"]?.int, items: items ?? old?["items"]?.int,
                        versions: versions ?? old?["versions"]?.int, bytes: bytes ?? old?["bytes"]?.int, complete: false)
        }
        // A concurrent commit invalidates the stamp. A missing or unavailable cache costs only a fresh read.
        if let archive, let readable, let external {
            let published = try? await db.changes("""
                UPDATE temp.kept_totals SET place=?,mac=?,chats=?,items=?,versions=?,bytes=?,archive=?,readable=?,external=?
                WHERE originals=? AND (SELECT revision FROM temp.copies_change)=? AND (SELECT data_version FROM pragma_data_version)=?
                """, key + [.int(chats), .int(items), .int(versions), .int(bytes), .int(archive), .int(readable), .int(external),
                            .int(readable), .int(archive), .int(external)])
            if published == 0 { return Self(chats: chats, items: items, versions: versions, bytes: bytes, complete: false) }
        }
        return Self(chats: chats, items: items, versions: versions, bytes: bytes)
    }
}
