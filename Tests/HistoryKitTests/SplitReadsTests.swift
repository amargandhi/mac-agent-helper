import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct SplitReadsTests {
    private struct Prices: PriceBook {
        let sizeSteps: [Int] = [], version = "1"
        func changes(from: Date, to: Date) -> [Date] { [] }
        // A dollar a token, so a request's weight is its count.
        func price(_ kind: TokenKind, model: String, provider: Provider, at: Date, inputTokens: Int) -> Double? { model == "m" ? 1_000_000 : nil }
    }
    private let f: Fixture
    private var db: Database { f.context.db }
    init() async throws {
        f = try Fixture(); try await f.engine.prepare()
        try await db.run("INSERT INTO usage_name(id,text) VALUES(101,'claude'),(102,'m'),(103,'a'),(104,'b'),(106,'pro'),(107,'mini'),(108,'codex'),(109,'nameless')")
    }
    private func date(_ minutes: Double) -> Date { f.date.addingTimeInterval(minutes * 60) }
    private func sample(_ minutes: Double, _ value: Double?) async throws { try await db.record("usage/a/week", value, at: date(minutes)) }
    private func request(_ minutes: Double, _ count: Int, mac: Int = 106, account: Int = 103, model: Int = 102, provider: Int = 101) async throws {
        try await db.run("INSERT INTO usage_request VALUES(NULL,?,?,?,0,0,0,?,?,0,0,?,0,0,0,0,0)",
                         [.real(date(minutes).timeIntervalSince1970), .int(Int64(provider)), .int(Int64(model)), .int(Int64(account)), .int(Int64(mac)), .int(Int64(count))])
    }
    private func covered(to minutes: Double) async throws {
        try await db.set("usage_coverage", String(decoding: try Wire.encoder().encode(UsageCoverage.Mac(id: "x", title: "x", complete: true, to: date(minutes))), as: UTF8.self))
    }
    private func ask(macs: [String: String] = [:], sizes: [LimitSize] = [.init(windowID: "week", work: 10, low: 8, high: 20)]) -> SplitAsk {
        let w = LimitWindow(id: "week", title: "Week", usedPercent: 20, resetsAt: date(7 * 1440), durationSeconds: 7 * 86400)
        var pace = PaceAsk(account: "a", aliases: nil, provider: .claude, plan: nil, windows: [w], readAt: date(120), agentsWorking: nil); pace.sizes = sizes
        return SplitAsk(pace: pace, window: "week", from: date(0), to: date(120), step: 3600, macs: macs)
    }

    @Test func eachMacItsShareAndTheRest() async throws {
        try await covered(to: 120)
        try await sample(0, 10); try await sample(50, 20); try await sample(110, 24)
        // First hour: 10 points. pro 40, mini 20, an account not known 10, another account and another provider not counted.
        try await request(10, 40); try await request(20, 20, mac: 107); try await request(30, 10, account: 0)
        try await request(30, 999, account: 104); try await request(30, 999, provider: 108)
        // Second hour: 4 points and nobody worked on these Macs.
        let s = try await f.engine.usageSplit(ask(), prices: Prices(), now: date(121))
        #expect(s.parts.count == 2)
        let first = s.parts[0], second = s.parts[1]
        #expect(first.rose == 10 && first.macs == ["pro": 4, "mini": 2] && first.unassigned == 1 && first.other == 3 && first.why == nil)
        #expect(second.rose == 4 && second.macs == [:] && second.other == 4 && second.otherLow == 4)
        #expect(s.total.rose == 14 && s.total.other == 7 && s.total.why == nil && s.size == 10 && s.unread == nil)
    }

    @Test func aMacNotReadIsNotKnown() async throws {
        try await covered(to: 120)
        try await db.run("INSERT INTO usage_peer VALUES('mini','',0,?)", [.text(String(decoding: try Wire.encoder().encode(UsageCoverage.Mac(id: "mini", title: "Mini", complete: true, to: date(30))), as: UTF8.self))])
        try await sample(0, 10); try await sample(20, 12); try await sample(90, 20)
        try await request(10, 20)
        let s = try await f.engine.usageSplit(ask(macs: ["mini": "Mini"]), prices: Prices(), now: date(121))
        // Read up to minute 30: the first hour's first rise is known, the second rise is not.
        #expect(s.parts[0].why == nil && s.parts[0].other == 0)
        #expect(s.parts[1].why == .macsUnread && s.parts[1].other == nil && s.parts[1].otherHigh == 8)
        #expect(s.total.why == .macsUnread && s.unread == ["mini"] && s.titles?["mini"] == "Mini")
    }

    @Test func aMacWithChatsItCouldNotReadStillCounts() async throws {
        try await covered(to: 120)
        var mini = UsageCoverage.Mac(id: "mini", title: "Mini", complete: false, to: date(120), state: .live, filesLeft: 0, notRead: 3); mini.failed = 3
        try await db.run("INSERT INTO usage_peer VALUES('mini','',0,?)", [.text(String(decoding: try Wire.encoder().encode(mini), as: UTF8.self))])
        try await sample(0, 10); try await sample(50, 14)
        try await request(10, 20, mac: 107)
        let s = try await f.engine.usageSplit(ask(macs: ["mini": "Mini"]), prices: Prices(), now: date(121))
        #expect(s.parts[0].why == nil && s.parts[0].macs == ["mini": 2] && s.parts[0].other == 2)
        #expect(s.unread == nil && s.missed == ["mini"])
    }

    @Test func withoutTheSizeOnlyWhatNobodyTouchedIsSure() async throws {
        try await covered(to: 120)
        try await sample(0, 10); try await sample(30, 13); try await sample(70, 15)
        try await request(10, 20)
        let s = try await f.engine.usageSplit(ask(sizes: []), prices: Prices(), now: date(121))
        #expect(s.size == nil && s.parts[0].why == .notLearned && s.parts[0].otherLow == 0 && s.parts[0].otherHigh == 3)
        #expect(s.parts[1].why == .notLearned && s.parts[1].otherLow == 2)
    }

    @Test func nothingReadIsNotZero() async throws {
        try await covered(to: 120)
        let s = try await f.engine.usageSplit(ask(), prices: Prices(), now: date(121))
        #expect(s.parts.allSatisfy { $0.why == .noReading && $0.rose == nil } && s.total.why == .noReading)
    }
}
