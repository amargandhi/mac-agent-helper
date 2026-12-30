import Foundation
import Testing
@testable import HelperCore

/// A question that changes nothing ends with whoever asked it, at whatever point it is.
@Suite struct EndsWithCallerTests {
    @Test func theProgramIsStopped() async throws {
        let mark = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString); defer { try? FileManager.default.removeItem(at: mark) }
        let t = Task { await Shell.$endsWithCaller.withValue(true) { await Shell.run("/bin/sh", ["-c", "echo $$ > '\(mark.path)'; exec /bin/sleep 60"], timeout: 60) } }
        var pid: Int32?; for _ in 0..<1200 where pid == nil { pid = (try? String(contentsOf: mark, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }; try await Task.sleep(for: .milliseconds(50)) }
        let began = ContinuousClock.now; t.cancel(); let r = await t.value
        #expect(!r.ok && r.timedOut && ContinuousClock.now - began < .seconds(20)); #expect(kill(try #require(pid), 0) != 0)
        let late = Task { while !Task.isCancelled { await Task.yield() }; return await Shell.$endsWithCaller.withValue(true) { await Shell.run("/usr/bin/touch", [mark.path + "-no"]) } }
        late.cancel(); #expect(await !late.value.ok); #expect(!FileManager.default.fileExists(atPath: mark.path + "-no"), "it was never started")
    }
    /// What may have changed something is not cut short.
    @Test func otherProgramsGoOn() async {
        let t = Task { while !Task.isCancelled { await Task.yield() }; return await Shell.run("/bin/echo", ["done"]) }; t.cancel(); #expect(await t.value.out == "done\n")
    }
    @Test func whoeverGoesAwayGivesUpTheTurn() async {
        let turns = Turns(1); await turns.enter()
        let gone = (0..<20).map { _ in Task { await turns.enterUnlessCancelled() } }, stays = Task { await turns.enterUnlessCancelled() }
        gone.forEach { $0.cancel() }; for t in gone { #expect(await !t.value) }
        turns.leave(); #expect(await stays.value); turns.leave()
        #expect(await turns.enterUnlessCancelled(), "no place was lost"); turns.leave()
        await withTaskGroup(of: Void.self) { g in for i in 0..<300 { g.addTask { let t = Task { if await turns.enterUnlessCancelled() { await Task.yield(); turns.leave() } }; if i % 3 == 0 { t.cancel() }; await t.value } } }
        #expect(await turns.enterUnlessCancelled()); turns.leave()
    }
}
