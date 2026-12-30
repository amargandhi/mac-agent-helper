import Darwin
import Foundation
import HelperCore
import SQLite3

/// Counts even a conversation whose text has gone. Only the regular conversation files,
/// never the profile itself. The write-ahead log can change before the database does.
enum GravityUsage {
    /// A database of one conversation. The folder may hold others.
    static func isChat(_ name: String) -> Bool { name.hasSuffix(".db") && UUID(uuidString: String(name.dropLast(3))) != nil }

    // T3 Code's numeric fallback for unnamed calls. A name in the database takes priority.
    private static let names: [UInt64: String] = [
        246:"gemini-2.5-pro", 312:"gemini-2.5-flash", 313:"gemini-2.5-flash-thinking", 329:"gemini-2.5-flash-thinking",
        330:"gemini-2.5-flash-lite", 281:"claude-sonnet-4", 282:"claude-sonnet-4", 290:"claude-opus-4", 291:"claude-opus-4",
        333:"claude-sonnet-4-5", 334:"claude-sonnet-4-5", 340:"claude-haiku-4-5", 341:"claude-haiku-4-5",
        342:"gpt-oss-120b-medium", 1026:"claude-opus-4-6", 1035:"claude-sonnet-4-6", 1016:"gemini-3.1-pro",
        1036:"gemini-3.1-pro", 1037:"gemini-3.1-pro", 1018:"gemini-3-flash-preview", 1084:"gemini-3-flash-preview",
        1047:"gemini-3-flash-preview", 1020:"gemini-3.5-flash-medium", 1021:"gemini-3.1-flash-image",
        1050:"gemini-3.1-flash-lite", 1071:"gemini-3.6-flash-high", 1072:"gemini-3.6-flash-medium",
        1073:"gemini-3.6-flash-low", 1132:"gemini-3.5-flash-high", 1133:"gemini-3.5-flash-high",
        1187:"gemini-3.5-flash-extra-low", 1196:"gemini-3.6-flash", 1266:"gemini-3.6-flash", 1298:"gemini-3.7-flash-high",
        1299:"gemini-3.7-flash-medium", 1300:"gemini-3.7-flash-low", 1301:"gemini-3.7-flash-tiered",
        1318:"gemini-3.8-flash-high", 1319:"gemini-3.8-flash-medium", 1320:"gemini-3.8-flash-low",
        1322:"gemini-3.8-flash-tiered", 1402:"claude-opus-5-5", 1417:"gemini-4-argon", 1418:"gemini-4-argon",
        1419:"gemini-4-argon", 1427:"gemini-4-carbon", 1437:"gemini-4-carbon", 1525:"gemini-4-hydrogen",
        1526:"gemini-4-hydrogen", 1527:"gemini-4-hydrogen", 1532:"gemini-4-neon", 1533:"gemini-4-neon",
        1537:"gemini-pro-orchestrator-neon", 1667:"gemini-pro-orchestrator", 1669:"gemini-4-hydrogen-orchestrator",
        1681:"gemini-pro-orchestrator-argon"
    ]

    private struct Call {
        var step: Int?, generation: Int?, attempt: Int, model: String?, at: Double?
        var tokens = UsageTokens(), ids: [Int64] = [], fast = false
    }

    /// Field numbers from T3 Code's antigravityUsageReader. No pointers outlive the SQLite row.
    private static func calls(_ bytes: ProtoBytes, index: Int, step: Bool) -> [Call] {
        var number: UInt64 = 0, id: String?, label: String?, at: Double?, start: Double?
        var main: ProtoBytes?, retries: [ProtoBytes] = [], steps: [Int] = []
        func model(_ f: Int, _ n: UInt64, _ v: ProtoBytes?) {
            switch (step, f) {
            case (true, 1), (false, 3): number = n
            case (true, 12), (false, 19): id = v?.text(128)
            case (true, 8), (false, 21): label = v?.text(80)
            default: break
            }
        }
        func data(_ f: Int, _ n: UInt64, _ v: ProtoBytes?) {
            switch (step, f) {
            case (true, 24): v?.each(model)
            case (true, 1): start = time(v)
            case (true, 8): at = time(v)
            case (false, 9): v?.each { g, _, t in if g == 4 { at = time(t) } }
            case (true, 9), (false, 4): main = v
            case (true, 28), (false, 17): v?.each { g, _, u in if g == 2, let u { retries.append(u) } }
            default: if !step { model(f, n, v) }
            }
        }
        if step { bytes.each(data) }
        else { bytes.each { f, n, v in
            if f == 1 { v?.each(data) }
            if f == 2 { steps += v?.numbers(most: 1000) ?? [Int(clamping: n)] }
        } }
        let display = id?.contains(" ") == true
        let resolved = (id ?? label).flatMap(ClaudeModel.resolve)
        let name = resolved?.name ?? GravityChat.name(id: display ? nil : id, label: display ? id : label)
        var out: [Call] = []
        func take(_ u: ProtoBytes, _ attempt: Int) {
            var c = Call(step: step ? index : steps.first, generation: step ? nil : index, attempt: attempt, model: name, at: at ?? start)
            c.fast = resolved?.fast == true
            var plain = 0, bad = false, used = number
            u.each { f, n, v in
                if let v {
                    if [7, 11, 12].contains(f), let value = v.text(256) { c.ids.append(UsageItem.key("gravity|\(f)|\(value)")) }
                    return
                }
                guard n < 1_000_000_000_000 else { bad = true; return }
                switch f {
                case 1: used = n; if n != number && (number != 0 || attempt > 0) { c.model = nil; c.fast = false }
                case 2: c.tokens.newInput = Int(n)
                case 3: c.tokens.output = Int(n)
                case 4: c.tokens.cacheWrite5m = Int(n) // duration unspecified
                case 5: c.tokens.cacheRead = Int(n)
                case 9: c.tokens.thinking = Int(n)
                case 10: plain = Int(n)
                default: break
                }
            }
            if c.model == nil || c.model?.hasPrefix("model_") == true { c.model = names[used] }
            c.tokens.output = max(c.tokens.output, plain + c.tokens.thinking)
            if !bad, c.tokens.total > 0, c.tokens.output < 1_000_000_000_000 { out.append(c) }
        }
        if let main { take(main, 0) }
        for (i, u) in retries.enumerated() { take(u, i + 1) }
        return out
    }
    private static func time(_ t: ProtoBytes?) -> Double? {
        var seconds = 0.0, fraction = 0.0
        t?.each { f, n, _ in
            if f == 1, n < 253_402_300_800 { seconds = Double(n) }
            if f == 2, n < 1_000_000_000 { fraction = Double(n) / 1e9 }
        }
        return seconds > 0 ? seconds + fraction : nil
    }

    struct Link: Sendable { var ids: [Int64], linked: Bool }
    struct Cursor: Codable, Sendable {
        var steps: Int64 = -1, generations: Int64 = -1, phase = 0
        var size: Int64 = 0, modified = 0.0, missing = 0
        /// The first generation that did not say its step yet, .max when all did. nil: an older version did not note it.
        var open: Int64?
    }
    struct Page: Sendable {
        var cursor: Cursor, items: [UsageItem] = [], bytes: Int64 = 0, rows = 0
        var finished: Bool { cursor.phase == 2 }
    }
    static let batch = 128
    static func read(_ file: TranscriptFile, _ places: UsagePlaces, after: Double?, previous: Cursor?, until end: Double) throws -> Page {
        let path = file.url.path, run = file.url.deletingPathExtension().lastPathComponent
        guard UUID(uuidString: run) != nil, Clean.canRead(file.url), Clean.canRead(file.url.resolvingSymlinksInPath()) else { throw CocoaError(.fileReadNoPermission) }
        var s = stat()
        for suffix in ["", "-wal", "-shm", "-journal"] where lstat(path + suffix, &s) == 0 {
            guard s.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadNoPermission) }
        }
        guard let p = AntigravityChats.open(path) else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(p) }
        guard sqlite3_exec(p, "BEGIN", nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        sqlite3_busy_timeout(p, 30)
        sqlite3_limit(p, SQLITE_LIMIT_LENGTH, 16 << 20)
        // An older schema may need a sort before SQLite returns even one row.
        let deadline = UnsafeMutablePointer<Double>.allocate(capacity: 1)
        deadline.initialize(to: end)
        sqlite3_progress_handler(p, 2000, { pointer in
            guard let pointer else { return 1 }
            return ProcessInfo.processInfo.systemUptime >= pointer.assumingMemoryBound(to: Double.self).pointee ? 1 : 0
        }, deadline)
        defer { sqlite3_progress_handler(p, 0, nil, nil); deadline.deinitialize(count: 1); deadline.deallocate() }
        var page = Page(cursor: previous ?? Cursor())
        func rows(_ sql: String, _ take: (Int64, ProtoBytes?) -> Void) throws -> Bool {
            var q: OpaquePointer?
            guard sqlite3_prepare_v2(p, sql, -1, &q, nil) == SQLITE_OK else { throw CocoaError(.fileReadCorruptFile) }
            defer { sqlite3_finalize(q) }
            while true {
                if ProcessInfo.processInfo.systemUptime >= end { return false }
                let status = sqlite3_step(q)
                if status == SQLITE_DONE { return true }
                if status == SQLITE_INTERRUPT { return false }
                guard status == SQLITE_ROW else { throw CocoaError(.fileReadUnknown) }
                try Task.checkCancellation()
                let length = Int(sqlite3_column_bytes(q, 1))
                let bytes = sqlite3_column_blob(q, 1).map { ProtoBytes($0.assumingMemoryBound(to: UInt8.self), length) }
                take(sqlite3_column_int64(q, 0), bytes)
                page.bytes += Int64(length)
                if page.rows >= batch || page.bytes >= 4 << 20 && page.rows > 0 { return false }
            }
        }
        func has(_ table: String, _ column: String) -> Bool {
            sqlite3_table_column_metadata(p, "main", table, column, nil, nil, nil, nil, nil) == SQLITE_OK
        }
        var folder: String?, parent: String?, began: Double?
        if has("trajectory_metadata_blob", "data") {
            _ = try rows("SELECT 0,data FROM trajectory_metadata_blob LIMIT 1") { _, b in
                guard let b else { return }
                folder = AntigravityChats.folder(in: b)
                b.each { f, _, v in
                    if f == 2 { began = time(v) }
                    if f == 5 { parent = Clean.id(v?.text(160)) }
                }
            }
        }
        let place = folder.flatMap { Clean.allowed($0) ? places.look($0) : nil }
        let brain = file.url.deletingLastPathComponent().deletingLastPathComponent().appending(path: "brain")
        var chat = run, next = parent, seen: Set<String> = [run]
        while let id = next, seen.count < 10, seen.insert(id).inserted {
            chat = id; next = places.gravity.chat(brain.appending(path: "\(id)/.system_generated/logs/transcript.jsonl").path)?.parent
        }
        let tables = [("steps", "metadata"), ("gen_metadata", "data")]
        let available = tables.map { has($0.0, $0.1) && has($0.0, "idx") }
        guard available.contains(true) else { throw CocoaError(.fileReadCorruptFile) }
        guard (0...2).contains(page.cursor.phase), page.cursor.steps >= -1, page.cursor.generations >= -1,
              page.cursor.missing >= 0, page.cursor.missing < Int.max - 1_000_000 else { throw CocoaError(.fileReadCorruptFile) }
        if previous == nil || page.finished {
            var next = Cursor(size: file.size, modified: file.modified, open: .max)
            // On append replay the tail too. A generation can acquire its step
            // link just before the next row arrives. Rewrites need a fresh pass.
            // A generation without a step can get one at any time, so those are read again too.
            if let previous, previous.missing == 0, let open = previous.open {
                var last: [Int64] = [-1, -1]
                for i in tables.indices where available[i] {
                    let complete = try rows("SELECT coalesce(max(idx),-1),NULL FROM \(tables[i].0)") { n, _ in last[i] = n }
                    if !complete { throw CancellationError() }
                }
                if last[0] >= previous.steps, last[1] >= previous.generations,
                   last[0] > previous.steps || last[1] > previous.generations {
                    next.steps = max(-1, previous.steps - 1)
                    next.generations = max(-1, min(previous.generations, open) - 1)
                }
            }
            page.cursor = next
        }
        while !page.finished {
            let i = page.cursor.phase
            guard available[i] else { page.cursor.phase += 1; continue }
            let (table, column) = tables[i], step = i == 0
            let last = step ? page.cursor.steps : page.cursor.generations
            let sql = "SELECT idx,\(column) FROM \(table) WHERE idx>\(last) ORDER BY idx LIMIT \(batch)"
            let complete = try rows(sql) { idx, blob in
                page.rows += 1
                if step { page.cursor.steps = idx } else { page.cursor.generations = idx }
                guard let blob else { return }
                for c in calls(blob, index: Int(idx), step: step) {
                    guard let at = c.at ?? began else { page.cursor.missing += 1; continue }
                    guard at > (after ?? 0) else { continue }
                    if !step, c.step == nil { page.cursor.open = page.cursor.open.map { min($0, idx) } }       // nil stays nil: an older version began this reading
                    let suffix = c.attempt == 0 ? "" : "|retry|\(c.attempt)"
                    func key(_ slot: String) -> Int64 { UsageItem.key("antigravity|\(run)|\(slot)" + suffix) }
                    let provisional = key("generation-\(idx)")
                    let k = c.step.map { key(String($0)) } ?? provisional
                    var ids = c.ids.map { UsageItem.key("response|\(run)|\($0)") }
                    if !step { ids.append(provisional) }
                    let model = places.claudeModel(c.model)
                    var item = UsageItem(key: k, at: at, provider: .antigravity, model: model.name, project: place?.project, chat: chat, run: run, fast: c.fast || model.fast, ran: place?.ran ?? 1, told: model.name != nil, grade: c.at == nil ? 1 : 2, folderName: place?.folder, tokens: c.tokens)
                    item.gravity = Link(ids: ids, linked: c.step != nil)
                    page.items.append(item)
                }
            }
            if !complete { break }
            page.cursor.phase += 1
        }
        return page
    }
}

extension UsageStore.Words {
    /// A generation number is provisional. Prefer a known step and keep the
    /// redirect so an older copy cannot put the generation back into the sum.
    func gravityKey(_ item: UsageItem, _ db: isolated Database) throws -> Int64 {
        guard item.provider == .antigravity else { return item.key }
        guard let link = item.gravity else {
            return try db.run("SELECT key FROM usage_gravity_key WHERE alias=?", [.int(item.key)]).first?["key"]?.int ?? item.key
        }
        let aliases = Set(link.ids + [item.key])
        var old = Set<Int64>(), step: Int64?
        for id in aliases {
            if let row = try db.run("SELECT key,linked FROM usage_gravity_key WHERE alias=?", [.int(id)]).first,
               let key = row["key"]?.int {
                old.insert(key)
                if row["linked"]?.int == 1 { step = min(step ?? key, key) }
            } else if try !db.run("SELECT 1 FROM usage_request WHERE key=?", [.int(id)]).isEmpty {
                // Another Mac sent it under this name, and never says which names belong together.
                old.insert(id)
            }
        }
        let key = step ?? (link.linked ? item.key : old.min() ?? item.key)
        let linked: Int64 = step != nil || link.linked ? 1 : 0
        // A transcript may have supplied this step before any database was read.
        old.insert(item.key)
        for source in old where source != key {
            let args: [Database.Value] = [.int(key), .int(source)]
            try db.run("UPDATE usage_gravity_key SET key=?1,linked=?3 WHERE key=?2", args + [.int(linked)])
            guard let r = try db.run("SELECT r.*,p.seen,p.bits FROM usage_request r LEFT JOIN usage_proof p ON p.key=r.key WHERE r.key=?", [.int(source)]).first else { continue }
            let request = SavedRequest(r)
            if try !db.run("SELECT 1 FROM usage_copy WHERE key=? AND rev>0", [.int(source)]).isEmpty { try withdraw(source, db) }
            for copy in try db.run("SELECT * FROM usage_copy WHERE key=?", [.int(source)]) {
                guard let mac = copy["mac"]?.int else { continue }
                try put(request, key: key, ran: Int(copy["ran"]?.int ?? 0), ownSignIn: false, mac: mac,
                        own: (copy["rev"]?.int ?? 0) > 0, folder: copy["folder"]?.int ?? 0, account: copy["account"]?.int ?? 0, db)
            }
            try db.run("DELETE FROM usage_copy WHERE key=?", [.int(source)])
            try retire(source, db)
        }
        for id in aliases {
            try db.run("""
                INSERT INTO usage_gravity_key VALUES(?,?,?) ON CONFLICT(alias) DO UPDATE SET key=excluded.key,linked=excluded.linked
                WHERE key<>excluded.key OR linked<>excluded.linked
                """, [.int(id), .int(key), .int(linked)])
        }
        return key
    }
}
