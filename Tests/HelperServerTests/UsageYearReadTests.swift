import Foundation
import Testing
@testable import HelperServer
import HelperCore

private final class FakeYears: HistoryService, UsageCounting, UsageYears, @unchecked Sendable {
    private let lock = NSLock(); private var _asked: UsageQuery?, _first: Date? = Date(timeIntervalSinceNow: -90 * 86_400); var asked: UsageQuery? { lock.withLock { _asked } }
    func usageYear(_ q: UsageQuery, prices: PriceBook?, macs: [String: String], now: Date) async throws -> UsageYear {
        lock.withLock { _asked = q }
        return UsageYear(from: q.from!, to: q.to!, zone: q.zone ?? "UTC", first: _first, days: [.init(n: 300, tokens: 4_000_000, chats: 3, usd: 12, model: 0), .init(n: 301, tokens: 2_000_000, chats: 1, usd: 4, model: 0)], models: ["claude-opus-5-6"], distinctChats: 3, now: now) { $0 != 330 }
    }
    func countUsage(deadline: TimeInterval) async -> Bool { false }
    func usage(_ q: UsageQuery, prices: PriceBook?, macs: [String: String], now: Date) async throws -> UsageReport { throw Failure(.failed, "not asked") }
    func usagePage(after: Int, book: String?, limit: Int) async throws -> UsagePage { throw Failure(.failed, "not asked") }
    func usagePage(after: Int, book: String?, limit: Int, moved: Int?, totals: Int?) async throws -> UsagePage { throw Failure(.failed, "not asked") }
    func usageMoved(of mac: String, book: String?) async throws -> Int { 0 }
    func settleUsage(from mac: String, now: Date) async throws {}
    func usageCursor(of mac: String) async throws -> (book: String?, cursor: Int, totals: Int) { (nil, 0, 0) }
    func addUsage(_ page: UsagePage, from mac: String, now: Date) async throws {}
    func noteSession(_ id: String, account: String, entry: String?, at: Date) async throws {}
    func index(deadline: TimeInterval) async -> Int { 0 }; func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }; func runs(from: Date, limit: Int) async throws -> [RunRecord] { [] }
    func claim(run: String, outcome: String, text: String) async throws {}; func verdict(run: String, _ v: String, relayedBy: String?) async throws {}
    func week(ending: Date) async throws -> WeekReview { WeekReview(from: ending, to: ending, runs: 0, ownerPrompts: 0, tokensOut: 0, byModel: [:], byProject: [:], verdicts: [:], notes: []) }
}

struct UsageYearReadTests {
    @Test func theQuestionAndItsAnswer() async throws {
        let h = FakeYears(), r = try await Rig(history: h); defer { r.done() }
        let a = await r.ask("usage-year", ["zone": "Europe/London", "provider": "claude", "mac": "me"])
        let y = try Wire.decode(UsageYear.self, from: #require(a.data))
        #expect(a.outcome == .partial && y.active == 2 && y.longest == .init(300, 301) && y.gaps.contains { $0.why == .unknown } && y.gaps.contains { $0.why == .none })
        #expect(h.asked?.provider == .claude && h.asked?.mac == "pro" && h.asked?.zone == "Europe/London" && h.asked?.range == .custom && h.asked?.by == .day)
        #expect(a.text.contains("6M tokens in 3 chats on 2 days") && a.text.contains("Longest run: 2 days") && a.text.contains("1 day without a figure has not been read in full") && !a.text.contains("Current run") && !a.text.contains("0 days"), "\(a.text)")
        let year = Calendar.current.component(.year, from: Date())
        _ = await r.ask("usage-year", ["year": .number(Double(year - 1)), "zone": "UTC"]); #expect(try h.asked?.from == Date("\(year - 1)-01-01T00:00:00Z", strategy: .iso8601) && h.asked?.to == Date("\(year)-01-01T00:00:00Z", strategy: .iso8601))
        for bad: [String: JSONValue] in [["year": 1.5], ["weeks": 0], ["weeks": 4, "year": .number(Double(year))], ["year": .number(Double(year + 1))], ["zone": "Nowhere/None"], ["provider": "other"]] { #expect(await r.ask("usage-year", bad).error?.code == .usage, "\(bad)") }
    }
}
