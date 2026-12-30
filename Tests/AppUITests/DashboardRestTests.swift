import Foundation
import Observation
import Synchronization
import Testing
import HelperCore
@testable import AppUI

/// Observation reports the first invalidation of each tracked view. No window, socket or timer is needed.
private final class Invalidations: Sendable {
    private let count = Mutex(0)
    func changed() { count.withLock { $0 += 1 } }
    var value: Int { count.withLock { $0 } }
}

@Suite @MainActor struct DashboardRestTests {
    private func dashboard(_ part: DashPart = .now) -> DashStore {
        let model = AppModel(socket: ""), now = Date()
        model.fleet = DashPreview.fleet(now, trouble: false); model.connection = .live
        let s = DashStore(model: model, part: part, defaults: nil)
        s.clock = { now }
        return s
    }

    @Test func firstPicturePrecedesVisibilityAndHiddenUpdatesDoNothing() async {
        let s = dashboard(), now = s.clock(), pictures = Invalidations()
        var questions = 0, draws = 0
        s.clock = { draws += 1; return now }
        s.reads.request = { verb, _, _ in questions += 1; return Answer(req: verb) }
        s.prepare()
        #expect(s.overview.phase == .ready && !s.overview.agents.isEmpty)
        s.seen(true)   // SwiftUI attached the host, AppKit has not shown it
        await s.follow()
        s.visible(true)
        #expect(draws == 1 && questions == 0)
        let first = s.reading
        s.visible(false)
        withObservationTracking { _ = (s.overview, s.shell) } onChange: { pictures.changed() }
        s.model.connection = .down("Offline")
        s.draw(); await s.read(first); await s.follow()
        #expect(draws == 1 && questions == 0 && pictures.value == 0)
        s.visible(true)
        #expect(s.shell.isDown && pictures.value == 1 && s.reading != first)
    }

    @Test func selectionOnlyInvalidatesTheInspector() throws {
        let s = dashboard(), sidebar = Invalidations(), detail = Invalidations()
        s.seen(true)
        let agent = try #require(s.overview.agents.first?.id)
        withObservationTracking { _ = (s.page, s.shell, s.reading) } onChange: { sidebar.changed() }
        withObservationTracking { _ = s.detail } onChange: { detail.changed() }
        s.pick(agent: agent); s.pick(agent: agent)
        #expect(sidebar.value == 0 && detail.value == 1)
        s.go(.tokens)
        #expect(sidebar.value == 1)
    }

    @Test func overviewAsksForTheSelectedPeriodFirst() async {
        let s = dashboard(), now = s.clock()
        ChatPreview.fill(s.chats.reads, ChatStore.week, [], now)
        s.workSpan = .week
        var questions: [String] = []
        s.reads.request = { verb, args, _ in
            questions.append(args["range"]?.string ?? verb)
            if verb == "usage" { return Answer(req: verb, data: Wire.value(DashPreview.report(WorkPicture.Span.week.query, now))) }
            return Answer(req: verb, data: Wire.value(DashPreview.copies(now)))
        }
        s.seen(true); await s.read(s.reading)
        // Today stands beside a usual day of the week, whichever of the two is drawn.
        #expect(Array(questions.prefix(3)) == [UsageRange.days7.rawValue, UsageRange.today.rawValue, "history"])
        // How each week went is the longest, so it comes last.
        #expect(questions.dropFirst(3).allSatisfy { $0 == "series" }); let n = questions.count
        s.go(.macSettings); await s.follow()
        #expect(questions.count == n)
        s.seen(false)
        #expect(s.reads.usage(WorkPicture.Span.week.query) == nil)
    }

    @Test func coveringDuringTheFirstReplyStopsTheScan() async {
        let s = dashboard(.changed)
        var questions: [String] = []
        s.reads.request = { [weak s] verb, _, _ in
            questions.append(verb); s?.seen(false)
            return Answer(req: verb, data: .object(["changes": .array([]), "notes": .array([]), "tools": .array([])]))
        }
        s.seen(true); await s.follow()
        #expect(questions == ["switch"])
        #expect(!s.reads.isScanning && s.reads.review == nil && s.reads.reviewProblem == nil)
    }

    @Test func quietOverviewDoesNotMoveWithTheClock() {
        let s = dashboard(), page = Invalidations(), sidebar = Invalidations()
        // Within an hour: at the full hour the next reading has a bar more, and that is something new to draw.
        let t = Calendar.current.startOfDay(for: s.clock()).addingTimeInterval(55200)
        s.model.fleet = FleetSnapshot(me: "", macs: [], accounts: [], needs: [], events: [])
        s.clock = { t }
        s.workSpan = .today
        let q = WorkPicture.Span.today.query
        s.reads.keep(DashPreview.report(q, t), for: q)
        s.seen(true)
        withObservationTracking { _ = s.overview } onChange: { page.changed() }
        withObservationTracking { _ = s.shell } onChange: { sidebar.changed() }
        s.clock = { t.addingTimeInterval(30) }; s.draw()
        var same = DashPreview.report(q, t)
        same.to = s.clock()
        s.reads.keep(same, for: q); s.draw()
        #expect(page.value == 0 && sidebar.value == 0)
        s.reads.keep(DashPreview.report(q, s.clock()), for: q); s.draw()
        #expect(page.value == 1 && sidebar.value == 0)
    }

    @Test func firstPictureUsesCurrentHourlyBarsFromThePanel() {
        let s = dashboard(), t = Calendar.current.startOfDay(for: Date()).addingTimeInterval(54000)
        s.clock = { t }
        s.model.today = DashPreview.report(UsageQuery(.today, compare: false), t)
        s.prepare()
        #expect(RunningChart.isEnough(s.overview.work.lines))
        #expect(s.overview.work.tokens == s.model.today?.total.tokens.total)
    }

    @Test func midnightAndFailedRefreshCannotBringBackYesterdaysFigures() async {
        let s = dashboard(), t = s.clock()
        s.workSpan = .today
        for span in WorkPicture.Span.allCases { s.reads.keep(DashPreview.report(span.query, t), for: span.query) }
        s.seen(true)
        #expect(s.overview.work.tokens != nil)
        s.seen(false)
        s.clock = { t.addingTimeInterval(26 * 3600) }
        s.prepare(); s.visible(true)
        #expect(s.overview.work.tokens == nil && s.overview.work.lines.isEmpty)
        s.reads.request = { _, _, _ in throw CancellationError() }
        await s.reads.loadUsage(WorkPicture.Span.today.query); s.draw()
        #expect(s.overview.work.tokens == nil && s.reads.usage(WorkPicture.Span.week.query) == nil)
    }

    @Test func partialTokensAreQualifiedAndAnIncompleteZeroIsUnknown() async {
        let s = dashboard(), t = s.clock(), q = WorkPicture.Span.week.query
        s.workSpan = .week
        let report = DashPreview.report(q, t)
        s.reads.request = { verb, _, _ in Answer(req: verb, outcome: .partial, text: "This is partial: 2 hours with new requests are still being added up. Ask again in a minute.", data: Wire.value(report)) }
        await s.reads.loadUsage(q); s.seen(true)
        #expect(s.overview.work.tokens == report.total.tokens.total && s.overview.work.reading.partial)
        var empty = report
        empty.coverage = UsageCoverage(); empty.total = UsageFigures(); empty.bars = []
        s.reads.keep(empty, for: q); s.draw()
        #expect(s.overview.work.tokens == nil)
    }

    @Test func newerRefreshWinsEvenIfItFinishesFirst() async {
        let s = dashboard(.tokens), q = s.query, t = s.clock()
        var calls = 0
        s.reads.request = { [weak s] verb, _, _ in
            calls += 1
            let first = calls == 1
            if first { await s?.reads.loadUsage(q) }
            var r = DashPreview.report(q, t); r.rowsLeftOut = first ? 1 : 2
            return Answer(req: verb, data: Wire.value(r))
        }
        await s.reads.loadUsage(q)
        #expect(calls == 2 && s.reads.usage(q)?.rowsLeftOut == 2)
    }

    @Test func undoSurvivesCoveringAndEndsOnClose() {
        let s = dashboard()
        s.seen(true)
        s.actions.showPreview(undo: .init(words: "Undo", request: "r", mac: nil))
        s.chats.newWith = ["m/r"]
        s.seen(false); s.seen(true)
        #expect(s.actions.undo?.request == "r" && s.chats.newWith == ["m/r"])
        s.closed()
        #expect(s.actions.undo == nil && s.chats.newWith == nil)
    }

    @Test func closingFromAnotherPageReleasesLargeHistory() {
        let s = dashboard(.chats), t = s.clock()
        let facts = ChatPreview.facts(t, count: ChatReads.page + 20)
        s.chats.reads.keep(RunFactPage(runs: facts, next: nil, total: facts.count, coverage: ChatPreview.coverage(t)), for: s.place.chats, now: t)
        s.seen(true)
        #expect(!s.chats.rows.isEmpty)
        s.go(.tokens)
        #expect(s.chats.rows.isEmpty && s.chats.groups.isEmpty)
        s.closed()
        #expect(s.chats.rows.isEmpty && s.chats.groups.isEmpty && s.chats.reads.lists.isEmpty)
    }
}
