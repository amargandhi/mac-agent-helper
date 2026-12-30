import Foundation
import HelperCore
@testable import HistoryKit

/// The old search, one combination at a time. Only the matches matter here.
extension HistoryEngine {
    func pastReference(_ q: String, project: String?, skip: String?, limit: Int) async throws -> [PastChat] {
        let words = Self.stems(q); guard !words.isEmpty, limit > 0 else { return [] }
        try await prepare(); let mac = await context.config.value.macID
        let wanted: String?
        if let project { wanted = try await context.db.reading { try ProjectNames.word(project, $0) } } else { wanted = nil }
        var out: [PastChat] = [], seen: Set<String> = skip.map { [$0] } ?? []
        let told = try await context.db.reading { try Self.reports(words, $0) }
        for n in stride(from: words.count, through: SearchText.needsMore(q) ? (words.count + 2) / 3 : max(1, (words.count + 1) / 2), by: -1) {
            let question = [Self.choose(n, of: words).map { $0.flatMap(SearchText.words) }]
            // Ranked in the index, then joined: one chat can have many messages that match.
            let had = seen, most = limit - out.count, rows = try await context.db.reading { d in
                var new = had, best: [[String: Database.Value]] = []
                for (run, held) in told where held == n && best.count < most {
                    for row in try d.run("SELECT r.id AS run,coalesce(r.ended,r.last_seen) at,r.title,r.tool,r.project,r.path,r.ended,c.outcome,c.detail,v.value FROM history_runs r JOIN history_claims c ON c.run=r.id LEFT JOIN history_verdicts v ON v.run=r.id WHERE r.id=?", [.text(run)]) where new.insert(run).inserted { if let r = try Self.placed(row, wanted, "", d) { best.append(r) } }
                }
                // Higher-ranked matches elsewhere can fill an entire page. Keep paging in this read transaction.
                var offset = 0
                while true {
                    try Task.checkCancellation()
                    let asked = WordIndex.history.referenceFind(question, isLoose: true, limit: 300, offset: wanted == nil ? nil : offset)
                    let matches = try d.run("""
                    SELECT r.id AS run,m.at,r.title,r.tool,r.project,r.path,r.ended,c.outcome,c.detail,v.value,m.seq,f.first FROM (\(asked.sql)) f
                    LEFT JOIN history_messages m ON m.seq=f.id LEFT JOIN history_runs r ON r.id=m.run LEFT JOIN history_claims c ON c.run=r.id LEFT JOIN history_verdicts v ON v.run=r.id
                    ORDER BY f.place,m.at DESC
                    """, asked.values)
                    for row in matches {
                        if best.count == most { return best }
                        guard let run = row["run"]?.string, new.insert(run).inserted else { continue }
                        let excerpt = try WordIndex.history.referenceExcerpt(row["seq"] ?? .null, isFirst: row["first"]?.int == 1, asked, d)
                        if let r = try Self.placed(row, wanted, excerpt, d) { best.append(r) }
                    }
                    if wanted == nil || matches.count < 300 || best.count == most { break }
                    offset += 300
                }
                return best
            }
            for row in rows {
                guard let run = row["run"]?.string, seen.insert(run).inserted else { continue }
                var c = PastChat(mac: mac, run: run, title: Text.safe(row["title"]?.string ?? "Untitled", max: 80), snippet: Text.safe(row["excerpt"]?.string ?? "", max: 200), tool: row["tool"]?.string ?? "", matched: n, asked: words.count)
                c.project = row["project"]?.string; c.at = row["at"]?.double.map(Date.init(timeIntervalSince1970:)); c.ended = row["ended"]?.double.map(Date.init(timeIntervalSince1970:)); c.claim = row["outcome"]?.string; c.verdict = row["value"]?.string
                out.append(c); if out.count == limit { return out }
            }
        }
        return out
    }
    private static func choose(_ n: Int, of a: [String]) -> [[String]] {
        if n == 0 { return [[]] }; guard a.count >= n else { return [] }; if a.count == n { return [a] }
        return choose(n - 1, of: Array(a.dropFirst())).map { [a[0]] + $0 } + choose(n, of: Array(a.dropFirst()))
    }
}

private extension WordIndex {
    var fts: String { name + "_fts" }; var words: String { name + "_words" }; var due: String { name + "_words_due" }
    func referenceFind(_ q: Question, isLoose: Bool = false, limit: Int, offset: Int? = nil) -> Asked {
        func all(_ f: (SearchText.Word) -> String) -> String { q.map { "(" + $0.map { "(" + $0.map(f).joined(separator: " AND ") + ")" }.joined(separator: " OR ") + ")" }.joined(separator: " AND ") }
        let words = Array(q.joined().joined()), new = Database.Value.text(all { "\"\($0.text)\"" + (isLoose || $0.signs == 1 ? "*" : "") }), star = isLoose ? "*" : "", waits = "(SELECT id FROM \(due))"
        // It knows no emoji, and would pass over that word.
        let first = words.contains { !$0.text.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) } ? nil : all { $0.isASCII ? "\"\(SearchText.folded($0.text))\"\(star)" : "(\"\($0.text)\"\(star) OR \"\(SearchText.folded($0.text))\"\(star))" }
        let second = "SELECT rowid AS id,rank AS place,0 AS first FROM \(self.words) WHERE \(self.words) MATCH ? AND rowid NOT IN \(waits)"; var sql = second, values = [new]
        // Paged searches need the same tie-break in both limits, including the first page.
        let order = offset == nil ? "" : ",id", skip = offset ?? 0
        if let first, words.allSatisfy(\.isASCII) {
            // Plain English: just what the first index says, in its order, and what only the second knows, such as a name in a Chinese sentence.
            sql = "SELECT id,place,1 AS first FROM (SELECT rowid AS id,rank AS place FROM \(fts) WHERE \(fts) MATCH ? ORDER BY rank\(order) LIMIT \(limit + skip)) UNION ALL \(second) AND rowid NOT IN (SELECT rowid FROM \(fts) WHERE \(fts) MATCH ?)"; values = [.text(first), new, .text(first)]
        } else if let first {
            sql += " UNION ALL SELECT rowid,rank,1 FROM \(fts) WHERE \(fts) MATCH ? AND (rowid IN \(waits) OR NOT EXISTS (SELECT 1 FROM \(self.words)_docsize z WHERE z.id=\(fts).rowid))"; values.append(.text(first))
        }
        return Asked(sql: "SELECT id,place,first FROM (\(sql)) ORDER BY place\(order) LIMIT \(limit) OFFSET \(skip)", values: values, first: first, words: Array(Set(words.map(\.text))), isLoose: isLoose)
    }
    /// The part of a message that says it. SQLite makes it for its own cutter; the second index holds no text to make it from.
    func referenceExcerpt(_ id: Database.Value, isFirst: Bool, _ q: Asked, _ db: isolated Database) throws -> String {
        if isFirst, let m = q.first { return try db.run("SELECT snippet(\(fts),0,'','',' … ',22) e FROM \(fts) WHERE \(fts) MATCH ? AND rowid=?", [.text(m), id]).first?["e"]?.string ?? "" }
        return SearchText.excerpt(try db.run("SELECT body FROM \(fts) WHERE rowid=?", [id]).first?["body"]?.string ?? "", q.words, isLoose: q.isLoose)
    }
}
