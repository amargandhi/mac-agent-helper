import Foundation
import HelperCore
@testable import HelperServer
import Testing

/// Lines that wait are counted before every answer. Only figures that stay on a screen of the app make the helper count every few seconds: an agent that asks now and then has its answer.
@Suite struct AskedTests {
    private final class Seen<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock(); private var all: [T] = []
        func add(_ x: T) { lock.withLock { all.append(x) } }
        func take() -> [T] { lock.withLock { defer { all = [] }; return all } }
    }
    private struct Watched: HistoryService, ChatWatching {
        let asks = Seen<Bool>(), ranks = Seen<TaskPriority>()
        func watchChats() async { ranks.add(Task.currentPriority) }
        func readWaiting(isOnShow: Bool) async { asks.add(isOnShow) }
        func index(deadline: TimeInterval) async -> Int { 0 }
        func search(_ q: String, limit: Int) async throws -> [SearchHit] { [] }
        func runs(from: Date, limit: Int) async throws -> [RunRecord] { [] }
        func claim(run: String, outcome: String, text: String) async throws {}
        func verdict(run: String, _ v: String, relayedBy: String?) async throws {}
        func week(ending: Date) async throws -> WeekReview { WeekReview(from: ending, to: ending, runs: 0, ownerPrompts: 0, tokensOut: 0, byModel: [:], byProject: [:], verdicts: [:], notes: []) }
    }
    @Test func onlyAScreenOfTheAppKeepsTheCountQuick() async throws {
        let h = Watched(), r = try await Rig(history: h); defer { r.done() }; await r.fill(); _ = h.asks.take()
        _ = await r.ask("snapshot", ["scope": "me"], as: Rig.far, via: "mini"); #expect(h.asks.take().isEmpty)        // a round of another Mac, or of the app while nobody looks, has nothing of them in it
        _ = await r.ask("snapshot", ["scope": "fleet", "background": true], as: Rig.app); #expect(h.asks.take().isEmpty)
        _ = await r.ask("snapshot", ["scope": "fleet"], as: Rig.app); #expect(h.asks.take() == [true])
        _ = await r.ask("now"); #expect(h.asks.take() == [false])
        _ = await r.ask("show", ["topic": "usage"], as: Rig.far, via: "mini"); #expect(h.asks.take() == [false])
        _ = await r.ask("config"); #expect(h.asks.take() == [])
    }
    /// New lines are read below the rank of what a person does on this Mac, so that no build and no window waits for them.
    @Test func newLinesAreReadAtTheRankOfBackgroundWork() async throws {
        let h = Watched(), r = try await Rig(history: h); defer { r.done() }
        let s = Scheduler(hub: r.hub, router: r.server.router, services: r.services, facts: r.folder, starts: nil); defer { s.stop() }
        await s.round(); var ranks: [TaskPriority] = []
        #expect(try await soon { ranks += h.ranks.take(); return !ranks.isEmpty }); #expect(ranks == [.utility])
    }
}
