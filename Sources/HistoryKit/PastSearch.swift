import Darwin
import Foundation
import HelperCore

extension HistoryEngine: PastSearching {
    static let common: Set<String> = ["a", "an", "and", "are", "as", "at", "be", "been", "before", "by", "can", "did", "do", "does", "done", "for", "from", "has", "have", "how", "i", "in", "into", "is", "it", "its", "my", "not", "of", "on", "or", "our", "over", "so", "that", "the", "then", "there", "this", "to", "up", "was", "we", "were", "what", "when", "why", "will", "with", "you"]
    /// The words that say what it is about, each cut to its stem so that "signing" also finds "signed". English endings are only cut from words
    /// in plain letters. Other languages lose a part of a longer word, and signs that are written without gaps are cut where macOS sees a word.
    /// `most`: how many of them. `only`: none when every word is a common one.
    static func stems(_ q: String, most: Int = 7, only: Bool = false) -> [String] {
        let all = SearchText.words(q).flatMap { $0.isSigns ? WordIndex.parts($0.text) : [$0] }
        let telling = all.filter { !common.contains($0.text.lowercased()) && $0.signs != 1 }, words = telling.isEmpty && !only ? all : telling
        var out: [String] = []
        for w in words { var s = w.isSigns ? w.text : w.isASCII ? w.text.lowercased() : WordIndex.shorter(SearchText.folded(w.text))
            if w.isASCII { for end in ["ing", "ed", "es", "s", "e"] where s.count - end.count >= 4 && s.hasSuffix(end) { s = String(s.dropLast(end.count)); break } }
            if w.signs > 2, let last = s.unicodeScalars.last?.value, (0xAC00...0xD7A3).contains(last) { s = String(s.dropLast()) }      // 누수를 is 누수 with an ending
            if !out.contains(s) { out.append(s) } }
        return Array(out.prefix(most))
    }
    /// The best chats first: those where all the words are in one message, then one word fewer, down to half of them. `common` is only known for
    /// English, so in another language it goes on to a third: there the words that say little are still among those that are counted.
    public func past(_ q: String, project: String?, skip: String?, limit: Int) async throws -> [PastChat] { try await past(q, project: project, skip: skip, limit: limit, page: Self.rankPage) }
    // The index cuts pages before sorting equal ranks by time. Changing this width changes the answer.
    private static let rankPage = 300
    /// `page` only limits the first look, never the width of a ranked page.
    func past(_ q: String, project: String?, skip: String?, limit: Int, page: Int) async throws -> [PastChat] {
        let words = Self.stems(q); guard !words.isEmpty, limit > 0 else { return [] }
        try await prepare(); let wasSkipped = await readForAnswer(), db = try await usageCounter().store.side.open(context.db)
        var (chats, paths) = try await past(words, isLonger: SearchText.needsMore(q), project: project, skip: skip, limit: limit, page: page, db)
        if chats.isEmpty, await readAfterMiss(wasSkipped) { (chats, paths) = try await past(words, isLonger: SearchText.needsMore(q), project: project, skip: skip, limit: limit, page: page, db) }
        return try await sayGone(chats, paths)
    }
    private func past(_ words: [String], isLonger: Bool, project: String?, skip: String?, limit: Int, page: Int, _ db: Database) async throws -> ([PastChat], [String: String]) {
        let mac = await context.config.value.macID
        let k = words.count, lowest = isLonger ? (k + 2) / 3 : max(1, (k + 1) / 2), stems = words.map(SearchText.words)
        return try await db.reading { d -> ([PastChat], [String: String]) in
            let wanted = try project.map { try ProjectNames.word($0, d) }, place = try wanted.map { try Self.inProject($0, d) }
            if place?.isEmpty == true { return ([], [:]) }
            let width = Self.rankPage, probe = max(1, min(page, width))
            var runs: String?
            var out: [PastChat] = [], paths: [String: String] = [:], seen: Set<String> = skip.map { [$0] } ?? []
            let told = try Self.reports(words, d)
            func take(_ found: [String: Database.Value], _ n: Int, _ asked: WordIndex.Asked?, _ d: isolated Database) throws {
                guard let run = found["run"]?.string, !seen.contains(run) else { return }
                // A page can be hundreds of hits in one chat. Load the title, path and
                // report only once, after ranking and the repeated-chat check.
                var candidate = found
                if asked != nil {
                    guard let details = try d.run("""
                        SELECT r.title,r.tool,r.project,r.path,r.ended,c.outcome,c.detail
                        FROM history_runs r LEFT JOIN history_claims c ON c.run=r.id WHERE r.id=?
                        """, [.text(run)]).first else { return }
                    candidate.merge(details) { _, value in value }
                }
                seen.insert(run)
                guard let row = try Self.placed(candidate, wanted, try asked.map { try WordIndex.history.excerpt(found["seq"] ?? .null, isFirst: found["first"]?.int == 1, $0, d) } ?? "", d) else { return }
                var c = PastChat(mac: mac, run: run, title: Text.safe(row["title"]?.string ?? "Untitled", max: 80), snippet: Text.safe(row["excerpt"]?.string ?? "", max: 200), tool: row["tool"]?.string ?? "", matched: n, asked: k)
                c.project = row["project"]?.string; c.at = row["at"]?.double.map(Date.init(timeIntervalSince1970:)); c.ended = row["ended"]?.double.map(Date.init(timeIntervalSince1970:)); c.claim = row["outcome"]?.string
                paths[run] = row["path"]?.string; out.append(c)
            }
            let shown = "SELECT m.run,m.at,f.id seq,f.first"
            let joins = "LEFT JOIN history_messages m ON m.seq=f.id"
            let order = "f.place,m.at DESC,f.id"
            // Keep the original MATCH for each threshold. Messages with more than n stems
            // also occupy places on this page, even when their chats have already been shown.
            func ranked(_ n: Int, limit: Int) -> WordIndex.Asked {
                WordIndex.history.find([Self.combinations(n, of: stems[...])], isLoose: true, limit: limit, byID: wanted != nil)
            }
            // Number all hits before removing other projects, missing runs or repeated chats.
            // Sorting by time first can move the first hit of page two ahead of page one.
            func remaining(_ n: Int, _ d: isolated Database) throws {
                try Task.checkCancellation()
                if let place, runs == nil { runs = try Self.runs(of: place, d) }
                if runs == "[]" { return }
                let asked = ranked(n, limit: -1)
                let filter = runs == nil ? "" : "WHERE m.run IN (SELECT value FROM json_each(?))"
                var values = asked.values
                if let runs { values.append(.text(runs)) }
                values.append(.int(Int64(min(limit, 1 << 30) + seen.count)))
                let rows = try d.run("""
                    WITH pages AS (
                      SELECT *, (row_number() OVER (ORDER BY place,id)-1)/\(width) AS batch FROM (\(asked.sql))
                    ), best AS (
                      SELECT f.*,row_number() OVER (PARTITION BY m.run ORDER BY f.batch,\(order)) AS choice
                      FROM pages f JOIN history_messages m ON m.seq=f.id \(filter)
                    )
                    \(shown) FROM best f \(joins) JOIN history_runs h ON h.id=m.run
                    WHERE f.choice=1 ORDER BY f.batch,\(order) LIMIT ?
                    """, values)
                for row in rows { try take(row, n, asked, d); if out.count == limit { return } }
            }
            var overflow: [Int] = []
            var partial: [[String: Database.Value]]?
            for n in stride(from: k, through: lowest, by: -1) {
                try Task.checkCancellation()
                for (run, held) in told where held == n && !seen.contains(run) {
                    if let row = try d.run("SELECT r.id AS run,coalesce(r.ended,r.last_seen) at,r.title,r.tool,r.project,r.path,r.ended,c.outcome,c.detail FROM history_runs r JOIN history_claims c ON c.run=r.id WHERE r.id=?", [.text(run)]).first { try take(row, n, nil, d); if out.count == limit { break } }
                }
                if out.count == limit { break }
                // When every candidate fits, each message first qualifies at its own count.
                // Only one combination matches there, with the same phrases in the same order.
                if n == k - 1, n > lowest, stems.allSatisfy({ $0.count == 1 }) {
                    let candidates = WordIndex.history.several(stems, least: lowest)
                    let rows = try d.run("""
                        \(shown),f.held FROM (SELECT * FROM (\(candidates.sql)) LIMIT \(probe + 1)) f \(joins)
                        ORDER BY f.held DESC,\(order)
                        """, candidates.values)
                    if rows.count <= probe { partial = rows }
                }
                let asked = ranked(n, limit: width)
                if let partial {
                    for row in partial where row["held"]?.int == Int64(n) { try take(row, n, asked, d); if out.count == limit { break } }
                } else {
                    let sql = "\(shown) FROM (\(asked.sql)) f \(joins) ORDER BY \(order)"
                    let rows = try d.run("\(sql) LIMIT \(probe)", asked.values)
                    for row in rows { try take(row, n, asked, d); if out.count == limit { break } }
                    if out.count < limit, rows.count == probe {
                        if wanted != nil {
                            try remaining(n, d)
                        } else {
                            // Finish this page before moving to the next match count.
                            let tail: [[String: Database.Value]] = probe == width ? [] : try d.run("\(sql) LIMIT -1 OFFSET \(probe)", asked.values)
                            for row in tail { try take(row, n, asked, d); if out.count == limit { break } }
                            if rows.count + tail.count == width { overflow.append(n) }
                        }
                    }
                }
                if out.count == limit { break }
            }
            // Without a project the old search only read one page at each threshold.
            // Fill spare slots after its entire answer, so a busy chat cannot hide another.
            for n in overflow where out.count < limit { try remaining(n, d) }
            return (out, paths)
        }
    }
    private static func combinations(_ n: Int, of stems: ArraySlice<[SearchText.Word]>) -> [[SearchText.Word]] {
        if n == 0 { return [[]] }
        guard stems.count >= n, let first = stems.first else { return [] }
        if n == stems.count { return [stems.flatMap { $0 }] }
        let rest = stems.dropFirst()
        return combinations(n - 1, of: rest).map { first + $0 } + combinations(n, of: rest)
    }
    /// Where a project is found: its names in the counts, and its names in the index of chats, for those that are not counted.
    private struct InProject { var ids = "[]", names: [String] = []; var isEmpty: Bool { ids == "[]" && names.isEmpty } }
    /// The names are compared as `placed` does.
    private static func inProject(_ wanted: String, _ d: isolated Database) throws -> InProject {
        // Every chat has a name in this table too. Two that are plain English are compared by SQLite, which is far quicker.
        let isPlain = wanted.utf8.allSatisfy { (32..<127).contains($0) }; var out = InProject()
        func same(_ s: String?) -> Bool { s?.caseInsensitiveCompare(wanted) == .orderedSame }
        let ids = try d.run("SELECT id,text FROM usage_name" + (isPlain ? " WHERE text=? COLLATE NOCASE OR text GLOB '*[^ -~]*'" : ""), isPlain ? [.text(wanted)] : []).compactMap { same($0["text"]?.string) ? $0["id"]?.int : nil }
        out.names = try d.run("SELECT DISTINCT project FROM history_runs WHERE project IS NOT NULL").compactMap { $0["project"]?.string }.filter(same)
        out.ids = try list(ids); return out
    }
    private static func runs(of p: InProject, _ d: isolated Database) throws -> String {
        // A request can still identify the run and project when its chat name is absent.
        try d.run("""
            SELECT json_group_array(run) runs FROM (
              SELECT text run FROM usage_name WHERE id IN (SELECT DISTINCT run FROM usage_request WHERE \(ProjectTables.place) IN (SELECT value FROM json_each(?1)))
              UNION ALL SELECT id FROM history_runs r WHERE project IN (SELECT value FROM json_each(?2)) AND NOT EXISTS (SELECT 1 FROM usage_request WHERE run=(SELECT id FROM usage_name WHERE text=r.id)))
            """, [.text(p.ids), .text(try list(p.names))]).first?["runs"]?.string ?? "[]"
    }
    private static func list(_ a: some Encodable) throws -> String { String(decoding: try JSONEncoder().encode(a), as: UTF8.self) }
    /// The row of one chat with its project and the words to quote. nil: it is not in the project that was asked for.
    static func placed(_ found: [String: Database.Value], _ wanted: String?, _ excerpt: @autoclosure () throws -> String, _ d: isolated Database) throws -> [String: Database.Value]? {
        var row = found; guard let run = row["run"]?.string else { return nil }
        // One indexed lookup per candidate chat, even if many of its messages matched.
        // A chat can have requests in several folders. Only uncounted chats fall back to the index.
        let places = try d.run("""
            SELECT DISTINCT n.text place FROM usage_request u LEFT JOIN usage_name n ON n.id=\(ProjectTables.place)
            WHERE u.run=(SELECT id FROM usage_name WHERE text=?) LIMIT \(wanted == nil ? 1 : -1)
            """, [.text(run)])
        let names = places.isEmpty ? [row["project"]?.string].compactMap { $0 } : places.compactMap { $0["place"]?.string }
        let shown: String?
        if let wanted {
            guard let match = names.first(where: { $0.caseInsensitiveCompare(wanted) == .orderedSame }) else { return nil }
            shown = match
        } else { shown = names.first }
        if let shown { row["project"] = .text(try ProjectNames.title(shown, d)) }
        // Most chats of Claude Code have no title of their own. They have the same name here as in `runs`.
        if row["title"]?.string?.isEmpty != false, let name = try RunTitles.find([run], d)[run] { row["title"] = .text(name) }
        if let detail = row["detail"]?.string, !detail.isEmpty { row["excerpt"] = .text(detail) }
        else { row["excerpt"] = .text(try telling(row, excerpt(), d)) }
        return row
    }
    /// Chats by what their agent reported at the end, and how many of the words are in that report and the title. The report is not in the index of messages.
    static func reports(_ words: [String], _ d: isolated Database) throws -> [(run: String, held: Int)] {
        // Otherwise SQLite can walk every run in last_seen order looking for the first report.
        guard try !d.run("SELECT 1 FROM history_claims LIMIT 1").isEmpty else { return [] }
        var out: [(run: String, held: Int)] = []
        for r in try d.run("SELECT c.run,c.detail,r.title FROM history_claims c JOIN history_runs r ON r.id=c.run WHERE c.detail<>'' ORDER BY r.last_seen DESC LIMIT 5000") {
            guard let run = r["run"]?.string, let detail = r["detail"]?.string else { continue }
            func has(_ text: String) -> Set<String> {
                let t = SearchText.folded(text), parts = t.split { !$0.isLetter && !$0.isNumber }
                return Set(words.filter { w in w.utf8.allSatisfy { $0 < 0x80 } ? parts.contains { $0.hasPrefix(w) } : t.contains(w) })
            }
            let said = has(detail); if !said.isEmpty { out.append((run, said.union(has(r["title"]?.string ?? "")).count)) }
        }
        return out
    }
    /// What the agent reported, else the words that were found. When those only say the title again, the last thing that was answered in the chat,
    /// and of the last few answers one that says something, not "Nothing is left."
    private static func telling(_ row: [String: Database.Value], _ e: String, _ d: isolated Database) throws -> String {
        let a = e.trimmingCharacters(in: CharacterSet(charactersIn: " …")).lowercased(), t = (row["title"]?.string ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " …")).lowercased()
        guard !a.isEmpty, !t.isEmpty, a.hasPrefix(t.prefix(40)) || t.hasPrefix(a.prefix(40)), let run = row["run"] else { return e }
        let last = try d.run("SELECT f.body FROM (SELECT seq,at FROM history_messages WHERE run=? AND kind='answer' ORDER BY at DESC,seq DESC LIMIT 6) m JOIN history_fts f ON f.rowid=m.seq ORDER BY length(f.body)>=40 DESC,m.at DESC,m.seq DESC LIMIT 1", [run]).first?["body"]?.string
        return last.map { $0.isEmpty ? e : $0 } ?? e
    }
    /// Also false when a chat of the last day has waited for over two minutes, before every chat was looked at once since the start, and while new lines cannot be saved. The newest are always on their way.
    public func pastRead() async throws -> Bool {
        try await prepare(); guard try await context.db.get(HistoryStore.readOnce) == "1", try await context.db.get(HistoryStore.gaps) != "1", try await WordIndex.history.isDone(context.db) else { return false }
        return try await !isLate()
    }
    public func pastGaps() async throws -> [PastGap] {
        try await prepare(); let out = try await leftOut(), known = out.contains { $0.kind == .files }
        // A file that could not be read is said as that, once the walk that met it is over.
        if try await context.db.get(HistoryStore.gaps) == "1", !known { return [PastGap(.reading, 0)] + out }
        guard try await context.db.get(HistoryStore.readOnce) == "1", try await WordIndex.history.isDone(context.db) else { return [PastGap(.reading, 0)] + out }
        return (try await isLate() ? [PastGap(.reading, 0)] : []) + out
    }
    /// Counted at the end of the last walk.
    func leftOut() async throws -> [PastGap] {
        let n = (try await context.db.get(HistoryStore.left) ?? "").split(separator: " ").map { Int($0) ?? 0 }; guard n.count == 3 else { return [] }
        return zip([PastGap.Kind.files, .parts, .gone], n).compactMap { $1 > 0 ? PastGap($0, $1) : nil }
    }
    private func isLate() async throws -> Bool {
        if !readSinceStart || cannotRead || isReadingLong { return true }; if await usageCounter().cannotSave { return true }
        let late = try await notRead().filter { Date().timeIntervalSince1970 - $0.modified > 120 && Clean.canRead($0.url) }.map(\.url.path); return late.isEmpty ? false : !Set(late).isSubset(of: await gone(late))
    }
    /// The files that are certainly not there any more. One whose drive is away or does not answer is not known to be gone.
    private func gone(_ paths: [String]) async -> Set<String> { await folders.ask("originals", within: 1, patient: false) { Set(paths.filter(Self.isGone)) } ?? [] }
    static func isGone(_ path: String) -> Bool {
        var s = stat(); if lstat(path, &s) == 0 || errno != ENOENT && errno != ENOTDIR { return false }
        var p = (path as NSString).deletingLastPathComponent
        while p.count > 1 { if lstat(p, &s) == 0 { return stat(p, &s) == 0 }; let up = (p as NSString).deletingLastPathComponent; if up == "/Volumes" { return false }; p = up }      // a link that leads nowhere, or a drive that is not connected
        return true
    }
    /// The ID of a chat whose original has gone opens nothing, so that is said, with its saved copy when there is one.
    private func sayGone(_ chats: [PastChat], _ paths: [String: String]) async throws -> [PastChat] {
        let lost = await gone(Array(paths.values)); guard !lost.isEmpty else { return chats }; var out = chats
        for i in out.indices { guard let p = paths[out[i].run], lost.contains(p) else { continue }
            // Codex moves a chat it archives. Its new place is known before it is read again.
            let elsewhere = try await context.db.run("SELECT path FROM usage_file WHERE path<>?1 AND substr(path,-length(?2))=?2", [.text(p), .text("/" + (p as NSString).lastPathComponent)]).compactMap { $0["path"]?.string }
            if await gone(elsewhere).count < elsewhere.count { continue }; out[i].gone = true; (out[i].saved, out[i].savedIn) = try await copy(of: out[i].run, p) }
        return out
    }
    /// The newest checked copy of a chat, by the ID the copies give it: the session's, or the name of its file. A Mac whose name was taken in that folder has six letters after it.
    private func copy(of run: String, _ path: String) async throws -> (String?, String?) {
        guard let db = await ready() else { return (nil, nil) }
        let r = try await db.run("SELECT id,place FROM copies_version WHERE chat IN (?1,?2) AND (mac=?3 OR mac GLOB ?3||'-??????') AND \(Self.sound()) ORDER BY \(Self.copyOrder) LIMIT 1", [.text(run), .text(((path as NSString).lastPathComponent as NSString).deletingPathExtension), .text(await context.config.value.macID)]).first
        return (r?["id"]?.string, r?["place"]?.string)
    }
}
