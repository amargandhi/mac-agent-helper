import Foundation
import HelperCore
import Testing
@testable import HelperServer

@Suite struct GitHubWorkTests {
    @Test func whatTheTokensGave() async throws {
        let r = try await Rig(), now = Date(); defer { r.done() }; r.w.git.signedIn([])
        r.w.git.chats = [ChatMade(run: "aaaaaaaa1", folders: ["/a"], started: now - 500, commits: ["s1", "s2"], pulls: [WorkPull(host: "github.com", repo: "a/b", number: 7)]), ChatMade(run: "bbbbbbbb1", started: now - 100, commits: ["s1"], quiet: [.init(from: now, to: now)]), ChatMade(run: "cccccccc1")]
        r.w.git.made = ["aaaaaaaa1": [WorkCommit(sha: "s1", link: .named, added: 5, removed: 1, sent: true), WorkCommit(sha: "s2", link: .named, sent: nil)], "bbbbbbbb1": [WorkCommit(sha: "s1", link: .named, added: 5, removed: 1, sent: true), WorkCommit(sha: "s3", link: .time)]]
        let a = await r.ask("github", ["what": "work"]), t = try #require(a.data?["total"]); #expect(t["commits"]?.double == 2 && t["commits_guessed"] == 1 && t["lines_added"] == 5 && t["commits_sent"] == 1 && t["merged"] == 1, "one commit in two files is one: \(t)")
        #expect(a.text.contains("2 of 3 chats made") && a.text.contains("1 more commit is a guess") && a.text.contains("a/b#7 merged"), "\(a.text)"); let said = String(decoding: try Wire.encoder().encode(a), as: UTF8.self); #expect(!said.contains("\"/a\""))
        // A merged one is not asked about again.
        _ = await r.ask("github", ["what": "work"]); #expect(r.w.git.count("pulls") == 1)
        #expect(await r.ask("github", ["what": "work", "days": 90]).error?.code == .usage); #expect(await r.ask("github", ["what": "else"]).error?.code == .usage)
        r.w.git.chats = []; #expect(await r.ask("github", ["what": "work"]).text.contains("No readable chats"))
    }
    /// A chat can hold any address. Only a server that `gh` is signed in to is ever asked, and another one is no pull request at all.
    @Test func noServerFromAChatIsAsked() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.git.signedIn([])
        r.w.git.chats = [ChatMade(run: "aaaaaaaa1", started: Date(), pulls: ["evil.example", "192.168.1.9", "github.evil.example", "github.com"].map { WorkPull(host: $0, repo: "x/y", number: 1) })]
        let a = await r.ask("github", ["what": "work"]); #expect(r.w.git.asked.filter { $0.hasPrefix("pulls") } == ["pulls 1 github.com"], "\(r.w.git.asked)")
        let said = String(decoding: try Wire.encoder().encode(a), as: UTF8.self); #expect(!said.contains("\"evil.example") && !said.contains("192.168.1.9"))
    }
    @Test func notSignedInAsksNobody() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.git.chats = [ChatMade(run: "aaaaaaaa1", started: Date(), pulls: [WorkPull(host: "github.com", repo: "x/y", number: 1)])]
        let a = await r.ask("github", ["what": "work"]); #expect(r.w.git.count("pulls") == 0 && a.outcome == .partial && a.text.contains("gh is not installed there"), "\(a.text)")
    }
    /// Another Mac gets what this one knows of itself, not what a third one told it.
    @Test func anotherMacIsToldOfThisOneOnly() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.git.signedIn(["ann/tool"]); r.w.link = { q in var m = GitHubMac(id: "third", title: "Third"); m.triedAt = Date(); return Answer(req: q.id, text: "", data: .object(["macs": Wire.value([m])])) }
        _ = await r.ask("github", [:]); let far = await r.ask("github", ["known": true], as: Rig.far, via: "mini"), near = await r.ask("github", ["known": true]); #expect((try Wire.decode([GitHubMac].self, from: try #require(near.data?["macs"]))).count == 2); #expect((try Wire.decode([GitHubMac].self, from: try #require(far.data?["macs"]))).count == 1)
    }
    @Test func onlyThatMacsChats() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.link = { q in Issue.record("nobody else is asked"); return Answer(req: "", text: "") }; _ = await r.ask("github", ["what": "work"])
    }
}
