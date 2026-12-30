import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct PaceReadsTests {
    private struct Prices: PriceBook, RateBook {
        var rateMark = "a", multiplier = 2.0, gain: Double? = 1.5, start: Date?, end: Date?
        func rate(_ speed: UseRate.Speed, model: String, provider: Provider, plan: String?, at: Date) -> UseRate? {
            guard speed == .fast, model == "m" else { return nil }
            let inc = plan == "credits" ? 0 : plan == "team" ? 1 : multiplier
            return .init(provider, model, speed, gain: gain, included: inc, credits: nil, source: "test", checked: Day(at))
        }
        func offer(_ provider: Provider, plan: String?, at: Date) -> UseRate? {
            guard let start, let end, (start..<end).contains(at) else { return nil }
            return .init(provider, nil, .any, included: 0.5, credits: nil, from: start, until: end, source: "test", checked: Day(at))
        }
        func rateChanges(from: Date, to: Date) -> [Date] { [start,end].compactMap { $0 }.filter { from < $0 && $0 < to } }
        let sizeSteps: [Int] = [], version = "1"
        func changes(from: Date, to: Date) -> [Date] { [] }
        func price(_ kind: TokenKind, model: String, provider: Provider, at: Date, inputTokens: Int) -> Double? { model == "m" || model == "c" ? 1_000_000 : nil }
    }
    private let f: Fixture
    private var db: Database { f.context.db }
    init() async throws {
        f = try Fixture(); try await f.engine.prepare()
        try await db.run("INSERT INTO usage_name(id,text) VALUES(101,'claude'),(102,'m'),(103,'a'),(104,'b'),(105,'old'),(106,'mac'),(107,'x'),(108,'codex'),(109,'c'),(110,'d')")
    }
    private func date(_ minutes: Double) -> Date { f.date.addingTimeInterval(-minutes * 60) }
    private func sample(_ minutes: Double, _ value: Double?, _ id: String = "a") async throws {
        try await db.record("usage/\(id)/w", value, at: date(minutes))
    }
    private func request(_ minutes: Double, _ count: Int, account: Int = 103, model: Int = 102, provider: Int = 101, fast: Bool = false) async throws {
        try await db.run("INSERT INTO usage_request VALUES(NULL,?,?,?,0,0,0,?,106,?,0,?,0,0,0,0,0)",
                         [.real(date(minutes).timeIntervalSince1970), .int(Int64(provider)), .int(Int64(model)), .int(Int64(account)), .int(fast ? 1 : 0), .int(Int64(count))])
    }
    private func ask(_ account: String = "a") -> PaceAsk {
        let w = LimitWindow(id: "w", title: "w", usedPercent: 30, resetsAt: date(-120), durationSeconds: 18000)
        return PaceAsk(account: account, aliases: [.init(mac: "mac", id: "old", account: "a")], provider: .claude, plan: nil, windows: [w], readAt: date(8), agentsWorking: nil)
    }
    private func sized() -> PaceAsk {
        var q = ask(); q.sizes = [.init(windowID: "w", work: 10, low: 8, high: 20)]
        return q
    }
    private func facts(_ q: PaceAsk? = nil, prices: Prices = Prices(), now: Date? = nil) async throws -> PaceFacts {
        let answer = try await f.engine.paceFacts([q ?? ask()], prices: prices, now: now ?? f.date)
        return try #require(answer["a"]?.first)
    }
    private func learn(_ weights: [Int] = [50,50,50], model: Int = 102, fast: Bool = false) async throws {
        try await sample(300, 0)
        for (i, weight) in weights.enumerated() {
            let end = 300 - Double(i + 1) * 30
            try await request(end + 10, weight, model: model, fast: fast); try await sample(end, Double(i + 1) * 5)
        }
    }

    @Test func wholePointsAliasesAndMinutes() async throws {
        try await learn()
        try await request(51, 40); try await request(21, 50); try await request(10, 30); try await request(2, 10, account: 105)
        try await request(1, 999, account: 104); try await request(1, 999, account: 0); try await request(1, 999, provider: 108)
        try await sample(99, 15); try await sample(90, nil); try await sample(70, 16, "old"); try await sample(69.99, 16)
        try await sample(7, 17)
        let r = try await facts(), tokens = try #require(r.tokens)
        #expect(r.readings.map(\.value) == [nil, 16])
        #expect(tokens.sinceReading == 1 && tokens.last5 == 12 && tokens.last15 == 16 && tokens.last30 == 18 && tokens.last60 == 13)
        #expect(tokens.beganAt == date(21) && tokens.lastAt == date(2))
        let again = try await facts()
        #expect(again == r)
        #expect(try await db.run("SELECT a FROM limit_work").count == 3)
        var q = ask(); q.plan = "p"
        #expect(try await facts(q).noTokens == .notLearned)
    }

    @Test func decimalsAndLateRequests() async throws {
        for i in 0...5 {
            let at = 155 - Double(i) * 30
            try await sample(at, 0.2 + Double(i), "old")
            if i > 0 && i < 5 { try await request(at + 10, 10, account: 105) }
        }
        #expect(try await facts().noTokens == .notLearned)
        try await request(15, 10); try await request(1, 20)
        let result = try await f.engine.paceFacts([ask()], prices: Prices(), now: date(-5))
        #expect(result["a"]?.first?.tokens?.sinceReading == 2)
        #expect(try await db.run("SELECT a FROM limit_work").count == 5)
    }

    @Test(arguments: [1, 2]) func unseenRises(_ missing: Int) async throws {
        try await sample(300, 0)
        for i in 0..<3 {
            let a = 300 - Double(i) * 60
            try await sample(a - 30, Double(i * 5 + missing))
            try await request(a - 35, (5 - missing) * 10)
            try await sample(a - 60, Double(i + 1) * 5)
        }
        try await request(1, 20)
        let r = try await facts()
        if missing == 1 { #expect(r.tokens?.sinceReading == 2) }
        else { #expect(r.tokens == nil && r.noTokens == .unseenWork) }
    }

    @Test func unpriced() async throws {
        try await learn(model: 107); try await request(285, 30)
        #expect(try await facts().noTokens == .notLearned)
        #expect(try await db.run("SELECT a FROM limit_work WHERE weight IS NULL").count == 3)
    }
    @Test func allowanceChanged() async throws {
        try await learn([50,50,50,100,100,100]); try await request(1, 20)
        let r = try await facts()
        #expect(r.tokens?.sinceReading == 1 && r.sizeMoved == 2)
    }
    /// Work elsewhere for an hour makes three stretches look cheap. The size of the limit stays what it was.
    @Test func workElsewhereDoesNotMakeTheLimitSmaller() async throws {
        try await learn([50,50,50,50,50,20,20,20]); try await request(1, 20)
        let r = try await facts()
        #expect(r.size == 10 && r.sizeMoved == 0.4)
        #expect(r.tokens == nil && r.noTokens == .unseenWork)           // and while most of it is elsewhere, the pace comes from the readings
        let later = try await facts(now: f.date.addingTimeInterval(7200))
        #expect(later.size == 10 && later.noTokens != .unseenWork)
    }
    @Test func workBesideOursIsInThePace() async throws {
        try await learn(); try await sample(80, 20); try await request(50, 30); try await sample(20, 25); try await request(4, 10)
        let r = try await facts()                                       // 5 points, of which ours explain 3, less one for whole numbers
        #expect(r.beside.map { abs($0 - 4.0 / 3) < 1e-9 } == true)
        #expect(r.tokens.map { abs($0.last5 - 12 * 4.0 / 3) < 1e-9 } == true)
    }
    /// The count stood still for an hour with files waiting: no pace from tokens, nothing learned from that hour, and all of it once it is read.
    @Test func countBehindIsNotIdle() async throws {
        try await learn([50,50,50,50]); try await request(1, 20)
        func cover(_ left: Int, _ to: Double) async throws {
            var m = UsageCoverage.Mac(id: "me", title: "m"); m.filesLeft = left; m.to = date(to)
            try await db.set("usage_coverage", String(decoding: Wire.encoder().encode(m), as: UTF8.self))
        }
        try await cover(9, 200)
        var q = ask(); q.agentsWorking = 0
        let r = try await facts(q), p = PaceMath.work(r, now: f.date)
        #expect(r.tokens == nil && r.noTokens == .countBehind && p.code != .idle && p.source != .tokens)
        #expect(try await db.run("SELECT a FROM limit_work").count == 3)
        try await cover(9, 5)
        #expect(try await facts(q).tokens?.sinceReading == 2)
        #expect(try await db.run("SELECT a FROM limit_work").count == 4)
    }
    /// The week counts both models, the week of one model only its own.
    @Test func aLimitForOneModelCountsOnlyThatModel() async throws {
        for (i, end) in [270.0, 240, 210].enumerated() {
            try await request(end + 10, 90); try await request(end + 10, 10, model: 109)
            for id in ["week", "week-c"] { try await db.record("usage/a/\(id)", Double(i) * 5, at: date(end + 30)); try await db.record("usage/a/\(id)", Double(i + 1) * 5, at: date(end)) }
        }
        try await request(2, 60); try await request(2, 2, model: 109)
        var q = ask(); q.windows = ["week", "week-c"].map { .init(id: $0, title: $0, usedPercent: 15, resetsAt: date(-120), durationSeconds: 604800) }
        let r = try #require(try await f.engine.paceFacts([q], prices: Prices(), now: f.date)["a"])
        #expect(r.map(\.size) == [20, 2] && r.map(\.tokens?.sinceReading) == [3.1, 1])
    }
    /// Fast that is paid apart takes nothing from the plan, and still has to be seen: it costs money.
    @Test func fastPaidApartIsSeen() async throws {
        try await learn()
        var q = ask(); q.plan = "credits"; try await request(2, 50, fast: true)
        q.sizes = [.init(windowID: "w", work: 10, low: 8, high: 20)]
        let s = try #require(try await facts(q).speed)
        #expect(s.fast == 0 && s.ordinary == 0 && s.fastAsOrdinary > 0 && s.rate?.included == 0)
    }
    @Test func stopped() async throws {
        try await learn(); try await request(40, 10)
        var q = ask(); q.agentsWorking = 1
        let r = try await facts(q)
        #expect(r.tokens == nil && r.noTokens == .noTokens)
        try await request(1, 1, account: 104)
        #expect(try await facts(q).tokens?.lastAt == date(40))
    }
    /// Seen on real readings: chats stopped being counted while the provider's figure went on up. That is not "nothing working".
    @Test func aRiseWithoutOurRequestsIsNotIdle() async throws {
        try await learn(); try await sample(80, 20); try await sample(50, 22); try await sample(20, 24)
        let r = try await facts()
        #expect(r.tokens == nil && r.noTokens == .unseenWork)
        let p = PaceMath.work(r, now: f.date)
        #expect(p.code != .idle && p.source == .readings && p.pace.map { abs($0 - 4) < 1e-9 } == true)
    }
    /// Whole stretches that nobody here worked count too, not only parts of those we know.
    @Test func stretchesOfOthersCountAsUnseen() async throws {
        try await learn(); for i in 0..<3 { try await sample(180 - Double(i) * 30, Double(20 + i * 5)) }
        #expect(try await facts().noTokens == .unseenWork)
    }
    @Test func usual() async throws {
        try await sample(2 * 1440, 50); try await sample(60, 2); try await sample(8, 12)
        #expect(try await facts().usual == nil)
        try await sample(3 * 1440, 26)
        #expect(try await facts().usual == 0.5)
    }
    @Test func windowStartOnlyClipsSinceReading() async throws {
        try await learn(); try await request(4, 20); try await request(1, 10)
        var q = ask(), other = q.windows[0]
        other.id = "other"; q.windows[0].resetsAt = date(-298); q.windows.insert(other, at: 0)
        let answer = try await f.engine.paceFacts([q], prices: Prices(), now: f.date)
        #expect(answer["a"]?.map(\.windowID) == ["other","w"])
        let tokens = try #require(answer["a"]?.last?.tokens)
        #expect(tokens.sinceReading == 1 && tokens.last5 == 36)
    }
    @Test func resetGapAndFullLimit() async throws {
        try await sample(600, 30); try await sample(590, 34)
        try await sample(580, 2); try await sample(390, 97)
        try await request(385, 30); try await sample(380, 100)
        try await sample(370, 100)
        _ = try await facts()
        let rows = try await db.run("SELECT a,b,points,weight FROM limit_work")
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row["a"]?.double == date(390).timeIntervalSince1970 && row["b"]?.double == date(380).timeIntervalSince1970)
        #expect(row["points"]?.double == 3 && row["weight"]?.double == 30)
    }
    @Test func partialPriceAndReadingWithinMinute() async throws {
        try await learn()
        var q = ask(); q.windows[0].readAt = date(2.5)
        try await request(2.6, 10); try await request(2.4, 20)
        let r = try await facts(q)
        #expect(r.tokens?.sinceReading == 2 && r.tokens?.last5 == 36)
        try await request(2.3, 10, model: 107)
        let partial = try await facts(q)
        #expect(partial.tokens == nil && partial.noTokens == .noTokens)
    }
    @Test func fastLearningAndMark() async throws {
        try await db.run("CREATE TABLE limit_rate(a REAL)")
        try await learn(fast: true); try await request(1, 10, fast: true)
        let r = try await facts()
        #expect(r.size == 20 && r.tokens?.sinceReading == 1)
        #expect(try await db.run("SELECT name FROM sqlite_master WHERE name='limit_rate'").isEmpty)
        let revised = try await facts(prices: Prices(rateMark: "b", multiplier: 3))
        #expect(revised.size == 30 && revised.tokens?.sinceReading == 1)
        #expect(try await db.run("SELECT a FROM limit_work WHERE mark LIKE '%/b'").count == 3)
    }

    @Test(arguments: [107,109]) func missingWeight(_ model: Int) async throws {
        try await request(1, 90); try await request(1, 5, model: model, fast: true)
        let r = try await facts(sized())
        #expect(r.tokens?.sinceReading == 9 && r.speed?.ordinary == 18 && r.speed?.fast == 0)
        try await request(1, 5, model: model, fast: true)
        #expect(try await facts(sized()).tokens?.sinceReading == 9)
        try await request(1, 1, model: model, fast: true)
        let over = try await facts(sized())
        #expect(over.tokens == nil && over.noSpeed == .noPace)
    }

    @Test func missingOrdinaryMultiplier() async throws {
        try await request(1, 90); try await request(1, 10, model: 109)
        let r = try await facts(sized())
        #expect(r.speed?.ordinaryAsFast == 40 && r.speed?.rate?.model == "m")
        try await request(1, 1, model: 109)
        let over = try await facts(sized())
        #expect(over.tokens != nil && over.noSpeed == .noMultiplier)
    }

    @Test func planRates() async throws {
        try await learn(fast: true); try await request(1, 10, fast: true)
        var q = sized(); q.plan = "credits"
        let credits = try await facts(q)
        #expect(credits.tokens?.sinceReading == 0 && credits.speed?.fast == 0 && credits.speed?.rate?.included == 0)
        #expect(try await db.run("SELECT a FROM limit_work WHERE weight=0").count == 3)
        q.plan = "team"
        let team = try await facts(q)
        #expect(team.tokens?.sinceReading == 1 && team.speed?.fast == 2 && team.speed?.fastAsOrdinary == 2)
    }

    @Test func offer() async throws {
        try await sample(3 * 1440, 0); try await learn()
        let prices = Prices(start: date(2.5), end: date(-30))
        try await request(2.6, 10); try await request(2.5, 10)
        let before = try await facts(prices: prices, now: date(3))
        let during = try await facts(prices: prices)
        let after = try await facts(prices: prices, now: date(-30))
        #expect(before.size == 10 && during.size == 10 && after.size == 10)
        #expect(before.turnsBy == 0.5 && during.turnsAt == date(-30) && during.turnsBy == 2 && after.turnsAt == nil)
        #expect(during.tokens?.sinceReading == 1.5 && during.speed?.ordinary == 3)
        #expect(during.usual == 7.5 / 72)
    }

    @Test func usualAfterOffer() async throws {
        try await sample(3 * 1440, 0); try await sample(200, 10); try await sample(100, 15); try await sample(10, 25)
        let r = try await facts(prices: Prices(start: date(150), end: date(50)))
        #expect(r.usual == 30.0 / 72)
    }

    @Test func learningAcrossOffer() async throws {
        try await learn([50,100,50])
        let r = try await facts(prices: Prices(start: date(260), end: date(230)))
        #expect(r.size == 10)
        let rows = try await db.run("SELECT weight FROM limit_work")
        #expect(rows.compactMap { $0["weight"]?.double } == [50,50,50])
    }

    @Test func suppliedSizeAndMix() async throws {
        var q = sized(); q.provider = .codex
        try await request(1, 20, provider: 108); try await request(2, 30, provider: 108, fast: true)
        let r = try await facts(q), speed = try #require(r.speed)
        #expect(r.size == 10 && r.spread == (0.5...1.25) && r.tokens?.last30 == 16)
        #expect(speed.ordinary == 4 && speed.fast == 12 && speed.ordinaryAsFast == 8 && speed.fastAsOrdinary == 6)
        #expect(speed.gain == .init(middle: sqrt(1.5), low: 1, high: 1.5, isLearned: false))
        #expect(try await facts(q, prices: Prices(gain: nil)).noSpeed == .notLearned)
        q.sizes[0].high = .infinity
        #expect(try await facts(q).noTokens == .notLearned)
    }

    @Test func suppliedSizeStillChecksReadings() async throws {
        try await sample(80, 10); try await sample(40, 15)
        var q = sized(); q.agentsWorking = 1
        #expect(try await facts(q).noTokens == .noTokens)
        q.agentsWorking = 0
        #expect(try await facts(q).noTokens == .unseenWork)
        #expect(try await db.run("SELECT a FROM limit_work").count == 1)
    }

    private func chats() async throws {
        try await db.run("""
            WITH RECURSIVE runs(r) AS (SELECT 1 UNION ALL SELECT r+1 FROM runs WHERE r<16),
              steps(n) AS (SELECT 0 UNION ALL SELECT n+1 FROM steps WHERE n<10)
            INSERT INTO usage_request
            SELECT NULL,?-7200+n*45,101,102,0,r,r,103,106,r>8,n%2,
              CASE WHEN n=0 THEN 9999 WHEN r<=8 THEN 10 WHEN r%2=0 THEN 15 ELSE 13 END,0,0,0,0,0
            FROM runs CROSS JOIN steps
            """, [.real(f.date.timeIntervalSince1970)])
    }

    @Test func learnedGainAndExpiry() async throws {
        try await chats(); try await request(40, 10)
        let r = try await facts(sized()), gain = try #require(r.speed?.gain)
        #expect(r.speed?.ordinary == 1 && gain.isLearned && abs(gain.middle - 1.4) < 0.01)
        #expect(gain.low < gain.middle && gain.middle < gain.high)
        try await db.run("UPDATE usage_request SET new_input=10 WHERE fast=1")
        #expect(try await facts(sized(), now: date(-1)).speed?.gain == gain)
        try await request(-1439, 10)
        let fresh = try await facts(sized(), now: date(-1440))
        #expect(fresh.speed?.gain.middle == 1 && fresh.speed?.gain.isLearned == true)
    }

    @Test func insufficientGainIsKept() async throws {
        try await request(1, 10, fast: true)
        #expect(try await facts(sized()).speed?.gain.isLearned == false)
        try await chats()
        #expect(try await facts(sized(), now: date(-1)).speed?.gain.isLearned == false)
        #expect(try await db.run("SELECT at FROM speed_gain WHERE middle IS NULL").first?["at"]?.double == f.date.timeIntervalSince1970)
    }

    @Test func speed() async throws {
        try await db.run("""
            WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM c WHERE n<300000)
            INSERT INTO usage_request SELECT n,?-10*n,101,102,0,0,0,CASE n%4 WHEN 0 THEN 103 WHEN 1 THEN 104 WHEN 2 THEN 109 ELSE 110 END,106,0,0,1,0,0,0,0,0 FROM c
            """, [.real(f.date.timeIntervalSince1970)])
        var asks: [PaceAsk] = []
        for id in ["a","b","c","d"] {
            var q = ask(id)
            q.windows = ["w","x","y"].map { name in var w = q.windows[0]; w.id = name; return w }
            for w in q.windows {
                for i in 0...3 { try await db.record("usage/\(id)/\(w.id)", Double(i * 5), at: date(105 - Double(i * 30))) }
            }
            asks.append(q)
        }
        let start = ContinuousClock.now
        let result = try await f.engine.paceFacts(asks, prices: Prices(), now: f.date)
        let elapsed = start.duration(to: .now)
        print("pace_ms", Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
        #expect(result.values.flatMap { $0 }.compactMap(\.tokens).count == 12)
        #expect(elapsed < .milliseconds(500))
    }
}
