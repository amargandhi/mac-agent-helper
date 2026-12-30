import Foundation
import HelperCore
import Testing
@testable import ProxyKit

@Suite(.serialized) struct EgressEvidenceTests {
    @Test func onlyComparableAddressesCanDiffer() {
        let v4 = "192.0.2.1", v6 = "2001:db8:1:2::1"
        #expect(Checker.same(v4, [v6]) == nil)
        #expect(Checker.same(v6, [v4]) == nil)
        #expect(Checker.same(nil, [v4, v6]) == nil)
        #expect(Checker.same(v6, []) == nil)
        #expect(Checker.same(v4, ["192.0.2.2\0ignored", "invalid", v6]) == nil)
        #expect(Checker.same("invalid", [v4]) == nil)
        #expect(Checker.same("2001:db8::xyz", [v6]) == nil)
        #expect(Checker.same(v4, [v6, "192.0.2.2"]) == false)
        #expect(Checker.same(v4, ["192.0.2.2", v6, v4]) == true)
        #expect(Checker.same(v6, [v4, "2001:db8:1:3::1"]) == false)
        #expect(Checker.same(v6, ["2001:db8:1:3::1", "2001:0DB8:1:2:ffff::9", v4]) == true)
    }

    @Test func aRoutedRequestStillNeedsEvidence() {
        let seen = Sighting(route: .vpn, address: vpnIP, code: "NL")
        var exit = VPNReport.Exit(address: vpnIP, code: "NL", at: Date(), same: nil)
        #expect(seen.matches(.vpn, exit: nil) == nil)
        #expect(seen.matches(.vpn, exit: exit) == nil)
        exit.same = true
        #expect(seen.matches(.vpn, exit: exit) == false)
        exit.same = false
        #expect(seen.matches(.vpn, exit: exit) == true)
        #expect(Sighting(route: .vpn).matches(.vpn, exit: exit) == nil)
        #expect(Sighting(route: .failed).matches(.vpn, exit: exit) == nil)
        #expect(Sighting(route: .stopped).matches(.vpn, exit: exit) == false)
        #expect(Sighting(route: .direct).matches(.vpn, exit: exit) == false)
        #expect(Sighting(route: .direct).matches(.direct, exit: nil) == true)
        exit.address = homeIP
        #expect(seen.matches(.vpn, exit: exit) == false)
        exit.address = "2001:db8::1"
        #expect(seen.matches(.vpn, exit: exit) == nil)
        exit.address = nil
        #expect(seen.matches(.vpn, exit: exit) == nil)
    }

    @Test func aDifferentFamilyDoesNotProveOrRerouteTraffic() async throws {
        let remote = try Place("2001:db8::9", "NL")
        defer { remote.close() }
        let w = try await World {
            $0.endpoint = "127.0.0.1:\(remote.port)"
            $0.blockIfDown = false
            VPNChange(apps: ["codex": true], only: true).apply(to: &$0, browsers: [])
        }
        _ = try await w.on()
        let status = await w.vpn.status(check: true), report = try #require(status.vpn)
        #expect(report.exit?.address == remote.ip && report.exit?.same == nil)
        #expect(!report.proven && report.state == .unknown && report.traffic.now == "unconfirmed")
        #expect(status.exitIP == nil && report.checkedAt == nil && report.outage == nil)
        #expect(report.checks.count == 1 && report.checks.first?.through == false)
        let test = await w.vpn.test(), row = try #require(test.rows.first { $0.id == "codex" })
        #expect(!test.ok && row.ok == nil && row.route == .vpn)
        #expect(try Visit(w.port(.codex), "api.openai.com:443").ask() == remote.ip)
        #expect(!w.direct.asked.contains { $0.contains("openai") })
        await w.end()
    }

    @Test func losingDirectEvidencePreservesOnlyTheLastProofTime() async throws {
        let w = try await World()
        _ = try await w.on()
        let before = try #require(await w.vpn.status(check: true).vpn)
        #expect(before.proven && before.checkedAt != nil && before.checks.contains { $0.through })
        w.direct.drop()
        let status = await w.vpn.status(check: true), after = try #require(status.vpn)
        #expect(!after.proven && after.state == .unknown && status.exitIP == nil)
        #expect(after.checkedAt == before.checkedAt && after.exit?.same == nil)
        #expect(!after.checks.isEmpty && after.checks.allSatisfy { !$0.through })
        w.direct.comeBack()
        #expect(await w.vpn.status(check: true).vpn?.proven == true)
        await w.end()
    }
}
