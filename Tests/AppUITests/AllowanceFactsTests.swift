import Foundation
import HelperCore
import Testing
@testable import AppUI

@Suite struct AllowanceFactsTests {
    let minute = Date(timeIntervalSince1970: 1_800_000_000)

    private func account(read: Date, reset: Date, state: Freshness = .live) -> AccountUsage {
        let w = LimitWindow(id: "week", title: "Week", usedPercent: 40, resetsAt: reset, durationSeconds: 604_800)
        return AccountUsage(id: "codex/a", provider: .codex, displayName: "Example",
                            limits: .init([w], state: state, at: read, source: "test"))
    }

    private func allowance(_ a: AccountUsage, at now: Date) throws -> Allowance {
        let w = try #require(a.limits.value?.first)
        return try #require(AllowanceFacts.allowance(w, of: a, hue: .plain, now: now, down: false))
    }

    @Test(arguments: [5, 25])
    func recentReadingCountsThroughoutTheMinute(_ seconds: Int) throws {
        let now = minute + Double(seconds), read = now - 5
        let a = account(read: read, reset: minute + 3600)
        let first = try allowance(a, at: now), later = try allowance(a, at: now + 10)
        #expect(first.used == 40 && first.readAt == read && !first.isOld)
        #expect(first.now == minute + 60)
        #expect(first == later)
    }

    @Test func pointsWaitForTheirExactTime() throws {
        var a = account(read: minute + 10, reset: minute + 3600)
        var pace = LimitPace(windowID: "week", code: .onPace, at: minute + 20)
        pace.usedNow = 42; a.paces = [pace]
        let before = try allowance(a, at: minute + 9), read = try allowance(a, at: minute + 10)
        let paced = try allowance(a, at: minute + 20)
        #expect(before.used == nil && read.used == 40 && paced.used == 42)
    }

    @Test func staleReadingStaysOldThroughoutTheMinute() throws {
        let a = account(read: minute + 5, reset: minute + 3600, state: .lastKnown)
        let first = try allowance(a, at: minute + 10), later = try allowance(a, at: minute + 20)
        #expect(first.used == 40 && first.isOld && later.isOld)
        #expect(first == later)
    }

    @Test func lastMinuteStopsAtReset() throws {
        let reset = minute + 35, a = account(read: minute - 5, reset: reset)
        let exact = try allowance(a, at: minute), last = try allowance(a, at: reset - 1)
        #expect(exact.now == minute)
        #expect(last.now == reset && last.used == 40 && last.elapsed == 1)
    }

    @Test @MainActor func unchangedOverviewWithinTheMinute() throws {
        let a = account(read: minute + 5, reset: minute + 3600)
        let fleet = FleetSnapshot(me: "mac", macs: [], accounts: [a], needs: [], events: [])
        let model = AppModel(previewFleet: fleet, series: [:]), store = DashStore(model: model)
        func picture(at now: Date) -> OverviewPicture {
            model.readAt = now
            store.clock = { now }
            store.draw()
            return store.overview
        }
        let first = picture(at: minute + 10), later = picture(at: minute + 20)
        let meter = try #require(first.limitRows.first?.meters.first)
        #expect(meter.allowance?.used == 40)
        #expect(first == later)
    }
}
