import Foundation
import Testing
import HelperCore
@testable import AppUI

/// Chats that an error ended and chats that a limit held, each added up over the days.
@Suite @MainActor struct ReviewWhyTests {
    private let now = Date(timeIntervalSince1970: 1_798_300_800 + 43_200), c = Calendar.current
    private func sum(_ total: Int, stops: [(RunStop, Int)] = [], days: [(Int, Int)] = [], from: Date) -> RunFactSummary {
        var s = RunFactSummary(from: from, to: now, zone: "UTC", total: .init(id: "", chats: total)); s.stops = stops.map { .init(id: $0.0.rawValue, chats: $0.1) }
        s.days = days.map { .init(id: String(Int(c.date(byAdding: .day, value: $0.0, to: from)!.timeIntervalSince1970)), chats: $0.1) }; return s
    }
    @Test func errorsAddUpDayByDayAndLimitsStandApart() throws {
        let q = ReviewWhy.query(.week, mac: "pro"), a = q.range(now).lowerBound, b = ReviewWhy.previous(q, now).range(now).lowerBound
        let w = try #require(ReviewWhy(q, errors: sum(6, days: [(1, 4), (6, 2)], from: a), limited: sum(7, days: [(0, 7)], from: a), before: sum(30, stops: [(.limit, 3), (.error, 5), (.finished, 22)], from: b), all: sum(40, stops: [(.limit, 7), (.error, 6)], from: a), ink: ChartInk.aim, now: now))
        #expect(w.count == 6 && w.limits == 7 && w.was == 8 && w.stopped == 13 && w.lines.map(\.id) == ["errors", "limits"] && w.lines[0].total == 6 && w.lines[1].total == 7)
        #expect(w.lines[0].reading(at: 2 / 7) == 4 && w.lines[0].reading(at: 0.5) == 4 && w.lines[0].points.count == 8)
        // A limit is no fault.
        #expect(w.lines[1].colour == ChartInk.aim && w.lines[0].colour == ChartInk.fault)
    }
    /// Under three of a kind the figure says it all.
    @Test func aFewHaveNoLine() throws {
        let q = ReviewWhy.query(.week, mac: nil), a = q.range(now).lowerBound
        let w = try #require(ReviewWhy(q, errors: sum(2, days: [(1, 2)], from: a), limited: sum(5, days: [(2, 5)], from: a), before: nil, all: sum(7, stops: [(.limit, 5)], from: a), now: now)); #expect(w.count == 2 && w.lines.map(\.id) == ["limits"] && w.few.map(\.id) == ["errors"] && w.few[0].count == 2)
    }
    /// The counts by day hold a chat on every day it worked. It was stopped once.
    @Test func aChatOfSeveralDaysIsStoppedOnce() throws {
        let q = ReviewWhy.query(.week, mac: nil), a = q.range(now).lowerBound, s = sum(5, days: [(1, 5), (2, 5), (3, 5)], from: a), all = sum(9, from: a)
        // On which of its days is not known, so nothing is drawn.
        #expect(try #require(ReviewWhy(q, errors: s, before: nil, all: all, now: now)).lines.isEmpty)
        let at = c.date(byAdding: .day, value: 3, to: a)! + 60, w = try #require(ReviewWhy(q, errors: s, before: nil, all: all, ended: Array(repeating: at, count: 5), now: now)); #expect(w.lines[0].total == 5 && w.lines[0].reading(at: 3 / 7) == 0)
    }
    /// One dot for each on its day.
    @Test func aFewHaveADotEach() throws {
        let q = ReviewWhy.query(.week, mac: nil), a = q.range(now).lowerBound, at = c.date(byAdding: .day, value: 3, to: a)! + 60, w = try #require(ReviewWhy(q, errors: sum(2, days: [(3, 2)], from: a), before: nil, all: sum(7, from: a), ended: [at, a - 60], now: now))
        #expect(w.lines.isEmpty && w.few[0].at == [3.5 / 7] && w.few.map(\.count) == [2, 0])
    }
    /// Two of one day are two dots, and a line never ends below the count.
    @Test func whatIsDrawnIsWhatIsCounted() throws {
        #expect(StopDots.beside(0, [0.5, 0.5]) == -6.5 && StopDots.beside(1, [0.5, 0.5]) == 6.5 && StopDots.beside(0, [0.2, 0.5]) == 0)
        let q = ReviewWhy.query(.week, mac: nil), a = q.range(now).lowerBound, w = try #require(ReviewWhy(q, errors: sum(4, from: a), before: nil, all: sum(7, from: a), ended: [a + 60, a + 90, a + 120, a - 60], now: now)); #expect(w.lines.isEmpty && w.few[0].count == 4)
    }
    @Test func aReviewCallsAModelByItsName() { #expect(ReviewsPicture.plain("Use claude-opus-5-5 for it, not claude-sonnet-4-5-20250929.") == "Use Opus 5.5 for it, not Sonnet 4.5." && ReviewsPicture.plain("claude-notes stays") == "claude-notes stays") }
    @Test func unreadIsDifferentFromNone() throws {
        let q = ReviewWhy.query(.week, mac: nil), a = q.range(now).lowerBound; #expect(ReviewWhy(q, errors: nil, before: nil, all: sum(4, from: a), now: now) == nil && ReviewWhy(q, errors: sum(0, from: a), before: nil, all: nil, now: now) == nil)
        let w = try #require(ReviewWhy(q, errors: sum(0, from: a), before: nil, all: sum(4, from: a), now: now)); #expect(w.count == 0 && w.lines.isEmpty)
    }
    /// Nothing was read of the days before: that is not the same as none.
    @Test func whatNobodyReadIsNoComparison() throws {
        let q = ReviewWhy.query(.week, mac: nil), a = q.range(now).lowerBound; func was(_ s: RunFactSummary) throws -> Int? { try #require(ReviewWhy(q, errors: sum(2, from: a), before: s, all: sum(9, from: a), now: now)).was }
        #expect(try was(sum(0, from: a)) == nil); #expect(try was(sum(6, stops: [(.finished, 6)], from: a)) == 0)
    }
    @Test func aCommonErrorHasAPlainName() throws {
        #expect(StopKind.of("xcodebuild: no signing certificate “Mac Development” found in the keychain") == .signing && StopKind.of("Operation not permitted when writing") == .permission && StopKind.of("No space left on device") == .disk)
        #expect(StopKind.of("ssh: Permission denied (publickey)") == .signin && StopKind.of("connect: Connection timed out") == .timeout)
        // What is not known for certain keeps the agent's words.
        #expect(StopKind.of("The lorry is late") == nil)
        for k in StopKind.allCases { #expect(!k.name.isEmpty && k.name.count <= 28) }
        let s = DashPreview.blocked.store(at: now).agents.stops; #expect(s.allSatisfy { $0.name != nil && $0.text.hasPrefix("“") } && Set(s.map(\.title)).count == s.count)
    }
    /// Two causes with one name would be one row twice, so both keep their words.
    @Test func twoErrorsOfOneKindAreToldApart() {
        let s = DashPreview.blocked.store, t = Date(); func g(_ id: String, _ text: String) -> BlockedGroup { .init(id: id, mac: "pro", text: text, command: nil, fix: nil, fixBy: nil, fixAt: nil, count: 1, runs: 1, cameBack: false, by: ["claude"], projects: [], firstAt: t.addingTimeInterval(-900), lastAt: t.addingTimeInterval(-60)) }
        s.reads.keep(stops: [g("a", "No such file: one"), g("b", "No such file: two"), g("c", "Tests failed")], on: nil, .week); s.draw(); #expect(s.agents.stops.count == 3 && s.agents.stops.count { $0.name == nil } == 2)
    }
    @Test func onlyAWeekIsComparedWithTheOneBefore() throws {
        let q = ReviewWhy.query(.month, mac: nil), a = q.range(now).lowerBound; #expect(try #require(ReviewWhy(q, errors: sum(2, from: a), before: sum(9, from: a), all: sum(9, from: a), now: now)).was == nil)
    }
    @Test func theWeekBeforeFollowsTheClocks() throws {
        var c = Calendar(identifier: .gregorian); c.timeZone = try #require(TimeZone(identifier: "Europe/London"))
        let now = try #require(c.date(from: DateComponents(year: 2026, month: 4, day: 6))), q = ChatQuery(), b = ReviewWhy.previous(q, now, c).range(now, c)
        #expect(b.upperBound == q.range(now, c).lowerBound && b.lowerBound == c.startOfDay(for: b.lowerBound)); #expect(b.upperBound.timeIntervalSince(b.lowerBound) == 167 * 3600)
    }
    @Test func theStoppedPageHasItsChartAndTheReviewsTheirChats() throws {
        #expect(DashPreview.blocked.store.agents.why?.lines.count == 2); let s = DashPreview.reviews.store, r = try #require(s.reviews.picture.shown); #expect(r.findings[0].lines.count == 3 && r.findings[0].dots.count == 3 && r.findings[0].lines.allSatisfy { !$0.when.isEmpty } && r.findings[0].dots.allSatisfy { $0.at >= r.from && $0.at <= r.to } && r.findings[0].lines.allSatisfy { !$0.isUntitled })
    }
}
