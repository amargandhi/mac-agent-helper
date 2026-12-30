import Foundation
import HelperCore

/// One parser sees the pieces in file order. Keep the exits even when the accounts need a whole read.
struct PastEnds: Sendable {
    let file: TranscriptFile, owners: [ChatOwner], links: [ChatLink], state: UsageState, wantsWhole: Bool
    let run: String?, misses: [UsageMiss]
    let bytes: Int64, totals: [ToolTotal], skipOwners: Bool

    init(_ file: TranscriptFile, codex: Bool, skipOwners: Bool = false, lastTime: Double? = nil, places: UsagePlaces, until end: Double) throws {
        let edge = 256 << 10
        let input = try TranscriptReader(file, end: end)
        var parser = UsageParser(state: UsageState(), path: file.url.path, places: places)
        var read: Int64 = 0, whole = false, found: [UsageMiss] = []
        func check() throws {
            if Task.isCancelled || ProcessInfo.processInfo.systemUptime >= end { throw CancellationError() }
        }
        func piece(_ start: Int, _ length: Int) throws -> Data {
            try check()
            try input.position(at: Int64(start), end: end)
            var data = Data()
            while data.count < length {
                let part = try input.read(maxBytes: length - data.count, end: end)
                guard !part.isEmpty else { throw CocoaError(.fileReadUnknown) }
                data.append(part)
            }
            read += Int64(data.count)
            return data
        }
        /// `at`: where the data stands in the file. The answer is how much of it was finished lines.
        @discardableResult func lines(_ data: Data, at: Int = 0, first: Bool, last: Bool) -> Int {
            var data = data
            let done = data.withUnsafeMutableBytes { raw -> Int in
                guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                var from = 0
                if !first {
                    guard let cut = memchr(p, 10, raw.count) else { return 0 }
                    from = UnsafePointer(p).distance(to: cut.assumingMemoryBound(to: UInt8.self)) + 1
                }
                while let line = parser.next(p, from: from, raw.count) {
                    if let b = UsageBytes.scrub(p + line.start, (line.end ?? raw.count) - line.start),
                       line.end != nil || last && b.isWhole() {
                        // Only the first physical line can supply Codex account evidence.
                        let lateHeader = codex && at + line.start > 0 && parser.state.run == nil
                        parser.line(b)
                        if lateHeader { parser.owners = []; parser.state.who = nil }
                    }
                    guard let stop = line.end else { break }
                    from = stop + 1
                }
                // Lines that did not matter are finished too.
                var end = raw.count
                while end > from, p[end - 1] != 10 { end -= 1 }
                return end
            }
            found += parser.items.values.compactMap(\.miss)
            parser.items = [:]; parser.seen = [:]
            return done
        }
        /// The first reply often ends after the first piece, and only a reply says what the chat ran with.
        func isBare() -> Bool { parser.state.routes?.isEmpty ?? true }
        let most = 4 << 20

        func hasRequests(_ tail: Data) -> Bool {
            guard let cut = tail.firstIndex(of: 10) else { return false }
            let lines = tail.dropFirst(cut + 1)
            let marker = Data(#""api-request""#.utf8)
            guard let hit = lines.range(of: marker) else { return false }
            if lines[hit.upperBound...].contains(10) { return true }
            let start = lines.lastIndex(of: 10).map { $0 + 1 } ?? lines.startIndex
            return lines[start...].withUnsafeBytes { raw in
                UsageBytes(p: raw.bindMemory(to: UInt8.self).baseAddress!, end: raw.count).isWhole()
            }
        }

        if codex || file.compressed && skipOwners {
            // One block may return less than requested. Never seek through a packed file for its tail.
            var data = Data(), at = 0, size = edge, ended = false
            while true {
                let kept = data.count
                data.count = kept + size
                let count = try data.withUnsafeMutableBytes { raw -> Int in
                    var used = kept
                    while used < raw.count {
                        try check()
                        let n = try input.read(into: raw.baseAddress! + used, max: raw.count - used, end: end)
                        if n == 0 { break }
                        used += n
                    }
                    return used
                }
                ended = count < data.count
                data.count = count
                read += Int64(count - kept)
                if !file.compressed, read == file.size { ended = true }
                let done = lines(data, at: at, first: true, last: ended)
                guard !ended, isBare(), read < most else { break }
                data = Data(data.dropFirst(done)); at += done
                size = min(Int(read), most - Int(read))
            }
        } else if file.compressed {
            whole = true
        } else if file.size <= 2 * edge {
            lines(try piece(0, Int(file.size)), first: true, last: true)
        } else {
            let tail = Int(file.size) - edge
            var at = lines(try piece(0, edge), first: true, last: false), reach = edge, size = edge
            let stop = min(most, tail)
            while isBare(), reach < stop {
                // A line that was cut is read once more with what follows it.
                let next = min(reach + size, stop)
                at += lines(try piece(at, next - at), at: at, first: true, last: false)
                reach = next; size *= 2
            }
            let early = parser.owners.count, last = try piece(tail, edge)
            if !skipOwners, hasRequests(last) {
                for start in stride(from: 1 << 20, to: tail, by: 1 << 20) {
                    lines(try piece(start, min(64 << 10, tail - start)), first: false, last: false)
                }
            }
            // A long line may hide the last timestamp before an exit.
            if skipOwners, let lastTime {
                parser.state.latest = nil
                parser.state.lastTime = lastTime
            }
            lines(last, first: false, last: true)
            whole = !skipOwners && (parser.owners.count > 1 || early == 0 && !parser.owners.isEmpty)
        }
        run = parser.state.tool == .claude ? parser.state.tally?.run : parser.state.run
        parser.state.routesFromEnds()
        misses = found
        parser.state.tally = nil
        self.file = file; owners = parser.owners; links = parser.links; state = parser.state; bytes = read
        totals = Array(parser.totals.values); self.skipOwners = skipOwners
        wantsWhole = whole || parser.copied
    }
}

extension UsageStore {
    /// Only catch-up walks old marks. Commit each page of paths with its place in the walk.
    /// A file already waiting for account evidence keeps the ordinary, more thorough read.
    func queueEnds() async throws -> Bool {
        try await change { db in
            let place = try db.get("usage_ends_pass")
            guard place != "done" else { return false }
            let rows = try db.run("""
                SELECT rowid AS n, path, modified,
                  CASE WHEN size>=0 AND json_valid(CAST(mark AS TEXT)) THEN
                    json_type(CAST(mark AS TEXT),'$.state.routes') IS NOT 'array' END needs_routes,
                  CASE WHEN size>=0 AND instr(path,'/subagents/')=0 AND json_valid(CAST(mark AS TEXT))
                    THEN CASE WHEN json_extract(CAST(mark AS TEXT),'$.state.tool')='claude'
                      THEN coalesce(json_extract(CAST(mark AS TEXT),'$.state.tally.run'),
                                    json_extract(CAST(mark AS TEXT),'$.state.chat'),
                                    json_extract(CAST(mark AS TEXT),'$.state.run'),'') END END chat
                FROM usage_file WHERE rowid>? ORDER BY rowid LIMIT 100
                """, [.int(place.flatMap(Int64.init) ?? .min)])
            for row in rows {
                guard let path = row["path"]?.string, let modified = row["modified"] else { continue }
                let file = (path as NSString).lastPathComponent
                guard !UsageRoot.isAudit(file) else { continue }
                if row["needs_routes"]?.int != 1 {
                    guard let name = row["chat"]?.string else { continue }
                    let chat = name.isEmpty ? String(file.dropLast(file.hasSuffix(".zst") ? 10 : 6)) : name
                    guard try db.run("SELECT 1 FROM usage_total WHERE chat=(SELECT id FROM usage_name WHERE text=?) LIMIT 1", [.text(chat)]).isEmpty else { continue }
                }
                let added = try db.run("INSERT OR IGNORE INTO past_end VALUES(?,?) RETURNING path", [.text(path), modified])
                if !added.isEmpty { try db.run("INSERT OR IGNORE INTO past_total VALUES(?)", [.text(path)]) }
            }
            if rows.count == 100, let last = rows.last?["n"]?.int {
                try db.set("usage_ends_pass", String(last))
                return true
            }
            try db.set("usage_ends_pass", "done")
            return false
        }
    }

    func saveEnds(_ batch: [PastEnds], gone: [String], me: String) async throws {
        guard !batch.isEmpty || !gone.isEmpty else { return }
        try await change { db in
            var saved = false
            for path in gone { try db.run("DELETE FROM past_end WHERE path=?", [.text(path)]) }
            for result in batch {
                let path = Database.Value.text(result.file.url.path)
                // A live count may have finished this file while the batch was waiting.
                guard try !db.run("DELETE FROM past_end WHERE path=? RETURNING path", [path]).isEmpty else { continue }
                for t in result.totals { try words.put(t, mac: words.id(me, db), own: true, db) }
                let s = result.state
                // How a chat ran before it was cleared stays gone.
                let cleared = try Cleared.since("chats", result.file.url.path, files: ["usage_file", "history_files"], db)
                if let run = result.run, let spans = s.routes?.filter({ r in cleared.map { r.at > $0 } ?? true }), !spans.isEmpty {
                    try saveRoutes(spans, run: words.id(run, db), local: true, db)
                }
                for miss in result.misses { try words.saveMiss(miss, db) }
                if result.wantsWhole {
                    let added = try db.run("INSERT OR IGNORE INTO run_again VALUES(?,?) RETURNING path", [path, .real(result.file.modified)])
                    // Keep the account exclusion across a restart during a copied chat's full read.
                    if result.skipOwners, !added.isEmpty { try db.run("INSERT INTO past_total VALUES(?)", [path]) }
                    continue
                }
                if !result.skipOwners {
                    saved = true
                    try saveOwners(result.owners, result.links, db, past: true)
                }
                guard case .blob(let data)? = try db.run("SELECT mark FROM usage_file WHERE path=?", [path]).first?["mark"] else { continue }
                var mark = try JSONDecoder().decode(UsageMark.self, from: data)
                let prior = mark.state, finished = mark.offset == result.file.size
                if finished, cleared == nil, mark.state.routes == nil {
                    mark.state.routes = s.routes; mark.state.route = s.route; mark.state.plan = s.plan
                    mark.state.tier = mark.state.tier ?? s.tier
                    mark.state.turnEffort = mark.state.turnEffort ?? s.turnEffort
                    mark.state.tool = mark.state.tool ?? s.tool
                    mark.state.run = mark.state.run ?? s.run
                    mark.state.origin = mark.state.origin ?? s.origin
                    mark.state.version = mark.state.version ?? s.version
                    mark.state.model = mark.state.model ?? s.model
                    mark.state.effort = mark.state.effort ?? s.effort
                }
                if !result.skipOwners, mark.state.who == nil, mark.state.ownersFromStart != true {
                    if finished {
                        mark.state.latest = s.latest ?? mark.state.latest
                        mark.state.who = s.who; mark.state.org = s.org; mark.state.firstWho = s.firstWho
                        mark.state.signIn = s.signIn; mark.state.signInChat = s.signInChat; mark.state.contextSeen = s.contextSeen
                        if let t = s.lastTime { mark.state.lastTime = max(mark.state.lastTime ?? t, t) }
                    }
                    mark.state.ownersFromStart = true
                }
                guard mark.state != prior else { continue }
                try db.run("UPDATE usage_file SET mark=? WHERE path=?", [.blob(try JSONEncoder().encode(mark)), path])
            }
            // A crash after the last batch must still lead to a look at the requests.
            if saved { try db.set("usage_past", "1") }
        }
    }
}
