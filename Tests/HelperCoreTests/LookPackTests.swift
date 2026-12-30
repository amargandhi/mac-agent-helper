import Foundation
import Testing
@testable import HelperCore

/// The request for an agent. It names commands and chats, and never says what was in one.
struct LookPackTests {
    private let from = Date(timeIntervalSince1970: 1_767_225_600), utc = "UTC"      // 1 January 2026
    private func answer(_ q: LookQuestion, days: Double = 7, project: String? = nil) -> LookAnswer { LookAnswer(q, from: from, to: from.addingTimeInterval(days * 86400 - 60), zone: utc, project: project) }

    @Test func eachQuestionNamesItsCommandsAndHowToSave() {
        for q in LookQuestion.allCases where q != .model {
            let t = LookPack.text(answer(q, project: "alpha")); #expect(t.contains("MacAgentHelper review \(q.rawValue) --range 7d --project 'alpha' --json") && t.contains("MacAgentHelper review save --title '") && t.contains(LookPack.mark) && t.contains("not zero"), "\(t)")
            #expect(t.contains("MacAgentHelper runs --all-macs --range 7d") == (q != .again))
        }
    }
    @Test func whatThePersonSaidIsNeverInIt() {
        var a = answer(.again); a.repeats = [LookRepeat(id: "r", words: "Always water the heron first", times: 3, chats: 3, days: 2, first: from, last: from, projects: ["Pond"], runs: ["pro/run-1"])]
        let t = LookPack.text(a); #expect(!t.contains("heron") && !t.contains("Pond") && !t.contains("run-1") && t.contains("MacAgentHelper review again"))
    }
    @Test func theChatsAreNamedByTheirIDsAndNothingElsePasses() {
        var a = answer(.circles); a.circles = [LookChat(id: "pro/run-1"), LookChat(id: "pro/x; rm"), LookChat(id: "mini/run-2")]; a.smooth = [LookChat(id: "pro/run-3")]
        let t = LookPack.text(a); #expect(t.contains("run:pro/run-1\n") && t.contains("run:mini/run-2") && t.contains("run:pro/run-3") && !t.contains("rm"))
        var d = answer(.done), p = LookProject(id: "alpha"), o = LookProject(id: "beta"); p.runs = (0..<5).map { "pro/a\($0)" }; o.runs = ["pro/b0"]; d.projects = [p, o]; let s = LookPack.text(d)
        #expect(s.range(of: "run:pro/b0")!.lowerBound < s.range(of: "run:pro/a1")!.lowerBound)          // the first of each project before the second of one
    }
    @Test func aNameIsQuotedAndNeverAPathOrALogin() {
        #expect(LookPack.text(answer(.done, project: "it's $(here)")).contains("--project 'it'\\''s $(here)'")); #expect(LookPack.text(answer(.done, project: "/Users/made-up/pond")).contains("--project 'pond'"))
        let t = LookPack.text(answer(.done, project: "sam@example.com")); #expect(!t.contains("sam@") && !t.contains("--project") && t.contains("Ask me which one"))
    }
    @Test func theRangeHoldsAllOfIt() {
        for (days, range) in [(1.0, "today"), (7, "7d"), (8, "30d"), (30, "30d"), (31, "month"), (60, "90d")] { #expect(LookPack.text(answer(.done, days: days)).contains("--range \(range) "), "\(days)") }
        // Agents count back from today, so a week that is over needs the longer range.
        #expect(LookPack.text(answer(.done), now: from.addingTimeInterval(20 * 86400)).contains("--range 30d ")); #expect(LookPack.text(answer(.done, days: 31), now: from.addingTimeInterval(31.5 * 86400)).contains("--range 90d "))
    }
    @Test func twoModelsWithoutAWinner() {
        var a = answer(.model); a.models = LookModels(old: .init(model: "claude-old-1", from: from.addingTimeInterval(-30 * 86400), to: from, runs: ["pro/o1"]), new: .init(model: "claude-new-2", from: from, to: a.to, runs: ["pro/n1"]))
        let t = LookPack.text(a); #expect(t.contains("MacAgentHelper review model --old 'claude-old-1' --new 'claude-new-2' --json") && t.contains("--range 90d") && t.contains("run:pro/o1") && t.contains("run:pro/n1") && t.contains("not the same jobs"), "\(t)")
        #expect(LookPack.text(a, old: "claude-old-0").contains("--old 'claude-old-0' --new 'claude-new-2'")); #expect(LookPack.text(answer(.model)).contains("MacAgentHelper review model --json"))
    }
}
