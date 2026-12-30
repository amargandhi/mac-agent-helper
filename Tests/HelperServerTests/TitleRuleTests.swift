import Foundation
import Testing
@testable import HelperCore
@testable import HelperServer

/// Titles, paths and an agent's own words stay on the Mac that has the chats, whichever command asks.
struct TitleRuleTests {
    final class Chats: HistoryService, @unchecked Sendable {
        func index(deadline: TimeInterval) async -> Int { 0 }; func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }; func claim(run: String, outcome: String, text: String) async throws {}; func verdict(run: String, _ v: String, relayedBy: String?) async throws {}
        func runs(from: Date, limit: Int) async throws -> [RunRecord] { [RunRecord(id: "a1", tool: "claude", project: "alpha", title: "Heron title", startedAt: Date().addingTimeInterval(-60), endedAt: nil, model: nil, effort: nil, inputTokens: 1, outputTokens: 1, promptBy: "human", claim: "done Heron words", verdict: nil, path: "/Users/person/heron.jsonl")] }
        func week(ending: Date) async throws -> WeekReview { WeekReview(from: ending, to: ending, runs: 0, ownerPrompts: 0, tokensOut: 0, byModel: [:], byProject: [:], verdicts: [:], notes: []) }
    }
    static func rig() async throws -> Rig {
        let r = try await Rig(history: Chats()); await r.fill(); r.server.router.factPlace.source = Titled(); r.server.router.factPlace.home = r.folder.path; return r
    }
    /// Gives titles to whoever says they may have them, so that the test is of the rule.
    struct Titled: FactSource {
        func runs(_ q: RunQuery, titles: Bool) async throws -> RunFactPage { RunFactPage(runs: [MadeUp.run(1)], total: 1, titles: titles ? ["run-1": "Heron title"] : nil) }
        func periods(from: Date, to: Date) async throws -> [LimitPeriod]? { nil }; func specs() async throws -> [MacSpec]? { nil }
    }
    static let asks: [(String, [String: JSONValue])] = [("runs", ["days": 7]), ("runs", ["days": 7, "titles": true]), ("runs", ["all": true, "titles": true]), ("runs", ["project": "alpha"]), ("export", ["what": "runs", "with": "titles"]), ("export", ["what": "runs", "with": "titles", "after": "runs"])]
    @Test func onlyACallerOnThisMacGetsTitles() async throws {
        let r = try await Self.rig(); defer { r.done() }
        for (verb, args) in Self.asks {
            func said(_ peer: PeerInfo, _ via: String? = nil) async throws -> String { String(decoding: try await r.ask(verb, args, as: peer, via: via).written(), as: UTF8.self) }
            for (peer, via) in [(Rig.far, nil), (Rig.far, "mini"), (PeerInfo(pid: 9, hasTerminal: true, overSSH: true), nil), (PeerInfo(pid: 9, agent: "claude", agentPid: 8, overSSH: true), nil)] as [(PeerInfo, String?)] {
                let s = try await said(peer, via); #expect(!s.contains("Heron") && !s.contains("heron") && !s.contains("/Users"), "\(verb) \(args): \(s)")
            }
            if args["after"] != nil || verb == "runs" { #expect(try await said(Rig.agent).contains("Heron title"), "\(verb) \(args)") }
        }
        #expect(await r.ask("runs", ["days": 7], as: Rig.far).text.contains("Titles are only given on the Mac")); #expect(await !r.ask("runs", ["days": 7, "titles": false]).text.contains("Titles"))
    }
    /// A file that a session over SSH asks for holds none either.
    @Test func aFileAskedForOverSSHHasNoTitles() async throws {
        let r = try await Self.rig(); defer { r.done() }
        #expect(await r.ask("export-file", ["what": "runs", "with": "titles", "format": "jsonl", "folder": .string(r.folder.path)], as: Rig.far).error?.message.contains("Titles") == true)
    }
}
