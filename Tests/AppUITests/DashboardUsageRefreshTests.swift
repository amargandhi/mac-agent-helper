import Foundation
import Synchronization
import Testing
import HelperCore
@testable import AppUI

@Suite @MainActor struct DashboardUsageRefreshTests {
    private final class Calls: Sendable {
        private let log = Mutex<[Request]>([])
        var requests: [Request] { log.withLock { $0 } }
        func helper(at now: Date, gate: DispatchSemaphore? = nil) throws -> TinyHelper {
            let path = NSTemporaryDirectory() + "du-\(UUID().uuidString.prefix(10)).s"
            try #require(path.utf8.count <= 103)
            let latest = RefreshNowTests.fleet([RefreshNowTests.window("5h", 0, now + 9000)], at: now)
            return try TinyHelper(path) { [self] request in
                log.withLock { $0.append(request) }
                switch request.verb {
                case "now":
                    if let gate { _ = gate.wait(timeout: .now() + 5) }
                    return Answer(req: request.id)
                case "snapshot": return RefreshNowTests.reply(request, latest, "fresh")
                case "usage-year":
                    let period = try! UsagePeriod(UsageQuery(.days30), now: now)
                    let year = UsageYear(from: period.from, to: now, zone: TimeZone.current.identifier, first: nil,
                                         days: [], models: [], distinctChats: 0, now: now) { _ in true }
                    return Answer(req: request.id, data: Wire.value(year))
                default: return Answer(req: request.id, error: Failure(.failed, "Unexpected request"))
                }
            }
        }
    }

    private func dashboard(_ part: DashPart, _ path: String, _ now: Date) -> DashStore {
        let model = AppModel(socket: path)
        model.fleet = RefreshNowTests.fleet([RefreshNowTests.window("5h", 90, now + 9000)], at: now - 60)
        model.connection = .live
        if part == .watch { model.watchBoard = WatchBoard(feed: nil, defaults: nil) }
        let store = DashStore(model: model, part: part, defaults: nil)
        store.clock = { now }
        store.seen(true)
        return store
    }

    @Test(arguments: [DashPart.tokens, .now])
    func staleReportOverridesSuccessfulLimits(_ part: DashPart) async throws {
        let now = Date(), calls = Calls(), server = try calls.helper(at: now)
        defer { server.stop() }
        let store = dashboard(part, server.path, now)
        defer { store.seen(false) }
        store.reads.request = { _, _, _ in throw Failure(.failed, "Report unavailable") }
        store.refreshPage()
        let task = try #require(store.refreshingUsage)
        await task.value
        #expect(store.usageFeedback == DashWords.usageFailed)
    }

    @Test func liveControlIsOnlyOnUsagePages() {
        #expect(Set(DashPart.allCases.filter(\.offersUsageRefresh)) == [.now, .limits, .tokens, .watch])
    }

    @Test(arguments: [DashPart.now, .limits, .tokens, .watch])
    func oneLiveCheckThenOnlyTheDisplayedReports(_ part: DashPart) async throws {
        let now = Date(), calls = Calls(), server = try calls.helper(at: now)
        defer { server.stop() }
        let store = dashboard(part, server.path, now)
        defer { store.seen(false) }
        if part == .tokens {
            store.pick(range: .days30)
            store.only(UsageFilter(group: .account, id: "claude/a", title: "Studio"))
        }
        let query = store.query
        var reads: [String] = [], ranges: [String] = []
        store.reads.request = { verb, args, _ in
            #expect(calls.requests.map(\.verb) == ["now", "snapshot"])
            reads.append(verb)
            switch verb {
            case "usage":
                let range = try #require(args["range"]?.string)
                ranges.append(range)
                let q = part == .tokens ? query : (range == UsageRange.today.rawValue ? WorkPicture.Span.today : .week).query
                if part == .tokens { #expect(args["account"] == "claude/a" && args["lines"] == true) }
                return Answer(req: verb, data: Wire.value(DashPreview.report(q, now)))
            case "series": return Answer(req: verb, data: .array([]))
            case "limit-periods": return Answer(req: verb, data: Wire.value(LimitPeriodsPage()))
            case "limit-facts": return Answer(req: verb, data: .object(["credits": .array([])]))
            default: throw Failure(.failed, "Unexpected read")
            }
        }
        store.refreshPage()
        let request = try #require(store.refreshingUsage)
        store.refreshPage()
        #expect(store.refreshingUsage == request)
        await request.value
        #expect(store.refreshingUsage == nil && !store.model.isRefreshingUsage)
        #expect(store.usageFeedback != nil && store.usageFeedback == store.model.usageRefreshNote)
        let expected = part == .tokens ? ["now", "snapshot", "usage-year"] : part == .limits ? ["now", "snapshot", "usage-split"] : ["now", "snapshot"]      // the limits page has the split by Mac
        #expect(calls.requests.map(\.verb) == expected)
        #expect(calls.requests.first?.args["require_live"] == true)
        #expect(store.model.fleet?.accounts.first?.limits.value?.first?.usedPercent == 0)
        switch part {
        case .now:
            #expect(reads == ["usage", "usage"])
            #expect(Set(ranges) == [UsageRange.today.rawValue, UsageRange.days7.rawValue])
        case .tokens:
            #expect(reads == ["usage"] && ranges == [UsageRange.days30.rawValue])
            #expect(store.reads.usage(query) != nil && store.usageRefresh == 1)
            let ask = try #require(store.linkedActivityAsk)
            #expect(ask.account == "claude/a" && ask.year == nil)
            #expect(calls.requests.last?.args["from"] == .string(store.usage.span.lowerBound.ISO8601Format()))
            #expect(calls.requests.last?.args["to"] == .string(store.usage.span.upperBound.ISO8601Format()))
            #expect(store.model.years[ask]?.answer?.length == 30)
        case .limits:
            #expect(reads.allSatisfy { ["series", "limit-periods", "limit-facts"].contains($0) })
            #expect(reads.filter { $0 == "limit-facts" }.count == 1)
            await store.reads.loadExtras()
            #expect(reads.filter { $0 == "limit-facts" }.count == 1)
        case .watch:
            #expect(reads.isEmpty && !store.model.watchBoard.isRunning)
        default: Issue.record("Unexpected page")
        }
    }

    /// Choosing another limit is a new question: its split is asked for, so the tile does not wait for ever.
    @Test func choosingAnotherLimitAsksForItsSplit() async throws {
        let now = Date(), calls = Calls(), server = try calls.helper(at: now)
        defer { server.stop() }
        let model = AppModel(socket: server.path)
        model.fleet = RefreshNowTests.fleet([RefreshNowTests.window("5h", 40, now + 9000), RefreshNowTests.window("week", 20, now + 300_000)], at: now - 60)
        model.connection = .live
        let store = DashStore(model: model, part: .limits, defaults: nil)
        store.clock = { now }
        store.seen(true)
        defer { store.seen(false) }
        store.reads.request = { verb, _, _ in
            switch verb {
            case "series": return Answer(req: verb, data: .array([]))
            case "limit-periods": return Answer(req: verb, data: Wire.value(LimitPeriodsPage()))
            case "limit-facts": return Answer(req: verb, data: .object(["credits": .array([])]))
            default: throw Failure(.failed, "Unexpected read")
            }
        }
        store.show(account: "claude/a", meter: "5h")
        #expect(store.reading.split == DashReads.SplitKey(account: "claude/a", window: "5h", hourly: true))
        await store.read(store.reading)
        store.pick(meter: "week")
        #expect(store.reading.split == DashReads.SplitKey(account: "claude/a", window: "week", hourly: false))
        await store.read(store.reading)
        let asked = calls.requests.filter { $0.verb == "usage-split" }.map { $0.args["window"]?.string }
        #expect(asked == ["5h", "week"])
    }

    @Test(arguments: [true, false])
    func leavingDuringLiveCheckSkipsReport(_ hide: Bool) async throws {
        let now = Date(), calls = Calls(), gate = DispatchSemaphore(value: 0)
        let server = try calls.helper(at: now, gate: gate)
        defer { gate.signal(); server.stop() }
        let store = dashboard(.tokens, server.path, now)
        defer { store.seen(false) }
        store.reads.request = { _, _, _ in Issue.record("Read for a page which was left"); throw CancellationError() }
        store.refreshPage()
        let task = try #require(store.refreshingUsage)
        let end = ContinuousClock.now + .seconds(3)
        while calls.requests.isEmpty, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        try #require(calls.requests.first?.verb == "now")
        if hide { store.seen(false) } else { store.go(DashPart.watch) }
        gate.signal()
        await task.value
        #expect(store.refreshingUsage == nil && store.usageRefresh == 0 && store.usageFeedback == nil)
        #expect(calls.requests.map(\.verb) == ["now", "snapshot"])
    }
}
