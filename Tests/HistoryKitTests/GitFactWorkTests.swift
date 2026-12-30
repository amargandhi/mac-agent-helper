import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Git as a test says it is. Every question is written down.
private final class MadeUpGit: GitFactReading, @unchecked Sendable {
    private let lock = NSLock()
    private var _places: [String: GitPlace] = [:], _commits: [String: [GitCommitFact]] = [:], _main: Set<String> = [], _asked: [String] = []
    var places: [String: GitPlace] { get { lock.withLock { _places } } set { lock.withLock { _places = newValue } } }
    var commits: [String: [GitCommitFact]] { get { lock.withLock { _commits } } set { lock.withLock { _commits = newValue } } }
    var main: Set<String> { get { lock.withLock { _main } } set { lock.withLock { _main = newValue } } }
    func take() -> [String] { lock.withLock { let a = _asked; _asked = []; return a } }
    private func ask(_ s: String) { lock.withLock { _asked.append(s) } }
    func gitPlace(_ folder: String) async -> GitPlace? { ask("place"); return places[folder] }
    func gitTips(_ top: String) async -> String? { ask("tips"); return (commits[top] ?? []).map(\.sha).joined(separator: ",") }
    func gitCommits(in top: String, since: Double, main m: String?, most: Int) async -> GitCommitList? {
        ask("list"); let all = (commits[top] ?? []).filter { ($0.committedAt ?? 0) >= since }.prefix(most).map(\.sha); return GitCommitList(all: all, onMain: main.intersection(all))
    }
    func gitCommits(_ ids: [String], in top: String) async -> [GitCommitFact]? { ask("commits"); return ids.compactMap { i in commits[top]?.first { $0.sha == i } } }
}
private func sha(_ c: Character) -> String { String(repeating: c, count: 40) }
private func blob(_ s: String) -> Database.Value { .blob(JobTables.bytes(s)!) }

@Suite struct GitFactWorkTests {
    @Test func everyProjectOnceWithWhatBecameOfItsCommits() async throws {
        let m = try await UsageMac(), base = m.folder.path, a = base + "/work/a", tree = base + "/work/a-side", b = base + "/work/b"
        for f in [a, tree, b] { try FileManager.default.createDirectory(atPath: f, withIntermediateDirectories: true) }
        for (i, f) in [a, tree, b].enumerated() { try m.write([reply("\(i)", "2026-05-01T10:0\(i):00Z", session: "s\(i)", cwd: f)], "projects/-p\(i)/s\(i).jsonl") }
        try await m.count()
        let git = MadeUpGit(), now = Date().timeIntervalSince1970, day = 86400.0
        git.places = [a: GitPlace(top: a, common: a + "/.git", remote: "github.com/ann/a", main: "origin/main", branch: "main", head: sha("4")),
                      tree: GitPlace(top: tree, common: a + "/.git", remote: "github.com/ann/a", main: "origin/main", branch: "side", head: sha("2")),
                      b: GitPlace(top: b, common: b + "/.git")]
        let key = "sk-ant-api03-" + String(repeating: "x", count: 90)
        git.commits = [a: [
            GitCommitFact(sha: sha("4"), parents: [sha("3")], authoredAt: now - day, committedAt: now - day, author: "Ann", email: "ann@example.com", subject: "Fix it " + key, coauthors: ["Claude <noreply@example.com>"], files: [.init(path: "a.swift", added: 3, removed: 1), .init(path: "pic.png", added: nil, removed: nil)]),
            GitCommitFact(sha: sha("3"), parents: [sha("2"), sha("5")], committedAt: now - 2 * day, author: "Ann", subject: "Join", files: nil),
            GitCommitFact(sha: sha("2"), parents: [sha("1")], committedAt: now - 3 * day, author: "Bea", subject: "Revert", reverts: sha("1"), files: [.init(path: "a.swift", added: 0, removed: 2)]),
            GitCommitFact(sha: sha("1"), committedAt: now - 90 * day, subject: "Before any chat", files: [])],
            b: [GitCommitFact(sha: sha("b"), committedAt: now - day, subject: "B", files: [])]]
        git.main = [sha("3"), sha("2"), sha("1")]
        let work = GitFactWork(), db = m.context.db; var clock = 1000.0; work.clock = { [clock] in clock }; work.use(git)
        func run(until: Double = .infinity) async throws -> Int { work.clock = { [clock] in clock }; return try await work.run(db, until: until, rest: 0) }

        #expect(try await run() == 4)
        #expect(try await db.run("SELECT count(*) n FROM git_project").first?["n"]?.int == 2)
        let folders = try await db.run("SELECT f.folder,p.common,f.branch FROM git_folder f JOIN git_project p ON p.id=f.project ORDER BY f.folder")
        #expect(folders.map { $0["common"]?.string } == [a + "/.git", a + "/.git", b + "/.git"] && folders.map { $0["branch"]?.string } == ["main", "side", nil], "\(folders)")
        let four = try #require(try await db.run("SELECT * FROM git_commit WHERE sha=?", [blob(sha("4"))]).first)
        #expect(four["files"]?.int == 2 && four["added"]?.int == nil && four["removed"]?.int == nil && four["on_main"]?.double == nil, "a picture has no lines, so the sum is not known")
        let subject = four["subject"]?.string ?? ""; #expect(subject.hasPrefix("Fix it") && !subject.contains(key), "\(subject)")
        #expect(try await db.run("SELECT count(*) n FROM git_file").first?["n"]?.int == 3)
        #expect(try await db.run("SELECT sha FROM git_commit WHERE sha=?", [blob(sha("1"))]).isEmpty, "older than a month before the first chat")
        #expect(try await db.run("SELECT count(*) n FROM git_commit WHERE on_main IS NOT NULL").first?["n"]?.int == 2)
        let join = try #require(try await db.run("SELECT files,parents FROM git_commit WHERE sha=?", [blob(sha("3"))]).first)
        #expect(join["files"]?.int == nil); if case .blob(let p)? = join["parents"] { #expect(p.count == 40) } else { Issue.record("no parents") }
        #expect(try await db.run("SELECT reverts FROM git_commit WHERE sha=?", [blob(sha("2"))]).first?["reverts"].map { if case .blob(let d) = $0 { d == JobTables.bytes(sha("1")) } else { false } } == true)

        // Within the half hour nothing is asked. After it, heads that are as they were cost one question each, and the folders are not asked for a day.
        _ = git.take(); #expect(try await run() == 0 && git.take().isEmpty)
        clock += 1801; #expect(try await run() == 0); #expect(git.take() == ["tips", "tips"])

        // A rebase: one commit goes, another comes.
        git.commits[a] = [GitCommitFact(sha: sha("6"), parents: [sha("3")], committedAt: now, subject: "Again", files: [])] + (git.commits[a] ?? []).dropFirst()
        clock += 1801; #expect(try await run() == 1)
        #expect(try await db.run("SELECT gone FROM git_commit WHERE sha=?", [blob(sha("4"))]).first?["gone"]?.double != nil)
        #expect(try await db.run("SELECT gone FROM git_commit WHERE sha=?", [blob(sha("6"))]).first?["gone"]?.double == nil)

        // Out of time: what is left waits for the next walk, not for the half hour.
        git.commits[b] = [GitCommitFact(sha: sha("c"), committedAt: now, subject: "C", files: [])] + (git.commits[b] ?? [])
        clock += 1801; #expect(try await run(until: clock - 1) == 1); _ = git.take()
        clock += 1; #expect(try await run() == 1); #expect(git.take().contains("commits"))

        // Off: nothing is asked, and what is there stays.
        try await db.run("CREATE TABLE IF NOT EXISTS setup_choice(field TEXT PRIMARY KEY, value TEXT NOT NULL)"); try await db.run("INSERT OR REPLACE INTO setup_choice VALUES('history.git','false')")
        git.commits[b] = [GitCommitFact(sha: sha("d"), committedAt: now, subject: "D", files: [])] + (git.commits[b] ?? [])
        clock += 1801; #expect(try await run() == 0 && git.take().isEmpty)
        #expect(try await db.run("SELECT count(*) n FROM git_commit").first?["n"]?.int == 6)
    }
}
