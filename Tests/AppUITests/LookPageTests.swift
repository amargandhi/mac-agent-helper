import Foundation
import Testing
import SwiftUI
import HelperCore
@testable import AppUI

/// Look back: the figures it shows, how it asks, and what it does while an answer is on its way.
@MainActor @Suite struct LookPageTests {
    private let now = Date(timeIntervalSince1970: 1_798_400_000)
    private func answer(_ change: (inout LookAnswer) -> Void = { _ in }) -> LookAnswer { var a = LookAnswer(.done, from: now.addingTimeInterval(-7 * 86400), to: now, zone: "Europe/London"); change(&a); return a }
    private func project(_ id: String, _ parts: [LookPart], runs: [String] = [], files: Int? = nil, known: Int = 0) -> LookProject { var p = LookProject(id: id); p.parts = parts; p.chats = parts.reduce(0) { $0 + $1.chats }; p.tokens = parts.contains { $0.tokens != nil } ? parts.reduce(0) { $0 + ($1.tokens ?? 0) } : nil; p.runs = runs; p.filesChanged = files; p.filesKnown = known; return p }
    private func picture(_ a: LookAnswer, byTokens: Bool = false) -> LookPicture { LookPicture(a, ink: { _ in .blue }, byTokens: byTokens) }

    // MARK: What came of it

    @Test func aChatThatSaidNothingIsNotDone() {
        func fact(_ change: (inout RunFact) -> Void) -> RunFact { var f = ChatPreview.facts(now)[0]; f.verdict = nil; f.claim = nil; f.stop = .finished; change(&f); return f }
        #expect(LookOutcome.of(fact { _ in }) == .ended); #expect(LookOutcome.of(fact { $0.claim = "done" }) == .done); #expect(LookOutcome.of(fact { $0.claim = "done"; $0.verdict = "wasted" }) == .done)
        #expect(LookOutcome.of(fact { $0.stop = .limit }) == .limit); #expect(LookOutcome.of(fact { $0.stop = .error }) == .failed); #expect(LookOutcome.of(fact { $0.claim = "needs-owner" }) == .waiting); #expect(LookOutcome.of(fact { $0.claim = "failed"; $0.verdict = "good" }) == .failed)
        #expect(LookWords.outcome(.ended) != LookWords.outcome(.done))
    }
    /// Red is kept for what failed. A limit that stopped a chat is no fault.
    @Test func onlyWhatFailedIsRed() { for o in LookOutcome.allCases where o != .failed { #expect(LookInk.end(o) != ChartInk.fault) }; #expect(LookInk.end(.failed) == ChartInk.fault) }

    /// What got done is one ink in every project and in the legend. The colours of the projects stay out of these bars.
    @Test func doneIsOneInkInEveryProject() throws {
        let s = DashPreview.look.store, p = LookPicture(try #require(s.look.answer), ink: { ProjectInk.of([$0])[$0] ?? .pink }), all = p.rows.flatMap { LookPicture.slices($0, tokens: false) }
        #expect(p.rows.count { $0.done > 0 } > 1 && Set(p.rows.map(\.ink)).count > 1 && all.contains { $0.outcome == .done } && all.allSatisfy { $0.ink == .calm($0.outcome) })
        #expect(Set(all.map(\.outcome)).isSubset(of: LookInk.calm.keys) && Set(LookInk.calm.keys) == Set(LookOutcome.allCases))
        // Where tokens went is another chart, and keeps the colours of its projects.
        #expect(p.rows.flatMap { LookPicture.slices($0, tokens: true) }.contains { if case .project = $0.ink { true } else { false } })
    }
    /// Read on the page and on a card, and never taken for one another. The unfinished one is an outline in the ink of the ended one.
    @Test func theInksOfTheEndsCanBeToldApart() throws {
        let solid = LookOutcome.allCases.filter { $0 != .open }
        for dark in [false, true] {
            let ink = { (o: LookOutcome) throws -> Lab in let c = try #require(LookInk.calm[o]); return Lab(dark ? c.dark : c.light) }
            for o in LookOutcome.allCases { for ground in dark ? [0x161718, 0x1C1E21] : [0xF9FBFA, 0xFFFFFF] as [UInt32] { #expect(try ink(o).contrast(Lab(ground)) >= 3, "\(o) dark \(dark)") } }
            for (i, a) in solid.enumerated() { for b in solid[(i + 1)...] { #expect(try ink(a).apart(ink(b)) >= 0.15, "\(a) \(b) dark \(dark)") } }
        }
        #expect(try #require(LookInk.calm[.open]) == #require(LookInk.calm[.ended]))
    }
    /// Every project says its counts, end by end.
    @Test func aProjectSaysEveryEnd() throws {
        let s = DashPreview.look.store, p = try #require(s.look.answer.map { LookPicture($0, ink: { _ in .blue }) }); #expect(!p.rows.isEmpty)
        for r in p.rows { #expect(r.parts.reduce(0) { $0 + $1.chats } == r.chats); for x in r.parts { #expect(LookProjects.spoken(r, byTokens: false).contains("\(LookWords.outcome(x.outcome)): \(x.chats)")) } }
    }

    @Test func figuresAreThoseOfTheAnswer() {
        let a = answer { $0.chats = 12; $0.tokens = 900; $0.parts = [.init(.ended, chats: 3, tokens: 200), .init(.done, chats: 8, tokens: 600), .init(.limit, chats: 1, tokens: 100)]
            $0.projects = [project("A", [.init(.done, chats: 2, tokens: 500)], runs: ["m/1", "m/2"]), project("", [.init(.ended, chats: 3, tokens: 200)], runs: ["m/9"]), project("B", [.init(.done, chats: 6, tokens: 100), .init(.limit, chats: 1, tokens: 100)], runs: ["m/3", "m/1"])] }
        let p = picture(a); #expect(p.done == 8 && p.chats == 12 && p.projects == 2 && p.tokensDone == 600.0 / 900)
        #expect(p.parts.map(\.outcome) == [.done, .limit, .ended]); #expect(p.rows.map(\.id) == ["B", "", "A"]); #expect(p.rows[1].name == LookWords.noProject)
        #expect(picture(a, byTokens: true).rows.map(\.id) == ["A", "", "B"])
        // One of each project in turn, and none twice.
        #expect(p.behind() == ["m/3", "m/9", "m/1", "m/2"]); #expect(p.behind(2) == ["m/3", "m/9"])
    }
    /// Agents that report nothing: no large 0, and the chats that ended can be opened.
    @Test func withoutReportsTheChatsLead() {
        let p = picture(answer { $0.chats = 64; $0.parts = [.init(.ended, chats: 50), .init(.failed, chats: 14)]; $0.parts![0].runs = ["m/1", "m/2"] }); #expect(p.isUntold && p.done == 0 && p.chats(of: nil, byTokens: false) == ["m/1", "m/2"])
        #expect(!picture(answer { $0.chats = 9; $0.parts = [.init(.failed, chats: 9)] }).isUntold && !picture(answer { $0.chats = 30; $0.parts = [.init(.done, chats: 10), .init(.ended, chats: 20)] }).isUntold)
    }
    @Test func everyEndHasItsOwnChats() {
        var done = LookPart(.done, chats: 9, tokens: 9), bad = LookPart(.failed, chats: 1, tokens: 90), sub = LookPart(.open, chats: 0, tokens: 7); done.runs = ["m/1", "m/2"]; done.largest = ["m/2", "m/1"]; bad.runs = ["m/3"]; bad.largest = ["m/3"]; sub.runs = nil
        let a = answer { $0.chats = 10; $0.parts = [done, bad, sub]; $0.largest = ["m/3", "m/2"] }, p = picture(a), t = picture(a, byTokens: true)
        #expect(p.chats(of: .failed, byTokens: false) == ["m/3"] && p.chats(of: nil, byTokens: false) == ["m/1", "m/2"] && t.chats(of: nil, byTokens: true) == ["m/3", "m/2"] && t.chats(of: .done, byTokens: true) == ["m/2", "m/1"])
        #expect(t.parts.reduce(0) { $0 + ($1.tokens ?? 0) } == 106, "tokens of a sub-agent without its chat stay in the whole")
    }
    @Test func theWholeBarIsAllOfIt() {
        let a = answer { $0.parts = [.init(.done, chats: 9, tokens: 1000), .init(.failed, chats: 1, tokens: 50)]; $0.projects = [project("A", [.init(.done, chats: 4, tokens: 700)]), project("B", [.init(.done, chats: 1, tokens: 100)])]; $0.projectsLeftOut = 3 }
        let p = picture(a), s = p.whole(tokens: true); #expect(s.reduce(0) { $0 + $1.amount } == 1050); #expect(s.count { $0.outcome == .done } == 3 && s.last?.outcome == .failed); #expect(p.left == 3)
        #expect(p.whole(tokens: false).reduce(0) { $0 + $1.amount } == 10)
    }
    @Test func whatIsNotKnownIsNotNought() {
        let p = picture(answer { $0.chats = 2; $0.parts = [.init(.done, chats: 2)]; $0.projects = [project("A", [.init(.done, chats: 2)], files: 4, known: 1)] })
        #expect(p.tokens == nil && p.tokensDone == nil && p.rows[0].tokens == nil && p.parts[0].tokens == nil); #expect(p.whole(tokens: true).isEmpty)
        #expect(p.rows[0].facts.contains(say("Look.filesAtLeast", 4))); #expect(!picture(answer { $0.projects = [project("A", [.init(.done, chats: 2)])] }).rows[0].facts.contains(say("Look.files", 0)))
    }
    @Test func aBarFillsItsShareAndHidesNothing() {
        let s = [LookSlice(id: "a", amount: 1000, ink: .end(.ended), outcome: .ended), LookSlice(id: "b", amount: 1, ink: .end(.failed), outcome: .failed)]
        let w = LookBar.widths(s, of: 2002, in: 401.5); #expect(w[1] == 3); #expect(abs(w.reduce(0, +) + 1.5 - 200.75) < 0.01)
        #expect(LookBar.widths(s, of: 0, in: 100) == [0, 0]); #expect(LookBar.widths([], of: 5, in: 100).isEmpty)
        for w in LookBar.widths(s, of: 1_000_000, in: 300) { #expect(w >= 3) }
    }
    @Test func aLongNameOfAProjectStaysOnOneLine() { let p = picture(answer { $0.projects = [project("Bad\u{202E}\nname" + String(repeating: "x", count: 200), [.init(.done, chats: 1)])] }); #expect(p.rows[0].name.count <= 61 && !p.rows[0].name.contains("\n") && !p.rows[0].name.contains("\u{202E}")) }

    // MARK: Asking

    @Test func threeQuestionsAreOneReading() {
        let s = DashPreview.look.store; for t in [LookTopic.tokens, .circles, .done] { s.look.pick(t); #expect(s.look.answer != nil && !s.look.isOld) }
        var p = LookPlace(); let k = LookStore.key(p); p.topic = .tokens; #expect(LookStore.key(p) == k.map(LookStore.sister)); p.topic = .circles; #expect(LookStore.key(p) == k); p.days = 30; #expect(LookStore.key(p) != k)
        p.topic = .model; let m = LookStore.key(p); p.days = 7; #expect(LookStore.key(p) == m); p.topic = .before; #expect(LookStore.key(p) == nil)
        let a = LookStore.arguments(.init(question: .model, days: 90, project: "Astra", old: "a", new: "b"), zone: "Asia/Tokyo"); #expect(a["question"] == "model" && a["range"] == "90d" && a["zone"] == "Asia/Tokyo" && a["project"] == "Astra" && a["old"] == "a" && a["new"] == "b")
        #expect(LookStore.usageQuery(p).lines == true)
    }
    @Test func anOlderHelperIsNoFault() {
        #expect(LookStore.isOlder(Failure(.usage, "There is no command called “look”. Run agentbar help."))); #expect(!LookStore.isOlder(Failure(.failed, "There is no command called"))); #expect(!LookStore.isOlder(CancellationError()))
        let s = DashPreview.lookOlder.store; #expect(s.look.isOlder && s.look.answer == nil && s.look.problem != nil)
    }
    @Test func theLastAnswerStaysWhileTheNextIsRead() {
        let s = DashPreview.lookReading.store; #expect(s.look.answer != nil && s.look.isOld && s.look.isReading && s.look.request == nil)
        s.look.pick(days: 7); #expect(s.look.answer != nil && !s.look.isOld && !s.look.isReading && s.look.request?.isEmpty == false)
        // Another question has no answer yet, and shows none that is about something else.
        s.look.pick(.again); #expect(s.look.answer == nil && !s.look.isOld)
    }
    @Test func backBringsTheQuestionBack() {
        let s = DashPreview.look.store; #expect(s.part == .look && DashPage.reviews.home == .look && DashPage.reviews.tabs.first == .look); s.look.pick(.circles); s.look.pick(project: "Agent Helper")
        let was = s.place.look; s.showChats(.project, "Agent Helper", in: .week); #expect(s.part == .chats); s.back(); #expect(s.part == .look && s.place.look == was)
        s.look.pick(old: "a", new: "b"); s.look.pick(project: nil); #expect(s.place.look.old == nil && s.place.look.new == nil)
    }
    @Test func theRequestIsAboutTheQuestionThatIsAsked() throws {
        let s = DashPreview.lookCircles.store, circles = try #require(s.look.request); #expect(circles.contains("MacAgentHelper review circles")); s.look.pick(.done); #expect(s.look.request?.contains("MacAgentHelper review done") == true)
        // It has IDs and commands, and no word of a chat.
        for l in s.look.lines.values where !l.chat.isUntitled { #expect(!circles.contains(l.chat.title)) }
    }
    @Test func theMadeUpAnswerAgreesWithItsChats() throws {
        let s = DashPreview.look.store, a = try #require(s.look.answer), p = picture(a); #expect(a.chats > 0 && a.parts?.reduce(0) { $0 + $1.chats } == a.chats && a.projects?.reduce(0) { $0 + $1.chats } == a.chats); #expect(p.behind().allSatisfy { s.look.lines[$0] != nil })
        #expect(a.circles?.isEmpty == false && (a.circles ?? []).allSatisfy { s.look.lines[$0.id] != nil && !$0.signs.isEmpty })
    }
    @Test func theLastLineSaysHowFarEachMacWasRead() {
        let a = answer { $0.coverage = .init(macs: [.init(mac: "p", title: "Pro", to: now, complete: false), .init(mac: "a", title: "Air", to: nil, complete: false)]); $0.notCounted = 2 }, w = LookCover.words(a, fleet: nil, now: now)
        #expect(w.contains("Pro") && w.contains("Air") && w.contains(LookWords.whole) && w.contains(ChatWords.notCounted(2)))
    }

    // MARK: Signs
    @Test func aSignSaysItsNumberOnlyWhenItIsKnown() { #expect(LookWords.sign(.init(.tools)) == say("Look.sign.tools.some")); #expect(LookWords.sign(.init(.tools, count: 4, of: 9)) == say("Look.sign.tools", 4, 9)); #expect(LookWords.sign(.init(.prompts, count: 12)) == say("Look.sign.prompts", 12)) }
    @Test func aLineLoopsOnceForEachSign() {
        let r = CGRect(x: 0, y: 0, width: 76, height: 24); #expect(LoopLine(loops: 0).path(in: r).boundingRect.height < 0.01)
        for n in 1...5 { let b = LoopLine(loops: n).path(in: r).boundingRect; #expect(b.height > 10 && r.insetBy(dx: -1, dy: -1).contains(b)) }
    }
}
