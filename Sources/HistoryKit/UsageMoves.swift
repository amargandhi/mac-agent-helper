import Foundation
import HelperCore

struct UsageMove: Sendable {
    var run: String, accounts: [(at: Int64, name: String)]

    init?(_ line: Substring, names: [String?], tomorrow: Double) {
        let fields = line.split(separator: " ", maxSplits: 402, omittingEmptySubsequences: false)
        guard (2...402).contains(fields.count), fields.count.isMultiple(of: 2),
              let i = Int(fields[0]), names.indices.contains(i), let run = names[i] else { return nil }
        self.run = run; accounts = []
        for j in stride(from: 0, to: fields.count, by: 2) {
            guard let at = j == 0 ? 0 : Int64(fields[j]), at > (accounts.last?.at ?? -1), Double(at) / 1000 < tomorrow,
                  let k = Int(fields[j + 1]), let name = k == -1 ? "" : names.indices.contains(k) ? names[k] : nil else { return nil }
            accounts.append((at, name))
        }
    }
}

/// What another Mac said about its old requests, as one page brought it. `keys` are the requests in that page: they came with the account of that moment.
struct UsageMovePage: Codable, Sendable { var names: [String?], moved: String, keys: [Int64] }

/// Whose the old requests of another Mac are can change for hundreds of thousands of them at once, and those of a run lie all over the database.
/// Written run by run, each of them rewrote pages of its own: gigabytes. So the lines wait until the last page is here, and go in together in the order of the keys.
extension UsageStore {
    static let movesWait = "CREATE TABLE IF NOT EXISTS usage_move_wait(n INTEGER PRIMARY KEY, mac TEXT NOT NULL, body BLOB NOT NULL)"

    /// In one step with the place that Mac is asked from next, so no line is lost and none is asked for twice.
    static func wait(_ page: UsageMovePage, from mac: String, _ db: isolated Database) throws {
        guard try !page.moved.isEmpty || !page.keys.isEmpty && !db.run("SELECT 1 x FROM usage_move_wait WHERE mac=? LIMIT 1", [.text(mac)]).isEmpty else { return }
        let body = try (try Wire.encoder().encode(page) as NSData).compressed(using: .lzfse) as Data
        try db.run("INSERT INTO usage_move_wait(mac,body) VALUES(?,?)", [.text(mac), .blob(body)])
    }

    /// Stopped at any point, it starts again with the same lines and ends the same.
    func applyMoves(from mac: String, now: Date) async throws {
        let parts = try await db.run("SELECT n FROM usage_move_wait WHERE mac=? ORDER BY n", [.text(mac)]).compactMap { $0["n"]?.int }; guard let last = parts.last else { return }
        let words = words, me = try await change { db in try words.id(mac, db) }, tomorrow = now.timeIntervalSince1970 + 86400
        // Only what changes. Nothing is written yet, and others get the database between two runs.
        var new: [Int64: Int64] = [:]
        for part in parts {
            guard case .blob(let d)? = try await db.run("SELECT body FROM usage_move_wait WHERE n=?", [.int(part)]).first?["body"], let raw = try? (d as NSData).decompressed(using: .lzfse) as Data, let page = try? Wire.decoder().decode(UsageMovePage.self, from: raw) else {
                // All of that Mac's are asked for again.
                try await change { db in try db.run("DELETE FROM usage_move_wait WHERE mac=?", [.text(mac)]); try db.run("DELETE FROM kv WHERE k=?", [.text("usage_moved." + mac)]) }
                throw Failure(.failed, "Kept accounts of another Mac could not be read.")
            }
            // Newer than every line before.
            for key in page.keys { new[key] = nil }
            for line in page.moved.split(separator: "\n").prefix(1000) {
                try Task.checkCancellation()
                guard let move = UsageMove(line, names: page.names, tomorrow: tomorrow) else { continue }
                let found = try await change { db in
                    let ids = try move.accounts.map { (at: $0.at, id: try words.id($0.name, db)) }
                    return try db.run("""
                        SELECT r.key,r.at,c.account FROM usage_request r CROSS JOIN usage_copy c ON c.key=r.key AND c.mac=? AND c.rev=0
                        WHERE r.run=(SELECT id FROM usage_name WHERE text=?)
                        """, [.int(me), .text(move.run)]).compactMap { row -> (Int64, Int64?)? in
                        guard let key = row["key"]?.int, let at = row["at"]?.double else { return nil }
                        let ms = Int64((at * 1000).rounded()); guard let id = ids.last(where: { $0.at <= ms })?.id else { return nil }
                        return (key, row["account"]?.int == id ? nil : id)
                    }
                }
                for (key, id) in found { new[key] = id }
            }
        }
        let keys = new.keys.sorted()
        for from in stride(from: 0, to: keys.count, by: 2000) {
            try Task.checkCancellation(); let some = keys[from..<min(from + 2000, keys.count)].map { ($0, new[$0] ?? 0) }
            try await change { db in
                for (key, id) in some {
                    try db.run("UPDATE usage_copy SET account=? WHERE key=? AND mac=? AND rev=0", [.int(id), .int(key), .int(me)])
                    try words.settle(.int(key), db)
                }
            }
        }
        try await db.run("DELETE FROM usage_move_wait WHERE mac=? AND n<=?", [.text(mac), .int(last)])
    }
}

extension UsageStore {
    struct Moves: Sendable {
        var next: Int, more = false
        var lines: [(run: Int64, accounts: [(at: Int64, id: Int64)])] = []
    }

    func moves(after cursor: Int) async throws -> Moves {
        let reader = try await side.open(db)
        let (moves, whole) = try await reader.reading { db in
            var whole: [(run: Int64, rev: Int64)] = []
            let runs = try db.run("SELECT run,rev FROM usage_moved WHERE rev>? ORDER BY rev LIMIT 1001", [.int(Int64(cursor))])
            var page = Moves(next: cursor, more: runs.count > 1000), changes = 0
            for row in runs.prefix(1000) {
                guard let run = row["run"]?.int, let rev = row["rev"]?.int else { continue }
                // Only the boundaries cross from SQLite. Two different accounts at the same millisecond need whole rows too.
                try Task.checkCancellation()
                let rows = try db.run("""
                    SELECT at,account,prior FROM (
                      SELECT r.at,c.account,lag(c.account) OVER w was,lag(r.at) OVER w prior
                      FROM usage_request r CROSS JOIN usage_copy c ON c.key=r.key AND c.rev>0
                      WHERE r.run=? WINDOW w AS (ORDER BY r.at,r.key)
                    ) WHERE account IS NOT was ORDER BY at LIMIT 202
                    """, [.int(run)])
                page.next = Int(rev)
                func ms(_ t: Double) -> Int64 { Int64((t * 1000).rounded()) }
                if rows.count > 201 || rows.contains(where: { ms($0["prior"]?.double ?? -1) == ms($0["at"]?.double ?? 0) }) {
                    whole.append((run, rev))
                } else if !rows.isEmpty {
                    page.lines.append((run, rows.map { (ms($0["at"]?.double ?? 0), $0["account"]?.int ?? 0) }))
                    changes += rows.count
                }
                // A page with many changes also has to fit beside the request rows.
                if changes >= 5000 { page.more = rev != runs.last?["rev"]?.int; break }
            }
            return (page, whole)
        }
        for item in whole { try await sendWhole(item.run, item.rev) }
        return moves
    }

    // The first asking Mac queues these for everyone. A retry must not keep moving them to the back.
    private func sendWhole(_ run: Int64, _ rev: Int64) async throws {
        var next: Int64? = .min
        while let from = next {
            try Task.checkCancellation()
            next = try await change { db in
                guard try db.run("SELECT 1 FROM usage_sent_whole WHERE run=? AND rev>=?", [.int(run), .int(rev)]).isEmpty else { return nil }
                let rows = try db.run("""
                    SELECT r.key FROM usage_request r CROSS JOIN usage_copy c ON c.key=r.key AND c.rev>0
                    WHERE r.run=? AND r.key>=? ORDER BY r.key LIMIT 1000
                    """, [.int(run), .int(from)])
                for row in rows {
                    if let key = row["key"] { try db.run("UPDATE usage_copy SET rev=? WHERE key=? AND rev>0", [.int(try words.nextRev(db)), key]) }
                }
                if rows.count == 1000, let k = rows.last?["key"]?.int, k < .max { return k + 1 }
                try db.run("INSERT OR REPLACE INTO usage_sent_whole VALUES(?,?)", [.int(run), .int(rev)])
                return nil
            }
        }
    }
}
