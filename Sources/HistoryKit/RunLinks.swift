import Foundation
import HelperCore

/// Which chat was started by which, across providers and Macs, and when each stood still. `run_start` and `run_thread` have a line from every Mac that said so.
/// `run_halt` has only this Mac's own: another Mac's are in what it says of the run. What was once known stays, also when the program that wrote it down has thrown it away.
enum RunLinks {
    private static let schema = [
        // `by` 0: the one that started it is on another Mac, where its thread is `thread`.
        "CREATE TABLE IF NOT EXISTS run_start(run INTEGER NOT NULL, mac INTEGER NOT NULL, by INTEGER NOT NULL, thread INTEGER NOT NULL, how TEXT NOT NULL, at REAL, PRIMARY KEY(run,mac)) WITHOUT ROWID",
        "CREATE INDEX IF NOT EXISTS run_start_by ON run_start(by) WHERE by<>0", "CREATE INDEX IF NOT EXISTS run_start_thread ON run_start(thread) WHERE thread<>0",
        "CREATE TABLE IF NOT EXISTS run_thread(run INTEGER NOT NULL, mac INTEGER NOT NULL, thread INTEGER NOT NULL, PRIMARY KEY(run,mac)) WITHOUT ROWID",
        "CREATE INDEX IF NOT EXISTS run_thread_thread ON run_thread(thread)",
        // `source`: see T3Work.halts.
        "CREATE TABLE IF NOT EXISTS run_halt(run INTEGER NOT NULL, mac INTEGER NOT NULL, source INTEGER NOT NULL, at REAL NOT NULL, kind INTEGER NOT NULL, until REAL, answer INTEGER NOT NULL, PRIMARY KEY(run,mac,source)) WITHOUT ROWID",
    ]
    static func prepare(_ db: isolated Database) throws {
        guard try db.get("run_links") != "1" else { return }; for s in schema { try db.run(s) }; try db.set("run_links", "1")
    }

    private struct New: Sendable { var starts: [String: T3Work.Start] = [:], threads: [String: String] = [:], halts: [String: [Int64: RunHalt]] = [:], mark: String?
        var runs: Set<String> { Set(starts.keys).union(threads.keys).union(halts.keys) } }
    /// Writes down what is new, and has those runs joined again. Gives how many changed. Nobody has to wait for it while there is nothing new.
    static func save(_ w: T3Work, mac: String, _ db: Database) async throws -> Int {
        guard !mac.isEmpty else { return 0 }
        if try await db.get("run_links") != "1" { try await db.transaction { try prepare($0) } }
        let new = try await db.reading { db in try compare(chosen(w, db), mac, db) }, runs = new.runs; guard !runs.isEmpty else { return 0 }
        try await db.transaction { db in
            // A person may have cleared the records in between.
            guard try db.get("records.change") == new.mark else { throw CancellationError() }; let me = try id(mac, db)
            for (run, s) in new.starts { try db.run("INSERT OR IGNORE INTO run_start VALUES(?,?,?,?,?,?)", [id(run, db), me, id(s.by, db), id(s.thread, db), .text(s.how.rawValue), s.at.map { .real($0) } ?? .null]) }
            for (run, t) in new.threads { try db.run("INSERT OR IGNORE INTO run_thread VALUES(?,?,?)", [id(run, db), me, id(t, db)]) }
            for (run, list) in new.halts { for (source, h) in list {
                try db.run("INSERT OR REPLACE INTO run_halt VALUES(?,?,?,?,?,?,?)", [id(run, db), me, .int(source), .real(h.at.timeIntervalSince1970), .int(Int64(h.kind.rawValue)), h.until.map { .real($0.timeIntervalSince1970) } ?? .null, .int(Int64(h.answer?.rawValue ?? 0))])
            } }
            for run in runs { try db.run("INSERT INTO run_dirty SELECT id,1 FROM usage_name WHERE text=? ON CONFLICT(run) DO UPDATE SET n=n+1", [.text(run)]) }
        }
        return runs.count
    }
    /// Without what the owner does not want written down.
    private static func chosen(_ w: T3Work, _ db: isolated Database) throws -> T3Work {
        var w = w; if try !SavedPart.starts.isOn(db) { w.starts = [:]; w.threads = [:] }; if try !SavedPart.waits.isOn(db) { w.halts = [:] }; return w
    }
    private static func compare(_ w: T3Work, _ mac: String, _ db: isolated Database) throws -> New {
        let me = Database.Value.int(try db.run("SELECT id FROM usage_name WHERE text=?", [.text(mac)]).first?["id"]?.int ?? -1); var new = New(mark: try db.get("records.change"))
        // After a person cleared the record of chats, only those that are still there may come back, and nothing from before.
        let since = try db.get("records.chats").flatMap(Double.init)
        func may(_ run: String, _ at: Double?) throws -> Bool { guard let since else { return true }; return try (at.map { $0 > since } ?? false) && !db.run("SELECT 1 x FROM history_runs WHERE id=?", [.text(run)]).isEmpty }
        func runs(_ table: String) throws -> Set<String> { Set(try db.run("SELECT r.text run FROM \(table) s JOIN usage_name r ON r.id=s.run WHERE s.mac=?", [me]).compactMap { $0["run"]?.string }) }
        // What was written down first stays. When the other program has thrown a part away, what is left of it can point to somebody else.
        let starts = try runs("run_start"), threads = try runs("run_thread"); var halts: [String: [Int64: RunHalt]] = [:]
        for r in try db.run("SELECT r.text run,h.source,h.at,h.kind,h.until,h.answer FROM run_halt h JOIN usage_name r ON r.id=h.run WHERE h.mac=?", [me]) { if let run = r["run"]?.string, let i = r["source"]?.int, let h = halt(r) { halts[run, default: [:]][i] = h } }
        for (run, s) in w.starts where !starts.contains(run) { if try may(run, s.at) { new.starts[run] = s } }
        for (run, t) in w.threads where !threads.contains(run) { if try may(run, t.at) { new.threads[run] = t.thread } }
        for (run, all) in w.halts { for (i, h) in all where halts[run]?[i] != h { if try may(run, h.at.timeIntervalSince1970) { new.halts[run, default: [:]][i] = h } } }
        return new
    }
    private static func id(_ s: String?, _ db: isolated Database) throws -> Database.Value {
        guard let s, !s.isEmpty else { return .int(0) }; try db.run("INSERT OR IGNORE INTO usage_name(text) VALUES(?)", [.text(s)])
        return .int(try db.run("SELECT id FROM usage_name WHERE text=?", [.text(s)]).first?["id"]?.int ?? 0)
    }
    private static func halt(_ r: [String: Database.Value]) -> RunHalt? {
        guard let at = r["at"]?.double, let kind = r["kind"]?.int.flatMap({ RunHalt.Kind(rawValue: Int($0)) }) else { return nil }
        let answer = r["answer"]?.int.flatMap { RunHalt.Answer(rawValue: Int($0)) }
        return RunHalt(kind: kind, at: Date(timeIntervalSince1970: at), until: r["until"]?.double.map { Date(timeIntervalSince1970: $0) }, answer: answer == .unknown ? nil : answer)
    }

    // MARK: What a Mac says of a run
    /// This Mac's own part of the note.
    static func fill(_ n: inout RunNote, _ run: Int64, me: Int64, _ db: isolated Database) throws {
        let a: [Database.Value] = [.int(run), .int(me)]
        if let r = try db.run("SELECT b.text by,t.text thread,s.how,s.at FROM run_start s LEFT JOIN usage_name b ON b.id=s.by AND s.by<>0 LEFT JOIN usage_name t ON t.id=s.thread AND s.thread<>0 WHERE s.run=? AND s.mac=?", a).first {
            n.from = RunFrom(run: r["by"]?.string, thread: r["thread"]?.string, how: r["how"]?.string, at: r["at"]?.double)
        }
        n.thread = try db.run("SELECT t.text thread FROM run_thread s JOIN usage_name t ON t.id=s.thread WHERE s.run=? AND s.mac=?", a).first?["thread"]?.string
        n.halts = RunHalts(try db.run("SELECT at,kind,until,answer FROM run_halt WHERE run=? AND mac=?", a).compactMap(halt))
    }
    /// The same, as another Mac says it. What it no longer says is taken away.
    static func take(_ n: RunNote, _ run: Int64, mac: Int64, _ words: UsageStore.Words, _ db: isolated Database) throws {
        let a: [Database.Value] = [.int(run), .int(mac)]
        if let f = n.from { try db.run("INSERT OR REPLACE INTO run_start VALUES(?,?,?,?,?,?)", a + [.int(words.id(f.run, db)), .int(words.id(f.thread, db)), .text(f.how ?? RunStarter.How.unknown.rawValue), f.at.map { .real($0) } ?? .null]) }
        else { try db.run("DELETE FROM run_start WHERE run=? AND mac=?", a) }
        if let t = n.thread { try db.run("INSERT OR REPLACE INTO run_thread VALUES(?,?,?)", a + [.int(words.id(t, db))]) } else { try db.run("DELETE FROM run_thread WHERE run=? AND mac=?", a) }
    }

    // MARK: Asking
    /// The chat behind a thread on another Mac. A thread that had several says nothing for certain, so none of them is named.
    private static let behind = "(SELECT CASE WHEN count(DISTINCT t.run)=1 THEN min(t.run) END FROM run_thread t WHERE t.thread=s.thread)"
    /// What each Mac says, with the chat it means and the Mac that one was at work on.
    private static let said = "SELECT s.run,s.mac,s.how,s.at,CASE WHEN s.by<>0 THEN s.by ELSE \(behind) END by,CASE WHEN s.by<>0 THEN s.mac ELSE (SELECT min(t.mac) FROM run_thread t WHERE t.thread=s.thread) END there FROM run_start s"
    /// The runs that `by` started, and that no Mac says another one did. `by`: a number, or a column with one.
    static func startedBy(_ by: String) -> String {
        """
        SELECT run FROM (\(said) WHERE s.run IN (SELECT run FROM run_start WHERE by=\(by) AND by<>0 UNION SELECT c.run FROM run_thread x JOIN run_start c ON c.thread=x.thread AND c.thread<>0 WHERE x.run=\(by)))
        GROUP BY run HAVING count(DISTINCT by)=1 AND min(by)=\(by)
        """
    }
    /// By the number of the run.
    static func starters(_ runs: [Int64], _ db: isolated Database) throws -> [Int64: RunStarter] {
        var out: [Int64: RunStarter] = [:], named: [Int64: String] = [:], unsure: Set<Int64> = []; guard !runs.isEmpty else { return out }
        for r in try db.run("""
            SELECT x.run,x.how,x.at,b.text by,(SELECT m.text||'|'||p.text FROM run_fact f JOIN usage_name m ON m.id=f.mac JOIN usage_name p ON p.id=f.provider WHERE f.run=x.by ORDER BY f.mac=x.there DESC,f.requests DESC,f.id LIMIT 1) place
            FROM (\(said) WHERE s.run IN (\(runs.map(String.init).joined(separator: ",")))) x LEFT JOIN usage_name b ON b.id=x.by ORDER BY x.run,x.by IS NULL,x.mac
            """) {
            guard let run = r["run"]?.int else { continue }; let by = r["by"]?.string
            if out[run] != nil { if let by, by != named[run] { unsure.insert(run) }; continue }
            let place = r["place"]?.string?.split(separator: "|", omittingEmptySubsequences: false).map(String.init) ?? []; named[run] = by
            out[run] = RunStarter(run: by, mac: place.first.flatMap { $0.isEmpty ? nil : $0 }, provider: place.last.flatMap(Provider.init(rawValue:)), at: r["at"]?.double.map { Date(timeIntervalSince1970: $0) }, how: r["how"]?.string.flatMap(RunStarter.How.init(rawValue:)) ?? .unknown)
        }
        // Two Macs name two different chats. Which of them is right is not known, so neither is named.
        for run in unsure { out[run]!.run = nil; out[run]!.mac = nil; out[run]!.provider = nil }
        return out
    }
    static func counts(_ runs: [Int64], _ db: isolated Database) throws -> [Int64: Int] {
        guard !runs.isEmpty else { return [:] }
        return Dictionary(try db.run("SELECT v.value run,(SELECT count(*) FROM (\(startedBy("v.value")))) n FROM json_each(?) v", [.text("[" + Set(runs).map(String.init).joined(separator: ",") + "]")]).compactMap { r in r["run"]?.int.flatMap { i in r["n"]?.int.map { (i, Int($0)) } } }) { a, _ in a }
    }
}

/// What a note says of the chat that started this one: by its own ID, or by its thread when it is on another Mac.
struct RunFrom: Codable, Sendable, Equatable {
    var run: String?, thread: String?, how: String?, at: Double?
    /// Only ids and times of the right form. nil when nothing is left.
    func checked(_ most: Double) -> RunFrom? {
        var f = self; f.run = Clean.id(run); f.thread = Clean.id(thread); f.how = how.flatMap(RunStarter.How.init(rawValue:))?.rawValue; f.at = at.flatMap { $0.isFinite && $0 > 0 && $0 < most ? $0 : nil }
        return f.run == nil && f.thread == nil ? nil : f
    }
}
extension RunHalts {
    /// Of another Mac. A count that cannot be true makes all of it not known.
    func checked(_ now: Date) -> RunHalts? {
        let counts = [questions, approvals, failed, interrupted, cancelled, restarted, left ?? 0]; guard counts.allSatisfy({ (0...1_000_000).contains($0) }), [questionSeconds, approvalSeconds].allSatisfy({ $0.isFinite && (0...1e10).contains($0) }) else { return nil }
        var h = self; h.list = list.suffix(Self.most).filter { $0.at.timeIntervalSince1970 > 0 && $0.at < now.addingTimeInterval(86400) && ($0.until.map { u in u.timeIntervalSince1970 > 0 && u < now.addingTimeInterval(86400) } ?? true) }; return h
    }
}
