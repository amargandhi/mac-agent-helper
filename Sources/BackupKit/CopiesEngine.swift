import Foundation
import HelperCore

// The helper also runs without the app's language bundle.
func say(_ key: String) -> String {
    let draft = switch key {
    case "Backup.journal": "The backup journal on this Mac is damaged. Saving continues. Cleanup is paused."
    case "Backup.incompleteList": "An incomplete backup list was left on the drive. Check the drive."
    default: key
    }
    return NSLocalizedString(key, value: draft, comment: "")
}

/// Checked copies of chats and what goes with them, in a folder the owner chose. Nothing happens until it is switched on.
public actor CopiesEngine: CopyService, OriginalsService {
    let context: HelperContext, home: URL, base: URL, now: @Sendable () -> Date, free: @Sendable (URL) -> Int64?
    let writer: String, isBusy: @Sendable () -> Bool, isHot: @Sendable () -> Bool, removes: Bool
    /// False: nothing is ever deleted, on the drive or here, and the report says so. The checks before a deletion: the project’s own notes, 1, 2, 3, 8 and 11.
    public static let removes = true
    let answers: @Sendable (StorageRoot, Double) async -> Bool
    let flag = CopyFlag(), over = CopyFlag(), board = Board(), journal: CopyJournal
    var whole: HistoryPlan?, isWhole = false            // the choices by which whole files are being saved now
    private var isReady = false; var isRunning = false, isRemoving = false, accepted: CopyJob?
    var ledger: CopyLedger { CopyLedger(db: context.db) }
    final class Board: @unchecked Sendable { private let lock = NSLock(); private var p: CopyProgress?
        var progress: CopyProgress? { get { lock.lock(); defer { lock.unlock() }; return p } set { lock.lock(); p = newValue; lock.unlock() } } }

    /// `home` and `base` are only given in tests.
    public init(context: HelperContext, home: URL? = nil, base: URL = Paths.base, now: @escaping @Sendable () -> Date = { Date() }, free: (@Sendable (URL) -> Int64?)? = nil, writer: String? = nil, isBusy: (@Sendable () -> Bool)? = nil, isHot: (@Sendable () -> Bool)? = nil, removes: Bool = CopiesEngine.removes, answers: (@Sendable (StorageRoot, Double) async -> Bool)? = nil) {
        self.removes = removes; self.answers = answers ?? { await CopyDrive.answers($0, within: $1) }; journal = CopyJournal(base.appending(path: "history-made.jsonl"))
        self.writer = writer ?? copiesWriter; self.isBusy = isBusy ?? { Pace.isBusy() }; self.isHot = isHot ?? { Pace.isHot() }
        self.context = context; self.home = home ?? ProcessInfo.processInfo.environment["AGENTHELPER_HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser; self.base = base; self.now = now; self.free = free ?? { freeBytes($0) }
    }
    func ready() async throws { if !isReady { OriginalsScratch.tidy(base); try await HistoryTables.prepare(context.db); try await KeptLedger.prepare(context.db); isReady = true } }
    /// The first place, and the back-up of it on another one. Each has its own state.
    static let main = "copies.state", second = "copies.state.backup"
    func state(_ key: String = CopiesEngine.main) async -> CopyState { (try? await context.db.get(key)).flatMap { $0 }.flatMap { try? CopyCode.read.decode(CopyState.self, from: Data($0.utf8)) } ?? CopyState() }
    func save(_ s: CopyState, _ key: String = CopiesEngine.main) async throws { try await context.db.set(key, String(decoding: try CopyCode.write.encode(s), as: UTF8.self)) }
    func name(_ s: CopyState, _ place: String?, _ c: Config) -> String { place.flatMap { s.names?[$0] } ?? c.macID }
    func choices() async -> (HistoryPlan, Date?) {
        let store = SetupStore(context.db), marks = (try? await store.marks()) ?? [:]; var plan = HistoryPlan((try? await store.choices()) ?? [:]); plan.narrow(marks); if !plan.stages, await CarryPlan.read(context.db).on { plan.stages = true }; let m = marks["history.keep_days"]      // what is carried home waits here first
        return (plan, m?.by == .person ? m?.at : nil)                                // only a person can start this
    }
    func run(_ plan: HistoryPlan, _ expiry: Date?, _ why: String, _ c: Config, _ tell: @escaping @Sendable (String) -> Void) -> CopyRun {
        let board = board; var r = CopyRun(ledger: ledger, plan: plan, config: c, home: home, base: base, flag: flag, why: why, writer: writer, expiry: expiry, removes: removes, journal: journal, answers: answers, now: now, free: free, isBusy: isBusy) { p in board.progress = p; tell(p.of.map { "\(p.step) \(p.done) of \($0)" } ?? p.step) }
        r.isHot = isHot; return r
    }

    private var readsAtLeast: Int64?
    func read(atLeast n: Int64) { readsAtLeast = n }          // only in tests
    /// Every run of the readable folders. `pick` is only for measurements.
    func originals(_ plan: HistoryPlan, _ root: StorageRoot, _ mac: String, _ why: String, _ c: Config, _ tell: @escaping @Sendable (String) -> Void, pick: (@Sendable ([OriginalItem]) -> [OriginalItem])? = nil) -> OriginalsRun {
        let board = board, level = plan.level; var o = OriginalsRun(ledger: OriginalsLedger(db: context.db, place: root.id, mac: mac, level: level), plan: plan, config: c, home: home, base: base, root: root, writer: writer, why: why, flag: flag, answers: answers, now: now, free: free, isBusy: isBusy, tell: { p in board.progress = p; tell(p.of.map { "\(p.step) \(p.done) of \($0)" } ?? p.step) })
        o.pick = pick; o.over = over; o.isHot = isHot; if let readsAtLeast { o.readsAtLeast = readsAtLeast }; return o
    }

    // MARK: Running
    public func accept(_ why: String) async throws -> CopyJob {
        try await ready(); if let accepted { return accepted }; if !isRunning { flag.isSet = false }
        guard !isRemoving else { throw Failure(.notMet, "Old versions are being removed. Try again in a moment.") }
        let j = CopyJob(id: "j_" + UUID().uuidString.lowercased(), state: "accepted", why: why, startedAt: now()); accepted = j
        do { try await context.db.run("INSERT INTO copies_run(job,started,why,state) VALUES(?,?,?,'accepted')", [.text(j.id), .real(j.startedAt.timeIntervalSince1970), .text(why)]) } catch { accepted = nil; throw error }
        return j
    }
    public func run(_ why: String, progress: @escaping @Sendable (String) -> Void = { _ in }) async -> CopiesStatus {
        unavailableForSearch.removeAll()
        guard !isRunning else { return await status() }                              // asking twice is one copy
        // Given back once: while the answer is put together below, something else may have begun already.
        var isOver = false; isRunning = true; if accepted == nil { flag.isSet = false }; defer { if !isOver { isRunning = false; accepted = nil; board.progress = nil } }        // stopped after it was accepted: that counts
        do {
            try await ready(); await follow(); let (plan, expiry) = await choices(), c = await conf(); guard plan.on, plan.place != nil else {
                if let a = accepted { try await context.db.run("UPDATE copies_run SET state='stopped',finished=? WHERE job=?", [.real(now().timeIntervalSince1970), .text(a.id)]) }; accepted = nil; return await status() }
            let job = try await accept(why).id; if flag.isSet { try await end(job, nil); accepted = nil; return await status() }; accepted?.state = "running"
            // With nothing that starts it by itself, only what was asked for follows.
            let only: Set<String>? = why == "asked" || !plan.onlyWhenAsked ? nil : Set((try await context.db.get("copies.asked")).flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? [])
            if plan.keepsHere { try makeHere() }; await settleCleared(c)                        // what was begun is finished before anything new is saved
            if why == "asked", plan.onlyWhenAsked { try await oweOriginals(plan, c) }
            var s = try await turn(plan); let began = now(); s.lastStarted = began; try await save(s); board.progress = CopyProgress(step: "Finding chats…", startedAt: began)
            try await context.db.run("UPDATE copies_run SET state='running',started=? WHERE job=?", [.real(began.timeIntervalSince1970), .text(job)])
            let work = run(plan, expiry, why, c, progress), before = s
            s = await Task.detached(priority: .utility) { var s = before
                do { try await work.go(&s, only: only) } catch { s.problems.append(CopyProblem("copy", "Saving stopped. Earlier versions are kept. Check the drive.", fix: "MacAgentHelper backup")) }
                return s }.value
            let checked = now(); s.failed = s.wait != nil && s.wait?.what != "drive" || !s.problems.isEmpty || s.changing > 0 || flag.isSet || s.connected == true && s.uncopied > 0
            if s.connected == true, s.wait == nil, s.problems.isEmpty, s.uncopied == 0, !flag.isSet { s.lastChecked = checked; if only == nil { s.calm = s.pass } } else { s.calm = nil }; s.pass = nil
            // While a move waits for its drive, they go on at the old place, and come along later.
            // The readable folders come after the copies, which are small and what finding and restoring use.
            // They follow what is chosen by then, and once more when that changes on the way: nothing may be saved whole after a smaller level was chosen.
            isWhole = true; defer { isWhole = false; whole = nil }
            while !flag.isSet {
                over.isSet = false; whole = nil; let (plan, _) = await choices(); whole = plan
                // The drive may have gone before they were written. Then they follow with the copies, or it would say saved while they lack.
                let owed = plan.onlyWhenAsked ? try await owedOriginals() : [], isAsked = why == "asked" || !plan.onlyWhenAsked
                guard plan.on, plan.level != .light, isAsked || !owed.isEmpty, s.connected == true, s.wait == nil || s.movesLater || s.wait?.what == "heat" || plan.keepsHere && plan.level == .all && s.wait?.what == "space", let id = s.active, let raw = c.roots.first(where: { $0.id == id }), let root = try await ledger.known(raw, base: base) else { break }
                var job = originals(plan, root, name(s, id, c), why, c, progress); if !isAsked { job.only = owed }
                let r = try await job.go(); if plan.onlyWhenAsked { try await owe(isAsked ? r.left : r.left.filter(owed.contains)) }; if over.isSet, !flag.isSet { continue }
                if r.status.waitingFor != "away", let f = free(URL(fileURLWithPath: root.path)) { s.free = f; if r.status.waitingFor == "full", s.wait == nil { s.wait = CopyRun.full(root, f, c) } }
                s.problems += r.problems; if r.status.waitingFor != nil || !r.problems.isEmpty { s.failed = true }; break
            }
            try await save(s)
            // A drive can wait after this Mac has checked its archive. Only the
            // job spans both phases. Never write the drive fault into local state.
            let second: CopyState?
            do { second = try await backUp(plan, s, why, only == nil, c, progress) }
            catch {
                var failed = CopyState()
                failed.problems = [CopyProblem("state", "The second copy could not be confirmed. Check the backup history.", fix: "MacAgentHelper history")]
                second = failed
            }
            let end = now()
            let fault = s.problems.first?.text ?? second?.problems.first?.text
            let wait = s.wait ?? second?.wait
            let unfinished = second?.failed == true || (second?.uncopied ?? 0) > 0
            let problem = fault ?? wait?.text ?? (unfinished ? "The second copy did not finish." : nil)
            let result: String
            if flag.isSet { result = "stopped" }
            else if fault != nil || (s.failed && s.wait == nil) { result = "incomplete" }
            else if wait != nil { result = "waiting" }
            else { result = unfinished ? "incomplete" : "checked" }
            func n(_ q: String) async throws -> Database.Value { .int(Int64(try await ledger.number(q, [.real(began.timeIntervalSince1970)]))) }
            try await context.db.run("UPDATE copies_run SET finished=?,checked=?,waiting=?,skipped=?,uncopied=?,problem=?,state=? WHERE job=?", [.real(end.timeIntervalSince1970), try await n("SELECT COUNT(*) AS n FROM copies_version WHERE waiting=0 AND checked>=?"), try await n("SELECT COUNT(*) AS n FROM copies_version WHERE waiting=1 AND copied>=?"), .int(Int64(s.skipped.values.reduce(0, +) + s.changing)), .int(Int64(s.uncopied)), problem.map { .text($0) } ?? .null, .text(result), .text(job)])
            try await context.db.run("DELETE FROM copies_run WHERE started<?", [.real(end.addingTimeInterval(-400 * 86400).timeIntervalSince1970)])
        } catch { }
        board.progress = nil; isRunning = false; accepted = nil; isOver = true; return await status()
    }
    private static let owed = "originals.asked"
    private func owe(_ paths: [String]) async throws { try await context.db.set(Self.owed, paths.isEmpty ? "" : String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)) }
    private func owedOriginals() async throws -> Set<String> { Set((try await context.db.get(Self.owed)).flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []) }
    /// Noted before anything is copied, so that a run that is cut off anywhere leaves word of all it was asked for. What is there already is found out again then.
    private func oweOriginals(_ plan: HistoryPlan, _ c: Config) async throws {
        guard plan.level != .light else { return try await owe([]) }; let home = home, more = c.extraClaudeConfigDirs
        try await owe(await Task.detached(priority: .utility) { OriginalsScan(home: home, claude: more, plan: plan).items.map(\.path) }.value)
    }
    public func stop() async { if isRunning || accepted != nil { flag.isSet = true } }
    public func choicesChanged() async {
        guard isWhole else { return }; let (now, _) = await choices(); if let whole, whole.savesSame(as: now) { return }; over.isSet = true
    }
    public func withdraw(_ why: String) async { if !isRunning, let a = accepted { try? await end(a.id, why); accepted = nil } }
    private func end(_ job: String, _ why: String?) async throws { try await context.db.run("UPDATE copies_run SET state='stopped',finished=?,problem=? WHERE job=?", [.real(now().timeIntervalSince1970), why.map { .text($0) } ?? .null, .text(job)]) }

    public func look() async -> Bool {
        if !isRunning, (try? await ready()) != nil { await follow() }
        let (plan, _) = await choices(), c = await conf(); guard !isRunning else { return await state().connected ?? false }
        var s = await state(); try? await ready(); let root = if let r = c.roots.first(where: { $0.id == s.active ?? plan.place }) { (try? await ledger.known(r, base: base)) ?? r } else { StorageRoot?.none }, here = if let root { await answers(root, 5) } else { false }
        if s.foundAt == nil || now().timeIntervalSince(s.foundAt!) > 900 {
            // Names and sizes only, so the choices can say what is there.
            let home = home, more = c.extraClaudeConfigDirs; var all = HistoryPlan(); for p in Provider.allCases { all.keep[p] = HistoryKind.kept(by: p) }; let every = all
            s.found = await Task.detached(priority: .utility) { CopyScan(home: home, claude: more, plan: every).items.filter { $0.form != .inside }.reduce(into: [:]) { $0["\($1.provider.rawValue)/\($1.kind.rawValue)", default: 0] += 1 } }.value; s.foundAt = now()
        }
        guard !isRunning else { return here }
        s.connected = root == nil ? nil : here; if here, let root { s.free = free(URL(fileURLWithPath: root.path)) }; try? await save(s)
        // With chats kept on this Mac, the drive that can be away is the back-up's. It is asked as well, so that the back-up goes on when it is there again.
        guard let second = plan.backup, plan.keepsHere else { return here }; var b = await state(Self.second); let raw = c.roots.first { $0.id == b.active ?? second }
        let there = if let raw { await answers((try? await ledger.known(raw, base: base)) ?? raw, 5) } else { false }; guard !isRunning else { return here && there }
        b.connected = raw == nil ? nil : there; if there, let raw { b.free = free(URL(fileURLWithPath: raw.path)) }; try? await save(b, Self.second); return here && there
    }

    // Only the totals depend on the large tables. Recheck the job, drive, settings and progress on every look.
    private var counted: (stamp: CopyTotals.Stamp, totals: CopyTotals)?
    private var watchesTotals = false
    private(set) var recounts = 0
    private func readTotals(place: String, mac: String, roots: [String]) async -> CopyTotals {
        let db = context.db
        if !watchesTotals { watchesTotals = (try? await CopyTotals.watch(db)) != nil }
        let stamp = watchesTotals ? (try? await CopyTotals.stamp(db, place, mac, roots)) : nil
        if let stamp, let counted, stamp == counted.stamp { return counted.totals }
        recounts += 1
        let previous = counted.flatMap { old in
            old.stamp.place == place && old.stamp.mac == mac && old.stamp.roots == roots ? old.totals : nil
        }
        let totals = await CopyTotals.read(db, place, mac, roots, previous: previous)
        // A concurrent write changes the stamp. Never give a later stamp to an earlier answer.
        if let stamp, totals.complete { counted = (stamp, totals) }
        return totals
    }

    // BackupKit also runs without the app's language bundle.
    private static let countProblem = CopyProblem("counts", String(localized: "Helper.hist.counts", defaultValue: "Some saved chat counts could not be checked. Figures may be missing or out of date."), fix: "MacAgentHelper history")

    // MARK: Reading
    // Status is polled even when the expiry panel is closed. Keep one summary per engine.
    // The revision is connection-local. Other connections are covered by SQLite's data_version.
    private struct Summary: Sendable {
        let place: String, mac: String, since: Date, revision: Int64, external: Int64, row: [String: Database.Value]
    }
    private var summary: Summary?
    private(set) var expiryScans = 0
    private func expirySummary(_ place: String, _ mac: String, _ since: Date) async throws -> [String: Database.Value] {
        let db = context.db, cached = summary
        if cached == nil {
            try await db.transaction { d in
                try d.run("CREATE TEMP TABLE IF NOT EXISTS copies_revision(n INTEGER NOT NULL)")
                try d.run("INSERT INTO copies_revision SELECT 0 WHERE NOT EXISTS(SELECT 1 FROM copies_revision)")
                for table in ["copies_version", "copies_short"] { for op in ["INSERT", "UPDATE", "DELETE"] {
                    try d.run("CREATE TEMP TRIGGER IF NOT EXISTS \(table)_\(op)_revision AFTER \(op) ON main.\(table) BEGIN UPDATE copies_revision SET n=n+1; END")
                } }
            }
        }
        let (result, scanned) = try await db.reading { d -> (Summary, Bool) in
            guard let revision = try d.run("SELECT n FROM copies_revision").first?["n"]?.int,
                  let external = try d.run("PRAGMA data_version").first?["data_version"]?.int else { throw ArchiveError.unavailable }
            if let cached, cached.place == place, cached.mac == mac, cached.since == since,
               cached.revision == revision, cached.external == external { return (cached, false) }
            let row = try d.run("""
                WITH saved AS (SELECT key,id,checked,damaged,CASE WHEN json_extract(record,'$.unordered') IS NOT 1 THEN json_extract(record,'$.sequence') END AS n,json_extract(record,'$.protectedWhole') AS held FROM copies_version WHERE place=? AND mac=? AND waiting=0),
                latest AS (SELECT key,MAX(CASE WHEN damaged=0 THEN n END) AS newest FROM saved GROUP BY key HAVING MIN(n)>0 AND COUNT(DISTINCT n)=COUNT(*))
                SELECT MIN(checked) AS t,COUNT(*) AS n FROM saved JOIN latest USING(key) WHERE checked>=? AND n<newest AND held IS NOT 1 AND id NOT IN (SELECT version FROM copies_short)
                """, [.text(place), .text(mac), .real(since.timeIntervalSince1970)]).first ?? [:]
            return (Summary(place: place, mac: mac, since: since, revision: revision, external: external, row: row), true)
        }
        if scanned { expiryScans += 1; summary = result }
        return result.row
    }

    public func status() async -> CopiesStatus {
        var o = CopiesStatus(); guard (try? await ready()) != nil else { o.problems = [Self.countProblem]; return o }
        let (plan, expiry) = await choices(), c = await conf(); var s = await state(); let id = s.active ?? plan.place; if board.progress != nil { s.wait = nil }        // what the last run waited for is no news of this one
        if let r = c.roots.first(where: { $0.id == id }) { let d = CopyDrive(r, mac: name(s, id, c), config: c); o.place = CopyPlace(id: r.id, title: Text.safe(r.title, max: 40), kind: r.kind.rawValue, path: d.folder.url.path, connected: s.connected, freeBytes: s.free, keepFreeBytes: d.floor) }
        let db = context.db, here: [Database.Value] = [.text(id ?? ""), .text(name(s, id, c))]
        for p in Provider.allCases { for k in HistoryKind.allCases { let can = HistoryKind.kept(by: p).contains(k), n = s.foundAt == nil ? nil : s.found["\(p.rawValue)/\(k.rawValue)"] ?? 0
            // Kept inside chats, or told apart only by reading them.
            let blind = k == .pictures && p != .antigravity || k == .plans && p == .codex || k == .subagents && p != .claude
            o.kinds.append(CopyKind(provider: p, kind: k, can: can, kept: plan.keeps(p, k), found: !can || blind && n == 0 ? nil : n, note: !can ? "Not available for this provider." : !blind && n == 0 ? "None found yet." : nil)) } }
        // A run that never finished and is not going now was cut off, by a restart or a crash.
        if let r = (try? await db.run("SELECT * FROM copies_run ORDER BY started DESC,rowid DESC LIMIT 1"))?.first, let j = r["job"]?.string {
            func i(_ k: String) -> Int { Int(r[k]?.int ?? 0) }; let end = r["finished"]?.double, ours = accepted?.id == j
            o.job = CopyJob(id: j, state: end == nil && !ours ? "interrupted" : r["state"]?.string ?? "", why: r["why"]?.string ?? "", startedAt: Date(timeIntervalSince1970: r["started"]?.double ?? 0), finishedAt: end.map { Date(timeIntervalSince1970: $0) }, checked: i("checked"), waiting: i("waiting"), skipped: i("skipped"), uncopied: i("uncopied"), problem: r["problem"]?.string)
        }
        // Since the first run that left something behind, after the last one that did not.
        if plan.on, let r = (try? await db.run("SELECT started,problem FROM copies_run WHERE started>COALESCE((SELECT MAX(started) FROM copies_run WHERE state='checked'),0) AND job<>? ORDER BY started,rowid LIMIT 1", [.text(accepted?.id ?? "")]))?.first, let t = r["started"]?.double { o.gap = .init(from: Date(timeIntervalSince1970: t), to: nil, why: r["problem"]?.string ?? "Stopped before it had finished.") }
        if plan.level != .light { o.originals = await originals() }; o.backup = await backup(plan, c)
        o.progress = board.progress; o.lastStarted = s.lastStarted; o.lastChecked = s.lastChecked; o.failed = s.failed; o.waitingFor = s.wait; o.problems = s.problems
        let totals = await readTotals(place: id ?? "", mac: name(s, id, c), roots: c.roots.map(\.id))
        if !totals.complete { o.problems.append(Self.countProblem) }
        o.counts = totals.counts; o.byProvider = totals.byProvider; o.counts.uncopied = s.uncopied; o.counts.gone = s.gone
        for (p, k) in s.waitingBy where k > 0 { o.byProvider[p, default: .init(saved: 0, left: 0)].left += k }
        let readable = plan.level == .light ? 0 : (try? await db.get(OriginalsRun.damaged)).flatMap { $0 }.flatMap(Int.init) ?? 0, broken = readable + totals.damaged
        if broken > 0 { o.problems.append(CopyProblem("damaged", "\(broken == 1 ? "1 saved file is" : "\(broken) saved files are") damaged, and the original has gone. Check the drive.")) }
        let went = plan.level == .light ? 0 : (try? await db.get(OriginalsRun.vanished)).flatMap { $0 }.flatMap(Int.init) ?? 0
        if went > 0 { o.problems.append(CopyProblem("vanished", went == 1 ? "A saved file and its original have gone. Any copy put back is found. Check the drive." : "\(went) saved files and their originals have gone. Copies put back are found. Check the drive.")) }
        var left = s.skipped; for (why, count) in totals.skipped { left[why, default: 0] += count }
        if s.changing > 0 { left["changing"] = s.changing }; if let n = s.short, n > 0 { left["short"] = n }
        // Copies are not changed afterwards. One made by an earlier filter may still hold what this one takes out.
        if totals.older > 0 { left["older_check"] = totals.older }
        if totals.away > 0 { left["no_drive"] = totals.away }
        // Whole chats that the readable folder lacks although they are saved in the small form.
        if let n = o.originals?.tools.reduce(0, { $0 + ($1.left["too_big"] ?? 0) }), n > 0 { left["too_big", default: 0] += n }
        if !removes, plan.on || o.counts.versions + o.counts.waiting > 0 { left["kept"] = 1 }; o.leftOut = left.sorted { $0.key < $1.key }.map {
            var item = CopyLeft($0.key, $0.value)
            if item.why == "partial_list" { item.text = say("Backup.incompleteList") }
            return item
        }
        if let a = s.active, let to = plan.place, a != to, let m = s.move { o.move = CopyMove(id: m, from: a, to: to, done: s.moveDone, of: s.moveOf, message: s.moveText) }
        if let days = plan.days {
            let r = expiry == nil || !removes ? nil : try? await expirySummary(id ?? "", name(s, id, c), expiry!)
            let t = removes && s.told?.choice == expiry ? s.told : nil; o.expiry = CopyExpiry(days: days, next: r?["t"]?.double.map { Date(timeIntervalSince1970: $0 + Double(days) * 86400) }, count: Int(r?["n"]?.int ?? 0), from: t?.at.addingTimeInterval(86400), due: t?.count, bytes: t?.bytes) }
        if let r = (try? await db.run("SELECT at,COUNT(*) AS n,SUM(bytes) AS b FROM copies_gone GROUP BY at ORDER BY at DESC LIMIT 1"))?.first, let t = r["at"]?.double { o.removed = CopyRemoval(at: Date(timeIntervalSince1970: t), count: Int(r["n"]?.int ?? 0), bytes: r["b"]?.int ?? 0) }
        return o
    }

    // MARK: The readable folders
    public func originals() async -> OriginalsStatus? {
        let (plan, _) = await choices(); guard plan.level != .light else { return nil }
        let was = (try? await context.db.get("originals.state")).flatMap { $0 }.flatMap { try? JSONDecoder().decode(OriginalsStatus.self, from: Data($0.utf8)) }; return was?.level == plan.level ? was : OriginalsStatus(level: plan.level)
    }
    /// From the drive itself, so that the folders of every Mac that saves to it are named. The names of the folders only: nothing in them is read.
    public func places() async -> OriginalsPlaces {
        let (plan, _) = await choices(), c = await conf(), s = await state(); guard let id = s.active ?? plan.place, let r = c.roots.first(where: { $0.id == id }) else { return OriginalsPlaces(place: nil, connected: false, folders: []) }
        let mine = name(s, id, c); guard await answers(r, 5) else { return OriginalsPlaces(place: r.path, connected: false, folders: []) }
        let list = await Task.detached(priority: .utility) { () -> [OriginalsFolder] in
            func names(_ u: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey])) ?? []).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && !$0.lastPathComponent.hasPrefix(".") }.map(\.lastPathComponent).sorted() }
            return [HistoryLevel.all, .core].flatMap { l -> [OriginalsFolder] in let top = URL(fileURLWithPath: r.path).appending(path: l.folder!); return names(top).flatMap { m in names(top.appending(path: m)).map { OriginalsFolder(mac: m, tool: $0, level: l, path: top.appending(path: m).appending(path: $0).path, mine: m == mine) } } }
        }.value
        return OriginalsPlaces(place: r.path, connected: true, folders: list)
    }

    // MARK: The folder
    public func check(_ place: StorageRoot) async throws {
        let no = Failure(.notMet, "Folder check failed. Choose another folder."), c = await conf(), home = home
        guard await answers(place, 5) else { throw no }; try await ready(); try refuse(place, c)
        try await Task.detached {
            let base = URL(fileURLWithPath: place.path), archive = base.appending(path: "history"), working = CopyDrive.working(home: home, config: c)
            guard !CopyDrive.touches(archive, working), (try? FileManager.default.destinationOfSymbolicLink(atPath: base.path)) == nil, absent(archive) || (try? directory(archive)) != nil else { throw no }
            let test = base.appending(path: ".agenthelper-test-" + UUID().uuidString), d = Data(UUID().uuidString.utf8); defer { unlink(test.path) }
            do { let held = try HeldFolder(base); try held.create(test.lastPathComponent, d) } catch { throw no }
        }.value
        // Tied to the drive it is on now, so that another one in its place never gets a copy.
        guard let v = await Task.detached(operation: { CopyDrive.volume(place.path) }).value, place.driveID == nil || place.driveID!.lowercased() == v.lowercased() else { throw Failure(.notMet, "This drive cannot be told from another one. Choose another folder.") }
        guard !isRunning else { throw Failure(.notMet, "Chats are being saved now. Try again in a moment.") }; try await ledger.bind(place, v, base: base)
    }
    /// Whether copies still wait on this Mac for a place, so that it must stay on the list. When it cannot be found out, they do.
    public func waits(for place: String) async -> Bool {
        guard (try? await ready()) != nil, let n = try? await ledger.number("SELECT COUNT(*) AS n FROM copies_version WHERE place=? AND waiting=1", [.text(place)]) else { return true }
        let f = CopyRun.waiting(place, base); return n > 0 || !absent(f.appending(path: "lists")) && ((try? FileManager.default.contentsOfDirectory(atPath: f.appending(path: "lists").path)) ?? ["?"]).isEmpty == false
    }
    public func leave() async throws -> CopiesStatus {
        guard !isRunning else { throw Failure(.notMet, "Chats are being saved now. Nothing was changed.", fix: "MacAgentHelper history cancel") }
        let (plan, _) = await choices(); try await ready(); let first = await state(), key = plan.backup != nil && first.move == nil ? Self.second : Self.main; var s = await state(key); guard let to = key == Self.second ? plan.backup : plan.place, let a = s.active, a != to else { throw Failure(.usage, "No folder is being changed.") }
        try await context.db.set("history.move.to", ""); s.active = to; s.move = nil; s.moveDone = 0; s.moveOf = 0; s.wait = nil; s.connected = nil; if key == Self.main { try await ledger.forgetSeen() }; try await save(s, key); return await status()
    }
    public func expired() async throws -> CopyRemoval {
        try await ready(); let (plan, expiry) = await choices(), c = await conf(), s = await state(); guard removes, let days = plan.days, let expiry, let place = s.active else { return CopyRemoval(count: 0, bytes: 0) }
        let x = try await run(plan, expiry, "expire", c, { _ in }).expired(place, name(s, place, c), since: expiry, days: days); return CopyRemoval(count: x.due.count, bytes: CopyRun.space(x.due, of: x.rows))
    }
    public func older(than days: Int) async throws -> CopyRemoval {
        try await ready(); let (plan, _) = await choices(), c = await conf(), s = await state(); guard let place = s.active ?? plan.place else { return CopyRemoval(count: 0, bytes: 0) }
        let x = try await run(plan, nil, "expire", c, { _ in }).expired(place, name(s, place, c), since: .distantPast, days: days); return CopyRemoval(count: x.due.count, bytes: CopyRun.space(x.due, of: x.rows))
    }
    public func deleteExpired() async throws -> Int { try await delete(only: nil) }
    public func deleteExpired(_ count: Int) async throws -> Int { try await delete(only: count) }
    private func delete(only count: Int?) async throws -> Int {
        guard removes else { throw Failure(.notMet, "Old versions are not being deleted for now. Every version stays.") }
        guard !isRunning else { throw Failure(.notMet, "Chats are being saved now. Nothing was deleted.") }
        try await ready(); let (plan, expiry) = await choices(), c = await conf(), s = await state(), no = Failure(.notMet, "Nothing was deleted. Something changed since everything was last saved, or the drive is away or slow. Save everything first.", fix: "MacAgentHelper backup")
        guard plan.days != nil, expiry != nil else { throw Failure(.notMet, "Saved chats are kept for ever, so none have expired.") }
        guard s.problems.isEmpty, s.move == nil, s.wait == nil, s.uncopied == 0, s.changing == 0, s.active == plan.place, let calm = s.calm, let raw = c.roots.first(where: { $0.id == s.active }), let r = try await ledger.known(raw, base: base), await answers(r, 2) else { throw no }
        // Something else can have begun while the drive was asked.
        guard !isRunning else { throw Failure(.notMet, "Chats are being saved now. Nothing was deleted.") }
        guard accepted == nil else { throw Failure(.notMet, "Chats are about to be saved. Nothing was deleted.") }
        isRunning = true; isRemoving = true; flag.isSet = false; defer { isRunning = false; isRemoving = false }
        guard await state().calm == calm else { throw no }
        let job = run(plan, expiry, "expire", c, { _ in }), drive = CopyDrive(r, mac: name(s, r.id, c), config: c), home = home, journal = journal
        let (n, wrong) = try await Task.detached {
            guard CopyScan(home: home, claude: c.extraClaudeConfigDirs, plan: plan).unread.isEmpty, let open = try? drive.folder.open(create: false, journal: journal) else { throw no }
            var now = CopyState(); now.pass = try await job.mark(drive); guard now.pass == calm, try await job.readLists(drive, open, &now).whole, now.problems.isEmpty else { throw no }
            do { return (try await job.expire(drive, open, &now, only: count), !now.problems.isEmpty) } catch is CopyStop { throw no }
        }.value
        if wrong { throw Failure(.failed, "Nothing was deleted. The version that would stay didn’t match. Check the drive.", fix: "MacAgentHelper backup") }; return n
    }

    // MARK: Reading copies back
    // Only background searches share a short negative answer. A restore always asks afresh.
    private var unavailableForSearch: [StorageRoot: Double] = [:]
    private func reachable(_ root: StorageRoot, indexing: Bool) async -> Bool {
        let uptime = ProcessInfo.processInfo.systemUptime
        if indexing, let retry = unavailableForSearch[root], retry > uptime { return false }
        let here = await answers(root, 5)
        if here { unavailableForSearch[root] = nil }
        else if indexing {
            unavailableForSearch = unavailableForSearch.filter { $0.value > uptime }
            unavailableForSearch[root] = ProcessInfo.processInfo.systemUptime + 10
        }
        return here
    }
    private struct Source: Sendable { let copy: Copy, place: String, at: [CopyFolder.Open] }
    private struct Damaged: Error { let name: String }
    /// A version by its own ID, or the newest copy of a chat by the chat's. The database says where to look. The drive can say it too, when the database cannot.
    /// Only what this Mac saved. `mac` names the folder of another one, for a Mac that is gone: nothing there is looked at without it.
    private func open(_ id: String, mac: String?, indexing: Bool = false) async throws -> Source {
        let s = await state(), c = await conf(), writer = writer; var found: [(copy: Copy, place: String, damaged: Bool)] = []
        if indexing {
            // A search is always for this exact checked version. A stale queue item
            // must not trigger a scan of every drive or resolve to a chat of that name.
            try Task.checkCancellation()
            let rows = try await context.db.run("""
                SELECT record,place,mac FROM copies_version
                WHERE id=? AND waiting=0 AND damaged=0 AND checked IS NOT NULL AND kind IN ('chats','subagents','archived','t3')
                ORDER BY place<>?
                """, [.text(id), .text(s.active ?? "")])
            for row in rows {
                guard let place = row["place"]?.string, row["mac"]?.string == name(s, place, c),
                      let copy = try? CopyLedger.copy(row), copy.id == id, copy.mac == row["mac"]?.string, copy.kind.isChat else { continue }
                found.append((copy, place, false))
            }
            guard !found.isEmpty else { throw Self.unconfirmed }
        } else if mac == nil, (try? await ready()) != nil, let rows = try? await context.db.run("SELECT * FROM copies_version WHERE id=? OR chat=? AND kind IN ('chats','subagents','archived','t3') ORDER BY place<>?, waiting", [.text(id), .text(id), .text(s.active ?? "")]) { let rows = rows.filter { $0["waiting"]?.int == 1 || $0["mac"]?.string == name(s, $0["place"]?.string, c) }; found = rows.compactMap { r in (try? CopyLedger.copy(r)).map { ($0, r["place"]?.string ?? "", r["damaged"]?.int == 1) } } }
        // The database was repaired and may know less than the drives do. The places in use are asked themselves until their lists were read again.
        var unsure = Set<String>(), unheard = false; let id2 = id, known = Set(found.map { $0.copy.id + "\n" + $0.place }), isEmpty = found.isEmpty
        if mac == nil, !found.contains(where: { $0.copy.id == id }) { let (plan, _) = await choices()
            for p in Set([s.active, plan.place, plan.backup, await state(Self.second).active].compactMap { $0 }) where (try? await ledger.isUnsure(p)) != false { unsure.insert(p) } }
        for r in c.roots where isEmpty || unsure.contains(r.id) { guard await answers(r, 5) else { unheard = unheard || unsure.contains(r.id); continue }
            let top = URL(fileURLWithPath: r.path).appending(path: "history")
            found += await Task.detached { ((try? FileManager.default.contentsOfDirectory(atPath: top.path)) ?? []).filter { component($0) && !$0.hasPrefix(".") && (mac == nil ? CopyDrive.isMine(top.appending(path: $0), writer) : $0 == mac) }.flatMap { m in ((try? CopyFolder(url: top.appending(path: m)).open(create: false)).flatMap { try? CopyRun.onDrive($0, m).copies } ?? []).filter { ($0.id == id2 || $0.chat == id2 && $0.kind.isChat) && !known.contains($0.id + "\n" + r.id) } } }.value.map { ($0, r.id, false) } }
        // And what still waits on this Mac for one of them.
        for p in unsure { let there = Set(found.map(\.copy.id)), waits = CopyFolder(url: CopyRun.waiting(p, base)), mine = name(s, p, c)
            found += await Task.detached { ((try? waits.open(create: false)).flatMap { try? CopyRun.onDrive($0, nil).copies } ?? []).filter { $0.chat == id2 && $0.kind.isChat && !there.contains($0.id) } }.value.map { var x = $0; x.mac = mine; return (x, p, false) } }
        guard !found.isEmpty else { throw Failure(.notFound, "No saved chat has that ID.", fix: "MacAgentHelper find TEXT --saved") }
        // An older copy is never given in place of a newer one without a word.
        let exact = found.contains { $0.copy.id == id }, last = found.max { Copy.earlier($0.copy, $1.copy) }!.copy, newest = last.id
        if !exact {
            if unheard { throw Self.unconfirmed }
            guard Set(found.map { $0.copy.mac + "/" + $0.copy.key }).count == 1 else { throw Failure(.ambiguous, "More than one saved chat has that ID. Choose a dated version to restore.", fix: "MacAgentHelper find TEXT --saved") }
            if last.checked == nil { throw Failure(.notMet, "The newest version of this chat still waits for its drive. To restore it from this Mac, ask for \(newest).", fix: "MacAgentHelper restore \(newest) --to FOLDER") }
            if !Copy.ambiguous(found.map { $0.copy }).isEmpty {
                throw Failure(.ambiguous, "More than one saved chat has that ID. Choose a dated version to restore.", fix: "MacAgentHelper find TEXT --saved")
            }
        }
        var away: String?
        for f in found where f.copy.id == (exact ? id : newest) && !f.damaged {
            // One that waits for a drive that is off the list is still here.
            let root = c.roots.first { $0.id == f.place }, here = if let root { await reachable(root, indexing: indexing) } else { false }
            if indexing { try Task.checkCancellation() }
            let at = [here ? CopyFolder(url: URL(fileURLWithPath: root!.path).appending(path: "history").appending(path: f.copy.mac)) : nil, CopyFolder(url: base.appending(path: "history-waiting").appending(path: Text.shortHash(f.place)).appending(path: "copies"))].compactMap { $0 }.compactMap { try? $0.open(create: false) }
            if f.copy.pieces.allSatisfy({ p in at.contains { $0.parts.has(p.part.name) } }) { return Source(copy: f.copy, place: f.place, at: at) }
            if !here { away = away ?? root.map { Text.safe($0.title, max: 40) } }
        }
        if let away { throw Failure(.notMet, "This saved chat is on a drive that is away. Reconnect “\(away)”.") }
        throw exact ? Self.failed : Self.unconfirmed
    }
    private static let unconfirmed = Failure(.failed, "The latest version is unconfirmed. Choose a dated version to restore.", fix: "MacAgentHelper find TEXT --saved")
    private static let failed = Failure(.failed, "Restore failed its check. Choose another version.", fix: "MacAgentHelper find TEXT --saved")
    private static func load(_ p: Piece, _ at: [CopyFolder.Open]) throws -> Data {
        for f in at where f.parts.has(p.part.name) { if let d = try? f.load(p.part) { return d } }; throw Damaged(name: p.part.name)
    }
    /// A copy that could not be read back is shown as damaged from then on, until it was copied again.
    private func damaged(_ x: Source, _ name: String) async {
        let c = await conf(); guard let r = c.roots.first(where: { $0.id == x.place }), await answers(r, 5) else { return }
        try? await ledger.bad([name], place: x.place, mac: x.copy.mac); var s = await state(); s.failed = true
        if !s.problems.contains(where: { $0.id == "copy" }) { s.problems.append(CopyProblem("copy", "A saved chat didn’t match. Earlier versions are kept. Check the drive.", provider: x.copy.provider, fix: "MacAgentHelper backup")) }; try? await save(s)
    }
    public func restore(_ version: String, to folder: URL) async throws -> URL { try await restore(version, to: folder, mac: nil) }
    public func restore(_ version: String, to folder: URL, mac: String?) async throws -> URL { try await restored(version, to: folder, mac: mac).folder }
    public func restored(_ version: String, to folder: URL, mac: String?) async throws -> RestoredChat {
        if !isRunning, (try? await ready()) != nil { await follow() }
        let c = await conf(), home = home, base = base
        // Before anything is looked up: when the chat is not here, the older backup is asked for it, with the same folder.
        try await Task.detached {
            guard folder.path.hasPrefix("/"), component(folder.lastPathComponent) else { throw Failure(.usage, "Give a full path to a new folder.") }
            guard absent(folder) else { throw Failure(.notMet, "Folder exists. Choose another name.") }
            let parent = folder.deletingLastPathComponent().resolvingSymlinksInPath()
            guard (try? directory(parent)) != nil, !CopyDrive.touches(parent.appending(path: folder.lastPathComponent), CopyDrive.working(home: home, config: c) + Self.archives(c, base), inside: true) else { throw Failure(.notMet, "Folder check failed. Choose another folder.") }
        }.value
        let x = try await open(version, mac: mac), v = x.copy, at = x.at, whole = mac == nil ? await readable(v, x.place, c) : nil
        do { return try await Task.detached {
            let parent = folder.deletingLastPathComponent().resolvingSymlinksInPath(), to = parent.appending(path: folder.lastPathComponent), no = Failure(.notMet, "Couldn’t save safely here. Existing files are unchanged. Choose another folder.")
            guard (try? directory(parent)) != nil, !CopyDrive.touches(to, CopyDrive.working(home: home, config: c) + Self.archives(c, base), inside: true) else { throw Failure(.notMet, "Folder check failed. Choose another folder.") }
            guard freeBytes(parent).map({ $0 > v.bytes * 2 + (whole?.bytes ?? 0) + 1_000_000 }) != false else { throw Failure(.notMet, "Not enough free space for the restored chat. Choose another folder.") }
            // It has the name that was asked for only once everything in it is whole. A helper that is stopped half way leaves NAME.part behind, which nobody takes for the chat.
            let names = (1...9).map { to.lastPathComponent + ($0 == 1 ? "" : ".\($0)") + ".part" }.filter(component).map { parent.appending(path: $0) }
            guard let work = names.first(where: { (try? directory($0, create: true, exclusive: true)) != nil }) else { throw no }
            var made: [String] = [], done = false, missing: [RestoredChat.Part] = []; guard let new = try? HeldFolder(work) else { rmdir(work.path); throw no }
            defer { if !done { for n in made { new.undo(n) }; rmdir(work.path) } }                                      // only what this call made
            var leaf = (v.name as NSString).lastPathComponent; if leaf.hasSuffix(".zst") { leaf = String(leaf.dropLast(4)) }; if !component(leaf) || leaf.hasPrefix(".") || leaf == "Chat.md" { leaf = "copy" }
            do {
                // The one in the readable folder has the tool output too. One that cannot be read, or is not what was saved, is passed over.
                let isWhole = whole.map { w in (try? new.create(leaf) { put in try w.folder.read(w.path, bytes: w.bytes, sum: w.sum, put) }) != nil } ?? false
                if !isWhole { try new.create(leaf) { put in for p in v.pieces { try put(try Self.load(p, at)) } } }; made.append(leaf)
                // At All the readable one is the original itself. At Core it has all but pictures and what looked like a login.
                let lacks: [RestoredChat.Part] = !v.kind.isChat || isWhole && whole?.isExact == true ? [] : RestoredChat.Part.allCases.filter { p in
                    switch p { case .tools: !isWhole && v.left["tools"] != nil; case .pictures: v.left["pictures"] != nil; case .private: v.left["private"] != nil; case .other: !isWhole && v.left.keys.contains { !["tools", "pictures", "private", "opaque"].contains($0) } } }
                missing = lacks
                if v.kind.isChat { try new.create("Chat.md") { put in
                    func say(_ s: String) throws { try put(Data(s.utf8)) }
                    try say("# \(Text.safe(v.title, max: 80))\n\n" + (v.left.isEmpty ? "" : "Tool output, pictures and private details were left out when this was saved.\n\n")); var carry = Data()
                    for p in v.pieces { try Self.each(try Self.load(p, at), &carry) { row in if let o = try? JSONDepth.safeObject(with: row) as? [String: Any], let w = ChatFacts.words(o, v.provider) { try say((w.fromPerson ? "## You\n\n" : "## \(v.provider.title)\n\n") + w.text + "\n\n") } } }
                }; made.append("Chat.md") }
                // Never over something that took the name meanwhile. Where a drive cannot promise that itself, it is looked at just before.
                if renamex_np(work.path, to.path, UInt32(RENAME_EXCL)) != 0 { guard [ENOTSUP, EINVAL].contains(errno), absent(to), rename(work.path, to.path) == 0 else { throw no } }
            } catch let d as Damaged { throw d } catch { throw no }
            done = true; return RestoredChat(folder: to, missing: missing)
        }.value } catch let d as Damaged { await damaged(x, d.name); throw Self.failed }
    }
    private struct Readable: Sendable { var folder: KeptFolder, path: String, bytes: Int64, sum: String, isExact: Bool }
    /// The same chat in the readable folder, when that is the very state of the original this version was made from.
    private func readable(_ v: Copy, _ place: String, _ c: Config) async -> Readable? {
        guard v.kind.isChat, !v.name.hasSuffix(".zst"), let raw = c.roots.first(where: { $0.id == place }) ?? (place == HistoryPlan.here ? Self.here(base) : nil), await answers(raw, 5) else { return nil }
        let end = "/" + (v.name as NSString).lastPathComponent
        for l in [HistoryLevel.all, .core] {
            let rows = (try? await context.db.run("SELECT path,record FROM originals_file WHERE place=? AND mac=? AND level=? AND substr(path,-length(?))=?", [.text(place), .text(v.mac), .text(l.rawValue), .text(end), .text(end)])) ?? []
            for r in rows { guard let p = r["path"]?.string, let s = try? JSONDecoder().decode(SavedOriginal.self, from: Data((r["record"]?.string ?? "").utf8)), s.left == nil else { continue }
                let m = s.mark.split(separator: " "); guard m.count > 2, Int64(m[0]) == v.size, UInt64(m[1]) == v.inode, let t = Double(m[2]), abs(t - v.modified.timeIntervalSince1970) < 0.001 else { continue }
                if let f = try? KeptFolder(URL(fileURLWithPath: raw.path), level: l, mac: v.mac, writer: writer) { return Readable(folder: f, path: p, bytes: s.dst, sum: s.dstSum, isExact: l == .all) } }
        }
        return nil
    }
    private static func archives(_ c: Config, _ base: URL) -> [URL] { c.roots.map { URL(fileURLWithPath: $0.path).appending(path: "history") } + [base] }
    static func each(_ d: Data, _ carry: inout Data, _ f: (Data) throws -> Void) rethrows {
        // Each byte belongs to one line. Never copy the entire remaining
        // piece for every newline in a large collection of short messages.
        var start = d.startIndex
        while start < d.endIndex, let i = d[start...].firstIndex(of: 10) {
            if carry.isEmpty { try f(Data(d[start..<i])) }
            else { carry.append(contentsOf: d[start..<i]); try f(carry); carry = Data() }
            start = i + 1
        }
        if start < d.endIndex { carry.append(contentsOf: d[start...]) }
    }
    public func lines(_ version: String, _ line: @escaping @Sendable (Data) -> Void) async throws {
        let x = try await open(version, mac: nil, indexing: true), stop = CopyFlag()
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                    OwnThread.run {
                        do {
                            var carry = Data()
                            for p in x.copy.pieces {
                                if stop.isSet { throw CancellationError() }
                                try Self.each(Self.load(p, x.at), &carry) {
                                    if stop.isSet { throw CancellationError() }
                                    line($0)
                                }
                            }
                            if !carry.isEmpty && !stop.isSet { line(carry) }
                            done.resume()
                        } catch { done.resume(throwing: error) }
                    }
                }
            } onCancel: { stop.isSet = true }
            try Task.checkCancellation()
        } catch let d as Damaged { await damaged(x, d.name); throw Self.failed }
    }

    // MARK: The week
    public func week(_ span: DateInterval) async throws -> HistoryWeek {
        try await ready(); let c = await conf(), s = await state(), a = span.start.timeIntervalSince1970, b = span.end.timeIntervalSince1970, kinds = "kind IN ('chats','subagents','archived')"
        var rows: [HistoryWeek.Row] = []
        for p in Provider.allCases {
            let done = try await ledger.number("SELECT COUNT(DISTINCT chat) AS n FROM copies_version WHERE mac=? AND provider=? AND \(kinds) AND checked>=? AND checked<?", [.text(name(s, s.active, c)), .text(p.rawValue), .real(a), .real(b)])
            let wait = try await ledger.number("SELECT COUNT(DISTINCT chat) AS n FROM copies_version WHERE mac=? AND provider=? AND \(kinds) AND waiting=1", [.text(name(s, s.active, c)), .text(p.rawValue)]) + (s.waitingBy[p.rawValue] ?? 0)
            if done + wait > 0 { rows.append(.init(provider: p.rawValue, chats: done, waiting: wait, why: wait > 0 ? s.wait?.text : nil)) }
        }
        let runs = try await context.db.run("SELECT started,problem FROM copies_run WHERE started>=? AND started<? AND finished IS NOT NULL ORDER BY started", [.real(a), .real(b)]); var gap: HistoryWeek.Gap?
        if let i = runs.firstIndex(where: { $0["problem"]?.string != nil }), let t = runs[i]["started"]?.double { gap = .init(from: Date(timeIntervalSince1970: t), to: runs[(i + 1)...].first { $0["problem"]?.string == nil }?["started"]?.double.map { Date(timeIntervalSince1970: $0) }, why: runs[i]["problem"]?.string ?? "") }
        return HistoryWeek(from: span.start, to: span.end, chats: rows.reduce(0) { $0 + $1.chats }, waiting: rows.reduce(0) { $0 + $1.waiting }, byProvider: rows, gap: gap, changes: [])
    }
}
