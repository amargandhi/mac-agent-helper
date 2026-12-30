import Foundation
import HelperCore
import HelperIntelligence
import Testing
@testable import HelperServer

@Suite struct MachineFitEvidenceTests {
    @Test func xcodeChecksExpireAndOnlyAllowTheUsualClockSkew() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func answer(age: TimeInterval, licence: CanCheck.Answer? = .yes) -> Room.Answer {
            var m = RoomWordsTests.mac(.yes)
            m.can = MachineFit.Job.build.needs.compactMap { need in
                let isLicence = need.id == "xcode/licence"
                guard let result = isLicence ? licence : .yes else { return nil }
                return CanCheck("xcode", String(need.id.dropFirst(6)), need.title, result, "test",
                                at: isLicence ? now : now.addingTimeInterval(-age), from: "helper").seen(at: now)
            }
            return MachineFit.Job.build.verdict(m, MachineFit.verdict(m), now).answer
        }
        #expect(answer(age: 659) == .yes)
        #expect(answer(age: 660) == .yes)
        #expect(answer(age: 661) == .unknown)
        #expect(answer(age: -70) == .yes)
        #expect(answer(age: -71) == .unknown)
        #expect(answer(age: 659, licence: nil) == .unknown)
        #expect(answer(age: 661, licence: .no) == .no)
    }
}
