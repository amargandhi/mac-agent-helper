import Foundation
import HelperCore
import Testing
@testable import MacKit

@Suite struct GitFactsTests {
    typealias Place = GitLookTests.Place

    @Test func whereARemoteIsWithoutItsLogin() {
        let cases: [(String, String?)] = [
            ("https://github.com/ann/tool.git", "github.com/ann/tool"), ("https://ann:a@github.com/ann/tool.git", "github.com/ann/tool"),
            ("git@github.com:ann/tool.git", "github.com/ann/tool"), ("ssh://git@gitlab.example.com:2222/team/app/", "gitlab.example.com/team/app"),
            ("file:///Users/a/repos/tool.git", "/Users/a/repos/tool"), ("/Users/a/repos/tool", "/Users/a/repos/tool"),
            ("", nil), ("https://github.com/ann/two words", nil),
        ]
        for (url, want) in cases { #expect(GitLook.address(url) == want, "\(url)") }
        #expect(GitLook.mainRef("origin/trunk\n", nil) == "origin/trunk" && GitLook.mainRef(nil, "master\n") == "master" && GitLook.mainRef(nil, "main\nmaster\n") == "main" && GitLook.mainRef(nil, "") == nil)
    }

    @Test func aWorktreeBelongsToItsRepository() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool", "https://ann:a@github.com/ann/tool.git")
        try p.sh("cd \(f) && mkdir -p src/deep && git worktree add -q -b side \(p.home)/tool-side")
        let main = try #require(p.look.place(f + "/src/deep")), side = try #require(p.look.place(p.home + "/tool-side"))
        // macOS gives /private/tmp as /tmp once a path is made standard.
        func real(_ s: String) -> String { URL(fileURLWithPath: s).standardizedFileURL.path }
        #expect(main.top == real(f) && main.common == real(f) + "/.git" && main.remote == "github.com/ann/tool" && main.main == "main" && main.branch == "main" && main.head?.count == 40, "\(main)")
        #expect(side.top == real(p.home + "/tool-side") && side.common == main.common && side.remote == main.remote && side.branch == "side" && side.head == main.head, "\(side)")
        #expect(p.look.place(p.home) == nil)
    }

    @Test func commitsWithTheirFilesAndWhatBecameOfThem() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool")
        try p.sh("""
            cd \(f) && printf 'a\\nb\\n' > two.txt && printf '\\000\\001' > pic.bin && git add . && git commit -qm 'Add two' -m "$(printf 'Co-authored-by: Test One <one@example.com>\\nCo-authored-by: Test Two <two@example.com>')"
            git checkout -qb side && echo s >> a.txt && git commit -qam 'On the side' && git checkout -q main && git merge -q --no-ff side -m 'Join side'
            git revert --no-edit $(git rev-parse side) > /dev/null && git checkout -qb gone && echo g > g.txt && git add g.txt && git commit -qm 'Left behind'
            """)
        let list = try #require(p.look.factList(in: f, since: 0, main: "main", most: 100))
        #expect(list.all.count == 6 && list.onMain.count == 5, "\(list)")
        let facts = try #require(p.look.factCommits(list.all, in: f)), by = Dictionary(uniqueKeysWithValues: facts.map { ($0.subject ?? "", $0) })
        #expect(facts.count == 6 && facts.map(\.sha) == list.all)
        let two = try #require(by["Add two"]); #expect(two.coauthors == ["Test One <one@example.com>", "Test Two <two@example.com>"] && two.author == "a" && two.email == "a@example.com" && two.parents.count == 1, "\(two)")
        #expect(two.files?.sorted { $0.path < $1.path } == [.init(path: "pic.bin", added: nil, removed: nil), .init(path: "two.txt", added: 2, removed: 0)], "\(String(describing: two.files))")
        let join = try #require(by["Join side"]); #expect(join.parents.count == 2 && join.files == nil)
        let side = try #require(by["On the side"]), back = try #require(facts.first { $0.subject?.hasPrefix("Revert") == true })
        #expect(back.reverts == side.sha && back.files?.first?.removed == 1, "\(back)")
        #expect(by["one"]?.files == [.init(path: "a.txt", added: 1, removed: 0)] && by["one"]?.parents.isEmpty == true)
        #expect(!list.onMain.contains(try #require(by["Left behind"]).sha))
        // From a time on, and one that is not there.
        #expect(p.look.factList(in: f, since: Date().timeIntervalSince1970 + 3600, main: "main", most: 100)?.all.isEmpty == true)
        #expect(p.look.factCommits([String(repeating: "a", count: 40)], in: f)?.isEmpty == true)
        let tips = p.look.tips(f); try p.sh("cd \(f) && git checkout -q main && echo n >> a.txt && git commit -qam next"); #expect(tips != nil && p.look.tips(f) != tips)
    }

    @Test func tooMuchAtOnceIsAskedInParts() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool")
        try p.sh("cd \(f) && for i in 1 2 3 4; do echo $i > f$i.txt; git add .; git commit -qm c$i; done")
        let ids = try #require(p.look.factList(in: f, since: 0, main: nil, most: 10)).all
        var git = p.look; let launch = git.launch
        // Any answer with more than one commit is too long.
        git.launch = { path, args, limit, env in let r = launch(path, args, limit, env); return args.filter { $0.count == 40 }.count > 1 && args.contains("--numstat") ? .init(status: nil, out: "", timedOut: false) : r }
        let facts = try #require(git.factCommits(ids, in: f)); #expect(facts.map(\.sha) == ids && facts.allSatisfy { $0.files?.count == 1 })
        git.launch = { path, args, limit, env in args.contains("--numstat") ? .init(status: nil, out: "", timedOut: false) : launch(path, args, limit, env) }
        let bare = try #require(git.factCommits(Array(ids.prefix(2)), in: f)); #expect(bare.count == 2 && bare.allSatisfy { $0.files == nil && $0.subject != nil })
    }
}
