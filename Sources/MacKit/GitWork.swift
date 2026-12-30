import Foundation
import HelperCore

/// Finds the commits a chat made in the repositories it worked in, with `GitLook`'s walls around git.
extension GitLook {
    struct Commit: Equatable { var sha: String, at: Date, files = 0, added: Int? = 0, removed: Int? = 0 }
    private static let shape = "--format=%x" + "01%H %ct"
    /// `shas` as a chat wrote them. One that is not in this repository is left out.
    func commits(_ shas: [String], in folder: String) -> [Commit] {
        let some = shas.filter { (7...40).contains($0.count) && $0.allSatisfy(\.isHexDigit) }.prefix(400); guard !some.isEmpty else { return [] }
        let out = run(["log", "--no-walk=unsorted", "--ignore-missing", "--no-ext-diff", "--no-textconv", "--no-renames", "--no-show-signature", "--numstat", Self.shape] + some + ["--"], in: folder, limit: 8) ?? ""
        return Self.commits(out).filter { c in some.contains { c.sha.hasPrefix($0) } }       // with nothing it knows git shows the newest one instead
    }
    /// Made on a branch here in these seconds, by git's own clock for commits. More than one is no answer.
    func commit(between a: Date, _ b: Date, in folder: String) -> Commit? {
        let from = Int(a.timeIntervalSince1970) - 1, to = Int(b.timeIntervalSince1970) + 1; guard to - from <= 900 else { return nil }
        let l = Self.commits(run(["log", "--branches", "HEAD", "--since=@\(from)", "--until=@\(to)", "-n", "3", "--no-ext-diff", "--no-textconv", "--no-renames", "--no-show-signature", "--numstat", Self.shape, "--"], in: folder, limit: 8) ?? "").filter { Int($0.at.timeIntervalSince1970) >= from && Int($0.at.timeIntervalSince1970) <= to }
        return l.count == 1 ? l[0] : nil
    }
    /// Those of them that are on no branch of a remote, as last fetched. nil: not read.
    func unsent(_ shas: [String], in folder: String) -> Set<String>? {
        shas.isEmpty ? [] : run(["rev-list", "--max-count=20000"] + shas + ["--not", "--remotes", "--"], in: folder, limit: 8).map { Set($0.split(separator: "\n").map(String.init)) }
    }
    static func commits(_ out: String) -> [Commit] {
        // A commit can name any time, and one far beyond every calendar would stop the program that counts with it. Such a commit is left out, with its lines.
        var l: [Commit] = [], isIn = false
        for x in out.split(separator: "\n") {
            if x.first == "\u{1}" { let p = x.dropFirst().split(separator: " "); isIn = false; if p.count == 2, p[0].count >= 40, let t = Double(p[1]), (0...4_102_444_800).contains(t) { l.append(Commit(sha: String(p[0]), at: Date(timeIntervalSince1970: t))); isIn = true }; continue }
            let p = x.split(separator: "\t", maxSplits: 2); guard isIn, p.count == 3, !l.isEmpty else { continue }
            l[l.count - 1].files += 1; if let a = Int(p[0]), let r = Int(p[1]), let ha = l[l.count - 1].added, let hr = l[l.count - 1].removed { l[l.count - 1].added = ha + a; l[l.count - 1].removed = hr + r } else { l[l.count - 1].added = nil; l[l.count - 1].removed = nil }
        }
        return l
    }
}

extension GHCommand {
    /// One question for up to 50 pull requests of any repositories on this server. A chat can hold any address, so only a server `gh` is signed in to (`known`) is ever asked.
    func pulls(_ host: String, _ asked: [WorkPull], known: Set<String>, now: Date = Date()) -> (pulls: [WorkPull], why: GitHubWhy?) {
        let some = Array(asked.filter { $0.host == host && GitHubName.asked($0.repo) != nil && GitHubName.asked($0.repo)?.host == nil && $0.number > 0 }.prefix(50)); guard !some.isEmpty, known.contains(host), GitHubName.isHost(host) else { return ([], nil) }
        let q = some.enumerated().map { i, p in let r = p.repo.split(separator: "/"); return "r\(i):repository(owner:\"\(r[0])\",name:\"\(r[1])\"){pullRequest(number:\(p.number)){state commits(last:1){nodes{commit{statusCheckRollup{state}}}}}}" }.joined(separator: " ")
        return Self.pulls(launch(gh, ["api", "graphql", "-i", "--hostname", host, "-f", "query=query{\(q)}"], 25, surroundings).out, some, now)
    }
    static func pulls(_ out: String, _ some: [WorkPull], _ now: Date) -> (pulls: [WorkPull], why: GitHubWhy?) {
        struct All: Decodable {
            struct Repo: Decodable { var pullRequest: Pull? }; struct Pull: Decodable { var state: String?, commits: Commits? }; struct Commits: Decodable { var nodes: [Node?]? }
            struct Node: Decodable { var commit: Commit? }; struct Commit: Decodable { var statusCheckRollup: Roll? }; struct Roll: Decodable { var state: String? }
            var data: [String: Repo?]?
        }
        if let w = refusal(out) { return ([], w) }
        guard let all: All = body(out), let data = all.data else { return ([], .unknown) }
        return (some.enumerated().map { i, p in
            var p = p; guard let x = (data["r\(i)"] ?? nil)?.pullRequest else { p.why = .noAccess; p.at = now; return p }; p.at = now
            p.state = switch x.state { case "OPEN": .open; case "MERGED": .merged; case "CLOSED": .closed; default: .unknown }
            let c = x.commits?.nodes?.first ?? nil
            p.checks = switch c?.commit?.statusCheckRollup?.state { case nil: c?.commit == nil ? .unknown : WorkPull.Checks.none; case "SUCCESS": .passed; case "FAILURE", "ERROR": .failed; case "PENDING", "EXPECTED": .running; default: .unknown }
            return p
        }, nil)
    }
}

extension GitHubReader: WorkReading {
    func commits(_ chat: ChatMade, until end: Date) async -> (commits: [WorkCommit], isWhole: Bool) {
        guard !chat.commits.isEmpty || !chat.quiet.isEmpty else { return ([], true) }; let me = self, bins = places.bins.filter { !$0.hasPrefix(home) }
        return await away {
            guard let at = GitLook.find(bins, developer: me.developer(), home: me.home).path else { return (chat.commits.map { WorkCommit(sha: $0, link: .named) }, true) }
            let git = GitLook(git: at, home: me.home); var out: [WorkCommit] = [], left = chat.commits, quiet = chat.quiet.suffix(40).map { $0 }
            for f in GitPlaces.find(chat.folders, home: me.home, limit: 6).repos.map({ $0.tops[0] }) {
                guard Date() < end else { return (out + left.map { WorkCommit(sha: $0, link: .named) }, false) }
                var here = git.commits(left, in: f).map { ($0, WorkLink.named) }; left.removeAll { s in here.contains { $0.0.sha.hasPrefix(s) } }
                quiet.removeAll { q in if Date() < end, let c = git.commit(between: q.from, q.to, in: f), !here.contains(where: { $0.0.sha == c.sha }) { here.append((c, .time)); return true }; return false }
                guard !here.isEmpty else { continue }; let unsent = git.unsent(here.map(\.0.sha), in: f), repo = git.run(["remote", "-v"], in: f).flatMap { GitLook.remotes($0, known: []).first { $0.name == "origin" } ?? GitLook.remotes($0, known: []).first }?.remote.name
                for (c, l) in here where !out.contains(where: { $0.sha == c.sha }) { out.append(WorkCommit(sha: c.sha, link: l, at: c.at, repo: repo, files: c.files, added: c.added, removed: c.removed, sent: unsent.map { !$0.contains(c.sha) })) }
            }
            // Named by the chat and not found: rewritten since, or its folder is gone. It was made all the same.
            return (out + left.map { WorkCommit(sha: $0, link: .named) }, quiet.isEmpty || Date() < end)
        }
    }
    func pulls(host: String, _ asked: [WorkPull], known: Set<String>) async -> (pulls: [WorkPull], why: GitHubWhy?) {
        let me = self; return await away { GHCommand.find(me.places.bins, home: me.home, mayScript: me.mayScript).path.map { GHCommand(gh: $0, home: me.home).pulls(host, asked, known: known) } ?? ([], .noGH) }
    }
}
extension MacEngine: WorkReading {
    public nonisolated func commits(_ chat: ChatMade, until end: Date) async -> (commits: [WorkCommit], isWhole: Bool) { await GitHubReader().commits(chat, until: end) }
    public nonisolated func pulls(host: String, _ asked: [WorkPull], known: Set<String>) async -> (pulls: [WorkPull], why: GitHubWhy?) { await GitHubReader().pulls(host: host, asked, known: known) }
}
