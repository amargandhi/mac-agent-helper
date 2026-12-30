import Foundation
import Network
import Testing
import HelperCore
@testable import MacKit

/// Only when asked. LINK_REAL=seconds: what following the connection costs. DRIVE_REAL=folder: one real drive test in a new folder there.
struct LinkRealTests {
    private static let env = ProcessInfo.processInfo.environment, seconds = env["LINK_REAL"].flatMap(Double.init), folder = env["DRIVE_REAL"]
    private static func cpu() -> (ms: Double, switches: Int) { var u = rusage(); getrusage(RUSAGE_SELF, &u); return (Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) * 1000 + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1000, u.ru_nvcsw + u.ru_nivcsw) }

    @Test(.enabled(if: seconds != nil)) func costAtRest() async throws {
        let l = LinkWatcher(), w = PathWatcher { l.path($0) }; _ = await w.current(); try await Task.sleep(for: .seconds(4)); print("REAL \(l.current.map { "\($0.words)" } ?? "nothing")")
        let a = Self.cpu(); try await Task.sleep(for: .seconds(Self.seconds!)); let b = Self.cpu(); print("REAL \(Self.seconds!) s at rest: \(b.ms - a.ms) ms cpu, \(b.switches - a.switches) switches"); #expect(l.current != nil)
    }
    @Test(.enabled(if: folder != nil)) func oneDrive() throws {
        let u = URL(filePath: Self.folder!).appending(path: "AgentHelper-" + UUID().uuidString); let f = try DriveTest.run(folder: u, bytes: SpeedCaps.driveBytes, seconds: SpeedCaps.secondsEachWay)
        print("REAL \(f)"); #expect(!FileManager.default.fileExists(atPath: u.path), "nothing is left behind")
    }
}
