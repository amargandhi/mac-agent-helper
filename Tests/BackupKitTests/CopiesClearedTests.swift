import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// Claude Code deletes its own files after 30 days. With nothing chosen but the folder, they are copied before that.
@Suite struct CopiesClearedTests {
    private func age(_ r: CopyRig, _ path: String, days: Double) throws { try FileManager.default.setAttributes([.modificationDate: r.clock.addingTimeInterval(-days * 86_400)], ofItemAtPath: r.home.appending(path: path).path) }
    private let set = ["-work/s1.jsonl", "-work/s1/subagents/agent-a1.jsonl", "-work/s1.orphaned-20261220-ab.jsonl", "-work/s1.jsonl.superseded-20261221"].map { ".claude/projects/" + $0 }

    @Test func everythingThatIsClearedIsKeptByDefault() async throws {
        let r = try await CopyRig(); for (i, p) in set.enumerated() { try r.write(p, CopyRig.said("Words \(i)")) }
        try r.write(".claude/file-history/s1/abc@v1", "let a = 1\n"); try r.write(".claude/plans/plan.md", "1. Cut\n"); try r.write(".claude/image-cache/s1/1.png", Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3]))
        try await r.on(); #expect(quiet(await r.engine().run("asked"))); let all = try await r.copies()
        #expect(Set(all.map(\.kind)) == HistoryPlan.cleared); #expect(all.filter { $0.kind.isChat }.count == 4); let t = try await r.everything(); for i in set.indices { #expect(t.contains("Words \(i)")) }
        #expect(Set(all.filter { $0.kind == .chats }.map(\.chat)) == ["s1", "s1.orphaned-20261220-ab", "s1.superseded-20261221"])
    }
    /// The field a person sees and what is really kept are one list.
    @Test func theFirstChoicesAreTheSameEverywhere() throws {
        let f = try #require(SetupFields.all.first { $0.id == "history.data" }), away = try #require(SetupFields.all.first { $0.id == "history.away" })
        #expect(f.fallback == .array(HistoryPlan.firstKinds.map { .string($0.rawValue) })); #expect(HistoryPlan.cleared.isSubset(of: HistoryPlan.firstKinds))
        #expect(away.fallback == "stage" && HistoryPlan([:]).stages && HistoryPlan().stages && !HistoryPlan(["history.away": "wait"]).stages); #expect(HistoryPlan([:]).keep == HistoryPlan().keep && !HistoryPlan([:]).on)
        #expect(Double(try #require(HistoryPlan([:]).hours)) * 3600 < 86_400)          // the shortest time Claude Code accepts is one day
    }
    /// The drive is away, the chat is written, Claude Code deletes it, and the drive comes back.
    @Test func aChatThatWasDeletedWhileTheDriveWasAwayIsSaved() async throws {
        let r = try await CopyRig(), off = r.top.appending(path: "off"), fm = FileManager.default; try r.write(".claude/projects/-work/s0.jsonl", CopyRig.said("Before")); try await r.on(); let e = r.engine(); #expect(quiet(await e.run("asked")))
        try fm.moveItem(at: r.place, to: off); try r.write(set[0], CopyRig.said("Only while it was away")); r.clock += 3600; let s = await e.run("schedule"); #expect(s.waitingFor?.what == "drive" && s.counts.waiting == 1, "\(s)")
        try fm.removeItem(at: r.home.appending(path: set[0])); try fm.moveItem(at: off, to: r.place); r.clock += 40 * 86_400; #expect(quiet(await e.run("drive")))
        let c = try #require(try await r.copies().first { $0.chat == "s1" }); #expect(try r.text(c).contains("Only while it was away"))
    }
    /// What is nearest to being deleted is copied first, so a first copy that takes long, or a full drive, loses nothing that could have been saved.
    @Test func whatIsDeletedSoonestIsCopiedFirst() async throws {
        let r = try await CopyRig(); r.clock = Date()
        for (n, d) in [("new", 0.0), ("week", 7), ("old", 20), ("oldest", 29)] { let p = ".claude/projects/-work/\(n).jsonl"; try r.write(p, CopyRig.said(n)); try age(r, p, days: d) }
        try r.write(".claude/plans/plan.md", "1. Cut\n"); try age(r, ".claude/plans/plan.md", days: 28); try r.write(".claude/plans/today.md", "1. Now\n"); try age(r, ".claude/plans/today.md", days: 1)
        let id = "0199aaaa-0000-7000-8000-000000000001", x = ".codex/sessions/2026/11/20/rollout-2026-11-20T10-00-00-\(id).jsonl"; try r.write(x, CopyRig.codex(id, "Codex keeps it")); try age(r, x, days: 60)
        let scan = CopyScan(home: r.home, claude: [], plan: HistoryPlan()), got = CopyRun.ordered(scan.items, r.clock).filter { $0.form != .inside }.map { $0.url.deletingPathExtension().lastPathComponent }
        #expect(got == ["oldest", "old", "plan", "new", "week", "rollout-2026-11-20T10-00-00-\(id)", "today"], "\(got)")
    }
}
