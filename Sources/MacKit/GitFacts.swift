import Darwin
import Foundation
import HelperCore

extension MacEngine: GitFactReading {
    public nonisolated func gitPlace(_ folder: String) async -> GitPlace? { await askGit { $0?.place(folder) } }
    public nonisolated func gitTips(_ top: String) async -> String? { await askGit { $0?.tips(top) } }
    public nonisolated func gitCommits(in top: String, since: Double, main: String?, most: Int) async -> GitCommitList? { await askGit { $0?.factList(in: top, since: since, main: main, most: most) } }
    public nonisolated func gitCommits(_ ids: [String], in top: String) async -> [GitCommitFact]? { await askGit { $0?.factCommits(ids, in: top) } }
}

/// What git says of a project and its commits, for the history. Never what a file holds, and never a diff.
extension GitLook {
    private static func complete(_ s: Substring) -> Bool { (s.utf8.count == 40 || s.utf8.count == 64) && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }

    /// `folder`: where a chat ran, or anywhere below the top of its checkout. A worktree is put with the repository it belongs to.
    func place(_ folder: String) -> GitPlace? {
        guard let c = WorkFolder.checkout(folder, home: home) else { return nil }
        let top = c.folder.path; var common = top + "/.git"
        if c.linked {
            guard let line = WorkFolder.gitFile(top)?.split(separator: "\n").first, line.hasPrefix("gitdir: ") else { return nil }
            let p = String(line.dropFirst(8)), own = p.hasPrefix("/") ? p : top + "/" + p
            guard let w = own.range(of: "/worktrees/", options: .backwards) else { return nil }
            common = URL(fileURLWithPath: String(own[..<w.lowerBound])).standardizedFileURL.path
        }
        // Remote and main branch are the repository's, asked where its own checkout is. One that is not looked at is asked in this one.
        let main = common.hasSuffix("/.git") ? String(common.dropLast(5)) : common, there = WorkFolder.mayLook(main, home: home) && FileManager.default.fileExists(atPath: main) ? main : top
        var p = GitPlace(top: top, common: common)
        if let h = run(["rev-parse", "--verify", "-q", "HEAD"], in: top)?.trimmingCharacters(in: .whitespacesAndNewlines), Self.complete(h[...]) { p.head = h }
        p.branch = run(["symbolic-ref", "-q", "--short", "HEAD"], in: top).map { Text.safe($0.trimmingCharacters(in: .whitespacesAndNewlines), max: 80) }.flatMap { $0.isEmpty ? nil : $0 }
        p.remote = run(["remote", "get-url", "origin"], in: there).flatMap { Self.address($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        p.main = Self.mainRef(run(["symbolic-ref", "-q", "--short", "refs/remotes/origin/HEAD"], in: there), run(["for-each-ref", "--format=%(refname:short)", "refs/heads/main", "refs/heads/master"], in: there))
        return p
    }
    static func mainRef(_ origin: String?, _ local: String?) -> String? {
        if let o = origin?.trimmingCharacters(in: .whitespacesAndNewlines), o.hasPrefix("origin/"), o.count > 7 { return Text.safe(o, max: 80) }
        let names = (local ?? "").split(separator: "\n").map(String.init); return names.contains("main") ? "main" : names.contains("master") ? "master" : nil
    }
    /// Where a remote is, without any login: `host/owner/name`, or the folder of one on this Mac. nil for one that looks like it holds a key.
    static func address(_ url: String) -> String? {
        guard !url.isEmpty, !url.contains(where: \.isWhitespace) else { return nil }
        var s = url
        func host(_ h: String) -> String { var h = h; if let at = h.lastIndex(of: "@") { h = String(h[h.index(after: at)...]) }; return h }
        if let r = s.range(of: "://") {
            let scheme = s[..<r.lowerBound].lowercased(); s = String(s[r.upperBound...])
            if scheme != "file" {
                // The login and the port are not part of where it is.
                var h = host(String(s.prefix { $0 != "/" })); let path = String(s.drop { $0 != "/" }); if let colon = h.firstIndex(of: ":") { h = String(h[..<colon]) }
                s = h + path
            }
        } else if !s.hasPrefix("/"), let colon = s.firstIndex(of: ":"), !s[..<colon].contains("/") {
            s = host(String(s[..<colon])) + "/" + s[s.index(after: colon)...]
        }
        while s.hasSuffix("/") { s.removeLast() }; if s.lowercased().hasSuffix(".git") { s.removeLast(4) }
        return clean(s)
    }
    private static func clean(_ s: String) -> String? { let t = Text.safe(s, max: 200); return t.isEmpty || t != s || SecretText.found(in: t) ? nil : t }

    /// Every branch head of the project, and those of origin. Tags are never work.
    func tips(_ top: String) -> String? {
        run(["for-each-ref", "--format=%(objectname) %(refname)", "refs/heads", "refs/remotes/origin"], in: top).map { Text.shortHash($0) }
    }
    func factList(in top: String, since: Double, main: String?, most: Int) -> GitCommitList? {
        let from = "--since=" + Date(timeIntervalSince1970: max(0, since)).formatted(.iso8601), n = "--max-count=\(max(1, min(most, 90_000)))"
        func ids(_ refs: [String]) -> [String]? { run(["rev-list", n, from] + refs + ["--"], in: top, limit: 20).map { $0.split(separator: "\n").filter { Self.complete($0) }.map(String.init) } }
        guard let all = ids(["--branches", "--remotes=origin"]) else { return nil }
        // A main branch that is not there any more leaves the others as they are.
        let onMain = main.flatMap { m in m.hasPrefix("-") ? nil : ids([m]) } ?? []
        return GitCommitList(all: all, onMain: Set(onMain))
    }

    static let fields = "%x1e%H%x1f%P%x1f%at%x1f%ct%x1f%an%x1f%ae%x1f%s%x1f%(trailers:key=Co-authored-by,valueonly,separator=%x1d)%x1f%b"
    /// Those with too many files to read in one go are asked for alone, and then without their files.
    func factCommits(_ ids: [String], in top: String) -> [GitCommitFact]? {
        let ids = ids.filter { Self.complete($0[...]) }; guard !ids.isEmpty else { return [] }
        if let out = log(ids, in: top, files: true) { return Self.facts(out, asked: ids) }
        if ids.count > 1 {
            let half = ids.count / 2; guard let a = factCommits(Array(ids[..<half]), in: top), let b = factCommits(Array(ids[half...]), in: top) else { return nil }; return a + b
        }
        return log(ids, in: top, files: false).map { Self.facts($0, asked: ids).map { var c = $0; c.files = nil; return c } }
    }
    private func log(_ ids: [String], in top: String, files: Bool) -> String? {
        run(["-c", "log.showRoot=true", "log", "--no-walk=unsorted", "--ignore-missing", "-z", "--no-ext-diff", "--no-textconv", "--no-renames", "--no-show-signature", "--no-mailmap", "--format=" + Self.fields] + (files ? ["--numstat"] : []) + ids + ["--"], in: top, limit: 20)
    }
    /// One header for each commit, then a line for each of its files. Only the first two tabs of a line belong to git: the rest up to the zero is the name.
    static func facts(_ out: String, asked: [String]) -> [GitCommitFact] {
        let wanted = Set(asked); var all: [GitCommitFact] = [], one: GitCommitFact?, hidden = 0
        func finish() { if let c = one { all.append(c) }; one = nil }
        for part in out.split(separator: "\0", omittingEmptySubsequences: true) {
            if part.first == "\u{1e}" {
                finish(); let f = part.dropFirst().split(separator: "\u{1f}", maxSplits: 8, omittingEmptySubsequences: false)
                guard f.count == 9, complete(f[0]), wanted.contains(String(f[0])) else { continue }
                func time(_ s: Substring) -> Double? { Double(s).flatMap { (0...4_102_444_800).contains($0) ? $0 : nil } }
                func words(_ s: Substring, _ most: Int) -> String? { let t = Text.safe(String(s), max: most); return t.isEmpty ? nil : t }
                let parents = f[1].split(separator: " ").filter { complete($0) }.map(String.init)
                let co = f[7].split(separator: "\u{1d}").compactMap { words($0, 120) }.prefix(20)
                let reverts = f[8].firstMatch(of: #/This reverts commit ([0-9a-f]{40}|[0-9a-f]{64})/#).map { String($0.1) }
                // A merge has no list of its own, so nothing is known of its files.
                one = GitCommitFact(sha: String(f[0]), parents: parents, authoredAt: time(f[2]), committedAt: time(f[3]), author: words(f[4], 120), email: words(f[5], 120), subject: words(f[6], 300),
                                    coauthors: Array(co), reverts: reverts, files: parents.count > 1 ? nil : [])
                hidden = 0
            } else if one != nil, one?.files != nil {
                let line = part.first == "\n" ? part.dropFirst() : part
                let p = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false); guard p.count == 3, !p[2].isEmpty else { continue }
                let added = Int(p[0]), removed = Int(p[1]); guard added != nil || p[0] == "-", removed != nil || p[1] == "-" else { continue }
                var name = Text.safe(String(p[2]), max: 400)
                if name.isEmpty || SecretText.found(in: name) { hidden += 1; name = "(hidden \(hidden))" }
                one?.files?.append(.init(path: name, added: added, removed: removed))
            }
        }
        finish(); return all
    }
}
