import Foundation
import Testing
@testable import HelperServer
import HelperCore

private let firstModel = "claude-fixture-1", secondModel = "claude-fixture-2"

/// Both models are always listed. A model may first be used on a day when neither list changed.
private struct RefreshFeeds: PriceFetching {
    var input = 2
    var offline: PriceList?
    var only304 = false

    func get(_ list: PriceList, etag: String?) async throws -> PriceReply {
        if list == offline { throw Failure(.failed, "Offline") }
        let tag = "\(list.rawValue)-\(input)"
        if only304 || etag == tag { return .unchanged }
        let rows = [firstModel, secondModel].map { id in
            switch list {
            case .litellm: #""\#(id)":{"litellm_provider":"anthropic","mode":"chat","input_cost_per_token":\#(input)e-06,"output_cost_per_token":8e-06}"#
            case .modelsDev: #""\#(id)":{"cost":{"input":\#(input),"output":8}}"#
            }
        }.joined(separator: ",")
        let body = list == .litellm ? "{\(rows)}" : #"{"anthropic":{"models":{\#(rows)}}}"#
        return .new(Data(body.utf8), etag: tag)
    }
}

private actor RefreshHistory: HistoryService, UsageCounting {
    private(set) var priced: [Bool] = []
    private var ids = [firstModel]
    func addModel() { ids.append(secondModel) }

    func usage(_ q: UsageQuery, prices: PriceBook?, macs: [String: String], now: Date) async throws -> UsageReport {
        priced.append(prices != nil)
        #expect(q == UsageQuery(.days30, compare: false))
        let from = now.addingTimeInterval(-30 * 86400)
        var report = UsageReport(query: q, from: from, to: now, zone: "UTC", hourly: false,
                                 total: UsageFigures(), unpricedModels: ids)
        if prices != nil {
            report.unpricedUse = [UnpricedUse(model: firstModel, provider: .claude, kinds: [.cacheRead], from: from, to: now, tokens: 7)]
        }
        return report
    }
    func index(deadline: TimeInterval) async -> Int { 0 }
    func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }
    func runs(from: Date, limit: Int) async throws -> [RunRecord] { [] }
    func claim(run: String, outcome: String, text: String) async throws {}
    func week(ending: Date) async throws -> WeekReview { throw Failure(.failed, "No review") }
    func countUsage(deadline: TimeInterval) async -> Bool { false }
    func usagePage(after cursor: Int, book: String?, limit: Int, moved: Int?, totals: Int?) async throws -> UsagePage { throw Failure(.failed, "No page") }
    func usageCursor(of mac: String) async throws -> (book: String?, cursor: Int, totals: Int) { (nil, 0, 0) }
    func addUsage(_ page: UsagePage, from mac: String, now: Date) async throws {}
    func noteSession(_ id: String, account: String, entry: String?, at: Date) async throws {}
}

struct PriceRefreshWorkTests {
    private let start = Catalogue.seeded.adding(1).start
    private func day(_ n: Int) -> Date { start.addingTimeInterval(Double(n) * PriceLists.day) }

    @Test func unchangedListsStillConfirmAndPriceNewlyUsedModels() async throws {
        let history = RefreshHistory(), rig = try await Rig(history: history)
        defer { rig.done() }
        let router = Router(hub: rig.hub, ctx: rig.ctx, services: rig.services, web: RefreshFeeds())
        let store = rig.ctx.catalogue
        await router.checkPricesIfDue(now: start)
        #expect(await history.priced == [false])
        #expect(await store.value.model(secondModel) == nil)
        let file = rig.folder.appending(path: "catalogue-lists.json")
        let marker = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: marker], ofItemAtPath: file.path)

        await history.addModel()
        await router.checkPricesIfDue(now: day(1))
        #expect(await history.priced == [false, false])
        #expect(await store.auto.at == day(1))
        #expect(await store.auto.confirmed[firstModel] == Day(day(1)))
        let price = try #require(await store.value.price(model: secondModel, at: day(1)))
        #expect(price.from == Day(day(1)) && price.basis == .firstSeen && price.source == PriceList.litellm.address)
        #expect(price.rates.cacheRead == nil)
        #expect(await store.value.price(model: secondModel, at: start) == nil)
        #expect(try await store.history().count == 2)
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attrs[.modificationDate] as? Date == marker)
        #expect(attrs[.posixPermissions] as? Int == 0o600)

        let answer = await router.answer(Request(verb: "catalogue", args: ["action": "check"], caller: Caller(agent: "claude", pid: 1)), peer: Rig.agent)
        #expect(answer.error == nil)
        #expect(await history.priced == [false, false, false, true])
        #expect(await router.models.unpriced.first?.tokens == 7)
    }

    @Test(arguments: PriceList.allCases)
    func partialChangeSurvivesRestartBeforeFailureIsRecorded(offline: PriceList) async throws {
        let rig = try await Rig()
        defer { rig.done() }
        _ = try await PriceLists(folder: rig.folder, web: RefreshFeeds()).read(now: start)
        let partial = PriceLists(folder: rig.folder, web: RefreshFeeds(input: 3, offline: offline))
        await #expect(throws: Failure.self) { _ = try await partial.read(now: day(1)) }
        let next = PriceLists(folder: rig.folder, web: RefreshFeeds(input: 3))
        let result = try await next.read(now: day(2)), key = PriceReading.key(.claude, firstModel)
        #expect(result.litellm[key]?.changed == Day(day(offline == .litellm ? 2 : 1)))
        #expect(result.modelsDev[key]?.changed == Day(day(offline == .modelsDev ? 2 : 1)))
        #expect(result.litellm[key]?.rates == TokenRates(3, 8))
        #expect(result.modelsDev[key]?.rates == TokenRates(3, 8))
    }

    @Test func unchangedReadRequiresCacheAndPersistsRetryChanges() async throws {
        let rig = try await Rig()
        defer { rig.done() }
        let cold = PriceLists(folder: rig.folder, web: RefreshFeeds(only304: true))
        await #expect(throws: Failure.self) { _ = try await cold.read(now: start) }
        let initial = PriceLists(folder: rig.folder, web: RefreshFeeds())
        _ = try await initial.read(now: start)
        #expect(try await initial.failed(Failure(.failed, "Offline"), now: start))
        let retry = PriceLists(folder: rig.folder, web: RefreshFeeds(only304: true))
        #expect(await retry.trouble()?.next == start.addingTimeInterval(3600))
        let file = rig.folder.appending(path: "catalogue-lists.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        _ = try await retry.read(now: day(1))
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        let unknown = ["claude-missing-1"]
        try await retry.worked(unknown: unknown, now: day(1))
        let restarted = PriceLists(folder: rig.folder, web: RefreshFeeds(only304: true))
        #expect(await restarted.trouble() == nil)
        #expect(await !restarted.due(now: day(1).addingTimeInterval(3600), last: day(1), mine: true, unknown: unknown))
        #expect(await restarted.due(now: day(1).addingTimeInterval(PriceLists.again), last: day(1), mine: true, unknown: unknown))
    }
}
