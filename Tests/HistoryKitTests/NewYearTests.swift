import Foundation
import HelperCore
import Testing
@testable import HistoryKit

@Suite struct NewYearChat {
    private func parse(_ reset: String) -> UsageParser {
        var parser = UsageParser(state: UsageState(tool: .codex), path: "/example/a.jsonl", places: UsagePlaces())
        let line = """
        {"timestamp":"2026-12-31T23:59:00Z","type":"event_msg","payload":{"type":"token_count",
        "rate_limits":{"secondary":{"used_percent":88,"window_minutes":10080,"resets_at":\(reset)}}}}
        """.replacingOccurrences(of: "\n", with: "")
        Array(line.utf8).withUnsafeBufferPointer { parser.line(UsageBytes(p: $0.baseAddress!, end: $0.count)) }
        return parser
    }

    // The tally is saved before the wall-clock check that filters future chat lines from seen.
    @Test(arguments: [1_798_761_599, 1_798_761_601])
    func weeklyReset(_ seconds: Int) throws {
        let parser = parse(String(seconds))
        let rows = try #require(parser.tally.resets)
        let at = 1_798_761_540.0
        #expect(rows == [[at, Double(seconds), at]])
        #expect(RunTally.reset(in: rows, at: at) == Double(seconds))
        #expect(RunTally.reset(in: rows, at: Double(seconds)) == nil)
    }

    @Test(arguments: ["01-01T03:00:00Z", "2027-01-01T03:00:00"])
    func incomplete(_ text: String) {
        let parser = parse("\"\(text)\"")
        #expect(parser.tally.resets == nil)
    }

    @Test func paceReadingsSpanMidnight() async throws {
        let mac = try await UsageMac(folderName: "codex:default")
        let now = at("2027-01-01T00:15:00Z"), end = at("2027-01-02T00:15:00Z")
        let w = LimitWindow(id: "week", title: "Week", usedPercent: 40, resetsAt: end, durationSeconds: 604_800)
        let ask = PaceAsk(account: "codex/a", aliases: nil, provider: .codex, plan: nil,
                          windows: [w], readAt: now, agentsWorking: nil)
        for t in [now - 1800, now] { try await mac.context.db.record("usage/codex/a/week", 40, at: t) }
        let result = try await mac.engine.paceFacts([ask], prices: CataloguePrices(.builtIn), now: now)
        let facts = try #require(result[ask.account]?.first)
        #expect(facts.readings.map(\.at) == [now - 1800, now])
        #expect(facts.resetsAt?.timeIntervalSince(now) == 86400)
    }
}
