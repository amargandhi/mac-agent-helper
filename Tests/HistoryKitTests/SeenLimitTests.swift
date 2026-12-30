import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Made-up session lines in the shape Codex writes.
private func stamp(_ ago: Double) -> String { Date().addingTimeInterval(-ago).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
private func limits(_ time: String, _ used: String, resets: Int = 1_900_000_000, more: String = "", info: String = "null") -> String {
    #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","info":\#(info),"rate_limits":{"limit_id":"codex","limit_name":null,"primary":{"used_percent":\#(used),"window_minutes":300,"resets_at":1899000000},"secondary":{"used_percent":40.5,"window_minutes":10080,"resets_at":\#(resets)},"credits":{"has_credits":true,"unlimited":false,"balance":"12.50"},"plan_type":"pro"\#(more)}}}"#
}
struct SeenLimitTests {
    private func rows(_ m: UsageMac) async throws -> [(at: Double, body: SeenLimit, text: String)] {
        try await m.context.db.run("SELECT * FROM usage_seen_limit ORDER BY at").map { r in (r["at"]!.double!, try JSONDecoder().decode(SeenLimit.self, from: Data(r["body"]!.string!.utf8)), r["body"]!.string!) }
    }
    @Test func theNewestFigureIsKeptAndOnlyFigures() async throws {
        let m = try await UsageMac(folderName: "codex:default")
        try m.write([meta("c1", stamp(500)), limits(stamp(400), "3.0"), limits(stamp(300), "9"), "{\"type\":\"event_msg\",\"payload\":{\"type\":\"agent_message\",\"message\":\"private words\"}}"]); try await m.count()
        var r = try await rows(m); #expect(r.count == 1 && r[0].body.primary == .init(usedPercent: 9, windowDurationMins: 300, resetsAt: 1_899_000_000))
        #expect(r[0].body.secondary?.usedPercent == 40.5 && r[0].body.credits == .init(hasCredits: true, unlimited: false))
        #expect(!r[0].text.contains("12.50") && !r[0].text.contains("private"), "no amounts of money, no words")
        // More of the same chat, and an older chat read later.
        try m.append(limits(stamp(100), "11") + "\n"); try m.write([meta("c2", stamp(900)), limits(stamp(800), "2")], "b.jsonl"); try await m.count()
        r = try await rows(m); #expect(r.count == 1 && r[0].body.primary?.usedPercent == 11)
        // Another reset is another account, or a new week: both are kept, and UsageKit chooses.
        try m.append(limits(stamp(50), "1", resets: 1_900_300_000) + "\n"); try await m.count(); #expect(try await rows(m).count == 2)
    }
    /// The day's figures are for now. What they were when they changed is kept for good, as numbers only.
    @Test func changesAreKeptForGood() async throws {
        let m = try await UsageMac(folderName: "codex:default"); func kept() async throws -> [Double?] { try await m.context.db.run("SELECT used1 FROM limit_codex ORDER BY at").map { $0["used1"]?.double } }
        try m.write([meta("c1", stamp(9 * 86400)), limits(stamp(9 * 86400), "5")]); try await m.count(); #expect(try await rows(m).isEmpty); #expect(try await kept() == [5])
        for (n, used) in [(800.0, "5"), (700, "6"), (600, "6"), (500, "7")] { try m.append(limits(stamp(n), used) + "\n"); try await m.count() }
        #expect(try await kept() == [5, 6, 7]); #expect(try await m.context.db.run("SELECT * FROM limit_codex").allSatisfy { !"\($0)".contains("12.50") })
    }
    @Test func copiedAndBrokenFiguresAreLeftOut() async throws {
        let m = try await UsageMac(folderName: "codex:default"), t = stamp(60)
        try m.write([meta("f1", t, fork: "c1"), limits(t, "77")]); try m.write([meta("c3", stamp(3 * 86400)), limits(stamp(3 * 86400), "5")], "old.jsonl")
        try m.write([meta("c4", stamp(60)), #"{"timestamp":"\#(stamp(50))","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":null},"secondary":null}}}"#], "none.jsonl")
        try await m.count(); #expect(try await rows(m).isEmpty)
    }
    @Test func countingIsNotChanged() async throws {
        let m = try await UsageMac(folderName: "codex:default")
        try m.write([meta("c1", "2026-05-01T09:00:00Z"), turn("2026-05-01T09:00:01Z"), total("2026-05-01T09:00:02Z", [100, 40, 0, 10, 2]), limits("2026-05-01T09:00:03Z", "8", info: #"{"total_token_usage":{"input_tokens":150,"cached_input_tokens":40,"output_tokens":15,"reasoning_output_tokens":3}}"#)])
        let t = try await m.total(); #expect(t.output == 15); #expect(t.newInput == 110); #expect(t.cacheRead == 40)
    }
}
