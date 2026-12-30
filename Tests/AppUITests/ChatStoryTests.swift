import Foundation
import Testing
import HelperCore
@testable import AppUI

/// One chat over its own time. What the helper did not count is left out and never guessed.
@Suite @MainActor struct ChatStoryTests {
    let start = Date(timeIntervalSince1970: 1_798_300_800)
    private func fact(_ change: (inout RunFact) -> Void = { _ in }) -> RunFact {
        var f = RunFact(mac: "pro", run: "r", provider: .claude, stop: .finished); f.started = start; f.ended = start + 10_000; f.lastRequest = f.ended; f.tokens = RunTokens(input: 0, cacheRead: 900, cacheWrite: 0, output: 100); f.activeSeconds = 4000; change(&f); return f
    }
    private func at(_ s: Double) -> Date { start + s }
    private func story(_ f: RunFact, _ line: RunLine?, subs: [RunFact] = []) throws -> ChatStory { try #require(ChatStory(f, line: line, subs: subs, called: [:], hue: .orange, now: at(20_000))) }

    @Test func tokensAddUpAndWaitsStandBetweenWork() throws {
        let line = RunLine([(0, 100, false), (400, 200, false), (4000, 50, true), (6000, 300, false), (10_000, 400, false)].map { (start.timeIntervalSince1970 + $0.0, $0.1, $0.2) }, held: [])
        #expect(line.points.last?.tokens == 1000 && line.points.last?.subagents == 50); #expect(line.work.map { $0.to.timeIntervalSince($0.from) } == [400, 0, 0])
        let s = try story(fact(), line); #expect(s.lines.map(\.id) == ["own", "subs"] && s.lines[0].total == 1000 && zip(s.lines[0].points, s.lines[0].points.dropFirst()).allSatisfy { $0.y <= $1.y && $0.x <= $1.x })
        #expect(s.events.map(\.mark) == [.start, .waited, .waited, .end] && s.events[1].words == say("Chats.event.waited", PanelWords.span(5600)))
    }
    @Test func aLimitIsToldWithWhenItWentOn() throws {
        let line = RunLine([(0.0, 100, false), (300, 100, false), (9000, 100, false), (10_000, 100, false)].map { (start.timeIntervalSince1970 + $0.0, $0.1, $0.2) }, held: [.init(at: at(320), until: at(9000))])
        let s = try story(fact(), line); #expect(s.events.map(\.mark) == [.start, .held, .on, .end] && s.held.count == 1, "the time a limit held it is not said to be a wait as well")
        let e = try story(fact { $0.stop = .limit; $0.stopAt = self.at(10_000) }, nil); #expect(e.events.map(\.mark) == [.start, .held] && e.events.last?.words == ChatWords.stop(.limit))
    }
    @Test func withoutTheHelpersCountOnlyTheEndsAreTold() throws {
        let s = try story(fact(), nil); #expect(s.lines.isEmpty && s.work.isEmpty && s.events.map(\.mark) == [.start, .end] && s.total == 1000)
        #expect(ChatStory(fact { $0.started = nil; $0.ended = nil; $0.lastRequest = nil }, line: nil, subs: [], called: [:], hue: .orange, now: start) == nil)
        #expect(try story(fact { $0.tokens = nil }, nil).total == nil)
    }
    @Test func subAgentsStandSideBySideOnlyWhileTheyRanTogether() throws {
        func sub(_ i: Int, _ a: Double, _ b: Double) -> RunFact { var f = RunFact(mac: "pro", run: "s\(i)", provider: .claude); f.parent = "r"; f.started = at(a); f.ended = at(b); return f }
        let s = try story(fact(), nil, subs: [sub(1, 100, 3000), sub(2, 200, 2000), sub(3, 4000, 5000)]); #expect(s.subs.map(\.row) == [0, 1, 0] && s.rows == 2)
        let many = try story(fact(), nil, subs: (0..<12).map { sub($0, 100, 3000) }); #expect(many.rows == ChatStory.mostRows && many.events.contains { $0.mark == .subs })
    }
    @Test func aLongChatStaysSmallAndKeepsItsEnd() {
        let l = RunLine((0..<20_000).map { (Double($0) * 30, 10, false) }, held: []); #expect(l.points.count <= 162 && l.points.last?.tokens == 200_000 && l.work.count == 1)
    }
    @Test func modelNamesAreShort() {
        for (id, name) in [("claude-opus-5-5", "Opus 5.5"), ("claude-sonnet-5", "Sonnet 5"), ("gpt-6.3-astra", "GPT-6.3 Astra"), ("gemini-3.5-pro", "Gemini 3.5 Pro"), ("claude-haiku-4-5-20251001", "Haiku 4.5"), ("glm-5.2", "GLM 5.2"), ("some model", "some model")] { #expect(ChatLine.short(id) == name) }
    }
}
