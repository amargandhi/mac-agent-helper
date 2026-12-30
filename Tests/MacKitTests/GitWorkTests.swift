import Foundation
import HelperCore
import Testing
@testable import MacKit

@Suite struct GitWorkTests {
    @Test func commitsAreFoundAndCounted() async throws {
        let p = try GitLookTests.Place(); defer { p.done() }; let f = try p.repo("tool")
        try p.sh("cd \(f) && git update-ref refs/remotes/origin/main HEAD && printf 'x\\ny\\n' > b.txt && git add . && GIT_COMMITTER_DATE='@1800000000 +0000' git commit -qm b && printf 'z\\n' > a.txt && head -c 50 /dev/zero > bin && git add . && GIT_COMMITTER_DATE='@1800000100 +0000' git commit -qm c")
        let one = try p.sh("cd \(f) && git rev-parse HEAD~1").trimmingCharacters(in: .whitespacesAndNewlines), two = try p.sh("cd \(f) && git rev-parse HEAD").trimmingCharacters(in: .whitespacesAndNewlines), first = try p.sh("cd \(f) && git rev-parse HEAD~2").trimmingCharacters(in: .whitespacesAndNewlines), g = p.look
        let a = g.commits([String(one.prefix(7)), "deadbee"], in: f); #expect(a.map(\.sha) == [one] && a[0].added == 2 && a[0].files == 1 && a[0].at == Date(timeIntervalSince1970: 1_800_000_000), "\(a)")
        #expect(g.commits(["deadbee"], in: f).isEmpty, "one it does not know is not the newest one"); #expect(g.commits(["--all", "HEAD", "$(x)"], in: f).isEmpty); #expect(g.commits([two], in: f).first?.added == nil, "a file that is not text has no lines")
        let t = Date(timeIntervalSince1970: 1_800_000_000); #expect(g.commit(between: t - 2, t + 1, in: f)?.sha == one && g.commit(between: t - 2, t + 101, in: f) == nil && g.commit(between: t + 20, t + 30, in: f) == nil)
        #expect(g.unsent([one, first], in: f) == [one])
        // The whole of it, through the part the helper asks.
        let r = GitHubReader(home: p.home, developer: { ToolReader().developer(ToolReader()) }), (w, isWhole) = await r.commits(ChatMade(run: "r", folders: [f, p.home + "/gone"], commits: [String(first.prefix(8)), "deadbee"], quiet: [.init(from: t, to: t)]), until: .distantFuture); #expect(isWhole)
        let none = await r.commits(ChatMade(run: "r", folders: [f], commits: ["deadbee"], quiet: [.init(from: t, to: t)]), until: .distantPast); #expect(!none.isWhole && none.commits.map(\.sha) == ["deadbee"], "nothing is begun after the end")
        #expect(w.count == 3 && w.first { $0.sha == first }?.sent == true && w.first { $0.sha == first }?.link == .named && w.first { $0.sha == one }?.link == .time && w.first { $0.sha == one }?.sent == false && w.first { $0.sha == "deadbee" }?.at == nil && w[0].repo == "ann/tool", "\(w)")
    }
    @Test func pullRequests() throws {
        let asked = [1, 2, 3].map { WorkPull(host: "github.com", repo: "a/b", number: $0) }, body = #"{"data":{"r0":{"pullRequest":{"state":"MERGED","commits":{"nodes":[{"commit":{"statusCheckRollup":{"state":"SUCCESS"}}}]}}},"r1":{"pullRequest":{"state":"OPEN","commits":{"nodes":[{"commit":{"statusCheckRollup":null}}]}}},"r2":null}}"#
        let s = try GHCommandTests.Stand("printf 'HTTP/2.0 200 OK\\r\\n\\r\\n'; echo '\(body)'"), a = s.gh.pulls("github.com", asked + [WorkPull(host: "github.com", repo: "a/b\")", number: 4)], known: ["github.com"])
        #expect(a.why == nil && a.pulls.map(\.state) == [.merged, .open, .unknown] && a.pulls.map(\.checks) == [.passed, .none, .unknown] && a.pulls[2].why == .noAccess && !s.asked[0].contains("\")\""), "\(a)")
        #expect(try GHCommandTests.Stand("exit 1").gh.pulls("github.com", asked, known: ["github.com"]).why == .offline)
        // Not signed in there: gh is not even started.
        let evil = try GHCommandTests.Stand("echo x"); #expect(evil.gh.pulls("evil.example", [WorkPull(host: "evil.example", repo: "a/b", number: 1)], known: ["github.com"]).pulls.isEmpty && evil.asked.isEmpty)
    }
    /// A commit can name a time beyond every calendar, which would stop the whole helper.
    @Test func aCommitOfAnImpossibleTimeIsLeftOut() async throws {
        let p = try GitLookTests.Place(); defer { p.done() }; let f = try p.repo("tool")
        let sha = try p.sh("cd \(f) && t=$(git write-tree) && printf 'tree %s\\nauthor a <a@example.com> 1800000000 +0000\\ncommitter a <a@example.com> 18446744058328072451 +0000\\n\\nx\\n' $t | git hash-object -t commit -w --stdin --literally && git update-ref refs/heads/odd $(printf 'tree %s\\nauthor a <a@example.com> 1800000000 +0000\\ncommitter a <a@example.com> 18446744058328072451 +0000\\n\\nx\\n' $t | git hash-object -t commit -w --stdin --literally)").split(separator: "\n").first.map(String.init) ?? ""
        try #require(sha.count >= 40); #expect(p.look.commits([sha], in: f).isEmpty)
        let t = Date(timeIntervalSince1970: 1_800_000_000), w = await GitHubReader(home: p.home, developer: { ToolReader().developer(ToolReader()) }).commits(ChatMade(run: "r", folders: [f], commits: [sha], quiet: [.init(from: t, to: t)]), until: .distantFuture)
        #expect(w.commits.map(\.sha) == [sha] && w.commits[0].at == nil, "the chat did name it")
        let two = "\u{1}" + String(repeating: "a", count: 40) + " 5\n1\t1\tx\n\u{1}" + String(repeating: "b", count: 40) + " 18446744058328072451\n9\t9\ty\n"; let l = GitLook.commits(two); #expect(l.count == 1 && l[0].added == 1 && l[0].files == 1, "its lines are nobody else's")
    }
}
