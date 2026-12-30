#if !DEBUG
import Foundation
import Testing
import HelperCore
@testable import UsageKit

/// Measurements, not checks. Run with the rest: swift test -c release -Xswiftc -enable-testing --filter SpeedTests
@Suite(.serialized) struct UsageSpeedTests {
    static func time(_ what: String, _ n: Int = 11, _ f: () async throws -> Void) async rethrows {
        try await f(); var t: [Double] = []
        for _ in 0..<n { let s = DispatchTime.now().uptimeNanoseconds; try await f(); t.append(Double(DispatchTime.now().uptimeNanoseconds - s) / 1e6) }
        t.sort(); print("SPEED \(what): " + String(format: "%.3f ms middle, %.3f slowest", t[n / 2], t[n - 1]))
    }
    @Test func closing() async throws {
        try await Self.time("a provider's command that ends 10 ms after its input", 20) {
            let p = try LineProcess("/bin/sh", ["-c", "read x; sleep 0.01"], env: [:], cwd: "/", timeout: 5); p.close()
        }
    }
}
#endif
