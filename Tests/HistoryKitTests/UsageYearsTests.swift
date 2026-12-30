import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// The days of a year from a real database, against the bars of the page of tokens over the same dates.
struct UsageYearsTests {
    private static let zone = "Europe/London", now = at("2026-12-01T15:00:00Z")
    private static let prices = FakePrices(models: ["amber": [(at("2020-01-01T00:00:00Z"), [3, 0.3, 4, 6, 15])]], step: nil)
    private func query(_ year: Int? = nil, now: Date = now, _ change: (inout UsageQuery) -> Void = { _ in }) throws -> UsageQuery {
        let d = try UsageYear.dates(year: year, now: now, UsagePeriod.calendar(Self.zone)); var q = UsageQuery(.custom, from: d.from, to: d.to, by: .day, compare: false, zone: Self.zone); change(&q); return q
    }
    /// Asks both, and holds every day against its bar.
    @discardableResult private func same(_ m: UsageMac, _ q: UsageQuery, macs: [String: String] = [:], now: Date = now, _ note: Comment = "", _ place: SourceLocation = #_sourceLocation) async throws -> UsageYear {
        let r = try await m.report(q, prices: Self.prices, macs: macs, now: now), y = try await m.engine.usageYear(q, prices: Self.prices, macs: macs, now: now)
        #expect(y.length == r.bars.count, note, sourceLocation: place)
        for (n, b) in r.bars.enumerated() {
            let d = y.days.first { $0.n == n }, gap = y.gaps.first { $0.from <= n && n <= $0.to }
            #expect((d?.tokens ?? 0) == b.figures.tokens.total && y.start(of: n) == b.from, "\(note) day \(n)", sourceLocation: place)
            if let u = b.figures.cost.usd, let d { #expect(abs((d.usd ?? -1) - u) < 0.0001 && (d.isFloor == true) == b.figures.cost.isFloor, "\(note) day \(n)", sourceLocation: place) }
            #expect((d == nil) != (gap == nil), "\(note) day \(n)", sourceLocation: place)
            if gap?.why == UsageYear.Empty.none { #expect(b.counted, "\(note) day \(n)", sourceLocation: place) }
        }
        #expect(Int(y.tokens.total ?? 0) == r.total.tokens.total, note, sourceLocation: place)
        return y
    }

    @Test func dailyPricesStayPreciseAndCarryKnownGaps() async throws {
        let m = try await UsageMac()
        try m.write([reply("1", "2026-05-01T10:00:00Z", new: 1, out: 0), reply("2", "2026-05-02T10:00:00Z", new: 1, out: 0)])
        try await m.count()
        let y = try await same(m, query())
        #expect(abs((y.cost.total ?? -1) - 0.000006) < 1e-12 && y.days.allSatisfy { $0.level(.cost) == 4 })
        var cover = UsageCoverage.Mac(id: "one", title: "One", complete: true, to: Self.now)
        cover.failed = 1; cover.notRead = 1
        try await m.context.db.set("usage_coverage", String(decoding: Wire.encoder().encode(cover), as: UTF8.self))
        let partial = try await same(m, query())
        #expect(partial.cost.isFloor == true && partial.days.allSatisfy { $0.isFloor == true })
    }

    @Test func aSquareIsTheDayOnThePageOfTokens() async throws {
        let m = try await UsageMac()
        // Around both changes of the clocks, at midnight on each side, and with cached tokens.
        try m.write([reply("1", "2026-03-28T23:59:59Z", read: 900, w5: 40), reply("2", "2026-03-29T00:00:00Z", new: 7), reply("3", "2026-03-29T22:59:59Z", w1: 33), reply("4", "2026-03-29T23:00:00Z", new: 21),
                     reply("5", "2026-10-24T22:59:00Z"), reply("6", "2026-10-24T23:00:00Z", out: 90), reply("7", "2026-10-25T23:59:00Z", read: 4_000), reply("8", "2026-10-26T00:00:00Z"),
                     reply("9", "2025-12-02T00:00:00Z"), reply("10", "2025-12-01T23:59:00Z", new: 70), reply("11", "2026-12-01T14:59:00Z", model: "unlisted")])
        try m.write([reply("12", "2026-10-25T10:00:00Z", new: 1, session: "s2", model: "umber"), reply("13", "2026-12-01T09:00:00Z", session: "s2")], "b.jsonl")
        try await m.count()
        let y = try await same(m, query())
        #expect(y.length == 365 && y.active == 8 && y.distinctChats == 2)
        let clocks = y.days.first { y.start(of: $0.n) == at("2026-10-24T23:00:00Z") }
        #expect(clocks?.chats == 2 && clocks?.model.map { y.models[$0] } == "amber")
        #expect(y.first == at("2025-12-01T23:59:00Z") && !y.gaps.contains { $0.why == .before }, "the first record is the day before these twelve months")
        // Every way to ask, and the same again from memory.
        let ways: [(inout UsageQuery) -> Void] = [{ _ in }, { $0.provider = .claude }, { $0.provider = .codex }, { $0.model = "umber" }, { $0.mac = "one" }, { $0.project = "/work/Park" }, { $0.account = "" }, { $0.chat = "s2" }]
        for (i, w) in ways.enumerated() { for _ in 0..<2 { try await same(m, query(nil, w), "way \(i)") } }
        for year in [2025, 2026] { try await same(m, query(year), "\(year)") }
    }
    @Test func onlyWhatChangedIsAddedUpAgain() async throws {
        let m = try await UsageMac()
        try m.write((1...28).map { reply("\($0)", "2026-02-\(String(format: "%02d", $0))T10:00:00Z", new: $0) }); try await m.count()
        var y = try await same(m, query()); #expect(y.summed == 365)
        y = try await same(m, query()); #expect(y.summed == 1, "only today")
        // An hour goes on: the hours pass, and the same answer stands.
        y = try await same(m, query(now: Self.now + 1800), now: Self.now + 1800); #expect(y.summed == 1)
        // One old day grows.
        try m.write([reply("40", "2026-02-10T11:00:00Z", new: 500, session: "s9")], "late.jsonl"); try await m.count()
        y = try await same(m, query()); #expect(y.summed <= 3 && y.days.first { y.start(of: $0.n) == at("2026-02-10T00:00:00Z") }?.chats == 2, "\(y.summed)")
        y = try await same(m, query()); #expect(y.summed == 1)
        // Another way to ask is kept beside it, and does not push it out.
        y = try await same(m, query { $0.provider = .claude }); #expect(y.summed == 365); y = try await same(m, query()); #expect(y.summed == 1)
        // The next day the twelve months are another stretch.
        y = try await same(m, query(now: Self.now + 86_400), now: Self.now + 86_400); #expect(y.length == 365)
    }
    @Test func firstUseInTheMiddleOfTheYear() async throws {
        let m = try await UsageMac(); var y = try await same(m, query()); #expect(y.days.isEmpty && y.first == nil && y.gaps.map(\.why) == [.before])
        try m.write([reply("1", "2026-07-15T10:00:00Z"), reply("2", "2026-07-17T10:00:00Z")]); try await m.count()
        y = try await same(m, query(now: at("2026-07-20T09:00:00Z")), now: at("2026-07-20T09:00:00Z"))
        #expect(y.first == at("2026-07-15T10:00:00Z") && y.gaps.first?.why == .before && y.gaps.first.map { y.start(of: $0.to + 1) } == at("2026-07-14T23:00:00Z") && y.years == [2026])
    }
    @Test func aNewMacBringsOlderDays() async throws {
        let one = try await UsageMac("one"), two = try await UsageMac("two")
        try one.write([reply("1", "2026-09-10T10:00:00Z", session: "a")]); try await one.count()
        try two.write([reply("2", "2026-03-10T10:00:00Z", new: 300, session: "b"), reply("3", "2026-09-10T12:00:00Z", new: 5, session: "c")]); try await two.count()
        var y = try await same(one, query()); #expect(y.active == 1 && y.first == at("2026-09-10T10:00:00Z"))
        y = try await same(one, query(), macs: ["two": "Two"], "asked, not answered yet"); #expect(!y.gaps.contains { $0.why == .none }, "what the other Mac did is not known")
        try await two.send(to: one)
        y = try await same(one, query(), macs: ["two": "Two"], "after the first pages")
        #expect(y.active == 2 && y.first == at("2026-03-10T10:00:00Z") && y.days.last?.chats == 2 && y.distinctChats == 3)
        for mac in ["one", "two"] { y = try await same(one, query { $0.mac = mac }, macs: ["two": "Two"], "\(mac)"); #expect(y.distinctChats == (mac == "one" ? 1 : 2)) }
    }
    @Test func whatAChatSaidAtItsEndBelongsToThatDay() async throws {
        let m = try await UsageMac()
        func end(_ out: Int, _ chat: String, _ start: String) -> String { #"{"type":"cost-state","sessionId":"\#(chat)","startTime":\#(Int(at(start).timeIntervalSince1970 * 1000)),"modelUsage":{"amber":{"inputTokens":900,"outputTokens":\#(out),"costUSD":1.25}}}"# }
        // The total at the end of a chat is more than its lines hold. The rest belongs to the day it ended.
        try m.write([reply("1", "2026-05-04T10:00:00Z", new: 100), reply("2", "2026-05-06T10:00:00Z"), end(50, "s1", "2026-05-04T09:59:00Z")])
        try m.write([reply("3", "2026-05-05T10:00:00Z", session: "s2")], "b.jsonl"); try await m.count()
        var y = try await same(m, query()); let last = y.days.first { y.start(of: $0.n) == at("2026-05-05T23:00:00Z") }
        #expect((last?.tokens ?? 0) > 700, "the rest is in there"); #expect(y.active == 3)
        let again = try await same(m, query()); #expect(again.days == y.days && again.summed == 1)
        // A day is added up again when only the end of its chat is new.
        try m.write([reply("3", "2026-05-05T10:00:00Z", session: "s2"), end(80, "s2", "2026-05-05T09:00:00Z")], "b.jsonl"); try await m.count()
        y = try await same(m, query()); #expect(y.summed < 5 && (y.days.first { y.start(of: $0.n) == at("2026-05-04T23:00:00Z") }?.tokens ?? 0) > 700, "\(y.summed)")
        for w in ["s1", "s2"] { try await same(m, query { $0.chat = w }) }
        try await same(m, query { $0.model = "amber" })
        // A chat that began before the twelve months is left out in both, wherever a part of them is added up again.
        try await same(m, query(now: at("2027-05-04T12:00:00Z")), now: at("2027-05-04T12:00:00Z"))
    }
    /// What it costs on a database about as large as the owner's. The times are for the report and are not held to a number that a busy Mac could miss.
    @Test func manyChats() async throws {
        let m = try await UsageMac(), day = 86_400.0, start = Self.now.timeIntervalSince1970 - 360 * day
        for f in 0..<40 {
            try m.write((0..<1500).map { i in let k = f * 1500 + i; return reply("\(k)", Date(timeIntervalSince1970: start + Double(k) / 60_000 * 359 * day).ISO8601Format(), new: k % 90 + 1, read: k * 3 % 5000, session: "s\(k / 5)") }, "f\(f).jsonl")
        }
        try await m.count(); let clock = ContinuousClock(), q = try query()
        var y = try await m.engine.usageYear(q, prices: Self.prices, macs: [:], now: Self.now); #expect(y.distinctChats == 12_000)
        var times: [Duration] = []
        for _ in 0..<5 { times.append(try await clock.measure { y = try await m.engine.usageYear(q, prices: Self.prices, macs: [:], now: Self.now) }); #expect(y.summed == 1) }
        let first = try await clock.measure { _ = try await m.engine.usageYear(query { $0.provider = .claude }, prices: Self.prices, macs: [:], now: Self.now) }
        print("ACTIVITY year of 60,000 requests in 12,000 chats: first \(first), again \(times.sorted()[2]), answer \(try Wire.encoder().encode(y).count) bytes")
        try await same(m, q)
    }
}
