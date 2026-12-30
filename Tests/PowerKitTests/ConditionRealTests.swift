import Foundation
import Testing
import HelperCore
@testable import PowerKit

/// Only when asked, with CONDITION_REAL=seconds: what following this Mac costs while nothing happens. Reads only.
struct ConditionRealTests {
    private static let seconds = ProcessInfo.processInfo.environment["CONDITION_REAL"].flatMap(Double.init)
    static func cpu() -> (ms: Double, switches: Int) { var u = rusage(); getrusage(RUSAGE_SELF, &u); return (Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) * 1000 + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1000, u.ru_nvcsw + u.ru_nivcsw) }

    @Test(.enabled(if: seconds != nil)) func costAtRest() async throws {
        let w = ConditionWatch(), t = Date(), before = Self.cpu(), c = w.read(), first = Self.cpu(), took = Date().timeIntervalSince(t) * 1000; for _ in 0..<100 { _ = w.read() }; let hundred = Self.cpu()
        print("REAL first \(first.ms - before.ms) ms cpu, \(took) ms; each after it \((hundred.ms - first.ms) / 100) ms cpu"); print("REAL \(String(decoding: try Wire.encoder().encode(c), as: UTF8.self))")
        let s = w.follow(), count = Task { var n = 0; for await _ in s { n += 1; _ = w.read() }; return n }; try await Task.sleep(for: .seconds(1)); let a = Self.cpu(); try await Task.sleep(for: .seconds(Self.seconds!)); let b = Self.cpu(); count.cancel()
        print("REAL \(Self.seconds!) s at rest: \(b.ms - a.ms) ms cpu, \(b.switches - a.switches) switches, \(await count.value) events")
    }
}
