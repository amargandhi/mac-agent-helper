import Darwin
import Foundation
import HelperCore

/// Counts the tokens in the chats on this Mac: newest files first, and only what is new.
actor UsageCounter {
    let store: UsageStore, me: String, title: String
    private var ready = false, running = false, isListing = false
    private var packed = PackedPass(), giveOlderTurn = false
    private var known: CountedChats?, knownAt: String?
    /// The names in the folders of each root at the last look, so that only what changed is read again.
    private var kept: [String: ChatFolders] = [:]
    /// By the path of a root: what is kept of its last look while macOS tells of every change in it.
    private var seen: [String: ChatRest] = [:]
    /// The roots of the last look, and those of them in which a name came or went since it began. nil: nobody knows in which.
    private var rootPaths: [String] = [], stirred: Set<String>? = []
    /// Chats that were written to since that look began.
    private var during: Set<String> = []
    /// For tests: so long at most until every chat is looked at again.
    private var restsFor = ChatRest.most
    func rests(for s: Double) { restsFor = s }
    /// Chats that were just written to, waiting to be read. They go before old ones.
    private var fresh: [String: (file: TranscriptFile, folder: String)] = [:], isLive = false, nap: Task<Void, Never>?
    /// The chats written to last, newest first.
    private(set) var newest: [TranscriptFile] = []
    // Give failed reads another chance after the next regular count, not in every catch-up slice.
    private(set) var failedEnds: Set<String> = []
    /// What could not be saved when it was last tried, because the drive was full or somebody held the database: a whole count, and new lines.
    /// After a start there was no whole count yet, and agents may have written while no helper ran.
    private var unsaved = (count: true, lines: false) {
        didSet { if oldValue.lines != unsaved.lines { store.db.saving.set(.recentUsage, failed: unsaved.lines) } }
    }
    /// The figures are then those of the last count that went well.
    var isBehind: Bool { unsaved.count || unsaved.lines }
    /// New lines could not be saved when it was last tried.
    var cannotSave: Bool { unsaved.lines }
    /// When that try ended and how long it took, for whoever wants to try again.
    private(set) var failedTry = (at: -Double.infinity, took: 0.0)
    /// The last whole count ended with an error, and not because its time was over.
    private(set) var hasFailed = false {
        didSet { if oldValue != hasFailed { store.db.saving.set(.usageCount, failed: hasFailed) } }
    }
    private(set) var pastRoots: [String]?
    private var bytes: Int64 = 0
    private var long: (lines: Int, newest: Double?)?        // lines with usage that are too long to read, in all files
    private var places: UsagePlaces; private let steady: Steady, home: String
    private var desktop: DesktopChats
    private let t3Folder: URL?
    /// The count of old chats, which runs at background rank. On a crowded Mac such work can get no processor for many minutes, and new lines that were left to it
    /// waited as long. It gets the ordinary rank as soon as one has waited for `patience`, and keeps its long rests.
    nonisolated let old = Raised()
    private let patience: Double; private var isAsking = false
    final class Raised: @unchecked Sendable {
        private let lock = NSLock(); private var task: Task<Bool, Error>?
        func follow(_ t: Task<Bool, Error>) { lock.withLock { task = t } }
        func raise() { lock.withLock { task }?.escalatePriority(to: .utility) }
    }
    private var scan: T3Cache?, skipped = 0
    private var limits = BatchLimits.catchUp, firstLimits = BatchLimits.first
    func gather(_ limits: BatchLimits, first: BatchLimits? = nil) { self.limits = limits; firstLimits = first ?? limits }
    /// Chats that went on while they waited to be saved, and were read to their end as live ones. What was gathered of them before is older.
    private var overtaken: Set<String> = []
    /// Too much of them is still to be read for a live one, as long as the count has not saved them.
    private var tooLong: [String: (file: TranscriptFile, folder: String)] = [:]

    init(db: Database, me: String, title: String, home: String, steady: Steady = .init(), desktopFolder: URL? = nil, t3Folder: URL? = nil, patience: Double = 5) {
        self.patience = patience
        self.t3Folder = t3Folder
        self.steady = steady; self.home = home; store = UsageStore(db: db); self.me = me; self.title = title; places = UsagePlaces(home: home)
        desktop = DesktopChats(folder: desktopFolder ?? URL(filePath: home).appending(path: "Library/Application Support/Claude/claude-code-sessions"))
    }

    /// What this Mac has read, kept in the database so a restart does not forget it.
    static func saved(_ db: isolated Database, _ me: String, _ title: String) throws -> UsageCoverage.Mac {
        guard let s = try db.get("usage_coverage"), var m = try? Wire.decoder().decode(UsageCoverage.Mac.self, from: Data(s.utf8)) else { return .init(id: me, title: title) }
        m.id = me; m.title = title; return m
    }
    nonisolated func coverage() async throws -> UsageCoverage.Mac { var m = try await Self.saved(store.db, me, title); m.state = .live; return m }
    func prepare() async throws { guard !ready else { return }; try await HistoryStore.prepare(store.db); try await store.prepare(); ready = true }

    /// Bytes read since the helper started, for measuring.
    var bytesRead: Int64 { bytes }
    private(set) var packedReplayBytes: Int64 = 0

    /// True when something is left to read. `rest` is how long it stands still for each second of work.
    func count(_ roots: [UsageRoot], until end: Double, rest: Double = Pace.rest, atMost files: Int = .max, folders: FolderWork = .init(), past: Bool = true, atMostBytes: Int64 = .max, news: ChatNews? = nil) async throws -> Bool {
        do { try await prepare() } catch { if !(error is CancellationError) { unsaved.count = true; hasFailed = true }; throw error }
        guard !running, !isListing else { return true }
        var pace = Pace(rest: rest, end: end)
        // New lines are still read while the folders are listed, and a drive that does not answer costs only its own chats.
        isListing = true; let began = Date()
        // Which chats are asked for by name hangs on what is known of them, so that comes first.
        if news != nil {
            do { try await recall(store.db.get("records.change")); try await nameless() }
            catch { isListing = false; if !(error is CancellationError) { unsaved.count = true; hasFailed = true }; throw error }
        }
        let change = knownAt; var looks: ChatLooks? = await look(roots, folders, news), isNoted = false; isListing = false
        // Whoever stops before it is noted what waits leaves nothing that the next count could rely on.
        defer { if !isNoted { seen = [:] } }
        while isLive { try await Task.sleep(for: .milliseconds(20)) }
        guard !running else { return true }
        running = true; var isDone = false
        defer {
            if isDone { unsaved = (false, false); hasFailed = false } else if !Task.isCancelled { unsaved.count = true; hasFailed = true }
            packedReplayBytes = packed.replayed
            if Task.isCancelled { packed.clear() }
            running = false; overtaken = []; tooLong = [:]; malloc_zone_pressure_relief(nil, 0)
        }
        if !past { failedEnds = [] }
        pastRoots = roots.filter { !$0.stuck }.map { $0.url.path + "/" }
        let generation = try await store.db.get("records.change"), signIns = try await store.signIns(), askedAt = ProcessInfo.processInfo.systemUptime
        try await recall(generation); if looks!.isPart, knownAt != change { looks = await look(roots, folders) }          // chats that were read may have to be read again
        let listing = (files: looks!.files, notRead: looks!.notRead, failed: looks!.failed); newest = looks!.newest(ChatWatch.mostOpen)
        open = open.filter { began.timeIntervalSince1970 - ($0.value.modified ?? 0) < 900 }
        try await nameless()
        var waiting = looks!.waiting(known), gap = looks!.gap; if !past { looks = nil }
        if !seen.isEmpty {
            let pending = during.union(waiting.lazy.map(\.file.url.path))
            for p in seen.keys { let prefix = p + "/"; wait(for: pending.lazy.filter { $0.hasPrefix(prefix) }, in: p) }
        }
        isNoted = true
        // Let a short older chat through between slices of a long one. Do not evict its decoder.
        let paused = packed.path
        if let paused, !waiting.contains(where: { $0.file.url.path == paused }) { packed.clear() }
        let newestWaiting = waiting.first?.file.modified
        if giveOlderTurn, let paused, waiting.first?.file.url.path == paused, waiting.count > 1 {
            waiting.swapAt(0, 1)
        }
        giveOlderTurn = false
        var cover = try await Self.saved(store.db, me, title); let before = cover; lazy var buffer = UsageBuffer()
        cover.id = me; cover.title = title; cover.notRead = listing.notRead; cover.files = listing.files
        var failed = listing.failed, recovering = false
        var reads: [UsageStore.Read] = [], done: [UsageStore.Done] = [], held = 0, sumAt = ProcessInfo.processInfo.systemUptime + 5, left = waiting.count
        let startBytes = bytes
        var limits = firstLimits, estimated = 0, ordered = 0, isLong = false, saving = false
        func expired() -> Bool { bytes - startBytes >= atMostBytes || Task.isCancelled || ProcessInfo.processInfo.systemUptime >= end }
        func full() -> Bool { isLong || held >= limits.requests || ordered >= limits.ordered || estimated >= limits.bytes || done.count >= limits.files }
        func take(_ read: UsageStore.Read) {
            reads.append(read); held += read.items.count
            ordered += read.obsolete.count; for i in read.items { estimated += i.estimatedBytes; if i.keepsOrder { ordered += 1 } }
        }
        func keep(_ next: UsageStore.Done) {
            if done.last?.file.url.path == next.file.url.path { done[done.count - 1].extend(next) }
            else { done.append(next); estimated += UsageStore.Done.estimatedBytes }
        }
        func save(sum: Bool) async throws {
            saving = true
            done.removeAll { overtaken.contains($0.file.url.path) }
            if !reads.isEmpty || !done.isEmpty {
                // A new line in a very long chat can only be read when the chat is in, so that one is not kept waiting for the rests.
                let hurry = isLong
                try await store.saveSorted(reads, done, me: me, signIns: signIns, generation: generation, limits: limits) { if hurry { try await readFresh() } else { try await breathe(&pace) } }
                for f in done { if let t = tooLong.removeValue(forKey: f.file.url.path) { fresh[f.file.url.path] = fresh[f.file.url.path] ?? t } }
                for f in done where f.finished && !overtaken.contains(f.file.url.path) { learn(f) }
                reads = []; done = []; held = 0; estimated = 0; ordered = 0; isLong = false; limits = self.limits
            }
            saving = false
            let now = ProcessInfo.processInfo.systemUptime; guard sum || now >= sumAt else { return }
            // Old chats touch the same hours again and again. The dearer the sums, the longer until they are made again: they stay a small part of the work.
            let spent = Pace.processor(); try await store.sumHours(me: me); sumAt = ProcessInfo.processInfo.systemUptime + min(60, max(5, (Pace.processor() - spent) * 20 * (1 + rest)))
            // Newest first, so everything after the newest file still waiting has been read.
            // A file that could not be read leaves a gap up to its own date, whatever is read after it.
            if long == nil {
                let r = try await store.db.run("SELECT sum(json_extract(CAST(mark AS TEXT),'$.long')) n,max(modified) at FROM usage_file WHERE json_extract(CAST(mark AS TEXT),'$.long')>0").first
                long = (Int(r?["n"]?.int ?? 0), r?["at"]?.double)
            }
            let hole = [gap, long?.newest].compactMap { $0 }.max(), after = hole.flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0) : nil }
            if left == 0 { cover.complete = hole == nil; cover.from = after; cover.to = began }
            else if !before.complete {
                let next = waiting[waiting.count - left].file.modified
                let edge = Date(timeIntervalSince1970: paused == nil ? next : max(next, newestWaiting ?? next))
                if edge < began, before.to.map({ edge <= $0 }) ?? true { let from = min(edge, before.from ?? edge); cover.from = hole == nil ? from : after.map { max($0, from) }; cover.to = began }
            }
            let broken = cover.t3Failed == true ? 1 : 0
            cover.failed = failed + long!.lines + broken; cover.notRead = listing.notRead + failed - listing.failed + long!.lines + broken
            cover.filesLeft = left + (recovering ? 1 : 0)
            // What is missing there has no date, so no day is whole.
            if recovering || broken > 0 { cover.complete = false; cover.from = nil }
            var same = cover; same.to = before.to
            if waiting.isEmpty, same == before, let last = before.to, (0..<60).contains(began.timeIntervalSince(last)) { return }
            try await store.db.set("usage_coverage", String(decoding: Wire.encoder().encode(cover), as: UTF8.self))
        }
        // A look over the requests that is under way gets a turn first, or it would never end on a Mac where agents write all the time.
        if past, try await store.db.get("usage_whole") != nil {
            let now = ProcessInfo.processInfo.systemUptime, turn = now + max(0, end - now) / 2; var pages = 0
            while pages < 3 || ProcessInfo.processInfo.systemUptime < turn {
                try Task.checkCancellation()
                guard try await store.wholePage(signIns, me: me) else { break }
                pages += 1; try await breathe(&pace)
            }
        }
        try await breathe(&pace)
        for (file, folder) in waiting.prefix(files) {
            if expired() { break }
            let path = file.url.path
            do {
                guard isNew(file) else { left -= 1; continue }      // read already, when it was written to
                overtaken.remove(path)
                let (mark, gone) = try await mark(of: path)
                if file.url.lastPathComponent == GrokUsage.fileName {
                    // Small, and written whole after each turn: read whole again. Each turn keeps its key, so nothing counts twice.
                    var checkpoint = mark ?? UsageMark()
                    checkpoint.state.tool = .grok; checkpoint.repairing = nil; checkpoint.gone = gone.tokens
                    let read = try await steady.run { [places] in try GrokUsage.read(file, places, after: gone.tokens) }
                    bytes += file.size
                    if !read.items.isEmpty { take(.init(items: read.items, folder: folder)) }
                    checkpoint.long = read.unreadable > 0 ? read.unreadable : nil
                    if checkpoint.long != mark?.long { long = nil }
                    keep(.init(file: file, mark: checkpoint, finished: true)); left -= 1
                    if full() { try await save(sum: false) }
                    try await breathe(&pace)
                    continue
                }
                if file.url.pathExtension == "db", folder.hasPrefix(UsageRoot.openCode) {
                    // OpenCode: one database for all chats, read in the order its messages were last written to.
                    var checkpoint = mark ?? UsageMark()
                    checkpoint.state.tool = .opencode
                    checkpoint.repairing = nil
                    checkpoint.gone = gone.tokens
                    repeat {
                        let prior = checkpoint.opencode, cleared = gone.tokens
                        let page = try await steady.run { [places] in
                            try OpenCodeUsage.read(file, places, after: cleared, previous: prior, until: end)
                        }
                        let cursor = page.cursor
                        bytes += page.bytes
                        checkpoint.opencode = cursor
                        if !page.items.isEmpty { take(.init(items: page.items, folder: folder)) }
                        checkpoint.long = cursor.missing > 0 ? cursor.missing : nil
                        if checkpoint.long != mark?.long { long = nil }
                        let changed = cursor.size != file.size || cursor.modified != file.modified
                        let finished = page.finished && !changed
                        keep(.init(file: file, mark: checkpoint, finished: finished))
                        if finished { left -= 1 }
                        if !finished || full() { try await save(sum: false) }
                        try await breathe(&pace)
                        if page.finished { break }
                    } while !expired()
                    if expired() { break }
                    continue
                }
                if file.url.pathExtension == "db" {
                    let cleared = try await gravityCutoff(file.url, gone.tokens)
                    var checkpoint = mark ?? UsageMark()
                    checkpoint.state.tool = .antigravity
                    checkpoint.repairing = nil
                    checkpoint.gone = cleared
                    repeat {
                        let prior = checkpoint.gravity
                        let page = try await steady.run { [places] in
                            try GravityUsage.read(file, places, after: cleared, previous: prior, until: end)
                        }
                        let cursor = page.cursor
                        bytes += page.bytes
                        checkpoint.gravity = cursor
                        if !page.items.isEmpty { take(.init(items: page.items, folder: folder)) }
                        // Keep gaps visible until a successful retry after a change.
                        checkpoint.long = cursor.missing > 0 ? cursor.missing : nil
                        if checkpoint.long != mark?.long { long = nil }
                        let changed = cursor.size != file.size || cursor.modified != file.modified
                        let finished = page.finished && !changed
                        keep(.init(file: file, mark: checkpoint, finished: finished))
                        if finished { left -= 1 }
                        if !finished || full() { try await save(sum: false) }
                        try await breathe(&pace)
                        if page.finished { break }
                    } while !expired()
                    if expired() { break }
                    continue
                }
                let slot = packed.path == nil || packed.path == path ? packed : nil
                slot?.paced = rest > 0
                let reader: UsageFileReader
                while true {
                    do {
                        reader = try await steady.run { [buffer, places] in try UsageFileReader(file, last: mark, gone: gone, buffer: buffer, places: places, until: end, pass: slot) }
                        break
                    } catch is PackedPass.Rest {
                        try await breathe(&pace)
                        if expired() { throw CancellationError() }
                    }
                }
                while !reader.done, !expired() {
                    // Time running out while a decoder is waited for is an ordinary pause: what was read so far is kept.
                    do { bytes += Int64(try await steady.run { try reader.step() }) } catch is CancellationError { break }
                    if reader.parser.items.count >= 2000 {
                        keep(try reader.checkpoint(finished: false))
                        take(reader.take(folder))
                        if limits.run == 0 || full() { try await save(sum: false) }
                    }
                    try await breathe(&pace)
                }
                keep(try reader.checkpoint(finished: reader.done)); if reader.mark.long != mark?.long { long = nil }
                if !reader.parser.items.isEmpty || !reader.parser.seen.isEmpty || !reader.parser.obsolete.isEmpty { take(reader.take(folder)) }
                guard reader.done else { giveOlderTurn = packed.path == path; break }
                if file.compressed { slot?.clear() }
                if file.size - (mark?.offset ?? 0) > limits.long { isLong = true }
            } catch where saving { throw error }
            catch is CancellationError { giveOlderTurn = packed.path == path; break }
            catch let e as Database.SQLError { throw e }
            catch { if error is Steady.Stuck { packed = PackedPass(); buffer = forgo() }; failed += 1; gap = max(gap ?? 0, file.modified) }        // this file could not be read: said in the coverage, and tried again next time
            left -= 1
            if full() { try await save(sum: false) }
            try await breathe(&pace)
        }
        try await save(sum: false); try await readFresh()
        if left == 0, let t3Folder {
            let result = try await recover(t3Folder, generation, &pace, until: end, uncertain: failed > 0)
            recovering = result.more
            if let status = result.status {
                cover.t3Skipped = status.skipped > 0 ? status.skipped : nil
                cover.t3Failed = status.broken ? true : nil
            }
        }
        try await save(sum: true)
        var ends = false, again = false, whole = false, rules = false
        if left == 0, let there = looks {
            if try await store.db.reading({ try UsageStore.newCreators($0) }) { try await store.retryCreators(there.paths()) }
            ends = try await readEnds(roots, there, &pace, until: end, atMost: files - waiting.count); looks = nil
        }
        try await records(whole: left == 0)
        if past, left == 0, !ends {
            whole = try await store.startWhole(afterPast: true)
            if whole {
                let current = try await store.signIns()
                while whole, !expired() {
                    whole = try await store.wholePage(current, me: me)
                    try await breathe(&pace)
                }
            }
            if !whole { again = try await readAgain(roots, &pace, until: end) }
            if !whole, !again { rules = try await readRules(roots, &pace, until: end) }
        }
        // Whoever signed in while old chats were read. Nothing is asked twice in a count that was over at once.
        let latest = ProcessInfo.processInfo.systemUptime - askedAt < 3 ? signIns : try await store.signIns()
        let more = try await store.apply(latest, me: me, until: ProcessInfo.processInfo.systemUptime + 5)
        try await readFresh(); try await store.sumHours(me: me)
        if past, !whole { whole = try await store.db.get("usage_whole") != nil }
        isDone = true; return left > 0 || ends || again || rules || whole || more || recovering
    }

    private var isUnsure = false
    private static let unsure = " unsure"       // after the stamp of a file of T3 Code that was read while a chat could not be
    private func recover(_ folder: URL, _ generation: String?, _ pace: inout Pace, until end: Double, uncertain: Bool) async throws -> (more: Bool, status: T3Cache.Page?) {
        var stamp: String?
        do {
            guard let source = try await steady.run({ try T3Source.find(folder) }) else {
                scan = nil; return (false, .init())
            }
            if scan?.generation != generation { scan = nil }
            if scan == nil {
                let read = try await store.db.get("usage_t3_stamp")
                if read == source.stamp || uncertain && read == source.stamp + Self.unsure { return (false, nil) }
                stamp = source.stamp
                let index = try await store.db.get("usage_t3_slots")
                scan = try await steady.run { try T3Cache(source, generation, index: index) }; skipped = 0; isUnsure = false
            }
            guard let work = scan else { return (false, nil) }
            stamp = work.source.stamp; if uncertain { isUnsure = true }
            while ProcessInfo.processInfo.systemUptime < end {
                try Task.checkCancellation()
                var page = try await steady.run { [known] in
                    try work.step { uncertain || known?.has($0) == true }
                }
                skipped += try await store.learn(page, me: me, generation: generation)
                if page.finished {
                    scan = nil; page.skipped = skipped
                    // While a chat could not be read, no chat was taken for missing. So the file is read once more when all could be read.
                    if !isUnsure, let slots = try await steady.run({ try work.savedSlots() }) { try await store.db.set("usage_t3_slots", slots) }
                    try await store.db.set("usage_t3_stamp", work.source.stamp + (isUnsure ? Self.unsure : ""))
                    return (false, page)
                }
                try await breathe(&pace)
            }
            return (true, nil)
        } catch is CancellationError { scan = nil; throw CancellationError() }
        catch T3Source.Problem.changed { scan = nil; return (true, nil) }
        catch let e as Database.SQLError { scan = nil; throw e }
        catch {
            scan = nil
            if let stamp, !(error is Steady.Stuck) { try await store.db.set("usage_t3_stamp", stamp) }
            return (false, .init(broken: true))
        }
    }

    private func readEnds(_ roots: [UsageRoot], _ there: ChatLooks, _ pace: inout Pace, until end: Double, atMost: Int) async throws -> Bool {
        while try await store.db.get("usage_ends_pass") != "done" {
            try await breathe(&pace)
            if Task.isCancelled || ProcessInfo.processInfo.systemUptime >= end { return true }
            if try await !store.queueEnds() { break }
        }
        var left = atMost, available: Set<Int>?        // only made when something waits for it
        var before = Double.greatestFiniteMagnitude, name = "", stuck: Set<String> = []
        while true {
            let rows = try await store.db.run("""
                SELECT p.path,p.modified,EXISTS(SELECT 1 FROM past_total WHERE path=p.path) skip_owners,
                  iif(json_valid(CAST(f.mark AS TEXT)),json_extract(CAST(f.mark AS TEXT),'$.state.tool'),NULL) tool,
                  iif(json_valid(CAST(f.mark AS TEXT)),json_extract(CAST(f.mark AS TEXT),'$.state.lastTime'),NULL) last_time
                FROM past_end p LEFT JOIN usage_file f ON f.path=p.path
                WHERE (p.modified,p.path)<(?,?) ORDER BY p.modified DESC,p.path DESC LIMIT 100
                """, [.real(before), .text(name)])
            var batch: [PastEnds] = [], gone: [String] = []
            for row in rows {
                guard let path = row["path"]?.string, let modified = row["modified"]?.double else { continue }
                before = modified; name = path
                guard !failedEnds.contains(path), let root = roots.first(where: { !$0.stuck && path.hasPrefix($0.url.path + "/") }) else { continue }
                if stuck.contains(root.url.path) { failedEnds.insert(path); continue }
                try await breathe(&pace)
                if left <= 0 || Task.isCancelled || ProcessInfo.processInfo.systemUptime >= end {
                    try await saveEnds(batch, gone); return true
                }
                let codex = row["tool"]?.string == "codex", skipOwners = row["skip_owners"]?.int == 1, lastTime = row["last_time"]?.double
                if available == nil { available = there.numbers() }; let isThere = available!.contains(ChatPath.number(path))
                do {
                    let result = try await steady.run { [places] () throws -> PastEnds? in
                        var s = stat()
                        guard lstat(path, &s) == 0 else {
                            if errno == ENOENT, stat(root.url.path, &s) == 0 { return nil }
                            throw CocoaError(.fileReadUnknown)
                        }
                        guard isThere, s.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
                        return try PastEnds(TranscriptFile(path, s), codex: codex, skipOwners: skipOwners, lastTime: lastTime, places: places, until: end)
                    }
                    if let result { left -= 1; bytes += result.bytes; batch.append(result) } else { gone.append(path) }
                } catch is CancellationError {
                    try await saveEnds(batch, gone); return true
                } catch {
                    if error is Steady.Stuck { _ = forgo(); stuck.insert(root.url.path) }
                    failedEnds.insert(path)
                }
            }
            try await saveEnds(batch, gone)
            if rows.count < 100 { return false }
        }
    }
    /// The rules in chats that were read before their words were kept. What cannot be opened is passed by: those rules stay unknown.
    private func readRules(_ roots: [UsageRoot], _ pace: inout Pace, until end: Double) async throws -> Bool {
        while let page = try await RulePast.next(store.db) {
            guard !page.isEmpty else { try await RulePast.save([], through: nil, mac: me, store.db); return false }
            var found: [RulePast] = [], through: Int64?, isOver = false
            for (n, path) in page {
                if Task.isCancelled || ProcessInfo.processInfo.systemUptime >= end { isOver = true; break }
                if let root = roots.first(where: { path.hasPrefix($0.url.path + "/") }), !root.stuck {
                    do {
                        let read = try await steady.run { [places] () throws -> RulePast? in
                            var s = stat(); guard lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
                            return try RulePast(TranscriptFile(path, s), places: places, until: end)
                        }
                        if let read { bytes += Int64(read.bytes); if !read.rules.isEmpty { found.append(read) } }
                    } catch is CancellationError { isOver = true; break } catch { if error is Steady.Stuck { _ = forgo() } }
                }
                through = n; try await breathe(&pace)
            }
            if let through { try await RulePast.save(found, through: through, mac: me, store.db) }
            if isOver { return true }
        }
        return false
    }
    private func saveEnds(_ batch: [PastEnds], _ gone: [String]) async throws { if !batch.isEmpty { open = [:] }; try await store.saveEnds(batch, gone: gone, me: me) }
    private func records(whole: Bool) async throws {
        let since = desktop.looked ? Date().timeIntervalSince1970 - 2 * 86400 : 0
        guard try await Self.needsRecords(store.db, me: me, since: since) else { return }
        var next = desktop; let rows = next.changes()
        if !rows.isEmpty { let store = store; try await store.change { db in try store.saveOwners(rows, [], db, how: "record") } }
        next.looked = next.looked || whole; desktop = next
    }

    /// The first look covers every desktop request. Later, a Mac can have years of unassigned
    /// copies but only a handful of recent requests, or the reverse. Probe bounded index ranges
    /// before joining. A probe chooses the order only, never which records are eligible.
    static func needsRecords(_ db: isolated Database, me: String, since: Double) throws -> Bool {
        let copies = "usage_copy c INDEXED BY usage_desktop"
        let mine = "c.mac=(SELECT id FROM usage_name WHERE text=?1) AND c.own=1 AND c.account=0"
        let missing = "r.at>=?2 AND NOT EXISTS (SELECT 1 FROM usage_told WHERE chat=n.text AND how='record')"
        var from = "\(copies) CROSS JOIN usage_request r ON r.key=c.key"
        if since > 0 {
            // Preserve the cheap exits when there are no copies or the very first one needs a look.
            let first = try db.run("""
                SELECT EXISTS(SELECT 1 FROM usage_request r JOIN usage_name n ON n.id=r.chat
                    WHERE r.key=c.key AND \(missing)) needed FROM \(copies) WHERE \(mine) LIMIT 1
                """, [.text(me), .real(since)])
            guard let needed = first.first?["needed"]?.int else { return false }
            if needed == 1 { return true }
            for offset: Int64 in [15, 255, 4095] {
                if try db.run("SELECT 1 FROM \(copies) WHERE \(mine) LIMIT 1 OFFSET ?2", [.text(me), .int(offset)]).isEmpty { break }
                if try db.run("SELECT 1 FROM usage_request INDEXED BY usage_request_at WHERE at>=? LIMIT 1 OFFSET ?", [.real(since), .int(offset)]).isEmpty {
                    from = "usage_request r INDEXED BY usage_request_at CROSS JOIN \(copies) ON c.key=r.key"
                    break
                }
            }
        }
        return try !db.run("""
            SELECT 1 x FROM \(from) CROSS JOIN usage_name n ON n.id=r.chat WHERE \(mine) AND \(missing) LIMIT 1
            """, [.text(me), .real(since)]).isEmpty
    }

    // MARK: Files read before anyone looked at how a run went
    /// How far that got in a file too long for one go.
    private var half: (path: String, mark: UsageMark, found: UsageStore.Reread)?
    /// Reads them once more from their start, when nothing else waits. Their tokens stay as they were counted. True when some are left.
    private func readAgain(_ roots: [UsageRoot], _ pace: inout Pace, until end: Double) async throws -> Bool {
        var tried: Set<String> = []; lazy var buffer = UsageBuffer()
        while !Task.isCancelled, ProcessInfo.processInfo.systemUptime < end {
            let list = try await store.again(200 + tried.count).filter { !tried.contains($0) }; if list.isEmpty { return false }
            for path in list {
                try await breathe(&pace)
                if Task.isCancelled || ProcessInfo.processInfo.systemUptime >= end { return true }
                tried.insert(path); var s = stat()
                // One that is gone, or on a drive that is away, keeps what is known. Its place in the list goes when the counter forgets it too.
                guard let root = roots.first(where: { path.hasPrefix($0.url.path + "/") && !$0.stuck }), !root.grokSessions,
                      root.allows(String(path.dropFirst(root.url.path.count + 1)), directory: false),
                      lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { continue }
                let file = TranscriptFile(path, s), from = half?.path == path ? half?.mark : nil
                do {
                    let chats = try await mark(of: path).gone.chats          // how it ran up to there was cleared
                    let reader = try await steady.run { [buffer, places] in try UsageFileReader(file, last: from, gone: (nil, nil, chats), buffer: buffer, places: places, until: end) }
                    var found = from != nil && reader.mark.offset > 0 ? half?.found ?? .init() : UsageStore.Reread()
                    while !reader.done, !Task.isCancelled, ProcessInfo.processInfo.systemUptime < end {
                        do { bytes += Int64(try await steady.run { try reader.step() }) } catch is CancellationError { break }
                        if reader.parser.items.count >= 2000 { found.take(&reader.parser) }
                        try await breathe(&pace)
                    }
                    found.take(&reader.parser); let mark = try reader.position(); half = (path, mark, found)
                    guard reader.done else { return true }
                    open[path] = nil
                    if try await store.saveAgain(path, mark, found, me: me) { half = nil; tried.remove(path) }; if path.contains("/.system_generated/") { unnamed = nil }
                } catch let e as Database.SQLError { throw e } catch is CancellationError { return true } catch { if error is Steady.Stuck { buffer = forgo(); half = nil }; continue }
            }
        }
        return try await !store.again(1).isEmpty
    }
    /// A thread that is still stuck keeps what it was given, so everything it may touch is made new.
    private func forgo() -> UsageBuffer { places = UsagePlaces(home: home); return UsageBuffer() }
    private func recall(_ generation: String?) async throws {
        if generation != knownAt { packed.clear(); known = nil; unnamed = nil; open = [:]; seen = [:]; knownAt = generation }           // something was cleared or put back
        guard known == nil else { return }
        let rows = try await store.db.run("SELECT path,size,modified,CASE WHEN path GLOB '*.zst' AND json_valid(CAST(mark AS TEXT)) THEN json_extract(CAST(mark AS TEXT),'$.tail') END stamp FROM usage_file")
        var k = CountedChats(room: rows.count); for r in rows { if let p = r["path"]?.string, let s = r["size"]?.int, let m = r["modified"]?.double { k.set(p, size: s, modified: m, stamp: r["stamp"]?.string) } }
        if known == nil { known = k }
    }
    /// Where reading stopped in the chats that are written to now, as it was saved, so that it is not read and decoded again for each new line. The ones written to last, 64 at most.
    private(set) var open: [String: UsageMark] = [:]
    /// For measuring: how often a saved place was read and decoded.
    private(set) var decoded = 0
    /// Remembers one that was read to its end. `isOpen`: it was read because it was just written to.
    private func learn(_ d: UsageStore.Done, isOpen: Bool = false) {
        let path = d.file.url.path; scan?.saw(path); known?.set(path, size: d.file.size, modified: d.file.modified, stamp: d.file.compressed ? d.mark.tail : nil)
        if d.mark.state.nameless == true { unnamed?.insert(path) } else if unnamed?.isEmpty == false { unnamed?.remove(path) }
        guard isOpen || open[path] != nil else { return }; open[path] = d.mark
        if open.count > ChatWatch.mostOpen, let oldest = open.min(by: { ($0.value.modified ?? 0) < ($1.value.modified ?? 0) })?.key { open[oldest] = nil }
    }
    /// Antigravity writes an answer in the transcript a moment before its database says which model gave it. Such a chat is read once more when the database has changed.
    /// `unnamed`: the chats that wait for that. The table is only asked for them once, because for that it reads what is known of every chat.
    private var asked: [String: String] = [:], unnamed: Set<String>?
    private func nameless() async throws {
        if unnamed == nil {
            unnamed = []
            do { unnamed?.formUnion(try await store.db.run("SELECT path FROM usage_file WHERE path IN (SELECT path FROM usage_file WHERE path LIKE '%/.system_generated/logs/%') AND size>=0 AND json_extract(CAST(mark AS TEXT),'$.state.nameless')=1").compactMap { $0["path"]?.string }) }
            catch { unnamed = nil; throw error }
        }
        for path in unnamed ?? [] {
            guard let now = GravityChat.database(of: path).flatMap(GravityChat.stamp), asked[path] != now else { continue }
            let again = try await store.db.run("UPDATE usage_file SET size=-1,mark=NULL WHERE path=? AND size>=0 AND json_extract(CAST(mark AS TEXT),'$.state.nameless')=1 RETURNING 1 x", [.text(path)])
            asked[path] = now; unnamed?.remove(path); if !again.isEmpty { known?.forget(path); settle(path) }
        }
    }
    /// The chats that were counted and written to since then, as a list in JSON. nil: not known now, so the table has to be asked.
    func recent(since: Double) async -> String? {
        guard known != nil, (try? await store.db.get("records.change")) == knownAt, let names = known?.recent(since: since), let d = try? JSONEncoder().encode(names) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }
    private func isNew(_ f: TranscriptFile) -> Bool { known?.isNew(f) ?? true }
    private func gravityCutoff(_ file: URL, _ own: Double?) async throws -> Double? {
        guard try await store.db.get("records.tokens") != nil else { return nil }
        let run = file.deletingPathExtension().lastPathComponent
        let logs = file.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "brain/\(run)/.system_generated/logs")
        var cutoff = own
        for name in ["transcript_full.jsonl", "transcript.jsonl"] {
            if let t = try await Cleared.since("tokens", logs.appending(path: name).path, files: ["usage_file"], store.db) {
                cutoff = max(cutoff ?? t, t)
            }
        }
        return cutoff
    }
    /// How far it was read, and what stays gone when it is read from its beginning.
    private func mark(of path: String) async throws -> (UsageMark?, gone: (tokens: Double?, limits: Double?, chats: Double?)) {
        var mark = open[path]
        // The table goes before what is kept: it may say that the chat is to be read once more.
        if let m = mark { let row = try await store.db.run("SELECT size,modified FROM usage_file WHERE path=?", [.text(path)]).first; if row?["size"]?.int != m.size || row?["modified"]?.double != m.modified { mark = nil } }
        if mark == nil {
            let row = try await store.db.run("SELECT size,modified,mark FROM usage_file WHERE path=?", [.text(path)]).first
            if case .blob(let d) = row?["mark"] { mark = try? JSONDecoder().decode(UsageMark.self, from: d); decoded += 1 }
            if row?["size"]?.int == -2 { mark = UsageMark(); mark?.repairing = true }
            if mark != nil, mark!.size == nil, let s = row?["size"]?.int, s >= 0 { mark!.size = s; mark!.modified = row?["modified"]?.double }       // saved by an older version
        }
        return (mark, (try await Cleared.since("tokens", path, files: ["usage_file"], store.db), try await Cleared.since("limits", path, files: ["usage_file"], store.db), try await Cleared.since("chats", path, files: ["usage_file", "history_files"], store.db)))
    }
    /// Each folder by itself, all at once. One that did not answer keeps what was known of it.
    /// `news`: macOS has told of all changes in these up to now, so most of them need no look at each chat.
    private func look(_ roots: [UsageRoot], _ work: FolderWork, _ news: ChatNews? = nil) async -> ChatLooks {
        func key(_ r: UsageRoot) -> String { r.folder + " " + r.url.path }
        let last = roots.map { kept[key($0)] ?? .init() }, before = seen; kept = [:]; seen = [:]; rootPaths = roots.map(\.url.path); stirred = []; during = []
        let near = news == nil ? [] : (known?.names(since: Date().timeIntervalSince1970 - 86400) ?? []) + newest.map(\.url.path); var rests: [Int: (rest: ChatRest, near: Set<String>)] = [:]
        if let news, known != nil { for (i, p) in rootPaths.enumerated() where news.told.contains(p) && !roots[i].stuck { if var r = before[p], r.holds(most: restsFor) {
            let near = Set(near.filter { $0.hasPrefix(p + "/") }); guard r.pays(near) else { continue }
            rests[i] = (r, near); r.waiting = []; seen[p] = r
        } } }
        let answers = await withTaskGroup(of: (Int, ChatLook?, ChatRest.Now?).self) { g in
            for (i, r) in roots.enumerated() { let l = last[i], rest = rests[i]; g.addTask {
                var now: ChatRest.Now?
                if let rest { now = await work.ask(r.url.path, within: 30) { rest.rest.now(rest.near) }; if now?.holds == true { return (i, nil, now) } }
                return (i, r.stuck ? nil : await work.ask(r.url.path, within: 30) { ChatWalk.look(r, l) }, now)
            } }
            return await g.reduce(into: [Int: (look: ChatLook?, now: ChatRest.Now?)]()) { $0[$1.0] = ($1.1, $1.2) }
        }
        let all = answers.compactMapValues(\.look), resting = answers.filter { $0.value.now?.holds == true }.compactMapValues(\.now), hasLinks = all.values.contains(where: \.hasLinks)
        // A link can lead into a folder that was not looked at, and its chats would be found under a second name.
        if hasLinks, !resting.isEmpty { for (i, r) in roots.enumerated() where !last[i].folders.isEmpty { kept[key(r)] = last[i] }; return await look(roots, work) }
        // It only pays where most folders need not be opened next time: not on drives that do not keep the time of a change.
        for (i, r) in roots.enumerated() { let f = all[i].map { $0.still * 2 >= $0.folders.folders.count ? $0.folders : .init() } ?? last[i]; if !f.folders.isEmpty { kept[key(r)] = f } }
        var out = ChatLooks(roots.indices.filter { resting[$0] == nil }.map { all[$0] })
        for (i, p) in rootPaths.enumerated() {
            if let now = resting[i], let r = rests[i] { out.add(r.rest, now); continue }
            seen[p] = nil; guard let news, news.told.contains(p), stirred?.contains(p) == false, let l = all[i] else { continue }
            seen[p] = ChatRest(l, files: l.chats.count, gone: answers[i]?.now?.missing ?? before[p]?.gone ?? [])
        }
        if hasLinks || out.twice > 0 { seen = [:] }
        looked = (out.asked, out.opened); return out
    }
    /// A name in there came or went. nil: macOS has lost something, or a folder was moved. The next count looks at every chat of it.
    func unsettle(_ paths: [String]?) {
        guard let paths else { seen = [:]; stirred = nil; return }
        for p in paths { for r in rootPaths where (p + "/").hasPrefix(r + "/") { seen[r] = nil; stirred?.insert(r) } }
    }
    /// One of the chats was written to. A new one changes how many there are.
    private func settle(_ path: String) {
        guard !rootPaths.isEmpty else { return }; if during.count <= ChatRest.mostWaiting { during.insert(path) }
        guard known?.has(path) == true || known != nil && seen.contains(where: { path.hasPrefix($0.key + "/") && $0.value.waiting.contains(path) }) else { unsettle([path]); return }
        for p in seen.keys where path.hasPrefix(p + "/") { wait(for: [path], in: p) }
    }
    private func wait(for paths: some Sequence<String>, in root: String) {
        seen[root]?.waiting.formUnion(paths); if let n = seen[root]?.waiting.count, n > ChatRest.mostWaiting { seen[root] = nil }
    }
    /// For measuring: what the last look at the folders asked and opened, and the bytes kept until the next.
    private(set) var looked = (asked: 0, opened: 0)
    var held: (folders: Int, chats: Int) { (kept.values.reduce(0) { $0 + $1.size }, known?.size ?? 0) }

    // MARK: New lines
    /// Reads these chats now. While old chats are being counted they go in between, and the rest that follows old work is not cut short.
    func changed(_ files: [(file: TranscriptFile, folder: String)]) async throws {
        for f in files { settle(f.file.url.path); fresh[f.file.url.path] = f }; let began = ProcessInfo.processInfo.systemUptime          // before anything that can fail, or nobody would have them
        do {
            try await prepare(); if running { nap?.cancel(); askSoon(); return }
            // None wait either while another reading has them and has not saved them yet.
            try await readFresh(); if fresh.isEmpty, !isLive { unsaved.lines = false }
        } catch { if !(error is CancellationError) { unsaved.lines = true; let now = ProcessInfo.processInfo.systemUptime; failedTry = (now, now - began) }; throw error }
    }
    /// Another try for those that could not be saved. One that somebody else has just begun counts as this one.
    func saveAgain() async throws { while isLive, !Task.isCancelled { try await Task.sleep(for: .milliseconds(10)) }; try await changed([]) }
    private func askSoon() {
        guard !isAsking else { return }; isAsking = true
        Task(priority: .utility) { [weak self, patience] in try? await Task.sleep(for: .seconds(patience)); await self?.askNow() }
    }
    private func askNow() { isAsking = false; if running, !fresh.isEmpty { old.raise() } }
    private func readFresh() async throws {
        guard !fresh.isEmpty, !isLive else { return }; isLive = true; defer { isLive = false }
        let generation = try await store.db.get("records.change"); try await recall(generation); let signIns = try await signedIn(); lazy var buffer = UsageBuffer()
        // What comes in while the hours are added up is read too: whoever brought it left it to this.
        repeat { while !fresh.isEmpty, !Task.isCancelled {
            // Several agents write at once. Their lines are saved together, which changes the same pages of the database once.
            var some: [(path: String, f: (file: TranscriptFile, folder: String))] = [], reads: [UsageStore.Read] = [], done: [UsageStore.Done] = [], held = 0, isLong = false
            while done.count < 50, held < 1000, let (path, f) = fresh.first, !Task.isCancelled {
                fresh[path] = nil; guard isNew(f.file) else { continue }
                let end = ProcessInfo.processInfo.systemUptime + 20
                do {
                    let (last, gone) = try await mark(of: path); guard f.file.size - (last?.offset ?? 0) <= limits.long else { if running { tooLong[path] = f }; continue }
                    let reader = try await steady.run { [buffer, places] in try UsageFileReader(f.file, last: last, gone: gone, buffer: buffer, places: places, until: end) }
                    while !reader.done, !Task.isCancelled, ProcessInfo.processInfo.systemUptime < end { bytes += Int64(try await steady.run { try reader.step() }) }
                    if !reader.done { try Task.checkCancellation() }          // stopped before its end: saved as it is, nobody would know of the rest
                    let saved = try reader.checkpoint(finished: reader.done); some.append((path, f)); if saved.mark.long != last?.long { isLong = true }
                    if !reader.parser.items.isEmpty || !reader.parser.seen.isEmpty || !reader.parser.obsolete.isEmpty { let r = reader.take(f.folder); held += r.items.count; if !r.items.isEmpty || !r.seen.isEmpty || !r.obsolete.isEmpty { reads.append(r) } }
                    done.append(saved)
                } catch let e as Database.SQLError { for x in some + [(path, f)] { fresh[x.path] = fresh[x.path] ?? x.f }; throw e }
                catch is CancellationError where Task.isCancelled { fresh[path] = fresh[path] ?? f; break }          // the count was stopped, not this chat: the next reading has it
                catch { if error is Steady.Stuck { buffer = forgo() }; continue }          // it went, or cannot be opened: the next count says so
            }
            guard !done.isEmpty else { continue }
            do { try await store.save(reads, done, me: me, signIns: signIns, generation: generation) } catch { for x in some { fresh[x.path] = fresh[x.path] ?? x.f }; throw error }
            if running { overtaken.formUnion(done.filter(\.finished).map(\.file.url.path)) }
            for d in done where d.finished { learn(d, isOpen: true) }; if isLong { long = nil }
        }
        // An agent at work comes by every second. Answers read the hour that goes on from its requests, so adding it up once a minute is enough.
        let now = ProcessInfo.processInfo.systemUptime; if now - summedAt >= Self.often { summedAt = now; try await store.sumHours(me: me) } } while !fresh.isEmpty && !Task.isCancelled
    }
    private static let often = 60.0
    private var summedAt = -often, whoAt: (at: Double, who: UsageStore.SignIns)?
    /// Who is signed in, looked up twice a minute. A session that says who it is in between has its requests looked at again.
    private func signedIn() async throws -> UsageStore.SignIns {
        let now = ProcessInfo.processInfo.systemUptime; if let w = whoAt, now - w.at < Self.often / 2 { return w.who }
        let s = try await store.signIns(); try await store.apply(s, me: me, until: now + 1); whoAt = (now, s); return s
    }
    /// The rest after work, during which a new line is read at once.
    private func breathe(_ pace: inout Pace) async throws {
        if !fresh.isEmpty { try await readFresh() }
        guard let rest = pace.due() else { return }; let until = ProcessInfo.processInfo.systemUptime + rest
        while !Task.isCancelled {
            let left = until - ProcessInfo.processInfo.systemUptime; if left <= 0 { break }
            let t = Task { do { try await Task.sleep(for: .seconds(left)) } catch {} }; nap = t; await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }; nap = nil
            if !fresh.isEmpty { try await readFresh() }
        }
        pace.rested()
    }
}

/// Reading old chats is never urgent. After each short piece of work it stands still 19 times as long, about 5 % of one core.
struct Pace {
    static let rest = 19.0
    let rest: Double, end: Double
    private var since = ProcessInfo.processInfo.systemUptime, spent = Pace.processor()
    init(rest: Double = Pace.rest, end: Double) { self.rest = rest; self.end = end }
    /// Seconds the helper has kept a processor busy. Waiting for one, or for a slow drive, is no work and earns no rest:
    /// on a crowded Mac it would otherwise stand still nearly all the time.
    static func processor() -> Double {
        func seconds(_ who: Int32) -> Double {
            var r = rusage(); getrusage(who, &r)
            return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
        }
        return seconds(RUSAGE_SELF) + seconds(RUSAGE_CHILDREN)
    }
    mutating func breathe() async { if let s = due() { if s > 0 { try? await Task.sleep(for: .seconds(s)) }; rested() } }
    /// How long to stand still now. nil: too little was done to need it yet.
    func due() -> Double? {
        let now = ProcessInfo.processInfo.systemUptime; guard now - since > 0.03 else { return nil }
        let busy = min(now - since, Pace.processor() - spent); return rest > 0 && now < end && busy > 0 ? min(busy * rest, 20, end - now) : 0
    }
    mutating func rested() { since = ProcessInfo.processInfo.systemUptime; spent = Pace.processor() }
}
