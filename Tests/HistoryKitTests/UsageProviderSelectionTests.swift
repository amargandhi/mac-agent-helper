import Foundation
import HelperCore
import Testing
@testable import HistoryKit

struct UsageProviderSelectionTests {
    private let now = at("2026-05-10T12:00:00Z"), peers = ["two": "Two"]
    private let prices = FakePrices(models: ["amber": [(at("2026-01-01T00:00:00Z"), [1, 1, 1, 1, 1])]], step: nil)

    private func sample() async throws -> UsageMac {
        let m = try await UsageMac()
        func row(_ key: Int, _ time: String, _ provider: Int, _ chat: Int, _ tokens: Int) -> String {
            let stamp = Int(at(time).timeIntervalSince1970 * 1000)
            return "\(key) \(stamp) \(provider) 3 -1 \(chat) \(chat) -1 1 0 0 0 0 0 \(tokens) 0"
        }
        // Antigravity first appears too late for a comparison. The two other providers have both periods.
        let rows = [
            row(1, "2026-05-01T10:00:00Z", 0, 4, 2), row(2, "2026-05-01T11:00:00Z", 1, 5, 3),
            row(3, "2026-05-03T00:00:00Z", 0, 6, 10), row(4, "2026-05-03T10:30:00Z", 1, 5, 20),
            row(5, "2026-05-03T10:40:00Z", 2, 7, 40), row(6, "2026-05-04T10:30:00Z", 1, 5, 7),
            row(7, "2026-05-05T00:00:00Z", 1, 8, 999)
        ]
        var page = UsagePage(book: "book", names: ["claude", "codex", "antigravity", "amber", "old", "blue", "red", "green", "late"],
                             rows: rows.joined(separator: "\n"), next: rows.count, more: false, coverage: .init(id: "two", title: "Two", complete: true, to: now))
        page.totals = [
            ToolTotal(chat: "red", began: at("2026-05-03T00:00:00Z"), until: at("2026-05-03T00:10:00Z"),
                      models: [.init(name: "amber", tokens: .init(output: 15))])
        ]
        try await m.engine.addUsage(page, from: "two", now: now)
        return m
    }

    private func query(_ providers: [Provider]) -> UsageQuery {
        var q = UsageQuery(.custom, from: at("2026-05-03T00:00:00Z"), to: at("2026-05-05T00:00:00Z"), by: .provider, mac: "two", zone: "UTC")
        q.providers = providers; q.lines = true
        return q
    }

    @Test func requestsAndSavedHoursGiveTheSameSelection() async throws {
        let m = try await sample(), q = query([.codex, .claude, .codex])
        let unsummed = try await m.report(q, prices: prices, macs: peers, now: now)
        let late = try await m.report(query([.codex, .antigravity]), macs: peers, now: now)
        #expect(late.previous == nil)
        try await m.engine.usageCounter().store.sumHours(me: m.id)
        var edge = query([.codex, .antigravity]); edge.to = at("2026-05-03T10:40:00Z")
        let beforeFirstUse = try await m.report(edge, macs: peers, now: now)
        #expect(beforeFirstUse.total.tokens.total == 20 && beforeFirstUse.previous != nil)
        let r = try await m.report(q, prices: prices, macs: peers, now: now)
        #expect(r.query.provider == nil && r.query.providers == [.claude, .codex])
        #expect(r.total.tokens.total == 42 && r.total.requests == 3 && r.total.chats == 2)
        #expect(unsummed.total == r.total && unsummed.rows == r.rows)
        #expect(unsummed.previous == r.previous)
        #expect(r.rows.map(\.id) == ["codex", "claude"] && r.rows.map(\.figures.requests) == [2, 1])
        #expect(r.lines?.map(\.id) == r.rows.map(\.id))
        #expect(r.outside?.figures.tokens.total == 5 && r.outsideIncluded == true)
        #expect(r.previous?.figures.tokens.total == 5 && r.previous?.figures.chats == 2)
        #expect(r.previous?.line?.new.reduce(0, +) == 5)
        for row in r.rows {
            var single = q; single.providers = nil; single.provider = row.provider
            let one = try await m.report(single, prices: prices, macs: peers, now: now)
            #expect(one.total.tokens == row.figures.tokens && one.total.requests == row.figures.requests)
        }
        var other = query([.antigravity, .codex]); other.by = .model
        var models = q; models.by = .model
        #expect(try await m.report(models, macs: peers, now: now).total.tokens.total == 42)
        let changed = try await m.report(other, macs: peers, now: now)
        #expect(changed.total.tokens.total == 67 && changed.outside == nil && changed.previous == nil)
        #expect(try await m.report(models, macs: peers, now: now).total.tokens.total == 42)
    }

    @Test func olderOutputFollowsTheSameProviders() async throws {
        let m = try await UsageMac(), stamp = at("2026-05-03T12:00:00Z").timeIntervalSince1970
        try await m.engine.prepare()
        for (tool, output) in [("claude", 10), ("codex", 20), ("antigravity", 40)] {
            try await m.context.db.run("INSERT INTO usage_old(run) VALUES(?)", [.text(tool)])
            try await m.context.db.run("INSERT INTO history_usage(run,mid,tool,at,hour,output) VALUES(?,'old',?,?,?,?)",
                                       [.text(tool), .text(tool), .real(stamp), .real(stamp), .int(Int64(output))])
        }
        var q = query([.codex, .antigravity]); q.mac = nil
        #expect(try await m.report(q, now: now).older == 60)
        q.providers = [.claude]
        #expect(try await m.report(q, now: now).older == 10)
        q.providers = nil
        #expect(try await m.report(q, now: now).older == 70)
    }

    @Test func daysFollowTheSelectionAndTheExactEnd() async throws {
        let m = try await sample()
        try await m.engine.usageCounter().store.sumHours(me: m.id)
        func days(_ q: UsageQuery) async throws -> UsageYear {
            try await m.engine.usageYear(q, prices: prices, macs: peers, now: now)
        }
        let y = try await days(query([.claude, .codex]))
        #expect(y.length == 2 && y.days.map(\.tokens) == [35, 7] && y.days.map(\.chats) == [2, 1])
        #expect(y.distinctChats == 2 && y.first == at("2026-05-01T10:00:00Z"))
        #expect(try await days(query([.codex, .claude])).summed == 0)
        let other = try await days(query([.antigravity, .codex]))
        #expect(other.days.map(\.tokens) == [60, 7] && other.first == at("2026-05-01T11:00:00Z"))
        var clipped = query([.claude, .codex]); clipped.to = at("2026-05-04T10:30:00Z")
        let before = try await days(clipped)
        #expect(before.days.map(\.tokens) == [35] && before.gaps.last?.why == UsageYear.Empty.none)
        clipped.to = at("2026-05-04T10:30:01Z")
        let after = try await days(clipped)
        #expect(after.days == y.days && after.summed == 1)
        clipped.mac = nil
        let incomplete = try await m.report(clipped, macs: ["two": "Two", "missing": "Missing"], now: now)
        #expect(incomplete.previous == nil && incomplete.bars.allSatisfy { !$0.counted })
    }
}
