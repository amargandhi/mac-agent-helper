import Foundation
import HelperCore

/// What is kept about one account between checks.
struct AccountRow: Sendable, Equatable {
    var id: String
    var provider: Provider
    var email: String?
    var organisation: String?
    var plan: String?
    var windows: [LimitWindow] = []
    var source = ""
    var readAt: Date?            // last good reading
    var askedAt: Date?           // last attempt, good or bad
    var problem: String?         // why the last attempt gave nothing
    var refusals = 0             // in a row
    var notBefore: Date?         // back-off
    var failures = 0             // in a row, other than refusals
    var paid: Bool?              // work past the limit is charged to paid credits
    var allowed: Bool?           // the provider says ordinary work may go on
    var permissionAt: Date?      // when it last answered that, or left it out
    var resets: [String: Date] = [:]   // each limit's reset in the last answer from the provider itself, never from a chat
    var native: String?          // a hash of the provider's own id for this account, which a new workspace name does not change
    var said: String?            // the id made from the name and email last seen. Two accounts can share it
    var damaged: String?         // saved windows that cannot be read, kept as they are until a good reading replaces them
    var firstSeen = Date()
}

/// The kit's own table in the shared database.
struct UsageStore: Sendable {
    let db: Database

    func prepare() async throws {
        try await db.run("""
        CREATE TABLE IF NOT EXISTS usage_account(id TEXT PRIMARY KEY, provider TEXT NOT NULL, email TEXT, organisation TEXT, plan TEXT,
        windows TEXT NOT NULL, source TEXT NOT NULL, read_at REAL, asked_at REAL, problem TEXT, refusals INTEGER NOT NULL, not_before REAL, first_seen REAL NOT NULL)
        """)
        let have = Set(try await db.run("SELECT name FROM pragma_table_info('usage_account')").compactMap { $0["name"]?.string })
        for (name, kind) in [("failures", "INTEGER NOT NULL DEFAULT 0"), ("slow_after", "REAL"), ("paid", "INTEGER"), ("allowed", "INTEGER")] where !have.contains(name) { try await db.run("ALTER TABLE usage_account ADD COLUMN \(name) \(kind)") }
        // An older version replaces a whole row in usage_account and so empties every column it does not know. What it would lose is kept beside it,
        // and what was said about going on counts only for the very reading it came with.
        try await db.run("CREATE TABLE IF NOT EXISTS usage_terms(account TEXT PRIMARY KEY, read_at REAL, source TEXT NOT NULL, windows TEXT NOT NULL, paid INTEGER, allowed INTEGER, permission_at REAL, resets TEXT, native TEXT, said TEXT)")
        try await db.run("CREATE TABLE IF NOT EXISTS usage_attempt(account TEXT PRIMARY KEY, asked_at REAL, failures INTEGER NOT NULL)")
    }
    private static let joined = "SELECT a.*, t.account t_account, t.read_at t_read_at, t.source t_source, t.windows t_windows, t.paid t_paid, t.allowed t_allowed, t.permission_at, t.resets, t.native, t.said, x.account x_account, x.asked_at x_asked_at, x.failures x_failures FROM usage_account a LEFT JOIN usage_terms t ON t.account=a.id LEFT JOIN usage_attempt x ON x.account=a.id"
    func all() async throws -> [AccountRow] {
        try await db.run(Self.joined + " ORDER BY a.provider, a.first_seen, a.id").compactMap(Self.row)
    }
    static func one(_ id: String, _ db: isolated Database) throws -> AccountRow? { try db.run(joined + " WHERE a.id=?", [.text(id)]).first.flatMap(row) }
    /// The same figures. An older version writes them again without the parts it does not know.
    private static func same(_ a: [LimitWindow], _ b: [LimitWindow]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.id == $1.id && $0.usedPercent == $1.usedPercent && $0.resetsAt == $1.resetsAt }
    }
    private static func row(_ r: [String: Database.Value]) -> AccountRow? {
            guard let id = r["id"]?.string, let p = r["provider"]?.string.flatMap(Provider.init(rawValue:)) else { return nil }
            func date(_ k: String) -> Date? { r[k]?.double.map { Date(timeIntervalSince1970: $0) } }
            // One row that cannot be read must not take the others with it.
            let text = r["windows"]?.string ?? "", windows = try? Wire.decoder().decode([LimitWindow].self, from: Data(text.utf8))
            func yes(_ k: String) -> Bool? { r[k]?.int.map { $0 != 0 } }
            var a = AccountRow(id: id, provider: p, email: r["email"]?.string, organisation: r["organisation"]?.string, plan: r["plan"]?.string, windows: windows ?? [], source: r["source"]?.string ?? "", readAt: date("read_at"), askedAt: date("asked_at"), problem: r["problem"]?.string, refusals: Int(r["refusals"]?.int ?? 0), notBefore: date("not_before"), failures: Int(r["failures"]?.int ?? 0), paid: yes("paid"), allowed: yes("allowed"), native: r["native"]?.string, said: r["said"]?.string, damaged: windows == nil ? text : nil, firstSeen: date("first_seen") ?? Date())
            let was = (r["t_windows"]?.string).flatMap { try? Wire.decoder().decode([LimitWindow].self, from: Data($0.utf8)) }
            if r["t_account"]?.string != nil, r["t_read_at"]?.double == r["read_at"]?.double, r["t_source"]?.string == a.source, windows == nil ? r["t_windows"]?.string == text : was.map({ same($0, a.windows) }) == true {
                if let was { a.windows = was }
                a.paid = yes("t_paid"); a.allowed = yes("t_allowed"); a.permissionAt = date("permission_at")
                a.resets = (r["resets"]?.string).flatMap { try? JSONDecoder().decode([String: Double].self, from: Data($0.utf8)) }.map { $0.mapValues { Date(timeIntervalSince1970: $0) } } ?? [:]
            } else if a.source != SeenLimits.source { a.resets = Dictionary(a.windows.compactMap { w in w.resetsAt.map { (w.id, $0) } }, uniquingKeysWith: { x, _ in x }) }
            // A check by an older version that failed as well does not make the next one come sooner.
            if r["x_account"]?.string != nil, r["x_asked_at"]?.double == r["asked_at"]?.double || (a.problem != nil && a.refusals == 0) { a.failures = max(a.failures, Int(r["x_failures"]?.int ?? 0)) }
            return a
    }
    /// Inside a transaction, so an account and the points on its graphs are saved together or not at all.
    static func save(_ a: AccountRow, _ db: isolated Database) throws {
        func t(_ s: String?) -> Database.Value { s.map { .text($0) } ?? .null }
        func b(_ x: Bool?) -> Database.Value { x.map { .int($0 ? 1 : 0) } ?? .null }
        func d(_ x: Date?) -> Database.Value { x.map { .real($0.timeIntervalSince1970) } ?? .null }
        let windows = try a.damaged ?? String(decoding: Wire.encoder().encode(a.windows), as: UTF8.self)
        let resets = a.resets.isEmpty ? nil : String(decoding: try JSONEncoder().encode(a.resets.mapValues(\.timeIntervalSince1970)), as: UTF8.self)
        try db.run("INSERT OR REPLACE INTO usage_account(id,provider,email,organisation,plan,windows,source,read_at,asked_at,problem,refusals,not_before,first_seen,failures,paid,allowed) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                         [.text(a.id), .text(a.provider.rawValue), t(a.email), t(a.organisation), t(a.plan), .text(windows), .text(a.source), d(a.readAt), d(a.askedAt), t(a.problem), .int(Int64(a.refusals)), d(a.notBefore), .real(a.firstSeen.timeIntervalSince1970), .int(Int64(a.failures)), b(a.paid), b(a.allowed)])
        try db.run("INSERT OR REPLACE INTO usage_terms(account,read_at,source,windows,paid,allowed,permission_at,resets,native,said) VALUES(?,?,?,?,?,?,?,?,?,?)", [.text(a.id), d(a.readAt), .text(a.source), .text(windows), b(a.paid), b(a.allowed), d(a.permissionAt), t(resets), t(a.native), t(a.said)])
        try db.run("INSERT OR REPLACE INTO usage_attempt(account,asked_at,failures) VALUES(?,?,?)", [.text(a.id), d(a.askedAt), .int(Int64(a.failures))])
    }
    static func series(_ account: String, _ window: String) -> String { "usage/\(account)/\(window)" }
}
