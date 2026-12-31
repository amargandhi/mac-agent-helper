import CryptoKit
import Darwin
import Foundation
import HelperCore

private let lifetime: TimeInterval = 30 * 86400
private let damaged = Failure(.failed, KeptWords.recordsCopy)
private let missing = Failure(.notFound, KeptWords.recordsMissing)
private let stale = Failure(.stale, KeptWords.recordsChanged)

public actor RecordsStore: RecordsService {
    enum Step: CaseIterable, Sendable { case planned, created, copied, checked, deleted, noted, committed }
    private var nextPurge: Date?; private(set) var looks = 0      // looks: how often it went through what was cleared
    let db: Database; var isWiping = false, longest = Duration.zero       // longest: the longest step of the last wipe
    private let files: RecordFiles, clock: @Sendable () -> Date
    public init(db: Database, base: URL, macID: String = "", repairChats: (@Sendable (isolated Database, Int64) throws -> Void)? = nil, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.db = db; self.clock = clock; files = RecordFiles(base: base, mac: macID, repairChats: repairChats)
    }
    init(db: Database, base: URL, macID: String, clock: @escaping @Sendable () -> Date,
         space: Int64? = nil, after: @escaping @Sendable (Step) throws -> Void) {
        self.db = db; self.clock = clock; files = RecordFiles(base: base, mac: macID, space: space, after: after)
    }
    // Actor calls can interleave at every await. Include recovery and removal in
    // the same turn, even when two stores have different handles to one file.
    fileprivate func perform<T: Sendable>(
        _ work: @Sendable (Database, Database, RecordFiles) async throws -> T
    ) async throws -> T {
        let db = db, files = files
        let path = try await db.recordsPath()
        return try await RecordTurns.shared.run(path) {
            try await withTaskExecutorPreference(Lanes.work) {
                guard let worker = try await db.reader() else { throw damaged }
                // reader() opens read/write with query_only set. This private
                // handle also writes the attached archive and restores rows.
                try await worker.run("PRAGMA query_only=OFF")
                try await worker.recover(files)
                return try await work(db, worker, files)
            }
        }
    }
    public func preview(_ group: RecordGroup) async throws -> RecordsPreview {
        try await perform { _, worker, files in
            try await worker.reading { try Selection(group, files.mac, $0).preview }
        }
    }
    public func clear(_ group: RecordGroup, mark: String) async throws -> ClearedRecords {
        guard marks(try await preview(group).mark, fits: mark) else { throw stale }           // before anything goes
        nextPurge = nil
        let now = clock(); return try await DatabaseCare.withoutCopies(await db.file()) { try await clear(group, mark, now) }
    }
    private func clear(_ group: RecordGroup, _ mark: String, _ now: Date) async throws -> ClearedRecords {
        // The helper goes on writing its readings. When one came in between, everything is copied again.
        for turn in 0..<8 {
            do {
                let result = try await perform { db, worker, files in
                    try await files.clear(group, mark, now, db, worker)
                }
                await PaceCache.shared.forget(group, db: db)
                return result
            } catch is Moved { try await Task.sleep(for: .milliseconds(100 * (turn + 1))) }
        }
        throw stale
    }
    public func cleared() async -> [ClearedRecords] {
        let now = clock()
        do { return try await perform { _, worker, _ in
            try await worker.savedRecords().filter { $0.until > now }
        } } catch { report(error); return [] }
    }
    public func restore(_ id: String) async throws {
        nextPurge = nil      // the next look also mends what was cut short here
        let now = clock()
        let group = try await perform { _, worker, files in
            guard let saved = try await worker.savedEntries().first(where: { $0.item.id == id && $0.item.until > now }) else { throw missing }
            try await worker.restoreRecord(saved.item, saved.jobRows, files)
            return saved.item.group
        }
        await PaceCache.shared.forget(group, db: db)
    }
    public func deleteNow(_ id: String) async throws {
        nextPurge = nil
        try await perform { _, worker, files in
            guard try await worker.savedRecords().contains(where: { $0.id == id }) else { throw missing }
            try await worker.discardRecord(id, files)
        }
    }
    /// Asked every minute, and looked at once an hour: what was cleared stays for thirty days. Every look opens a connection of its own to the whole database.
    public func purgeOld() async {
        let now = clock(); if let nextPurge, (0...Self.purges).contains(nextPurge.timeIntervalSince(now)) { return }
        if await purgeOld(now: now) { nextPurge = now.addingTimeInterval(Self.purges) }
    }
    static let purges: TimeInterval = 3600
    /// False when it could not be done.
    @discardableResult public func purgeOld(now: Date) async -> Bool {
        looks += 1
        do { try await perform { _, worker, files in
            let all = try await worker.savedRecords(), due = try await worker.due("records.due", Dictionary(all.map { ($0.id, $0.until) }) { a, _ in a }, now: now)
            for item in all where due.contains(item.id) { try await worker.discardRecord(item.id, files) }
        }; return true } catch { report(error); return false }
    }
    /// One turn with a connection of its own.
    func turn<T: Sendable>(_ work: @Sendable (isolated Database) throws -> T) async throws -> T { try await perform { _, w, _ in try await work(w) } }
    /// With the note that it is done, in one go. A task of its own: when its turn is over, a writing that has just ended must not be done once more.
    func vacuum() async throws { try await Task { try await perform { _, w, _ in try await w.run("PRAGMA secure_delete=FAST"); try await w.run("VACUUM"); try await Wiping.done("rewrite", w) } }.value }
    func report(_ error: Error) {
        FileHandle.standardError.write(Data("records: \((error as? Database.SQLError)?.code ?? -1)\n".utf8))
    }
}

private actor RecordTurns {
    static let shared = RecordTurns()
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]

    func run<T: Sendable>(_ path: String, _ body: @Sendable () async throws -> T) async throws -> T {
        if waiting[path] == nil { waiting[path] = [] }
        else { await withCheckedContinuation { waiting[path]!.append($0) } }
        defer {
            if waiting[path]!.isEmpty { waiting[path] = nil }
            else { waiting[path]!.removeFirst().resume() }
        }
        try Task.checkCancellation()
        return try await body()
    }
}

/// Something was written while the copy was made.
private struct Moved: Error {}
private struct RecordRevision: Equatable, Sendable {
    let external: Int64, local: Int64, schema: Int64
}

private extension Database {
    func recordsPath() throws -> String {
        guard let path = try run("PRAGMA database_list").first(where: { $0["name"]?.string == "main" })?["file"]?.string,
              !path.isEmpty else { throw damaged }
        return path
    }
    // Compare only on the same handle. data_version excludes our own commits.
    func revision() throws -> RecordRevision {
        guard let external = try run("PRAGMA main.data_version").first?["data_version"]?.int,
              let schema = try run("PRAGMA main.schema_version").first?["schema_version"]?.int,
              let local = try run("SELECT total_changes() n").first?["n"]?.int else { throw damaged }
        return RecordRevision(external: external, local: local, schema: schema)
    }
    func restoreRecord(_ item: ClearedRecords, _ jobRows: Int?, _ files: RecordFiles) throws { try files.restore(item, jobRows, self) }
    func discardRecord(_ id: String, _ files: RecordFiles) throws { try files.discard(id, self) }
    func recover(_ files: RecordFiles) throws {
        try run(Cleared.table)
        for r in try run("SELECT id FROM records_cleared WHERE state IN ('copying','removing','restoring_done')") {
            guard let id = r["id"]?.string else { throw damaged }
            try files.finish(id, self)
        }
    }
    func savedRecords() throws -> [ClearedRecords] {
        try savedEntries().map { $0.item }
    }
    func savedEntries() throws -> [(item: ClearedRecords, jobRows: Int?)] {
        try run("SELECT * FROM records_cleared WHERE state='saved' ORDER BY at DESC").map { r in
            guard let id = r["id"]?.string, let group = r["what"]?.string.flatMap(RecordGroup.init(rawValue:)),
                  let t = r["at"]?.double, let n = r["rows"]?.int, let bytes = r["bytes"]?.int else { throw damaged }
            let at = Date(timeIntervalSince1970: t), jobs = r["job_rows"]?.int
            guard n >= 0, (jobs ?? 0) >= 0, (jobs ?? 0) <= Int64.max - n else { throw damaged }
            let item = ClearedRecords(id: id, group: group, at: at, until: at.addingTimeInterval(lifetime),
                                      rows: Int(n + (jobs ?? 0)), bytes: bytes)
            return (item, jobs.map { Int($0) })
        }
    }
}

private struct Table: Sendable {
    let name: String, first: String, last: String, filter: String
    init(_ name: String, _ first: String = "NULL", _ last: String? = nil, where filter: String = "1") {
        self.name = name; self.first = first; self.last = last ?? first; self.filter = filter
    }
    var columns: String { name == "history_fts" ? "rowid,body" : "*" }
    var target: String { name == "history_fts" ? "history_fts(rowid,body)" : name }
    var isJob: Bool { name.hasPrefix("job_") }
}

/// The same group from the same day on, and about as many notes as were shown. A few come and go every minute, and that is no reason to ask again.
private func marks(_ now: String, fits shown: String) -> Bool {
    let a = now.split(separator: "."), b = shown.split(separator: "."); guard a.count == 2, b.count == 2, a[1] == b[1], let n = Int(a[0]), let m = Int(b[0]), m >= 0 else { return false }
    return abs(n - m) <= max(500, m / 50)
}

private struct Selection: Sendable {
    let tables: [Table], preview: RecordsPreview, local: String
    let jobRows: Int?   // nil for one inventory, zero for a card inventory with no rows
    static func names(_ schema: String, _ d: isolated Database) throws -> Set<String> {
        Set(try d.run("SELECT name FROM \(schema).sqlite_master WHERE type='table'").compactMap { $0["name"]?.string })
    }
    // Children go first. Filters may still consult the parent when deleting.
    static func plan(_ group: RecordGroup, _ me: Int64, _ names: Set<String>) -> [Table] {
        switch group {
        case .tokens:
            let alone = names.contains("usage_copy") ? "AND NOT EXISTS (SELECT 1 FROM usage_copy c WHERE c.key=usage_request.key AND c.mac<>\(me))" : ""
            let mine = "mac IN (0,\(me)) \(alone)"
            let shared = names.contains("usage_copy") ? "OR EXISTS (SELECT 1 FROM usage_copy c WHERE c.key=r.key AND c.mac<>\(me))" : ""
            // Unknown ownership can mean a tie between peers. Keep such hours and have the counter sum them again.
            func hour(_ t: String) -> String { names.contains("usage_copy") ? """
                mac=\(me) OR (mac=0 AND NOT EXISTS (SELECT 1 FROM usage_request r JOIN usage_copy c ON c.key=r.key
                WHERE r.at>=\(t).hour AND r.at<\(t).hour+3600 AND r.mac=0 AND c.mac<>\(me)))
                """ : "mac IN (0,\(me))" }
            return [
                Table("usage_t3", where: "k IN (SELECT key FROM usage_request WHERE \(mine))"),
                Table("usage_proof", where: "key IN (SELECT key FROM usage_request WHERE \(mine))"), Table("usage_miss", where: "key IN (SELECT key FROM usage_request WHERE \(mine))"),
                Table("usage_run", "at", where: "NOT EXISTS (SELECT 1 FROM usage_request r WHERE r.run=usage_run.run AND (r.mac NOT IN (0,\(me)) \(shared)))"),
                Table("usage_hour", "hour", where: hour("usage_hour")), Table("usage_work", "hour", where: hour("usage_work")),
                Table("usage_request", "at", where: mine), Table("usage_copy", where: "mac=\(me)"),
                Table("usage_total", "until", where: "mac=\(me)"), Table("history_usage", "at"), Table("usage_old"),
                Table("sample", "at", where: "series GLOB 'tokens/*' AND src<>'peer'")]
        case .limits:
            // A peer's graph may also have contributed to a period. There is no Mac column on a merged period.
            let peer = "EXISTS (SELECT 1 FROM sample s WHERE s.src='peer' AND s.series='usage/'||account||'/'||window AND s.at BETWEEN first_at AND last_at)"
            return [
                Table("limit_period", "first_at", "last_at", where: "NOT \(peer)"),
                Table("limit_plan", "since", where: "NOT EXISTS (SELECT 1 FROM sample s WHERE s.src='peer' AND instr(s.series,'usage/'||account||'/')=1 AND s.at=since)"),
                Table("limit_reset", "observed"), Table("limit_reset_log", "observed"),
                Table("limit_rate", "a", "b", where: "NOT EXISTS (SELECT 1 FROM sample s WHERE s.src='peer' AND s.series='usage/'||account||'/'||window AND s.at BETWEEN a AND b)"),
                Table("limit_stop", "at"), Table("limit_codex", "at"),
                Table("limit_work", "a", "b"), Table("window_stop", "at"), Table("window_size", "made"),
                Table("limit_old", "at"), Table("old_copy_reading", "at"), Table("old_copy_file", "imported"), Table("limit_credit", "first", "last"), Table("limit_credits", "at"), Table("usage_seen_limit", "at"),
                Table("sample", "at", where: """
                    src<>'peer' AND (series GLOB 'usage/*' OR (series GLOB 'resets/*' AND NOT EXISTS
                    (SELECT 1 FROM sample p WHERE p.src='peer' AND p.series='usage/'||substr(sample.series,8) AND p.at=sample.at)))
                    """)]
        case .chats:
            let mine = "mac=\(me) OR (mac=0 AND NOT EXISTS (SELECT 1 FROM run_note n WHERE n.run=run_fact.run AND n.mac<>\(me)))"
            return [
                Table("job_rule_use", "at", where: "mac=\(me)"),
                Table("rule_text", where: "rule NOT IN (SELECT rule FROM job_rule_use WHERE mac<>\(me))"),
                Table("rule_place", "first", "last", where: "rule NOT IN (SELECT rule FROM job_rule_use WHERE mac<>\(me))"),
                // The copy is made before the uses go. A rule another Mac will still use stays here.
                Table("job_rules", where: "id NOT IN (SELECT rule FROM job_rule_use WHERE mac<>\(me))"),
                Table("job_test", "at", where: "mac=\(me)"), Table("job_commit", "at", where: "mac=\(me)"),
                Table("job_start", "nullif(at,1e11)", where: "mac=\(me)"),
                Table("run_part", "q", where: "fact IN (SELECT id FROM run_fact WHERE \(mine))"),
                Table("run_fact", "first", "last", where: mine), Table("run_note", where: "mac=\(me)"),
                Table("run_start", "at", where: "mac=\(me)"), Table("run_thread", where: "mac=\(me)"), Table("run_halt", "at", where: "mac=\(me)"),
                Table("run_tally", "at"), Table("run_title"), Table("run_again", "modified"), Table("past_end", "modified"),
                Table("run_route", "at", where: "NOT EXISTS (SELECT 1 FROM run_note n WHERE n.run=run_route.run AND n.mac<>\(me))"),
                Table("run_route_local", "at", where: "NOT EXISTS (SELECT 1 FROM run_note n WHERE n.run=run_route_local.run AND n.mac<>\(me))"),
                Table("run_later"), Table("run_dirty", where: "NOT EXISTS (SELECT 1 FROM run_note n WHERE n.run=run_dirty.run AND n.mac<>\(me))"),
                Table("history_fts"), Table("history_messages", "at"), Table("history_runs", "started", "last_seen"),
                Table("history_claims"), Table("history_verdicts")]
        }
    }
    init(_ group: RecordGroup, _ mac: String, _ d: isolated Database) throws {
        let names = try Self.names("main", d)
        // During the first count there may be no coverage yet. Never guess which numbered Mac is ours.
        var identity = mac
        if identity.isEmpty, group != .limits, names.contains("usage_name") {
            if let coverage = try d.get("usage_coverage") {
                identity = try Wire.decoder().decode(UsageCoverage.Mac.self, from: Data(coverage.utf8)).id
            }
            if identity.isEmpty {
                let sources = ["usage_copy", "run_note"].filter(names.contains).map { "SELECT mac FROM \($0) WHERE rev>0" }
                if !sources.isEmpty {
                    let ids = try d.run("SELECT text FROM usage_name WHERE id IN (\(sources.joined(separator: " UNION ")))")
                    if ids.count == 1 { identity = ids.first?["text"]?.string ?? "" }
                }
            }
            guard !identity.isEmpty else { throw damaged }
        }
        local = identity
        let me = names.contains("usage_name") && !identity.isEmpty ? try d.run("SELECT id FROM usage_name WHERE text=?", [.text(identity)]).first?["id"]?.int ?? -1 : -1
        tables = Self.plan(group, me, names).filter { names.contains($0.name) }
        var rows = 0, jobs: Int?, bytes: Int64 = 0, dates: [Double] = []
        for t in tables {
            let fields = try d.run("SELECT name FROM pragma_table_info(?)", [.text(t.name)]).compactMap { $0["name"]?.string }
            let size = fields.map { "coalesce(octet_length(\"\($0)\"),0)" }.joined(separator: "+")
            guard let r = try d.run("SELECT count(*) n,min(\(t.first)) a,max(\(t.last)) b,sum(8+\(size)) z FROM main.\(t.name) WHERE \(t.filter)").first,
                  let n = r["n"]?.int else { throw damaged }
            let z = r["z"]?.int ?? 0, span = [r["a"]?.double, r["b"]?.double].compactMap { $0 }
            rows += Int(n); bytes += z; dates += span
            if t.isJob { jobs = (jobs ?? 0) + Int(n) }
        }
        jobRows = jobs
        let signature = "\(group.rawValue)|\(identity)|\(Int((dates.min() ?? 0) / 86400))"
        let mark = "\(rows)." + SHA256.hash(data: Data(signature.utf8)).prefix(9).map { String(format: "%02x", $0) }.joined()
        preview = .init(group: group, rows: rows, from: dates.min().map(Date.init(timeIntervalSince1970:)),
                        to: dates.max().map(Date.init(timeIntervalSince1970:)), bytes: bytes, mark: mark)
    }
}

private struct RecordFiles: Sendable {
    let base: URL, mac: String
    var space: Int64?
    var repairChats: (@Sendable (isolated Database, Int64) throws -> Void)?
    var after: @Sendable (RecordsStore.Step) throws -> Void = { _ in }
    var folder: URL { base.appendingPathComponent("deleted-records", isDirectory: true) }
    func path(_ id: String) throws -> String {
        guard UUID(uuidString: id)?.uuidString == id else { throw missing }
        if mkdir(folder.path, 0o700) != 0 && errno != EEXIST { throw damaged }
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw damaged }
        defer { close(fd) }
        guard fchmod(fd, 0o700) == 0 else { throw damaged }
        return folder.appendingPathComponent(id + ".sqlite").path
    }
    func finish(_ id: String, _ d: isolated Database) throws {
        let file = try path(id)
        for suffix in ["-journal", "-wal", "-shm", ""] {
            if unlink(file + suffix) != 0 && errno != ENOENT { throw damaged }
        }
        try d.run("DELETE FROM records_cleared WHERE id=?", [.text(id)])
    }
    func discard(_ id: String, _ d: isolated Database) throws {
        try d.transaction { d in
            let what = try d.run("SELECT what FROM records_cleared WHERE id=?", [.text(id)]).first?["what"]?.string
            try d.run("UPDATE records_cleared SET state='removing' WHERE id=?", [.text(id)])
            try Wipe.mark(what == RecordGroup.chats.rawValue ? Wipe.history : [], d)
        }
        try finish(id, d)
    }
    func attached<T>(_ file: String, _ d: isolated Database, _ work: (isolated Database) throws -> T) throws -> T {
        var s = stat()
        guard lstat(file, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1, s.st_mode & 0o777 == 0o600 else { throw damaged }
        try d.run("ATTACH DATABASE ? AS saved", [.text(file)])
        let result: T
        do { result = try work(d) }
        catch { try d.run("DETACH DATABASE saved"); throw error }
        try d.run("DETACH DATABASE saved")
        return result
    }

    func clear(_ group: RecordGroup, _ mark: String, _ now: Date,
               _ shared: Database, _ worker: Database) async throws -> ClearedRecords {
        let id = UUID().uuidString, file = try path(id)
        // Reserve the name before creating anything. Recovery only needs the id.
        try await worker.run("INSERT INTO records_cleared(id,what,at,state) VALUES(?,?,?,'copying')",
                             [.text(id), .text(group.rawValue), .real(now.timeIntervalSince1970)])
        try after(.planned)
        let fd = open(file, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            try await worker.run("DELETE FROM records_cleared WHERE id=?", [.text(id)])
            throw damaged
        }
        close(fd)
        try after(.created)
        let sharedRevision = try await shared.revision()
        let workerRevision = try await worker.revision()
        let selection = try await copy(group, mark, file, worker)
        let p = selection.preview
        try Task.checkCancellation()

        // Keep large indexed deletes off the shared actor too. A single WAL
        // commit keeps readers on the old snapshot until all tables and the
        // note are ready, including if the process dies during a delete.
        // A small selection can still require scanning a large peer history.
        let pages = try await worker.run("PRAGMA main.page_count").first?["page_count"]?.int
        let large = p.rows > 5_000 || p.bytes > 4_194_304 || (pages ?? .max) > 1_024
        let writer = large ? worker : shared
        try await writer.transaction { d in
            let current = try d.revision()
            // The worker's own changes were exclusively to the attached file.
            guard large ? current.external == workerRevision.external : current == sharedRevision else { throw Moved() }
            try boundaries(group, now, selection, d)
            for t in selection.tables { try d.run("DELETE FROM main.\(t.name) WHERE \(t.filter)") }
            if group == .chats {
                // The second index is contentless. The message triggers queue it again on restore.
                let names = try Selection.names("main", d)
                for t in ["history_words", "history_words_due"] where names.contains(t) { try d.run("DELETE FROM \(t)") }
            }
            try after(.deleted)
            // 95a9afa0 checks rows against inventory and ignores additional columns.
            // Keep the second total in main so even a missing card inventory is detected.
            if let jobs = selection.jobRows {
                if try d.run("SELECT 1 FROM pragma_table_info('records_cleared') WHERE name='job_rows'").isEmpty {
                    try d.run("ALTER TABLE records_cleared ADD COLUMN job_rows INTEGER")
                }
                try d.run("UPDATE records_cleared SET job_rows=? WHERE id=?", [.int(Int64(jobs)), .text(id)])
            }
            func date(_ t: Date?) -> Database.Value { t.map { .real($0.timeIntervalSince1970) } ?? .null }
            try d.run("UPDATE records_cleared SET state='saved',rows=?,bytes=?,from_at=?,to_at=? WHERE id=? AND state='copying'",
                      [.int(Int64(p.rows - (selection.jobRows ?? 0))), .int(p.bytes), date(p.from), date(p.to), .text(id)])
            guard try d.run("SELECT changes() n").first?["n"]?.int == 1 else { throw damaged }
            try d.set("records.change", id)
            try after(.noted)
        }
        try after(.committed)
        return .init(id: id, group: group, at: now, until: now.addingTimeInterval(lifetime), rows: p.rows, bytes: p.bytes)
    }

    func copy(_ group: RecordGroup, _ mark: String, _ file: String, _ d: isolated Database) throws -> Selection {
        let selection = try attached(file, d) { d in
            try d.run("PRAGMA saved.journal_mode=DELETE")
            try d.run("PRAGMA saved.synchronous=FULL")
            // Deferred BEGIN pins main for reading only. Only saved takes a
            // write lock. Count, schema, rows and inventory share one snapshot.
            try d.run("BEGIN DEFERRED")
            do {
                let selection = try Selection(group, mac, d), p = selection.preview
                guard marks(p.mark, fits: mark) else { throw stale }
                let free = try space ?? (FileManager.default.attributesOfFileSystem(forPath: folder.path)[.systemFreeSize] as? NSNumber)?.int64Value
                guard let free, free > p.bytes * 3 + 1_048_576 else { throw Failure(.notMet, KeptWords.recordsSpace) }
                try d.run("CREATE TABLE saved.inventory(name TEXT PRIMARY KEY, n INTEGER NOT NULL)")
                // A cleared group can outlive the reader that prepared its search text.
                // No stamp while something an older reader left still waits to be checked.
                if group == .chats {
                    let waits = try Selection.names("main", d).contains("history_mask_due") && !d.run("SELECT 1 FROM main.history_mask_due LIMIT 1").isEmpty
                    try d.run("CREATE TABLE saved.history_mask AS SELECT v FROM main.kv WHERE k='history_mask' AND ?=0", [.int(waits ? 1 : 0)])
                }
                if selection.jobRows != nil {
                    try d.run("CREATE TABLE saved.inventory_job(name TEXT PRIMARY KEY, n INTEGER NOT NULL)")
                }
                for t in selection.tables {
                    guard let sql = try d.run("SELECT sql FROM main.sqlite_master WHERE type='table' AND name=?", [.text(t.name)]).first?["sql"]?.string,
                          let start = sql.range(of: t.name) else { throw damaged }
                    try d.run(String(sql[..<start.lowerBound]) + "saved." + String(sql[start.lowerBound...]))
                    for index in try d.run("SELECT name,sql FROM main.sqlite_master WHERE type='index' AND tbl_name=? AND sql IS NOT NULL", [.text(t.name)]) {
                        guard let name = index["name"]?.string, var create = index["sql"]?.string, let i = create.range(of: name) else { throw damaged }
                        create.insert(contentsOf: "saved.", at: i.lowerBound)
                        try d.run(create)
                    }
                    try d.run("INSERT INTO saved.\(t.target) SELECT \(t.columns) FROM main.\(t.name) WHERE \(t.filter)")
                    let inventory = t.isJob ? "inventory_job" : "inventory"
                    try d.run("INSERT INTO saved.\(inventory) SELECT ?,count(*) FROM main.\(t.name) WHERE \(t.filter)", [.text(t.name)])
                }
                try d.run("COMMIT")
                return selection
            } catch {
                try d.run("ROLLBACK")
                throw error
            }
        }
        try after(.copied)
        // Reopen after the FULL commit so verification reads the flushed file.
        try attached(file, d) { d in
            try d.reading { try verify(selection.tables, selection.preview.rows, selection.jobRows, $0) }
        }
        try after(.checked)
        return selection
    }

    func verify(_ tables: [Table], _ rows: Int, _ jobRows: Int?, _ d: isolated Database) throws {
        let check = try d.run("PRAGMA saved.integrity_check")
        guard check.count == 1, check.first?["integrity_check"]?.string == "ok",
              try Selection.names("saved", d).contains("inventory_job") == (jobRows != nil) else { throw damaged }
        if let jobRows {
            let jobs = tables.filter(\.isJob)
            guard !jobs.isEmpty else { throw damaged }
            try verifyInventory("inventory_job", jobs, jobRows, d)
            try verifyInventory("inventory", tables.filter { !$0.isJob }, rows - jobRows, d)
        } else {
            // Both the installed helper and early job-card builds wrote a single inventory.
            try verifyInventory("inventory", tables, rows, d)
        }
    }

    func verifyInventory(_ name: String, _ tables: [Table], _ rows: Int, _ d: isolated Database) throws {
        guard try d.run("SELECT count(*) n FROM saved.\(name)").first?["n"]?.int == Int64(tables.count) else { throw damaged }
        var total: Int64 = 0
        for t in tables {
            guard let n = try d.run("SELECT n FROM saved.\(name) WHERE name=?", [.text(t.name)]).first?["n"]?.int,
                  try d.run("SELECT count(*) n FROM saved.\(t.name)").first?["n"]?.int == n else { throw damaged }
            total += n
        }
        guard total == Int64(rows) else { throw damaged }
    }

    func boundaries(_ group: RecordGroup, _ now: Date, _ selection: Selection, _ d: isolated Database) throws {
        let names = try Selection.names("main", d)
        // A peer can still ask from the last number it saw before the clear.
        if group != .limits {
            let table = group == .tokens ? "usage_copy" : "run_note", key = "records.rev." + table
            if names.contains(table) {
                let high = try d.run("SELECT max(rev) n FROM \(table) WHERE rev>0").first?["n"]?.int ?? 0
                try d.set(key, String(max(high, try d.get(key).flatMap(Int64.init) ?? 0)))
            }
        }
        if group == .tokens, names.contains("usage_dirty"),
           let requests = selection.tables.first(where: { $0.name == "usage_request" }) {
            try d.run("INSERT OR IGNORE INTO usage_dirty SELECT DISTINCT CAST(at/3600 AS INTEGER)*3600 FROM main.usage_request WHERE mac=0 AND (\(requests.filter))")
        }
        if group != .limits { try d.set("records.separate", "1") }
        // Also for a file that is read again from its beginning, after a repair for example: what is older than this stays gone.
        let all = try Cleared.all(group.rawValue, d) + [now.timeIntervalSince1970]; try Cleared.set(group.rawValue, all, d)
        if group == .chats { try d.set("records.local", selection.local) }
        guard group == .chats else { return }
        if names.contains("history_files") {
            // Keep only what the parser needs to resume, including the tail fingerprint and the session id.
            try d.run("""
                UPDATE history_files SET state=CAST(json_set(json_remove(CAST(state AS TEXT),'$.started','$.last','$.ended','$.title',
                '$.named','$.suggested','$.lines','$.waiting','$.mirror','$.mirrorKind','$.answerSeen'),'$.cleared',json('true')) AS BLOB)
                WHERE state IS NOT NULL AND json_valid(CAST(state AS TEXT))
                """)
        }
        if names.contains("usage_file") {
            // The token parser also accumulates tool calls. Leave its running token total alone.
            try d.run("""
                UPDATE usage_file SET mark=CAST(json_set(json_remove(CAST(mark AS TEXT),'$.state.tally','$.state.job.open','$.state.job.rules'),'$.cleared',json('true')) AS BLOB)
                WHERE mark IS NOT NULL AND json_valid(CAST(mark AS TEXT))
                """)
        }
    }

    /// Files that were read while this was cleared, and of which something was left out for it, are read once more.
    private func readAgain(_ group: RecordGroup, _ d: isolated Database) throws {
        let names = try Selection.names("main", d); func has(_ c: String, _ f: String) -> String { "\(c) IS NOT NULL AND json_valid(CAST(\(c) AS TEXT)) AND json_extract(CAST(\(c) AS TEXT),'$.\(f)') IS NOT NULL" }
        if group == .chats, names.contains("history_files") { try d.run("UPDATE history_files SET complete=0,state=NULL WHERE " + has("state", "gone")) }
        if group != .chats, names.contains("usage_file") { try d.run("UPDATE usage_file SET size=-1,mark=NULL WHERE " + has("mark", group == .tokens ? "gone" : "goneLimits")) }
        if group == .limits, try d.get("window.gone") != nil, names.contains("window_file") { try d.run("DELETE FROM window_file"); try d.run("DELETE FROM kv WHERE k='window.gone'") }
    }

    func restore(_ item: ClearedRecords, _ jobRows: Int?, _ d: isolated Database) throws {
        let file = try path(item.id)
        // Force the restored rows to disk before removing their only other copy.
        try d.run("PRAGMA main.synchronous=FULL")
        try attached(file, d) { d in
            // Hold the saved snapshot through the merge, without reserving
            // the main writer during the integrity scan.
            try d.run("BEGIN DEFERRED")
            do {
                let names = try Selection.names("saved", d)
                let tables = Selection.plan(item.group, 0, names).filter { names.contains($0.name) }
                try verify(tables, item.rows, jobRows, d)
                for t in tables.reversed() {
                    switch t.name {
                    case "job_rules":
                        // A new rule may have taken the old number. Join by fingerprint, keeping the numbers of rules that never left.
                        try d.run("INSERT OR IGNORE INTO main.job_rules(hash,kind,name,bytes) SELECT hash,kind,name,bytes FROM saved.job_rules")
                    case "rule_text":
                        try d.run("INSERT OR IGNORE INTO main.rule_text SELECT m.id,t.body FROM saved.rule_text t JOIN saved.job_rules s ON s.id=t.rule JOIN main.job_rules m ON m.hash=s.hash")
                    case "rule_place":
                        try d.run("""
                            INSERT INTO main.rule_place SELECT m.id,p.place,p.kind,p.first,p.last FROM saved.rule_place p JOIN saved.job_rules s ON s.id=p.rule JOIN main.job_rules m ON m.hash=s.hash
                            WHERE 1 ON CONFLICT(rule,place) DO UPDATE SET first=min(first,excluded.first),last=max(last,excluded.last)
                            """)
                    case "job_rule_use":
                        try d.run("""
                            INSERT OR IGNORE INTO main.job_rule_use
                            SELECT u.run,u.mac,u.segment,coalesce(m.id,u.rule),u.at FROM saved.job_rule_use u
                            LEFT JOIN saved.job_rules s ON s.id=u.rule LEFT JOIN main.job_rules m ON m.hash=s.hash
                            """)
                    case "history_messages", "run_fact":
                        try parents(t.name, names, d)
                    case "run_part", "history_fts": break
                    case "history_verdicts":
                        // A table this helper no longer makes. Rows an older helper saved are put back, not lost.
                        guard try !d.run("SELECT 1 x FROM saved.history_verdicts LIMIT 1").isEmpty else { break }
                        try d.run("CREATE TABLE IF NOT EXISTS main.history_verdicts(run TEXT PRIMARY KEY,value TEXT,relay TEXT)")
                        try d.run("INSERT OR IGNORE INTO main.history_verdicts SELECT * FROM saved.history_verdicts")
                    case "sample":
                        try d.run("INSERT OR IGNORE INTO main.sample SELECT * FROM saved.sample s WHERE NOT EXISTS (SELECT 1 FROM main.sample m WHERE m.series=s.series AND m.at=s.at AND m.src=s.src)")
                    case "limit_period":
                        try d.run("INSERT OR IGNORE INTO main.limit_period SELECT * FROM saved.limit_period s WHERE NOT EXISTS (SELECT 1 FROM main.limit_period m WHERE m.account=s.account AND m.window=s.window AND (m.began=s.began OR m.resets=s.resets))")
                    default: try d.run("INSERT OR IGNORE INTO main.\(t.name) SELECT * FROM saved.\(t.name)")
                    }
                }
                // Those that were cleared before or after it, and not put back, stay cleared.
                try Cleared.set(item.group.rawValue, try Cleared.all(item.group.rawValue, d).filter { abs($0 - item.at.timeIntervalSince1970) > 0.001 }, d)
                try readAgain(item.group, d)
                try d.set("records.change", UUID().uuidString)
                try d.run("UPDATE records_cleared SET state='restoring_done' WHERE id=? AND state='saved'", [.text(item.id)])
                guard try d.run("SELECT changes() n").first?["n"]?.int == 1 else { throw missing }
                // Our insert was already checked. An older helper leaves this entry behind.
                if item.group == .chats, try Selection.names("main", d).contains("history_mask_due") {
                    try d.run("DELETE FROM history_mask_due WHERE src='restored' AND file=?", [.text(item.id)])
                }
                try d.run("COMMIT")
            } catch {
                try d.run("ROLLBACK")
                throw error
            }
        }
        try finish(item.id, d)
    }

    // SQLite reuses integer ids. Shift the whole set above the live ids and take only children of inserted rows.
    func parents(_ table: String, _ names: Set<String>, _ d: isolated Database) throws {
        let messages = table == "history_messages", id = messages ? "seq" : "id"
        let high = try d.run("SELECT max(\(id)) n FROM main.\(table)").first?["n"]?.int ?? 0
        func fields(_ t: String, _ d: isolated Database) throws -> String {
            try d.run("SELECT name FROM pragma_table_info(?,'saved') ORDER BY cid", [.text(t)]).dropFirst().compactMap { $0["name"]?.string }.joined(separator: ",")
        }
        try d.run("INSERT OR IGNORE INTO main.\(table) SELECT \(id)+?,\(try fields(table, d)) FROM saved.\(table)", [.int(high)])
        if messages, names.contains("history_fts") {
            try d.run("INSERT OR IGNORE INTO main.history_fts(rowid,body) SELECT rowid+?1,body FROM saved.history_fts WHERE rowid+?1 IN (SELECT seq FROM main.history_messages WHERE seq>?1)", [.int(high)])
            // Only rows above high came from this archive. Older archives have no mask stamp.
            let saved = try names.contains("history_mask") ? d.run("SELECT v FROM saved.history_mask").first?["v"]?.string : nil
            if try saved == nil || saved != d.get("history_mask") {
                guard let repairChats else { throw damaged }
                try repairChats(d, high)
            }
        } else if !messages, names.contains("run_part") {
            try d.run("INSERT OR IGNORE INTO main.run_part SELECT fact+?1,\(try fields("run_part", d)) FROM saved.run_part WHERE fact+?1 IN (SELECT id FROM main.run_fact WHERE id>?1)", [.int(high)])
        }
    }
}
