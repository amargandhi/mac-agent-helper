import Foundation
import HelperCore
import Testing
@testable import AppUI

@MainActor struct ProviderAllowanceTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func fleet() -> FleetSnapshot {
        var one = MacSnapshot(id: "a", title: "Air", takenAt: now)
        let overall = LimitWindow(id: "overall", title: "Overall", usedPercent: 42, resetsAt: nil, durationSeconds: nil)
        let auto = LimitWindow(id: "auto", title: "Auto", usedPercent: 84, resetsAt: now.addingTimeInterval(30), durationSeconds: nil)
        one.allowances = [.init(product: "grok", source: "t3", checkedAt: now, windows: [overall,auto]),
                          .init(product: "muse", source: "cli")]
        var other = one; other.id = "b"; other.title = "Studio"; other.state = .lastKnown
        return FleetSnapshot(me: one.id, macs: [one,other], accounts: [], needs: [], events: [])
    }

    @Test func installedAndOfflineStayOnDashboardOnly() throws {
        let f = fleet(), rows = AllowanceRow.rows(f, down: false, now: now)
        #expect(Set(rows.map(\.id)).count == 4)
        let p = PanelFacts(f, now: now).picture
        #expect(p.phase == .ready && p.accounts.all.isEmpty)
        let row = try #require(p.allowances.first)
        #expect(p.allowances.count == 1 && row.title == "Grok Build")
        #expect(row.leading?.id == "overall" && row.current.count == 2)
        #expect(row.brand.id == "grok")
        #expect(rows[1].brand.id == "muse" && rows[1].brand.maker == "meta")     // Muse Code is a provider of its own now, made by Meta
        #expect(!rows[1].note.contains("Allowance."))
        #expect(rows[2].current.isEmpty)
    }

    @Test func noLiveValuesAfterResetOrDisconnection() throws {
        let f = fleet()
        #expect(PanelFacts(f, down: true, now: now).picture.allowances.isEmpty)
        let later = PanelFacts(f, now: now.addingTimeInterval(40)).picture.allowances
        #expect(later.first?.current.map(\.id) == ["overall"])
        #expect(PanelFacts(f, now: now.addingTimeInterval(3600)).picture.allowances.isEmpty)
    }

    @Test func previewUsesRealWindowKinds() throws {
        let store = DashPreview.allowances.store(at: now)
        let rows = AllowanceRow.rows(store.model.fleet, down: false, now: now)
        #expect(rows.map(\.reading.product) == ["grok","muse","copilot","opencode"])
        #expect(rows.first?.leading?.usedPercent == 64)
        #expect(rows[1].current.map(\.id) == ["session","weekly"])
    }
}
