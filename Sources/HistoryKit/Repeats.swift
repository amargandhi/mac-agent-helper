import Foundation
import HelperCore

/// The sentences a person typed in several chats. Rules: the project’s own notes, "I keep saying".
/// A message is cut into sentences, each sentence into the stems of its telling words. The same stems are one sentence at once. Nearly the same
/// ones are only looked for among those that share one of their rarest stems, so nothing is ever compared with everything.
struct Repeats {
    static let chats = 3, days = 2, most = 20, burst = 600.0, near = 0.75
    struct Said { let at: Double, run: Int }
    private struct Sentence { var stems: [Int], isNot: Bool, words: String, at: Double, said: [Said] }
    struct Group { var words: String, at: Double, key: String, said: [(at: Double, run: Int, words: String)] }

    private var stemIDs: [String: Int] = [:], runIDs: [String: Int] = [:], places: [String: Int] = [:], all: [Sentence] = [], sent: [Int: (at: Double, run: Int)] = [:]
    private(set) var runs: [String] = [], prompts = 0

    /// One message of the person, in any order of time as long as those that are near each other come one after the other.
    mutating func add(_ message: String?, run: String, at: Double) {
        guard let message else { return }          // not kept, or a whole document: it was not looked through, so it is not counted
        prompts += 1; let r = runIDs[run] ?? { runs.append(run); runIDs[run] = runs.count - 1; return runs.count - 1 }()
        // Sent to many chats at once, it was said once. The chat it was counted for stays that one.
        let same = message.split(whereSeparator: \.isWhitespace).joined(separator: " ").hashValue
        if let s = sent[same], abs(s.at - at) <= Self.burst { sent[same] = (at, s.run); if s.run != r { return } } else { sent[same] = (at, r) }
        var had: Set<Int> = []
        for s in Self.sentences(message) {
            guard let t = Self.telling(s) else { continue }
            let key = (t.isNot ? "!" : "") + t.stems.joined(separator: " ")
            if let i = places[key] {
                guard had.insert(i).inserted else { continue }; all[i].said.append(.init(at: at, run: r))
                if at > all[i].at { all[i].at = at; all[i].words = s }
            } else {
                let ids = t.stems.map { w in stemIDs[w] ?? { let n = stemIDs.count; stemIDs[w] = n; return n }() }
                places[key] = all.count; had.insert(all.count); all.append(.init(stems: ids, isNot: t.isNot, words: s, at: at, said: [.init(at: at, run: r)]))
            }
        }
    }

    /// Every group that is in enough chats and days, the most chats first.
    func groups(_ zone: TimeZone, until end: Double = .infinity) throws -> [Group] { try grouped(zone, until: end).groups }
    /// `missed`: when the newest of the sentences was typed that there was no time left to compare. nil: all of them were.
    func grouped(_ zone: TimeZone, until end: Double = .infinity) throws -> (groups: [Group], missed: Double?) {
        var count = [Int](repeating: 0, count: stemIDs.count); for s in all { for x in s.stems { count[x] += 1 } }
        // Those said most lead. One that is nearly the same joins a leader, and never another that only joined: else a chain could lead anywhere.
        let order = all.indices.sorted { (all[$1].said.count, all[$1].at, $0) < (all[$0].said.count, all[$0].at, $1) }
        var by: [Int: [Int]] = [:], sets: [Int: Set<Int>] = [:], joined: [Int: [Int]] = [:], missed: Double?
        for (n, i) in order.enumerated() {
            if n & 255 == 0 { try Task.checkCancellation(); if ProcessInfo.processInfo.systemUptime > end { missed = order[n...].map { all[$0].at }.max(); break } }
            let mine = all[i].stems.sorted { (count[$0], $0) < (count[$1], $1) }, set = Set(mine)
            // Two that share three quarters of their stems share one of these, the rarest.
            let rare = mine.prefix(mine.count - Int((Double(mine.count) * Self.near).rounded(.up)) + 1)
            var best: (leader: Int, like: Double)?, seen: Set<Int> = []
            for x in rare { for l in (by[x] ?? []).prefix(400) where seen.insert(l).inserted && all[l].isNot == all[i].isNot {
                guard let other = sets[l], Double(min(other.count, set.count)) >= Self.near * Double(max(other.count, set.count)) else { continue }
                let both = other.intersection(set).count, like = Double(both) / Double(other.count + set.count - both); if like >= Self.near, like > best?.like ?? 0 { best = (l, like) }
            } }
            if let best { joined[best.leader]!.append(i) } else { joined[i] = [i]; sets[i] = set; for x in rare { by[x, default: []].append(i) } }
        }
        let names = Dictionary(uniqueKeysWithValues: stemIDs.map { ($1, $0) })
        let out: [Group] = joined.compactMap { l, members in
            guard members.reduce(0, { $0 + all[$1].said.count }) >= Self.chats else { return nil }
            var said: [(at: Double, run: Int, words: String)] = []; for m in members { for x in all[m].said { said.append((x.at, x.run, all[m].words)) } }
            // Two sentences of one message that are nearly the same were said once.
            said.sort { ($0.at, $0.run) > ($1.at, $1.run) }; var one: [(at: Double, run: Int, words: String)] = []; for x in said where one.last.map({ $0.at != x.at || $0.run != x.run }) ?? true { one.append(x) }
            let newest = members.max { all[$0].at < all[$1].at } ?? l
            return Group(words: all[newest].words, at: all[newest].at, key: (all[l].isNot ? "!" : "") + all[l].stems.compactMap { names[$0] }.joined(separator: " "), said: one)
        }.filter { Self.isEnough($0, zone) }.sorted(by: Self.before)
        return (out, missed)
    }
    static func isEnough(_ g: Group, _ zone: TimeZone) -> Bool { Set(g.said.map(\.run)).count >= chats && Set(g.said.map { day($0.at, zone) }).count >= days }
    static func before(_ a: Group, _ b: Group) -> Bool { (Set(a.said.map(\.run)).count, a.said.count, a.at, b.key) > (Set(b.said.map(\.run)).count, b.said.count, b.at, a.key) }
    static func day(_ at: Double, _ zone: TimeZone) -> Int { Int(((at + Double(zone.secondsFromGMT(for: Date(timeIntervalSince1970: at)))) / 86400).rounded(.down)) }

    // MARK: - One sentence

    private static let not: Set<String> = ["not", "no", "never", "dont", "doesnt", "didnt", "isnt", "cant", "cannot", "wont", "without", "nicht", "kein", "keine", "nie", "pas", "jamais", "nunca", "niet", "geen"]
    private static let signsNot = ["不", "别", "別", "没", "沒", "勿", "禁止", "ない", "ません", "ないで"]
    /// The stems of the words that say what it is about, in one fixed order. nil when there are too few or too many.
    /// "Push it" and "never push it" have the same stems, so whether it says no is kept beside them.
    static func telling(_ s: String) -> (stems: [String], isNot: Bool)? {
        let s = s.replacing("'", with: "").replacing("’", with: ""), words = SearchText.words(s), signs = words.reduce(0) { $0 + ($1.signs > 1 ? $1.signs : 0) }
        let said = words.contains { not.contains($0.text.lowercased()) }, isNot = said || signs > 0 && signsNot.contains(where: s.contains)
        let stems = HistoryEngine.stems(s, most: 60, only: true).filter { !not.contains($0) && ($0.utf8.count > 1 || $0.utf8.first.map { (48...57).contains($0) } == true) }.sorted()
        // Written without gaps, a short sentence has fewer words that count: 请用中文回答 has two.
        let n = stems.count + (said ? 1 : 0); guard n <= 40, n >= 3 || signs >= 6 && n >= 2 else { return nil }; return (stems, isNot)
    }

    /// Only what somebody would type: no pasted block, no command, no code, no log, no quote, and no line that could hold a secret.
    static func sentences(_ message: String) -> [String] {
        guard !message.contains(LookPack.mark) else { return [] }                       // the request this app gives them to paste
        var out: [String] = [], block: [Substring] = [], isCode = false
        func close() { defer { block = [] }; guard block.count <= 12 else { return }; for l in block where Clean.allowed(String(l)) && !SecretText.found(in: String(l)) { out += cut(l) } }
        for raw in message.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let l = raw.drop(while: \.isWhitespace)
            if l.hasPrefix("```") || l.hasPrefix("~~~") { close(); isCode.toggle(); continue }
            if isCode { continue }
            if l.isEmpty { close(); continue }
            block.append(typed(raw, l) ? l : "")
        }
        close(); return out
    }
    private static func typed(_ raw: Substring, _ l: Substring) -> Bool {
        guard let first = l.first, let last = l.last(where: { !$0.isWhitespace }), l.count <= 3000 else { return false }
        let isItem = l.hasPrefix("- ") || l.hasPrefix("* ") || l.hasPrefix("• ") || first.isNumber
        if raw.hasPrefix("\t") || raw.hasPrefix("    "), !isItem { return false }
        if ">$%❯⏺●⎿│|<{}/!+".contains(first) || l.hasPrefix("---") || l.hasPrefix("[") && (l.hasPrefix("[Request") || last == "]") { return false }
        if ["\"": "\"", "“": "”", "「": "」", "«": "»"][first] == last { return false }
        if l.lazy.filter({ "{}[]();=<>|\\$".contains($0) }).count >= 5 || ["&&", "||", "://", "();", "error:", "warning:", "Traceback"].contains(where: l.contains) { return false }
        // A flag, as in `git push --force`. A dash between words has a gap after it.
        return !l.split(separator: " ").contains { w in w.hasPrefix("-") && w.dropFirst(w.hasPrefix("--") ? 2 : 1).first?.isLetter == true }
    }
    private static func cut(_ line: Substring) -> [String] {
        var l = line.drop { "-*•#·".contains($0) || $0.isWhitespace }
        let digits = l.prefix { $0.isASCII && $0.isNumber }; if !digits.isEmpty, let mark = l.dropFirst(digits.count).first, ".)".contains(mark), l.dropFirst(digits.count + 1).first?.isWhitespace == true { l = l.dropFirst(digits.count + 1) }
        var out: [String] = [], now = "", rest = Substring(l.replacing("**", with: "").replacing("`", with: ""))
        while let c = rest.popFirst() { now.append(c); if "。！？；".contains(c) || ".!?;…".contains(c) && rest.first?.isWhitespace ?? true { out.append(now); now = "" } }
        out.append(now); return out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

extension HistoryEngine: Repeating {
    public func repeats(from: Date, to: Date, zone: TimeZone, project: String?, seconds: Double) async throws -> RepeatsFound {
        try await prepare(); let mac = await context.config.value.macID, main = context.db
        let work = Task.detached(priority: .background) {
            // A connection of its own that only reads: it waits for no writer, and nobody waits for it.
            let db = try await main.reader() ?? main; return try await Self.repeats(db, mac: mac, from: from.timeIntervalSince1970, to: to.timeIntervalSince1970, zone, project, seconds)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
    private static func repeats(_ db: Database, mac: String, from: Double, to: Double, _ zone: TimeZone, _ project: String?, _ seconds: Double) async throws -> RepeatsFound {
        let began = ProcessInfo.processInfo.systemUptime, end = began + seconds
        var all = Repeats(), last = (at: to, seq: Int64.min), readFrom: Date?, names: [String: [String]] = [:]
        let wanted: String? = if let project { try await db.reading { try ProjectNames.word(project, $0) } } else { nil }
        func places(_ run: String) async throws -> [String] {
            if let n = names[run] { return n }
            let n = try await db.reading { d in
                let counted = try d.run("SELECT DISTINCT n.text place FROM usage_request u LEFT JOIN usage_name n ON n.id=\(ProjectTables.place) WHERE u.run=(SELECT id FROM usage_name WHERE text=?)", [.text(run)]).compactMap { $0["place"]?.string }
                return counted.isEmpty ? try d.run("SELECT project FROM history_runs WHERE id=?", [.text(run)]).compactMap { $0["project"]?.string } : counted
            }
            names[run] = n; return n
        }
        while true {
            try Task.checkCancellation()
            // The newest first, so that what is missing when time runs out is the oldest. A message this long is a document, not something said.
            let rows = try await db.run("""
                SELECT m.seq,m.run,m.at,CASE WHEN length(f.body)<=12000 THEN f.body END t FROM history_messages m CROSS JOIN history_fts f ON f.rowid=m.seq
                WHERE m.at>=?1 AND m.at<=?2 AND (m.at<?2 OR m.seq<?3) AND m.author='owner' AND m.kind='prompt' ORDER BY m.at DESC,m.seq DESC LIMIT 200
                """, [.real(from), .real(last.at), .int(last.seq)])
            for r in rows {
                guard let run = r["run"]?.string, let at = r["at"]?.double, let seq = r["seq"]?.int else { continue }; last = (at, Int64(seq))
                if let wanted, try await !places(run).contains(where: { $0.caseInsensitiveCompare(wanted) == .orderedSame }) { continue }
                all.add(r["t"]?.string, run: run, at: at)
            }
            guard rows.count == 200 else { break }
            if ProcessInfo.processInfo.systemUptime > began + seconds * 0.7 { readFrom = Date(timeIntervalSince1970: last.at); break }
        }
        var found: [Repeats.Group] = []
        let (groups, missed) = try all.grouped(zone, until: began + seconds * 0.9)
        // What there was no time for is said, by the time of the newest of it: the answer holds for what was typed after that.
        if let missed { readFrom = max(readFrom ?? .distantPast, Date(timeIntervalSince1970: missed)) }
        for g in groups.prefix(Repeats.most * 3) {
            guard found.count < Repeats.most else { break }; var g = g
            // An agent's words are not to stand here as the person's own, so what cannot be checked any more is left out.
            if ProcessInfo.processInfo.systemUptime >= end { readFrom = max(readFrom ?? .distantPast, Date(timeIntervalSince1970: g.said[0].at)); continue }
            // Somebody who hands an agent's words back to it did not say them. The newest say enough about that.
            var kept: [(at: Double, run: Int, words: String)] = []
            for (i, x) in g.said.enumerated() { if i < 24, try await isQuote(x.words, all.runs[x.run], x.at, db) { continue }; kept.append(x) }
            g.said = kept; guard Repeats.isEnough(g, zone), let newest = kept.first else { continue }; g.words = newest.words; found.append(g)
        }
        var out: [LookRepeat] = []
        for g in found.sorted(by: Repeats.before) {
            let words = Text.safe(g.words, max: 160); guard !words.isEmpty, Clean.allowed(words), !SecretText.found(in: words) else { continue }
            var runs: [String] = []; for x in g.said { let r = all.runs[x.run]; if !runs.contains(r) { runs.append(r) } }
            var titles: [String: Int] = [:]
            for r in runs.prefix(60) { if let p = try await places(r).first { titles[try await db.reading { try ProjectNames.title(p, $0) }, default: 0] += 1 } }
            let dates = g.said.map { Date(timeIntervalSince1970: $0.at) }
            out.append(.init(id: Text.shortHash(g.key), words: words, times: g.said.count, chats: runs.count, days: Set(g.said.map { Repeats.day($0.at, zone) }).count, first: dates.last!, last: dates[0],
                             at: dates.prefix(60).reversed(), projects: titles.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(6).map(\.key), runs: runs.prefix(12).map { "\(mac)/\($0)" }))
        }
        return RepeatsFound(repeats: out, prompts: all.prompts, chats: all.runs.count, readFrom: readFrom)
    }
    /// Whether an agent wrote it in the same chat just before.
    private static func isQuote(_ words: String, _ run: String, _ at: Double, _ db: Database) async throws -> Bool {
        try await !db.run("SELECT 1 x FROM history_fts WHERE rowid IN (SELECT seq FROM history_messages WHERE run=?1 AND kind='answer' AND at<?2 ORDER BY at DESC,seq DESC LIMIT 3) AND instr(body,?3)>0 LIMIT 1", [.text(run), .real(at), .text(words)]).isEmpty
    }
}
