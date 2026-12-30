import HelperCore

/// The queue is still the files themselves. These two tables only say whose rules a checkpoint used.
enum RuleQueue: String, CaseIterable, Sendable {
    case search, tokens, copies       // A shadowed chat may still need its token mark to tell whose it is.

    static let rules = "CREATE TABLE IF NOT EXISTS reader_rule(reader TEXT,rule TEXT,version INTEGER NOT NULL,PRIMARY KEY(reader,rule)) WITHOUT ROWID"
    static let files = "CREATE TABLE IF NOT EXISTS reader_file(reader TEXT,path TEXT,rule TEXT,version INTEGER NOT NULL,stamp TEXT NOT NULL,PRIMARY KEY(reader,path,rule)) WITHOUT ROWID"
    /// The versions this program reads by. Empty until it has prepared: what it reads before that is not noted, and read again.
    static let running = "CREATE TEMP TABLE IF NOT EXISTS reader_running(reader TEXT,rule TEXT,version INTEGER NOT NULL,PRIMARY KEY(reader,rule)) WITHOUT ROWID"

    private var source: String {
        switch self { case .search: "history_files"; case .tokens: "usage_file"; case .copies: "copies_indexed" }
    }
    private var path: String { self == .copies ? "f.key" : "f.path" }
    private var checkpoint: String {
        switch self { case .search: "f.state IS NOT NULL"; case .tokens: "f.mark IS NOT NULL"; case .copies: "f.version NOT LIKE '~%'" }
    }
    private var mark: String {
        switch self { case .search: "complete=0,state=NULL"; case .tokens: "size=-2,mark=NULL"; case .copies: "version='~'||version" }
    }
    // REPLACE gives even the same bytes a new rowid. An edit to the notes inside a mark leaves it alone.
    private var stamp: String {
        self == .copies ? "f.rowid||':'||f.version" : "printf('%lld:%s:%!.17g',f.rowid,f.size,f.modified)"
    }
    private static func tool(_ column: String, _ field: String) -> String {
        let text = "CAST(\(column) AS TEXT)"
        return "CASE WHEN json_valid(\(text)) THEN json_extract(\(text),'\(field)') END"
    }
    private var provider: String {
        switch self {
        case .search:
            "coalesce(\(Self.tool("f.state", "$.tool")),(SELECT \(Self.tool("u.mark", "$.state.tool")) FROM usage_file u WHERE u.path=f.path))"
        case .tokens:
            "CASE WHEN f.mark IS NULL AND f.path LIKE '%/.system_generated/logs/%' THEN 'antigravity' ELSE \(Self.tool("f.mark", "$.state.tool")) END"
        case .copies:
            "(SELECT CASE WHEN kind='t3' THEN 't3' ELSE provider END FROM copies_version WHERE id=f.version LIMIT 1)"
        }
    }

    /// The rule and those that go with it, where this reader uses them.
    private func rules(_ rule: ReaderRule?, in table: [ReaderRule]) -> [ReaderRule] {
        table.filter { r in r.uses(self) && (r.name == rule?.name || rule?.with.contains(r.name) == true) }
    }
    /// Exclude only forms another rule knows. A missing provider, form or rule must err on the side of reading again.
    private func touches(_ rule: ReaderRule?, in table: [ReaderRule]) -> String {
        let rules = rules(rule, in: table), known = table.filter { $0.uses(self) }
        guard !rules.isEmpty else { return "1" }
        var cases = ""
        for name in Set(known.flatMap(\.providers)).sorted() where self == .copies || name != "t3" {
            let group = known.filter { $0.providers.contains(name) }, named = rules.filter { $0.providers.contains(name) }
            // Nothing says of a copy whether it was packed.
            let plain = named.contains { $0.plain || self == .copies } || !group.contains(where: \.plain)
            let packed = named.contains(where: \.packed) || !group.contains(where: \.packed)
            if plain && (self == .copies || packed) { continue }
            let test: String
            if self == .copies || !packed && !plain { test = "0" }
            else { test = packed ? "f.path GLOB '*.zst'" : "f.path NOT GLOB '*.zst'" }
            cases += " WHEN '\(name)' THEN \(test)"
        }
        let chats = cases.isEmpty ? "1" : "CASE \(provider)\(cases) ELSE 1 END"
        guard self == .tokens else { return chats }
        let gravity = { (r: ReaderRule) in r.database && r.providers.contains("antigravity") }
        let database = rules.contains(where: gravity) || !known.contains(where: gravity)
        return "CASE WHEN f.path GLOB '*.db' THEN \(database ? 1 : 0) ELSE \(chats) END"
    }

    static func prepare(_ db: isolated Database) throws {
        try db.run("DELETE FROM reader_running")
        let table = ReaderRules.table, old = try db.run("SELECT reader,rule,version FROM reader_rule")
        guard !old.isEmpty || table.contains(where: { $0.version != 1 }) else { return }
        for reader in allCases {
            var previous: [String: Int64] = [:]
            for row in old where row["reader"]?.string == reader.rawValue {
                if let name = row["rule"]?.string { previous[name] = row["version"]?.int }
            }
            try reader.prepare(table, previous, db)
        }
        try db.run("INSERT INTO reader_running SELECT reader,rule,version FROM reader_rule")
    }

    private func prepare(_ table: [ReaderRule], _ old: [String: Int64], _ db: isolated Database) throws {
        let reader = Database.Value.text(rawValue), current = table.filter { !rules($0, in: table).isEmpty }
        let copies = self == .copies ? try db.run("SELECT name FROM sqlite_master WHERE name IN ('copies_indexed','copies_version')").compactMap { $0["name"]?.string } : []
        let available = self != .copies || copies.contains(source)
        let names = Set(current.filter { $0.version != 1 }.map(\.name)).union(old.keys)
        var marked = 0
        for name in names.sorted() {
            let rule = current.first { $0.name == name }, version = Int64(rule?.version ?? 1)
            let changed = version != (old[name] ?? 1) || rule == nil
            let args = [reader, .text(name), .int(version)]
            if available {
                let test = self == .copies && !copies.contains("copies_version") ? "1" : touches(rule, in: table)
                marked += try db.changes(update(test, changed: changed), changed ? [] : args)
            }
            if version == 1 {
                for t in ["reader_rule", "reader_file"] { try db.run("DELETE FROM \(t) WHERE reader=? AND rule=?", [reader, .text(name)]) }
            } else if changed { try db.run("INSERT OR REPLACE INTO reader_rule VALUES(?,?,?)", args) }
        }
        if marked > 0 {
            if self == .search { try db.set(HistoryStore.readOnce, "0") }
            if self == .tokens { try db.run("DELETE FROM kv WHERE k='usage_coverage'") }
        }
        let lost = available ? "AND NOT EXISTS (SELECT 1 FROM \(source) f WHERE \(path)=reader_file.path AND \(checkpoint) AND \(stamp)=reader_file.stamp)" : ""
        try db.run("DELETE FROM reader_file WHERE reader=? \(lost)", [reader])
    }

    private func update(_ test: String, changed: Bool) -> String {
        // The index on versions starts with place. Give SQLite one small list to index by id for the whole pass.
        let versions = self == .copies && test != "1" ?
            "WITH copies_version AS MATERIALIZED (SELECT id,kind,provider FROM main.copies_version) " : ""
        let sql = versions + "UPDATE \(source) AS f SET \(mark) WHERE "
        if changed {
            let has = self == .tokens ? "(f.size<>-2 OR f.mark IS NOT NULL)" : checkpoint
            return sql + has + " AND (\(test))"
        }
        // SQLite can reorder AND and open every blob. CASE checks the stamp first, even for a partial read.
        return sql + """
            \(checkpoint) AND CASE WHEN EXISTS (SELECT 1 FROM reader_file r
              WHERE r.reader=? AND r.path=\(path) AND r.rule=? AND r.version=? AND r.stamp=\(stamp))
              THEN 0 ELSE \(test) END
            """
    }

    /// The search task is detached, so what prepare found is asked of this program's own connection. Another program may have raised a rule since.
    static func saved(_ reader: Self, _ path: Database.Value, _ db: isolated Database) throws {
        let id = Database.Value.text(reader.rawValue)
        for row in try db.run("SELECT rule,version FROM reader_running WHERE reader=?", [id]) {
            guard let name = row["rule"]?.string, let version = row["version"] else { continue }
            let rule = ReaderRules.builtIn.first { $0.name == name }
            let test = reader.touches(rule, in: ReaderRules.builtIn)
            try db.run("INSERT OR REPLACE INTO reader_file SELECT ?,\(reader.path),?,?,\(reader.stamp) FROM \(reader.source) f WHERE \(reader.path)=? AND (\(test))",
                       [id, .text(name), version, path])
        }
    }
}
