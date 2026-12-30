import Foundation
import Testing
import HelperCore
@testable import UsageKit

@Suite struct CodexReplayTests {
    @Test func aLateChatCannotUndoAnEarlyResetOrStartAFuturePeriod() throws {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        func seen(_ after: Double, _ used: Int, _ end: Double?, week: Int = 18, shift: Double = 0) -> SeenLimits.Seen {
            var short: [String: Any] = ["usedPercent": used, "windowDurationMins": 300]
            if let end { short["resetsAt"] = (t + end).timeIntervalSince1970 }
            let long: [String: Any] = ["usedPercent": week, "windowDurationMins": 10_080, "resetsAt": (t + 300_000 + shift).timeIntervalSince1970]
            return .init(name: "codex", at: t + after, set: ["primary": short, "secondary": long])
        }
        let w = CodexProbe.windows(["codex": seen(0, 100, 9000).set])
        let old = Schedule.after(AccountRow(id: "codex/a", provider: .codex), .read(w, source: "test"), now: t)
        for bad in [seen(30, 0, nil), seen(30, 5, 9400), seen(30, 5, 90_000)] {
            #expect(SeenLimits.add([bad], to: old, now: bad.at) == nil)
        }
        let early = try #require(SeenLimits.add([seen(60, 3, 18_050, shift: -110)], to: old, now: t + 60))
        #expect(SeenLimits.add([seen(80, 100, 9000)], to: early.row, now: t + 80) == nil)
        #expect(SeenLimits.add([seen(80, 4, 18_050, week: 4, shift: 110)], to: early.row, now: t + 80) == nil)
        #expect(SeenLimits.add([seen(80, 4, 18_050, week: 19, shift: 110)], to: early.row, now: t + 80) != nil)
        #expect(SeenLimits.add([seen(9001, 0, nil)], to: old, now: t + 9001) != nil)
        #expect(SeenLimits.add([seen(9010, 3, 27_005)], to: old, now: t + 9010) != nil)
    }
}
