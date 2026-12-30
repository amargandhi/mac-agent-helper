import Foundation
import Testing
@testable import HelperCore

struct CatalogueRateTests {
    private let now = Day("2026-12-27")!.start, page = "https://learn.chatgpt.com/docs/pricing#speed-multipliers"
    private let model = "gpt-6.3-astra"

    @Test func seedAndChanges() throws {
        let c = Catalogue.builtIn, book = CataloguePrices(c)
        #expect(c.rates.count == 26 && Set(c.rates.map(\.id)).count == 26)
        for r in c.rates { try CatalogueRules.check(r, today: Day(now)) }
        #expect(book.rate(.fast, model: model, provider: .codex, plan: nil, at: now)?.included == 2)
        #expect(book.rate(.fast, model: "unknown", provider: .codex, plan: nil, at: now) == nil)
        #expect(book.rate(.fast, model: "claude-opus-5-5[1m]", provider: .claude, plan: nil, at: now)?.included == 0)
        func team(_ d: String) -> Double? { c.rate(.fast, model: model, provider: .codex, plan: "TEAM", at: Day(d)!.start)?.included }
        #expect(team("2026-12-31") == 1 && team("2027-01-02") == 2)
        let change = Day("2027-03-01")!.start + 28_800
        func credits(_ d: Date) -> Double? { book.rate(.ultrafast, model: "gpt-6.2-astra", provider: .codex, plan: nil, at: d)?.credits }
        #expect(credits(change - 1) == 3 && credits(change) == 6)
        #expect(book.rateChanges(from: now, to: change + 1) == [Day("2027-01-01")!.start + 28_800, Day("2027-01-04")!.start, change])
        #expect(book.rateChanges(from: change - 1, to: change).isEmpty)
    }

    @Test func namesAndPriority() {
        var c = Catalogue.builtIn
        func add(_ id: String, _ n: Double, _ from: Date? = nil, plans: [String]? = nil) {
            c.rates.append(.init(.codex, id, included: n, credits: nil, plans: plans, from: from, source: page, checked: Day(now)))
        }
        let name = "GPT-5.4-mini-2026-03-17"
        func figure() -> Double? { c.rate(.fast, model: name, provider: .codex, plan: "team", at: now)?.included }
        add("gpt-5.4-m*", 3); add("gpt-5.4*", 4); #expect(figure() == 3)
        add("gpt-5.4-mini", 2); #expect(figure() == 2)
        add(name.lowercased(), 5); #expect(figure() == 5)
        add(name.lowercased(), 6, now, plans: ["team"]); add(name.lowercased(), 7, now - 1, plans: ["team"])
        add(name.lowercased(), 8, now); #expect(figure() == 6)
    }

    @Test func offerAndSpeed() {
        let end = Day("2027-01-04")!.start, before = end - 60
        var c = Catalogue.builtIn
        c.rates.append(.init(.claude, "claude-test-9", included: 3, credits: nil, source: "https://claude.com", checked: Day(now)))
        let b = CataloguePrices(c)
        for plan in ["max", "claude_max", "MAX_20x", "claude-max", "Claude Max"] { #expect(b.offer(.claude, plan: plan, at: before)?.included == 0.5) }
        #expect(b.offer(.claude, plan: "max", at: end) == nil)
        #expect(b.offer(.claude, plan: "free", at: before) == nil)
        #expect(b.offer(.claude, plan: nil, at: before) == nil)
        #expect(b.use(fast: true, model: "claude-test-9", provider: .claude, plan: "max", at: before) == 1.5)
        #expect(b.use(fast: false, model: "claude-test-9", provider: .claude, plan: "max", at: before) == 0.5)
    }

    @Test func changesToFiguresCount() throws {
        var c = Catalogue.builtIn
        let mark = CataloguePrices(c).rateMark
        c.rates[0].checked = Day(now - 86400)
        #expect(CataloguePrices(c).rateMark == mark)
        c.rates.reverse(); c.rates[0].source = "https://claude.com"
        #expect(CataloguePrices(c).rateMark == mark)
        c.rates[0].included = 0.75
        #expect(CataloguePrices(c).rateMark != mark)
        c.rates[0].off = true
        #expect(CataloguePrices(c).rateChanges(from: now, to: Day("2027-01-06")!.start) == [Day("2027-01-01")!.start + 28_800])
        guard case .object(var old) = Wire.value(c) else { Issue.record(); return }
        old["rates"] = nil
        #expect(try Wire.decode(Catalogue.self, from: .object(old)).rates.isEmpty)
    }

    @Test func setSyncAndUndo() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), other = root.appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = CatalogueStore.at(root), b = CatalogueStore.at(other)
        func older() throws -> String { try String(contentsOf: root.appending(path: "catalogue.json"), encoding: .utf8) }
        let plans = (1...12).map { JSONValue.string("long_plan_\($0)") }
        var fields: [String: JSONValue] = ["model": .string(model), "provider": "codex", "speed": "fast", "included": 3, "plans": .array(plans), "from": "2026-12-27", "until": "2027-01-01T08:00:00Z"]
        func edit(_ fields: [String: JSONValue]) -> JSONValue { .object(["rate": .object(fields)]) }
        let revision = try await a.set(edit(fields), source: page, by: "codex", now: now)
        let change = try #require(revision?.changes.first), r = try #require(change.after.rate)
        #expect(change.key == "rate:" + r.id && change.key.utf8.count > 90)
        #expect(Text.safe(change.key, max: 512) == change.key && change.after.forOlder == nil)
        #expect(r.from == now && r.checked == Day(now) && r.source == page)
        #expect(try !older().contains("rate:"))
        try await b.merge(a.shared(), from: "a", now: now)
        #expect(await b.value.rates.contains(r))
        fields["included"] = 4
        _ = try await a.set(edit(fields), source: page, by: "codex", now: now + 1)
        _ = try await a.undo(nil, by: "codex", now: now + 2)
        #expect(await a.value.rates.contains(r))
        _ = try await a.undo(revision?.id, by: "codex", now: now + 3)
        try await b.merge(a.shared(), from: "a", now: now + 4)
        #expect(await b.value.rates == Catalogue.builtIn.rates)
        #expect(try !older().contains("rate:"))
    }

    @Test func refused() {
        let base: [String: JSONValue] = ["model": .string(model), "provider": "codex", "speed": "fast", "included": 2]
        let bad: [String: JSONValue] = ["extra": .null, "gain": 21, "credits": 0, "included": -1, "plans": .array(["pro", "pro"]), "speed": "any", "source": "https://claude.com", "from": "2020-00-01"]
        for (k, v) in bad {
            var o = base; o[k] = v
            #expect(throws: Failure.self) { try CatalogueRules.edit(.object(["rate": .object(o)]), source: page, today: Day(now)) }
        }
    }
}
