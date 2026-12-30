#if !DEBUG
import Foundation
import Testing
import HelperCore
@testable import HelperCore

/// Measurements, not checks. Run with the rest: swift test -c release -Xswiftc -enable-testing --filter SpeedTests
@Suite(.serialized) struct CoreSpeedTests {
    static func time(_ what: String, _ n: Int = 11, _ f: () async throws -> Void) async rethrows {
        try await f(); var t: [Double] = []
        for _ in 0..<n { let s = DispatchTime.now().uptimeNanoseconds; try await f(); t.append(Double(DispatchTime.now().uptimeNanoseconds - s) / 1e6) }
        t.sort(); print("SPEED \(what): " + String(format: "%.3f ms middle, %.3f slowest", t[n / 2], t[n - 1]))
    }
    static func cpu() -> Double { var t = rusage(); getrusage(RUSAGE_SELF, &t); return Double(t.ru_utime.tv_sec + t.ru_stime.tv_sec) * 1000 + Double(t.ru_utime.tv_usec + t.ru_stime.tv_usec) / 1000 }
    /// A check that says far too much and does not stop. Then an ordinary one.
    @Test func checks() async {
        let c = Self.cpu(); await Self.time("a check that floods its output, limit 2 s", 1) { _ = Abandon.run("/usr/bin/yes", [], limit: 2) }
        print("SPEED processor for each flood: \(Int((Self.cpu() - c) / 2)) ms")
        await Self.time("an ordinary check", 21) { _ = Abandon.run("/bin/echo", ["yes"], limit: 2) }
    }
}
#endif
