import Foundation
import Testing
@testable import HelperCore
@testable import HelperServer
@testable import HistoryKit

/// What the person typed stays on the Mac it was typed on. All of it is made up.
struct LookAgainTests {
    final class Chats: HistoryService, Repeating, @unchecked Sendable {
        private let lock = NSLock(); private var n = 0; var asked: Int { lock.withLock { n } }; var readFrom: Date?
        func index(deadline: TimeInterval) async -> Int { 0 }; func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }; func claim(run: String, outcome: String, text: String) async throws {}; func verdict(run: String, _ v: String, relayedBy: String?) async throws {}
        func runs(from: Date, limit: Int) async throws -> [RunRecord] { [] }
        func week(ending: Date) async throws -> WeekReview { WeekReview(from: ending, to: ending, runs: 0, ownerPrompts: 0, tokensOut: 0, byModel: [:], byProject: [:], verdicts: [:], notes: []) }
        func repeats(from: Date, to: Date, zone: TimeZone, project: String?, seconds: Double) async throws -> RepeatsFound {
            lock.withLock { n += 1 }
            return RepeatsFound(repeats: [LookRepeat(id: "r1", words: "Always water the heron first", times: 4, chats: 3, days: 2, first: from, last: to, at: [from, to], projects: ["alpha", "/Users/made-up/pond", "sam@example.com"], runs: ["me/a"])], prompts: 41, chats: 9, readFrom: readFrom)
        }
    }
    private func rig(_ c: Chats = Chats()) async throws -> Rig { let r = try await Rig(history: c); try await r.ctx.config.update { $0.peers = [PeerSpec(id: "air", title: "Air", hosts: ["air"]), PeerSpec(id: "mini", title: "Mini", hosts: ["mini"])] }; await r.hub.refreshConfig(); await r.fill(); return r }

    @Test func aCallerOnThisMacGetsTheWordsAndWhatWasNotLookedAt() async throws {
        let r = try await rig(); defer { r.done() }
        let a = await r.ask("look", ["question": "again", "range": "7d", "zone": "UTC"], as: Rig.agent), l = try Wire.decode(LookAnswer.self, from: try #require(a.data, "\(a.text)"))
        #expect(l.question == .again && l.prompts == 41 && l.chats == 9 && l.repeats?.first?.words == "Always water the heron first" && l.repeats?.first?.projects == ["alpha", "pond"])
        #expect(l.notLooked?.map(\.id) == ["air", "mini"] && a.outcome == .partial && a.text.contains("Mini") && l.coverage.macs.count == 1)
    }
    @Test func overSSHOrForAnotherMacNothingIsReadAtAll() async throws {
        let c = Chats(), r = try await rig(c); defer { r.done() }
        for (peer, via) in [(Rig.far, nil), (Rig.far, "mini"), (PeerInfo(pid: 9, hasTerminal: true, overSSH: true), nil), (PeerInfo(pid: 9, agent: "claude", agentPid: 8, overSSH: true), nil)] as [(PeerInfo, String?)] {
            let a = await r.ask("look", ["question": "again"], as: peer, via: via); #expect(a.error?.code == .usage && a.error?.message == "\(Router.noWords) Nothing was read.", "\(a.text)")
            #expect(!String(decoding: try a.written(), as: UTF8.self).contains("heron"))
        }
        #expect(c.asked == 0)
    }
    @Test func runningOutOfTimeIsSaid() async throws {
        let c = Chats(); c.readFrom = Date(timeIntervalSince1970: 1_735_689_600); let r = try await rig(c); defer { r.done() }
        let a = await r.ask("look", ["question": "again"]), l = try Wire.decode(LookAnswer.self, from: try #require(a.data)); #expect(l.readFrom == c.readFrom && l.coverage.macs.first?.complete == false && a.outcome == .partial)
    }
    /// The real reading of made-up chats in a temporary home, and what `MacAgentHelper review again` then says.
    @Test func fromTheFilesOfTheChatsToTheAnswer() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "ah-" + UUID().uuidString), chats = base.appending(path: "chats/project"); try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: base) }
        func line(_ s: String, _ n: Int, _ day: Double, _ origin: String, _ text: String) -> String {
            let at = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3600 - day * 86400 + Double(n) * 60)); return #"{"type":"user","uuid":"\#(s)-\#(n)","sessionId":"\#(s)","turnOrigin":"\#(origin)","cwd":"/Users/person/alpha","timestamp":"\#(at)","message":{"role":"user","content":"\#(text)"}}"# + "\n"
        }
        for i in 0..<4 { let s = "s\(i)", d = Double(i); try Data((line(s, 0, d, "human", "Look at garden\(i) now. Always water the heron first.") + line(s, 1, d, "human", "The password is: madeup\(i) for the pond door")).utf8).write(to: chats.appending(path: s + ".jsonl")) }
        let ctx = HelperContext(config: try ConfigStore(url: base.appending(path: "c.json")), db: try Database(path: base.appending(path: "k.sqlite").path)); try await ctx.config.update { $0.macID = "pro"; $0.macTitle = "Pro" }
        let engine = HistoryEngine(ctx, roots: [base.appending(path: "chats")], usage: [UsageRoot(url: base.appending(path: "chats"), folder: "claude:default")], home: "/Users/person", rest: 0); _ = await engine.index(deadline: 30)
        let r = try await Rig(history: engine); defer { r.done() }; await r.fill()
        let a = await r.ask("look", ["question": "again", "range": "7d"]), l = try Wire.decode(LookAnswer.self, from: try #require(a.data, "\(a.text)")), one = try #require(l.repeats?.first)
        #expect(l.repeats?.count == 1 && one.words == "Always water the heron first." && one.chats == 4 && one.days == 4 && one.runs.count == 4 && one.runs[0].hasSuffix("/s0"), "\(a.text)")
        let sent = String(decoding: try a.written(), as: UTF8.self); #expect(a.text.contains("Always water the heron first") && !sent.contains("madeup"))
        #expect(!LookPack.text(l).contains("heron"))
    }
}
