import Foundation
import Testing
@testable import HelperCore

private let day = Day("2026-12-26")!, now = Day("2026-12-26")!.start.addingTimeInterval(43_200)
private let page = "https://platform.claude.com/docs/en/about-claude/pricing"
private func json(_ s: String) throws -> JSONValue { try Wire.decoder().decode(JSONValue.self, from: Data(s.utf8)) }
private func at(_ s: String) -> Date { Day(s)!.start.addingTimeInterval(3600) }
private final class Folder {
    let url = URL(fileURLWithPath: "/tmp/ahc-" + UUID().uuidString.prefix(8))
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    var store: CatalogueStore { .at(url) }
    var names: [String] { get throws { try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() } }
    deinit { try? FileManager.default.removeItem(at: url) }
}
/// A model the app does not ship, with one price.
private func model(_ id: String = "claude-test-9", input: Double = 4, output: Double = 20, from: String = "2026-12-01", more: String = "") -> String {
    #"{"model":"\#(id)","provider":"claude","name":"Claude Test 9","prices":[{"from":"\#(from)","input":\#(input),"output":\#(output)\#(more)}]}"#
}

struct CatalogueLookupTests {
    @Test func theBuiltInListKeepsItsOwnRules() throws {
        let c = Catalogue.builtIn
        for m in c.models { try CatalogueRules.check(m, today: day); #expect(!m.prices.isEmpty && m.proposed == nil) }
        for l in c.limits { try CatalogueRules.check(l) }
        try CatalogueRules.check(c.panel)
        #expect(Set(c.models.map(\.id)).count == c.models.count && Set(c.limits.map(\.limit)).count == c.limits.count)
        #expect(c.models.flatMap(\.prices).allSatisfy { $0.checked == Catalogue.seeded })
    }
    @Test func aPriceBelongsToItsDate() throws {
        let c = Catalogue.builtIn
        #expect(c.price(model: "claude-sonnet-5-5", at: at("2026-09-27")) == nil)
        #expect(c.price(model: "claude-sonnet-5-5", at: at("2026-10-06"))?.rates.cacheRead == 0.2)
        #expect(c.price(model: "claude-sonnet-5-5", at: Day("2026-10-07")!.start)?.rates.cacheRead == 0.1)
        #expect(c.price(model: "gemini-3.8-flash", at: at("2026-12-31"))?.rates.input == 0.75)
        #expect(c.price(model: "gemini-3.8-flash", at: at("2027-01-01"))?.rates.input == 1.5)
        let haiku = try #require(c.price(model: "claude-haiku-5-5", at: now))
        #expect(haiku.rates(inputTokens: 100_000).input == 0.1 && haiku.rates(inputTokens: 100_001).input == 0.5)
    }
    /// A price from its first day, none on the day before, and a long prompt dearer only while it was.
    @Test func olderModelsHaveTheirPriceFromTheDayThatIsProved() {
        let c = Catalogue.builtIn; func p(_ id: String, _ d: String, size: Int = 1000) -> TokenRates? { c.price(model: id, at: Day(d)!.start)?.rates(inputTokens: size) }
        #expect(p("claude-opus-4-6", "2026-03-12", size: 200_001)?.cacheRead == 1 && p("claude-opus-4-6", "2026-03-13", size: 200_001)?.cacheRead == 0.5)
        #expect(p("claude-sonnet-4-20250514", "2025-08-12", size: 200_001)?.output == 22.5 && p("claude-sonnet-4-20250514", "2025-08-12", size: 200_000)?.output == 15 && p("claude-sonnet-4-20250514", "2026-04-30", size: 200_001)?.output == 15)
        for (id, before, first, out) in [("gpt-5.6-terra", "2026-06-25", "2026-06-26", 15), ("o3", "2025-06-09", "2025-06-10", 8), ("gpt-4.1", "2025-04-13", "2025-04-14", 8), ("claude-3-opus-20240229", "2024-03-03", "2024-03-04", 75), ("gpt-5.6-luna", "2026-07-29", "2026-07-30", 1.2)] as [(String, String, String, Double)] { #expect(p(id, before) == nil && p(id, first)?.output == out, "\(id)") }
        #expect(p("claude-3-opus-20240229", "2024-08-13")?.cacheRead == nil && p("claude-3-opus-20240229", "2024-08-14")?.cacheRead == 1.5)
        #expect(p("gpt-4o-2024-05-13", "2024-11-20")?.output == 15 && p("gpt-4o-2024-08-06", "2024-11-20")?.output == 10); for id in ["o1", "o3-mini", "o4-mini", "gpt-3.5-turbo", "gemini-3-pro-preview", "gemini-2.5-pro"] { #expect(p(id, "2026-12-26") == nil, "\(id)") }
    }
    @Test func allRatesAtOnceAreTheOnesAskedForOneByOne() {
        let b = CataloguePrices(.builtIn), days = ["2026-10-06", "2026-10-07", "2026-12-26"]
        for m in ["claude-haiku-5-5", "claude-sonnet-5-5", "gpt-5.5-pro", "gemini-4-carbon-high", "nobody-1"] { for d in days { for n in [100_000, 100_001, 272_001] {
            #expect(b.rates(model: m, provider: .claude, at: Day(d)!.start, inputTokens: n) == TokenKind.allCases.map { b.price($0, model: m, provider: .claude, at: Day(d)!.start, inputTokens: n) })
        } } }
        #expect(TokenKind.allCases.firstIndex(of: .cacheWrite5m) == 2)
    }
    @Test func theLongestPrefixWinsAndTheExactIdBeatsIt() {
        func m(_ id: String, _ n: Double, from: String = "2026-01-01") -> CatalogueModel { .init(id: id, provider: .claude, name: id, prices: [.init(from: Day(from)!, rates: .init(n, n), source: page, checked: day)]) }
        let c = Catalogue(models: [m("claude-x-1*", 1), m("claude-x-1-2*", 2), m("claude-x-1-2-3", 3, from: "2026-06-01")], limits: [], panel: .init())
        #expect(c.price(model: "claude-x-1-9", at: now)?.rates.input == 1)
        #expect(c.price(model: "claude-x-1-2-8", at: now)?.rates.input == 2)
        #expect(c.price(model: "Claude-X-1-2-3[1m]", at: now)?.rates.input == 3)
        #expect(c.price(model: "claude-x-1-2-3", at: at("2026-05-01"))?.rates.input == 2)     // the exact one says nothing about May
        #expect(c.price(model: "claude-x-1-2-3", provider: .codex, at: now) == nil)
        #expect(c.price(model: "claude-x-2", at: now) == nil)
    }
    @Test func unknownStaysUnknown() {
        let c = Catalogue.builtIn
        #expect(c.unknownModels(in: ["claude-opus-9", "claude-opus-9", "claude-opus-5-6", "<synthetic>", ""], at: now) == ["claude-opus-9"])
        #expect(c.title(model: "claude-opus-9") == nil && c.title(limit: "nine_day") == nil)
        #expect(c.title(model: "claude-opus-4-5-20251101") == "Claude Opus 4.5" && c.title(limit: "seven_day_opus") == "Week, Opus")
    }
    /// A name nobody has looked up gets no price, however much it looks like one we have.
    @Test func onlyListedNamesStandForAModel() throws {
        let c = Catalogue.builtIn; func p(_ id: String) -> Double? { c.price(model: id, at: now)?.rates.output }
        for (id, want) in [("claude-opus-4-5-20251101", 25), ("claude-opus-4-5", 25), ("claude-opus-4-1-20250805", 75), ("claude-opus-4-20250514", 75), ("claude-sonnet-4-20250514", 15), ("claude-haiku-4-5-20251001", 5), ("claude-opus-5-6[1m]", 20), ("gpt-5.4-2026-03-05", 15), ("gemini-4-neon-xhigh", 15), ("gemini-3.1-pro-high", p("gemini-3.1-pro-preview") ?? -1), ("gemini-4-helium-high", p("gemini-helium") ?? -1), ("gemini-3.7-flash-safety-le", p("gemini-3.7-flash") ?? -1), ("claude-opus-5-5-max", 20)] as [(String, Double)] { #expect(p(id) == want, "\(id)") }
        for id in ["claude-opus-4-5-experiment", "claude-opus-4-5-20990101", "claude-opus-4-20250515", "claude-opus-5-6[other]", "gpt-6", "gpt-6.2", "gpt-6.3", "astra", "gpt-5.4-2026-03-06", "gpt-5.4-high", "gemini-4-carbon-xhigh", "gemini-3.1-pro-medium", "opusplan"] { #expect(p(id) == nil, "\(id)") }
        #expect(Catalogue.versions.keys.allSatisfy { k in c.models.contains { $0.id == k } }); #expect(c.price(model: "gpt-5.5-2026-04-23", at: at("2026-04-23")) == nil && c.price(model: "gpt-5.5-2026-04-23", at: at("2026-04-24")) != nil)
        // One model is asked about once, whatever its effort, and an entry of its own comes first.
        #expect(c.unknownModels(in: ["gemini-4-neon-high", "gemini-4-neon-low"], at: at("2026-11-01")) == ["gemini-4-neon"])
        let own = CatalogueModel(id: "gemini-4-neon-high", provider: .antigravity, name: "N", prices: [.init(from: day, rates: .init(1, 9), source: page, checked: day)]); #expect(c.with(own).price(model: "gemini-4-neon-high", at: now)?.rates.output == 9)
    }
    @Test func deploymentOverridesPrecedeTheRoutedPriceAndRate() {
        let id = "us.anthropic.claude-fable-5-2-v1:0"
        var c = Catalogue.builtIn
        c.models.append(.init(id: "us.anthropic.claude-fable-5-2-v1*", provider: .claude, name: "Deployment",
                              prices: [.init(from: day, rates: .init(6, 31), source: page, checked: day)]))
        c.rates.append(.init(.claude, id, included: 3, credits: 4, source: page, checked: day))
        #expect(c.price(model: id, at: now)?.rates.output == 31)
        #expect(c.price(model: id, at: now - 86400)?.rates.output == 40)
        #expect(c.rate(.fast, model: id, provider: .claude, plan: nil, at: now)?.included == 3)
    }

    @Test func oneRowPerModelKeepsExactPrices() {
        let c = Catalogue.builtIn
        for (raw, id) in Catalogue.names { #expect(Catalogue.usageModel(raw.uppercased()).id == Catalogue.usageModel(id).id) }
        for (raw, id) in [("US.anthropic.claude-fable-5-2-v1:0", "claude-fable-5-2"), ("claude-mythos-5-2-fast[1m]", "claude-mythos-5-2"),
                          ("vertex_ai/claude-opus-4-5@20251101", "claude-opus-4-5"), ("bedrock/eu.anthropic.claude-sonnet-4-5-20250929-v1:0", "claude-sonnet-4-5"),
                          ("gemini-4-neon-tiered-high", "gemini-4-neon"), ("gpt-5.6", "gpt-5.6-sol")] {
            #expect(Catalogue.usageModel(raw).id == id)
            #expect(c.title(model: raw) == c.title(model: id) && c.price(model: raw, at: now) == c.price(model: id, at: now))
        }
        #expect(Catalogue.usageModel("gpt-5.1-codex-max").effort == nil)
        #expect(Catalogue.usageModel("claude-mythos-5-2-fast").fast)
        #expect(Catalogue.usageModel("gpt-4o-2024-05-13").id == "gpt-4o")
        #expect(c.price(model: "gpt-4o-2024-05-13", at: now)?.rates.input == 5 && c.price(model: "gpt-4o", at: now)?.rates.input == 2.5)
        for raw in ["Mystery-HIGH", "other/claude-fable-5-2", "claude-opus-4-5@20990101", "us.anthropic.claude-mythos-5-2-v9:0", "gemini-4-carbon-xhigh", "gpt-5.4-fast"] {
            #expect(Catalogue.usageModel(raw).id == raw && c.title(model: raw) == nil && c.price(model: raw, at: now) == nil)
        }
    }
    @Test(arguments: ["gemini-3.8-flash", "gemini-3.7-flash", "gemini-3.6-flash"]) func aFlashModelAtLowEffortHasItsPrice(_ id: String) {
        let c = Catalogue.builtIn, m = Catalogue.usageModel(id + "-low")
        #expect(m.id == id && m.effort == "low" && c.price(model: id + "-low", at: now) != nil && c.price(model: id + "-low", at: now) == c.price(model: id, at: now))
        #expect(c.price(model: id + "-extra-low", at: now) == nil)
    }
    @Test func aGapThatHasNoDateLeavesNothingCovered() {
        var m = UsageCoverage.Mac(id: "a", title: "A", complete: true, to: now, state: .live); let day = now - 86400
        #expect(m.covers(day, now, now: now) && m.covers(day))
        m.failed = 1; #expect(!m.covers(day, now, now: now) && !m.covers(day))
        // The newest unread chat was last written to before that day, so nothing of the day is missing.
        m.complete = false; m.from = now - 3 * 86400; #expect(m.covers(day, now, now: now) && m.covers(day) && !m.covers(now - 4 * 86400))
        m.removed = true; m.to = now - 5 * 86400; #expect(m.covers(day, now, now: now))
    }
    @Test func workWithNoPublicPriceIsNotAMissingModel() {
        let c = Catalogue.builtIn; #expect(c.title(model: "codex-auto-review") == "Codex auto-review" && c.price(model: "codex-auto-review", at: now) == nil)
        #expect(c.unknownModels(in: ["codex-auto-review", "gpt-5.3-codex-spark", "claude-nine-9"], at: now) == ["claude-nine-9"]); #expect(!c.staleness(inUse: ["codex-auto-review"], now: now).needsLook)
    }
    @Test func onlyModelsInUseGoStale() {
        let c = Catalogue.builtIn
        #expect(!c.staleness(inUse: ["claude-opus-5-6"], now: at("2027-01-25")).needsLook)
        #expect(c.staleness(inUse: ["claude-opus-5-6"], now: at("2027-01-26")).old == ["claude-opus-5-6"])
        #expect(!c.staleness(inUse: [], now: at("2028-01-01")).needsLook)
    }
}

struct CatalogueRuleTests {
    @Test(arguments: [
        model(more: #","note":"x""#), model(input: -1), model(input: 0), model(input: 1000.5), model(output: 5000),
        model(more: #","currency":"EUR""#), model(more: #","currency":null"#), model(from: "2027-02-25"), model(from: "2026-02-30"), model(from: "2019-01-01"), model(from: "today"),
        model(more: #","checked":"2026-12-28""#), model(more: #","cache_read":5"#), model(more: #","cache_write_5m":13"#),
        model(more: #","above":{"tokens":10,"input":4,"output":20}"#), model(more: #","above":{"tokens":200000,"input":4,"output":2000}"#), model(more: #","above":{"tokens":200000,"input":4,"output":20,"url":"x"}"#),
        model("claude-*"), model("claude-opus-4-*"), model("*"), model("claude/../9"), model("claude-\\u0000test"), model(String(repeating: "a", count: 81)),
        #"{"model":"claude-test-9","provider":"claude","name":"Claude\nTest","prices":[]}"#, #"{"model":"claude-test-9","provider":"claude","name":"Claude \u202eTest"}"#,
        #"{"model":"claude-test-9","provider":"claude","name":"\#(String(repeating: "a", count: 41))"}"#, #"{"model":"claude-test-9","provider":"claude","name":"https://x.example"}"#,
        #"{"model":"claude-test-9","provider":"acme","name":"X"}"#, #"{"model":"claude-test-9","name":"X"}"#, #"{"model":"claude-test-9","provider":"claude"}"#,
        #"{"model":"claude-opus-5-6","provider":"codex","name":"X"}"#, #"{"model":"claude-opus-4-5-20251101","provider":"codex","name":"X"}"#,
        #"{"model":"claude-opus-5-6","accepted":{}}"#, #"{"model":"claude-opus-5-6","proposed":[]}"#, #"{"model":7}"#,
        #"{"limit":"seven_day","title":""}"#, #"{"limit":"seven day","title":"Week"}"#, #"{"limit":"seven_day","title":"Week","url":"x"}"#, #"{"limit":"seven_day"}"#,
        #"{"panel":{"sections":["needs","ads"],"size":"compact"}}"#, #"{"panel":{"sections":["needs","needs"],"size":"compact"}}"#, #"{"panel":{"sections":["usage"],"size":"compact"}}"#, #"{"panel":{"sections":["needs"],"size":"huge"}}"#,
        #"{"vpn":{"domains":["x.example"]}}"#, #"{"path":"/tmp/x"}"#, #""text""#, "[]", "[[]]"
    ]) func refused(_ entry: String) async throws {
        let f = try Folder()
        do { _ = try await f.store.set(json(entry), source: page, by: "claude", now: now); Issue.record("accepted \(entry)") } catch let e as Failure { #expect(e.message.contains("not changed")) }
        #expect(await f.store.value == .builtIn); #expect(try f.names.isEmpty)
    }
    @Test(arguments: [
        "http://platform.claude.com/x", "https://claude.com.evil.example/x", "https://notclaude.com/x", "https://user@claude.com/x", "https://claude.com:8443/x", "https://claude.com/x?q=1", "https://openai.com/x",
        "https://evil.example/#claude.com", "file:///etc/hosts", "claude.com", "https://claude.com\\@evil.example", "https://claude.com/\n",
        "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices.json", "https://raw.githubusercontent.com/other/litellm/\(String(repeating: "a", count: 40))/x.json", "https://raw.githubusercontent.com/BerriAI/litellm/\(String(repeating: "a", count: 40))/../../../x/y"
    ]) func badSource(_ s: String) async throws {
        let f = try Folder(); let v = try json(model())
        await #expect(throws: Failure.self) { try await f.store.set(v, source: s, by: "claude", now: now) }
        #expect(try f.names.isEmpty)
    }
    @Test func goodSourcesAndNone() async throws {
        let f = try Folder(), v = try json(model())
        await #expect(throws: Failure.self) { try await f.store.set(v, source: nil, by: "claude", now: now) }
        for s in ["https://claude.com/pricing", "https://www.anthropic.com/news/x#prices", "https://raw.githubusercontent.com/BerriAI/litellm/\(String(repeating: "a", count: 40))/model_prices.json"] { try CatalogueRules.source(s, provider: .claude) }
        try CatalogueRules.source("https://ai.google.dev/pricing", provider: .antigravity); try CatalogueRules.source("https://aistudio.google.com/docs/pricing", provider: .antigravity)
    }
    @Test func tooManyAndTooBig() async throws {
        let f = try Folder(), many = "[" + (0..<500).map { model("m-test-\($0)") }.joined(separator: ",") + "]", big = JSONValue.object(["limit": "x", "title": .string(String(repeating: "a", count: 270_000))])
        let v = try json(many)
        await #expect(throws: Failure.self) { try await f.store.set(v, source: page, by: "claude", now: now) }
        await #expect(throws: Failure.self) { try await f.store.set(big, source: page, by: "claude", now: now) }
        // One bad entry stops the whole list.
        let mixed = try json("[\(model()),\(model("claude-test-8", input: -1))]")
        await #expect(throws: Failure.self) { try await f.store.set(mixed, source: page, by: "claude", now: now) }
        #expect(await f.store.value == .builtIn); #expect(try f.names.isEmpty)
    }
}

struct CatalogueStoreTests {
    @Test func aChangeAppliesAtOnceAndLasts() async throws {
        let f = try Folder(); var s: CatalogueStore? = f.store
        _ = try await s!.set(json("[\(model()),{\"limit\":\"seven_day\",\"title\":\"7 days\"},{\"panel\":{\"sections\":[\"needs\",\"macs\"],\"size\":\"compact\"}}]"), source: page, by: "claude", now: now)
        #expect(await s!.value.price(model: "claude-test-9", at: now)?.rates.input == 4); #expect(await s!.value.title(limit: "seven_day") == "7 days")
        #expect(f.store === s)
        s = nil; let again = f.store                                   // read back from the file
        #expect(await again.value.panel == CataloguePanel(sections: [.needs, .macs], size: .compact)); #expect(await again.trouble.isEmpty)
        #expect(await again.value.price(model: "claude-test-9", at: at("2026-11-30")) == nil)
        let mode = try FileManager.default.attributesOfItem(atPath: f.url.appending(path: "catalogue.json").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let r = try #require(try await again.history().first)
        #expect(r.by == "claude" && !r.owner && r.changes.count == 3 && r.changes.allSatisfy { $0.before == nil })
        #expect(try await again.set(json(#"{"limit":"seven_day","title":"7 days"}"#), source: nil, by: "codex", now: now) == nil)
    }
    @Test func aNewPriceKeepsTheOldOne() async throws {
        let f = try Folder(), s = f.store
        _ = try await s.set(json(#"{"model":"claude-opus-5-6","prices":[{"from":"2026-12-24","input":5,"output":25}]}"#), source: page, by: "claude", now: now)
        let c = await s.value
        #expect(c.price(model: "claude-opus-5-6", at: at("2026-12-22"))?.rates.input == 4 && c.price(model: "claude-opus-5-6", at: now)?.rates.input == 5)
        #expect(c.price(model: "claude-opus-5-6", at: now)?.checked == day && c.title(model: "claude-opus-5-6") == "Claude Opus 5.6")
    }
    @Test func moreThanThreeTimesWaitsForTheOwner() async throws {
        let f = try Folder(), s = f.store, id = "claude-opus-5-6"
        func set(_ i: Double, _ o: Double, from: String = "2026-12-25", more: String = "") async throws { _ = try await s.set(json(#"{"model":"\#(id)","prices":[{"from":"\#(from)","input":\#(i),"output":\#(o)\#(more)}]}"#), source: page, by: "claude", now: now) }
        try await set(12, 60); #expect(await s.value.price(model: id, at: now)?.rates.input == 12)          // exactly three times is allowed
        try await set(20, 60); #expect(await s.value.price(model: id, at: now)?.rates.input == 12)          // small steps do not add up
        var m = try #require(await s.value.model(id)); let p = try #require(m.proposed?.first); #expect(p.rates.input == 20)
        await #expect(throws: Failure.self) { try await s.accept("p_nothing") }
        let r = try await s.accept(m.proposalID(p), now: now)
        #expect(r.owner && r.by == "owner"); m = try #require(await s.value.model(id)); #expect(m.price(at: now)?.rates.input == 20 && m.proposed == nil && m.accepted == p)
        try await set(1, 60, from: "2026-12-26"); #expect(await s.value.price(model: id, at: now)?.rates.input == 20)       // and down
        try await set(20, 60, more: #","above":{"tokens":200000,"input":70,"output":90}"#); #expect(await s.value.price(model: id, at: now)?.above == nil)   // a dear second step counts
    }
    @Test func aNewIdCannotSlipPastThePriceOfItsPrefix() async throws {
        let f = try Folder(), s = f.store
        for _ in 0..<2 { _ = try await s.set(json(#"{"model":"claude-opus-4-5-20251101","name":"Opus","prices":[{"from":"2026-12-25","input":90,"output":90}]}"#), source: page, by: "claude", now: now) }
        #expect(await s.value.price(model: "claude-opus-4-5-20251101", at: now)?.rates.input == 5)
        // A model the app never shipped is held to the first price it was given.
        for i in [1.0, 2.9, 8.0] { _ = try await s.set(json(model(input: i)), source: page, by: "claude", now: now) }
        #expect(await s.value.price(model: "claude-test-9", at: now)?.rates.input == 2.9)
    }
    @Test func undoIsAChangeToo() async throws {
        let f = try Folder(), s = f.store
        await #expect(throws: Failure.self) { try await s.undo(nil, by: "claude") }
        let a = try #require(try await s.set(json(#"{"limit":"seven_day","title":"One"}"#), source: nil, by: "claude", now: now)), b = try #require(try await s.set(json(#"{"limit":"seven_day","title":"Two"}"#), source: nil, by: "claude", now: now))
        await #expect(throws: Failure.self) { try await s.undo(a.id, by: "codex", now: now) }        // changed again since
        let u = try await s.undo(nil, by: "codex", now: now); #expect(u.undoes == b.id); #expect(await s.value.title(limit: "seven_day") == "One")
        _ = try await s.undo(nil, by: "codex", now: now); #expect(await s.value.title(limit: "seven_day") == "Week")
        await #expect(throws: Failure.self) { try await s.undo(nil, by: "codex", now: now) }
        #expect(try await s.history().count == 4)
        let all = try await s.history(); #expect(all.map(\.what) == ["undo", "undo", "set", "set"])
        _ = try await s.undo(all[0].id, by: "codex", now: now); #expect(await s.value.title(limit: "seven_day") == "One")      // an undo can be undone
    }
    @Test func onlyTheOwnerUndoesTheOwner() async throws {
        let f = try Folder(), s = f.store
        let r = try #require(try await s.set(json(#"{"limit":"seven_day","title":"Mine"}"#), source: nil, by: "owner", owner: true, now: now))
        do { _ = try await s.undo(r.id, by: "claude"); Issue.record("undone") } catch let e as Failure { #expect(e.code == .ownerOnly) }
        _ = try await s.undo(r.id, by: "owner", owner: true, now: now); #expect(await s.value == .builtIn)
    }
    @Test(arguments: ["{ broken", #"{"schema":"catalogue/0","entries":{}}"#, "[]", ""]) func aBadFileIsKept(_ text: String) async throws {
        let f = try Folder(); try Data(text.utf8).write(to: f.url.appending(path: "catalogue.json"))
        let s = f.store; #expect(await s.value == .builtIn); #expect(await s.trouble["file"] != nil)
        let kept = try #require(try f.names.first { $0.hasPrefix("catalogue.json.bad-") }); #expect(try Data(contentsOf: f.url.appending(path: kept)) == Data(text.utf8))
        _ = try await s.set(json(model()), source: page, by: "claude", now: now); #expect(try f.names.contains("catalogue.json") && f.names.contains(kept))
    }
    @Test func oneBadEntryDoesNotTakeTheGoodOnes() async throws {
        let f = try Folder(), text = #"{"schema":"catalogue/1","entries":{"limit:seven_day":{"at":"2026-12-26T00:00:00Z","by":"claude","owner":false,"limit":{"limit":"seven_day","title":"7 days"}},"limit:week":{"at":"2026-12-26T00:00:00Z","by":"claude","owner":false,"limit":{"limit":"other","title":"X"}}}}"#
        try Data(text.utf8).write(to: f.url.appending(path: "catalogue.json"))
        let s = f.store; #expect(await s.value.title(limit: "seven_day") == "7 days"); #expect(await s.value.title(limit: "week") == "Week")
        #expect(try f.names.contains { $0.hasPrefix("catalogue.json.bad-") })
    }
}

struct CatalogueSyncTests {
    @Test func theNewestEntryWinsBothWays() async throws {
        let f = try Folder(), g = try Folder(), a = f.store, b = g.store
        _ = try await a.set(json(#"[{"limit":"seven_day","title":"Old"},{"limit":"five_hour","title":"Five"}]"#), source: nil, by: "claude", now: now)
        _ = try await b.set(json(#"{"limit":"seven_day","title":"New"}"#), source: nil, by: "codex", now: now.addingTimeInterval(60))
        let later = now.addingTimeInterval(120)
        for _ in 0..<2 { try await a.merge(b.shared(), from: "b", now: later); try await b.merge(a.shared(), from: "a", now: later) }
        #expect(await a.value.title(limit: "seven_day") == "New"); #expect(await a.value == b.value); #expect(await b.value.title(limit: "five_hour") == "Five")
        #expect(try await b.merge(a.shared(), from: "a", now: later) == nil)
        // An undo travels as well.
        _ = try await b.undo(nil, by: "codex", now: later.addingTimeInterval(5)); try await a.merge(b.shared(), from: "b", now: later.addingTimeInterval(9))
        #expect(await a.value.title(limit: "seven_day") == "Week")
    }
    @Test func aFastClockDoesNotWinForEver() async throws {
        let f = try Folder(), s = f.store
        let far = try json(#"{"schema":"catalogue/1","entries":{"limit:week":{"at":"2030-01-01T00:00:00Z","by":"claude","owner":false,"limit":{"limit":"week","title":"Far"}}}}"#)
        try await s.merge(far, from: "b", now: now); #expect(await s.value.title(limit: "week") == "Far")
        _ = try await s.set(json(#"{"limit":"week","title":"Here"}"#), source: nil, by: "claude", now: now.addingTimeInterval(60)); #expect(await s.value.title(limit: "week") == "Here")
    }
    @Test func theRulesHoldOnArrival() async throws {
        let f = try Folder(), g = try Folder(), a = f.store, b = g.store
        func price(_ i: Double, _ src: String = page) -> String { #"{"from":"2026-12-25","input":\#(i),"output":20,"currency":"USD","source":"\#(src)","checked":"2026-12-26"}"# }
        func sent(_ p: String, owner: Bool = false) throws -> JSONValue { try json(#"{"schema":"catalogue/1","entries":{"model:claude-opus-5-6":{"at":"2026-12-26T09:00:00Z","by":"claude","owner":\#(owner),"model":{"model":"claude-opus-5-6","provider":"claude","name":"Claude Opus 5.6","prices":[\#(p)]}}}}"#) }
        for bad in try [sent(price(-4)), sent(price(4, "https://evil.example/x")), json(#"{"schema":"catalogue/9","entries":{}}"#), json("7")] {
            #expect(try await a.merge(bad, from: "b", now: now) == nil); #expect(await a.value == .builtIn); #expect(await a.trouble["b"] != nil)
        }
        try await a.merge(sent(price(40)), from: "b", now: now)
        #expect(await a.value.price(model: "claude-opus-5-6", at: now)?.rates.input != 40); #expect(await a.value.model("claude-opus-5-6")?.proposed?.first?.rates.input == 40)
        // What the owner accepted on one Mac counts on the other.
        _ = try await b.set(json(#"{"model":"claude-opus-5-6","prices":[{"from":"2026-12-25","input":40,"output":20}]}"#), source: page, by: "claude", now: now)
        let m = try #require(await b.value.model("claude-opus-5-6")); _ = try await b.accept(m.proposalID(m.proposed![0]), now: now.addingTimeInterval(5))
        try await a.merge(b.shared(), from: "b", now: now.addingTimeInterval(9)); #expect(await a.value.price(model: "claude-opus-5-6", at: now)?.rates.input == 40)
    }
}

/// What is kept when two Macs, two agents or a full disk get in each other's way.
struct CatalogueKeepingTests {
    private let opus = "claude-opus-5-6"
    private func price(_ i: Double, _ o: Double, from: String, id: String = "claude-opus-5-6") throws -> JSONValue { try json(#"{"model":"\#(id)","prices":[{"from":"\#(from)","input":\#(i),"output":\#(o)}]}"#) }
    private func both(_ a: CatalogueStore, _ b: CatalogueStore, _ t: Double) async throws { for _ in 0..<2 { try await a.merge(b.shared(), from: "b", now: now + t); try await b.merge(a.shared(), from: "a", now: now + t) } }

    @Test func twoMacsChangeOneModelAndBothChangesStay() async throws {
        let f = try Folder(), g = try Folder(), a = f.store, b = g.store
        _ = try await a.set(price(5, 25, from: "2026-12-21"), source: page, by: "claude", now: now); _ = try await b.set(price(6, 30, from: "2026-12-25"), source: page, by: "codex", now: now + 60)
        _ = try await b.set(json(#"{"model":"claude-opus-5-6","name":"Opus five"}"#), source: nil, by: "codex", now: now + 70)
        try await both(a, b, 100)
        for s in [a, b] { let c = await s.value; #expect(c.price(model: opus, at: at("2026-12-21"))?.rates.input == 5); #expect(c.price(model: opus, at: now)?.rates.input == 6); #expect(c.title(model: opus) == "Opus five") }
        #expect(await a.value == b.value); #expect(try await a.merge(b.shared(), from: "b", now: now + 101) == nil)
        // Taking one of them back leaves the other, here and there.
        let mine = try #require(try await a.history().last); #expect(mine.what == "set"); _ = try await a.undo(mine.id, by: "claude", now: now + 200); try await both(a, b, 300)
        for s in [a, b] { let c = await s.value; #expect(c.price(model: opus, at: at("2026-12-21"))?.rates.input == 4); #expect(c.price(model: opus, at: now)?.rates.input == 6) }
    }
    /// Setting a value again counts as newer than somebody else's older change.
    @Test func whatIsPutBackLaterWins() async throws {
        let f = try Folder(), g = try Folder(), a = f.store, b = g.store
        _ = try await a.set(price(5, 25, from: "2026-12-25"), source: page, by: "claude", now: now); try await both(a, b, 5)
        let r = try #require(try await b.set(price(6, 30, from: "2026-12-25"), source: page, by: "codex", now: now + 10)); _ = try await b.undo(r.id, by: "codex", now: now + 20)
        _ = try await a.set(price(7, 35, from: "2026-12-25"), source: page, by: "claude", now: now + 15); try await both(a, b, 30)
        #expect(await a.value.price(model: opus, at: now)?.rates.input == 5); #expect(await a.value == b.value)
    }
    /// The installed version sends a whole model with one date.
    @Test func aWholeModelFromAnOlderVersionIsMerged() async throws {
        let f = try Folder(), a = f.store; _ = try await a.set(price(5, 25, from: "2026-12-21"), source: page, by: "claude", now: now)
        func sent(_ i: Double, _ from: String, _ t: String) throws -> JSONValue { try json(#"{"schema":"catalogue/1","entries":{"model:claude-opus-5-6":{"at":"\#(t)","by":"codex","owner":false,"model":{"model":"claude-opus-5-6","provider":"claude","name":"Claude Opus 5.6","prices":[{"from":"\#(from)","input":\#(i),"output":20,"currency":"USD","source":"\#(page)","checked":"2026-12-26"}]}}}}"#) }
        try await a.merge(sent(6, "2026-12-25", "2026-12-26T13:00:00Z"), from: "b", now: now + 7200)
        #expect(await a.value.price(model: opus, at: now)?.rates.input == 6); #expect(await a.value.price(model: opus, at: at("2026-12-21"))?.rates.input == 5)
        // There, an undo puts the whole model back. It does not reach what was changed here later.
        _ = try await a.set(price(7, 25, from: "2026-12-24"), source: page, by: "claude", now: now + 7300)
        try await a.merge(json(#"{"schema":"catalogue/1","entries":{"model:claude-opus-5-6":{"at":"2026-12-26T14:01:00Z","by":"codex","owner":false}}}"#), from: "b", now: now + 9000)
        #expect(await a.value.price(model: opus, at: now)?.rates.input == 7); #expect(await a.value.price(model: opus, at: at("2026-12-21"))?.rates.input == 4)
    }
    @Test func aFieldNobodyKnowsIsRefusedAndTheRestIsKept() async throws {
        let f = try Folder(), good = #""limit:five_hour":{"at":"2026-12-26T00:00:00Z","by":"claude","owner":false,"limit":{"limit":"five_hour","title":"Five"}}"#
        let odd = [#""limit:seven_day":{"at":"2026-12-26T00:00:00Z","by":"claude","owner":false,"limt":{"limit":"seven_day","title":"X"}}"#, #""model:claude-opus-5-6":{"at":"2026-12-26T00:00:00Z","by":"claude","owner":false,"modle":{}}"#, #""limit:week":{"at":"2026-12-26T00:00:00Z","by":"claude","owner":false,"limit":{"limit":"week","title":"W","colour":"red"}}"#].joined(separator: ",")
        let text = #"{"schema":"catalogue/1","entries":{\#(good),\#(odd)}}"#; try Data(text.utf8).write(to: f.url.appending(path: "catalogue.json"))
        let s = f.store; #expect(await s.value.title(limit: "five_hour") == "Five"); #expect(await s.trouble["file"]?.contains("3 of its entries") == true)
        let kept = try #require(try f.names.first { $0.contains(".bad-") }); #expect(try Data(contentsOf: f.url.appending(path: kept)) == Data(text.utf8))
        let g = try Folder(), other = g.store; try await other.merge(json(text), from: "b", now: now); #expect(await other.value.title(limit: "five_hour") == "Five"); #expect(await other.trouble["b"]?.hasPrefix("3 ") == true)
    }
    @Test func theRestOfAPartlyBadFileIsStillThereNextTime() async throws {
        let f = try Folder(); var s: CatalogueStore? = f.store; _ = try await s!.set(json(#"[{"limit":"five_hour","title":"Five"},{"limit":"week","title":"W"}]"#), source: nil, by: "claude", now: now); try await s!.setAuto(false, now: now); s = nil
        for n in ["catalogue.json", "catalogue.later.json"] { let u = f.url.appending(path: n); try Data(String(decoding: Data(contentsOf: u), as: UTF8.self).replacingOccurrences(of: "\"title\" : \"W\"", with: "\"title\" : 7").utf8).write(to: u) }
        s = f.store; #expect(await s!.value.title(limit: "five_hour") == "Five"); #expect(await s!.trouble["file"] != nil); let bad = try f.names.filter { $0.contains(".bad-") }; #expect(bad.count == 2); s = nil
        s = f.store; #expect(await s!.value.title(limit: "five_hour") == "Five"); #expect(await s!.trouble["file"] == nil); #expect(await !s!.auto.on); #expect(try f.names.filter { $0.contains(".bad-") } == bad)
    }
    /// The owner's choice cannot be known, so the check stays off until it is made again.
    @Test func anUnreadableSwitchIsOff() async throws {
        let f = try Folder(); try Data(#"{"schema":"catalogue/1","entries":{},"auto":{"on":"no"}}"#.utf8).write(to: f.url.appending(path: "catalogue.json"))
        let s = f.store; #expect(await !s.checksPrices); #expect(await s.trouble["file"]?.contains("so that check is off") == true); try await s.setAuto(true, now: now); #expect(await s.checksPrices)
    }

    @Test(arguments: WholeFile.Step.allCases) func aFullDiskChangesNothing(_ step: WholeFile.Step) async throws {
        let f = try Folder(), s = f.store; _ = try await s.set(json(#"{"limit":"week","title":"One"}"#), source: nil, by: "claude", now: now); let was = try f.names.map { try Data(contentsOf: f.url.appending(path: $0)) }
        let v = try json(#"{"limit":"week","title":"Two"}"#)
        await WholeFile.$breaks.withValue(step) { await #expect(throws: (any Error).self) { try await s.set(v, source: nil, by: "claude", now: now + 5) }; await #expect(throws: (any Error).self) { try await s.setAuto(false, now: now + 6) } }
        #expect(await s.value.title(limit: "week") == "One"); #expect(await s.auto.on); #expect(try f.names.map { try Data(contentsOf: f.url.appending(path: $0)) } == was)
        _ = try await s.set(v, source: nil, by: "claude", now: now + 9); #expect(try await s.history().count == 2)
    }
    @Test func halfALineOfHistorySpoilsNothingAfterIt() async throws {
        let f = try Folder(), s = f.store, past = f.url.appending(path: "catalogue-history.jsonl"), v = try json(#"{"limit":"week","title":"Two"}"#); _ = try await s.set(json(#"{"limit":"week","title":"One"}"#), source: nil, by: "claude", now: now)
        await CatalogueStore.$historyBreaks.withValue(true) { await #expect(throws: (any Error).self) { try await s.set(v, source: nil, by: "claude", now: now + 5) } }
        #expect(await s.value.title(limit: "week") == "One"); #expect(try await s.history().count == 1); #expect(await s.trouble["history"] == nil); #expect(try f.names.count == 3)
        // Half a line that an earlier version left.
        let h = try FileHandle(forWritingTo: past); try h.seekToEnd(); try h.write(contentsOf: Data(#"{"id":"c_half"#.utf8)); try h.close()
        let r = try #require(try await s.set(v, source: nil, by: "claude", now: now + 9)); #expect(try await s.history().map(\.id).first == r.id); #expect(try await s.history().count == 2)
    }
    /// The helper stopped after the history and before the file.
    @Test func aChangeThatWasNeverSavedIsNotInTheHistory() async throws {
        let f = try Folder(), past = f.url.appending(path: "catalogue-history.jsonl"); var s: CatalogueStore? = f.store; _ = try await s!.set(json(#"{"limit":"week","title":"One"}"#), source: nil, by: "claude", now: now); s = nil
        let d = try Data(contentsOf: past), full = try Data(contentsOf: f.url.appending(path: "catalogue.later.json")); try (d + d.dropLast(40)).write(to: past)
        try Data(#"{"length":\#(d.count),"mark":"0"}"#.utf8).write(to: f.url.appending(path: "catalogue-history.pending"))
        s = f.store; #expect(try await s!.history().count == 1); #expect(await s!.trouble.isEmpty); #expect(try Data(contentsOf: past) == d); #expect(try Data(contentsOf: f.url.appending(path: "catalogue.later.json")) == full); #expect(try !f.names.contains { $0.hasSuffix("pending") })
    }

    @Test func anEarlierChangeCanBeUndoneWhileALaterOneStands() async throws {
        let f = try Folder(), s = f.store, id = "claude-test-9"
        let a = try #require(try await s.set(json(model()), source: page, by: "claude", now: now)), b = try #require(try await s.set(price(5, 25, from: "2026-12-20", id: id), source: page, by: "claude", now: now)), c = try #require(try await s.set(price(6, 30, from: "2026-12-24", id: id), source: page, by: "claude", now: now))
        _ = try await s.undo(b.id, by: "claude", now: now); let v = await s.value; #expect(v.price(model: id, at: at("2026-12-21"))?.rates.input == 4); #expect(v.price(model: id, at: now)?.rates.input == 6)
        await #expect(throws: Failure.self) { try await s.undo(a.id, by: "claude", now: now) }                                  // the later price still needs the model
        _ = try await s.undo(c.id, by: "claude", now: now); _ = try await s.undo(a.id, by: "claude", now: now); #expect(await s.value == .builtIn)
    }
    @Test func twoTurnsInOneSecondKeepTheirOrder() async throws {
        let f = try Folder(), g = try Folder(), a = f.store, b = g.store
        try await a.setAuto(false, now: now); try await b.merge(a.shared(), from: "a", now: now + 1); #expect(await !b.auto.on)
        try await a.setAuto(true, now: now + 0.4); try await b.merge(a.shared(), from: "a", now: now + 1); #expect(await b.auto.on)
        // Each turned it another way in the same second: off, on both.
        let c = try Folder().store, d = try Folder().store; try await c.setAuto(true, now: now); try await d.setAuto(false, now: now); try await both(c, d, 3); #expect(await !c.auto.on); #expect(await !d.auto.on)
    }

    @Test func twoPricesNeverShareAnId() throws {
        func p(_ i: Double) -> ModelPrice { ModelPrice(from: day, rates: .init(i, 20), source: page, checked: day) }
        let m = try #require(Catalogue.builtIn.model(opus)); #expect(m.proposalID(p(1.23456)) != m.proposalID(p(1.23457))); #expect(m.proposalID(p(4)) == m.proposalID(p(4)) && m.proposalID(p(4)).count == 34)
        #expect(CatalogueRules.words(p(1.23456)).contains("$1.23456 in")); #expect(CatalogueRules.words(p(0.75)).contains("$0.75 in"))
    }
    /// The order in which prices are sent makes no difference, and a price before a later one is held to it as well.
    @Test func aJumpBeforeALaterPriceWaits() async throws {
        let f = try Folder(), g = try Folder(), a = f.store, b = g.store, l = [#"{"from":"2026-12-10","input":10,"output":30}"#, #"{"from":"2026-12-20","input":25,"output":60}"#]
        for (s, o) in [(a, l), (b, l.reversed())] { _ = try await s.set(json(#"{"model":"claude-test-9","provider":"claude","name":"T","prices":[{"from":"2026-12-01","input":9,"output":30},\#(o.joined(separator: ","))]}"#), source: page, by: "claude", now: now) }
        #expect(await a.value == b.value); #expect(await a.value.price(model: "claude-test-9", at: now)?.rates.input == 25)
        _ = try await a.set(price(5, 30, from: "2026-12-05", id: "claude-test-9"), source: page, by: "claude", now: now); #expect(await a.value.price(model: "claude-test-9", at: at("2026-12-06"))?.rates.input == 5)
        _ = try await a.set(price(4, 30, from: "2026-12-15", id: "claude-test-9"), source: page, by: "claude", now: now); #expect(await a.value.price(model: "claude-test-9", at: at("2026-12-16"))?.rates.input == 10); #expect(await a.value.model("claude-test-9")?.proposed?.map(\.rates.input) == [4])
    }
}

/// What the two public lists may settle.
struct CatalogueListTests {
    private func read(_ a: [String: ListFigure], _ b: [String: ListFigure]) -> PriceReading { func k(_ d: [String: ListFigure]) -> [String: ListFigure] { Dictionary(uniqueKeysWithValues: d.map { (PriceReading.key(.claude, $0), $1) }) }; return PriceReading(litellm: k(a), modelsDev: k(b)) }
    private func find(_ c: Catalogue, _ r: PriceReading, _ id: String, used: [String] = []) -> PriceFinding.Verdict? { PriceFinding.all(r, in: c, used: used, now: now).first { $0.id == id }?.verdict }
    private func price(_ i: Double, _ o: Double, _ from: String, cache: Double? = nil) -> ModelPrice { ModelPrice(from: Day(from)!, rates: .init(i, o, cache), source: page, checked: Day("2026-12-20")!) }
    private func only(_ m: CatalogueModel) -> Catalogue { Catalogue(models: [m], limits: [], panel: .init()) }

    @Test func twoListsThatDifferSettleNothing() {
        // Ours has no cache price, so neither differs from ours. They differ from each other.
        let c = only(.init(id: "claude-test-9", provider: .claude, name: "T", prices: [price(4, 20, "2026-12-01")])), v = find(c, read(["claude-test-9": ListFigure(.init(4, 20, 0.4))], ["claude-test-9": ListFigure(.init(4, 20, 0.2))]), "claude-test-9")
        guard case .wait(let l)? = v else { Issue.record("\(String(describing: v))"); return }; #expect(l.map(\.rates.cacheRead) == [0.4, 0.2])
    }
    /// Both agree on input and output. Only one says what a cache read costs, or they say different things about it.
    @Test func aCachePriceFromOneListIsLeftOut() {
        let id = "claude-new-9", none = Catalogue(models: [], limits: [], panel: .init()), step = { (r: Double?) in LongRates(tokens: 200_000, rates: .init(4, 15, r)) }
        for (a, b) in [(ListFigure(.init(2, 10, 0.2), above: step(0.4)), ListFigure(.init(2, 10), above: step(nil))), (ListFigure(.init(2, 10), above: step(nil)), ListFigure(.init(2, 10, 0.2), above: step(0.4)))] {
            guard case .apply(let p)? = find(none, read([id: a], [id: b]), id, used: [id]) else { Issue.record("not applied"); continue }
            #expect(p.rates == .init(2, 10) && p.above?.rates == .init(4, 15))
            let c = CataloguePrices(only(.init(id: id, provider: .claude, name: "T", prices: [p]))); #expect(c.price(.cacheRead, model: id, provider: .claude, at: now, inputTokens: 1) == nil && c.price(.newInput, model: id, provider: .claude, at: now, inputTokens: 200_001) == 4)
        }
        let two = ListFigure(.init(2, 10, 0.2), above: step(0.4)); guard case .apply(let p)? = find(none, read([id: two], [id: two]), id, used: [id]) else { Issue.record("not applied"); return }; #expect(p.rates.cacheRead == 0.2 && p.above?.rates.cacheRead == 0.4)
        guard case .wait? = find(none, read([id: two], [id: ListFigure(.init(2, 10, 0.1), above: step(0.4))]), id, used: [id]) else { Issue.record("two different cache prices were settled"); return }
    }
    @Test func aGapInOurPriceIsNotConfirmedAndIsFilledOnlyByBoth() {
        let id = "claude-test-9", with = ListFigure(.init(4, 20, 0.4)), without = ListFigure(.init(4, 20)); var p = price(4, 20, "2026-12-01"); let page = only(.init(id: id, provider: .claude, name: "T", prices: [p]))
        #expect(find(page, read([id: with], [id: without]), id) == .agrees)                                                          // one list alone adds nothing
        guard case .wait(let l)? = find(page, read([id: with], [id: with]), id) else { Issue.record("an official page's gap was filled without asking"); return }; #expect(l.map(\.rates) == [.init(4, 20, 0.4)])
        p.basis = .firstSeen; p.source = PriceList.litellm.address; let ours = only(.init(id: id, provider: .claude, name: "T", prices: [p]))
        guard case .apply(let n)? = find(ours, read([id: with], [id: with]), id) else { Issue.record("not filled"); return }; #expect(n.rates == .init(4, 20, 0.4) && n.from == Day(now))
        // And the other way round: a cache price of ours that neither list has was not checked.
        let full = only(.init(id: id, provider: .claude, name: "T", prices: [price(4, 20, "2026-12-01", cache: 0.4)])); func f(_ a: ListFigure, _ b: ListFigure) -> Bool { PriceFinding.all(read([id: a], [id: b]), in: full, used: [], now: now)[0].confirms }
        #expect(f(with, without) && f(without, with) && !f(without, without))
    }
    @Test func aPriceForALaterDayStaysOnItsDay() {
        let c = only(.init(id: "claude-test-9", provider: .claude, name: "T", prices: [price(4, 20, "2026-12-01"), price(5, 25, "2027-01-01")])), f = ListFigure(.init(5, 25), changed: day)
        #expect(find(c, read(["claude-test-9": f], ["claude-test-9": f]), "claude-test-9") == .known)
        // A cache price that we do not hold is not known.
        let g = ListFigure(.init(5, 25, 0.5), changed: day); #expect(find(c, read(["claude-test-9": g], ["claude-test-9": g]), "claude-test-9") != .known)
    }
    @Test func aPriceFirstSeenInTheListsNeedsBothToChangeAgain() {
        var p = price(4, 20, "2026-12-01"); p.basis = .firstSeen; p.source = PriceList.litellm.address
        let c = only(.init(id: "claude-test-9", provider: .claude, name: "T", prices: [p])), new = ListFigure(.init(5, 25), changed: day), old = ListFigure(.init(5, 25))
        if case .apply? = find(c, read(["claude-test-9": new], ["claude-test-9": new]), "claude-test-9") {} else { Issue.record("not applied") }
        if case .apply? = find(c, read(["claude-test-9": new], ["claude-test-9": old]), "claude-test-9") { Issue.record("applied with one date") }
    }
    @Test func aPrefixIsOnePriceOnlyWhenEveryModelUnderItIs() {
        let c = only(.init(id: "claude-test-9*", provider: .claude, name: "T", prices: [price(4, 20, "2026-12-01")])), four = ListFigure(.init(4, 20)), five = ListFigure(.init(5, 25))
        #expect(find(c, read(["claude-test-9-a": four, "claude-test-9-b": four], ["claude-test-9-a": four]), "claude-test-9*") == .agrees)
        #expect(find(c, read(["claude-test-9": four, "claude-test-9-b": five], ["claude-test-9": four]), "claude-test-9*") == .missing)       // the short name does not speak for all of them
        #expect(find(c, read(["claude-test-9-a": four], ["claude-test-9-b": four]), "claude-test-9*") == .missing)                          // nothing in common
        // The one in use is looked at by itself.
        let r = read(["claude-test-9-a": four, "claude-test-9-b": five], ["claude-test-9-a": four, "claude-test-9-b": five]); #expect(find(c, r, "claude-test-9-a", used: ["claude-test-9-a"]) == .agrees); #expect(find(c, r, "claude-test-9-b", used: ["claude-test-9-a"]) == nil)
    }
}

/// The version installed before this one, dffaa77, must be able to take over and hand back.
struct CatalogueOlderVersionTests {
    private func set(_ s: CatalogueStore, _ v: String, _ t: Double = 0) async throws { _ = try await s.set(json(v), source: page, by: "claude", now: now + t) }
    private func panel(_ s: String) -> String { #"{"panel":\#(s)}"# }

    @Test func itReadsWhatThisVersionWrites() async throws {
        let f = try Folder(), s = f.store, u = f.url.appending(path: "catalogue.json")
        try await set(s, "[\(model()),\(panel(#"{"sections":["needs","today","agents","usage","macs","sync"],"size":"compact","rows":{"usage":4},"hidden":{"macs":["air"]}}"#))]")
        try await set(s, #"{"stale":{"id":"old-thing","kind":"command","provider":"claude","match":["/old-thing"],"why":"Removed.","removed":true}}"#); try await s.setAuto(false, now: now)
        let o = try Old.catalogue(u, today: day); #expect(o.entries["model:claude-test-9"]?.model?.prices.first?.rates.input == 4); #expect(o.entries["panel"]?.panel == .init(sections: [.needs, .macs, .usage], size: .compact)); #expect(o.entries.keys.sorted() == ["model:claude-test-9", "panel"]); #expect(!o.auto.on)
        #expect(await s.value.stale.contains { $0.id == "old-thing" }); #expect(await s.trouble.isEmpty)
    }
    @Test func goingBackTwiceLosesNothing() async throws {
        let f = try Folder(), u = f.url.appending(path: "catalogue.json"); var s: CatalogueStore? = f.store
        try await set(s!, "[\(model()),\(panel(#"{"sections":["needs","usage","agents","today"],"rows":{"usage":4},"hidden":{"macs":["air"]}}"#))]")
        try await set(s!, ##"{"panel":{"colours":{"codex":"#ABCDEF"}}}"##)
        let was = await s!.value; s = nil
        // The older version runs and changes nothing.
        _ = try Old.catalogue(u, today: day); s = f.store; #expect(await s!.value == was); s = nil
        // It runs again. An agent adds a price, the owner turns the check off and hides a section.
        _ = try Old.catalogue(u, today: day) { f, auto in
            f.entries["model:claude-test-9"]!.model!.prices.append(ModelPrice(from: Day("2026-12-24")!, rates: .init(6, 30), source: page, checked: day)); f.entries["model:claude-test-9"]!.at = now + 100
            f.entries["panel"]!.panel!.size = .compact; f.entries["panel"]!.at = now + 100; f.entries["limit:week"] = .init(at: now + 100, by: "owner", owner: true, limit: CatalogueLimit("week", "Seven")); auto.on = false; auto.onAt = now + 100
        }
        s = f.store; let c = await s!.value; #expect(c.price(model: "claude-test-9", at: at("2026-12-10"))?.rates.input == 4); #expect(c.price(model: "claude-test-9", at: now)?.rates.input == 6)
        var p = was.panel; p.size = .compact; #expect(c.panel == p); #expect(c.title(limit: "week") == "Seven"); #expect(await !s!.auto.on); #expect(await s!.trouble.isEmpty)
        // Only the section it changed is changed.
        s = nil; _ = try Old.catalogue(u, today: day) { f, _ in f.entries["panel"]!.panel!.sections = [.needs, .vpn]; f.entries["panel"]!.at = now + 200 }
        s = f.store; #expect(await s!.value.panel.rows["usage"] == 4); #expect(await s!.value.panel.hidden == ["macs": ["air"]]); #expect(await s!.value.panel.sections == [.needs, .vpn]); #expect(await !s!.auto.on)
        #expect(await s!.value.panel.colours?["codex"] == "#ABCDEF")
        #expect(try !f.names.contains { $0.contains(".bad-") }); #expect(try Old.catalogue(u, today: day).entries.count == 3)
    }
    /// The row in the menu bar and its order last over a restart, and through an older version that changes something else.
    @Test func theRowInTheMenuBarLasts() async throws {
        let f = try Folder(), u = f.url.appending(path: "catalogue.json"); var s: CatalogueStore? = f.store
        try await set(s!, #"{"panel":{"sections":["needs","usage"],"chart":{"strip":{"items":["face","used claude ring week","cpu","cpu mini bar"],"two_lines":true,"coloured":true}}}}"#)
        let row = await s!.value.panel.strip; #expect(row?.items == [.init(.face), .init(.used, of: "claude", look: .ring, window: .week), .init(.cpu), .init(.cpu, of: "mini", look: .bar)] && row?.twoLines == true && row?.coloured == true)
        s = nil; s = f.store; #expect(await s!.value.panel.strip == row); s = nil
        _ = try Old.catalogue(u, today: day) { f, _ in f.entries["panel"]!.panel!.size = .compact; f.entries["panel"]!.at = now + 100 }
        s = f.store; #expect(await s!.value.panel.strip == row); #expect(await s!.value.panel.size == .compact)
        // Another choice about the menu leaves it alone, and it goes with one word.
        try await set(s!, #"{"panel":{"sections":["needs","macs"]}}"#); #expect(await s!.value.panel.strip == row)
        try await set(s!, #"{"panel":{"chart":{"strip":null}}}"#); #expect(await s!.value.panel.strip == nil)
    }
    /// One entry the older version cannot read used to lose it the whole catalogue.
    @Test func aCopyThatDidNotGetThereIsMadeAgain() async throws {
        let f = try Folder(), u = f.url.appending(path: "catalogue.json"); var s: CatalogueStore? = f.store; try await set(s!, model()); let was = await s!.value; s = nil
        try FileManager.default.removeItem(at: u); s = f.store; #expect(await s!.value == was); #expect(try Old.catalogue(u, today: day).entries.count == 1); s = nil
        // The full file is lost: what the older version could read is still there.
        try Data("{ broken".utf8).write(to: f.url.appending(path: "catalogue.later.json")); s = f.store; #expect(await s!.value == was); #expect(await s!.trouble["file"] != nil); #expect(try f.names.contains { $0.hasPrefix("catalogue.later.json.bad-") })
    }
    @Test func theSectionsInAnotherOrderAreAChoice() throws {
        let mine = try Wire.decode(CataloguePanel.self, from: json(#"{"sections":["needs","vpn","usage","graph","macs","awake","storage","backups"],"size":"comfortable"}"#)); #expect(mine != CataloguePanel()); #expect(mine.sections.prefix(2) == [.needs, .vpn])
    }
}

struct CataloguePanelTests {
    private func read(_ s: String) throws -> CataloguePanel { try Wire.decode(CataloguePanel.self, from: json(s)) }
    @Test func anOldLayoutKeepsWhatItReallyShowed() throws {
        #expect(try read(#"{"sections":["needs","usage","graph","macs","awake","storage","vpn","backups"],"size":"comfortable"}"#) == CataloguePanel(sections: [.needs, .usage, .agents, .macs, .history, .graph, .awake]))
        let mine = try read(#"{"sections":["needs","macs","usage","vpn","storage"],"size":"compact"}"#)
        #expect(mine.colours == nil && Wire.value(mine)["colours"] == nil)
        #expect(mine.sections == [.needs, .agents, .macs, .usage, .today, .history, .vpn, .sync] && mine.size == .compact && mine.group == .account)
        #expect(try Wire.decode(CataloguePanel.self, from: Wire.value(mine)) == mine)
    }
    /// The History line comes once. Taken away, it stays away. Nothing else in a layout somebody made is touched.
    @Test func historyIsAddedOnce() throws {
        let was = try read(#"{"sections":["needs","agents","usage","macs","awake"],"size":"compact","limits":"left","icon":"usage","rows":{"macs":2},"hidden":{"macs":["air"]}}"#)
        #expect(was == CataloguePanel(sections: [.needs, .agents, .usage, .macs, .history, .awake], size: .compact, icon: .usage, limits: .left, rows: ["macs": 2], hidden: ["macs": ["air"]], group: .account))
        let gone = try was.changed(by: json(#"{"sections":["needs","agents","usage","macs","awake"]}"#)), kept = try Wire.decode(CataloguePanel.self, from: Wire.value(gone)); #expect(kept == gone && !kept.shows(.history))
        let plain = try read(#"{"sections":["needs","usage","agents","macs","graph","awake"],"size":"compact","limits":"used","icon":"activity","rows":{"agents":3}}"#); #expect(plain.group == nil && plain.shows(.awake) && plain.shows(.history))
    }
    @Test func theArrangementIsAChoiceOfItsOwn() throws {
        var p = CataloguePanel(); #expect(p.grouped(macs: 3) == .mac && p.grouped(macs: 1) == .account && p.grouped(macs: 0) == .account)
        p = try p.changed(by: json(#"{"group":"account"}"#)); #expect(p.grouped(macs: 3) == .account && p.preset == .simple); #expect(try Wire.decode(CataloguePanel.self, from: Wire.value(p)) == p)
        #expect(try p.changed(by: json(#"{"size":"compact"}"#)).group == .account); #expect(try p.changed(by: json(#"{"group":null}"#)).group == nil); #expect(try p.changed(by: json(#"{"group":"auto"}"#)).group == nil)
        #expect(try p.changed(by: CataloguePanel().edit) == CataloguePanel())
        p.group = .mac; p.sections = [.needs, .usage]; #expect(p.grouped(macs: 3) == .account)      // no Macs to list them under
    }
    @Test func chartColoursTravelWithTheLayout() throws {
        let p = CataloguePanel(colours: ["claude": "#0123AF", "account:codex/0123456789": "#000000"])
        #expect(try Wire.decode(CataloguePanel.self, from: Wire.value(p)) == p)
        #expect(try CataloguePanel(colours: ["codex": "#FFFFFF"]).changed(by: p.edit) == p)
        #expect(p.applying(.limits).colours == p.colours && p.preset == .simple)
        let n = try p.changed(by: json(##"{"colours":{"claude":null,"antigravity":"#FFFFFF"}}"##))
        #expect(n.colours == ["account:codex/0123456789": "#000000", "antigravity": "#FFFFFF"])
        #expect(try n.changed(by: CataloguePanel().edit) == CataloguePanel())
        #expect(try n.changed(by: json(#"{"colours":null}"#)).colours == nil)
    }
    @Test func onlyValidChartColoursAreKept() throws {
        let p = CataloguePanel()
        for key in ["Claude", "unknown", "account:", "account:a@b", "account:a b", "account:" + String(repeating: "x", count: 81)] {
            for value: JSONValue in ["#ABCDEF", .null] {
                #expect(throws: Failure.self) { try p.changed(by: .object(["colours": .object([key: value])])) }
            }
        }
        for value: JSONValue in ["#abc123", "123456", "#ABC", "#11223344", "#01234G", "#123456\n", 1] {
            #expect(throws: Failure.self) { try p.changed(by: .object(["colours": .object(["codex": value])])) }
        }
        let full = Dictionary(uniqueKeysWithValues: (0..<64).map { ("account:codex/\($0)", "#ABCDEF") })
        let n = try p.changed(by: .object(["colours": Wire.value(full)]))
        #expect(n.colours == full)
        #expect(throws: Failure.self) { try n.changed(by: .object(["colours": .object(["claude": "#111111"])])) }
    }
    @Test func clearingAColourCanBeUndoneAfterReopening() async throws {
        let f = try Folder()
        var s: CatalogueStore? = f.store
        _ = try await s!.set(json(##"{"panel":{"size":"compact","colours":{"claude":"#AABBCC"}}}"##), source: nil, by: "codex", now: now)
        let clear = try #require(try await s!.set(json(#"{"panel":{"colours":{"claude":null}}}"#), source: nil, by: "codex", now: now + 1))
        #expect(await s!.value.panel.colours == nil)
        s = nil
        let again = f.store
        let undo = try await again.undo(clear.id, by: "codex", now: now + 2)
        #expect(undo.undoes == clear.id)
        #expect(await again.value.panel == CataloguePanel(size: .compact, colours: ["claude": "#AABBCC"]))
    }
    /// The graph goes the same way as the colours: older Macs lose nothing, and switching it off reaches the others.
    @Test func theGraphNeverCostsAnOlderMacTheLayout() async throws {
        func set(_ s: CatalogueStore, _ v: String, _ t: Double) async throws { _ = try await s.set(json(v), source: nil, by: "codex", now: now + t) }
        let fa = try Folder(), fb = try Folder(), a = fa.store; var b: CatalogueStore? = fb.store
        try await set(a, #"{"panel":{"size":"compact","chart":{"kind":"week","macs":"this"}}}"#, 0); let want = CataloguePanel(size: .compact, chart: .init(.week, macs: .this)); #expect(await a.value.panel == want)
        let full = await a.shared(); #expect(full["entries"]?["panel"]?["panel"]?["chart"] == nil && full["colours"]?["chart"]?["kind"] == "week")
        try await b!.merge(full, from: "a", now: now + 5); #expect(await b!.value.panel == want); b = nil; b = fb.store; #expect(await b!.value.panel == want)
        // One that knows the colours but no graph passes the colours on without it: what was chosen here stays.
        guard case .object(var o) = full, case .object(var c)? = o["colours"] else { Issue.record("nothing beside the entry"); return }
        c["chart"] = nil; o["colours"] = .object(c); try await b!.merge(.object(o), from: "old", now: now + 6); #expect(await b!.value.panel == want)
        // Words of a later version cost only the graph.
        c["chart"] = .object(["kind": "clouds"]); o["colours"] = .object(c); let f = try Folder(), later = f.store; try await later.merge(.object(o), from: "new", now: now + 6); #expect(await later.value.panel.size == .compact); #expect(await later.value.panel.chart == nil)
        try await set(a, #"{"panel":{"chart":null}}"#, 30); #expect(await a.value.panel.chart == nil); try await b!.merge(await a.shared(), from: "a", now: now + 40); #expect(await b!.value.panel == CataloguePanel(size: .compact))
    }
    @Test func theUsageChartTravelsBesideTheLayout() async throws {
        let fa = try Folder(), fb = try Folder(), a = fa.store, b = fb.store
        _ = try await a.set(json(#"{"panel":{"size":"compact","usageChart":"bars"}}"#), source: nil, by: "codex", now: now)
        let full = await a.shared()
        #expect(full["entries"]?["panel"]?["panel"]?["usageChart"] == nil)
        try await b.merge(full, from: "a", now: now + 1)
        let panel = await b.value.panel
        #expect(panel.usageChart == .bars && panel.size == .compact && panel.applying(.simple).usageChart == .bars)
        #expect(try CataloguePanel().changed(by: panel.edit) == panel)
        #expect(throws: Failure.self) { try panel.changed(by: json(#"{"usageChart":"unknown"}"#)) }
        _ = try await a.set(json(#"{"panel":{"usageChart":null}}"#), source: nil, by: "codex", now: now + 20)
        try await b.merge(await a.shared(), from: "a", now: now + 25)
        #expect(await b.value.panel == CataloguePanel(size: .compact))
    }
    @Test func aGraphIsChangedOneChoiceAtATime() throws {
        let p = CataloguePanel(chart: .init(.cost, .days30)); #expect(try p.changed(by: json(#"{"chart":{"by":"project"}}"#)).chart == .init(.cost, .days30, by: .project)); #expect(try p.changed(by: json(#"{"size":"compact"}"#)).chart == p.chart)
        #expect(try CataloguePanel().changed(by: p.edit) == p); #expect(try p.changed(by: CataloguePanel().edit).chart == nil); #expect(p.applying(.limits).chart == p.chart)
        for bad in [#"{"chart":{"kind":"clouds"}}"#, #"{"chart":{"size":1}}"#, #"{"chart":"week"}"#] { #expect(throws: (any Error).self) { try p.changed(by: json(bad)) } }
        let q = try #require(PanelChart(.tokens, .days30, macs: .this).query(zone: "UTC")); #expect(q.mac == "me" && q.lines == true && !q.compare); #expect(PanelChart(.cost, by: .total).query(zone: "UTC")?.compare == true)
    }
    /// c2e454b4 refuses an entry with a field it does not know, so the colours travel and are saved beside the layout.
    @Test func coloursNeverCostAnOlderMacTheLayout() async throws {
        func set(_ s: CatalogueStore, _ v: String, _ t: Double) async throws { _ = try await s.set(json(v), source: nil, by: "codex", now: now + t) }
        /// What a Mac on that version passes on: the entries it could read, and nothing beside them.
        func older(_ v: JSONValue) throws -> JSONValue { guard case .object(var o) = v else { return v }; #expect(o["entries"]?["panel"]?["panel"]?["colours"] == nil); o["colours"] = nil; return .object(o) }
        let fa = try Folder(), fb = try Folder(), fc = try Folder(), a = fa.store, b = fb.store; var c: CatalogueStore? = fc.store
        try await set(a, ##"{"panel":{"size":"compact","colours":{"claude":"#AABBCC"}}}"##, 0); let want = await a.value.panel, full = await a.shared(), bare = try older(full)
        let saved = try Wire.decoder().decode(JSONValue.self, from: Data(contentsOf: fa.url.appending(path: "catalogue.later.json"))); #expect(saved["entries"]?["panel"]?["panel"]?["size"] == "compact" && saved["entries"]?["panel"]?["panel"]?["colours"] == nil)
        try await b.merge(full, from: "a", now: now + 5); #expect(await b.value.panel == want); #expect(await b.trouble.isEmpty)
        // First through the older one, then from the one that chose them. Back again it takes nothing away.
        try await c!.merge(bare, from: "old", now: now + 5); #expect(await c!.value.panel.size == .compact); #expect(await c!.value.panel.colours == nil); let poor = await c!.shared()
        try await a.merge(poor, from: "c", now: now + 5); #expect(await a.value.panel == want); try await a.merge(bare, from: "old", now: now + 5); #expect(await a.value.panel == want)
        try await c!.merge(full, from: "a", now: now + 6); #expect(await c!.value.panel == want); c = nil; c = fc.store; #expect(await c!.value.panel == want)
        // The older one changes the layout: the colours here stay.
        guard case .object(var o) = bare, case .object(var es)? = o["entries"], case .object(var e)? = es["panel"], case .object(var p)? = e["panel"] else { Issue.record("no panel"); return }
        p["size"] = "comfortable"; e["panel"] = .object(p); e["at"] = Wire.value(now + 10); es["panel"] = .object(e); o["entries"] = .object(es)
        try await a.merge(.object(o), from: "old", now: now + 20); #expect(await a.value.panel.size == .comfortable); #expect(await a.value.panel.colours == want.colours)
        // Taking them off reaches the others.
        try await set(a, #"{"panel":{"colours":null}}"#, 30); try await b.merge(await a.shared(), from: "a", now: now + 40); #expect(await b.value.panel.colours == nil); #expect(await b.value.panel == a.value.panel)
    }
    /// A new Mac has the seven-day graph of tokens by provider. Switched off, it stays off after a restart and beside another Mac, until somebody restores the menu.
    @Test func aNewAndARestoredMenuHaveTheTokenGraph() async throws {
        let f = try Folder(); var s: CatalogueStore? = f.store; let graph = [PanelChart(.tokens, .days7, by: .provider)]
        #expect(await s!.value.panel.charts == graph)
        _ = try await s!.set(json(#"{"panel":{"chart":{"kind":"off"},"size":"compact"}}"#), source: nil, by: "owner", owner: true, now: now)
        #expect(await s!.value.panel.charts.isEmpty); s = nil; s = f.store; #expect(await s!.value.panel.charts.isEmpty)
        let fb = try Folder(), other = fb.store; try await other.merge(await s!.shared(), from: "a", now: now + 1); #expect(await other.value.panel.charts.isEmpty)
        // Another choice does not bring it back, and a preset leaves it as it was chosen.
        _ = try await s!.set(json(#"{"panel":{"limits":"left"}}"#), source: nil, by: "owner", owner: true, now: now + 2); #expect(await s!.value.panel.charts.isEmpty)
        for p in CataloguePanel.Preset.allCases { let now = await s!.value.panel.applying(p); #expect(now.charts.isEmpty) }
        _ = try await s!.set(json(#"{"panel":{"preset":"reset"}}"#), source: nil, by: "owner", owner: true, now: now + 3)
        #expect(await s!.value.panel == CataloguePanel()); #expect(await s!.value.panel.charts == graph)
    }
    /// The order of the accounts travels beside the graph: it survives a restart, another Mac and another graph, and a layout without it is as it was.
    @Test func theOrderOfTheAccountsIsKeptAndShared() async throws {
        let f = try Folder(), s = f.store; #expect(await s.value.panel.sort == nil)
        _ = try await s.set(json(#"{"panel":{"order":{"usage":["codex/b","claude/a"]},"chart":{"sort":"closest"}}}"#), source: nil, by: "owner", owner: true, now: now)
        var p = await f.store.value.panel; #expect(p.sort == .closest && p.order["usage"] == ["codex/b", "claude/a"] && p.charts == [PanelChart()])
        let fb = try Folder(), other = fb.store; try await other.merge(await s.shared(), from: "a", now: now + 1); #expect(await other.value.panel.sort == .closest)
        p.charts = [.init(.week, style: .rings), .init(.cpu)]; #expect(p.sort == .closest && p.charts.count == 2); p.charts = []; #expect(p.sort == .closest)
        #expect(try p.changed(by: json(#"{"chart":{"sort":"own"}}"#)).sort == .own && p.changed(by: json(#"{"chart":{"sort":null}}"#)).sort == nil && p.changed(by: json(#"{"limits":"left"}"#)).sort == .closest)
        #expect(throws: (any Error).self) { try p.changed(by: json(#"{"chart":{"sort":"loudest"}}"#)) }
    }
    @Test func onlyWhatWasSentChanges() throws {
        var p = CataloguePanel(); p.hidden = ["macs": ["air"]]
        let n = try p.changed(by: json(#"{"limits":"left","rows":{"usage":4}}"#)); #expect(n.limits == .left && n.rows == ["agents": 3, "usage": 4] && n.hidden == p.hidden && n.sections == p.sections)
        let r = try n.changed(by: json(#"{"rows":{"usage":null},"hidden":{"macs":null}}"#)); #expect(r.rows == ["agents": 3] && r.hidden.isEmpty)
        let l = try n.changed(by: json(#"{"preset":"limits"}"#)); #expect(l.preset == .limits && l.limits == .left && l.hidden == p.hidden)
        #expect(try l.changed(by: json(#"{"preset":"reset"}"#)) == CataloguePanel())
        #expect(try l.changed(by: CataloguePanel().edit) == CataloguePanel())          // a whole layout clears what it does not name
    }
    @Test(arguments: [#"{}"#, #"{"sections":["macs"]}"#, #"{"sections":["needs","macs","macs"]}"#, #"{"rows":{"agents":0}}"#, #"{"rows":{"agents":7}}"#, #"{"rows":{"needs":3}}"#, #"{"hidden":{"usage":["someone@example.com"]}}"#, #"{"order":{"macs":["a","a"]}}"#, #"{"icon":"cat"}"#, #"{"group":"tool"}"#, #"{"colour":"red"}"#])
    func aBadLayoutIsRefused(_ s: String) throws { let v = try json(s); #expect(throws: Failure.self) { try CataloguePanel().changed(by: v) } }
}
