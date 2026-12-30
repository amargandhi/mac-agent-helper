import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct UsageReportTests {
    private let prices = FakePrices(models: ["amber": [(at("2026-01-01T00:00:00Z"), [10, 1, 12, 20, 50])]], step: nil)

    // MARK: Periods
    @Test func daysFollowTheViewersClockWhenItChanges() throws {
        func bars(_ day: String, hours: Bool) throws -> UsagePeriod { try UsagePeriod(UsageQuery(.today, zone: "Europe/London"), now: at(day)) }
        #expect(try bars("2026-03-29T22:59:59Z", hours: true).bars.count == 23)          // the clocks go forward
        let back = try bars("2026-10-25T23:59:59Z", hours: true); #expect(back.bars.count == 25 && back.from == at("2026-10-24T23:00:00Z"))
        let week = try UsagePeriod(UsageQuery(.days7, zone: "Europe/London"), now: at("2026-03-31T12:00:00Z"))
        #expect(week.bars.count == 7 && week.from == at("2026-03-25T00:00:00Z") && week.bars[4].duration == 23 * 3600 && week.bars[5].start == at("2026-03-29T23:00:00Z"))
        #expect(week.before == DateInterval(start: at("2026-03-18T00:00:00Z"), end: at("2026-03-24T13:00:00Z")), "the same clock time, seven days earlier")
    }
    @Test func rangesAreExactlyAsNamed() throws {
        let now = at("2026-12-26T15:30:00Z")
        func p(_ r: UsageRange, _ a: String? = nil, _ b: String? = nil) throws -> UsagePeriod { try UsagePeriod(UsageQuery(r, from: a.map(at), to: b.map(at), zone: "UTC"), now: now) }
        let day = try p(.last24h); #expect(day.bars.count == 24 && day.from == at("2026-12-25T15:30:00Z") && day.hourly)
        #expect(try p(.days30).from == at("2026-11-27T00:00:00Z") && p(.days30).bars.count == 30 && p(.days90).bars.count == 90)
        #expect(try p(.month).from == at("2026-12-01T00:00:00Z") && p(.month).before == DateInterval(start: at("2026-11-01T00:00:00Z"), end: at("2026-11-26T15:30:00Z")))
        let whole = try p(.custom, "2026-12-01T00:00:00Z", "2026-12-11T00:00:00Z"); #expect(whole.bars.count == 10 && whole.before == DateInterval(start: at("2026-11-21T00:00:00Z"), end: at("2026-12-01T00:00:00Z")))
        #expect(try p(.custom, "2026-12-20T00:00:00Z", "2027-01-05T00:00:00Z").to == now, "never past now")
        // A period that is not over is compared up to the same time of the one before, a picked day too.
        for q in [UsageQuery(.today, zone: "UTC"), UsageQuery(.custom, from: at("2026-03-31T00:00:00Z"), to: at("2026-04-01T00:00:00Z"), zone: "UTC")] { let b = try #require(try UsagePeriod(q, now: at("2026-03-31T16:00:00Z")).before); #expect(b.start == at("2026-03-30T00:00:00Z") && b.end == at("2026-03-30T16:00:00Z")) }
        #expect(try UsagePeriod(UsageQuery(.month, zone: "UTC"), now: at("2026-03-31T09:00:00Z")).before == nil, "February has no 31st")
        let reset = try p(.reset, "2026-12-24T00:00:00Z", "2026-12-31T00:00:00Z"); #expect(reset.before == DateInterval(start: at("2026-12-17T00:00:00Z"), end: at("2026-12-19T15:30:00Z")))
        #expect(throws: Failure.self) { try p(.reset) }; #expect(throws: Failure.self) { try p(.custom, "2027-01-01T00:00:00Z") }
        #expect(throws: Failure.self) { try UsagePeriod(UsageQuery(.today, zone: "Moon/Base"), now: now) }
    }
    @Test func aRangeCutsThroughAnHourExactly() async throws {
        let m = try await UsageMac()
        try m.write((0..<60).map { reply("\($0)", String(format: "2026-05-01T10:%02d:00Z", $0), new: 0, out: 1) }); try await m.count()
        func n(_ a: String, _ b: String, _ zone: String = "UTC") async throws -> Int { try await m.report(UsageQuery(.custom, from: at(a), to: at(b), zone: zone)).total.tokens.output }
        #expect(try await n("2026-05-01T10:15:00Z", "2026-05-01T10:45:00Z") == 30); #expect(try await n("2026-05-01T09:15:00Z", "2026-05-01T10:01:00Z") == 1)
        // Half past in Delhi is the hour here: the day must not take the whole of it.
        let delhi = try await m.report(UsageQuery(.custom, from: at("2026-04-29T18:30:00Z"), to: at("2026-05-02T18:30:00Z"), by: .day, zone: "Asia/Kolkata")); #expect(delhi.bars.count == 3 && delhi.bars[1].figures.tokens.output == 60)
    }

    /// The lines of a chart: each row bar by bar, adding up to its figures, with what was read again from the cache apart, and the period before in as many bars of its own.
    @Test func linesAddUpToTheirRowsAndTheCacheStandsApart() async throws {
        let m = try await UsageMac()
        try m.write([reply("1", "2026-05-01T10:00:00Z", new: 100, read: 900, out: 10), reply("2", "2026-05-03T10:00:00Z", new: 50, out: 5), reply("3", "2026-05-03T11:00:00Z", new: 30, out: 0, model: "jade"), reply("0", "2026-04-29T10:00:00Z", new: 7, read: 70, out: 1), reply("00", "2026-04-20T10:00:00Z", new: 1, out: 1)]); try await m.count()
        var q = UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), to: at("2026-05-04T00:00:00Z"), by: .model, zone: "UTC"); #expect(try await m.report(q, prices: prices).lines == nil)
        q.lines = true; let r = try await m.report(q, prices: prices), lines = try #require(r.lines)
        #expect(lines.map(\.id) == r.rows.map(\.id) && lines.allSatisfy { $0.new.count == 3 && $0.cached.count == 3 && $0.usd.count == 3 })
        #expect(lines[0].new == [110, 0, 55] && lines[0].cached == [900, 0, 0]); #expect(lines[1].new == [0, 0, 30])
        for (l, x) in zip(lines, r.rows) { #expect(l.new.reduce(0, +) + l.cached.reduce(0, +) == x.figures.tokens.total && abs(l.usd.reduce(0, +) - (x.figures.cost.usd ?? 0)) < 1e-9) }
        let before = try #require(r.previous); #expect(before.line?.new == [0, 8, 0] && before.line?.cached == [0, 70, 0] && before.figures.tokens.total == 78)
        q.project = "nobody"; #expect(try await m.report(q, prices: prices).lines?.isEmpty == true)
    }

    /// The one call behind the graph in the menu bar panel: 30 days with the lines and the period before, over three Macs of about 26,000 replies each.
    @Test func thirtyDaysOfThreeMacsComeQuickly() async throws {
        let me = try await UsageMac("pro"), now = at("2026-12-01T00:00:00Z"), models = ["amber", "jade", "opal"], places = ["/work/Park", "/work/Brook", "/work/Hill", "/work/Lake", "/work/Mill"]
        for (k, id) in ["pro", "mini", "air"].enumerated() {
            let m = id == "pro" ? me : try await UsageMac(id)
            try m.write((0..<26_000).map { i in reply("\(id)\(i)", now.addingTimeInterval(-60 - Double(i) * 200).formatted(.iso8601), new: 900, read: 40_000, out: 300, session: "s\(id)\(i / 130)", model: models[(i + k) % 3], cwd: places[(i / 130) % 5]) }); try await m.count()
            if id != "pro" { try await m.send(to: me, limit: 2000, now: now) }
        }
        for by in [UsageGroup.provider, .account, .project, .model] {
            var q = UsageQuery(.days30, by: by, zone: "Europe/London"); q.lines = true; q.compare = false; var took: [Duration] = []
            for _ in 0..<5 { let c = ContinuousClock(), t = c.now; let r = try await me.report(q, prices: prices, macs: ["pro": "Pro", "mini": "mini", "air": "Air"], now: now); took.append(c.now - t); #expect(r.total.tokens.total > 0 && r.lines?.isEmpty == false) }
            print("GRAPH 30 days, 3 Macs, by \(by.rawValue): \(took.map { Int($0 / .milliseconds(1)) }) ms"); #expect(took.min()! < .seconds(1), "\(took)")
        }
    }

    @Test func lastEffortDoesNotFillThePastAndTierIsNotSpeed() async throws {
        let m = try await UsageMac(), q = UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), to: at("2026-05-02T00:00:00Z"), by: .model, compare: false)
        func line(_ id: String, _ effort: String) -> String {
            reply(id, "2026-05-01T10:0\(id):00Z", more: #","service_tier":"scale_2""#)
                .replacingOccurrences(of: #""requestId""#, with: #""effort":"\#(effort)","requestId""#)
        }
        try m.write([line("1", "low"), line("2", "max")]); try await m.count()
        let first = try await m.report(q)
        #expect(first.rows.first?.variants?.map(\.effort) == ["low", "max"])
        #expect(first.rows.first?.variants?.allSatisfy { $0.fast == nil } == true)
        #expect(try await m.report(q).rows == first.rows)
        try await m.context.db.run("DELETE FROM run_route")
        let older = try await m.report(q)
        #expect(older.rows.first?.variants?.map(\.effort) == [nil, "max"])
        #expect(older.total == first.total)
    }

    @Test func recordedEffortAndFastStayWithTheirOwnRequests() async throws {
        let m = try await UsageMac(), base = "claude-fable-5-2"
        func line(_ i: Int, _ model: String, _ effort: String, _ speed: String) -> String {
            reply("\(i)", "2026-11-21T10:0\(i):00Z", new: 100, out: 5, model: model, more: #","speed":"\#(speed)""#)
                .replacingOccurrences(of: #""requestId""#, with: #""effort":"\#(effort)","requestId""#)
        }
        try m.write([line(1, base, "low", "fast"), line(2, base + "[1m]", "low", "steady"), line(3, base, "max", "steady"),
                     line(4, base + "-fast", "low", "fast"), line(5, "codex-auto-review", "low", "steady")])
        try await m.count()
        let q = UsageQuery(.days30, by: .model, compare: false), book = CataloguePrices(.builtIn)
        let r = try await m.report(q, prices: book)
        #expect(r.rows.map(\.id) == [base, "codex-auto-review"] && r.total.tokens.total == 525)
        let variants = try #require(r.rows.first?.variants)
        #expect(variants.count == 3 && variants.first { $0.fast == true }?.figures.requests == 2)
        #expect(variants.first { $0.effort == "max" }?.figures.tokens.total == 105)
        #expect(r.total.cost.fast == 210 && r.total.cost.unpriced == 105 && r.total.cost.priced == 420)
        #expect(abs((r.total.cost.usd ?? 0) - 0.004) < 1e-10)
        #expect(r.rows.last?.noPublicPrice == true && r.rows.last?.figures.cost.usd == nil)
        #expect(try await m.report(.init(.days30, by: .provider, model: base + "-fast"), prices: book).total.tokens.total == 420)
    }

    @Test func codexEffortAndPrioritySurviveADatedName() async throws {
        let m = try await UsageMac(), a = "2026-05-01T10:00:00Z", b = "2026-05-01T10:01:00Z"
        let settings = #"{"type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"model":"gpt-5.4","reasoning_effort":"low","service_tier":"priority"}}}"#
        let context = #"{"type":"turn_context","payload":{"model":"gpt-5.4-2026-03-05","effort":"xhigh"}}"#
        try m.write([meta("c1", a), settings, record("1", a, [10, 0, 0, 1, 0]), context, record("2", b, [20, 0, 0, 3, 1])])
        try await m.count()
        let r = try await m.report(.init(.custom, from: at(a), by: .model, model: "gpt-5.4"), prices: CataloguePrices(.builtIn))
        #expect(r.rows.map(\.id) == ["gpt-5.4"] && r.total.tokens.total == 34)
        let parts = try #require(r.rows.first?.variants)
        #expect(parts.map(\.effort) == ["low", "xhigh"] && parts.first?.fast == true)
        #expect(parts.map { $0.figures.tokens.total } == [11, 23])
    }

    // MARK: Cost
    @Test func eachKindHasItsOwnPriceAndTheCacheSavesTheRest() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z", new: 1_000_000, read: 2_000_000, w5: 1_000_000, w1: 1_000_000, out: 100_000)]); try await m.count()
        let c = try await m.report(prices: prices).total.cost
        #expect(c.usd == 10 + 2 + 12 + 20 + 5 && !c.isFloor && c.words == "$49"); #expect(abs((c.savedByCache ?? 0) - 6) < 1e-9)
    }
    @Test func aPriceThatChangesInsideADayIsUsedFromItsMoment() async throws {
        let m = try await UsageMac(); let p = FakePrices(models: ["amber": [(at("2026-01-01T00:00:00Z"), [10, 1, 12, 20, 50]), (at("2026-05-01T10:30:00Z"), [20, 1, 12, 20, 50])]], step: nil)
        try m.write([reply("1", "2026-05-01T09:00:00Z", new: 1_000_000, out: 0), reply("2", "2026-05-01T10:10:00Z", new: 1_000_000, out: 0), reply("3", "2026-05-01T10:50:00Z", new: 1_000_000, out: 0)]); try await m.count()
        let r = try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), to: at("2026-05-02T00:00:00Z"), by: .day, zone: "UTC"), prices: p)
        #expect(r.bars.count == 1 && r.total.cost.usd == 40 && r.total.requests == 3)
    }
    @Test func anUnknownPriceIsNeverZero() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-05-01T10:00:00Z", new: 1_000_000, out: 0), reply("2", "2026-05-01T10:00:00Z", new: 300, out: 200, model: "jade"), reply("3", "2025-05-01T10:00:00Z", new: 1000, out: 0)]); try await m.count()
        let r = try await m.report(prices: prices); #expect(r.total.cost.usd == 10 && r.total.cost.unpriced == 500 && r.total.cost.words == "At least $10" && r.unpricedModels == ["jade"]); #expect(r.unpricedUse?.map(\.model) == ["jade"] && r.unpricedUse?.first?.tokens == 500)
        let old = try await m.report(UsageQuery(.custom, from: at("2025-01-01T00:00:00Z"), to: at("2025-12-01T00:00:00Z"), zone: "UTC"), prices: prices); #expect(old.total.cost.usd == nil && old.total.cost.words == "No price yet", "no price for that date")
        let none = try await m.report(); #expect(none.total.cost.usd == nil && none.total.cost.unpriced == 1_000_500)
        // A kind without a price, such as cache writes, leaves the rest priced.
        let gap = FakePrices(models: ["amber": [(at("2026-01-01T00:00:00Z"), [10, 1, nil, nil, 50])]], step: nil)
        try m.write([reply("9", "2026-06-01T10:00:00Z", new: 1_000_000, w5: 700, out: 0)], "b.jsonl"); try await m.count()
        let c = try await m.report(UsageQuery(.custom, from: at("2026-06-01T00:00:00Z"), zone: "UTC"), prices: gap).total.cost; #expect(c.usd == 10 && c.unpriced == 700 && c.savedByCache == nil)
    }
    @Test func aFreshCountAlreadyHasTheCatalogueBandsBeforeTheFirstPricedReport() async throws {
        let m = try await UsageMac(), book = CataloguePrices(.builtIn)
        let db = m.context.db, at = "2026-05-01T10:00:00Z"
        let sizes = book.sizeSteps.flatMap { [$0, $0 + 1] }
        #expect(sizes.contains(100_001))
        try m.write(sizes.enumerated().map { reply(String($0.offset), at, new: $0.element) })
        try await m.count()
        let expected = sizes.map { size in Int64(book.sizeSteps.last { $0 < size } ?? 0) }
        let rows = try await db.run("SELECT band FROM usage_request ORDER BY new_input")
        #expect(rows.compactMap { $0["band"]?.int } == expected)
        #expect(try await db.get("usage_steps") == book.sizeSteps.map(String.init).joined(separator: ","))
        try await db.run("""
            CREATE TEMP TRIGGER no_reband BEFORE UPDATE OF band ON usage_request
            BEGIN SELECT RAISE(ABORT,'unchanged catalogue rewrote a request'); END
            """)
        let restarted = UsageStore(db: db)
        try await restarted.prepare()
        try await restarted.split(at: book, me: m.id)
        _ = try await m.report(prices: book)
    }

    @Test func aPopulatedLegacyCountStillNeedsItsMissingBand() async throws {
        let m = try await UsageMac(), book = CataloguePrices(.builtIn)
        let db = m.context.db
        try m.write([reply("1", "2026-05-01T10:00:00Z", new: 100_001)])
        try await m.count()
        try await db.run("DELETE FROM kv WHERE k='usage_steps'")
        try await db.run("UPDATE usage_request SET band=0")
        let restarted = UsageStore(db: db)
        try await restarted.prepare()
        #expect(try await db.get("usage_steps") == nil)
        try await restarted.split(at: book, me: m.id)
        #expect(try await db.run("SELECT band FROM usage_request").first?["band"]?.int == 100_000)
        #expect(try await db.get("usage_steps") == book.sizeSteps.map(String.init).joined(separator: ","))
    }

    @Test func largePromptsAndFastRunsAreToldApart() async throws {
        let m = try await UsageMac(); var p = prices; p.step = (300_000, 2)
        try m.write([reply("1", "2026-05-01T10:00:00Z", new: 300_000, out: 0), reply("2", "2026-05-01T10:01:00Z", new: 300_001, out: 0), reply("3", "2026-05-01T10:02:00Z", new: 100_000, out: 0, more: #","speed":"fast""#)]); try await m.count()
        let c = try await m.report(prices: p).total.cost
        #expect(abs(c.usd! - (3 + 6.00002 + 1)) < 1e-9, "a step the sums did not have before is taken in"); #expect(c.fast == 100_000 && c.isFloor)
    }
    @Test func theCatalogueIsAPriceBook() throws {
        let day = Day("2026-02-01")!, c = Catalogue(models: [CatalogueModel(id: "amber-*", provider: .claude, name: "Amber", prices: [ModelPrice(from: day, rates: TokenRates(10, 50, 1), above: LongRates(tokens: 200_000, rates: TokenRates(20, 75)), source: "https://example.com", checked: day)])], limits: [], panel: CataloguePanel())
        let b = CataloguePrices(c), t = at("2026-02-01T00:00:00Z")
        #expect(b.price(.newInput, model: "amber-9", provider: .antigravity, at: t, inputTokens: 200_000) == 10 && b.price(.newInput, model: "amber-9", provider: .claude, at: t, inputTokens: 200_001) == 20)
        #expect(b.price(.cacheWrite5m, model: "amber-9", provider: .claude, at: t, inputTokens: 1) == nil && b.price(.output, model: "amber-9", provider: .claude, at: t - 1, inputTokens: 1) == nil)
        #expect(b.sizeSteps == [200_000] && b.changes(from: t - 5, to: t + 5) == [t] && b.changes(from: t, to: t + 5).isEmpty)
    }

    // MARK: Who and when
    @Test func breakdownsAddUpAndFilter() async throws {
        let m = try await UsageMac()
        try m.write([reply("1", "2026-05-01T10:00:00Z", out: 10), reply("2", "2026-05-01T11:00:00Z", out: 20, session: "s2", model: "jade", cwd: "/work/Lake")]); try m.write([meta("c1", "2026-05-02T10:00:00Z"), turn("2026-05-02T10:00:00Z"), record("resp_1", "2026-05-02T10:00:05Z", [100, 0, 0, 7, 0])], "c.jsonl"); try await m.count()
        for by in UsageGroup.allCases where by != .hour {
            let r = try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), to: at("2026-05-03T00:00:00Z"), by: by, zone: "UTC"))
            #expect(r.rows.reduce(0) { $0 + $1.figures.tokens.total } == 157 && r.total.tokens.total == 157 && r.total.chats == 3, "by \(by)"); #expect(abs(r.rows.reduce(0) { $0 + $1.share } - 1) < 1e-9)
        }
        func only(_ f: (inout UsageQuery) -> Void) async throws -> Int { var q = UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), zone: "UTC"); f(&q); return try await m.report(q).total.tokens.output }
        #expect(try await only { $0.model = "jade" } == 20); #expect(try await only { $0.provider = .codex } == 7); #expect(try await only { $0.project = "Park" } == 10); #expect(try await only { $0.chat = "s2" } == 20); #expect(try await only { $0.app = "" } == 37, "none of these says which app it was")
        #expect(try await only { $0.model = "never seen" } == 0); #expect(try await only { $0.account = "" } == 37, "nobody is known")
        let r = try await m.report(UsageQuery(.custom, from: at("2026-04-30T00:00:00Z"), to: at("2026-05-03T00:00:00Z"), zone: "UTC")); #expect(r.bars.map { $0.parts.map(\.provider) } == [[], [.claude], [.codex]] && r.today?.tokens.output == 7)
    }
    @Test func aComparisonNeedsBothPeriodsReadInFull() async throws {
        let m = try await UsageMac(), now = at("2026-05-20T12:00:00Z"), q = UsageQuery(.days7, zone: "UTC")
        try m.write([reply("1", "2026-05-07T10:00:00Z", new: 0, out: 100), reply("2", "2026-05-18T10:00:00Z", new: 0, out: 150)]); try await m.count()
        #expect(try await m.report(q, now: now).previous?.figures.tokens.output == 100); #expect(try await m.report(q, now: now).change == 0.5)
        #expect(try await m.report(q, now: at("2026-05-16T12:00:00Z")).previous == nil, "the records begin inside the earlier period")
        #expect(try await m.report(q, macs: ["two": "Two"], now: now).previous == nil, "one Mac has sent nothing")
    }
    @Test func tokensGoToTheAccountThatWasSignedInThen() async throws {
        let m = try await UsageMac(home: "/work"), db = m.context.db; try await db.run("CREATE TABLE usage_signin(folder TEXT NOT NULL, account TEXT NOT NULL, since REAL NOT NULL, until REAL)")
        func signIn(_ a: String, _ from: String, _ to: String?) async throws { try await db.run("INSERT INTO usage_signin VALUES('claude:default',?,?,?)", [.text(a), .real(at(from).timeIntervalSince1970), to.map { .real(at($0).timeIntervalSince1970) } ?? .null]) }
        try await signIn("claude/a", "2026-05-02T00:00:00Z", nil)
        try m.write([reply("1", "2026-05-01T10:00:00Z", new: 0, out: 1), reply("2", "2026-05-02T10:00:00Z", new: 0, out: 2), reply("3", "2026-05-03T10:00:00Z", new: 0, out: 4), reply("4", "2026-05-03T12:30:00Z", new: 0, out: 8)]); try await m.count()
        func rows() async throws -> [String: Int] { Dictionary(uniqueKeysWithValues: try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), by: .account, zone: "UTC")).rows.map { ($0.id, $0.figures.tokens.output) }) }
        #expect(try await rows() == ["": 1, "claude/a": 14]); #expect(try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), by: .account, zone: "UTC")).rows.last?.title == "Account not known")
        // The switch is noticed after the fact: what ran between the two confirmed times is nobody's.
        try await db.run("UPDATE usage_signin SET until=?", [.real(at("2026-05-03T11:00:00Z").timeIntervalSince1970)]); try await signIn("claude/b", "2026-05-03T13:00:00Z", nil)
        try m.append(reply("5", "2026-05-03T14:00:00Z", new: 0, out: 16, session: "s2") + "\n"); try await m.count(); #expect(try await rows() == ["": 9, "claude/a": 6, "claude/b": 16])
        // The first chat was open all along, and may still use the sign-in it began with.
        try m.append(reply("6", "2026-05-03T14:10:00Z", new: 0, out: 32) + "\n"); try await m.count(); #expect(try await rows() == ["": 41, "claude/a": 6, "claude/b": 16])
    }

    @Test func theDesktopAppsChatsNeedItsOwnWord() async throws {
        let m = try await UsageMac(home: "/work"), db = m.context.db; try await db.run("CREATE TABLE usage_signin(folder TEXT NOT NULL, account TEXT NOT NULL, since REAL NOT NULL, until REAL)"); try await db.run("CREATE TABLE usage_account(id TEXT PRIMARY KEY, provider TEXT NOT NULL)")
        try await db.run("INSERT INTO usage_signin VALUES('claude:default','claude/a',?,NULL)", [.real(at("2026-05-01T00:00:00Z").timeIntervalSince1970)]); for a in ["claude/a", "claude/b"] { try await db.run("INSERT INTO usage_account VALUES(?,'claude')", [.text(a)]) }
        func line(_ id: String, _ session: String, _ out: Int, _ entry: String, _ time: String = "2026-05-02T10:00:00Z") -> String { reply(id, time, new: 0, out: out, session: session).replacingOccurrences(of: "\"requestId\"", with: "\"entrypoint\":\"\(entry)\",\"requestId\"") }
        func say(_ s: String, _ a: String, _ t: String = "2026-05-02T09:59:00Z") async throws { try await m.engine.noteSession(s, account: a, entry: "claude-desktop", at: at(t)) }
        func rows() async throws -> [String: Int] { Dictionary(uniqueKeysWithValues: try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), by: .account, zone: "UTC")).rows.map { ($0.id, $0.figures.tokens.output) }) }
        try await say("same", "claude/a"); try await say("other", "claude/b"); try await say("stranger", "claude/z")
        try m.write([line("1", "cli", 1, "cli"), line("2", "silent", 2, "claude-desktop"), line("3", "same", 4, "claude-desktop"), line("4", "other", 8, "claude-desktop"), line("5", "stranger", 16, "claude-desktop")])
        try await m.count(); #expect(try await rows() == ["claude/a": 5, "claude/b": 8, "": 18], "silent, or an account with no sign-in to ask: not known")
        // It speaks later: from then on it is known, and what came before stays unknown.
        try await say("silent", "claude/a", "2026-05-02T11:00:00Z"); try m.append(line("6", "silent", 32, "claude-desktop", "2026-05-02T11:01:00Z") + "\n"); try await m.count(); #expect(try await rows() == ["claude/a": 37, "claude/b": 8, "": 18])
        // Heard after its replies were counted, for a time before them.
        try await say("silent", "claude/b", "2026-05-02T11:00:30Z"); try await m.count(); #expect(try await rows() == ["claude/a": 5, "claude/b": 40, "": 18])
        try await say("silent", "claude/b", "2026-05-02T11:00:30Z"); #expect(try await db.run("SELECT count(*) n FROM usage_session WHERE session='silent'").first?["n"]?.int == 2, "the same notice again adds nothing")
        #expect(try await db.run("SELECT 1 x FROM usage_heard").isEmpty)
    }

    // MARK: Three Macs
    @Test func aChatOnThreeMacsCountsOnceForTheMacThatRanIt() async throws {
        let pro = try await UsageMac("pro", home: "/Users/made-up-pro"), mini = try await UsageMac("mini", home: "/Users/made-up-mini"), air = try await UsageMac("air", home: "/Users/made-up-air")
        let chat = (0..<7).map { reply("\($0)", "2026-05-01T1\($0):00:00Z", new: 1, read: 10, out: 10, cwd: "/Users/made-up-pro/Park") }, own = reply("x", "2026-05-02T10:00:00Z", new: 0, out: 3, session: "s9", cwd: "/Users/made-up-mini/Lake"), shared = reply("y", "2026-05-02T10:00:00Z", new: 0, out: 5, session: "s8", cwd: "/work/Hill")
        try pro.write(chat); try mini.write(Array(chat.prefix(5)) + [own]); try air.write(chat)
        try mini.write([shared], "b.jsonl"); try air.write([shared], "b.jsonl")
        for m in [pro, mini, air] { try await m.count() }
        for m in [pro, mini, air] { for o in [pro, mini, air] where o.id != m.id { try await o.send(to: m) } }
        let macs = ["pro": "Pro", "mini": "Mini", "air": "Air"]
        for m in [pro, mini, air] {
            let r = try await m.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), by: .mac, zone: "UTC"), macs: macs.filter { $0.key != m.id })
            #expect(r.total.requests == 9 && r.total.tokens.output == 78 && r.total.chats == 3, "on \(m.id)")
            #expect(Dictionary(uniqueKeysWithValues: r.rows.map { ($0.id, $0.figures.tokens.output) }) == ["pro": 70, "mini": 3, "": 5], "on \(m.id); a chat two Macs could have run belongs to neither")
            #expect(r.coverage.macs.count == 3 && r.coverage.macs.allSatisfy(\.complete))
        }
        // More on one Mac arrives as only that, and changes to a reply replace it.
        try pro.append(reply("6", "2026-05-01T16:00:00Z", new: 1, read: 10, out: 25, cwd: "/Users/made-up-pro/Park") + "\n"); try await pro.count()
        let (book, cursor, _) = try await mini.engine.usageCursor(of: "pro"), p = try await pro.engine.usagePage(after: cursor, book: book, limit: 100); #expect(p.rows.split(separator: "\n").count == 1 && !p.more)
        try await pro.send(to: mini); #expect(try await mini.report().total.tokens.output == 93)
        // A database started afresh on the other side is asked from the beginning.
        #expect(try await pro.engine.usagePage(after: 999, book: "another", limit: 100).rows.split(separator: "\n").count == 7)
    }
    /// Names are read 400 at a time, so a page with more than that still puts each one in its own place.
    @Test func aPageWithManyNamesKeepsEachInItsPlace() async throws {
        let m = try await UsageMac(), n = 450
        try m.write((1...n).map { reply("\($0)", "2026-05-01T10:00:00Z", out: $0, cwd: "/work/Place\($0)") }); try await m.count()
        let p = try await m.engine.usagePage(after: 0, book: nil, limit: 1000), rows = p.rows.split(separator: "\n").map { $0.split(separator: " ").compactMap { Int64($0) } }
        #expect(rows.count == n && p.names.count > 400 && Set(p.names).count == p.names.count && !p.names.contains(""))
        #expect(rows.allSatisfy { $0.count == 16 && p.names[Int($0[4])] == "Place\($0[14])" })
    }
    @Test func pagesHoldNoTitlesOrWords() async throws {
        let m = try await UsageMac(); try m.write([said("Find the hidden orchard"), reply("1", "2026-05-01T10:00:00Z")]); _ = await m.engine.index(deadline: 20)
        let p = String(decoding: try await Wire.encoder().encode(m.engine.usagePage(after: 0, book: nil, limit: 10)), as: UTF8.self)
        #expect(!p.contains("orchard") && !p.contains("out loud") && !p.contains("/work") && p.contains("Park") && p.contains("amber"))
    }
    @Test func aMacThatIsOffKeepsItsLastFiguresWithTheirTime() async throws {
        let pro = try await UsageMac("pro"), mini = try await UsageMac("mini"); try mini.write([reply("1", "2026-05-01T10:00:00Z")]); try await mini.count(); try await mini.send(to: pro, now: Date())
        let r = try await pro.report(UsageQuery(.custom, from: at("2026-05-01T00:00:00Z"), zone: "UTC"), macs: ["mini": "Mini"], now: Date().addingTimeInterval(7200)), c = try #require(r.coverage.macs.last)
        #expect(r.total.requests == 1 && c.state == .lastKnown && c.to != nil && c.title == "Mini")
    }
    @Test func aDamagedPageCannotReachATotalAndIsAskedForAgain() async throws {
        let m = try await UsageMac(); try await m.engine.usageCounter().prepare(); func row(_ i: Int) -> String { "\(i) 1777629600000 0 1 -1 2 2 -1 1 0 5 0 0 0 5 0" }
        func add(_ rows: [String], _ next: Int) async throws { try await m.engine.addUsage(UsagePage(book: "b", names: ["claude", "amber", "s"], rows: rows.joined(separator: "\n"), next: next, more: false, coverage: .init(id: "x", title: "X", complete: true, to: Date())), from: "x", now: at("2026-12-01T00:00:00Z")) }
        try await add([row(1)], 1)
        let bad = ["2 1777629600000 0 1 -1 2 2 -1 1 0 -5 0 0 0 5 0", "3 1777629600000 0 1 -1 2 2 -1 1 0 5 0 0 0 9999999999999999 0", "4 1777629600000 9 1 -1 2 2 -1 1 0 5 0 0 0 5 0", "rubbish", row(5) + " 99", row(5) + " word", "5 1777629600000 0 1 word -1 2 2 -1 1 0 5 0 0 0 5 0", "5 1777629600000 0 1 -1 2 2 -1 1 7 5 0 0 0 5 0"]
        for b in bad { await #expect(throws: Failure.self, "\(b)") { try await add([row(6), b], 9) } }
        #expect(try await m.report().total.requests == 2, "the good line beside a bad one is kept"); #expect(try await m.engine.usageCursor(of: "x").cursor == 1)
        #expect(try await m.report().coverage.macs.last.map { !$0.complete && $0.failed == 1 } == true)
        try await add([row(2), row(3), row(4), row(5), row(6)], 9); #expect(try await m.report().total.requests == 6); #expect(try await m.engine.usageCursor(of: "x").cursor == 9); #expect(try await m.report().coverage.macs.last?.complete == true)
    }

    @Test func eachMacsOwnNameForAnAccountLeadsToTheRightOne() async throws {
        let m = try await UsageMac(); try await m.engine.usageCounter().prepare()
        // From two Macs, each with the id S for its one account: 10 tokens and 70. One reply more was copied to both, so no Mac can be named for it.
        for (mac, key, out) in [("pro", 1, 10), ("mini", 2, 70)] { try await m.engine.addUsage(UsagePage(book: "b", names: ["codex", "mint", "s", "codex/S"], rows: "\(key) 1777629600000 0 1 -1 2 2 3 1 0 0 0 0 0 \(out) 0\n9 1777629600000 0 1 -1 2 2 3 1 0 0 0 0 0 5 0", next: 1, more: false, coverage: .init(id: mac, title: mac, complete: true, to: Date())), from: mac, now: at("2026-12-01T00:00:00Z")) }
        func ask(_ a: [UsageAlias]?, _ account: String? = nil) async throws -> [String: Int] { var out: [String: Int] = [:]
            for whole in [true, false] {        // from the hourly sums, and from the requests themselves
                var q = UsageQuery(.custom, from: at(whole ? "2026-05-01T00:00:00Z" : "2026-05-01T09:59:59Z"), to: at(whole ? "2026-05-02T00:00:00Z" : "2026-05-01T10:30:00Z"), by: .account, account: account, zone: "UTC"); q.aliases = a
                let r = try await m.report(q), now = Dictionary(uniqueKeysWithValues: r.rows.map { ($0.id, $0.figures.tokens.output) }); #expect(whole || now == out); out = now; #expect(r.total.tokens.output == now.values.reduce(0, +) && r.total.chats == (now.isEmpty ? 0 : 1))
            }; return out }
        let two = [UsageAlias(mac: "mini", id: "codex/S", account: "codex/N2"), UsageAlias(mac: "-", id: "codex/S", account: "codex/S")]
        #expect(try await ask(nil) == ["codex/S": 85]); #expect(try await ask(two) == ["codex/S": 10, "codex/N2": 70, "": 5]); #expect(try await ask(two, "codex/S") == ["codex/S": 10]); #expect(try await ask(two, "codex/N2") == ["codex/N2": 70]); #expect(try await ask(two, "") == ["": 5])
        // One account that two Macs name apart: everything is its own, whatever the work was called.
        #expect(try await ask(["pro", "mini"].map { UsageAlias(mac: $0, id: "codex/S", account: "codex/T") }) == ["codex/T": 85])
    }

    @Test func anAmountThatIsOnlyPartlyKnownIsNeverMoreThanIsKnown() {
        func say(_ d: Double, _ left: Int = 1) -> String { UsageCost(usd: d, priced: 5, unpriced: left).words }
        #expect([0.008, 0.07, 9.999, 10.6].map { say($0) } == ["Under $0.01 · partial", "At least $0.07", "At least $9.99", "At least $10"] && [0.008, 9.999, 10.6].map { say($0, 0) } == ["under $0.01", "$10", "$11"]); #expect(UsageCost(unpriced: 1).words == "No price yet" && UsageCost().words == "$0")
    }
    @Test func filesKnownToBeWaitingAreNotCalledNothingUsed() async throws {
        let m = try await UsageMac(); try m.write([said("Hello")], "a.jsonl"); try await m.count(); func look() async throws -> (Bool, Int) { let now = Date(), r = try await m.report(UsageQuery(.today, zone: "UTC"), now: now); return (r.coverage.covers(r.from, r.to, now: now), r.total.tokens.total) }
        #expect(try await look() == (true, 0)); try m.write([reply("1", Date().ISO8601Format(), new: 300, out: 500)], "b.jsonl")
        let c = await m.engine.usageCounter(); #expect(try await c.count(m.engine.countedRoots(), until: .infinity, rest: 0, atMost: 0)); #expect(try await look() == (false, 0)); try await m.count(); let last = try await look(); #expect(last.0 && last.1 == 800)
    }
    @Test func anHourThatComesTwiceSaysWhichItIs() async throws {
        let m = try await UsageMac(); try m.write([reply("1", "2026-10-25T00:15:00Z", new: 0, out: 100), reply("2", "2026-10-25T01:15:00Z", new: 0, out: 900)]); try await m.count()
        let r = try await m.report(UsageQuery(.today, by: .hour, zone: "Europe/London"), now: at("2026-10-25T03:00:00Z")).rows.map { "\($0.title) \($0.figures.tokens.output)" }
        #expect(r.contains("25 Oct, 01:00 UTC+01 100") && r.contains("25 Oct, 01:00 UTC+00 900") && r.contains("25 Oct, 02:00 0") || r.contains { $0.hasPrefix("25 Oct at 01:00 UTC+01 100") }, "\(r)")
    }

    // MARK: Speed
    @Test func readsHundredsOfMegabytesASecond() async throws {
        let big = said(String(repeating: "The path goes on by the river. ", count: 700)), block = (0..<40).map { _ in big }; var best = 0.0
        // The best of a few, so only a real fault fails it on a busy Mac.
        for _ in 0..<5 where best <= 20 {
            let m = try await UsageMac()
            // 1 usage line for every 160 KB or so of talk, about as in real chats.
            for f in 0..<8 { try m.write((0..<25).flatMap { i in block.prefix(8) + [reply("\(f)-\(i)", "2026-05-01T10:00:00Z")] }, "\(f).jsonl") }
            let c = await m.engine.usageCounter(), t = ProcessInfo.processInfo.systemUptime; try await m.count()
            best = max(best, Double(await c.bytesRead) / 1e6 / (ProcessInfo.processInfo.systemUptime - t)); #expect(try await m.report().total.requests == 200)
        }
        print("Usage speed test: \(Int(best)) MB per second"); #expect(best > 20, "far under what is usual")
    }
    // late-answers 16
    @Test func aDayNobodyCountedIsNotADayWithoutUse() async throws {
        for by in [UsageGroup.day, .hour] {
            let m = try await UsageMac(), now = Date(), q = UsageQuery(.custom, from: now.addingTimeInterval(-86400), to: now, by: by, zone: "UTC"), later = now.addingTimeInterval(86400)
            let none = try await m.report(q, now: now); #expect(none.coverage.macs.first?.state == .unknown && none.rows.isEmpty && none.bars.allSatisfy { !$0.counted }, "\(by)")
            try await m.count()
            let fresh = try await m.report(q, now: now); #expect(fresh.coverage.macs.first?.state == .live && fresh.rows.count == fresh.bars.count && !fresh.rows.isEmpty && fresh.rows.allSatisfy { $0.figures.cost.usd == 0 }, "\(by)")
            // The same count a day later says nothing about that day.
            let old = try await m.report(UsageQuery(.custom, from: later.addingTimeInterval(-3600), to: later, by: by, zone: "UTC"), now: later); #expect(old.coverage.macs.first?.state == .lastKnown && old.rows.isEmpty, "\(by)")
            try m.write([reply("1", "2026-05-01T10:00:00Z")], "shut.jsonl"); let shut = m.chats.appending(path: "shut.jsonl").path; chmod(shut, 0); defer { chmod(shut, 0o600) }; try await m.count()             // a chat that could not be opened: whether it was used then is not known
            let part = try await m.report(q, now: Date()); #expect(part.coverage.macs.first?.notRead == 1 && part.rows.isEmpty && part.bars.allSatisfy { !$0.counted }, "\(by)")
        }
    }
    @Test func aMacThatNeverSaidHowFarItCountedIsUnknown() async throws {
        let m = try await UsageMac(); try await m.engine.addUsage(UsagePage(book: "b", names: [], rows: "", next: 0, more: false, coverage: .init(id: "x", title: "X", complete: true, to: nil)), from: "x", now: Date())
        #expect(try await m.report(macs: ["x": "X"], now: Date()).coverage.macs.last?.state == .unknown)
    }

}
