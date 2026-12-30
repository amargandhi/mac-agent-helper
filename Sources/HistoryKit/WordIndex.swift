import Foundation
import HelperCore
import Synchronization

/// A second index beside the first, for texts that SQLite's own cutter gets wrong: every message with more than plain English letters in it.
/// It holds no text, only where words are, so what was said is kept once. The first index and an older helper know nothing of it.
///
/// `_due` is the list of messages to look at (again). A plain trigger fills it, which an older helper runs too, so whatever it adds, changes or
/// removes meanwhile is put right later. The first time, everything is on it. Work can stop anywhere: a message leaves the list in the same step
/// in which it is indexed. Until then the first index answers for it, as before.
struct WordIndex: Sendable {
    let name: String, rows: String
    static let history = WordIndex(name: "history", rows: "history_messages"), copies = WordIndex(name: "copies", rows: "copies_text")
    private static let version = "1"              // raise it when words are cut differently
    private var fts: String { name + "_fts" }; private var words: String { name + "_words" }; private var due: String { name + "_words_due" }
    /// Every word that each of the two holds, as a table of one connection. SQLite reads it from the index.
    var lists: [String] { [words, fts].map { "CREATE VIRTUAL TABLE IF NOT EXISTS temp.\($0)_vocab USING fts5vocab(main,\($0),row)" } }

    func prepare(_ db: Database) async throws {
        guard try await db.get(words) != Self.version else { return }
        try await db.transaction { d in
            try d.run("DROP TABLE IF EXISTS \(words)")
            try d.run("CREATE VIRTUAL TABLE \(words) USING fts5(body,content='',contentless_delete=1,tokenize='\(SearchText.name)')")
            try d.run("CREATE TABLE IF NOT EXISTS \(due)(id INTEGER PRIMARY KEY)")
            // Not OR IGNORE: the rule of the statement that fires a trigger would take its place.
            for (when, row) in [("INSERT", "new"), ("UPDATE", "new"), ("DELETE", "old")] { try d.run("CREATE TRIGGER IF NOT EXISTS \(words)_\(when.lowercased()) AFTER \(when) ON \(rows) BEGIN INSERT INTO \(due) VALUES(\(row).seq) ON CONFLICT DO NOTHING; END") }
            try d.run("INSERT OR IGNORE INTO \(due) SELECT seq FROM \(rows)"); try d.set(words, Self.version)
        }
    }
    func isDone(_ db: Database) async throws -> Bool { try await db.run("SELECT 1 x FROM \(due) LIMIT 1").isEmpty }
    /// One small step, the newest first, so that no other work waits long. False when nothing was left.
    func step(_ db: Database, _ n: Int = 64) async throws -> Bool {
        try await db.atomically { d in
            // The content table stores the first index's original text. Read small bodies
            // together. octet_length reads the record header, so one huge chat cannot
            // make us fetch a whole batch of huge messages before the byte check.
            var left = n < 0 ? Int.max : n, read = 0, worked = false
            while left > 0, read <= 1 << 20 {
                let count = min(128, left)
                let batch = try d.run("""
                    SELECT q.id, z.id AS indexed, octet_length(c.c0)>8192 AS large,
                           CASE WHEN octet_length(c.c0)<=8192 THEN c.c0 END AS body
                    FROM \(due) q LEFT JOIN \(fts)_content c ON c.id=q.id
                    LEFT JOIN \(words)_docsize z ON z.id=q.id
                    ORDER BY q.id DESC LIMIT ?
                    """, [.int(Int64(count))])
                guard !batch.isEmpty else { break }
                var last = Database.Value.null
                for row in batch {
                    guard let id = row["id"] else { throw Database.SQLError(description: "Missing message number in the search queue.") }
                    let body = row["large"]?.int == 1
                        ? try d.run("SELECT body FROM \(fts) WHERE rowid=?", [id]).first?["body"]?.string
                        : row["body"]?.string
                    if row["indexed"]?.int != nil { try d.run("DELETE FROM \(words) WHERE rowid=?", [id]) }
                    if let body, SearchText.needsMore(body) { try d.run("INSERT INTO \(words)(rowid,body) VALUES(?,?)", [id, .text(body)]) }
                    last = id; left -= 1; read += body?.utf8.count ?? 0
                    if read > 1 << 20 { break }
                }
                // Exactly the newest prefix, including deleted messages. No writer can
                // add to it between the read and this delete in the same transaction.
                try d.run("DELETE FROM \(due) WHERE id>=?", [last])
                worked = true
                if batch.count < count { break }
            }
            return worked
        }
    }
    /// All that waits, with a rest after each step. True when nothing is left.
    func work(_ db: Database, until end: Double, rest: Double) async throws -> Bool {
        var pace = Pace(rest: rest, end: end)
        while !Task.isCancelled, ProcessInfo.processInfo.systemUptime < end { guard try await step(db) else { return true }; await pace.breathe() }
        return try await isDone(db)
    }

    /// `sql` gives the messages that say it as `id`, `place` (the lower, the better) and `first`: 1 when it was the first index that found it.
    struct Asked: Sendable { var sql: String, values: [Database.Value], first: String?, words: [String], isLoose: Bool }
    /// Everything that must be there, each with the ways to say it, one of which is enough. A way is a list of words that must all be there.
    typealias Question = [[[SearchText.Word]]]
    /// `isLoose`: words that only have to begin like this.
    func find(_ q: Question, isLoose: Bool = false, limit: Int, byID: Bool = false) -> Asked {
        func all(_ f: (SearchText.Word) -> String) -> String { q.map { "(" + $0.map { "(" + $0.map(f).joined(separator: " AND ") + ")" }.joined(separator: " OR ") + ")" }.joined(separator: " AND ") }
        let words = Array(q.joined().joined()), new = Database.Value.text(all { "\"\($0.text)\"" + (isLoose || $0.signs == 1 ? "*" : "") }), star = isLoose ? "*" : "", waits = "(SELECT id FROM \(due))"
        // It knows no emoji, and would pass over that word.
        let first = words.contains { !$0.text.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) } ? nil : all { $0.isASCII ? "\"\(SearchText.folded($0.text))\"\(star)" : "(\"\($0.text)\"\(star) OR \"\(SearchText.folded($0.text))\"\(star))" }
        let second = "SELECT rowid AS id,rank AS place,0 AS first FROM \(self.words) WHERE \(self.words) MATCH ? AND rowid NOT IN \(waits)"; var sql = second, values = [new]
        // Project searches cut pages by rank and message number in both limits.
        let order = byID ? ",id" : ""
        if let first, words.allSatisfy(\.isASCII) {
            // Plain English: just what the first index says, in its order, and what only the second knows, such as a name in a Chinese sentence.
            sql = "SELECT id,place,1 AS first FROM (SELECT rowid AS id,rank AS place FROM \(fts) WHERE \(fts) MATCH ? ORDER BY rank\(order) LIMIT \(limit)) UNION ALL \(second) AND rowid NOT IN (SELECT rowid FROM \(fts) WHERE \(fts) MATCH ?)"; values = [.text(first), new, .text(first)]
        } else if let first {
            sql += " UNION ALL SELECT rowid,rank,1 FROM \(fts) WHERE \(fts) MATCH ? AND (rowid IN \(waits) OR NOT EXISTS (SELECT 1 FROM \(self.words)_docsize z WHERE z.id=\(fts).rowid))"; values.append(.text(first))
        }
        return Asked(sql: "SELECT id,place,first FROM (\(sql)) ORDER BY place\(order) LIMIT \(limit)", values: values, first: first, words: Array(Set(words.map(\.text))), isLoose: isLoose)
    }
    /// Each message with at least so many of the stems, and how many it holds (`held`), with one question to each index. A stem counts once, however many of its forms were found.
    /// `isJoined`: with the chat and the time of each message. `runs`: only messages of these chats, a list in JSON.
    func several(_ stems: [[SearchText.Word]], least: Int, runs: String? = nil, isJoined: Bool = false) -> Asked {
        let all = least == stems.count, question = stems.flatMap { $0 }, ascii = question.allSatisfy(\.isASCII)
        let waits = "(SELECT id FROM \(due))", project = runs == nil ? "m.run IS NOT NULL" : "m.run IN (SELECT value FROM json_each(?1))"
        var values: [Database.Value] = runs.map { [.text($0)] } ?? [], first: String?
        func bind(_ v: Database.Value) -> String { values.append(v); return "?\(values.count)" }
        func matches(_ table: String, old: Bool, filter: String) -> String {
            var groups = Data()
            let match = stems.enumerated().map { i, stem in
                let parts = stem.enumerated().map { j, w in
                    let forms = old ? (w.isASCII ? [SearchText.folded(w.text)] : [w.text, SearchText.folded(w.text)]) : [w.text]
                    if !all { for _ in forms { groups.append(UInt8(i)); groups.append(UInt8(j)) } }
                    let part = forms.map { "\"\($0)\"*" }.joined(separator: " OR ")
                    return forms.count == 1 ? part : "(\(part))"
                }
                return "(" + parts.joined(separator: " AND ") + ")"
            }.joined(separator: all ? " AND " : " OR ")
            if old { first = match }
            // CASE keeps SQLite from counting phrases before it has checked the message.
            let held = all ? "\(stems.count)" : "helper_held(\(table),\(bind(.blob(groups))))"
            let enough = !isJoined ? all ? "" : " AND held>=\(least)" : all ? " AND \(project)" : " AND CASE WHEN \(project) THEN held>=\(least) END"
            return """
                SELECT \(table).rowid id\(isJoined ? ",m.run,m.at" : ""),\(table).rank place,\(old ? 1 : 0) first,\(held) held
                FROM \(table)\(isJoined ? " CROSS JOIN \(rows) m ON m.seq=\(table).rowid" : "") WHERE \(table) MATCH \(bind(.text(match)))\(filter)\(enough)
                """
        }
        var sql = matches(words, old: false, filter: " AND \(words).rowid NOT IN \(waits)")
        if question.allSatisfy({ $0.text.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) }) {
            let old = matches(fts, old: true, filter: ascii ? "" : " AND (\(fts).rowid IN \(waits) OR NOT EXISTS (SELECT 1 FROM \(words)_docsize z WHERE z.id=\(fts).rowid))")
            // For plain English the first index wins a tie, even if the second ranks the message higher.
            if ascii { sql = """
                WITH original AS MATERIALIZED (\(old))
                SELECT * FROM original UNION ALL
                SELECT b.* FROM (\(sql)) b LEFT JOIN original a ON a.id=b.id WHERE a.id IS NULL OR a.held<b.held
                """ }
            else { sql += " UNION ALL " + old }
        }
        return Asked(sql: sql, values: values, first: first, words: Array(Set(question.map(\.text))), isLoose: true)
    }
    /// The part of a message that says it. SQLite makes it for its own cutter; the second index holds no text to make it from.
    func excerpt(_ id: Database.Value, isFirst: Bool, _ q: Asked, _ db: isolated Database) throws -> String {
        if isFirst, let m = q.first { return try db.run("SELECT snippet(\(fts),0,'','',' … ',22) e FROM \(fts) WHERE \(fts) MATCH ? AND rowid=?", [.text(m), id]).first?["e"]?.string ?? "" }
        return SearchText.excerpt(try db.run("SELECT body FROM \(fts) WHERE rowid=?", [id]).first?["body"]?.string ?? "", q.words, isLoose: q.isLoose)
    }
    // Widening a miss walks a whole script in each vocabulary. Retain only the
    // last small list of alternative terms per table, never messages or ranked hits.
    // The connection can be the writer (copies) or a read-only side connection.
    private final class Vocabulary: Sendable {
        struct Entry: Sendable {
            weak var connection: Database?
            let version: Int64, writes: Int64, schema: Int64
            let patterns: [Data], terms: [[String]]
        }
        let last = Mutex<[String: Entry]>([:])
    }
    private let vocabulary = Vocabulary()

    private func alternatives(_ table: String, from: String, to: String, cuts: [String], _ db: isolated Database) throws -> [[String]] {
        // Check inside the same read snapshot as the scan. data_version only
        // counts other connections, total_changes also catches local writes.
        let version = try db.run("PRAGMA main.data_version").first?["data_version"]?.int
        let writes = try db.run("SELECT total_changes() n").first?["n"]?.int
        let schema = try db.run("PRAGMA main.schema_version").first?["schema_version"]?.int
        let args = [from, to] + cuts.map { "%" + $0 + "%" }
        // SQLite LIKE works on the exact bytes, not Swift canonical equivalence.
        let patterns = args.map { Data($0.utf8) }
        if let last = vocabulary.last.withLock({ $0[table] }), last.connection === db,
           last.version == version, last.writes == writes, last.schema == schema, last.patterns == patterns {
            return last.terms
        }
        let has = cuts.indices.map { "term LIKE ?\($0 + 3)" }
        let each = cuts.indices.map { "SELECT * FROM (SELECT \($0) i,term FROM near WHERE \(has[$0]) ORDER BY doc DESC LIMIT 12)" }
        let rows = try db.run("WITH near AS MATERIALIZED (SELECT term,doc FROM temp.\(table)_vocab WHERE term>=?1 AND term<?2 AND (\(has.joined(separator: " OR ")))) \(each.joined(separator: " UNION ALL "))", args.map(Database.Value.text))
        var terms = [[String]](repeating: [], count: cuts.count)
        var size = patterns.reduce(0) { $0 + $1.count }
        for row in rows {
            if let i = row["i"]?.int, let term = row["term"]?.string { terms[Int(i)].append(term); size += term.utf8.count }
        }
        if let version, let writes, let schema, size <= 8192 {
            let entry = Vocabulary.Entry(connection: db, version: version, writes: writes, schema: schema, patterns: patterns, terms: terms)
            vocabulary.last.withLock { $0[table] = entry }
        }
        return terms
    }

    /// What to ask next when too little was found: signs without gaps by macOS's own idea of the words in them, and words inside longer ones.
    /// Words with an ending of their own (memory is память, памяти, памятью) or something joined on (الذاكرة is "the memory") are among those.
    /// A plain English word is only looked for inside others when nothing at all was found (`isEmpty`), so English finds what it did.
    func wider(_ q: [SearchText.Word], isEmpty: Bool, _ db: Database) async throws -> Question? {
        struct Look { let at: Int, folded: String, cut: String, from: String, to: String }
        var all: Question = q.map { [[$0]] }, isWider = false, looks: [Look] = []
        for (i, w) in q.enumerated() {
            if w.isSigns { if isEmpty, w.signs > 2 { let p = Self.parts(w.text); if p.count > 1 { all[i] = [p]; isWider = true } }; continue }
            guard isEmpty || !w.isASCII, looks.count < 4 else { continue }
            let f = SearchText.folded(w.text), cut = w.isASCII ? f : Self.shorter(f); guard cut.count >= (w.isASCII ? 4 : 3), let first = cut.unicodeScalars.first?.value else { continue }
            // Only words of the same script. English is among the Latin ones.
            let from = first < 0x80 ? (cut.utf8.contains { $0 < 58 } ? "0" : "a") : String(Unicode.Scalar(first & ~0xFF).map(Character.init) ?? "a"), to = first < 0x80 ? "{" : String(Unicode.Scalar((first & ~0xFF) + 0x100).map(Character.init) ?? "{")
            looks.append(Look(at: i, folded: f, cut: cut, from: from, to: to))
        }
        // Each time all words there are gone through, an eighth of a second in a large store. So those that lie in the same part of the list are looked for together.
        var found = [Set<String>](repeating: [], count: q.count)
        for some in Dictionary(grouping: looks, by: { [$0.from, $0.to] }).values {
            let from = some[0].from, to = some[0].to, cuts = some.map(\.cut)
            for (t, list) in zip([words, fts], lists) {
                try await db.run(list)
                let terms = try await db.reading { try alternatives(t, from: from, to: to, cuts: cuts, $0) }
                for i in some.indices { found[some[i].at].formUnion(terms[i]) }
            }
        }
        for l in looks {
            // A commit is written in full in one place and by its first few digits in another.
            if q[l.at].isASCII, l.folded.utf8.count >= 32, l.folded.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) { found[l.at].formUnion((7...12).map { String(l.folded.prefix($0)) }) }
            for x in found[l.at].subtracting([l.folded]).sorted() { all[l.at].append([SearchText.Word(text: x, signs: 0)]); isWider = true }
        }
        return isWider ? all : nil
    }
    /// The words in a run of signs, as macOS sees them. Particles of one sign say little.
    static func parts(_ s: String) -> [SearchText.Word] {
        // macOS knows the words of either kind of Chinese, but not of a mix. Japanese has kana and stays as it is.
        let s = s.unicodeScalars.contains { (0x3041...0x30FF).contains($0.value) } ? s : s.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? s
        let n = s as NSString; guard let t = CFStringTokenizerCreate(nil, s as CFString, CFRange(location: 0, length: n.length), kCFStringTokenizerUnitWord, nil) else { return [] }
        var out: [SearchText.Word] = []; while CFStringTokenizerAdvanceToNextToken(t) != [] { let r = CFStringTokenizerGetCurrentTokenRange(t); out += SearchText.words(n.substring(with: NSRange(location: r.location, length: r.length))) }
        let more = out.filter { $0.signs != 1 && !$0.text.unicodeScalars.allSatisfy { (0x3041...0x309F).contains($0.value) } }; return more.isEmpty ? out : more
    }
    /// Without about a quarter of its letters: many languages change the end of a word.
    static func shorter(_ w: String) -> String { String(w.dropLast(min(3, w.count / 5))) }
}
