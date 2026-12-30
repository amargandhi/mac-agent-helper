import Foundation
import HelperCore
import Testing
@testable import AppUI

@MainActor struct UsageRefreshTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var socket: String { NSTemporaryDirectory() + "ur-" + UUID().uuidString.prefix(16) }

    private nonisolated static func fleet(_ at: Date, used: Double? = 30) -> FleetSnapshot {
        let limit = LimitWindow(id: "week", title: "Week", usedPercent: used, resetsAt: nil, durationSeconds: 604_800)
        return RefreshNowTests.fleet([limit], at: at)
    }

    @Test func onlyNewReadingsCountEvenWhenPercentagesDoNotChange() {
        let old = Self.fleet(start)
        let press = UsageRefresh(old, at: start + 1)
        #expect(press.result(.complete, fleet: Self.fleet(start, used: 50)) == .unchanged)
        #expect(press.result(.complete, fleet: Self.fleet(start - 1)) == .unchanged)
        #expect(press.result(.complete, fleet: Self.fleet(start + 0.5)) == .updated)
        #expect(press.result(.complete, fleet: Self.fleet(start + 1, used: 0)) == .updated)
        #expect(press.result(.complete, fleet: Self.fleet(start + 1, used: nil)) == .unavailable)
        #expect(press.result(.partial, fleet: old) == .partialUnchanged)
        #expect(press.result(.partial, fleet: Self.fleet(start + 1)) == .partial)
        #expect(press.result(.notDone, fleet: Self.fleet(start + 1)) == .failed)
        #expect(press.result(.unconfirmed, fleet: Self.fleet(start + 1)) == .failed)
    }

    @Test func aNewAccountCannotMakeAnOldReadingLookFresh() {
        let press = UsageRefresh(nil, at: start)
        #expect(press.result(.complete, fleet: Self.fleet(start - 20)) == .unchanged)
        #expect(press.result(.complete, fleet: Self.fleet(start + 1)) == .updated)
        #expect(press.result(.complete, fleet: nil) == .failed)
        var old = Self.fleet(start)
        old.accounts = []
        #expect(press.result(.complete, fleet: old) == .unavailable)
    }

    @Test func carriedOverExpiredAndStaleReadingsDoNotAdvance() {
        let before = Self.fleet(start)
        let press = UsageRefresh(before, at: start)
        var after = Self.fleet(start + 2)
        after.accounts[0].limits.value?[0].readAt = start
        #expect(press.result(.complete, fleet: after) == .unavailable)
        after.accounts[0].limits.value?[0].readAt = nil
        after.accounts[0].limits.value?[0].resetsAt = start + 1
        #expect(press.result(.complete, fleet: after, at: start + 2) == .unavailable)
        after.accounts[0].limits.value?[0].resetsAt = nil
        after.accounts[0].limits.state = .lastKnown
        #expect(press.result(.complete, fleet: after) == .unavailable)
        after.accounts[0].limits.state = .live
        after.accounts[0].limits.at = nil
        #expect(press.result(.complete, fleet: after) == .unavailable)
    }

    @Test func eachAccountAndWindowHasItsOwnClock() {
        var before = Self.fleet(start)
        var other = before.accounts[0]
        other.id = "second"
        other.limits.at = start - 20
        before.accounts.append(other)
        let press = UsageRefresh(before, at: start)
        var next = before
        next.accounts[1].limits.at = start - 10
        #expect(press.result(.complete, fleet: next) == .partial)
        next.accounts[0].limits.at = start + 1
        #expect(press.result(.complete, fleet: next) == .updated)
        next.accounts.removeLast()
        #expect(press.result(.complete, fleet: next) == .partial)
        var carried = RefreshNowTests.window("5h", 20, nil)
        carried.readAt = start
        next.accounts[0].limits.value?.append(carried)
        let single = UsageRefresh(Self.fleet(start), at: start)
        #expect(single.result(.complete, fleet: next) == .partial)
    }

    @Test func twoButtonsShareOneRequestAndOrdinaryReadsLeaveTheNoteAlone() async throws {
        let seen = Seen(), gate = DispatchSemaphore(value: 0), date = start
        let helper = try TinyHelper(socket) { r in
            seen.add(r)
            switch r.verb {
            case "now":
                _ = gate.wait(timeout: .now() + 5)
                return Answer(req: r.id)
            case "snapshot":
                let n = seen.count("snapshot")
                return RefreshNowTests.reply(r, Self.fleet(date + Double(n)), "r\(n)")
            default:
                Issue.record("Unexpected request during usage refresh")
                return Answer(req: r.id, outcome: .notDone)
            }
        }
        defer { gate.signal(); helper.stop() }
        let model = AppModel(socket: helper.path)
        await model.refresh()
        #expect(model.usageRefreshNote == nil && !model.isRefreshingUsage)
        let first = Task { await model.refreshNow() }
        for _ in 0..<300 where seen.count("now") == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try #require(seen.count("now") == 1)
        #expect(model.isRefreshingUsage && model.usageRefreshNote == nil)
        #expect(seen.last("now")?.args == ["require_live": true])
        Task { gate.signal() }
        await model.refreshNow()
        await first.value
        #expect(!model.isRefreshingUsage && model.usageRefreshNote == say("UsageRefresh.updated"))
        #expect(seen.count("now") == 1 && seen.count("snapshot") == 2)
        await model.refresh()
        #expect(model.usageRefreshNote == say("UsageRefresh.updated") && seen.count("now") == 1)
    }

    @Test func failedLiveReadDoesNotLeakDetailsOrMarkAWorkingHelperDown() async throws {
        let seen = Seen(), date = start
        let helper = try TinyHelper(socket) { r in
            seen.add(r)
            if r.verb == "now" {
                var failure = Failure(.limit, "private-account-123", fix: "private-host-456")
                failure.retryAfter = 60
                return Answer(req: r.id, outcome: .notDone, error: failure)
            }
            return RefreshNowTests.reply(r, Self.fleet(date), "r")
        }
        defer { helper.stop() }
        let model = AppModel(socket: helper.path)
        await model.refreshNow()
        #expect(model.connection == .live && !model.isRefreshingUsage)
        #expect(model.usageRefreshNote == say("UsageRefresh.waiting"))
        await model.refreshNow()
        #expect(seen.count("now") == 1 && seen.count("snapshot") == 1)
        await model.refresh()
        #expect(seen.count("snapshot") == 2 && model.usageRefreshNote == say("UsageRefresh.waiting"))
    }

    @Test func aFailedFollowUpDoesNotClaimSuccessForTheOldSnapshot() async throws {
        let seen = Seen(), date = start
        let helper = try TinyHelper(socket) { r in
            seen.add(r)
            if r.verb == "now" { return Answer(req: r.id) }
            if seen.count("snapshot") == 1 { return RefreshNowTests.reply(r, Self.fleet(date), "r") }
            return Answer(req: r.id, outcome: .notDone, error: Failure(.failed, "private-id"))
        }
        defer { helper.stop() }
        let model = AppModel(socket: helper.path)
        await model.refresh()
        await model.refreshNow()
        #expect(model.connection != .live && model.fleet?.accounts.first?.limits.at == date)
        #expect(!model.isRefreshingUsage && model.usageRefreshNote == say("UsageRefresh.failed"))
    }
}
