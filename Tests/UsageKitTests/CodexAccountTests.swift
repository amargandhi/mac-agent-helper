import Foundation
import Testing
import HelperCore
@testable import UsageKit

extension EngineTests {
    @Test(arguments: [false, true])
    func aChangedWorkspaceMustNameTheAccountBeforeReplacingItsFigures(empty: Bool) async throws {
        let who = Identity(provider: .codex, email: "test@example.com", organisation: "Studio")
        let end = clock.now + 300_000
        func answer(_ value: Double, _ id: String?) -> LimitsResult {
            .read([.init(id: "week", title: "Week", usedPercent: value, resetsAt: end, durationSeconds: 604_800)],
                  source: "test", terms: Terms(allowed: value < 100, account: id))
        }
        let p = FakeProbe(who, answer(100, "a"), slot: "codex:default")
        p.mark("a")
        let (e, c) = try engine([p])
        let start = clock.now
        await round(e)
        p.mark("b")
        p.set(empty ? LimitsResult.unavailable("No figures.", terms: Terms(allowed: true, account: "")) : answer(2, nil))
        clock.pass(310)
        let old = try #require(await e.accounts(fresh: true).first)
        #expect(old.limits.state == .lastKnown && old.limits.value?.first?.usedPercent == 100)
        #expect(old.ordinaryUsageAllowed == false && old.permissionAt == start)
        #expect(try await c.db.run("SELECT 1 FROM usage_signin WHERE until IS NULL").isEmpty)
        p.set(answer(3, "b"))
        clock.pass(310)
        let all = await e.accounts(fresh: true)
        #expect(all.count == 2)
        #expect(all.first { $0.id == who.id }?.limits.value?.first?.usedPercent == 100)
        #expect(all.first { $0.limits.state == .live }?.limits.value?.first?.usedPercent == 3)
    }
}
