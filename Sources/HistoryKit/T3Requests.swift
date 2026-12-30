import Foundation
import HelperCore

extension UsageStore {
    /// Most cache rows are already here. Check a page of keys together before
    /// interning any words or touching the sums, ownership or revision counter.
    func learn(_ page: T3Cache.Page, me: String, generation: String?) async throws -> Int {
        let words = words
        guard !page.items.isEmpty else { return page.skipped }
        return try await change { db in
            guard try db.get("records.change") == generation else { throw CancellationError() }
            let marks = Array(repeating: "?", count: page.items.count).joined(separator: ",")
            let existing = try db.run("SELECT r.key,t.amount FROM usage_request r LEFT JOIN usage_t3 t ON t.k=r.key AND t.origin IS NULL WHERE r.key IN (\(marks))", page.items.map { .int($0.key) })
            let keys = Dictionary(existing.compactMap { r in r["key"]?.int.map { ($0, r["amount"]?.int) } }) { a, _ in a }
            let cutoff = try db.get("records.tokens").flatMap(Double.init) ?? 0
            let mac = try words.id(me, db), tomorrow = Date().timeIntervalSince1970 + 86400
            var skipped = page.skipped
            for i in page.items where i.at > cutoff && i.at < tomorrow {
                // One that was learnt while its answer was still being written grows. One from a chat file stays as it is there.
                if let known = keys[i.key], known.map({ $0 >= Int64(i.tokens.total) }) ?? true { if i.t3File != nil { skipped += 1 }; continue }
                if try !words.learn(i, mac: mac, own: true, db), i.t3File != nil { skipped += 1 }
            }
            return skipped
        }
    }
}

extension UsageStore.Words {
    // Check once per transaction. With no recovered history a native request
    // needs no extra lookup or comparison.
    func hasRecovered(_ db: isolated Database) throws -> Bool {
        if let hasT3 { return hasT3 }
        let yes = try !db.run("SELECT 1 FROM usage_t3 LIMIT 1").isEmpty
        hasT3 = yes; return yes
    }

    /// A Codex snapshot may have been keyed by its *cumulative* count in the
    /// transcript. The cache only retains the increment. Compare that increment
    /// in the same chat at the same millisecond, in either arrival order.
    private func anonymous(_ r: SavedRequest, onlyLearnt: Bool, _ db: isolated Database) throws -> Int64? {
        let table = onlyLearnt ? "usage_t3 t CROSS JOIN usage_request r ON r.key=t.k WHERE t.origin IS NOT NULL AND t.stamp" : "usage_request r WHERE r.at"
        return try db.run("""
            SELECT r.key FROM \(table) BETWEEN ?1-0.0005 AND ?1+0.0005 AND provider=?2 AND (chat=?3 OR chat=0 OR ?3=0 OR run=?3)
            AND new_input+cache_read+write_5m+write_1h=?4 AND output=?5 LIMIT 1
            """, [.real(r.at), .int(r.provider), .int(r.chat), .int(Int64(r.tokens.input)), .int(Int64(r.tokens.output))]).first?["key"]?.int
    }

    func learn(_ i: UsageItem, mac: Int64, own: Bool, _ db: isolated Database) throws -> Bool {
        let r = try SavedRequest(i, self, db)
        if let known = try db.run("SELECT t.amount FROM usage_request r LEFT JOIN usage_t3 t ON t.k=r.key AND t.origin IS NULL WHERE r.key=?", [.int(i.key)]).first {
            guard i.t3File == nil, let amount = known["amount"]?.int, amount < Int64(i.tokens.total) else { return false }
            try put(r, key: i.key, ran: i.ran, ownSignIn: false, mac: mac, own: own, folder: 0, account: 0, learnt: true, db)
            try db.run("UPDATE usage_t3 SET (stamp,amount)=(SELECT at,new_input+cache_read+write_5m+write_1h+output FROM usage_request WHERE key=?1) WHERE k=?1", [.int(i.key)])
            return true
        }
        if i.t3File != nil {
            if try anonymous(r, onlyLearnt: false, db) != nil { return false }
        } else if let k = try anonymous(r, onlyLearnt: true, db) {
            try removeT3(k, db)
        }
        try put(r, key: i.key, ran: i.ran, ownSignIn: false, mac: mac, own: own, folder: 0, account: 0, learnt: true, db)
        hasT3 = true
        try db.run("INSERT INTO usage_t3 VALUES(?,?,?,?)", [.int(i.key), .real(i.at), i.t3File.map(Database.Value.int) ?? .null, .int(Int64(i.tokens.total))])
        return true
    }

    func removeT3(_ key: Int64, _ db: isolated Database) throws {
        if try !db.run("DELETE FROM usage_copy WHERE key=? RETURNING rev", [.int(key)]).allSatisfy({ $0["rev"]?.int == 0 }) {
            try withdraw(key, db)
        }
        try db.run("DELETE FROM usage_t3 WHERE k=?", [.int(key)])
        try retire(key, db)
    }

    func replaceT3(_ r: SavedRequest, _ key: Int64, _ db: isolated Database) throws {
        if try !db.run("SELECT 1 FROM usage_t3 WHERE k=?", [.int(key)]).isEmpty { try removeT3(key, db) }
        if let k = try anonymous(r, onlyLearnt: true, db) { try removeT3(k, db) }
    }
}
