import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct CoworkTests {
    private let base = "Library/Application Support/Claude/local-agent-mode-sessions"
    private let time = "2026-05-02T10:00:00Z"

    @Test func absent() async throws {
        let mac = try await UsageMac()
        let engine = HistoryEngine(mac.context, home: mac.chats, rest: 0)
        #expect(await engine.countedRoots().isEmpty)
    }

    @Test(arguments: ["local_123", "agent/local_ditto_456"])
    func transcripts(local: String) async throws {
        let mac = try await UsageMac(), engine = HistoryEngine(mac.context, home: mac.chats, rest: 0)
        let session = "\(base)/one/two/\(local)", project = session + "/.claude/projects/p"
        let main = project + "/s1.jsonl", sub = project + "/s1/subagents/nested/agent-a.jsonl"
        let line = reply("1", time).replacingOccurrences(of: #""requestId""#, with: #""entrypoint":"cli","requestId""#)
        try mac.write([line], main)
        try mac.write([reply("2", time, out: 7, agent: "a")], sub)
        let excluded = [project + "/audit.jsonl", project + "/nested/audit.jsonl.zst",
                        session + "/audit.jsonl", session + "/x.jsonl", session + "/files/secrets/x.jsonl",
                        session + "/.claude/other/x.jsonl", base + "/one/two/other/.claude/projects/p/x.jsonl"]
        for path in excluded { try mac.write([line, reply("3", time)], path) }

        let link = mac.chats.appending(path: project + "/linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: mac.chats.appending(path: session))

        let roots = await engine.countedRoots()
        #expect(UsageFiles.one(link.appending(path: "x.jsonl").path, roots) == nil)
        let root = try #require(roots.first { $0.folder == "claude:cowork" })
        let listing = UsageFiles.list(root)
        let expected = Set([main, sub].map { mac.chats.appending(path: $0).path })
        #expect(Set(listing.files.map { $0.file.url.path }) == expected)
        #expect(listing.notRead == 0)
        for path in excluded { #expect(UsageFiles.one(mac.chats.appending(path: path).path, roots) == nil) }
        for path in expected { #expect(UsageFiles.one(path, roots)?.folder == "claude:cowork") }

        let db = mac.context.db
        try await db.run("CREATE TABLE usage_signin(folder TEXT, account TEXT, since REAL, until REAL)")
        try await db.run("INSERT INTO usage_signin VALUES('claude:default','claude/a',0,NULL),('claude:cowork','claude/b',0,NULL)")
        _ = await engine.index(deadline: 60)
        let indexed = try await db.run("SELECT path FROM history_files").compactMap { $0["path"]?.string }
        #expect(Set(indexed) == expected)
        let query = UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), by: .account)
        let report = try await mac.report(query)
        #expect(report.coverage.macs.first?.notRead == 0)
        #expect(report.total.requests == 2)
        #expect(report.total.tokens.output == 12)
        #expect(report.rows.map(\.id) == [""])

        try mac.write([line], ".claude/projects/p/s1.jsonl")
        await engine.countUsage(deadline: 60)
        let again = try await mac.report(query)
        #expect(again.total == report.total)
    }

    @Test func sessionEvidence() {
        var signs = UsageStore.SignIns()
        signs.rows["claude:cowork"] = [.init(account: "claude/a", since: 0, until: nil)]
        signs.known = ["claude/b"]
        func account(_ own: Bool) -> String {
            signs.account("claude:cowork", chat: "s1", own: own, at: 100, began: { nil }, resets: { [] })
        }
        for own in [true, false] { #expect(account(own) == "") }
        signs.sessions["s1"] = [(90, "claude/a")]
        #expect(account(false) == "")
        signs.sessions["s1"] = [(90, "claude/b")]
        for own in [true, false] { #expect(account(own) == "claude/b") }
    }
}
