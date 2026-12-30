import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct ColdChatsTests {
    private struct Prices: PriceBook, RateBook {
        let now: Date
        let sizeSteps = [20_000], version = "1", rateMark = "1"
        func changes(from: Date, to: Date) -> [Date] { [] }
        func rateChanges(from: Date, to: Date) -> [Date] { [] }
        func offer(_ provider: Provider, plan: String?, at: Date) -> UseRate? { nil }
        func rate(_ speed: UseRate.Speed, model: String, provider: Provider, plan: String?, at: Date) -> UseRate? {
            guard plan == "p", at == now, model == "m" else { return nil }
            return UseRate(provider, model, included: 3, credits: nil, source: "s", checked: Day(now))
        }
        func price(_ kind: TokenKind, model: String, provider: Provider, at: Date, inputTokens: Int) -> Double? {
            guard model == "m", at == now, kind == (provider == .claude ? .cacheWrite1h : .newInput) else { return nil }
            return inputTokens > 20_000 ? 2_000_000 : 1_000_000
        }
    }
    private let f: Fixture
    private var db: Database { f.context.db }
    init() async throws {
        f = try Fixture(); try await f.engine.prepare()
        try await db.run("INSERT INTO usage_name(id,text) VALUES(101,'claude'),(102,'m'),(103,'a'),(104,'b'),(105,'old'),(106,'mac'),(107,'x'),(108,'codex')")
    }
    private func ask(_ provider: Provider = .claude, _ account: String = "a") -> PaceAsk {
        PaceAsk(account: account, aliases: [.init(mac: "mac", id: "old", account: "a")], provider: provider, plan: "p", windows: [], readAt: nil, agentsWorking: nil)
    }
    private func request(_ run: Int64, _ age: Int, chat: Int64? = nil, provider: Int64 = 101, account: Int64 = 103, model: Int64 = 102,
                         fast: Int64 = 0, input: Int64 = 20_000, read: Int64 = 0, short: Int64 = 0, hour: Int64 = 0, output: Int64 = 0) async throws {
        try await db.run("INSERT INTO usage_request VALUES(NULL,?,?,?,0,?,?,?,106,?,0,?,?,?,?,?,0)",
                         [.real(f.date.timeIntervalSince1970 - Double(age)), .int(provider), .int(model), .int(chat ?? run), .int(run), .int(account),
                          .int(fast), .int(input), .int(read), .int(short), .int(hour), .int(output)])
    }
    private func facts(_ q: PaceAsk) async throws -> ColdFacts {
        let answer = try await f.engine.coldChats([q], prices: Prices(now: f.date), now: f.date)
        return try #require(answer[q.account])
    }

    @Test func lastWriteAndLastRequest() async throws {
        try await request(1, 3700, model: 107, hour: 10)
        try await request(1, 3601, fast: 1, input: 1000, read: 18_000, output: 1001)
        try await request(2, 500, hour: 10)
        try await request(2, 301, account: 105, input: 19_990, short: 4, hour: 3, output: 3)
        try await request(3, 86_401, hour: 1)
        try await request(3, 3500)
        try await request(4, 300, short: 1)
        try await request(5, 290, model: 107, short: 2, hour: 2)
        let r = try await facts(ask())
        #expect(r.cold == 2 && r.warm == 3 && r.tokens == 40_001)
        #expect(r.work == 140_006)
        #expect(r.coldAt == [f.date, f.date.addingTimeInterval(10), f.date.addingTimeInterval(100)])
    }

    @Test func mainChatsOfThisAccountAndDayOnly() async throws {
        try await request(1, 1801, provider: 108, fast: 1)
        try await request(1, 1, provider: 108, account: 104)
        try await request(2, 1800, provider: 108, account: 105)
        try await request(3, 2000, chat: 1, provider: 108)
        try await request(4, 1, provider: 108, account: 0)
        try await request(5, 86_401, provider: 108)
        try await request(6, -1, provider: 108)
        try await request(7, 2000, provider: 108)
        try await request(7, 1, provider: 108, input: 19_999)
        try await request(8, 1, chat: 9, hour: 1)
        let answer = try await f.engine.coldChats([ask(.codex), ask(.claude, "b"), ask(.antigravity, "c")], prices: Prices(now: f.date), now: f.date)
        #expect(answer["a"] == ColdFacts(cold: 1, warm: 1, tokens: 20_000, work: 60_000, coldAt: [f.date]))
        #expect(answer["b"] == ColdFacts(cold: 0, warm: 0, tokens: 0, work: 0, coldAt: []))
        #expect(answer["c"] == nil)
        #expect(try await facts(ask()).warm == 0)
    }

    @Test func unknownWorkKeepsCounts() async throws {
        try await request(1, 4000, model: 107, hour: 1)
        try await request(2, 3700, hour: 1)
        let r = try await facts(ask())
        #expect(r.cold == 2 && r.tokens == 40_002 && r.work == nil)
        try await request(3, 2000, provider: 108, fast: 1)
        var q = ask(.codex); q.plan = nil
        let other = try await facts(q)
        #expect(other.cold == 1 && other.tokens == 20_000 && other.work == nil)
    }

    @Test func soonestTwenty() async throws {
        for i in 1...23 { try await request(Int64(i), i, provider: 108) }
        let r = try await facts(ask(.codex))
        #expect(r.warm == 23 && r.cold == 0 && r.work == 0)
        #expect(r.coldAt == (1777...1796).map { f.date.addingTimeInterval(Double($0)) })
    }
}
