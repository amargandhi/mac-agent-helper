import Foundation
import HelperCore
@testable import HistoryKit

/// Joining as it was before a chat at work was left alone and its requests were read in one go: the judge of the new way, and its cost beside it.
/// Taken over as it was, but for the names of the functions.
extension UsageStore {
    /// One pass of the old way over everything that changed. Readings are asked for like there.
    func oldPass(_ readings: RunReadings?, me: String, now: Double) async throws -> Int {
        let runs = try await dirtyRuns(-1)
        for item in runs {
            let (id, seen, found) = try await db.reading { db -> (Int64, Int64, RunNote?) in
                let mac = try db.run("SELECT id FROM usage_name WHERE text=?", [.text(me)]).first?["id"]?.int ?? -1
                return (mac, try db.run("SELECT n FROM run_dirty WHERE run=?", [.int(item.run)]).first?["n"]?.int ?? 0, try oldNote(item.run, me: mac, db))
            }
            var note = found, late: Double?
            if note != nil, let readings, let s = try await oldSpent(item.run, me: me) {
                let from = Date(timeIntervalSince1970: s.from), to = Date(timeIntervalSince1970: s.to); var limits: [RunLimit] = []
                for a in s.accounts.prefix(4) { limits += await readings.limitsAround(account: a, from: from, to: to) }
                let load = await readings.macDuring(from: from, to: to); if !limits.isEmpty { note!.limits = limits }
                if let load, load.covered ?? 0 >= note!.load?.covered ?? 0 { note!.load = load == RunMac() ? nil : load }
                if now - s.to < 1260 { late = s.to + 1260 }
            }
            let last = note, due = late
            try await change { db in
                if let due { try later(item.run, due, db) }
                try oldJoin(item.run, seen: seen, note: last, asked: [], me: id, db); try noteStops(item.run, mac: id, now: now, db)
            }
        }
        return runs.count
    }
    private func oldText(_ id: Int64, _ db: isolated Database) throws -> String? { id == 0 ? nil : try db.run("SELECT text FROM usage_name WHERE id=?", [.int(id)]).first?["text"]?.string }
    private func oldRead(_ r: [String: Database.Value]?) -> RunNote? { r?["body"]?.string.flatMap { try? Wire.decoder().decode(RunNote.self, from: Data($0.utf8)) } }
    func oldNote(_ run: Int64, me: Int64, _ db: isolated Database) throws -> RunNote? {
        guard let id = try oldText(run, db) else { return nil }
        let r = try db.run("""
            SELECT h.tool,h.project,h.started,h.last_seen,h.ended,u.version,u.asked,u.effort,u.origin,c.outcome,t.body tally,w.parent above,(SELECT s.account FROM usage_session s WHERE s.session=coalesce((SELECT c.text FROM usage_request q JOIN usage_name c ON c.id=q.chat WHERE q.run=?2 LIMIT 1),?1) ORDER BY s.at DESC LIMIT 1) said,
              (SELECT count(*) FROM history_messages m WHERE m.run=?1 AND m.kind='prompt') turns,(SELECT count(*) FROM history_messages m WHERE m.run=?1 AND m.kind='prompt' AND m.author='owner') mine,
              (SELECT count(*) FROM history_messages m WHERE m.run=?1 AND m.kind='prompt' AND m.author NOT IN ('owner','agent')) unsure
            FROM (SELECT 1) LEFT JOIN history_runs h ON h.id=?1 LEFT JOIN usage_run u ON u.run=?2 LEFT JOIN history_claims c ON c.run=?1 LEFT JOIN run_tally t ON t.run=?2 LEFT JOIN run_title w ON w.run=?1
            """, [.text(id), .int(run)]).first ?? [:]
        // SQLite gives the bare columns from the row that has the lowest time.
        let q = try db.run("SELECT r.chat,r.provider,min(r.at) at,(SELECT max(c.ran) FROM usage_request x JOIN usage_copy c ON c.key=x.key AND c.mac=?2 AND c.rev>0 WHERE x.run=?1) ran FROM usage_request r JOIN usage_copy c ON c.key=r.key AND c.mac=?2 AND c.rev>0 WHERE r.run=?1 AND \(try RunTables.visible("r.", db))", [.int(run), .int(me)]).first
        let counted = q?["at"]?.double != nil
        guard let p = try (counted ? oldText(q?["provider"]?.int ?? 0, db) : r["tool"]?.string).flatMap(Provider.init(rawValue:)) else { return nil }
        var n = RunNote(run: id, provider: p); let chat = try oldText(q?["chat"]?.int ?? 0, db) ?? id
        n.chat = chat == id ? nil : chat; n.parent = r["above"]?.string ?? n.chat; if counted { n.ran = Int(q?["ran"]?.int ?? 0) }
        if try !db.run("SELECT 1 x FROM run_route_local WHERE run=? LIMIT 1", [.int(run)]).isEmpty { n.routes = try routes(run, db) }
        if p == .claude {
            let misses = try db.run("""
                SELECT m.* FROM usage_request r JOIN usage_miss m ON m.key=r.key WHERE r.run=? ORDER BY r.at DESC,r.key DESC LIMIT ?
                """, [.int(run), .int(Int64(UsageMiss.most))]).compactMap { r -> UsageMiss? in
                guard let key = r["key"]?.int, let reason = r["reason"]?.string else { return nil }
                return UsageMiss(key: key, reason: reason, tokens: r["tokens"]?.int.map(Int.init))
            }
            if !misses.isEmpty { n.misses = misses }
        }
        n.word = r["origin"]?.string; n.version = r["version"]?.string; n.asked = r["asked"]?.string; n.effort = r["effort"]?.string; n.project = r["project"]?.string
        n.started = r["started"]?.double; n.last = r["last_seen"]?.double; n.ended = r["ended"]?.double
        if r["tool"]?.string != nil { let turns = r["turns"]?.int ?? 0; if turns > 0 { n.turns = Int(turns); n.prompts = r["unsure"]?.int == 0 ? r["mine"]?.int.map(Int.init) : nil } }
        if let t = r["tally"]?.string.flatMap({ try? Wire.decoder().decode(RunTally.Outcome.self, from: Data($0.utf8)) }) { n.stop = t.stop; n.stopAt = t.stopAt; n.tools = t.tools }
        // A session that said which account it uses proves it. Otherwise it is the account its folder was signed in to.
        if let said = r["said"]?.string { n.proof = try db.run("SELECT 1 x FROM usage_request q JOIN usage_name a ON a.id=q.account WHERE q.run=? AND a.text=? LIMIT 1", [.int(run), .text(said)]).isEmpty ? .folder : .session }
        if p == .claude || p == .codex, counted {
            var about = About(); let told = try about.told(chat, p.rawValue, db)
            if !told.lines.isEmpty || !told.records.isEmpty || told.creator != nil {
                let signed = try p == .codex && !db.run("SELECT 1 FROM sqlite_master WHERE name='usage_signin'").isEmpty
                let folder = signed ? "EXISTS(SELECT 1 FROM usage_signin s WHERE s.folder<>'\(UsageRoot.coworkFolder)' AND s.folder=f.text AND s.since<=q.at AND (s.until IS NULL OR s.until>=q.at))" : "0"
                var line = false, record = false, org = false, other = false
                for row in try db.run("""
                    SELECT q.at,a.text account,m.text mine,\(folder) signed,
                      (SELECT max(at) FROM usage_session WHERE session=? AND at<=q.at+5) hook
                    FROM usage_request q JOIN usage_name a ON a.id=q.account
                    LEFT JOIN usage_copy c ON c.key=q.key AND c.mac=? AND c.rev>0
                    LEFT JOIN usage_name f ON f.id=c.folder LEFT JOIN usage_name m ON m.id=c.account
                    WHERE q.run=? AND (q.account<>0 OR c.account<>0)
                    """, [.text(chat), .int(me), .int(run)]) {
                    guard let at = row["at"]?.double else { continue }
                    // Proof still concerns the settled account. The source describes only this Mac's own evidence.
                    let creator = row["mine"]?.string != nil && row["signed"]?.int == 0 ? told.creator : nil
                    if let account = row["account"]?.string, !account.isEmpty,
                       (told.line(at) ?? told.record(at)) == account || creator == account { n.proof = .session }
                    guard let mine = row["mine"]?.string, !mine.isEmpty else { continue }
                    let hook = row["hook"]?.double
                    if told.line(at, hook: hook) == mine { line = true }
                    else if hook != nil { other = true }
                    else if told.record(at) == mine {
                        record = true
                        if told.lines.contains(where: { $0.at <= at && $0.who.isEmpty && $0.org == told.records.first?.org }) { org = true }
                    } else if creator == mine { line = true }
                    else { other = true }
                }
                if !other {
                    if record { n.accountFrom = line ? "mixed" : org ? "app-record+org" : "app-record" }
                    else if line { n.accountFrom = "chat" }
                }
            }
        }
        // Kept until there is a new reading: limits and the Mac's state are filled in by whoever has them.
        if let old = try oldRead(db.run("SELECT body FROM run_note WHERE run=? AND mac=?", [.int(run), .int(me)]).first) { n.limits = old.limits; n.load = old.load }
        if words.savesChats ?? false { n.saved = try !db.run("SELECT 1 x FROM history_runs h JOIN copies_seen s ON s.path=h.path JOIN copies_version v ON v.id=s.version WHERE h.id=? AND \("v.waiting=0 AND v.damaged=0 AND v.checked IS NOT NULL") LIMIT 1", [.text(id)]).isEmpty }
        // One word only. A report's own words stay on this Mac.
        n.claim = r["outcome"]?.string.flatMap { $0.count <= 24 && !$0.contains(" ") ? $0 : nil }
        return n
    }
    /// The accounts this run used on this Mac, the most used first, and its time. nil when it did not run here.
    func oldSpent(_ run: Int64, me: String) async throws -> (accounts: [String], from: Double, to: Double)? {
        let rows = try await db.run("SELECT a.text account,min(r.at) a,max(r.at) b FROM usage_request r JOIN usage_name a ON a.id=r.account WHERE r.run=? AND r.mac=(SELECT id FROM usage_name WHERE text=?) GROUP BY r.account ORDER BY count(*) DESC", [.int(run), .text(me)])
        guard let from = rows.compactMap({ $0["a"]?.double }).min(), let to = rows.compactMap({ $0["b"]?.double }).max() else { return nil }
        return (rows.compactMap { $0["account"]?.string }.filter { !$0.isEmpty }, from, to)
    }
    private func oldJoin(_ run: Int64, seen n: Int64, note mine: RunNote?, asked: Set<Double>, me: Int64, _ db: isolated Database) throws {
        let requests = try db.run("""
            SELECT mac,CAST(at/900 AS INTEGER)*900 q,model,account,project,fast,band,provider,count(*) requests,\(RunTables.sums),min(at) first,max(at) last FROM usage_request WHERE run=? AND \(try RunTables.visible("", db)) GROUP BY 1,2,3,4,5,6,7,8
            """, [.int(run)])
        func num(_ r: [String: Database.Value], _ k: String) -> Int64 { r[k]?.int ?? 0 }
        let known = Set(requests.map { num($0, "mac") }).subtracting([0])
        // The rest of a chat that only one Mac can have run is part of that chat, not another one.
        func whose(_ r: [String: Database.Value]) -> Int64 { let m = num(r, "mac"); return m == 0 && known.count == 1 ? known.first! : m }
        if let mine = mine?.plain {
            for r in mine.routes ?? [] where asked.contains(r.at) {
                try db.run("UPDATE run_route_local SET asked=1 WHERE run=? AND at=? AND EXISTS (SELECT 1 FROM run_route WHERE run=?1 AND at=?2 AND app=?3)", [.int(run), .real(r.at), .optional(r.app)])
                guard r.appVersion != nil else { continue }
                try db.run("UPDATE run_route SET app_version=? WHERE run=? AND at=? AND app=? AND app_version IS NULL", [.optional(r.appVersion), .int(run), .real(r.at), .optional(r.app)])
            }
            let body = String(decoding: try Wire.encoder().encode(mine), as: UTF8.self), old = try db.run("SELECT rev,body FROM run_note WHERE run=? AND mac=?", [.int(run), .int(me)]).first
            // Only told to the others when it can be this Mac's: a copy of a chat from another Mac is not.
            let tell = requests.isEmpty ? mine.ran > 0 : requests.contains { num($0, "mac") == me || num($0, "mac") == 0 && mine.ran > 0 }
            if old?["body"]?.string != body || tell && (old?["rev"]?.int ?? 0) == 0 {
                let rev = tell ? try max(db.get("records.rev.run_note").flatMap(Int64.init) ?? 0, db.run("SELECT max(rev) r FROM run_note WHERE rev>0").first?["r"]?.int ?? 0) + 1 : 0
                try db.run("INSERT OR REPLACE INTO run_note VALUES(?,?,?,?)", [.int(run), .int(me), .int(rev), .text(body)])
            }
        }
        try oldJoin(run, requests, whose, db)
        try db.run("DELETE FROM run_dirty WHERE run=? AND n=?", [.int(run), .int(n)])
    }
    private func oldJoin(_ run: Int64, _ requests: [[String: Database.Value]], _ whose: ([String: Database.Value]) -> Int64, _ db: isolated Database) throws {
        var notes: [(mac: Int64, note: RunNote)] = []
        for r in try db.run("SELECT mac,body FROM run_note WHERE run=? ORDER BY mac", [.int(run)]) { if let m = r["mac"]?.int, let n = oldRead(r) { notes.append((m, n)) } }
        var groups = Dictionary(grouping: requests, by: whose)
        if groups.isEmpty, !notes.isEmpty {
            // Nothing was counted in it. Whose it is, is told like a request: the only Mac its folder belongs to, or the only one that has it.
            let best = notes.map(\.note.ran).max() ?? 0, top = notes.filter { $0.note.ran == best }; groups[best > 0 && top.count == 1 ? top[0].mac : 0] = []
        }
        let id = try oldText(run, db) ?? ""
        for (mac, rows) in groups {
            let n = notes.first { $0.mac == mac } ?? notes.max { ($0.note.last ?? 0) < ($1.note.last ?? 0) }
            func most(_ k: String) -> Int64 { Dictionary(grouping: rows) { $0[k]?.int ?? 0 }.mapValues { $0.reduce(0) { $0 + ($1["requests"]?.int ?? 0) } }.filter { $0.key != 0 }.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? 0 }
            let times = [n?.note.started, rows.compactMap { $0["first"]?.double }.min()].compactMap { $0 }, ends = [n?.note.last, rows.compactMap { $0["last"]?.double }.max()].compactMap { $0 }
            guard let first = times.min() ?? ends.max(), let last = ends.max() ?? times.min() else { continue }
            var chat = try db.run("SELECT chat FROM usage_request WHERE run=? ORDER BY at LIMIT 1", [.int(run)]).first?["chat"]?.int ?? 0
            if chat == 0 { chat = try words.id(n?.note.chat ?? id, db) }
            let provider = rows.first?["provider"]?.int ?? 0, project = most("project")
            let active = rows.isEmpty ? nil : try db.run("SELECT sum(iif(d<=600,d,0)) s FROM (SELECT at-lag(at) OVER (ORDER BY at) d FROM usage_request WHERE run=? AND \(try RunTables.visible("", db)) AND mac IN (?,\(groups.count == 1 ? 0 : -1)))", [.int(run), .int(mac)]).first?["s"]?.double ?? 0
            let answered = rows.compactMap { $0["last"]?.double }.max()
            let span = try db.run("SELECT app FROM run_route WHERE run=? AND at<=? ORDER BY at DESC LIMIT 1", [.int(run), .timestamp(answered)]).first
            let app = span == nil ? RunApp.name(n?.note.word, n?.note.provider) : span?["app"]?.string
            let values: [Database.Value] = [.int(run), .int(mac), .int(chat), .int(chat == run ? 0 : try words.id(n?.note.parent, db)), .int(provider != 0 ? provider : try words.id(n?.note.provider.rawValue, db)), .int(try words.id(app, db)),
                .int(project != 0 ? project : try words.id(n?.note.project, db)), .real(first), .real(last), rows.isEmpty ? .null : .int(rows.reduce(0) { $0 + ($1["requests"]?.int ?? 0) }), .timestamp(answered), .timestamp(active), .text((n?.note.stop ?? .unknown).rawValue), .null, n.map { .int($0.mac) } ?? .null]
            guard let fact = try db.run("""
                INSERT INTO run_fact(run,mac,chat,parent,provider,app,project,first,last,requests,answered,active,stop,verdict,note) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(run,mac) DO UPDATE SET
                chat=excluded.chat,parent=excluded.parent,provider=excluded.provider,app=excluded.app,project=excluded.project,first=excluded.first,last=excluded.last,requests=excluded.requests,answered=excluded.answered,active=excluded.active,stop=excluded.stop,verdict=excluded.verdict,note=excluded.note RETURNING id
                """, values).first?["id"] else { continue }
            try db.run("DELETE FROM run_part WHERE fact=?", [fact])
            for r in rows { try db.run("INSERT INTO run_part VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", [fact] + ["q", "mac", "model", "account", "project", "fast", "band", "provider", "requests", "new_input", "cache_read", "write_5m", "write_1h", "output", "thinking"].map { r[$0] ?? .int(0) }) }
        }
        // A Mac that turned out not to have run it.
        for r in try db.run("SELECT id,mac FROM run_fact WHERE run=?", [.int(run)]) where groups[r["mac"]?.int ?? 0] == nil { try db.run("DELETE FROM run_part WHERE fact=?", [r["id"]!]); try db.run("DELETE FROM run_fact WHERE id=?", [r["id"]!]) }
    }
}
