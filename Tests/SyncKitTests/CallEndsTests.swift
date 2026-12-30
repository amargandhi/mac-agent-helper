import Foundation
import Testing
import HelperCore
@testable import SyncKit

@Suite struct CallEndsTests {
    private let me = Caller(agent: "t", pid: 1)
    /// `MacAgentHelper wait … --on mini` can take four hours. When it is given up, nothing of it is left here, and the way to that Mac stays known.
    @Test func aWaitThatIsGivenUpLeavesNoProgramBehind() async throws {
        let b = try await Bench(on: false); defer { b.done() }
        try b.installAgentbar(.init(req: "r", text: "ok"), extra: #"echo $$ > "$HOME/pid"; exec /bin/sleep 120"#)
        let e = b.engine, me = me, t = Task { try await e.call(peer: "mini", verb: "wait", args: ["what": "drive"], caller: me, timeout: 100) }
        var pid: Int32?; for _ in 0..<1200 where pid == nil { pid = (try? String(contentsOf: b.peerHome.appending(path: "pid"), encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }; try await Task.sleep(for: .milliseconds(50)) }
        let began = ContinuousClock.now; t.cancel()
        await #expect(throws: CancellationError.self) { try await t.value }
        #expect(ContinuousClock.now - began < .seconds(30)); #expect(kill(try #require(pid), 0) != 0)
        #expect(await e.way("mini") != nil, "that Mac did nothing wrong")
    }
    /// A live question has a few seconds. Somebody with more time who came along meanwhile gets the whole of it.
    @Test func aShortQuestionDoesNotCutALongOneShort() async throws {
        let b = try await Bench(on: false); defer { b.done() }
        try b.installAgentbar(.init(req: "r", text: "ok")); b.link.holdOpen = true
        let e = b.engine, me = me
        let short = Task { try? await e.call(peer: "mini", verb: "live", args: [:], caller: me, timeout: 1.5) }
        for _ in 0..<1200 where b.link.opened.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let long = Task { try await e.call(peer: "mini", verb: "now", args: [:], caller: me, timeout: 60) }
        try await Task.sleep(for: .seconds(2.5)); b.link.holdOpen = false
        _ = await short.value; #expect(try await long.value.text == "ok")
    }
    @Test func anotherMacsRequestCountsWhereSyncIsOff() async throws {
        let b = try await Bench(on: false); defer { b.done() }
        #expect(await !b.engine.isAskedToSync())
        let folder = Asks(base: b.base).folder; try b.write("", folder.appending(path: UUID().uuidString.lowercased() + ".ask")); #expect(await b.engine.isAskedToSync())
    }
}
