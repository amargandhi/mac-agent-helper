import Foundation
import HelperCore
import Testing
@testable import AppUI

/// The ring round the newest token rate makes the whole window be drawn again and again while it grows, so it may not play at every reading.
@Suite struct WatchRingTests {
    @Test func aRateThatGoesUpAndDownALittleNeverRings() {
        var r = WatchRing(), n = 0
        for i in 0..<300 where r.plays(1_000 + Double(i % 2) * 200, at: Double(i)) { n += 1 }
        #expect(n == 0)
    }
    /// Which of these rates, each with its moment, make it ring.
    private func rings(_ all: [(rate: Double?, at: Double)]) -> [Double] { var r = WatchRing(), out: [Double] = []; for x in all where r.plays(x.rate, at: x.at) { out.append(x.at) }; return out }
    @Test func aRiseByAQuarterRingsOnceAndThenRestsForTenSeconds() {
        #expect(rings([(1_000, 0), (1_250, 2), (5_000, 4), (9_000, 11.9), (9_000, 12)]) == [2, 12])
        // Slow growth counts too: a quarter over the lowest since the last ring.
        #expect(rings([(1_000, 0), (1_100, 2), (1_200, 4), (1_260, 6), (1_300, 30), (1_600, 32)]) == [6, 32])
    }
    @Test func busyAgentsMakeItRingAtMostSixTimesAMinute() {
        var r = WatchRing(), n = 0
        for i in 0..<600 where r.plays(i % 4 < 2 ? 100 : 5_000, at: Double(i) / 2) { n += 1 }
        #expect(n > 10 && n <= 30)
    }
    @Test func theFirstRateAndTheOneAfterAPauseAreNoNews() {
        #expect(rings([(800, 0), (nil, 2), (8_000, 20), (10_000, 22)]) == [22])
        #expect(rings([(0, 0), (0.4, 2), (300, 4)]) == [4], "from nothing to something")
    }
}

/// A reading is on the page a moment after it came. Those that come close together are one step, however many Macs there are.
@MainActor @Suite struct WatchPaceTests {
    private final class Hand: WatchFeeding {
        var hasSensors = true, take: (@MainActor (LiveWindow) -> Void)?
        func start(_ macs: [WatchMac], take: @escaping @MainActor (LiveWindow) -> Void) { self.take = take }
        func stop() { take = nil }
    }
    private let at = Date().timeIntervalSince1970
    private func board(_ h: Hand, _ p: WatchPreview) -> WatchBoard { let at = at, b = WatchBoard(feed: h, defaults: nil, now: { at }); b.know(WatchPreview.macs(p)); b.chosen(true); b.seen(true); b.start(); return b }
    /// Seconds until that many steps were made.
    private func wait(_ b: WatchBoard, _ n: Int) async throws -> Double {
        let from = ContinuousClock.now; for _ in 0..<800 where b.puts < n { try await Task.sleep(for: .milliseconds(10)) }
        #expect(b.puts == n); let d = from.duration(to: .now).components; return Double(d.seconds) + Double(d.attoseconds) / 1e18
    }
    /// The longest that a reading waits is a pause and a moment. Beside the other tests the main thread is busy, so what is waited here may be longer.
    @Test func aReadingIsThereAMomentAfterItCame() async throws {
        #expect(WatchBoard.soon + WatchBoard.pause <= 0.25)
        let h = Hand(), b = board(h, .one), w = WatchPreview.window(b.macs[0], 0, at, .live); defer { b.closed() }
        h.take?(w); #expect(b.puts == 0); #expect(try await wait(b, 1) < 1.6)
        h.take?(w); #expect(b.puts == 1); #expect(try await wait(b, 2) < 1.6, "the second one does not wait for a beat either")
    }
    /// An agent that asks now, and a Mac that answers no more, are on the page with the reading they came with, also when one is waiting already.
    @Test(arguments: [true, false]) func newsIsInTheStepThatWaits(isStale: Bool) async throws {
        let h = Hand(), b = board(h, .one); var w = WatchPreview.window(b.macs[0], 0, at, .live); defer { b.closed() }
        h.take?(w); _ = try await wait(b, 1); h.take?(w); let a = try #require(w.watch?.agents.first)
        if isStale { w.stale = true } else { w.watch?.events?.append(WatchEvent(at: at + 2, .asks, a)) }
        h.take?(w); #expect(try await wait(b, 2) < 1.6); #expect(isStale ? b.lanes[0].face.reach == .stale : b.act == .waits)
    }
    /// Nine Macs that send at any moment make five steps a second at most, and the last word of each is on the page.
    @Test func manyMacsAreFewSteps() async throws {
        let h = Hand(), b = board(h, .nine), all = b.macs.enumerated().map { WatchPreview.window($1, $0, at, .nine) }; defer { b.closed() }
        let from = ContinuousClock.now; for _ in 0..<8 { for w in all { h.take?(w); try await Task.sleep(for: .milliseconds(15)) } }
        for _ in 0..<80 where !b.lanes.allSatisfy(\.lane.isLive) { try await Task.sleep(for: .milliseconds(10)) }
        let long = from.duration(to: .now); #expect(Double(b.puts) <= (long / .seconds(WatchBoard.pause)).rounded(.up) + 1 && b.puts >= 2 && b.lanes.allSatisfy(\.lane.isLive))
    }
}
