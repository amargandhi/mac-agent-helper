import Foundation
import HelperCore
import Testing
@testable import MacKit

/// Made-up repositories, some of them hostile. Everything lives in a folder of its own, and the test's git never sees the person's settings.
@Suite struct GitLookTests {
    struct Place {
        let home: String, git: String
        init() throws {
            home = "/private/tmp/ahgit-" + UUID().uuidString.prefix(8); try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
            git = try #require(GitLook.find(developer: ToolReader().developer(ToolReader())).path, "this Mac has a git")
        }
        func done() { try? FileManager.default.removeItem(atPath: home) }
        @discardableResult func sh(_ s: String) throws -> String {
            let r = Abandon.run("/bin/zsh", ["-fc", "set -e\n" + s], limit: 60, env: ["PATH": (git as NSString).deletingLastPathComponent + ":/usr/bin:/bin", "HOME": home, "GIT_AUTHOR_NAME": "a", "GIT_AUTHOR_EMAIL": "a@example.com", "GIT_COMMITTER_NAME": "a", "GIT_COMMITTER_EMAIL": "a@example.com"])
            try #require(r.ok, "\(r.out)"); return r.out
        }
        func repo(_ n: String, _ url: String = "https://github.com/ann/tool.git") throws -> String {
            try sh("mkdir -p \(home)/\(n) && cd \(home)/\(n) && git init -q -b main . && echo one > a.txt && git add a.txt && git commit -qm one && git remote add origin '\(url)'"); return home + "/" + n
        }
        var look: GitLook { GitLook(git: git, home: home) }
        func seen(_ f: String) throws -> GitLook.Seen { guard case .seen(let s) = look.look(f, known: []) else { throw Failure(.failed, "not seen") }; return s }
    }

    @Test func branchAndOpenWork() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool")
        var s = try p.seen(f); #expect(s.remote.name == "ann/tool" && s.copy.branch == "main" && s.copy.uncommitted == 0 && s.copy.unpushed == 1 && s.way != .gh, "\(s)")
        // The remote has the first commit; two are made since, one file is changed, one is new, one was renamed.
        try p.sh("cd \(f) && git update-ref refs/remotes/origin/main HEAD && git branch -q --set-upstream-to=origin/main && echo b > b.txt && git add . && git commit -qm b && git mv b.txt c.txt && git commit -qm c && echo two >> a.txt && echo n > new.txt && git mv c.txt 'd e.txt'")
        s = try p.seen(f); #expect(s.copy.uncommitted == 3 && s.copy.unpushed == 2 && s.copy.branch == "main", "\(s)")
        try p.sh("cd \(f) && git checkout -q --detach"); #expect(try p.seen(f).copy.branch == nil)
        // Nothing committed yet.
        try p.sh("mkdir \(p.home)/new && cd \(p.home)/new && git init -q -b main . && git remote add origin git@github.com:ann/new.git && echo x > x"); s = try p.seen(p.home + "/new")
        #expect(s.copy.unpushed == 0 && s.copy.uncommitted == 1 && s.way == .ssh && s.remote.name == "ann/new")
    }
    @Test func howGitSignsIn() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool")
        try p.sh("git config --global credential.https://github.com.helper '' && git config --global --add credential.https://github.com.helper '!/opt/homebrew/bin/gh auth git-credential'"); #expect(try p.seen(f).way == .gh)
        try p.sh("git config --global --unset-all credential.https://github.com.helper; git config --global credential.helper osxkeychain"); #expect(try p.seen(f).way == .keychain)
        // The person's own rewriting of addresses counts, as it does when they push.
        try p.sh("git config --global url.git@github.com:.insteadOf https://github.com/"); #expect(try p.seen(f).way == .ssh)
        // A login in an address is seen to be there and goes nowhere.
        try p.sh("git config --global --unset-all url.git@github.com:.insteadOf; cd \(f) && git remote set-url origin https://ann:madeupword@github.com/ann/tool"); let s = try p.seen(f)
        #expect(s.way == .address && !"\(s)".contains("madeupword"))
        let other = try p.repo("other", "https://example.com/ann/tool"); if case .notGitHub = p.look.look(other, known: []) {} else { Issue.record("example.com is not GitHub") }
        if case .seen(let s) = p.look.look(other, known: ["example.com"]) { #expect(s.remote.host == "example.com") } else { Issue.record("gh is signed in there") }
    }
    /// A fork is where the push goes, though the branch comes from the first one.
    @Test func whereAPushGoes() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool"); try p.sh("git config --global credential.helper '' && git config --global --add credential.helper '!/x/gh auth git-credential'; cd \(f) && git remote add mine https://github.com/bob/tool && git update-ref refs/remotes/origin/main HEAD && git branch -q --set-upstream-to=origin/main")
        #expect(try p.seen(f).remote.name == "ann/tool"); try p.sh("cd \(f) && git config remote.pushDefault mine"); #expect(try p.seen(f).remote.name == "bob/tool" && p.seen(f).way == .gh)
        try p.sh("cd \(f) && git config branch.main.pushRemote origin"); #expect(try p.seen(f).remote.name == "ann/tool")
        try p.sh("cd \(f) && git remote add lab https://example.com/x/y && git config branch.main.pushRemote lab"); #expect(try p.seen(f).way == .other, "it goes somewhere else")
        try p.sh("cd \(f) && git config --unset branch.main.pushRemote && git config --unset remote.pushDefault && git remote set-url --add --push origin https://github.com/a/one && git remote set-url --add --push origin https://github.com/a/two"); #expect(try p.seen(f).way == .other, "to two places at once")
    }
    /// Every program a repository can name leaves a mark when it is started. With either wall alone none is.
    @Test(arguments: [true, false]) func aHostileRepositoryStartsNothing(_ bothWalls: Bool) throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("bad"), mark = p.home + "/mark"
        try p.sh("""
        mkdir \(p.home)/x; for n in fs clean smudge process hook pager ssh cred ext diff text; do printf '#!/bin/sh\\ntouch \(mark)-%s\\ncat\\n' $n > \(p.home)/x/$n; chmod +x \(p.home)/x/$n; done
        for n in post-index-change pre-auto-gc reference-transaction post-checkout; do cp \(p.home)/x/hook \(p.home)/x/$n; done
        cd \(f); printf '*.txt filter=bad diff=bad\\n' > .gitattributes; git add .; git commit -qm x
        git config core.fsmonitor \(p.home)/x/fs; git config core.hooksPath \(p.home)/x; git config core.pager \(p.home)/x/pager; git config core.sshCommand \(p.home)/x/ssh
        git config filter.bad.clean \(p.home)/x/clean; git config filter.bad.smudge \(p.home)/x/smudge; git config filter.bad.required true; git config 'filter.a b.process' \(p.home)/x/process
        git config credential.helper '!\(p.home)/x/cred'; git config diff.bad.command \(p.home)/x/diff; git config diff.bad.textconv \(p.home)/x/text; git config diff.external \(p.home)/x/diff; git config pager.status \(p.home)/x/pager
        git config remote.more.url 'ext::\(p.home)/x/ext'; git config remote.more.promisor true; git config remote.more.partialclonefilter blob:none; git config extensions.partialclone more
        echo two >> a.txt; touch -t 203001010101 a.txt
        """)
        func marks() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: p.home))?.filter { $0.hasPrefix("mark-") } ?? [] }
        try #require(marks().isEmpty)
        let before = try p.sh("cd \(f) && find .git -type f -exec stat -f '%N %m %z' {} + | sort")
        if bothWalls { let s = try p.seen(f); #expect(s.copy.branch == "main" && s.copy.notCompared == 1 && s.copy.uncommitted == 0, "\(s)") }
        else {
            // The settings alone: the same questions with no wall around git.
            let bare = GitLook(git: p.git, home: p.home) { path, args, limit, env in Abandon.run(args[2], Array(args.dropFirst(3)), limit: limit, group: true, env: env, errors: false) }; _ = bare.look(f, known: [])
            // The wall alone: none of the settings are overruled.
            let r = Abandon.run(GitLook.wall, ["-p", p.look.rules, p.git, "-C", f, "status", "--porcelain=v2"], limit: 10, env: ["PATH": "/usr/bin:/bin", "HOME": p.home]); #expect(!r.timedOut)
        }
        #expect(marks().isEmpty, "\(marks())")
        #expect(try p.sh("cd \(f) && find .git -type f -exec stat -f '%N %m %z' {} + | sort") == before, "nothing in it was written")
        // The danger is real: git as anybody runs it starts one.
        _ = Abandon.run(p.git, ["-C", f, "status"], limit: 10, env: ["PATH": "/usr/bin:/bin", "HOME": p.home]); #expect(!marks().isEmpty)
    }
    @Test func theWallHolds() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool"); try p.sh("mkdir -p \(p.home)/Documents \(p.home)/.ssh && echo '[user]\n\tname = seen' > \(p.home)/Documents/c && cp \(p.home)/Documents/c \(p.home)/.ssh/c && cp \(p.home)/Documents/c \(p.home)/open")
        func name(_ x: String) -> String? { p.look.run(["config", "--file", "\(p.home)/\(x)", "user.name"], in: f) }
        #expect(name("open") == "seen\n" && name("Documents/c") == nil && name(".ssh/c") == nil)
        #expect(p.look.run(["commit", "--allow-empty", "-m", "x"], in: f) == nil && p.look.run(["update-ref", "refs/heads/z", "HEAD"], in: f) == nil && p.look.run(["ls-remote", "https://github.com/git/git"], in: f) == nil)
        // No wall, no look.
        #expect(GitLook(git: p.git, home: p.home + "/\"").run(["version"], in: f) != nil, "an odd home does not open it")
        var none = p.look; none.launch = { _, a, l, e in Abandon.run(GitLook.wall, ["-p", "(version 1)(nonsense)"] + a.dropFirst(2), limit: l, env: e, errors: false) }; if case .unread = none.look(f, known: []) {} else { Issue.record("it ran without a wall") }
    }
    @Test func placesAreFoundOnce() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool"); try p.sh("mkdir -p \(f)/src/deep \(p.home)/plain \(p.home)/Documents/r && cd \(f) && git worktree add -q ../two")
        let x = GitPlaces.find([f + "/src/deep", f, p.home + "/two", p.home + "/plain", p.home + "/gone", "/Volumes/None/x", p.home + "/Documents/r"], home: p.home, limit: 10)
        #expect(x.repos.count == 1 && x.repos[0].tops.map { ($0 as NSString).lastPathComponent } == ["tool", "two"] && x.left >= 2, "\(x)")
        let g = try p.repo("other"); #expect(GitPlaces.find([f, p.home + "/two", g], home: p.home, limit: 1).left == 1 && GitPlaces.find([f, p.home + "/two"], home: p.home, limit: 9, each: 1).repos.map(\.more) == [1])
        #expect(try p.seen(p.home + "/two").copy.branch == "two")
    }
    /// `.git` itself is read by the helper, not by git. A pipe there would be waited for without end, a huge file would fill the memory, and a link could lead anywhere.
    @Test(.timeLimit(.minutes(1))) func anOddGitFileIsNotWaitedFor() async throws {
        let p = try Place(); defer { p.done() }; try p.sh("mkdir -p \(p.home)/pipe \(p.home)/huge \(p.home)/link \(p.home)/away \(p.home)/Documents/r && mkfifo \(p.home)/pipe/.git && dd if=/dev/zero of=\(p.home)/huge/.git bs=1 count=0 seek=2147483648 2>/dev/null && ln -s \(p.home)/Documents/r \(p.home)/link/.git && ln -s /Volumes/None/x \(p.home)/away/.git")
        let all = ["pipe", "huge", "link", "away"].map { p.home + "/" + $0 }, x = GitPlaces.find(all, home: p.home, limit: 10); #expect(x.left == 2 && x.repos.map { ($0.tops[0] as NSString).lastPathComponent } == ["pipe", "huge"], "\(x)")
        for f in all { #expect(WorkFolder.gitFile(f) == nil); #expect(ProjectName.from(f, home: p.home) == (f as NSString).lastPathComponent) }
        let c = await GitHubReader(home: p.home, developer: { ToolReader().developer(ToolReader()) }).copies(in: all, known: []); #expect(c.found.isEmpty && c.notLooked == 4, "\(c)")
        let f = try p.repo("tool"); try p.sh("cd \(f) && git worktree add -q ../two"); #expect(WorkFolder.gitFile(p.home + "/two")?.hasPrefix("gitdir: ") == true && ProjectName.from(p.home + "/two", home: p.home) == "tool")
    }
    /// The name of a filter need not be text. One that cannot be overruled by its name is not asked about.
    @Test func aFilterWithNoReadableName() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool")
        try p.sh("cd \(f) && printf '[filter \"x\\377y\"]\\n\\tclean = touch \(p.home)/mark-odd; cat\\n' >> .git/config && printf 'a.txt filter=x\\377y\\n' > .gitattributes && echo two >> a.txt && touch -t 203001010101 a.txt")
        let s = try p.seen(f); #expect(s.copy.uncommitted == nil && s.copy.branch == nil && !FileManager.default.fileExists(atPath: p.home + "/mark-odd"), "\(s)")
    }
    /// A commit in five worktrees is one commit, and one on a branch nobody has open is not forgotten.
    @Test func commitsAreCountedOnce() async throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool")
        try p.sh("cd \(f) && git update-ref refs/remotes/origin/main HEAD && echo b > b && git add . && git commit -qm b && git checkout -qb old && echo c > c && git add . && git commit -qm c && git checkout -q main && for i in 1 2 3; do git worktree add -q ../w$i; done && cd ../w3 && echo d > d && git add . && git commit -qm d")
        try p.sh("mkdir \(p.home)/lone && cd \(p.home)/lone && git init -q . && echo x > x && git add . && git commit -qm x"); let r = GitHubReader(home: p.home, developer: { ToolReader().developer(ToolReader()) })
        let c = await r.copies(in: [f, p.home + "/w1", p.home + "/w2", p.home + "/w3", p.home + "/lone"], known: []); #expect(c.found.count == 4 && c.found.map { $0.copy.unpushed } == [1, 1, 1, 2] && c.noAddress == 1 && c.notLooked == 0)
        #expect(c.whole == ["github.com/ann/tool": .init(unpushed: 3, elsewhere: 1)], "\(c.whole)")
    }
    @Test func readsWhatGitSays() {
        let s = GitLook.status("# branch.oid abc\0# branch.head a\u{1b}[31mb\0# branch.upstream up/x\01 .M N... 100644 100644 100644 a b my file\02 R. N... 100644 100644 100644 a b R100 new\0old\0? n\0u UU N... 1 2 3 4 a b c d\0")
        #expect(s.files == 4 && s.changed == ["my file"] && s.upstream == "up/x" && s.branch?.contains("\u{1b}") == false && !s.isNew)
        #expect(GitLook.filters("filter.lfs.clean\0filter.a.b.process\0core.x\0filter.required\0") == ["a.b", "lfs"])
        let r = GitHubName.remote("https://github.com/a/b")!, gh = "!/x/gh auth git-credential"
        func w(_ x: (String, String)...) -> GitHubRepo.Way { GitLook.way(x.map { (key: $0.0, value: $0.1) }, r) }
        #expect(w(("credential.helper", "osxkeychain"), ("credential.https://github.com.helper", ""), ("credential.https://github.com.helper", gh)) == .gh, "as gh sets it up")
        #expect(w(("credential.helper", "osxkeychain"), ("credential.https://github.com.helper", gh)) == .keychain && w(("credential.helper", "!evil; gh auth git-credential")) == .other && w(("credential.helper", "!/x/other auth git-credential")) == .other && w() == .other)
        #expect(w(("credential.helper", gh), ("credential.https://github.com/a/b.helper", "store")) == .other && w(("credential.helper", gh), ("credential.https://github.com/z.helper", "store")) == .gh && w(("credential.helper", gh), ("credential.https://example.com.helper", "store")) == .gh && w(("credential.helper", gh), ("credential.https://github.com.username", "bob")) == .other)
        #expect(GitLook.settings("a.b\nx\ny\0c.d\0").map(\.value) == ["x\ny", ""])
    }
}
