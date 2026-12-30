import Foundation
import Testing
import HelperCore
@testable import SyncKit

@Suite struct PeerRoundTests {
    @Test func aRecentAnswerSavesTheActualRemoteCommandOnlyForThatPeer() async throws {
        let b = try await Bench(); defer { b.done() }
        let mini = try #require(await b.context.config.value.peers.first)
        let peer = MacSnapshot(id: "mini", title: "Mini")
        try b.installAgentbar(.init(req: "r", text: "", data: Wire.value(peer)))
        let monitor: any PeerMonitoring = b.engine
        let before = b.link.commands.count
        let skipped = await monitor.round(excluding: [mini], deadline: Bench.answer) { _ in Issue.record("Skipped peer replied") }
        #expect(skipped.isEmpty)
        #expect(b.link.commands.count == before)
        var other = mini; other.hosts = ["a former route"]
        let read = await monitor.round(excluding: [other], deadline: Bench.answer) { _ in Issue.record("Only one Mac") }
        #expect(read.first?.mac.state == .live)
        #expect(b.link.commands.count > before)
    }

    @Test func aSlowFirstMacDoesNotDelayTheSecondOrChangeTheListOrder() async throws {
        let b = try await Bench(); defer { b.done() }
        try await b.context.config.update { c in
            c.peers.insert(.init(id: "air", title: "Air", hosts: ["air-lan"], syncChats: false,
                                 uuid: "11111111-1111-1111-1111-111111111111"), at: 0)
        }
        try b.installAgentbar(.init(req: "r", text: "", data: Wire.value(MacSnapshot(id: "mini", title: "Mini"))))
        let gate = AsyncStream<Void>.makeStream(), delivered = AsyncStream<PeerArrival>.makeStream()
        b.link.beforeOpen = { host in
            if host == "air-lan" { for await _ in gate.stream { break } }
        }
        // Bound a regression that waits for the whole group before delivering the mini.
        let watchdog = Task {
            try await Task.sleep(for: .seconds(20))
            Issue.record("The mini never arrived while the Air was waiting")
            gate.continuation.finish()
        }
        defer { watchdog.cancel() }
        let monitor: any PeerMonitoring = b.engine
        let replies = await monitor.round(excluding: [], deadline: Bench.answer) { item in
            delivered.continuation.yield(item)
            gate.continuation.finish()
        }
        delivered.continuation.finish()
        var first: [PeerArrival] = []
        for await item in delivered.stream { first.append(item) }
        #expect(first.map { $0.mac.id } == ["mini"])
        #expect(replies.map { $0.mac.id } == ["air", "mini"])
        #expect(first.first?.at == replies.last?.at)
        #expect(replies.last?.mac.state == .live)
    }
}
