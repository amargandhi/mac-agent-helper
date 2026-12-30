import Foundation
import HelperCore

/// A run that a limit stopped is written down when it is joined, with what every account had left then. See HelperCore/LimitFacts.swift.
extension UsageStore {
    /// A chat that was counted under several accounts is stopped on the one that answered last before it.
    /// In the same transaction as the joining, so that a crash between the two cannot lose a stop.
    func noteStops(_ run: Int64, mac: Int64, now: Double, _ db: isolated Database) throws {
        func account(_ sql: String, _ v: [Database.Value], _ db: isolated Database) throws -> String? { try db.run("SELECT a.text t FROM usage_request r JOIN usage_name a ON a.id=r.account WHERE r.run=? AND \(sql) LIMIT 1", [.int(run)] + v).first?["t"]?.string.flatMap { $0.isEmpty ? nil : $0 } }
        // Only a chat of this Mac. A copy of another Mac's chat is told by that one. Few were ever stopped by a limit, and only what says so is read.
        if let o = try db.run("SELECT body FROM run_tally WHERE run=? AND (instr(body,'\"stops\"')>0 OR instr(body,'limit')>0)", [.int(run)]).first?["body"]?.string.flatMap({ try? Wire.decoder().decode(RunTally.Outcome.self, from: Data($0.utf8)) }),
           try !db.run("SELECT 1 x FROM run_fact WHERE run=? AND mac=? LIMIT 1", [.int(run), .int(mac)]).isEmpty,
           let name = try db.run("SELECT text FROM usage_name WHERE id=?", [.int(run)]).first?["text"]?.string, RunWord.name(name, 160) == name {
            let cleared = try db.get("records.limits").flatMap(Double.init) ?? 0
            for s in o.stops ?? (o.stop == .limit ? o.stopAt.map { [[$0]] } : nil) ?? [] { guard let at = s.first, at > cleared, at <= now + 300 else { continue }
                let who = try account("r.at<=? ORDER BY r.at DESC", [.real(at)], db) ?? account("r.at>? ORDER BY r.at", [.real(at)], db)
                try LimitFacts.stop(run: name, at: at, wentOn: s.count > 1 ? s[1] : nil, account: who, now: now, db)
            }
        }
        // Any Mac's work on an account shows that it went on. A stop stays open for days while its account waits for a reset, and this is asked for every run
        // that is joined, so only what this run can change is looked for: its own requests, and for its own stops the work that was joined before it.
        guard try !db.run("SELECT 1 x FROM limit_stop WHERE account_on IS NULL LIMIT 1").isEmpty else { return }
        for a in try db.run("SELECT r.account id,a.text t,max(r.at) last FROM usage_request r JOIN usage_name a ON a.id=r.account WHERE r.key IN (SELECT key FROM usage_request WHERE run=?) AND r.account<>0 GROUP BY r.account", [.int(run)]) {
            guard let id = a["id"], let t = a["t"]?.string, let last = a["last"]?.double, try LimitFacts.hasOpenStop(t, db) else { continue }
            let own = Set(try db.run("SELECT at FROM limit_stop WHERE run=(SELECT text FROM usage_name WHERE id=?) AND account=? AND account_on IS NULL", [.int(run), .text(t)]).compactMap { $0["at"]?.double })
            var later: (from: Double, on: Double)?          // the latest stop comes first, so for an earlier one only the time between the two is looked through
            try LimitFacts.wentOn(t, db) { at, from, db in
                guard last > from || own.contains(at) else { return nil }
                if let l = later { later = (from, try firstWork(id, after: from, to: l.from, db) ?? l.on) }
                else if try last > from || hasWork(id, after: from, db), let on = try firstWork(id, after: from, to: .greatestFiniteMagnitude, db) { later = (from, on) }
                return later?.on
            }
        }
    }
    /// Asked of the requests themselves: runs are joined newest first, so among those that are joined an earlier one can still be missing.
    private func firstWork(_ account: Database.Value, after from: Double, to: Double, _ db: isolated Database) throws -> Double? {
        try db.run("SELECT at FROM usage_request WHERE at>? AND at<=? AND account=? ORDER BY at LIMIT 1", [.real(from), .real(to), account]).first?["at"]?.double
    }
    /// Whether an account did anything after a time. The joined quarters of an hour say it, so one that rests is not looked for among every later request.
    private func hasWork(_ account: Database.Value, after from: Double, _ db: isolated Database) throws -> Bool {
        try firstWork(account, after: from, to: from + 900, db) != nil || !db.run("SELECT 1 x FROM run_part WHERE q>? AND account=? LIMIT 1", [.real(from), account]).isEmpty
    }
}
