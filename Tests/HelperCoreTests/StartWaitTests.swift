import Foundation
import Synchronization
import Testing
@testable import HelperCore

@Suite struct StartWaitTests {
    private func folder() throws -> URL { let u = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString); try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }

    @Test func startsThatGiveUpAreCountedAndWaitLonger() throws {
        let h = try folder(), file = h.appending(path: "starts"); defer { try? FileManager.default.removeItem(at: h) }
        for n in 0..<20 { let log = StartLog.open(file); #expect(log.givenUp == min(n, 7) && log.off.isEmpty && !log.unclean); log.ended(.neverStarted) }
        #expect((0...8).map(StartWait.seconds(after:)) == [0, 0, 60, 120, 240, 480, 600, 600, 600])
        // Anything else ends the count: one that answered and stopped, one that failed later, a crash.
        for end in [StartLog.End.well, .failed, nil] {
            let log = StartLog.open(file); if let end { log.ended(end) }
            let next = StartLog.open(file); #expect(next.givenUp == 0); next.ended(.neverStarted); #expect(StartLog.open(file).givenUp == 1)
        }
    }
    @Test func theWaitEndsForAPersonAStopOrOtherSettings() async throws {
        let h = try folder(), file = h.appending(path: "config.json"); defer { try? FileManager.default.removeItem(at: h) }
        let quick = Duration.milliseconds(5)
        #expect(await StartWait.hold(600, watching: file, every: quick) { .tryNow })
        #expect(await !StartWait.hold(600, watching: file, every: quick) { .stop })
        #expect(await StartWait.hold(0.05, watching: file, every: quick) { nil })
        #expect(await !StartWait.hold(0, watching: file, every: quick) { .stop }, "also when the time is over")
        for change in [{ try Data("{".utf8).write(to: file) }, { try Data("{}".utf8).write(to: file) }, { try FileManager.default.removeItem(at: file) }] as [@Sendable () throws -> Void] {
            let asked = Atomic(0)
            #expect(await StartWait.hold(600, watching: file, every: quick) { if asked.add(1, ordering: .relaxed).newValue == 3 { try? change() }; return nil })
            #expect(asked.load(ordering: .relaxed) == 3)
        }
    }
    @Test func theReasonIsKeptUntilItAnswers() throws {
        let h = try folder(); defer { try? FileManager.default.removeItem(at: h) }
        #expect(StartWait.why(base: h) == nil); StartWait.say("The settings file\nis damaged.", base: h); #expect(StartWait.why(base: h) == "The settings file is damaged.")
        StartWait.started(base: h); #expect(StartWait.why(base: h) == nil)
    }
}
