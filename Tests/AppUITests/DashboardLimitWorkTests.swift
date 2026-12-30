import Foundation
import HelperCore
import Testing
@testable import AppUI

@Suite @MainActor struct DashboardLimitWorkTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func dashboard(_ page: DashPart, count: Int = 1) -> DashStore {
        let model = AppModel(socket: "")
        let window = LimitWindow(id: "5h", title: "5 hours", usedPercent: 40, resetsAt: now + 3600, durationSeconds: 18_000)
        let accounts = (0..<count).map { i in
            AccountUsage(id: "claude/\(i)", provider: .claude, displayName: "Account \(i)",
                         limits: .init([window], state: .live, at: now - 60, source: "fixture"))
        }
        model.fleet = .init(me: "test", macs: [], accounts: accounts, needs: [], events: [])
        model.connection = .live; model.readAt = now
        let store = DashStore(model: model, part: page, defaults: nil)
        store.clock = { now }
        store.seen(true)
        return store
    }

    @Test func liveOverviewNeedsNoSeriesAndOpeningLimitsReadsOnlyThisPeriod() async throws {
        let s = dashboard(.now, count: 9)
        defer { s.seen(false) }
        ChatPreview.fill(s.chats.reads, ChatStore.week, [], now)
        ChatPreview.fill(projects: s.chats.reads, [], now)
        var calls: [String] = [], names: [String] = []
        s.reads.request = { verb, args, _ in
            calls.append(verb)
            switch verb {
            case "usage":
                let span: WorkPicture.Span = args["range"]?.string == UsageRange.today.rawValue ? .today : .week
                return Answer(req: verb, data: Wire.value(DashPreview.report(span.query, now)))
            case "history": return Answer(req: verb, data: Wire.value(DashPreview.copies(now)))
            case "series":
                #expect(args["from"]?.date == now - 14_400 - DashReads.lead)
                names = try #require(args["names"]).items.compactMap(\.string)
                return Answer(req: verb, data: Wire.value(names.map { Series(id: $0, title: "", unit: "%", points: []) }))
            case "limit-facts": return Answer(req: verb, data: .object(["credits": .array([])]))
            default: throw Failure(.failed, "Unexpected request")
            }
        }
        await s.read(s.reading)
        #expect(calls == ["usage", "usage", "history"])
        #expect(s.overview.limitRows.count == 9)
        #expect(s.overview.limitRows.allSatisfy { $0.meters.first?.current == 40 })
        calls.removeAll()
        s.go(DashPart.limits)
        await s.read(s.reading)
        #expect(calls == ["series", "limit-facts"])
        #expect(names.count == 9 && Set(names) == Set(s.reading.names))
        #expect(s.accounts.rows.allSatisfy { $0.line?.used == 0.4 })
    }

    @Test func warmWeekDoesNotExtendNewShortLineAndEarlierCorrectionIsFetched() async throws {
        let reads = DashReads(model: AppModel(socket: ""))
        let week = "usage/claude/a/week", short = "usage/claude/b/5h", floor = now - 170 * 3600
        reads.keep([], for: week, from: floor, to: now - 90)
        var starts: [String: [Date]] = [:]
        reads.request = { _, args, _ in
            let names = try #require(args["names"]).items.compactMap(\.string)
            for n in names { starts[n, default: []].append(try #require(args["from"]?.date)) }
            return Answer(req: "series", data: Wire.value(names.map { Series(id: $0, title: "", unit: "%", points: []) }))
        }
        await reads.load([week, short], from: floor, to: now, starts: [week: now - 500_000, short: now - 3600])
        #expect(starts[week] == [now - 150])
        #expect(starts[short] == [now - 3600 - DashReads.lead])
        #expect(reads.track(short)?.from == now - 3600)
        starts = [:]
        await reads.load([short], from: floor, to: now + 30, starts: [short: now - 7200])
        #expect(starts[short] == [now - 7200 - DashReads.lead])
        #expect(reads.track(short)?.from == now - 7200)
    }

    @Test func repeatedDrawReusesLinesButAcceptsCorrectionsToHistoryAndSnapshot() throws {
        let s = dashboard(.limits)
        defer { s.seen(false) }
        let name = try #require(s.reading.names.first)
        func record(_ value: Double) {
            let points = [SeriesPoint(at: now - 12_000, value: value), .init(at: now - 9000, value: nil), .init(at: now - 6000, value: 25)]
            s.reads.keep(points, for: name, from: now - 14_400, to: now)
            s.draw()
        }
        record(10)
        let first = s.accounts
        let row = try #require(first.rows.first?.line), detail = try #require(first.limit?.line)
        #expect(row.isEnough && detail.isEnough)
        // Change a page label so put() cannot hide a freshly allocated replacement.
        s.model.fleet?.accounts[0].plan = "team"
        s.draw()
        let next = s.accounts
        #expect(next.plan != first.plan)
        func shared<T>(_ x: [T], _ y: [T]) -> Bool {
            x.withUnsafeBufferPointer { a in y.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress } }
        }
        let newRow = try #require(next.rows.first?.line), newDetail = try #require(next.limit?.line)
        #expect(shared(row.points, newRow.points))
        #expect(shared(detail.points, newDetail.points))
        record(15)
        #expect(s.accounts.rows.first?.line?.points.first?.y == 0.15)
        #expect(s.accounts.allowance?.points.map(\.value) == [15, nil, 25, 40])
        s.model.fleet?.accounts[0].limits.value?[0].usedPercent = 0
        s.draw()
        #expect(s.accounts.rows.first?.line?.used == 0 && s.accounts.limit?.line?.used == 0)
        s.model.fleet?.accounts[0].limits.state = .lastKnown
        s.draw()
        #expect(s.accounts.rows.first?.line?.isOld == true && s.accounts.limit?.line?.isOld == true)
    }

    @Test(arguments: [12, 21])
    func chatIntervalsIncludeTheRightEdgeExactlyOnce(_ count: Int) {
        #expect(WorkPicture.chatBin(0, count: count) == 0)
        #expect(WorkPicture.chatBin(1, count: count) == count - 1)
        for i in 1..<count {
            let edge = Double(i) / Double(count)
            #expect(WorkPicture.chatBin(edge.nextDown, count: count) == i - 1)
            #expect(WorkPicture.chatBin(edge, count: count) == i - 1)
            #expect(WorkPicture.chatBin(edge.nextUp, count: count) == i)
        }
    }

    @Test func overviewCountsEveryChatButOnlyPlotsKnownProviders() {
        let s = dashboard(.now)
        defer { s.seen(false) }
        let starts = (0..<210).map { i in
            ChatStore.Newest.Start(id: String(i), provider: i.isMultiple(of: 2) ? .claude : .codex, began: now - Double(i * 60), last: now)
        }
        let list = ChatStore.Newest(lines: [], starts: starts, week: 210, whole: true)
        for measure in [WorkPicture.Measure.chats, .tokens] {
            let work = WorkPicture(reads: s.reads, chats: list, agents: [.init(provider: nil, began: now, last: nil)], span: .week, measure: measure, now: now)
            #expect(work.chats == 211)
            if measure == .chats { #expect(work.lines.map(\.total) == [105, 105]) }
            else { #expect(work.lines.isEmpty) }
        }
    }
}
