import Foundation
import Testing
import HelperCore
@testable import SyncKit

/// Only when asked, with SSH_REAL=host: a real test to another Mac over the way that ssh already knows. Nothing is written there.
struct LinkRealTests {
    private static let host = ProcessInfo.processInfo.environment["SSH_REAL"]
    @Test(.enabled(if: host != nil)) func bothWays() async throws {
        let base = URL(filePath: "/private/tmp/ah" + UUID().uuidString.prefix(6)), t = SSHTransport(base: base), h = Self.host!; try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]); defer { try? FileManager.default.removeItem(at: base) }
        let way = await t.open(h, timeout: 10); try #require(way.ok, "\(way.err)")
        let echo = try #require(await t.stream(h, ["/bin/cat"])), count = try #require(await t.stream(h, ["/usr/bin/wc", "-c"])), zeros = try #require(await t.stream(h, ["/bin/dd", "if=/dev/zero", "bs=1048576", "count=\(SpeedCaps.macBytes / 1_048_576)"]))
        let ms = LinkTest.roundTrip(echo), up = LinkTest.send(count, bytes: SpeedCaps.macBytes, seconds: SpeedCaps.secondsEachWay), down = LinkTest.receive(zeros, seconds: SpeedCaps.secondsEachWay)
        print("REAL \(h): through \(echo.carrier.flatMap(LinkPath.port) ?? "not known"), round trip \(ms ?? -1) ms, up \(up.map { "\($0)" } ?? "none"), down \(down.map { "\($0)" } ?? "none")"); #expect(ms != nil && up != nil && down != nil)
    }
}
