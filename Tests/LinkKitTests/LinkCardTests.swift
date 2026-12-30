import Testing
import Foundation
@testable import HelperCore

@Suite struct LinkCardTests {
    @Test func signedBytesLeaveOutTheSignature() throws {
        var c = LinkCard(uuid: "U", id: "mini", title: "Mac mini", user: "me", mahKey: "ssh-ed25519 AAAA mah:U", hostKeys: [], hosts: ["mini.local"], at: Date(timeIntervalSince1970: 1_800_000_000))
        let a = try LinkCard.signed(c); c.sig = "SIG"; let b = try LinkCard.signed(c)
        #expect(a == b)
    }
    @Test func unknownStatesReadAsUnknown() throws {
        let s = try JSONDecoder().decode(LinkMac.State.self, from: Data("\"later\"".utf8))
        #expect(s == .unknown)
    }
}
