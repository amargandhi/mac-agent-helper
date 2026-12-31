import CryptoKit
import Foundation
import HelperCore

/// The words of the files that tell agents how to work: AGENTS.md, CLAUDE.md, memories and skills. Each version is here once, without logins and keys, with where it was
/// found. `job_rule_use` says which chats had it. Nothing of this is sent to another Mac.
enum RuleTexts {
    /// A memory or a skill that is longer is left out: a tool's own notes can grow to a megabyte and change every hour.
    static let guide = 64 << 10, rule = 256 << 10
    static let tables = ["rule_text", "rule_place"]
    private static let schema = [
        "CREATE TABLE IF NOT EXISTS rule_text(rule INTEGER PRIMARY KEY, body TEXT NOT NULL)",
        // `first` and `last`: when a chat had it from there, or when the file itself was seen like that. `kind`: of this file. A CLAUDE.md can have the words of an AGENTS.md.
        "CREATE TABLE IF NOT EXISTS rule_place(rule INTEGER NOT NULL, place TEXT NOT NULL, kind INTEGER NOT NULL, first REAL NOT NULL, last REAL NOT NULL, PRIMARY KEY(rule,place)) WITHOUT ROWID",
        "CREATE INDEX IF NOT EXISTS rule_place_place ON rule_place(place)",
    ]
    static func prepare(_ db: isolated Database) throws {
        guard try db.get("rule_tables") != "1" else { return }; for s in schema { try db.run(s) }; try db.set("rule_tables", "1")
        // Where nothing was read yet there is nothing to go back for.
        if try db.run("SELECT 1 x FROM usage_file LIMIT 1").isEmpty { try db.set(RulePast.key, "done") }
    }

    static func hash(_ text: String) -> Data { Data(SHA256.hash(data: Data(text.utf8)).prefix(16)) }
    /// The owner's folder as `~`, and nothing in it that could be a login.
    static func short(_ path: String, home: String) -> String {
        let p = path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        return Text.safe(Clean.masked(p), max: 400)
    }
    static func part(_ k: JobCard.Rule.Kind) -> SavedPart { k == .memory || k == .skill ? .guides : .rules }
    static func switches(_ db: isolated Database) throws -> (JobCard.Rule.Kind) -> Bool {
        let rules = try SavedPart.rules.isOn(db), guides = try SavedPart.guides.isOn(db); return { part($0) == .rules ? rules : guides }
    }

    static func codexHome(_ path: String) -> String? { ["/sessions/", "/archived_sessions/"].compactMap { path.range(of: $0, options: .backwards) }.max { $0.lowerBound < $1.lowerBound }.map { String(path[..<$0.lowerBound]) } }
    /// Codex puts its own file and that of the project in one message. Without a folder in the first line there is only its own.
    static func codex(_ message: String, home: String?) -> [(text: String, place: String?)] {
        guard let a = message.range(of: "<INSTRUCTIONS>") else { return [(message, nil)] }
        let end = message.range(of: "</INSTRUCTIONS>", options: .backwards)?.lowerBound ?? message.endIndex; guard a.upperBound <= end else { return [(message, nil)] }
        let body = message[a.upperBound..<end], first = message[..<a.lowerBound].split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let own = home.map { $0 + "/AGENTS.md" }, folder = first.range(of: " for ").map { first[$0.upperBound...].trimmingCharacters(in: .whitespaces) }
        guard let folder, !folder.isEmpty else { return [(String(body), own)] }
        let project = folder + "/AGENTS.md"
        guard let cut = body.range(of: "\n--- project-doc ---\n") else { return [(String(body), project)] }
        return [(String(body[..<cut.lowerBound]), own), (String(body[cut.upperBound...]), project)]
    }
    /// Without the line that says where it is, which is another one after each update, and without what the person typed after its name.
    static func skill(_ message: String) -> String {
        let body = message.firstIndex(where: \.isNewline).map { message[message.index(after: $0)...] } ?? ""
        return String(body.range(of: "\n\nARGUMENTS: ", options: .backwards).map { body[..<$0.lowerBound] } ?? body)
    }

    /// In the save of what it was found with. Without `keeps` only the fingerprint is written down, as it always was.
    static func save(_ r: JobEvidence.Rule, run: Int64, mac: Int64, keeps: Bool, _ db: isolated Database) throws {
        func use(_ rule: Database.Value) throws { try db.run("INSERT INTO job_rule_use VALUES(?,?,0,?,?) ON CONFLICT DO NOTHING", [.int(run), .int(mac), rule, .real(r.at)]) }
        if keeps, r.kind == .skill, let known = try skill(r, db) { try use(.int(known)); return try found(known, r.place, r.kind, r.at, r.at, db) }
        guard let id = try version(r, db) else { return }
        try use(.int(id)); guard keeps else { return }
        // What a person types after the name of a skill can stand in the middle of its words, so one skill could have any number of versions.
        let isFull = try r.kind == .skill && (db.run("SELECT count(*) n FROM rule_place p JOIN rule_text t ON t.rule=p.rule WHERE p.place=?", [.text(r.place ?? "")]).first?["n"]?.int ?? 0) >= most
        if !isFull { try keep(id, r, db) }
        try found(id, r.place, r.kind, r.at, r.at, db)
    }
    private static let most = 40
    static func version(_ r: JobEvidence.Rule, _ db: isolated Database) throws -> Int64? {
        try db.run("INSERT INTO job_rules(hash,kind,name,bytes) VALUES(?,?,?,?) ON CONFLICT DO NOTHING", [.blob(r.hash), .int(Int64(r.kind.rawValue)), .optional(r.name), .int(Int64(r.bytes))])
        return try db.run("SELECT id FROM job_rules WHERE hash=?", [.blob(r.hash)]).first?["id"]?.int
    }
    static func keep(_ id: Int64, _ r: JobEvidence.Rule, _ db: isolated Database) throws {
        guard let text = r.text, r.bytes <= (part(r.kind) == .guides ? guide : rule), try db.run("SELECT 1 x FROM rule_text WHERE rule=?", [.int(id)]).isEmpty else { return }
        try db.run("INSERT INTO rule_text VALUES(?,?)", [.int(id), .text(Clean.masked(text))])
    }
    /// A file that is read all day is not written down all day.
    static func found(_ id: Int64, _ place: String?, _ kind: JobCard.Rule.Kind, _ first: Double, _ last: Double, _ db: isolated Database) throws {
        guard let place, !place.isEmpty else { return }
        try db.run("""
            INSERT INTO rule_place VALUES(?1,?2,?3,?4,?5) ON CONFLICT(rule,place) DO UPDATE SET first=min(first,excluded.first),last=max(last,excluded.last)
            WHERE excluded.first<first OR excluded.last>last+3600
            """, [.int(id), .text(place), .int(Int64(kind.rawValue)), .real(first), .real(last)])
    }
    /// The version of the file itself that a chat was given. The chat has it without what stands above its first line, and may have come to it by a link.
    private static func skill(_ r: JobEvidence.Rule, _ db: isolated Database) throws -> Int64? {
        guard let name = r.name, let text = r.text else { return nil }
        let rows = try db.run("SELECT t.rule,t.body FROM job_rules j JOIN rule_text t ON t.rule=j.id WHERE j.kind=? AND j.name=? ORDER BY j.id DESC", [.int(Int64(r.kind.rawValue)), .text(name)]); guard !rows.isEmpty else { return nil }
        let words = Clean.masked(text); return rows.first { $0["body"]?.string?.hasSuffix(words) == true }?["rule"]?.int
    }
}

/// What the chats that were read before said of their rules. The start of a file is enough: there they are given. Once, in the order the files became known.
struct RulePast: Sendable {
    static let edge = 512 << 10, key = "rule_past", page = 24
    var path: String, run: String?, rules: [JobEvidence.Rule], bytes: Int

    init(_ file: TranscriptFile, places: UsagePlaces, until end: Double) throws {
        let input = try TranscriptReader(file, end: end); var data = Data(count: Self.edge), count = 0
        try data.withUnsafeMutableBytes { raw in
            while count < raw.count {
                if Task.isCancelled || ProcessInfo.processInfo.systemUptime >= end { throw CancellationError() }
                let n = try input.read(into: raw.baseAddress! + count, max: raw.count - count, end: end); if n == 0 { break }; count += n
            }
        }
        var parser = UsageParser(state: UsageState(), path: file.url.path, places: places)
        data.withUnsafeMutableBytes { raw in
            guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return }; var from = 0
            while let line = parser.next(p, from: from, count) {
                guard let stop = line.end else { break }           // cut, or still being written
                if let b = UsageBytes.scrub(p + line.start, stop - line.start) { parser.line(b) }
                from = stop + 1
            }
        }
        let job = parser.takeJob(); path = file.url.path; run = job.run; rules = job.rules; bytes = count
    }

    static func isLeft(_ d: isolated Database) throws -> Bool { try d.get(key) != "done" && (SavedPart.rules.isOn(d) || SavedPart.guides.isOn(d)) }
    /// The files that have not had their turn. nil: all have.
    static func next(_ db: Database) async throws -> [(n: Int64, path: String)]? {
        try await db.reading { d in
            guard try isLeft(d) else { return nil }
            return try d.run("SELECT rowid n,path FROM usage_file WHERE rowid>? AND path NOT LIKE '%.db' AND path NOT LIKE '%/usage.json' ORDER BY rowid LIMIT \(page)", [.int(d.get(key).flatMap(Int64.init) ?? .min)])
                .compactMap { r in r["n"]?.int.flatMap { n in r["path"]?.string.map { (n, $0) } } }
        }
    }
    /// With the place in the walk, so one that was stopped goes on there.
    static func save(_ found: [RulePast], through n: Int64?, mac: String, _ db: Database) async throws {
        try await db.transaction { d in
            let keeps = try RuleTexts.switches(d), me = try d.run("SELECT id FROM usage_name WHERE text=?", [.text(mac)]).first?["id"]?.int
            for f in found {
                guard let me, let name = f.run, let run = try d.run("SELECT id FROM usage_name WHERE text=?", [.text(name)]).first?["id"]?.int else { continue }
                // Cleared by the owner: it stays gone.
                let cleared = try Cleared.since("chats", f.path, files: ["usage_file", "history_files"], d), rules = f.rules.filter { r in keeps(r.kind) && cleared.map { r.at > $0 } ?? true }
                guard !rules.isEmpty else { continue }
                for r in rules {
                    // An older version of the app took the fingerprint of the whole message, folder and all. Now that says the same thing twice.
                    if let was = r.was, was != r.hash { try d.run("DELETE FROM job_rule_use WHERE run=? AND mac=? AND rule IN (SELECT id FROM job_rules WHERE hash=? AND id NOT IN (SELECT rule FROM rule_text))", [.int(run), .int(me), .blob(was)]) }
                    try RuleTexts.save(r, run: run, mac: me, keeps: true, d)
                }
            }
            if let n { try d.set(key, String(n)); return }
            try d.run("DELETE FROM job_rules WHERE id NOT IN (SELECT rule FROM job_rule_use) AND id NOT IN (SELECT rule FROM rule_text)"); try d.set(key, "done")
        }
    }
}
