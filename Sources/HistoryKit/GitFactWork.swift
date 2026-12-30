import Foundation
import HelperCore

/// The commits of every project a chat ran in, as git has them, so a later look can tell what became of the work after its folder, branch or worktree is gone.
/// Never a diff, never what a file holds. Nothing here is sent to another Mac.
enum GitFactTables {
    static let names = ["git_project", "git_folder", "git_commit", "git_file", "git_path", "git_name"]
    static let schema = [
        // `common`: the repository's own folder, shared by its worktrees. `top`: where git is asked. `since`: commits from then on are kept. `tips`: the mark of its branch heads when all of them were in.
        "CREATE TABLE IF NOT EXISTS git_project(id INTEGER PRIMARY KEY, common TEXT NOT NULL UNIQUE, top TEXT NOT NULL, remote TEXT, main TEXT, since REAL, tips TEXT, first REAL NOT NULL, last REAL NOT NULL)",
        // A folder that chats ran in. `chats_from`: the oldest chat known there. `looked`: when git was last asked about it.
        "CREATE TABLE IF NOT EXISTS git_folder(folder TEXT PRIMARY KEY, project INTEGER NOT NULL, branch TEXT, head BLOB, chats_from REAL NOT NULL, looked REAL NOT NULL) WITHOUT ROWID",
        // Ids are their 20 or 32 bytes. `parents`: theirs one after the other. `on_main`: when it was first seen on the main branch. `gone`: when no branch had it any more.
        """
        CREATE TABLE IF NOT EXISTS git_commit(project INTEGER NOT NULL, sha BLOB NOT NULL, parents BLOB NOT NULL, authored REAL, committed REAL, author INTEGER, email INTEGER, subject TEXT, coauthors TEXT, reverts BLOB,
          files INTEGER, added INTEGER, removed INTEGER, seen REAL NOT NULL, on_main REAL, gone REAL, PRIMARY KEY(project,sha)) WITHOUT ROWID
        """,
        "CREATE INDEX IF NOT EXISTS git_commit_at ON git_commit(committed)",
        // `added` and `removed` are NULL for a file git does not count in lines.
        "CREATE TABLE IF NOT EXISTS git_file(project INTEGER NOT NULL, sha BLOB NOT NULL, path INTEGER NOT NULL, added INTEGER, removed INTEGER, PRIMARY KEY(project,sha,path)) WITHOUT ROWID",
        "CREATE TABLE IF NOT EXISTS git_path(id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE)",
        "CREATE TABLE IF NOT EXISTS git_name(id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE)",
    ]
    static func prepare(_ db: isolated Database) throws { guard try db.get("git_tables") != "1" else { return }; for s in schema { try db.run(s) }; try db.set("git_tables", "1") }
    static func id(_ table: String, _ column: String, _ text: String?, _ db: isolated Database) throws -> Database.Value {
        guard let text, !text.isEmpty else { return .null }
        try db.run("INSERT INTO \(table)(\(column)) VALUES(?) ON CONFLICT DO NOTHING", [.text(text)])
        return try db.run("SELECT id FROM \(table) WHERE \(column)=?", [.text(text)]).first?["id"] ?? .null
    }
}

/// Looked at with the walk over the chats, at most every half hour. A project whose branch heads are as they were costs one question to git.
final class GitFactWork: @unchecked Sendable {
    var clock: @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }, now: @Sendable () -> Double = { Date().timeIntervalSince1970 }
    private let lock = NSLock(); private var reader: (any GitFactReading)?
    private var passed: Double?, boxes: [String: String] = [:], noBox: Set<String> = []
    /// Commits from this long before the oldest chat in a project are kept too: work that was begun before it.
    static let before = 30 * 86400.0, every = 1800.0, folderEvery = 86400.0, batch = 200, most = 60_000
    private(set) var asked = 0

    func use(_ r: any GitFactReading) { lock.withLock { reader = r } }

    /// Gives how many commits are new. Leaves the rest for the next time when `until` (uptime) comes first.
    func run(_ db: Database, until: Double, rest: Double?) async throws -> Int {
        guard let reader = lock.withLock({ reader }) else { return 0 }
        let t = clock(); guard passed.map({ t - $0 >= Self.every }) ?? true else { return 0 }
        guard try await db.reading({ try SavedPart.git.isOn($0) }) else { return 0 }
        passed = t; try await db.atomically { try GitFactTables.prepare($0) }
        var pace = Pace(rest: rest ?? 0, end: .infinity)
        let folders = try await chatFolders(db), known = try await db.reading { d in
            try d.run("SELECT folder,looked FROM git_folder").reduce(into: [String: Double]()) { if let f = $1["folder"]?.string { $0[f] = $1["looked"]?.double ?? 0 } }
        }
        let home = NSHomeDirectory()
        try await db.atomically { d in for (f, from) in folders where known[f] != nil { try d.run("UPDATE git_folder SET chats_from=min(chats_from,?) WHERE folder=?", [.real(from), .text(f)]) } }
        var unfinished = false
        // The newest first: they are the ones a branch can still change under.
        for (folder, from) in folders.sorted(by: { $0.value > $1.value }) where now() - (known[folder] ?? 0) >= Self.folderEvery {
            guard clock() < until, !Task.isCancelled else { unfinished = true; break }
            guard WorkFolder.mayLook(folder, home: home), FileManager.default.fileExists(atPath: folder) else { continue }
            asked += 1; guard let p = await reader.gitPlace(folder) else { continue }
            let main = p.common.hasSuffix("/.git") ? String(p.common.dropLast(5)) : p.common
            let top = WorkFolder.mayLook(main, home: home) && FileManager.default.fileExists(atPath: main) ? main : p.top, at = now()
            try await db.atomically { d in
                try d.run("""
                    INSERT INTO git_project(common,top,remote,main,first,last) VALUES(?1,?2,?3,?4,?5,?5) ON CONFLICT(common) DO UPDATE SET
                    top=excluded.top,remote=coalesce(excluded.remote,remote),main=coalesce(excluded.main,main),last=excluded.last
                    """, [.text(p.common), .text(top), .optional(p.remote), .optional(p.main), .real(at)])
                let id = try d.run("SELECT id FROM git_project WHERE common=?", [.text(p.common)]).first?["id"] ?? .null
                try d.run("""
                    INSERT INTO git_folder VALUES(?1,?2,?3,?4,?5,?6) ON CONFLICT(folder) DO UPDATE SET project=excluded.project,branch=excluded.branch,head=excluded.head,
                    chats_from=min(chats_from,excluded.chats_from),looked=excluded.looked
                    """, [.text(folder), id, .optional(JobTables.branch(p.branch, beside: p.head)), JobTables.bytes(p.head).map { .blob($0) } ?? .null, .real(from), .real(at)])
            }
            await pace.breathe()
        }
        var fresh = 0
        let projects = try await db.reading { d in
            try d.run("SELECT p.id,p.top,p.main,p.tips,p.since,min(f.chats_from) chats FROM git_project p JOIN git_folder f ON f.project=p.id GROUP BY p.id ORDER BY max(f.chats_from) DESC")
        }
        for row in projects {
            guard let id = row["id"]?.int, let top = row["top"]?.string, let chats = row["chats"]?.double else { continue }
            guard clock() < until, !Task.isCancelled else { unfinished = true; break }
            guard WorkFolder.mayLook(top, home: home), FileManager.default.fileExists(atPath: top) else { continue }
            // A whole day, so the same chats give the same time.
            let since = ((chats - Self.before) / 86400).rounded(.down) * 86400
            asked += 1; guard let tips = await reader.gitTips(top) else { continue }
            if tips == row["tips"]?.string, let was = row["since"]?.double, was <= since { continue }
            asked += 1; guard let list = await reader.gitCommits(in: top, since: since, main: row["main"]?.string, most: Self.most) else { continue }
            let have = try await db.reading { d in Set(try d.run("SELECT sha FROM git_commit WHERE project=?", [.int(id)]).compactMap { r -> Data? in if case .blob(let b)? = r["sha"] { b } else { nil } }) }
            let missing = list.all.filter { JobTables.bytes($0).map { !have.contains($0) } ?? false }
            var from = missing.startIndex, complete = true
            while from < missing.endIndex {
                guard clock() < until, !Task.isCancelled else { complete = false; break }
                let some = Array(missing[from..<min(missing.endIndex, from + Self.batch)]); from += some.count
                asked += 1; guard let facts = await reader.gitCommits(some, in: top) else { complete = false; break }
                let at = now(); fresh += try await db.atomically { d in try facts.reduce(0) { $0 + (try Self.save($1, project: id, at: at, d) ? 1 : 0) } }
                await pace.breathe()
            }
            guard complete else { unfinished = true; break }
            // What became of them: on the main branch since when, and no longer on any branch.
            let at = now(), whole = list.all.count < Self.most
            try await db.atomically { d in
                for s in list.onMain { if let b = JobTables.bytes(s) { try d.run("UPDATE git_commit SET on_main=? WHERE project=? AND sha=? AND on_main IS NULL", [.real(at), .int(id), .blob(b)]) } }
                let live = Set(list.all.compactMap { JobTables.bytes($0) })
                for r in try d.run("SELECT sha,gone FROM git_commit WHERE project=? AND (committed>=? OR gone IS NOT NULL)", [.int(id), .real(since)]) {
                    guard case .blob(let b)? = r["sha"] else { continue }; let isGone = r["gone"]?.double != nil
                    if live.contains(b), isGone { try d.run("UPDATE git_commit SET gone=NULL WHERE project=? AND sha=?", [.int(id), .blob(b)]) }
                    else if whole, !live.contains(b), !isGone { try d.run("UPDATE git_commit SET gone=? WHERE project=? AND sha=?", [.real(at), .int(id), .blob(b)]) }
                }
                try d.run("UPDATE git_project SET tips=?,since=? WHERE id=?", [.text(tips), .real(since), .int(id)])
            }
        }
        // What was left goes on at the next walk, not half an hour later.
        if unfinished { passed = nil }
        return fresh + (unfinished ? 1 : 0)
    }

    static func save(_ c: GitCommitFact, project: Int64, at: Double, _ d: isolated Database) throws -> Bool {
        guard let sha = JobTables.bytes(c.sha) else { return false }
        let parents = c.parents.compactMap { JobTables.bytes($0) }.reduce(Data(), +)
        func n(_ i: Int?) -> Database.Value { i.map { .int(Int64($0)) } ?? .null }
        let files = c.files, added = files.map { f in f.contains { $0.added == nil } ? nil : f.reduce(0) { $0 + ($1.added ?? 0) } } ?? nil
        let removed = files.map { f in f.contains { $0.removed == nil } ? nil : f.reduce(0) { $0 + ($1.removed ?? 0) } } ?? nil
        guard try d.changes("""
            INSERT INTO git_commit(project,sha,parents,authored,committed,author,email,subject,coauthors,reverts,files,added,removed,seen) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT DO NOTHING
            """, [.int(project), .blob(sha), .blob(parents), c.authoredAt.map { .real($0) } ?? .null, c.committedAt.map { .real($0) } ?? .null,
                  try GitFactTables.id("git_name", "name", c.author, d), try GitFactTables.id("git_name", "name", c.email, d),
                  .optional(c.subject.map { Clean.masked($0) }), c.coauthors.isEmpty ? .null : .text(Clean.masked(c.coauthors.joined(separator: "\n"))),
                  c.reverts.flatMap(JobTables.bytes).map { .blob($0) } ?? .null, n(files?.count), n(added), n(removed), .real(at)]) > 0 else { return false }
        for f in files ?? [] {
            try d.run("INSERT INTO git_file VALUES(?,?,?,?,?) ON CONFLICT DO NOTHING", [.int(project), .blob(sha), try GitFactTables.id("git_path", "path", f.path, d), n(f.added), n(f.removed)])
        }
        return true
    }

    /// Every folder a chat on this Mac ran in, with the time of its oldest chat. Claude Code says the folder only inside a chat, so one of each of its folders is opened, once.
    func chatFolders(_ db: Database) async throws -> [String: Double] {
        let rows = try await db.run("SELECT path,modified,iif(json_valid(CAST(mark AS TEXT)),json_extract(CAST(mark AS TEXT),'$.state.cwd'),NULL) cwd FROM usage_file")
        var out: [String: Double] = [:]
        for r in rows {
            guard let path = r["path"]?.string, let at = r["modified"]?.double else { continue }; var f = r["cwd"]?.string
            if f == nil, let p = path.range(of: "/projects/"), let end = path[p.upperBound...].firstIndex(of: "/") {
                let box = String(path[..<end])
                if let known = boxes[box] { f = known }
                else if !noBox.contains(box), !path.contains("/subagents/") { if let c = UsageStore.place(in: path)?.cwd { boxes[box] = c; f = c } else { noBox.insert(box) } }
            }
            guard let f, f.hasPrefix("/"), Clean.allowed(f) else { continue }
            out[f] = min(out[f] ?? at, at)
        }
        return out
    }
}
