import Foundation
import Testing
@testable import HelperCore
@testable import HelperServer

@Suite struct StillWordsTests {
    private func mac(_ still: [StandsStill]?) -> MacSnapshot {
        var m = MacSnapshot(id: "made-up", title: "Made up")
        m.still = still; return m
    }

    @Test func whatStandsStillIsSaidWithItsTime() {
        let at = Date(timeIntervalSinceNow: -60)
        let lines = StillWords.lines(mac([.init(part: "tokens", upTo: at), .init(part: "peers"), .init(part: "usage-peers"), .init(part: "vpn", off: true)]))
        #expect(lines.count == 3 && lines[0].contains("token counts") && lines[0].contains(Say.clock(at)))      // the two questions to other Macs are one part to a person
        #expect(lines[1].contains("other Macs") && lines[1].contains("not known") && lines[2].contains("VPN status"))
        #expect(StillWords.lines(mac(nil)).isEmpty)
    }

    @Test func whenAllIsOffItIsSaidOnce() {
        #expect(StillWords.lines(mac(StartLog.Part.allCases.map { .init(part: $0.id, off: true) })).count == 1)
    }
}
