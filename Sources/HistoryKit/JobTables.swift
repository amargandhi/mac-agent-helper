import Foundation
import HelperCore

/// What one reading of a chat file found for its card. It goes with the file's mark into the same save.
struct JobEvidence: Sendable, Equatable {
    struct Start: Sendable, Equatable { var at: Double, head: String? = nil, branch: String? = nil }          // as the chat itself says it
    struct Commit: Sendable, Equatable { var sha: String, at: Double? = nil, files: Int? = nil, added: Int? = nil, removed: Int? = nil }
    struct Test: Sendable, Equatable { var call: Int, at: Double? = nil, family: JobCard.Family, result: JobCard.Result, ran: Int? = nil, passed: Int? = nil, failed: Int? = nil, skipped: Int? = nil }
    struct Rule: Sendable, Equatable { var hash: Data, kind: JobCard.Rule.Kind, name: String? = nil, bytes: Int, at: Double, text: String? = nil, place: String? = nil, was: Data? = nil }   // `was`: the fingerprint an older version of the app gave it. The words and the place: RuleTexts.swift
    var run: String? = nil, parent: String? = nil     // `parent`: the chat of a sub-agent
    var folder: String? = nil             // the newest folder it worked in. Only for the look at the checkout: never saved
    var start: Start? = nil, commits: [Commit] = [], tests: [Test] = [], rules: [Rule] = [], flags: JobFlags = []
    var hasRows: Bool { start != nil || !commits.isEmpty || !tests.isEmpty || !rules.isEmpty || !flags.isEmpty }
}
/// The part that has to outlive one reading, in the file's mark. nil in most files.
struct JobState: Codable, Sendable, Equatable {
    /// A command that was asked for and whose answer has not come. `what`: 1 tests, 2 commits, 3 both.
    struct Open: Codable, Sendable, Equatable {
        enum Proof: Int, Codable, Sendable { case neither, success, both }
        var id: String, what: Int, family: Int, session: Int? = nil
        // Older marks know neither what the exit proves nor whether all the output could be seen.
        var proof: Proof? = nil, commands: Int? = nil, piped: Bool? = nil, partial: Bool? = nil
    }
    static let most = 8
    var open: [Open]? = nil, calls: Int? = nil, rules: [UInt64]? = nil          // `calls`: last number given (eight places per millisecond). `rules`: those already said for this chat
}
struct JobFlags: OptionSet, Sendable, Hashable {
    let rawValue: Int64
    static let told = Self(rawValue: 1)              // head and branch are the chat's own words
    static let looked = Self(rawValue: 2)            // git was asked at the start. With `parent`: when its chat began, in the same turn
    static let parent = Self(rawValue: 4)            // a sub-agent in its chat's checkout: neither was looked at for it
    static let shared = Self(rawValue: 8)            // another agent was in the same checkout meanwhile
    static let noFolder = Self(rawValue: 16)
    static let lostCommit = Self(rawValue: 32)       // a commit command gave no number
    static let lostTest = Self(rawValue: 64)
    static let broken = Self(rawValue: 128)          // the helper started anew in between, so nobody knows who else was there
    static let followed = Self(rawValue: 512)        // another chat had begun there before the end was looked at
    static let failed = Self(rawValue: 256)          // git could not compare
}

/// Small rows and no document. Nothing in them is sent to another Mac. An older version does not know the tables and leaves them alone.
/// `segment` is 0: one Mac's work on a chat, also after it went on again.
enum JobTables {
    static let names = ["job_start", "job_commit", "job_test", "job_rule_use", "job_rules"]
    static let schema = [
        "CREATE TABLE IF NOT EXISTS job_start(run INTEGER NOT NULL, mac INTEGER NOT NULL, segment INTEGER NOT NULL, at REAL NOT NULL, head BLOB, branch TEXT, dirty INTEGER, flags INTEGER NOT NULL, end_at REAL, end_head BLOB, end_dirty INTEGER, files INTEGER, added INTEGER, removed INTEGER, PRIMARY KEY(run,mac,segment)) WITHOUT ROWID",
        "CREATE TABLE IF NOT EXISTS job_commit(run INTEGER NOT NULL, mac INTEGER NOT NULL, segment INTEGER NOT NULL, sha TEXT NOT NULL, at REAL, files INTEGER, added INTEGER, removed INTEGER, PRIMARY KEY(run,mac,segment,sha)) WITHOUT ROWID",
        // `call` numbers the test commands of the chat in their order, so reading it again writes the same rows.
        "CREATE TABLE IF NOT EXISTS job_test(run INTEGER NOT NULL, mac INTEGER NOT NULL, segment INTEGER NOT NULL, call INTEGER NOT NULL, family INTEGER NOT NULL, result INTEGER NOT NULL, ran INTEGER, passed INTEGER, failed INTEGER, skipped INTEGER, at REAL, PRIMARY KEY(run,mac,segment,call)) WITHOUT ROWID",
        // Only the fingerprint: enough to say that two chats had the same ones. The words are in `rule_text`, once.
        "CREATE TABLE IF NOT EXISTS job_rules(id INTEGER PRIMARY KEY, hash BLOB NOT NULL UNIQUE, kind INTEGER NOT NULL, name TEXT, bytes INTEGER NOT NULL)",
        "CREATE TABLE IF NOT EXISTS job_rule_use(run INTEGER NOT NULL, mac INTEGER NOT NULL, segment INTEGER NOT NULL, rule INTEGER NOT NULL, at REAL NOT NULL, PRIMARY KEY(run,mac,segment,rule)) WITHOUT ROWID",
    ]
    static let branch = 60, name = 40     // bytes that are kept of a branch and of a skill's name. No row is longer than 160 bytes: two long ids leave less for the branch
    static func prepare(_ db: isolated Database) throws {
        guard try db.get("job_tables") != "1" else { return }; for s in schema { try db.run(s) }; try db.set("job_tables", "1")
    }
    /// A complete id as its 20 or 32 bytes. nil for anything else.
    static func bytes(_ sha: String?) -> Data? {
        guard let u = sha.map({ Array($0.utf8) }), u.count == 40 || u.count == 64 else { return nil }; var d = Data(capacity: u.count / 2)
        func half(_ c: UInt8) -> UInt8? { switch c { case 48...57: c - 48; case 97...102: c - 87; case 65...70: c - 55; default: nil } }
        for i in stride(from: 0, to: u.count, by: 2) { guard let a = half(u[i]), let b = half(u[i + 1]) else { return nil }; d.append(a << 4 | b) }; return d
    }
    static func hex(_ d: Data) -> String { d.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined() }
    /// A branch as anybody may have named it: too long, or one that looks like a login, is not kept.
    static func branch(_ s: String?, beside head: String? = nil) -> String? { guard let s, !s.isEmpty, s != "HEAD", s.utf8.count <= (head?.utf8.count == 64 ? 36 : branch), Text.safe(s, max: branch) == s, Clean.allowed(s) else { return nil }; return s }
}
extension UsageStore {
    /// Called in the save of the file's mark, so both are there or neither is.
    func saveJob(_ e: JobEvidence?, _ t: RunTally?, mac: Int64, _ db: isolated Database) throws {
        guard let e, let name = e.run else { return }; let id = try words.id(name, db)
        jobs.saw(e, run: id, mac: mac, last: t?.last, stop: t?.stop)
        guard e.hasRows else { return }; let run = Database.Value.int(id), me = Database.Value.int(mac)
        func n(_ i: Int?) -> Database.Value { i.map { .int(Int64($0)) } ?? .null }
        if e.start != nil || !e.flags.isEmpty {
            // A look at the checkout is surer than the chat's own words, and what is there stays.
            try db.run("""
                INSERT INTO job_start(run,mac,segment,at,head,branch,flags) VALUES(?1,?2,0,?3,?4,?5,?6) ON CONFLICT(run,mac,segment) DO UPDATE SET
                at=min(at,excluded.at),head=coalesce(head,excluded.head),branch=coalesce(branch,excluded.branch),flags=flags|excluded.flags WHERE flags|excluded.flags<>flags OR excluded.at<at
                """, [run, me, .real(e.start?.at ?? 1e11), JobTables.bytes(e.start?.head).map { .blob($0) } ?? .null, .optional(JobTables.branch(e.start?.branch, beside: e.start?.head)), .int(e.flags.rawValue)])
        }
        for c in e.commits { try db.run("INSERT INTO job_commit VALUES(?,?,0,?,?,?,?,?) ON CONFLICT DO NOTHING", [run, me, .text(c.sha), c.at.map { .real($0) } ?? .null, n(c.files), n(c.added), n(c.removed)]) }
        for t in e.tests { try db.run("""
            INSERT INTO job_test VALUES(?,?,0,?,?,?,?,?,?,?,?) ON CONFLICT(run,mac,segment,call) DO UPDATE SET family=excluded.family,result=excluded.result,ran=excluded.ran,
            passed=excluded.passed,failed=excluded.failed,skipped=excluded.skipped,at=excluded.at WHERE family<>excluded.family OR result<>excluded.result
            OR ran IS NOT excluded.ran OR passed IS NOT excluded.passed OR failed IS NOT excluded.failed OR skipped IS NOT excluded.skipped
            """, [run, me, n(t.call), n(t.family.rawValue), n(t.result.rawValue), n(t.ran), n(t.passed), n(t.failed), n(t.skipped), t.at.map { .real($0) } ?? .null]) }
        let keeps = e.rules.isEmpty ? { _ in false } : try RuleTexts.switches(db)
        for r in e.rules { try RuleTexts.save(r, run: id, mac: mac, keeps: keeps(r.kind), db) }
    }
}
