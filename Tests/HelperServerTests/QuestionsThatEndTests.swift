import Foundation
import Synchronization
import Testing
@testable import HelperCore
@testable import HelperServer

@Suite struct QuestionsThatEndTests {
    private final class Seen: Sendable { let asked = Mutex(0), ended = Mutex(0) }
    private static func long(_ s: Seen) async throws -> Answer {
        s.asked.withLock { $0 += 1 }; do { try await Task.sleep(for: .seconds(60)) } catch { s.ended.withLock { $0 += 1 }; throw error }
        return Answer(req: "", text: "late")
    }

    @Test func aQuestionEndsAtItsDeadline() async throws {
        let s = Seen()
        await #expect(throws: DeadlinePassed.self) { try await within(0.1, ends: true) { try await Self.long(s) } }
        #expect(try await soon { s.ended.withLock { $0 } == 1 })
    }
    @Test func aQuestionEndsWhenItsCallerGoes() async throws {
        let s = Seen(), caller = Task { try await within(30, ends: true) { try await Self.long(s) } }
        #expect(try await soon { s.asked.withLock { $0 } == 1 }); caller.cancel()
        #expect(try await soon { s.ended.withLock { $0 } == 1 })
    }
    /// An act goes on after its time, because it was promised.
    @Test func anActIsNotEnded() async throws {
        let done = Mutex(false)
        await #expect(throws: DeadlinePassed.self) { try await within(0.05) { try await Task.sleep(for: .milliseconds(400)); done.withLock { $0 = true } } }
        #expect(try await soon { done.withLock { $0 } })
    }
    @Test func theSameQuestionIsAnsweredOnceForAll() async throws {
        let q = SameQuestion(), asked = Mutex(0), wait = AsyncStream<Void>.makeStream()
        let all = (0..<200).map { _ in Task { try await q.answer("runs") { asked.withLock { $0 += 1 }; for await _ in wait.stream { break }; return Answer(req: "", text: "one") } } }
        try await Task.sleep(for: .milliseconds(300)); all[0].cancel(); wait.continuation.yield()      // the first one leaving does not take it from the others
        for t in all { #expect(try await t.value.text == "one") }
        #expect(asked.withLock { $0 } == 1)
        _ = try await q.answer("runs") { asked.withLock { $0 += 1 }; return Answer(req: "", text: "two") }
        #expect(asked.withLock { $0 } == 2)
    }
}
