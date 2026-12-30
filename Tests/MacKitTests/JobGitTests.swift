import Foundation
import HelperCore
import Synchronization
import Testing
@testable import MacKit

@Suite struct JobGitTests {
    typealias Place = GitLookTests.Place

    @Test func oneStatusAndOnlyTheDiffThatsNeeded() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool")
        let calls = Mutex(0), launch = p.look.launch
        var git = p.look
        git.launch = { path, args, limit, env in
            calls.withLock { $0 += 1 }
            return launch(path, args, limit, env)
        }
        func count() -> Int { calls.withLock { let n = $0; $0 = 0; return n } }
        let start = try #require(git.look(checkout: f, since: nil)), head = try #require(start.head)
        #expect(start.branch == "main" && start.uncommitted == 0 && start.files == nil)
        #expect(count() == 2)
        #expect(git.look(checkout: f, since: nil) == start)
        #expect(count() == 1)
        let clean = try #require(git.look(checkout: f, since: head))
        #expect(clean.files == 0 && clean.added == 0 && clean.removed == 0)
        #expect(count() == 1)
        try p.sh("cd \(f) && echo new > untracked")
        let still = try #require(git.look(checkout: f, since: head))
        #expect(still.uncommitted == 1 && still.files == 1 && still.added == nil && still.removed == 0)
        #expect(count() == 1)
        try p.sh("cd \(f) && echo two > b && git add b")
        let staged = try #require(git.look(checkout: f, since: head))
        #expect(staged.files == 2 && staged.added == nil && staged.removed == 0)
        #expect(count() == 2)
        try p.sh("cd \(f) && git commit -qm two && echo changed > a.txt")
        let end = try #require(git.look(checkout: f, since: head))
        #expect(end.head != head && end.uncommitted == 2 && end.files == 3 && end.added == nil && end.removed == 1)
        #expect(count() == 2)
        #expect(git.look(checkout: f, since: String(head.prefix(8)))?.files == nil)
        #expect(count() == 1)
    }

    @Test func onlyTheEndNeedsEveryNewFile() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool")
        let head = try #require(p.look.look(checkout: f, since: nil)?.head)
        try p.sh("cd \(f) && mkdir new && echo one > new/a && echo two > new/b")
        #expect(p.look.look(checkout: f, since: nil)?.uncommitted == 1)
        let end = try #require(p.look.look(checkout: f, since: head))
        #expect(end.uncommitted == 2 && end.files == 2 && end.added == nil && end.removed == 0)
    }

    @Test func detachedAndRewritten() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool")
        let head = try #require(p.look.look(checkout: f, since: nil)?.head)
        try p.sh("cd \(f) && echo two >> a.txt && git commit -qam new --amend && git reflog expire --expire=now --all && git prune && git checkout -q --detach")
        let end = try #require(p.look.look(checkout: f, since: head))
        #expect(end.branch == nil && end.head != head && end.uncommitted == 0)
        #expect(end.files == nil && end.added == nil && end.removed == nil)
        #expect(p.look.files(of: [head], in: f).isEmpty)
        #expect(p.look.look(checkout: p.home, since: nil) == nil)
        let missing = GitLook(git: p.home + "/missing", home: p.home)
        #expect(missing.look(checkout: f, since: nil) == nil && missing.files(of: [head], in: f).isEmpty)
    }

    @Test func namesEndOnlyAtZero() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool")
        let head = try #require(p.look.look(checkout: f, since: nil)?.head)
        let odd = "test\tthing\n#\u{1b}end.swift"
        try Data([0, 1, 0]).write(to: URL(fileURLWithPath: f + "/" + odd))
        try p.sh("cd \(f) && echo word > sk-123456789abc && git add . && git commit -qm two")
        let end = try #require(p.look.look(checkout: f, since: head)), next = try #require(end.head)
        #expect(end.files == 2 && end.added == nil && end.removed == nil)
        let found = p.look.files(of: [String(next.prefix(10)), String(repeating: "f", count: 40), head], in: f)
        #expect(found.map(\.sha) == [next, head])
        let first = try #require(found.first)
        #expect(first.files == 2 && first.added == nil && first.removed == nil && first.paths == [Text.safe(odd)])
        #expect(found.last?.paths == ["a.txt"] && found.last?.added == 1)
        try p.sh("cd \(f) && for i in {1..105}; do echo x > n$i; done && git add . && git commit -qm many")
        let many = try #require(p.look.look(checkout: f, since: nil)?.head)
        let c = try #require(p.look.files(of: [many], in: f).first)
        #expect(c.files == 105 && c.paths?.count == 100 && c.added == 105)
    }

    @Test func aMergeHasNoListOfItsOwnAndTheFirstCommitHasEveryFile() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool")
        let root = try #require(p.look.look(checkout: f, since: nil)?.head)
        try p.sh("cd \(f) && git config log.showRoot false && git checkout -qb side && echo two > b && git add b && git commit -qm two && git checkout -q main && git merge -q --no-ff -m join side")
        let head = try #require(p.look.look(checkout: f, since: nil)?.head)
        let found = p.look.files(of: [head, root], in: f)
        #expect(found.map(\.sha) == [head, root])
        let merge = try #require(found.first), first = try #require(found.last)
        #expect(merge.at != nil && merge.files == nil && merge.added == nil && merge.removed == nil && merge.paths == nil)
        #expect(first.files == 1 && first.added == 1 && first.removed == 0 && first.paths == ["a.txt"])
    }

    @Test func onlyAFilteredFileInTheDiffLeavesTheCountsUnknown() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool")
        try p.sh("cd \(f) && git config filter.lfs.process '' && git config filter.lfs.clean cat && echo 'a.txt filter=lfs' > .gitattributes && echo one > b && git add . && git commit -qm attr")
        let head = try #require(p.look.look(checkout: f, since: nil)?.head)
        try p.sh("cd \(f) && echo two >> b")
        let plain = try #require(p.look.look(checkout: f, since: head))
        #expect(plain.uncommitted == 1 && plain.files == 1 && plain.added == 1 && plain.removed == 0)
        try p.sh("cd \(f) && echo two >> a.txt && touch -t 203001010101 a.txt")
        let both = try #require(p.look.look(checkout: f, since: head))
        #expect(both.uncommitted == 1 && both.files == nil && both.added == nil && both.removed == nil)
        // The index now differs, but a.txt is back as it was at the start.
        try p.sh("cd \(f) && git add a.txt && echo one > a.txt")
        let back = try #require(p.look.look(checkout: f, since: head))
        #expect(back.files == 1 && back.added == 1 && back.removed == 0)
    }

    @Test func filtersAreRefreshedAndNeverRun() throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool")
        try p.sh("cd \(f) && echo 'a.txt filter=bad' > .gitattributes && git add . && git commit -qm attr && git worktree add -q ../other")
        let other = p.home + "/other", head = try #require(p.look.look(checkout: other, since: nil)?.head)
        try p.sh("cd \(f) && git config filter.bad.clean 'touch \(p.home)/mark; cat' && git config filter.bad.required true && echo two >> ../other/a.txt")
        let end = try #require(p.look.look(checkout: other, since: head))
        #expect(end.uncommitted == 0 && end.files == nil && end.added == nil && end.removed == nil)
        #expect(!FileManager.default.fileExists(atPath: p.home + "/mark"))
        try p.sh("cd \(f) && printf '[filter \"x\\377y\"]\\n\\tclean = false\\n' >> .git/config")
        #expect(p.look.look(checkout: other, since: nil) == nil)
    }

    @Test(arguments: [".gitconfig", ".config/git/config"]) func aHomeFilterComesAndGoes(_ file: String) throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool"), config = p.home + "/" + file
        try p.sh("cd \(f) && echo 'a.txt filter=fresh' > .gitattributes && git add . && git commit -qm attr && mkdir -p \(p.home)/.config/git")
        let head = try #require(p.look.look(checkout: f, since: nil)?.head)
        try p.sh("cd \(f) && git config --file \(config) filter.fresh.clean cat && echo two >> a.txt")
        let filtered = try #require(p.look.look(checkout: f, since: head))
        #expect(filtered.uncommitted == 0 && filtered.files == nil)
        try p.sh("mv \(config) \(p.home)/aside")
        let plain = try #require(p.look.look(checkout: f, since: head))
        #expect(plain.uncommitted == 1 && plain.files == 1 && plain.added == 1 && plain.removed == 0)
    }

    @Test(arguments: ["include.path", "includeIf.onbranch:main.path"]) func anIncludedFilterArrivesLater(_ key: String) throws {
        let p = try Place(); defer { p.done() }; let f = try p.repo("tool"), extra = p.home + "/extra"
        try p.sh("cd \(f) && echo 'a.txt filter=fresh' > .gitattributes && git add . && git commit -qm attr && touch \(extra) && git config '\(key)' \(extra)")
        let head = try #require(p.look.look(checkout: f, since: nil)?.head)
        // Only the included file changes. The settings that point to it have the same stamp.
        try p.sh("cd \(f) && git config --file \(extra) filter.fresh.clean cat && echo two >> a.txt")
        let end = try #require(p.look.look(checkout: f, since: head))
        #expect(end.uncommitted == 0 && end.files == nil && end.added == nil && end.removed == nil)
    }
}
