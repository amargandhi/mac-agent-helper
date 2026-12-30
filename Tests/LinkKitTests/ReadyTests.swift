import Testing
import Foundation
@testable import HelperCore
@testable import LinkKit

// Ready means reached: a Mac on the list with a fresh card is joining until it has answered over SSH lately (review of 30 December 2026, A).

@Suite struct ReadyTests {
    @Test func listedAndFreshButNeverReachedIsJoining() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])
        for _ in 0..<3 { _ = await b.engine.round(listed: [a.uuid]) }
        let m = try #require(await b.engine.status().macs.first { $0.id == a.uuid })
        #expect(m.listed && m.state == .joining)
    }

    @Test func listedAndReachedLatelyIsReadyAndGoesBackToJoiningWhenTheAnswerIsOld() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])
        _ = await b.engine.round(listed: [a.uuid], answered: [a.uuid: w.clock.now])
        #expect(await b.state(of: a) == .ready)
        // An answer is remembered between rounds while it is recent.
        w.clock.advance(60); _ = await b.engine.round(listed: [a.uuid])
        #expect(await b.state(of: a) == .ready)
        // No answer for longer than answeredLately: joining again, though its card is still fresh.
        w.clock.advance(b.setup.answeredLately); _ = await a.engine.round(listed: []); _ = await b.engine.round(listed: [a.uuid])
        #expect(await b.state(of: a) == .joining)
    }

    @Test func anAnswerIsNotEnoughOffTheListOrFromBeforeTheKeyWasTrusted() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])
        _ = await b.engine.round(listed: [], answered: [a.uuid: w.clock.now])
        #expect(await b.state(of: a) == .joining)                // answered, but not on the list
        let before = w.clock.now.addingTimeInterval(-1)
        let c = try await w.mac("Studio"); _ = await c.engine.round(listed: [])
        _ = await b.engine.round(listed: [c.uuid], answered: [c.uuid: before])
        #expect(await b.state(of: c) == .joining)                // the answer is older than the trust in its key
        _ = await b.engine.round(listed: [c.uuid], answered: [c.uuid: w.clock.now.addingTimeInterval(600)])
        #expect(await b.state(of: c) == .joining)                // dated ahead of this Mac's clock: says nothing
    }

    @Test func trustingAChangedKeyNeedsANewAnswer() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])
        _ = await a.engine.round(listed: [b.uuid], answered: [b.uuid: w.clock.now])
        #expect(await a.state(of: b) == .ready)
        w.clock.advance(10)
        let b2 = try await w.mac("MacBook Air", uuid: b.uuid, folder: "MacBook Air again"); _ = await b2.engine.round(listed: [])
        _ = await a.engine.round(listed: [b.uuid]); #expect(await a.state(of: b) == .keyChanged)
        w.clock.advance(10); try await a.engine.readd(b.uuid)
        #expect(await a.state(of: b) == .joining)                // the old answer was to the old key
        _ = await a.engine.round(listed: [b.uuid], answered: [b.uuid: w.clock.now])
        #expect(await a.state(of: b) == .ready)
    }
}
