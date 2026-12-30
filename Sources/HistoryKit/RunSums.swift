import Foundation
import HelperCore

/// The tokens beside a list of runs, from the sums there are. Only what those do not say yet is read from the requests.
enum RunSums {
    private static let input = "new_input+cache_read+write_5m+write_1h"

    /// What each of these runs used since then. One that is not in the answer was never counted, which is not 0.
    static func of(_ runs: [Int64], from: Date, _ db: isolated Database) throws -> [Int64: (input: Int64, output: Int64)] {
        var out: [Int64: (input: Int64, output: Int64)] = [:]; let start = Database.Value.real(from.timeIntervalSince1970)
        func add(_ sql: String, _ runs: [Int64], _ db: isolated Database) throws {
            for i in stride(from: 0, to: runs.count, by: 500) {
                let list = runs[i..<min(i + 500, runs.count)].map(String.init).joined(separator: ",")
                for r in try db.run(sql.replacingOccurrences(of: "LIST", with: list), [start]) { if let run = r["run"]?.int { out[run] = (r["i"]?.int ?? 0, r["o"]?.int ?? 0) } }
            }
        }
        // The joined runs hold them by the quarter of an hour: good for one that began after that time and has nothing new. After a clear they can cover other dates.
        if try db.get("records.separate") == nil {
            try add("SELECT f.run run,sum(\(input)) i,sum(output) o FROM run_fact f JOIN run_part p ON p.fact=f.id WHERE f.run IN (LIST) AND f.run NOT IN (SELECT run FROM run_dirty) GROUP BY f.run HAVING min(p.q)>=?1", runs, db)
        }
        try add("SELECT run,sum(iif(at>=?1,\(input),0)) i,sum(iif(at>=?1,output,0)) o FROM usage_request WHERE run IN (LIST) GROUP BY run", runs.filter { out[$0] == nil }, db)
        return out
    }

    /// Everything since then: used on this Mac, and output of chats that are here as copies and ran on another one. nil: the sums cannot say it, so every request has to be read.
    static func all(from: Date, me: String, _ db: isolated Database) throws -> (runs: Int, input: Int, output: Int, copied: Int)? {
        guard try db.get("records.separate") == nil, try db.run("SELECT 1 x FROM usage_old LIMIT 1").isEmpty, let mac = try db.run("SELECT id FROM usage_name WHERE text=?", [.text(me)]).first?["id"]?.int else { return nil }
        let start = Database.Value.real(from.timeIntervalSince1970), up = Database.Value.real((from.timeIntervalSince1970 / 3600).rounded(.up) * 3600), here = Database.Value.int(mac), most = UsageStore.mostRead
        let new = "FROM usage_dirty d CROSS JOIN usage_request r INDEXED BY usage_request_at ON r.at>=d.hour AND r.at<d.hour+3600 WHERE d.hour>=?1"
        guard try (db.run("SELECT count(*) n FROM (SELECT 1 \(new) LIMIT \(most + 1))", [up]).first?["n"]?.int ?? 0) <= most,
              try (db.run("SELECT count(*) n FROM (SELECT 1 FROM run_dirty d CROSS JOIN usage_request r INDEXED BY usage_request_run ON r.run=d.run LIMIT \(most + 1))").first?["n"]?.int ?? 0) <= most else { return nil }
        let mine = try db.run("""
            SELECT sum(i) i,sum(o) o FROM (
              SELECT sum(\(input)) i,sum(output) o FROM usage_hour WHERE hour>=?1 AND mac=?2 AND hour NOT IN (SELECT hour FROM usage_dirty)
              UNION ALL SELECT sum(\(input)),sum(output) \(new) AND r.mac=?2
              UNION ALL SELECT sum(\(input)),sum(output) FROM usage_request WHERE at>=?3 AND at<?1 AND mac=?2)
            """, [up, here, start]).first
        // A chat that is here and ran on another Mac is among the runs of both. There are few, and only their requests are looked up.
        let copied = try db.run("""
            SELECT sum(r.output) o FROM (
              SELECT f.run FROM run_fact f JOIN usage_name n ON n.id=f.run JOIN history_runs h ON h.id=n.text WHERE f.last>=?1 AND (f.mac<>?2 OR EXISTS (SELECT 1 FROM run_part p WHERE p.fact=f.id AND p.mac<>?2)) UNION SELECT run FROM run_dirty) x
            CROSS JOIN usage_request r INDEXED BY usage_request_run ON r.run=x.run WHERE r.at>=?1 AND r.mac<>?2 AND EXISTS (SELECT 1 FROM usage_copy c WHERE c.key=r.key AND c.rev>0)
            """, [start, here]).first
        let runs = try db.run("SELECT count(*) n FROM history_runs WHERE last_seen>=?", [start]).first
        return (Int(runs?["n"]?.int ?? 0), Int(mine?["i"]?.int ?? 0), Int(mine?["o"]?.int ?? 0), Int(copied?["o"]?.int ?? 0))
    }
}
