import Foundation
import Testing
@testable import HelperCore

@Suite struct ProgramEndTests {
    private static func program(_ path: String, _ args: [String] = []) -> Process { let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args; p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; return p }

    private static func piece(_ o: Pipe) -> Int { withUnsafeTemporaryAllocation(byteCount: 65536, alignment: 1) { read(o.fileHandleForReading.fileDescriptor, $0.baseAddress, 65536) } }

    /// As chats are unpacked: from Swift's own threads, with a rest between two pieces, after which it may be another thread. With `waitUntilExit`
    /// four of four such readers stood still for good after 80 programs in all; this way 4,000 of 4,000 ended (27 December 2026, M4 mini).
    @Test(.timeLimit(.minutes(2))) func everyEndIsHeardFromConcurrencyThreads() async throws {
        let good = try await withThrowingTaskGroup(of: Int.self) { g in
            for _ in 0..<8 { g.addTask { var n = 0
                for _ in 0..<40 {
                    let p = Self.program("/bin/echo", ["words"]), o = Pipe(), e = ProgramEnd(p); p.standardOutput = o; try p.run()
                    while Self.piece(o) > 0 { try await Task.sleep(for: .milliseconds(1)) }; if e.isGood { n += 1 }
                }
                return n } }
            return try await g.reduce(0, +)
        }
        #expect(good == 320)
    }
    @Test func saysHowItEnded() throws {
        var p = Self.program("/bin/sh", ["-c", "exit 3"]), e = ProgramEnd(p); try p.run(); #expect(e.code() == 3 && e.code() == 3 && !e.isGood)
        p = Self.program("/bin/sh", ["-c", "kill -9 $$"]); e = ProgramEnd(p); try p.run(); #expect(e.code(within: 20) == -1)
    }
    /// One that does not go is stopped, also when it does not listen to being asked.
    @Test func neverWaitsForEver() throws {
        for script in ["exec sleep 60", "trap '' TERM; while :; do sleep 1; done"] {
            let p = Self.program("/bin/sh", ["-c", script]), e = ProgramEnd(p); try p.run(); Thread.sleep(forTimeInterval: 0.2)
            let t = ProcessInfo.processInfo.systemUptime; #expect(e.code(within: 0.3) == nil); #expect(ProcessInfo.processInfo.systemUptime - t < 15 && !p.isRunning)
        }
    }
    /// Nobody waits for one that is no longer needed, and it is gone all the same.
    @Test func whatIsNoLongerNeededGoes() async throws {
        let p = Self.program("/bin/sh", ["-c", "trap '' TERM; while :; do sleep 1; done"]); do { let e = ProgramEnd(p); try p.run(); try await Task.sleep(for: .milliseconds(200)); e.stop() }
        #expect(p.isRunning)
        for _ in 0..<80 where p.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        #expect(!p.isRunning)
    }
}
