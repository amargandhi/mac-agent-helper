import Foundation
import HelperCore

typealias WindowRow = [String: Database.Value]

extension HistoryEngine: WindowReading {
    private func prepareWindows() async throws {
        try await prepare()
        try await context.db.atomically { db in
            try db.run("CREATE TABLE IF NOT EXISTS window_stop(chat TEXT, at REAL, resets REAL, kind TEXT, PRIMARY KEY(chat,at,kind)) WITHOUT ROWID")
            try db.run("CREATE INDEX IF NOT EXISTS window_stop_at ON window_stop(at)")
            try db.run("CREATE TABLE IF NOT EXISTS window_file(path TEXT PRIMARY KEY, size INTEGER, modified REAL) WITHOUT ROWID")
            try db.run("CREATE TABLE IF NOT EXISTS window_size(resets REAL PRIMARY KEY, hit REAL, low REAL, high REAL, account TEXT, mark TEXT, made REAL) WITHOUT ROWID")
            try db.run("CREATE TABLE IF NOT EXISTS window_job(kind TEXT, provider TEXT, model TEXT, effort TEXT NOT NULL DEFAULT '', speed TEXT, body TEXT, at REAL, PRIMARY KEY(kind,provider,model,effort,speed)) WITHOUT ROWID")
        }
    }

    /// The chat files whose stops were not read as far as they were counted, the newest first. Every file has a row, so once all of them were looked at only those that changed are.
    func pendingStops() async throws -> [WindowRow] {
        let roots = await countedRoots().filter { $0.folder.isEmpty || $0.folder.hasPrefix("claude:") }.map { $0.url.path + "/" }, looks = await usageCounter().store.joins.windows
        let up = ProcessInfo.processInfo.systemUptime, since = Database.Value.real(Date().timeIntervalSince1970 - 120 * 86400)
        return try await context.db.reading { db in
            // Somebody who puts cleared limits back empties that table.
            let some = try looks.due(roots, up) { try !db.run("SELECT 1 x FROM window_file WHERE path=?", [.text($0)]).isEmpty }
            let rows = try db.run("""
                SELECT u.path,u.size,u.modified,w.size saved FROM \(some == nil ? "" : "json_each(?2) j CROSS JOIN ")usage_file u \(some == nil ? "" : "ON u.path=j.value ")LEFT JOIN window_file w ON w.path=u.path
                WHERE u.path GLOB '*.jsonl' AND u.modified>=?1 AND u.modified IS NOT w.modified ORDER BY u.modified DESC
                """, [since] + (try some.map { [.text(String(decoding: try Wire.encoder().encode($0), as: UTF8.self))] } ?? [])).filter { row in
                    let path = row["path"]!.string!
                    return roots.contains { path.hasPrefix($0) }
                }
            looks.found(rows.map { $0["path"]!.string! }, all: some == nil, up, witness: try db.run("SELECT path FROM window_file LIMIT 1").first?["path"]?.string); return rows
        }
    }

    public func readStops(deadline: TimeInterval) async -> Bool {
        guard deadline.isFinite, deadline > 0, !Task.isCancelled else { return false }
        let end = ProcessInfo.processInfo.systemUptime + deadline
        do {
            try await prepareWindows()
            let files = try await pendingStops()
            let work = Task.detached(priority: rest > 0 ? .background : .medium) { [rest, db = context.db] in
                var pace = Pace(rest: rest, end: end), complete = true, plain = [[Database.Value]]()
                for file in files {
                    guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < end else { complete = false; break }
                    do { if try await !StopLine.read(file, db, &pace, &plain) { complete = false } }
                    catch { complete = false }
                }
                do { try await StopLine.save(&plain, db) } catch { complete = false }
                return complete
            }
            return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        } catch { return false }
    }

    private func localStops(_ now: Date) async throws -> [WindowStop] {
        try await context.db.run("SELECT * FROM window_stop WHERE at BETWEEN ? AND ? ORDER BY at", [.real(now.timeIntervalSince1970 - 120*86400), .real(now.timeIntervalSince1970)]).map {
            .init(chat: $0["chat"]!.string!, at: Date(timeIntervalSince1970: $0["at"]!.double!), resetsAt: Date(timeIntervalSince1970: $0["resets"]!.double!), kind: $0["kind"]!.string!)
        }
    }
    public func stops() async throws -> WindowStopsPage {
        try await prepareWindows()
        return try await .init(stops: localStops(Date()), complete: pendingStops().isEmpty)
    }

    public func windowFacts(others: [String: [WindowStop]], prices: any PriceBook, now: Date) async throws -> WindowFacts {
        try await windowFacts(others: others, prices: prices, now: now, weights: WindowMath.weights)
    }
    func windowFacts(others: [String: [WindowStop]], prices: any PriceBook, now: Date, weights: [Provider: WindowWeights]) async throws -> WindowFacts {
        try await prepareWindows()
        let store = await usageCounter().store, reader = try await store.side.open(store.db)
        let all = try await localStops(now) + others.values.joined().filter { (0...120*86400).contains(now.timeIntervalSince($0.at)) }
        let cuts = Dictionary(grouping: all.filter { $0.kind == "five_hour" || $0.kind == "seven_day" }, by: \.chat)
        let groups = Dictionary(grouping: all.filter { $0.kind == "five_hour" }, by: { floor($0.resetsAt.timeIntervalSince1970) })
        var samples: [WindowSample] = []
        if let w = weights[.claude] {
            for reset in groups.keys.sorted() where reset <= now.timeIntervalSince1970 - 600 {
                let window = StoppedWindow(reset, groups[reset]!, cuts)
                if let sample = try await window.sample(store.db, reader, prices, w, now.timeIntervalSince1970) { samples.append(sample) }
            }
        }
        return try await .init(samples: samples, jobs: WindowJobs.load(store.db, reader, prices, weights, now))
    }
}

/// Which chat files changed since they were last looked at for stops by a limit. In memory only: after a start all of them are looked at once.
final class WindowLooks: @unchecked Sendable {
    /// Whoever saves a file says so before the end of its transaction, and a great one takes minutes. All of them are looked at again now and then, whatever was said.
    static let keeps = 900.0, whole = 43_200.0, most = 20_000
    private let lock = NSLock(); private var changed: [String: Double] = [:], left: [String] = [], roots: [String]?, wholeAt = -Double.infinity, witness: String?
    func saved(_ path: String) {
        guard path.hasSuffix(".jsonl") else { return }; let up = ProcessInfo.processInfo.systemUptime
        lock.withLock { if changed.count >= Self.most { changed = [:]; roots = nil }; changed[path] = up }
    }
    /// The files to look at. nil: all of them, and so again until `found` says that this look came to its end. `isRead`: whether a file still has a row of what was read of it.
    func due(_ roots: [String], _ up: Double, isRead: (String) throws -> Bool) rethrows -> [String]? {
        let (known, one) = lock.withLock { (self.roots == roots && up - wholeAt < Self.whole ? Array(Set(changed.keys).union(left)) : nil, witness) }
        guard let known, try one.map(isRead) ?? true else { lock.withLock { self.roots = roots; wholeAt = -.infinity }; return nil }; return known
    }
    /// These are still to be read. What changed is kept for a while, because its row may not be written yet.
    func found(_ paths: [String], all: Bool, _ up: Double, witness: String?) { lock.withLock { left = paths; self.witness = witness; if all { wholeAt = up }; changed = changed.filter { up - $0.value < Self.keeps } } }
}

private struct StopLine: Decodable {
    struct Limit: Decodable { let resetsAt: Double, rateLimitType: String }
    struct Params: Decodable { let rate_limit_info: Limit? }
    let isApiErrorMessage: Bool, sessionId: String, timestamp: String, quotaLimits: Limit?, apiErrorParams: Params?
    static let flag = Data(#""isApiErrorMessage":true"#.utf8), reset = Data("resetsAt".utf8)

    static func decode(_ line: Data) -> WindowStop? {
        guard line.range(of: flag) != nil, line.range(of: reset) != nil, !JSONDepth.isTooDeep(line, limit: JSONDepth.object),
              let s = try? JSONDecoder().decode(Self.self, from: line), s.isApiErrorMessage, !s.sessionId.isEmpty,
              let limit = s.quotaLimits ?? s.apiErrorParams?.rate_limit_info, !limit.rateLimitType.isEmpty,
              let at = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(s.timestamp) else { return nil }
        return .init(chat: s.sessionId, at: at, resetsAt: Date(timeIntervalSince1970: limit.resetsAt), kind: limit.rateLimitType)
    }

    /// So many chats without a stop are saved together, as a first look goes through thousands of them and each save alone writes whole pages.
    static let together = 64
    static func save(_ plain: inout [[Database.Value]], _ db: Database) async throws {
        guard !plain.isEmpty else { return }
        let rows = plain; plain = []          // also when it fails: they are read again
        try await db.atomically { db in for row in rows { try db.run("INSERT OR REPLACE INTO window_file VALUES(?,?,?)", row) } }
    }

    /// `plain` takes the row of a chat that was read to its end and has nothing else to save.
    static func read(_ file: WindowRow, _ db: Database, _ pace: inout Pace, _ plain: inout [[Database.Value]]) async throws -> Bool {
        let path = file["path"]!.string!, size = file["size"]!.int!, saved = file["saved"]?.int ?? 0
        let url = URL(fileURLWithPath: path)
        guard size >= 0, Clean.canRead(url), Clean.canRead(url.resolvingSymlinksInPath()),
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var position = saved > size ? 0 : saved, pending = Data()
        try handle.seek(toOffset: UInt64(position))
        repeat {
            guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < pace.end else { return false }
            let count = min(1_000_000, size - position), previous = pending.count
            if count > 0 {
                guard let bytes = try handle.read(upToCount: Int(count)), !bytes.isEmpty else { return false }
                pending.append(bytes); position += Int64(bytes.count)
            }
            var stops: [WindowStop] = [], start = pending.startIndex, scan = start + previous, cut = false
            // Hardly any piece has one, and looking at each line is the slow part.
            if pending.range(of: flag) == nil { start = pending[scan...].lastIndex(of: 10).map { $0 + 1 } ?? start }
            else { while let newline = pending[scan...].firstIndex(of: 10) {
                if let s = decode(pending[start..<newline]) { stops.append(s) }
                start = newline + 1; scan = start
                if Task.isCancelled || ProcessInfo.processInfo.systemUptime >= pace.end { cut = true; break }
            } }
            pending.removeSubrange(..<start)
            // A line that says this is short. One of many millions of bytes is not held until its end comes: what is left of it reads as nothing.
            if pending.count > 16_000_000 { pending = Data() }
            // Without its time the file is read on from here. A half line at the end waits until the chat goes on.
            let through = position - Int64(pending.count), whole = !cut && position >= size
            if whole, stops.isEmpty {
                plain.append([.text(path), .int(through), file["modified"]!])
                if plain.count >= together { try await save(&plain, db) }
            } else { try await db.atomically { [stops] db in
                let since = try db.get("records.limits").flatMap(Double.init) ?? 0          // cleared by a person
                if stops.contains(where: { $0.at.timeIntervalSince1970 <= since }) { try db.set("window.gone", "1") }          // read again when it is put back
                for s in stops where s.at.timeIntervalSince1970 > since {
                    try db.run("INSERT OR REPLACE INTO window_stop VALUES(?,?,?,?)", [.text(s.chat), .real(s.at.timeIntervalSince1970), .real(s.resetsAt.timeIntervalSince1970), .text(s.kind)])
                }
                try db.run("INSERT OR REPLACE INTO window_file VALUES(?,?,?)", [.text(path), .int(through), whole ? file["modified"]! : .null])
            } }
            if cut { return false }
            await pace.breathe()
        } while position < size
        return true
    }
}

private func windowWork(_ row: WindowRow, _ prices: any PriceBook, _ provider: Provider, _ w: WindowWeights) -> Double? {
    guard let model = row["name"]?.string, !model.isEmpty else { return nil }
    let at = Date(timeIntervalSince1970: row["at"]!.double!), band = Int(row["band"]!.int!)
    let rates = prices.rates(model: model, provider: provider, at: at, inputTokens: band + 1)
    let kinds = [("new_input", 1.0), ("cache_read", w.read), ("write_5m", w.write), ("write_1h", w.write), ("output", w.output)]
    var total = 0.0
    for (i, (key, weight)) in kinds.enumerated() {
        let n = row[key]!.double!
        if n == 0 { continue }
        guard let rate = rates[i] else { return nil }
        total += n * rate / 1e6 * weight
    }
    let work = total * w.model(model)
    guard row["fast"]?.int == 1 else { return work }
    guard let factor = (prices as? any RateBook)?.rate(.fast, model: model, provider: provider, plan: nil, at: at)?.included, factor > 0 else { return nil }
    return work * factor
}

private struct StoppedWindow {
    let reset: Double, hit: Double, bounds: [String: ClosedRange<Double>]
    init(_ reset: Double, _ stops: [WindowStop], _ cuts: [String: [WindowStop]]) {
        self.reset = reset
        let first = stops.map(\.at).min()!
        hit = first.timeIntervalSince1970
        var ranges: [String: ClosedRange<Double>] = [:]
        for (chat, group) in Dictionary(grouping: stops, by: \.chat) {
            let previous = cuts[chat]?.filter { $0.at < first && floor($0.resetsAt.timeIntervalSince1970) != reset }.map(\.at).max()
            let from = max(reset - 18000, previous?.timeIntervalSince1970 ?? reset - 18000)
            let end = group.map(\.at).max()!.timeIntervalSince1970
            if end >= from { ranges[chat] = from...end }
        }
        bounds = ranges
    }

    func sample(_ db: Database, _ reader: Database, _ prices: any PriceBook, _ weights: WindowWeights, _ now: Double) async throws -> WindowSample? {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let mark = String(decoding: try encoder.encode(bounds), as: UTF8.self) + String(decoding: try encoder.encode(weights), as: UTF8.self) + prices.version + "/" + ((prices as? any RateBook)?.rateMark ?? "")
        let date = Date(timeIntervalSince1970: reset), at = Date(timeIntervalSince1970: hit)
        let offer = (prices as? any RateBook)?.offer(.claude, plan: nil, at: at)?.included ?? 1
        // Another Mac may tell its requests late. Until two days after the reset it is worked out again, once an hour at most.
        if let r = try await db.run("SELECT * FROM window_size WHERE resets=? AND mark=?", [.real(reset), .text(mark)]).first, let made = r["made"]?.double, made >= reset + 172_800 || (0..<3600).contains(now - made) {
            return .init(resetsAt: date, hitAt: at, low: r["low"]!.double!, high: r["high"]!.double!, offer: offer, account: r["account"]?.string)
        }
        let boundary = hit + 90
        let rows = try await reader.run("""
            SELECT r.*,c.text session,m.text name,a.text owner FROM usage_request r INDEXED BY usage_request_at
            JOIN usage_name c ON c.id=r.chat LEFT JOIN usage_name m ON m.id=r.model LEFT JOIN usage_name a ON a.id=r.account
            WHERE r.at BETWEEN ? AND ? AND r.provider=(SELECT id FROM usage_name WHERE text='claude') ORDER BY r.at
            """, [.real(reset - 18000), .real(max(reset, boundary + 900))])
        var low = 0.0, extra = 0.0, accounts = Set<String>(), macs = Set<Int64>()
        let chats = Dictionary(grouping: rows, by: { $0["session"]!.string! })
        for (chat, range) in bounds {
            for r in chats[chat] ?? [] where range.contains(r["at"]!.double!) && r["at"]!.double! <= reset {
                guard let work = windowWork(r, prices, .claude, weights) else { return nil }
                low += work
                if let a = r["owner"]?.string, !a.isEmpty { accounts.insert(a) }
                if let mac = r["mac"]?.int, mac != 0 { macs.insert(mac) }
            }
        }
        for (chat, requests) in chats where bounds[chat] == nil {
            let before = requests.prefix { $0["at"]!.double! <= boundary }
            if let last = before.last, before.count < requests.count, requests[before.count]["at"]!.double! - last["at"]!.double! <= 900 { continue }
            for r in before where r["at"]!.double! <= reset && macs.contains(r["mac"]!.int!) {
                guard let work = windowWork(r, prices, .claude, weights) else { return nil }
                extra += work
            }
        }
        let account = accounts.count == 1 ? accounts.first : nil
        let values: [Database.Value] = [.real(reset), .real(hit), .real(low), .real(low + extra), account.map(Database.Value.text) ?? .null, .text(mark), .real(now)]
        try await db.run("INSERT OR REPLACE INTO window_size VALUES(?,?,?,?,?,?,?)", values)
        return .init(resetsAt: date, hitAt: at, low: low, high: low + extra, offer: offer, account: account)
    }
}

private enum WindowJobs {
    struct Run {
        var models: [String: Double] = [:], seconds = 0.0, fast = 0.0, count = 0, missing = false
        var tokens = JobSize.Tokens(newInput: 0, cacheRead: 0, cacheWrite: 0, output: 0)
        var work: Double { models.values.reduce(0,+) }
    }
    struct Group: Hashable { let kind: String, provider: Provider, model: String, effort: String?, speed: String }

    static func load(_ db: Database, _ reader: Database, _ prices: any PriceBook, _ weights: [Provider: WindowWeights], _ now: Date) async throws -> [JobSize] {
        let t = now.timeIntervalSince1970, book = prices as? any RateBook
        let mark = prices.version + "/" + (book?.rateMark ?? "")
        let saved = try await db.run("SELECT body,at FROM window_job ORDER BY kind,provider,model,effort,speed")
        var stamp = saved.first?["at"]?.double
        if saved.isEmpty { stamp = try await db.get("window.jobs.empty").flatMap(Double.init) }
        if let stamp, t >= stamp && t - stamp < 86400, try await db.get("window.jobs.mark") == mark {
            return try saved.map { try JSONDecoder().decode(JobSize.self, from: Data($0["body"]!.string!.utf8)) }
        }
        let since = now.addingTimeInterval(-45 * 86400)
        let changes = prices.changes(from: since, to: now) + (book?.rateChanges(from: since, to: now) ?? [])
        let steps = Set(changes).sorted(by: >).map { "WHEN at>=\($0.timeIntervalSince1970) THEN \($0.timeIntervalSince1970)" }
        let period = steps.isEmpty ? "0.0" : "CASE \(steps.joined(separator: " ")) ELSE 0 END"
        let rows = try await reader.run("""
            WITH jobs AS (
              SELECT kind,CASE WHEN kind='chat' THEN chat ELSE run END id,provider,model,fast,at,band,\(period) period,
                     new_input,cache_read,write_5m,write_1h,output,thinking
              FROM usage_request INDEXED BY usage_request_at CROSS JOIN (SELECT 'chat' kind UNION ALL SELECT 'agent')
              WHERE at BETWEEN ? AND ? AND chat<>0 AND (kind='chat' OR (run<>chat AND run<>0))
            ), gaps AS (
              SELECT *,min(300,at-lag(at) OVER (PARTITION BY kind,provider,id ORDER BY at)) gap FROM jobs
            ), totals AS (
              SELECT kind,provider,id,model,fast,band,min(at) at,count(*) n,sum(gap) seconds,\(UsageStore.sums)
              FROM gaps GROUP BY kind,provider,id,model,fast,band,period
            )
            SELECT t.*,p.text tool,m.text name,\(UsageStore.groupedEffort) effort FROM totals t JOIN usage_name p ON p.id=t.provider
              LEFT JOIN usage_name m ON m.id=t.model LEFT JOIN usage_run u ON u.run=t.id ORDER BY t.kind,t.provider,t.id
            """, [.real(since.timeIntervalSince1970), .real(t)])
        var groups: [Group: [Run]] = [:], run = Run()
        for (i,r) in rows.enumerated() {
            guard let p = Provider(rawValue: r["tool"]!.string!), let w = weights[p] else { continue }
            let kind = r["kind"]!.string!
            run.count += Int(r["n"]!.int!); run.seconds += r["seconds"]?.double ?? 0
            if let value = windowWork(r, prices, p, w) {
                let name = r["name"]!.string!
                run.models[ClaudeModel.resolve(name)?.name ?? name, default: 0] += value
                if r["fast"]?.int == 1 { run.fast += value }
                run.tokens.newInput += r["new_input"]!.double!; run.tokens.cacheRead += r["cache_read"]!.double!
                run.tokens.cacheWrite += r["write_5m"]!.double! + r["write_1h"]!.double!; run.tokens.output += r["output"]!.double!
            } else { run.missing = true }
            if i + 1 < rows.count {
                let next = rows[i+1]
                if next["kind"]?.string == kind && next["tool"]?.string == p.rawValue && next["id"]?.int == r["id"]?.int { continue }
            }
            defer { run = Run() }
            guard run.count >= 3, !run.missing, let model = run.models.keys.sorted().max(by: { run.models[$0]! < run.models[$1]! }) else { continue }
            let speed = run.fast > run.work / 2 ? "fast" : "standard"
            groups[Group(kind: kind, provider: p, model: model, effort: r["effort"]?.string, speed: speed), default: []].append(run)
        }
        var jobs: [JobSize] = []
        for (g,runs) in groups where runs.count >= 20 {
            let a = runs.map(\.work).sorted(), mean = a.reduce(0,+) / Double(a.count)
            let spread = sqrt(a.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(a.count))
            let long = runs.filter { $0.seconds >= 600 }
            let hour = long.count < 15 ? nil : long.map(\.work).reduce(0,+) * 3600 / long.map(\.seconds).reduce(0,+)
            let all = a.reduce(0,+), others = all > 0 ? max(0, 1 - runs.reduce(0) { $0 + ($1.models[g.model] ?? 0) } / all) : nil
            func average(_ key: KeyPath<JobSize.Tokens, Double>) -> Double { runs.reduce(0) { $0 + $1.tokens[keyPath: key] } / Double(runs.count) }
            let tokens = JobSize.Tokens(newInput: average(\.newInput), cacheRead: average(\.cacheRead), cacheWrite: average(\.cacheWrite), output: average(\.output))
            jobs.append(.init(kind: g.kind, provider: g.provider, model: g.model, effort: g.effort, speed: g.speed, count: a.count, tokens: tokens, mean: mean,
                              low: WindowMath.percentile(a, 0.1), middle: WindowMath.percentile(a, 0.5), high: WindowMath.percentile(a, 0.9), spread: spread, hour: hour, otherModels: others))
        }
        jobs.sort { ($0.kind,$0.provider.rawValue,$0.model,$0.effort ?? "",$0.speed) < ($1.kind,$1.provider.rawValue,$1.model,$1.effort ?? "",$1.speed) }
        try await db.atomically { [jobs] db in
            try db.run("DELETE FROM window_job"); try db.set("window.jobs.mark", mark)
            if jobs.isEmpty { try db.set("window.jobs.empty", String(t)) }
            for job in jobs {
                let body = String(decoding: try JSONEncoder().encode(job), as: UTF8.self)
                try db.run("INSERT INTO window_job VALUES(?,?,?,?,?,?,?)", [.text(job.kind), .text(job.provider.rawValue), .text(job.model), .text(job.effort ?? ""), .text(job.speed), .text(body), .real(t)])
            }
        }
        return jobs
    }
}
