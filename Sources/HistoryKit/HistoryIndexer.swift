import Darwin
import Foundation
import HelperCore

struct GroupLimit: Sendable, Equatable {
    var messages = 256, bytes = 512 << 10, chats = 64
    /// So many times these messages and chats may go in together, as long as that is quick.
    var upTo = 1
    static let none = GroupLimit(messages: 0, bytes: 0, chats: 0)
    /// What sets the bound is the time that nobody else could use the database for the last group, not a number of chats: somebody may be waiting for an answer.
    static func times(_ n: Int, held: Double, upTo: Int) -> Int { held > 0.05 ? max(1, n / 2) : held < 0.02 ? min(upTo, n * 2) : min(upTo, n) }
}

actor HistoryIndexer {
    struct Result {
        var changed = 0
        var compressed = 0
        var failures = 0
        var walked = false
        var done = false          // every chat was looked at
        var ended = false         // the same, also when some of them could not be read
        var isHeld = false        // the database was held or the drive was full, so what is in `left` was not saved
        var hasSaved = false      // the database took a chat, or a part of one
        var left: [TranscriptFile] = []      // of those that were asked for: too much to read now, or no time
    }

    private struct Held {
        var chats = [SavedChat]()
        var messages = 0, bytes = 0
        var ids = Set<String>(), advanced = [String: Bool]()

        mutating func add(_ one: SavedChat, advanced: Bool) {
            chats.append(one)
            messages += one.batch.messages.count
            bytes += one.batch.bytes
            if let id = one.state.id { ids.insert(id) }
            self.advanced[one.file.url.path] = advanced && one.state.id != nil
        }
    }

    private struct Pass {
        let limit: GroupLimit
        var times = 1             // how many times the limit the next group may be
        var isQuick = false       // only of some chats, so there is no list of a walk to put them back on
        var held = Held()
        var counted = Set<String>()
        var result = Result()

        var full: Bool {
            !held.chats.isEmpty && (held.messages >= limit.messages * times || held.bytes >= limit.bytes || held.chats.count >= limit.chats * times)
        }
    }

    let db: Database
    private let packed = PackedPass()
    private var failures = 0
    private var end: Double = 0
    private var discovery: TranscriptDiscovery?, began = 0.0, settled = SettledChats()
    private let folders: FolderWork
    /// For measuring: folders whose names the last walk had to read, and chats it asked the database about.
    private(set) var walk = (opened: 0, compared: 0)
    private var limit: TurnLimit, clock: TurnClock, turn: FileTurn?
    private(set) var yields = 0, saveTransactions = 0
    private var groupLimit = GroupLimit()
    var packedReplayBytes: Int64 { packed.replayed }

    init(db: Database, limit: TurnLimit = .init(), clock: TurnClock = .init(), folders: FolderWork = .init()) { self.db = db; self.limit = limit; self.clock = clock; self.folders = folders }
    func turns(_ limit: TurnLimit, clock: TurnClock = .init()) { self.limit = limit; self.clock = clock }
    func group(_ limit: GroupLimit) { groupLimit = limit }
    func beforeVerify(_ visit: @escaping @Sendable (ZstdReader) throws -> Void) { packed.beforeVerify = visit }

    /// Long lines (pictures) leave large freed blocks behind. They are handed back regularly so the helper stays small.
    private var handled = 0
    private let places = UsagePlaces()
    // One set of buffers for every file. `Data` asks for new memory at every step as a long line grows, and the system keeps the old blocks.
    private var line = LineBuffer(LineBuffer.longest); private let block = LineBuffer(65536)
    /// A long line leaves the buffer as large as it was, up to 5 MB, and the next one may be days away. So one that has grown is given back when a pass is over.
    private func rested() { if line.most > 1 << 18 { line = LineBuffer(LineBuffer.longest); malloc_zone_pressure_relief(nil, 0) } }
    /// For tests: the most this indexer still holds of a long line.
    var held: Int { line.most }
    private func tidy(_ bytes: Int) {
        handled += bytes
        if handled > 16 << 20 { handled = 0; malloc_zone_pressure_relief(nil, 0) }
    }

    /// Also inside a long file, so one of several gigabytes is not read in a burst.
    private var pace = Pace(end: 0)
    private func breathe(limited: Bool = false) async {
        guard pace.rest > 0, let seconds = pace.due() else { return }
        if seconds > 0 {
            if limited { turn?.pause(clock) }
            try? await Task.sleep(for: .seconds(seconds))
            if limited { turn?.resume(clock) }
        }
        pace.rested()
    }

    private var expired: Bool { Task.isCancelled || clock.now() >= end }

    func scan(_ roots: [URL], until deadline: Double, rest: Double = Pace.rest, atMost: Int = .max) async -> Result {
        await scan(roots.map { UsageRoot(url: $0, folder: "") }, until: deadline, rest: rest, atMost: atMost)
    }

    func scan(_ roots: [UsageRoot], until deadline: Double, rest: Double = Pace.rest, atMost: Int = .max) async -> Result {
        end = deadline; pace = Pace(rest: rest, end: deadline)
        defer { if Task.isCancelled { packed.clear() }; rested(); malloc_zone_pressure_relief(nil, 0) }
        var pass = Pass(limit: groupLimit), known = settled; settled = SettledChats(); defer { settled = known }
        guard !expired else { return pass.result }
        do {
            try await HistoryStore.prepare(db)
            let old = clock.now() - began >= 1800
            if discovery?.roots != roots || old {
                pass.result.walked = old && discovery?.done == true; walk = (0, 0)
                try await TranscriptDiscovery.start(db)
                try await known.begin(db); discovery = TranscriptDiscovery(roots, folders); failures = 0; began = clock.now()
            }
            guard let listing = discovery else { return pass.result }
            while !listing.done, !expired {
                let some = await listing.next(&known, until: end, now: clock.now); walk = (listing.opened, walk.compared + some.count)
                for i in try await TranscriptDiscovery.enqueue(some.map(\.file), long: limit.long, last: listing.done, in: db) { if let c = some[i].seen { known.add(c) } }
                if listing.done { known.end() }; await breathe()
            }
            pass.result.failures = listing.failures + failures
            if pass.result.failures > 0 { try await gap() }
            guard listing.done, !expired else { return pass.result }
            var left = atMost
            while !expired {
                guard let file = try await TranscriptDiscovery.next(db, slot: packed.path) else {
                    guard await flush(&pass) else { break }
                    if try await HistoryStore.finish(db, files: pass.result.failures, roots: roots.map(\.url.path), &known.left) { known.forget() }
                    if try await db.get(HistoryStore.readOnce) != "1" { try await db.set(HistoryStore.readOnce, "1") }
                    if pass.result.failures == 0, try await db.get(HistoryStore.gaps) == "1" { try await db.set(HistoryStore.gaps, "0") }
                    discovery = nil; packed.clear(); turn = nil; pass.result.walked = true; pass.result.ended = true
                    pass.result.done = pass.result.failures == 0
                    break
                }
                if expired || left <= 0 { break }
                left -= 1
                let path = file.url.path
                if file.compressed, packed.path != path { packed.clear() }
                let limited = try await !TranscriptDiscovery.isAlone(db, file)
                var outcome = TurnResult(end: .failed)
                do {
                    outcome = try await index(file, limited: limited, pass: &pass)
                    if outcome.changed {
                        if !pass.counted.contains(path) { pass.result.changed += 1 }
                        if outcome.end == .yielded { pass.counted.insert(path) }
                        _ = try await WordIndex.history.step(db)
                    }
                } catch is CancellationError {
                    if file.compressed { try await gap() }
                    break
                } catch where HistoryStore.willPass(error) { throw error }        // not the chat's fault: the next walk has it
                catch { outcome.end = .failed }
                if outcome.end == .cut { break }
                turn = nil
                if outcome.end == .yielded {
                    yields += 1; try await TranscriptDiscovery.yield(db, file, yields)
                } else {
                    if packed.path == path { packed.clear() }
                    if outcome.end == .failed {
                        failures += 1; pass.result.failures += 1
                        if pass.result.failures == 1 { try await gap() }
                    }
                    try await TranscriptDiscovery.drop(db, file)
                }
                if pass.full, !(await flush(&pass)) { break }
                await breathe()
            }
        } catch is CancellationError {
            // Only a question to the database ends early, never a change. The queue is as it was, and the next pass goes on with it.
            _ = await flush(&pass)
            return pass.result
        } catch {
            // The next walk begins anew and finds what was held as well.
            discovery = nil; packed.clear(); turn = nil; pass.held = Held()
            if HistoryStore.willPass(error) { pass.result.isHeld = true }
            try? await gap()
            pass.result.failures += 1
        }
        _ = await flush(&pass)
        return pass.result
    }

    private func flush(_ pass: inout Pass) async -> Bool {
        let held = pass.held
        guard !held.chats.isEmpty else { return true }
        pass.held = Held()
        do {
            var results = [HistoryStore.Outcome](), stopped = false, from = ProcessInfo.processInfo.systemUptime
            do {
                do { results = try await HistoryStore.save(db, group: held.chats); saveTransactions += 1 }
                catch where !(error is CancellationError) {
                    if HistoryStore.willPass(error) { throw error }
                    // Together they cannot be saved, so each has its own try. One that fails counts as a chat that could not be read.
                    for one in held.chats {
                        do { results.append(try await HistoryStore.save(db, one).outcome); saveTransactions += 1 }
                        catch where !(error is CancellationError) { if HistoryStore.willPass(error) { throw error }; if !results.contains(.failed) { try await gap() }; results.append(.failed) }
                    }
                }
            } catch is CancellationError {
                // The walk has already dropped these files from its queue.
                if pass.isQuick { pass.result.left += held.chats.dropFirst(results.count).map(\.file); return false }
                try await TranscriptDiscovery.enqueue(held.chats.dropFirst(results.count).map(\.file), long: limit.long, last: true, in: db)
                try await gap(); stopped = true
            }
            var longest = ProcessInfo.processInfo.systemUptime - from
            let before = pass.result.failures
            for (one, outcome) in zip(held.chats, results) {
                switch outcome {
                case .saved:
                    let path = one.file.url.path; pass.result.hasSaved = true
                    if held.advanced[path] == true, !pass.counted.contains(path) { pass.result.changed += 1 }
                case .shadowed: break
                case .overtaken: pass.result.left.append(one.file)
                case .failed: failures += 1; pass.result.failures += 1
                }
            }
            if before == 0, pass.result.failures > 0 { try await gap() }
            if stopped { return false }
            from = ProcessInfo.processInfo.systemUptime; _ = try await WordIndex.history.step(db, max(64, held.messages))
            longest = max(longest, ProcessInfo.processInfo.systemUptime - from); pass.times = GroupLimit.times(pass.times, held: longest, upTo: pass.limit.upTo)
            return true
        } catch {
            discovery = nil; packed.clear(); turn = nil; pass.result.failures += 1
            // New chats stay on the list of whoever gave them, and are read again once the database can be written to.
            if HistoryStore.willPass(error) { pass.result.isHeld = true; if pass.isQuick { pass.result.left += held.chats.map(\.file); return false } }
            try? await gap(); return false
        }
    }

    /// Only these, which were just written to. They are saved together: each time the same pages of the database are written once more.
    /// `atMost`: a chat with more than so many new bytes is left for later.
    func read(_ files: [TranscriptFile], until deadline: Double, rest: Double, atMost: Int64 = .max) async -> Result {
        await enter(); defer { leave() }
        defer { if Task.isCancelled { packed.clear() }; rested() }
        end = deadline; pace = Pace(rest: rest, end: deadline); most = atMost
        var pass = Pass(limit: groupLimit, isQuick: true), next = 0
        for f in files {
            if expired { break }; next += 1
            do {
                let r = try await index(f, limited: false, pass: &pass)
                if r.changed { pass.result.changed += 1 }; if r.end == .cut || r.end == .yielded { pass.result.left.append(f) }
            }
            catch is CancellationError { next -= 1; break }
            catch where HistoryStore.willPass(error) { if packed.path == f.url.path { packed.clear() }; next -= 1; pass.result.failures += 1; pass.result.isHeld = true; break }
            catch { if packed.path == f.url.path { packed.clear() }; failures += 1; pass.result.failures += 1; try? await gap() }
            if pass.full, !(await flush(&pass)) { break }
            await breathe()
        }
        _ = await flush(&pass); pass.result.left += files.dropFirst(next)
        return pass.result
    }
    private var most = Int64.max
    // One of these at a time: they share the memory for lines. Who waits goes on in the order they came.
    private var isReading = false, waiting: [CheckedContinuation<Void, Never>] = []
    private func enter() async { if isReading { await withCheckedContinuation { waiting.append($0) } } else { isReading = true } }
    private func leave() { if waiting.isEmpty { isReading = false } else { waiting.removeFirst().resume() } }

    private struct NamePass: Sendable {
        let stamp: String, generation: String?, last: Int64
    }
    private var namesRead: [String: NamePass] = [:]
    // Keep only positions, never titles or file contents. A collision costs a full pass.
    private var nameLines: [Int: Range<Int>]?
    private var nameSource: String?
    private(set) var nameWork = (runs: 0, lines: 0, bytes: 0)

    private func name(_ line: Data) -> (id: String, title: String)? {
        nameWork.lines += 1
        guard let row = try? JSONDepth.safeObject(with: line) as? [String: Any],
              let id = row["id"] as? String, let title = Clean.label(row["thread_name"] as? String) else { return nil }
        return (id, title)
    }

    /// A new line in a chat gives it a new history_files row and can put back its provisional title.
    /// If the list of names itself is unchanged, read just the last valid line for each such chat.
    private func recentNames(_ file: TranscriptFile, after last: Int64, through high: Int64,
                             lines: [Int: Range<Int>]) async throws -> [(String, String)]? {
        let runs = try await db.run("""
            SELECT r.id,r.title FROM history_files f CROSS JOIN history_runs r ON r.path=f.path
            WHERE f.rowid>? AND f.rowid<=? AND r.tool='codex' LIMIT 65
            """, [.int(last), .int(high)])
        nameWork.runs += runs.count
        guard runs.count <= 64 else { return nil }
        var reader: TranscriptReader?, new: [(String, String)] = []
        for run in runs {
            guard let id = run["id"]?.string, let range = lines[id.hashValue] else { continue }
            try Task.checkCancellation()
            if reader == nil { reader = try TranscriptReader(file) }
            guard let reader else { return nil }
            try reader.position(at: Int64(range.lowerBound), end: .infinity)
            let data = try reader.read(maxBytes: range.count, end: .infinity)
            nameWork.bytes += data.count
            guard data.count == range.count, let entry = name(data), entry.id == id else { return nil }
            if entry.title != run["title"]?.string { new.append((id, entry.title)) }
        }
        return new
    }

    /// Codex keeps the names of its chats beside them, in a list that only grows. The last line about a chat holds its name now.
    func names(_ homes: [URL]) async -> Int {
        nameWork = (0, 0, 0)
        var n = 0
        for home in homes {
            let url = home.appending(path: "session_index.jsonl"), path = url.path
            var info = stat()
            guard !Task.isCancelled, Clean.canRead(url), lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size > 0, info.st_size < 16 << 20,
                  let mark = try? await db.run("SELECT max(rowid) n,(SELECT v FROM kv WHERE k='records.change') generation FROM history_files").first else { continue }
            let now = NamePass(stamp: PackedChat.stamp(info), generation: mark["generation"]?.string, last: mark["n"]?.int ?? 0)
            let old = namesRead[path]
            let same = old?.stamp == now.stamp && old?.generation == now.generation
            if same, old?.last == now.last { continue }
            var changes: [(String, String)]?
            if same, let old, old.last < now.last, homes.count == 1, nameSource == path, let nameLines {
                do { changes = try await recentNames(TranscriptFile(path, info), after: old.last, through: now.last, lines: nameLines) }
                catch { continue }
            }
            var positions: [Int: Range<Int>]?
            let rebuilding = changes == nil
            if rebuilding {
                guard let reader = try? TranscriptReader(TranscriptFile(path, info)),
                      let text = try? reader.read(maxBytes: Int(info.st_size), end: .infinity), text.count == info.st_size else { continue }
                nameWork.bytes += text.count
                var named: [String: String] = [:]
                if homes.count == 1 { positions = [:] }
                for line in text.split(separator: 10) {
                    if Task.isCancelled { return n }
                    guard let entry = name(line) else { continue }
                    named[entry.id] = entry.title
                    if named.count > 16384 { positions = nil }
                    positions?[entry.id.hashValue] = line.startIndex..<line.endIndex
                }
                guard let runs = try? await db.run("SELECT id,title FROM history_runs WHERE tool='codex'") else { continue }
                nameWork.runs += runs.count
                changes = runs.compactMap { r in
                    guard let id = r["id"]?.string, let title = named[id], title != r["title"]?.string else { return nil }
                    return (id, title)
                }
            }
            guard let new = changes, !Task.isCancelled, lstat(path, &info) == 0, PackedChat.stamp(info) == now.stamp else { continue }
            if !new.isEmpty {
                guard (try? await db.atomically { db -> Void in
                    guard try db.get("records.change") == now.generation else { throw CancellationError() }
                    for (id, title) in new { try db.run("UPDATE history_runs SET title=? WHERE id=? AND tool='codex'", [.text(title), .text(id)]) }
                }) != nil else { continue }
                n += new.count
            }
            if rebuilding { nameLines = positions; nameSource = path }
            if new.isEmpty || homes.count == 1 { namesRead[path] = now }
        }
        return n
    }

    private func gap() async throws {
        try await db.run("INSERT INTO kv VALUES(?,'1') ON CONFLICT(k) DO UPDATE SET v='1' WHERE v<>'1'", [.text(HistoryStore.gaps)])
    }

    /// Nothing of this chat was written. When another reading was quicker, the quick one has the chat on its list again: the other may have stopped before its end.
    private func stopped(_ outcome: HistoryStore.Outcome, _ pass: Pass) -> TurnResult { TurnResult(end: outcome == .overtaken && pass.isQuick ? .cut : .finished) }

    /// A complete, unchanged plain file needs neither the checkpoint bytes nor a generation
    /// lookup. Keep the run id for the held-copy check. One read transaction lets the database
    /// reuse both statements and keeps the clear generation together with the checkpoint.
    private(set) var checkpointBytes = 0
    private func lookup(_ file: TranscriptFile) async throws -> (generation: String?, row: [String: Database.Value]?) {
        let sql = """
            SELECT f.size,f.modified,f.complete,r.id,
                   CASE WHEN typeof(f.state)='blob' THEN
                     CASE WHEN f.size=?2 AND ?4=0 AND f.complete=1 AND abs(f.modified-?3)<0.001
                          THEN 1 ELSE f.state END
                   END state
            FROM history_files f LEFT JOIN history_runs r USING(path) WHERE f.path=?1
            """
        let args: [Database.Value] = [.text(file.url.path), .int(file.size), .real(file.modified), .int(file.compressed ? 1 : 0)]
        let result = try await db.reading { db in
            let row = try db.run(sql, args).first
            let generation = row?["state"]?.int == 1 ? nil : try db.get("records.change")
            return (generation, row)
        }
        if case .blob(let data) = result.1?["state"] { checkpointBytes += data.count }
        return result
    }

    private func index(_ queued: TranscriptFile, limited: Bool, pass: inout Pass) async throws -> TurnResult {
        let path = queued.url.path, unchangedFile = TurnResult(end: .finished)
        if limited {
            if turn?.path != path { turn = FileTurn(path) }
            turn?.resume(clock)
        }
        defer { if limited { turn?.pause(clock) } }
        var s = stat()
        guard lstat(path, &s) == 0 else { if errno == ENOENT || errno == ENOTDIR { return unchangedFile }; throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard s.st_mode & S_IFMT == S_IFREG else { return unchangedFile }
        let file = TranscriptFile(path, s)
        var (generation, row) = try await lookup(file)
        // A held copy may take this run, invalidating the offset we just read.
        if pass.held.advanced[path] != nil || row?["id"]?.string.map(pass.held.ids.contains) == true {
            guard await flush(&pass) else { return TurnResult(end: .cut) }
            (generation, row) = try await lookup(file)
        }
        if row?["state"]?.int == 1 { return unchangedFile }
        let size = row?["size"]?.int
        var found = HistoryStore.Found(row)
        let unchanged = size == file.size && abs((row?["modified"]?.double ?? 0) - file.modified) < 0.001   // drives round times differently
        if file.compressed, unchanged, row?["complete"]?.int == 1, case .blob(let data) = row?["state"],
           (try? JSONDecoder().decode(Checkpoint.self, from: data))?.tail == file.packedID { return unchangedFile }
        // Judging a name is slow, and most chats are the same as last time.
        if expired { return TurnResult(end: .cut) }
        // Even to open a packed chat, all of it is unpacked and checked.
        if most < .max, file.compressed { return TurnResult(end: .cut) }
        if !Clean.canRead(file.url) { return unchangedFile }
        let slot = packed.path == nil || packed.path == path ? packed : nil
        slot?.paced = pace.rest > 0 || limited
        let reader: TranscriptReader
        while true {
            do { reader = try TranscriptReader(file, end: end, pass: slot); break }
            catch is PackedPass.Rest {
                await breathe(limited: limited)
                if expired { try await gap(); return TurnResult(end: .cut) }
                if limited, turn?.isOver(limit, clock) == true { try await gap(); return TurnResult(end: .yielded) }
            } catch is CancellationError where !Task.isCancelled { try await gap(); return TurnResult(end: .cut) }
        }
        var state = Checkpoint()
        var reset = row != nil
        if unchanged || (!file.compressed && file.size > (size ?? 0)), case .blob(let bytes) = row?["state"] {
            let previous = try JSONDecoder().decode(Checkpoint.self, from: bytes)
            // Sync puts a new copy of a grown chat in place, so the bytes are compared and not which file it is.
            if previous.offset <= file.size || file.compressed, (previous.id == row?["id"]?.string || row?["id"]?.string == nil && previous.cleared == true),
               try reader.fingerprint(at: previous.offset) == previous.tail {
                state = previous
                if state.cleared == true { state.kept = nil; state.cleared = nil }
                if state.model == "<synthetic>" { state.model = nil }      // saved by an older version
                reset = false
            }
        }
        if state.offset == 0 { state.gone = try await Cleared.since("chats", file.url.path, files: ["history_files"], db) }
        state.identity = reader.identity
        do { try reader.position(at: state.offset, end: end) }
        catch is CancellationError where !Task.isCancelled { try await gap(); return TurnResult(end: .cut) }
        let initial = state.offset
        if !file.compressed, file.size - initial > most { return TurnResult(end: .cut) }
        var parser = TranscriptParser(state: state, file: file, places: places)
        let line = line, block = block; line.count = 0
        var position = initial
        var complete = false, yielded = false
        var saved = initial
        reading: while !expired {
            let length = file.compressed ? 65536 : min(65536, max(0, file.size - position))
            let filled: Int
            do { filled = length == 0 ? 0 : try reader.read(into: block.p, max: Int(length), end: end) }
            catch is CancellationError { break }
            if filled == 0 {
                if line.count > 0, !parser.state.skipping, autoreleasepool(invoking: { parser.consume(line.data, ended: false) }) {
                    parser.state.offset = position
                }
                // An unfinished JSON value will be read again after the writer appends.
                complete = true
                break
            }
            if limited { turn?.bytes += Int64(filled) }
            tidy(filled); await breathe(limited: limited)
            var start = 0
            while start < filled, !expired {
                let newline = memchr(block.p + start, 10, filled - start).map { UnsafeMutableRawPointer(block.p).distance(to: $0) }
                let stop = newline ?? filled
                let next = stop + (newline == nil ? 0 : 1)
                position += Int64(next - start)
                if line.count + stop - start > LineBuffer.longest {
                    if !parser.state.skipping, !parser.isOutput(line.data) { parser.state.long = (parser.state.long ?? 0) + 1 }
                    parser.state.skipping = true
                    line.count = 0
                }
                if parser.state.skipping {
                    parser.state.offset = position
                    if newline != nil { parser.state.skipping = false }
                } else {
                    line.add(block.p + start, stop - start)
                    if newline != nil {
                        if line.count > 1 << 15 { line.dropPictures() }
                        if line.count > 0 { autoreleasepool { _ = parser.consume(line.data) } }
                        parser.state.offset = position
                        line.count = 0
                    }
                }
                start = next
                if parser.batch.bytes >= 512 * 1024 || parser.batch.messages.count >= 256 {
                    parser.state.tail = try reader.fingerprint(at: parser.state.offset)
                    guard await flush(&pass) else { return TurnResult(end: .cut) }
                    let one = SavedChat(file: file, state: parser.state, batch: parser.batch, reset: reset, complete: false, generation: generation, found: found)
                    let result = try await HistoryStore.save(db, one)
                    saveTransactions += 1; if let now = result.found { found = now }
                    guard result.outcome == .saved else {
                        if packed.path == path { packed.clear() }
                        return stopped(result.outcome, pass)
                    }
                    pass.result.hasSaved = true
                    parser.state.kept = result.kept
                    saved = parser.state.offset
                    reset = false
                    parser.batch = Batch()
                }
                // A skipped line can resume anywhere. Every other line must be whole.
                if limited, line.count == 0, turn?.isOver(limit, clock, buffered: filled - start) == true {
                    yielded = !expired
                    break reading
                }
            }
        }
        let offset = parser.state.offset
        if complete || offset > saved {
            parser.state.tail = try reader.fingerprint(at: offset)
            if complete, saved == initial, pass.limit != .none {
                let one = SavedChat(file: file, state: parser.state, batch: parser.batch, reset: reset, complete: true, generation: generation, found: found)
                pass.held.add(one, advanced: offset > initial)
                if packed.path == path { packed.clear() }
                return TurnResult(end: .finished, bytes: offset - initial)
            }
            guard await flush(&pass) else { return TurnResult(end: .cut) }
            let written = try await HistoryStore.save(db, SavedChat(file: file, state: parser.state,
                batch: parser.batch, reset: reset, complete: complete, generation: generation, found: found))
            saveTransactions += 1
            guard written.outcome == .saved else {
                if packed.path == path { packed.clear() }
                return stopped(written.outcome, pass)
            }
            pass.result.hasSaved = true
        }
        if file.compressed {
            if !complete { try await gap() }
            else if packed.path == path { packed.clear() }
        }
        return TurnResult(end: complete ? .finished : yielded ? .yielded : .cut, changed: parser.state.id != nil && offset > initial, bytes: offset - initial)
    }
}

/// Memory that is asked for once and used again for every line.
final class LineBuffer {
    static let longest = 5 << 20           // a longer line is passed over
    let p: UnsafeMutablePointer<UInt8>; var count = 0
    /// How much of it was ever written to. Only that takes memory.
    private(set) var most = 0
    init(_ size: Int) { p = .allocate(capacity: size) }
    deinit { p.deallocate() }
    func add(_ from: UnsafePointer<UInt8>, _ n: Int) { memcpy(p + count, from, n); count += n; most = max(most, count) }
    /// The same bytes, not a copy: only good until the buffer is used again.
    var data: Data { Data(bytesNoCopy: p, count: count, deallocator: .none) }

    /// Pictures sit in a chat as one unbroken run of letters and digits, often megabytes long. They hold no words, and
    /// reading them as JSON would copy each one several times, so any run over 4 KB is cut to its first 16 bytes, in place.
    func dropPictures() {
        func letter(_ c: UInt8) -> Bool { switch c { case 48...57, 65...90, 97...122, 43, 47, 61, 45, 95: true; default: false } }
        /// Where a run ends that goes on at `i`. A plain loop: 32 letters at a time was measured at 20 times slower.
        func end(_ i: Int) -> Int { var j = i; while j < count, letter(p[j]) { j += 1 }; return j }
        // A run that long holds one byte in every 4,096, so the rest of the line is not looked at.
        var to = 0, from = 0, i = 4096
        while i < count {
            guard letter(p[i]) else { i += 4096; continue }
            var start = i; while start > from, letter(p[start - 1]) { start -= 1 }
            let stop = end(i + 1); if stop == count { break }             // only what follows closes a run
            if stop - start > 4096 { let n = start + 16 - from; if to != from { memmove(p + to, p + from, n) }; to += n; from = stop }
            i = stop + 4096
        }
        if to != from { memmove(p + to, p + from, count - from) }; count = to + count - from
    }
}
