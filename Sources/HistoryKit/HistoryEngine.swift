import Foundation
import HelperCore

public actor HistoryEngine: HistoryService {
    let context: HelperContext
    private let roots: [URL]?, usageRoots: [UsageRoot]?, userHome: String, home: URL
    private var counter: UsageCounter?
    let folders: FolderWork; var watch: ChatWatch?
    // When somebody last asked, when new lines were last read, and the rest until they are read again.
    var lookedAt = ProcessInfo.processInfo.systemUptime, readAt = -Double.infinity, unseenGap = 60.0, gap: Task<Void, Never>?, reading: Task<Void, Never>?
    /// New lines that could not be counted are asked for again.
    var countingAgain: Task<Void, Never>?, countRest = 10.0
    /// The same for whoever asks: one try for all who ask together, and when the last one began.
    var savingForAnswer: Task<Void, Never>?, triedAt = -Double.infinity
    /// One goes through everything, slowly. The other reads what was just written, also in the middle of that.
    let indexer: HistoryIndexer, quick: HistoryIndexer
    /// Chats that were written to since they were last read for finding, by path.
    var unread: [String: TranscriptFile] = [:]
    private var asking: Task<Void, Never>?, askedUntil = -Double.infinity, askAgain = -Double.infinity, askedLast = -Double.infinity, missAgain = -Double.infinity, titlesDue = false
    /// For tests: how often what was new was read for an answer.
    private(set) var askedReads = 0
    private var indexing = false, wholePass = false, recentWork: Task<Void, Never>?
    /// After a start nobody knows what agents wrote while no helper ran, until every chat was looked at once.
    private(set) var readSinceStart = false
    /// The last reading of new chats could not save them, because the database was held or the drive was full. They are still in `unread`.
    private(set) var cannotRead = false {
        didSet { if oldValue != cannotRead { context.db.saving.set(.recentChats, failed: cannotRead) } }
    }
    /// Somebody who asked was answered before the reading for that answer had ended, and it still goes on.
    private(set) var isReadingLong = false
    let rest: Double                      // see Pace. 0 in tests, which run side by side
    private var prepared = false
    private let t3: URL?
    let titles = TitleTurns(), guides = GuideFiles(), gitFacts = GitFactWork()
    var firstPages: [RunFactAsked: (at: Double, count: RunFactCount)] = [:]      // of the lists someone is paging through
    var joining = false, joined: [Int64: Double] = [:]
    var holdsUntil = 0.0
    func holdOld(_ on: Bool) { holdsUntil = on ? ProcessInfo.processInfo.systemUptime + 600 : 0 }
    var copiesAt = 0.0                    // when new copies of chats were last looked for
    var readings: RunReadings?            // limits and the Mac's state, for the runs of this Mac
    var recentEvery = 60.0, soon: Task<Void, Never>?      // when chats that were just written to are read for finding
    /// When that last ended. A start counts as one, so nothing hurries in the first minute of a helper.
    private(set) var recentRead = ProcessInfo.processInfo.systemUptime
    public private(set) var skippedCompressed = 0
    public private(set) var indexFailures = 0

    public init(_ context: HelperContext) {
        self.init(context, home: ProcessInfo.processInfo.environment["AGENTHELPER_HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser)
    }
    /// The tools' own folders in this home.
    init(_ context: HelperContext, home: URL, rest: Double = Pace.rest, folders: FolderWork = .init()) {
        self.folders = folders; self.context = context; self.home = home; self.rest = rest
        indexer = HistoryIndexer(db: context.db, folders: folders); quick = HistoryIndexer(db: context.db)
        roots = nil; usageRoots = nil; userHome = NSHomeDirectory(); t3 = home.appending(path: ".t3/userdata/statev2.sqlite")
    }

    public init(_ context: HelperContext, roots: [URL]) { self.init(context, roots: roots, usage: roots.map { .init(url: $0, folder: "") }) }
    init(_ context: HelperContext, roots: [URL], rest: Double) { self.init(context, roots: roots, usage: roots.map { .init(url: $0, folder: "") }, rest: rest) }
    init(_ context: HelperContext, roots: [URL], usage: [UsageRoot], home: String = NSHomeDirectory(), rest: Double = Pace.rest, folders: FolderWork = .init(), t3: URL? = nil) {
        self.t3 = t3; self.folders = folders; self.rest = rest; self.context = context; usageRoots = usage; userHome = home; self.home = FileManager.default.homeDirectoryForCurrentUser
        indexer = HistoryIndexer(db: context.db, folders: folders); quick = HistoryIndexer(db: context.db)
        self.roots = roots
    }

    func recent(every s: Double) { recentEvery = s }
    /// For a test: nothing was read for finding for so long.
    func quiet(for s: Double) { recentRead = ProcessInfo.processInfo.systemUptime - s }
    /// For a test: so long until lines that could not be saved are asked for again.
    func countAgain(after s: Double) { countRest = s }
    /// For a test: nobody has asked anything for a long time.
    func unseen(gap s: Double) { unseenGap = s; lookedAt = -.infinity }
    func prepare() async throws {
        guard !prepared else { return }
        try await usageCounter().prepare()
        prepared = true
    }
    /// The database with both indexes in it, for CopiesSearch.swift.
    func ready() async -> Database? { do { try await prepare(); try await HistoryTables.prepare(context.db); try await WordIndex.copies.prepare(context.db); return context.db } catch { return nil } }
    /// Antigravity's app, command, editor and the server other apps start each keep chats in a folder of their own. T3 Code has one more set for each account.
    static func gravity(_ home: String) -> [String] {
        let kinds = ["antigravity", "antigravity-cli", "antigravity-ide", "antigravity-acp"], t3 = home + "/.t3/userdata/providers/antigravity"
        let accounts = ((try? FileManager.default.contentsOfDirectory(atPath: t3)) ?? []).filter { !$0.hasPrefix(".") }.sorted().prefix(50)
        return [home + "/.gemini/antigravity-backup/brain", home + "/.config/antigravity/brain"] + ([home + "/.gemini"] + accounts.map { t3 + "/" + $0 }).flatMap { b in kinds.map { "\(b)/\($0)/brain" } }
    }
    func usageCounter() async -> UsageCounter {
        if let counter { return counter }
        let c = await context.config.value; if let counter { return counter }
        let new = UsageCounter(db: context.db, me: c.macID, title: c.macTitle, home: userHome, t3Folder: t3?.deletingLastPathComponent()); counter = new; return new
    }
    /// Every chat folder with tokens in it, and the settings folder it belongs to under the name UsageKit gives it.
    func countedRoots() async -> [UsageRoot] {
        if let usageRoots { return usageRoots }
        let home = home.path, fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: home)) ?? []).sorted(), config = ((try? fm.contentsOfDirectory(atPath: home + "/.config")) ?? []).sorted()
        let claude = await context.config.value.extraClaudeConfigDirs.map { $0.hasPrefix("~") ? home + $0.dropFirst() : $0 } + names.filter { $0.hasPrefix(".claude-") }.map { "\(home)/\($0)" } + config.filter { $0.hasPrefix("claude") }.map { "\(home)/.config/\($0)" }
        let codex = names.filter { $0.hasPrefix(".codex-") }.map { "\(home)/\($0)" }
        var out = [(home + "/.claude/projects", "claude:default")] + claude.map { ($0 + "/projects", "claude:" + $0) }
        out.append((home + UsageRoot.coworkPath, UsageRoot.coworkFolder))
        for (f, n) in [(home + "/.codex", "codex:default")] + codex.map({ ($0, "codex:" + $0) }) { out += [(f + "/sessions", n), (f + "/archived_sessions", n)] }
        // A thread/sample call has no rollout. UsageKit already checks which instances
        // were allowed. These receipts carry the same response id as a later rollout.
        if let grants = try? await context.db.get("usage_sample_grants"), !grants.isEmpty {
            let allowed = Set(grants.split(separator: " ").map(String.init)), samples = home + "/.t3/userdata/usage/codex-samples"
            for dir in (try? fm.contentsOfDirectory(atPath: samples)) ?? [] where dir.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) && allowed.contains(Text.shortHash(dir)) {
                let path = samples + "/" + dir
                if (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false {
                    out.append((path, UsageRoot.sampleFolder))
                }
            }
        }
        // T3 Code signs its own copies in by itself, so whose those are is not known from the usual sign-in.
        for brain in Self.gravity(home) {
            let base = (brain as NSString).deletingLastPathComponent
            let folder = brain.hasPrefix(home + "/.t3/") ? "antigravity:" + base : "antigravity:default"
            out += [(brain, folder), (base + "/conversations", folder)]
        }
        // Grok Build's terminal program, under the folder its probe signs in as (GrokProbe.slot).
        out.append((home + "/.grok/sessions", "grok:default"))
        // Gemini CLI's chats, in its own folder and in the one its sandbox uses. Both are made with the sign-in GeminiProbe reads.
        for f in ProviderSpec.all.first(where: { $0.provider == .gemini })?.chatFolders ?? [] where f.path.hasPrefix("~/") { out.append((home + f.path.dropFirst(1), "gemini:default")) }
        // OpenCode's database, and Copilot CLI's chats. Neither says whose account it ran on, so their tokens stay with no sign-in.
        out += [(home + "/.local/share/opencode", UsageRoot.openCode + "default"), (home + "/.copilot/session-state", UsageRoot.copilot + "default")]
        // Folders whose sign-in is known, such as T3 Code's extra accounts, which can be anywhere.
        for r in (try? await context.db.run("SELECT DISTINCT folder FROM usage_signin")) ?? [] {
            guard let n = r["folder"]?.string, let c = n.firstIndex(of: ":"), n[n.index(after: c)...].hasPrefix("/"), !out.contains(where: { $0.1 == n }) else { continue }
            let f = String(n[n.index(after: c)...]); out += n.hasPrefix("claude:") ? [(f + "/projects", n)] : [(f + "/sessions", n), (f + "/archived_sessions", n)]
        }
        var found: [UsageRoot] = []
        for (path, folder) in out {
            // One on a drive that does not answer is not missing. It stays in the list as a folder that could not be read.
            let there = await folders.askQuickly(path) { [folders] in folders.exists(path) }
            if there != false { found.append(UsageRoot(url: URL(fileURLWithPath: path), folder: folder, stuck: there == nil)) }
        }
        return found
    }
    public func index(deadline: TimeInterval) async -> Int { await index(deadline: deadline, rest: nil, count: true) }
    func index(deadline: TimeInterval, rest pause: Double?, count: Bool) async -> Int {
        let rest = pause ?? self.rest
        while let w = recentWork, !Task.isCancelled { await w.value; await Task.yield() }      // short, and not the look at everything that was asked for
        guard !indexing, deadline.isFinite, deadline > 0, !Task.isCancelled else { return 0 }
        indexing = true
        defer { indexing = false }
        let seconds = deadline > 1_000_000_000 ? deadline - Date().timeIntervalSince1970 : deadline
        let end = ProcessInfo.processInfo.systemUptime + seconds
        let folders: [UsageRoot]
        // The same folders as the counter, so a run that is counted can also be found.
        if let roots {
            folders = roots.map { url in usageRoots?.first { $0.url == url } ?? UsageRoot(url: url, folder: "") }
        } else {
            // Grok Build's, Gemini CLI's, OpenCode's and Copilot CLI's chats are counted, and not yet searched (docs/PROVIDERS.md).
            folders = await countedRoots().filter { !$0.stuck && !$0.countsOnly && $0.folder != UsageRoot.sampleFolder }
        }
        // Tokens first: they take a fraction of the time and are what is looked at most.
        let more = count ? await countUsage(deadline: end - ProcessInfo.processInfo.systemUptime, rest: rest, past: false) : false
        let mac = await context.config.value.macID
        let places = GuideFiles.places(folders.map(\.url), home: roots == nil ? home : nil)
        let worker = Task.detached(priority: .background) { [indexer, rest, t3, db = context.db, titles, guides, gitFacts, userHome] in
            var r = await indexer.scan(folders, until: end, rest: rest)
            let homes = folders.map(\.url).filter { $0.lastPathComponent == "sessions" }.map { $0.deletingLastPathComponent() }
            r.changed += await titles.run(indexer, db, homes: homes, t3: t3, mac: mac, walked: r.walked, rest: pause)
            do { r.changed += try await guides.run(db, places, home: userHome, walked: r.walked, rest: pause ?? rest) }
            catch { if HistoryStore.willPass(error) { r.isHeld = true } }
            do { r.changed += try await gitFacts.run(db, until: end, rest: pause ?? rest) }
            catch { if HistoryStore.willPass(error) { r.isHeld = true } }
            do { if try await !WordIndex.history.work(db, until: end, rest: rest) { r.done = false; r.changed += 1 } }
            catch { r.done = false; r.changed += 1; if HistoryStore.willPass(error) || r.ended && !(error is CancellationError) { r.isHeld = true } }
            return r
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        skippedCompressed = result.compressed
        indexFailures = result.failures; wholePass = result.done && !more; couldNotSave = result.isHeld || couldNotSave && !result.hasSaved && !result.ended; if result.ended { readSinceStart = true }
        return result.changed + (more && result.changed == 0 ? 1 : 0)      // 0 means there is nothing left to do
    }

    public func passDone() async -> Bool { wholePass }
    public func everyChatSeen() async -> Bool { readSinceStart }
    /// The last look at everything met a full drive, or a database that somebody held, and nothing was saved since. One that was stopped before it saved anything says nothing.
    private(set) var couldNotSave = false {
        didSet { if oldValue != couldNotSave { context.db.saving.set(.history, failed: couldNotSave) } }
    }

    /// A chat was written to. Those of a minute are read together, by one timer that only runs then.
    /// `waited`: so long the lines have already waited to be counted, which is then a part of the minute.
    /// The minute is there to keep two readings apart, so the first line after a quiet one does not wait for it.
    func readSoon(waited: Double = 0) {
        guard soon == nil else { return }; let s = Self.recentPause(every: recentEvery, waited: waited, since: ProcessInfo.processInfo.systemUptime - recentRead)
        soon = Task { [weak self] in try? await Task.sleep(for: .seconds(s)); if !Task.isCancelled { await self?.readNow() } }
    }
    static func recentPause(every: Double, waited: Double, since: Double) -> Double { min(every, max(0.5, every - max(waited, since))) }
    private func readNow() async { soon = nil; await indexRecent(rest: nil) }
    /// Asked for after each count.
    public func indexRecent() async { followSilent(); await indexRecent(rest: nil) }
    /// A count hands over the newest of all chats. When hundreds of others are newer than a chat that Codex keeps open, nobody would tell of it, so the newest of Codex are followed too, however old they are.
    private func followSilent() { if let w = watch, w.hasSilent { w.follow(folders.silent) } }
    func indexRecent(rest pause: Double?) async {
        let rest = pause ?? self.rest
        guard recentWork == nil, !Task.isCancelled else { return }
        let work = Task.detached(priority: .background) { [weak self, rest, db = context.db] in
            guard let self, let files = await self.due(), !Task.isCancelled else { return }
            let end = ProcessInfo.processInfo.systemUptime + 60
            if !files.isEmpty { await self.read(files, self.quick.read(files, until: end, rest: rest)); _ = try? await WordIndex.history.work(db, until: end, rest: rest); await self.hasReadRecent() }
            _ = try? await RunTitles.inside(db, since: Date().timeIntervalSince1970 - 86400)      // older ones have their turn when everything is looked at
        }
        recentWork = work; await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }; recentWork = nil
        // What was too much for this time, or written meanwhile: the timer may have come and gone during it. It waits the whole minute, also when nothing
        // could be read at all, or a database that gives no answer would be asked twice a second.
        if watch != nil, !unread.isEmpty { hasReadRecent(); readSoon() }
    }
    private func hasReadRecent() { recentRead = ProcessInfo.processInfo.systemUptime }
    /// nil when there is nothing to do.
    private func due() async -> [TranscriptFile]? {
        guard var files = try? await notRead() else { return nil }; let known = Set(files.map(\.url.path))
        files += unread.values.filter { !known.contains($0.url.path) }
        if files.isEmpty { cannotRead = false }      // the look at everything has saved what could not be saved before
        defer { titlesDue = false }; return files.isEmpty && !titlesDue ? nil : files
    }
    /// They leave the list only now, so that whoever asks meanwhile still finds them there. One that has grown since stays on it.
    private func read(_ files: [TranscriptFile], _ r: HistoryIndexer.Result) {
        let left = Set(r.left.map(\.url.path)); cannotRead = r.isHeld || cannotRead && left.count >= files.count
        for f in files where !left.contains(f.url.path) { if let u = unread[f.url.path], u.size == f.size, u.modified == f.modified { unread[f.url.path] = nil } }
    }

    // MARK: Before a search answers
    /// So long whoever searches waits for what was just written. What takes longer goes on, and the next search has it.
    private static let patience = 0.8
    /// More of one chat than this is not read while somebody waits.
    private static let askedBytes: Int64 = 4 << 20
    /// What was written up to now can be found by the search that asks for it. Reading it then and not at each line costs least: nobody
    /// searches for most of it within the minute, and then all of it goes in together.
    /// Somebody who types asks at each letter, and an agent often asks a few times in a row. Only the first of them waits. The next reading
    /// comes twenty times as long after it as it took, half a second at least and 0.8 at most, and until then the answer is what is there.
    /// macOS tells of a new file about ten milliseconds after it was asked, so the first who asks can miss it. When there was nothing to read, a tenth of a second is enough.
    /// Who comes while it is read waits for the same reading, as long as the first one does. True: nothing was read, only because somebody had just asked.
    @discardableResult func readForAnswer(again: Bool = false) async -> Bool {
        // What could not be saved is there for the first who asks when that is over: he waits for the next try, and nobody tries while somebody holds the database.
        // Whoever asks together with him waits for the same try.
        if watch != nil, cannotRead {
            let left = askAgain - ProcessInfo.processInfo.systemUptime; if asking == nil, left > 0 { try? await Task.sleep(for: .seconds(left)) }
            if asking == nil, await isHeld() { return false }
            if cannotRead, let asking { await Self.wait(Self.patience, for: asking); return false }
        }
        let now = ProcessInfo.processInfo.systemUptime; guard watch != nil else { return false }
        if let asking { if now < askedUntil { await Self.wait(askedUntil - now, for: asking) }; return false }
        guard again || now >= askAgain else { return true }; askedReads += 1; askedUntil = now + Self.patience
        let work = Task { let hasRead = await self.readAsked(), end = ProcessInfo.processInfo.systemUptime; askAgain = end + min(0.8, max(cannotRead ? 0.2 : hasRead ? 0.5 : 0.1, 20 * (end - now))); askedLast = end; asking = nil; isReadingLong = false }
        asking = work; await Self.wait(Self.patience, for: work); if asking == work { isReadingLong = true }; return false
    }
    /// Nothing was found, and what was just written had not been read, because somebody had asked a moment ago. Then it is read after all, if there can be anything new, and no more than about twice a second.
    func readAfterMiss(_ wasSkipped: Bool) async -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard wasSkipped, let w = watch, asking == nil, now >= missAgain, now - askedLast >= 0.08 || !unread.isEmpty || w.hasNews else { return false }
        missAgain = .infinity; await readForAnswer(again: true); missAgain = ProcessInfo.processInfo.systemUptime + 0.4; return true
    }
    /// False when there was nothing new.
    private func readAsked() async -> Bool {
        guard let w = watch else { return false }; await readNames(w, now: true)
        let files = unread.values.filter { !$0.compressed }.sorted { $0.modified > $1.modified }      // packed ones take too long, and the minute timer has them
        guard !files.isEmpty else { return false }
        // The one that reads them once a minute rests in between, and nobody rests while somebody waits. What it leaves is still on the list.
        if let r = recentWork { r.cancel(); hasReadRecent(); readSoon() }
        let db = context.db; titlesDue = true
        read(files, await quick.read(files, until: ProcessInfo.processInfo.systemUptime + 5, rest: 0, atMost: Self.askedBytes))
        _ = try? await WordIndex.history.work(db, until: ProcessInfo.processInfo.systemUptime + 1, rest: 0); return true
    }
    private static func wait(_ seconds: Double, for work: Task<Void, Never>) async {
        final class Once: @unchecked Sendable { let lock = NSLock(); var c: CheckedContinuation<Void, Never>?
            init(_ c: CheckedContinuation<Void, Never>) { self.c = c }
            func go() { lock.lock(); let k = c; c = nil; lock.unlock(); k?.resume() } }
        await withCheckedContinuation { c in
            let once = Once(c), late = Task { try? await Task.sleep(for: .seconds(seconds)); once.go() }
            Task { await work.value; late.cancel(); once.go() }
        }
    }
    /// Chats of the last day that the counter has seen and that cannot be found by those words yet.
    func notRead() async throws -> [TranscriptFile] {
        try await prepare(); let since = Date().timeIntervalSince1970 - 86400, recent = await usageCounter().recent(since: since)      // so not every row is gone through each minute
        return try await context.db.run("""
            SELECT u.path,u.size,u.modified FROM \(recent == nil ? "usage_file u" : "json_each(?2) j CROSS JOIN usage_file u ON u.path=j.value") WHERE u.modified>?1 AND u.size>=0 AND NOT EXISTS (
                SELECT 1 FROM history_files h WHERE h.path=u.path AND h.size=u.size AND abs(h.modified-u.modified)<0.001 AND h.complete=1
                AND (u.path NOT GLOB '*.zst' OR CASE WHEN json_valid(CAST(h.state AS TEXT)) AND json_valid(CAST(u.mark AS TEXT))
                    THEN json_extract(CAST(h.state AS TEXT),'$.tail') IS json_extract(CAST(u.mark AS TEXT),'$.tail') END)
            ) ORDER BY u.modified DESC LIMIT 200
            """, [.real(since)] + (recent.map { [.text($0)] } ?? [])).compactMap { r in r["path"]?.string.map { TranscriptFile(url: URL(filePath: $0, directoryHint: .notDirectory), size: r["size"]?.int ?? 0, modified: r["modified"]?.double ?? 0) } }
    }

    public func runs(from: Date, limit: Int) async throws -> [RunRecord] { try await runs(from: from, after: nil, limit: limit).map(\.run) }

    private func runs(from: Date, after: (seen: Double, row: Int64)?, limit: Int) async throws -> [(run: RunRecord, seen: Double, row: Int64)] {
        try await prepare()
        let start = Database.Value.real(from.timeIntervalSince1970), rows = Database.Value.int(Int64(max(0, limit)))
        // The tokens used since then, like the totals beside this list. Nothing when none were ever counted, which is not 0.
        let list = try await context.db.run("""
            SELECT r.*, r.rowid AS place, n.id AS number, \(HistoryStore.onlyOld("r.id")) AS isOld, u.model AS served, u.asked, u.effort AS used, u.version, u.origin, c.outcome, c.detail,
              iif(\(HistoryStore.onlyOld("r.id")), (SELECT SUM(iif(at>=?1,input,0)) FROM history_usage WHERE run=r.id), NULL) AS inputs,
              iif(\(HistoryStore.onlyOld("r.id")), (SELECT SUM(iif(at>=?1,output,0)) FROM history_usage WHERE run=r.id), NULL) AS outputs
            FROM history_runs r LEFT JOIN usage_name n ON n.text=r.id LEFT JOIN usage_run u ON u.run=n.id LEFT JOIN history_claims c ON c.run=r.id
            WHERE r.last_seen >= ?1 \(after == nil ? "" : "AND (r.last_seen < ?3 OR (r.last_seen = ?3 AND r.rowid > ?4))") ORDER BY r.last_seen DESC,r.rowid LIMIT ?2
            """, [start, rows] + (after.map { [.real($0.seen), .int($0.row)] } ?? []))
        let used = try await context.db.reading { db in try RunSums.of(list.compactMap { $0["isOld"]?.int == 1 ? nil : $0["number"]?.int }, from: from, db) }
        var out = try list.map { row in
            guard let id = row["id"]?.string, let tool = row["tool"]?.string, let path = row["path"]?.string else {
                throw Failure(.failed, "Could not read a history entry.", fix: "Rebuild the history index.")
            }
            let claim = row["outcome"]?.string.map { outcome in
                [outcome, row["detail"]?.string].compactMap { $0 }.joined(separator: " — ")
            }
            let sum = row["isOld"]?.int == 1 ? nil : row["number"]?.int.flatMap { used[$0] }
            var run = RunRecord(id: id, tool: tool,
                project: row["project"]?.string, title: "",
                startedAt: row["started"]?.double.map(Date.init(timeIntervalSince1970:)),
                endedAt: row["ended"]?.double.map(Date.init(timeIntervalSince1970:)),
                model: row["served"]?.string ?? row["model"]?.string, effort: row["used"]?.string ?? row["effort"]?.string,
                inputTokens: Int(row["inputs"]?.int ?? sum?.input ?? 0), outputTokens: Int(row["outputs"]?.int ?? sum?.output ?? 0),
                promptBy: row["author"]?.string ?? "unknown", claim: claim, verdict: nil,
                path: path, chosenModel: row["asked"]?.string, toolVersion: row["version"]?.string, startedFrom: row["origin"]?.string)
            run.counted = row["outputs"]?.int != nil || sum != nil; return (run: run, seen: row["last_seen"]?.double ?? 0, row: row["place"]?.int ?? 0)
        }
        let ids = out.map(\.run.id), titles = try await context.db.reading { try RunTitles.find(ids, $0) }
        for i in out.indices { out[i].run.title = titles[out[i].run.id] ?? "Untitled" }
        return out
    }

    public func runPage(from: Date, after: String?, limit: Int) async throws -> RunPage { try await runPage(from: from, after: after, limit: limit, many: 60_000) }
    /// `many`: with this many requests in the time they are read from front to back.
    func runPage(from: Date, after: String?, limit: Int, many: Int) async throws -> RunPage {
        var place: (Double, Int64)?       // figures only: the next command must never hold text from a chat
        if let after {
            guard let i = after.firstIndex(of: "_"), after.allSatisfy({ "0123456789._".contains($0) }), let t = Double(after[..<i]), t.isFinite, let row = Int64(after[after.index(after: i)...]) else { throw Failure(.usage, "That is not the start of a page.", fix: "Copy it from the answer before, or leave out --after.") }
            place = (t, row)
        }
        let limit = max(1, limit), found = try await runs(from: from, after: place, limit: limit + 1), page = Array(found.prefix(limit)), start = Database.Value.real(from.timeIntervalSince1970)
        let counter = await usageCounter(), me = counter.me, next = found.count > limit ? page.last.map { "\($0.seen)_\($0.row)" } : nil
        if let t = try await context.db.reading({ db in try RunSums.all(from: from, me: me, db) }) {
            return RunPage(runs: page.map(\.run), total: t.runs, inputTokens: t.input, outputTokens: t.output, next: next, copied: t.copied)
        }
        // Chats copied here from another Mac are in the list, but their tokens were used there.
        // By date, each request is somewhere else in the file. A long time is read from front to back instead: 0.2 s and not 1.2 s for 450,000 of them.
        let isLong = try await !context.db.run("SELECT 1 FROM usage_request WHERE at>=? LIMIT 1 OFFSET ?", [start, .int(Int64(many))]).isEmpty
        let all = try await context.db.run("""
            SELECT (SELECT count(*) FROM history_runs WHERE last_seen>=?1) runs,sum(i) inputs,sum(o) outputs,sum(c) copied FROM (
              SELECT iif(mine,new_input+cache_read+write_5m+write_1h,0) i,iif(mine,output,0) o,iif(mine,0,output) c FROM (
                SELECT *,mac=(SELECT id FROM usage_name WHERE text=?2) mine FROM usage_request r \(isLong ? "NOT INDEXED" : "") WHERE at>=?1 AND \(HistoryStore.notOld("r.run")) AND EXISTS (SELECT 1 FROM usage_copy c WHERE c.key=r.key AND c.rev>0))
              UNION ALL SELECT input,output,0 FROM history_usage h WHERE at>=?1 AND \(HistoryStore.onlyOld("h.run")))
            """, [start, .text(me)]).first
        return RunPage(runs: page.map(\.run), total: Int(all?["runs"]?.int ?? 0), inputTokens: Int(all?["inputs"]?.int ?? 0), outputTokens: Int(all?["outputs"]?.int ?? 0),
                       next: next, copied: Int(all?["copied"]?.int ?? 0))
    }

    public func search(_ q: String, limit: Int) async throws -> [SearchHit] {
        guard limit > 0 else { return [] }
        let words = Array(SearchText.words(q).prefix(24)); guard !words.isEmpty else { return [] }
        try await prepare(); let wasSkipped = await readForAnswer()
        let mac = await context.config.value.macID, db = try await usageCounter().store.side.open(context.db)
        var rows = try await said(words.map { [[$0]] }, limit: limit, db)
        if rows.isEmpty, await readAfterMiss(wasSkipped) { rows = try await said(words.map { [[$0]] }, limit: limit, db) }
        if rows.count < limit { if let more = try await WordIndex.history.wider(words, isEmpty: rows.isEmpty, db) { let had = Set(rows.compactMap { $0["seq"]?.int }); rows += try await said(more, limit: limit, db).filter { !had.contains($0["seq"]?.int ?? 0) }.prefix(limit - rows.count) } }
        let ids = rows.compactMap { $0["run"]?.string }, titles = try await db.reading { try RunTitles.find(ids, $0) }
        return try rows.map { row in
            guard let seq = row["seq"]?.int, let kind = row["kind"]?.string else {
                throw Failure(.failed, "Could not read a search result.", fix: "Rebuild the history index.")
            }
            return SearchHit(id: "history-\(seq)", kind: kind,
                title: row["run"]?.string.flatMap { titles[$0] } ?? "Untitled",
                snippet: Text.safe(row["excerpt"]?.string ?? "", max: 240),
                at: row["at"]?.double.map(Date.init(timeIntervalSince1970:)), mac: mac, run: row["run"]?.string)
        }
    }
    /// The best messages that say one of these, each with the part that says it.
    private func said(_ question: WordIndex.Question, limit: Int, _ db: Database) async throws -> [[String: Database.Value]] {
        let q = WordIndex.history.find(question, limit: limit)
        return try await db.reading { d in          // at one moment, so that an excerpt is of the message that was found
            var rows = try d.run("SELECT m.seq,m.run,m.kind,m.at,f.first FROM (\(q.sql)) f JOIN history_messages m ON m.seq=f.id JOIN history_runs r ON r.id=m.run ORDER BY f.place", q.values)
            for i in rows.indices { rows[i]["excerpt"] = .text(try WordIndex.history.excerpt(rows[i]["seq"] ?? .null, isFirst: rows[i]["first"]?.int == 1, q, d)) }
            return rows
        }
    }

    public func claim(run: String, outcome: String, text: String) async throws {
        guard Clean.label(run, limit: 160) == run, let status = Clean.label(outcome) else {
            throw Failure(.usage, "The claim was not saved.", fix: "Give a short outcome without credentials.")
        }
        try await prepare()
        try await context.db.run("INSERT OR REPLACE INTO history_claims VALUES(?,?,?)",
            [.text(run), .text(status), .optional(Clean.label(text, limit: 300))])
    }

    public func week(ending: Date) async throws -> WeekReview {
        try await prepare()
        let from = ending.addingTimeInterval(-7 * 86400)
        let rows = try await context.db.run("""
            WITH active AS (SELECT * FROM history_runs WHERE (last_seen>=?1 AND last_seen<?2)
              OR (started>=?1 AND started<?2)
              OR id IN (SELECT run FROM history_messages WHERE at>=?1 AND at<?2)
              OR id IN (SELECT run FROM history_usage WHERE at>=?1 AND at<?2)
              OR id IN (SELECT text FROM usage_name WHERE id IN (SELECT run FROM usage_request WHERE at>=?1 AND at<?2)))
            SELECT 'runs' category, '' name, count(*) n FROM active
            UNION ALL SELECT 'project',coalesce(project,'unknown'),count(*) FROM active GROUP BY 2
            UNION ALL SELECT 'owner','',count(*) FROM history_messages
              WHERE author='owner' AND kind='prompt' AND at>=?1 AND at<?2
            UNION ALL SELECT 'measured','',count(*) FROM active WHERE id IN (SELECT run FROM history_usage WHERE at>=?1 AND at<?2)
              OR id IN (SELECT text FROM usage_name WHERE id IN (SELECT run FROM usage_request WHERE at>=?1 AND at<?2))
            UNION ALL SELECT 'model',CASE WHEN model=0 THEN 'unknown' ELSE n.text END,sum(output) FROM usage_request r JOIN usage_name n ON n.id=r.model
              WHERE at>=?1 AND at<?2 AND mac=(SELECT id FROM usage_name WHERE text=?3) AND \(HistoryStore.notOld("r.run")) GROUP BY 2
            UNION ALL SELECT 'model',coalesce(model,'unknown'),sum(output) FROM history_usage h
              WHERE at>=?1 AND at<?2 AND model IS NOT '<synthetic>' AND \(HistoryStore.onlyOld("h.run")) GROUP BY 2
            """, [.real(from.timeIntervalSince1970), .real(ending.timeIntervalSince1970), .text(await usageCounter().me)])
        func group(_ key: String) -> [String: Int] {
            var result: [String: Int] = [:]
            for row in rows where row["category"]?.string == key {
                if let name = row["name"]?.string, let n = row["n"]?.int {
                    result[name, default: 0] += Int(n)
                }
            }
            return result
        }
        let runs = group("runs")[""] ?? 0
        let models = group("model")
        let measured = group("measured")[""] ?? 0
        var notes = ["\(measured) of \(runs) have recorded usage this week.",
                     "Model totals count recorded output tokens. Project totals count runs."]
        if skippedCompressed > 0 { notes.append("Skipped \(skippedCompressed) compressed files without a decoder.") }
        if let n = try await context.db.run("SELECT SUM(json_extract(CAST(state AS TEXT),'$.deep')) n FROM history_files WHERE CAST(state AS TEXT) LIKE '%\"deep\":%'").first?["n"]?.int, n > 0 { notes.append("Skipped \(n) chat \(n == 1 ? "line" : "lines") with too many layers to read.") }
        if indexFailures > 0 { notes.append("The latest indexing pass had \(indexFailures) errors.") }
        return WeekReview(from: from, to: ending, runs: runs, ownerPrompts: group("owner")[""] ?? 0,
            tokensOut: models.values.reduce(0, +), byModel: models, byProject: group("project"),
            verdicts: [:], notes: notes)
    }
}
