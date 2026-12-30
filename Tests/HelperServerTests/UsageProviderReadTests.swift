import Foundation
import HelperCore
@testable import HistoryKit
import Testing
@testable import HelperServer

struct UsageProviderReadTests {
    private func router(_ r: Rig) -> Router {
        var services = r.services
        services.history = HistoryEngine(r.ctx, roots: [], usage: [], home: r.folder.path, rest: 0)
        return Router(hub: r.hub, ctx: r.ctx, services: services)
    }

    @Test func providersAndBoundsTravelTogether() async throws {
        let r = try await Rig(); defer { r.done() }
        let x = router(r)
        var ask = UsageYear.Ask()
        let zone = try #require(TimeZone(identifier: "Europe/London"))
        #expect(ask.args(zone: zone) == ["zone": "Europe/London"])
        ask.providers = [.codex, .claude, .codex]
        ask.from = try Date("2025-03-30T00:00:00Z", strategy: .iso8601)
        ask.to = try Date("2025-03-30T23:00:00Z", strategy: .iso8601)
        let args = ask.args(zone: zone)
        #expect(args["providers"] == .array(["claude", "codex"]) && args["provider"] == nil)
        #expect(args["from"] == "2025-03-30T00:00:00Z" && args["to"] == "2025-03-30T23:00:00Z")
        var reportArgs = args
        reportArgs["range"] = "custom"; reportArgs["mac"] = "mini"; reportArgs["by"] = "day"
        let report = try await x.usageReport(reportArgs)
        #expect(report.query.providers == [.claude, .codex] && report.bars.count == 1)
        ask.from = report.from; ask.to = report.to; ask.mac = "mini"
        let answer = try await x.usageYear(ask.args(zone: zone))
        let y = try Wire.decode(UsageYear.self, from: #require(answer.data))
        #expect(y.from == report.from && y.to == report.to && y.length == 1)
        ask.from = ask.from?.addingTimeInterval(0.5)
        #expect(try ask.args().date("from") == ask.from)
        let config = await r.ctx.config.value
        let q = try await x.usageQuery(["providers": .array(["codex", "claude", "codex"])], [], config, Date())
        #expect(q.provider == nil && q.providers == [.claude, .codex])
        #expect(try Wire.decode(UsageQuery.self, from: Wire.value(q)) == q)
        ask.providers = [.codex]
        #expect(ask.args()["provider"] == "codex" && ask.args()["providers"] == nil)
        let single = try await x.usageQuery(["providers": .array(["codex"])], [], config, Date())
        let old = try await x.usageQuery(["provider": "codex"], [], config, Date())
        #expect(single == old && Wire.value(old)["providers"] == nil)
    }

    @Test func namedAndOpenPeriodsReachThePresent() async throws {
        let r = try await Rig(); defer { r.done() }
        let x = router(r), start = Date(timeIntervalSinceNow: -7200).ISO8601Format()
        let earliest = Date(timeIntervalSinceNow: -1)
        let open = try await x.usageYear(["from": .string(start), "zone": "UTC"])
        let y = try Wire.decode(UsageYear.self, from: #require(open.data))
        #expect(y.from.ISO8601Format() == start && y.to >= earliest && y.to <= Date())
        for (range, n) in [("today", 1), ("7d", 7), ("30d", 30), ("90d", 90)] {
            let answer = try await x.usageYear(["range": .string(range), "zone": "UTC"])
            let period = try Wire.decode(UsageYear.self, from: #require(answer.data))
            #expect(period.length == n)
        }
    }

    @Test func invalidSelectionsNeverBroadenTheRead() async throws {
        let r = try await Rig(); defer { r.done() }
        let x = router(r)
        func refused(_ verb: String, _ args: Args) async {
            let a = await x.answer(Request(verb: verb, args: args, caller: Caller(agent: "claude", pid: 1)), peer: Rig.agent)
            #expect(a.error?.code == .usage, "\(verb) \(args)")
        }
        for verb in ["usage", "usage-year"] {
            for value: JSONValue in [.array([]), "claude,codex", .array(["other"]), .array(["codex", 1])] {
                await refused(verb, ["providers": value])
            }
            await refused(verb, ["provider": "codex", "providers": .array(["claude", "antigravity"])])
        }
        let a: JSONValue = "2024-01-01T00:00:00Z", b: JSONValue = "2024-01-02T00:00:00Z"
        for bad: Args in [
            ["to": b], ["from": a, "to": a], ["from": b, "to": a], ["from": "bad"],
            ["from": "2020-01-01T00:00:00Z", "to": b], ["from": "2100-01-01T00:00:00Z"],
            ["year": 2024, "from": a], ["weeks": 1, "from": a], ["range": "custom"],
            ["range": "7d", "from": a], ["range": "today", "weeks": 2]
        ] { await refused("usage-year", bad) }
    }
}
