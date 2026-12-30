import Foundation
import HelperCore
import Synchronization
import Testing
@testable import HistoryKit

@Suite struct SteadyTests {
    /// Made-up drive: the job with this number does not come back until the test ends.
    private final class Drive: Sendable {
        let calls = Atomic(0), stuck: Int, over = DispatchSemaphore(value: 0)
        init(stuck: Int) { self.stuck = stuck }
        func ask() { if calls.wrappingAdd(1, ordering: .relaxed).newValue == stuck { over.wait(); over.signal() } }
        deinit { over.signal() }
    }
    @Test func aJobThatStandsStillIsGivenUp() async throws {
        let s = Steady(limit: 2), over = DispatchSemaphore(value: 0); defer { over.signal() }
        #expect(try await s.run { 7 } == 7); #expect(s.gaveUp == 0)
        await #expect(throws: Steady.Stuck.self) { try await s.run { over.wait() } }
        #expect(s.gaveUp == 1); #expect(try await s.run { 8 } == 8)
        await #expect(throws: CocoaError.self) { try await s.run { throw CocoaError(.fileNoSuchFile) } }
    }
    /// The threads that queues share are all stuck, as after many reads on a drive that hangs. It still gives up in time, and still reads.
    @Test func aJobIsGivenUpAlsoWhenNoSharedThreadIsLeft() async {
        await #expect(processExitsWith: .success) {
            StuckPool.endBy(60); let s = Steady(limit: 0.3); #expect(await StuckPool.fill() >= 64)
            for _ in 0..<80 { Task { try await s.run { StuckPool.hang() } } }
            await #expect(throws: Steady.Stuck.self) { try await s.run { StuckPool.hang() } }; let a = try await s.run { 8 }; #expect(a == 8)
        }
    }
    @Test func aJobHearsThatNobodyWantsItAnyMore() async throws {
        let s = Steady(limit: 60), t = Task { try await s.run { while !Task.isCancelled { usleep(1000) }; return true } }
        try await Task.sleep(for: .milliseconds(50)); t.cancel(); #expect(try await t.value); #expect(s.gaveUp == 0)
    }
    /// One chat on a drive that no longer answers costs only itself: the others are counted, new lines too, and it is read once the drive is back.
    @Test(arguments: [1, 2]) func theCountGoesOnWithoutTheStuckChat(at call: Int) async throws {
        let m = try await UsageMac(), drive = Drive(stuck: call), steady = Steady(limit: 0.3) { drive.ask() }; defer { drive.over.signal() }
        for i in 1...3 { try m.write([reply("a\(i)", "2026-05-0\(i)T10:00:00Z", session: "s\(i)")], "\(i).jsonl"); try m.date("\(i).jsonl", at("2026-05-0\(i)T11:00:00Z")) }
        let c = UsageCounter(db: m.context.db, me: m.id, title: m.id, home: m.home, steady: steady), roots = await m.engine.countedRoots()
        func count() async throws -> Bool { try await c.count(roots, until: ProcessInfo.processInfo.systemUptime + 30, rest: 0) }
        #expect(try await !count()); #expect(steady.gaveUp == 1)
        #expect(try await m.report().total.requests == 2); #expect(try await c.coverage().complete == false)
        #expect(try await !count()); #expect(try await m.report().total.requests == 3); #expect(try await c.coverage().complete)
    }
}
